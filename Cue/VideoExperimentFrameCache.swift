import Foundation
@preconcurrency import AVFoundation
import Photos
import UIKit

/// Larger library frames with bounded memory and consumer-owned decoding work.
actor VideoExperimentFrameCache {
    static let shared = VideoExperimentFrameCache()

    private struct Request {
        let id = UUID()
        let source: VideoImageSource
        let ticks: Int64
        var consumers: [UUID: CheckedContinuation<UIImage?, Never>]
        var operation: ExperimentFrameOperation?
        var task: Task<Void, Never>?
    }

    private let images = NSCache<NSString, UIImage>()
    private var requests: [String: Request] = [:]
    private var queue: [(key: String, id: UUID)] = []
    private var active = Set<UUID>()
    private let decoderLimit = 3

    private init() {
        images.totalCostLimit = 40 * 1_024 * 1_024
        images.countLimit = 80
    }

    func thumbnail(for source: VideoImageSource, at timestamp: TimeInterval) async -> UIImage? {
        guard !Task.isCancelled, timestamp.isFinite,
              timestamp < Double(Int64.max) / 600 else { return nil }
        let ticks = Int64((max(0, timestamp) * 600).rounded(.down))
        let key = source.cacheKey(at: timestamp)
        if let image = images.object(forKey: key as NSString) { return image }
        let consumer = UUID()
        let image: UIImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(returning: nil)
                    return
                }
                if requests[key] != nil {
                    requests[key]?.consumers[consumer] = continuation
                } else {
                    let request = Request(source: source, ticks: ticks, consumers: [consumer: continuation])
                    requests[key] = request
                    queue.append((key, request.id))
                }
                startQueuedRequests()
            }
        } onCancel: {
            Task { await self.cancelConsumer(consumer, key: key) }
        }
        return Task.isCancelled ? nil : image
    }

    private func cancelConsumer(_ consumer: UUID, key: String) {
        guard var request = requests[key], let continuation = request.consumers.removeValue(forKey: consumer) else { return }
        continuation.resume(returning: nil)
        if request.consumers.isEmpty {
            requests.removeValue(forKey: key)
            queue.removeAll { $0.id == request.id }
            request.operation?.cancel()
            request.task?.cancel()
        } else {
            requests[key] = request
        }
        startQueuedRequests()
    }

    private func startQueuedRequests() {
        while active.count < decoderLimit, !queue.isEmpty {
            let queued = queue.removeFirst()
            guard var request = requests[queued.key], request.id == queued.id else { continue }
            let operation = ExperimentFrameOperation()
            request.operation = operation
            active.insert(request.id)
            let source = request.source
            let ticks = request.ticks
            request.task = Task {
                let image = await self.generateFrame(source: source, ticks: ticks, operation: operation)
                self.finished(key: queued.key, id: queued.id, image: image)
            }
            requests[queued.key] = request
        }
    }

    private func finished(key: String, id: UUID, image: UIImage?) {
        guard active.remove(id) != nil else { return }
        // A canceled request may already have a replacement with the same key.
        if let request = requests[key], request.id == id {
            requests.removeValue(forKey: key)
            if let image, let pixels = image.cgImage {
                images.setObject(image, forKey: key as NSString, cost: pixels.bytesPerRow * pixels.height)
            }
            for continuation in request.consumers.values { continuation.resume(returning: image) }
        }
        startQueuedRequests()
    }

    private func generateFrame(source: VideoImageSource, ticks: Int64, operation: ExperimentFrameOperation) async -> UIImage? {
        defer { operation.finish() }
        guard !Task.isCancelled else { return nil }
        let asset: AVAsset
        // AVAsset holds its resource-loader delegate weakly. Keep the player item
        // alive while decoding so shared transfers retain their range loader.
        var retainedItem: AVPlayerItem?
        if let item = source.catalogItem {
            retainedItem = await MainActor.run {
                guard CatalogMediaTransfer.shared.states[item.id] != nil || CatalogMediaTransfer.shared.localURL(for: item) != nil else { return nil }
                return CatalogMediaTransfer.shared.playerItem(for: item)
            }
            guard let retainedItem else { return nil }
            asset = retainedItem.asset
        } else {
            let result = PHAsset.fetchAssets(withLocalIdentifiers: [source.assetIdentifier], options: nil)
            guard let photo = result.firstObject,
                  let photoAsset = await operation.asset(for: photo) else { return nil }
            asset = photoAsset
        }
        defer { withExtendedLifetime(retainedItem) {} }
        guard !Task.isCancelled else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let frame = await operation.frame(using: generator, at: CMTime(value: ticks, timescale: 600)),
              !Task.isCancelled else { return nil }
        return UIImage(cgImage: frame)
    }
}

/// Photos callbacks do not run on the cache actor. The lock makes cancellation,
/// callback delivery, and request-ID installation safe in either arrival order.
nonisolated private final class ExperimentFrameOperation: @unchecked Sendable {
    private let lock = NSLock()
    private var canceled = false
    private var photoFinished = false
    private var photoRequest: PHImageRequestID?
    private var photoContinuation: CheckedContinuation<AVAsset?, Never>?
    private var generator: AVAssetImageGenerator?
    private var frameContinuation: CheckedContinuation<CGImage?, Never>?
    private let generatorQueue = DispatchQueue(label: "Cue.experiment.frame")

    func asset(for photo: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { continuation in
            lock.lock()
            guard !canceled else {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            photoContinuation = continuation
            lock.unlock()

            let options = PHVideoRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            let request = PHImageManager.default().requestAVAsset(forVideo: photo, options: options) { [weak self] asset, _, _ in
                self?.received(asset)
            }
            lock.lock()
            let shouldCancel = canceled
            if !canceled && !photoFinished { photoRequest = request }
            lock.unlock()
            if shouldCancel { PHImageManager.default().cancelImageRequest(request) }
        }
    }

    private func received(_ asset: AVAsset?) {
        lock.lock()
        let continuation = photoContinuation
        photoContinuation = nil
        photoRequest = nil
        photoFinished = true
        let result = canceled ? nil : asset
        lock.unlock()
        continuation?.resume(returning: result)
    }

    func frame(using generator: AVAssetImageGenerator, at time: CMTime) async -> CGImage? {
        await withCheckedContinuation { continuation in
            lock.lock()
            guard !canceled else {
                lock.unlock()
                continuation.resume(returning: nil)
                return
            }
            self.generator = generator
            frameContinuation = continuation
            lock.unlock()
            // Starting and canceling the generator share a serial queue: a cancel
            // cannot slip between the cancellation check and native registration.
            generatorQueue.async { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let shouldStart = !self.canceled
                self.lock.unlock()
                guard shouldStart else { return }
                generator.generateCGImageAsynchronously(for: time) { [weak self] image, _, _ in
                    self?.receivedFrame(image)
                }
            }
        }
    }

    private func receivedFrame(_ image: CGImage?) {
        lock.lock()
        let continuation = frameContinuation
        frameContinuation = nil
        let result = canceled ? nil : image
        lock.unlock()
        continuation?.resume(returning: result)
    }

    func cancel() {
        lock.lock()
        canceled = true
        let request = photoRequest
        photoRequest = nil
        let continuation = photoContinuation
        photoContinuation = nil
        let generator = generator
        let frameContinuation = frameContinuation
        self.frameContinuation = nil
        lock.unlock()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        if let generator { generatorQueue.async { generator.cancelAllCGImageGeneration() } }
        // Do not rely on Photos invoking its callback after a canceled request.
        continuation?.resume(returning: nil)
        frameContinuation?.resume(returning: nil)
    }

    func finish() {
        lock.lock()
        generator = nil
        photoRequest = nil
        lock.unlock()
    }
}
