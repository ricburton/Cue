import Foundation
import Photos
import AVFoundation

/// Photos does not guarantee a callback when an asset is unavailable. Resolve the
/// continuation directly on timeout or cancellation; a task-group race still
/// waits for a child suspended on a missing callback.
nonisolated enum PhotosVideoURLRequest {
    static func load(_ asset: PHAsset, networkAllowed: Bool, timeout: TimeInterval) async -> URL? {
        let pending = Pending()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard pending.install(continuation) else { return }
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = networkAllowed
                options.version = .original
                options.deliveryMode = networkAllowed ? .automatic : .highQualityFormat
                let id = PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { asset, _, _ in
                    pending.complete((asset as? AVURLAsset)?.url)
                }
                pending.setRequestID(id)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    pending.complete(nil, cancel: true)
                }
            }
        } onCancel: {
            pending.complete(nil, cancel: true)
        }
    }

    private final class Pending: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<URL?, Never>?
        private var requestID: PHImageRequestID?
        private var finished = false
        private var cancelRequested = false

        func install(_ continuation: CheckedContinuation<URL?, Never>) -> Bool {
            let accepted = lock.withLock {
                guard !finished else { return false }
                self.continuation = continuation
                return true
            }
            if !accepted { continuation.resume(returning: nil) }
            return accepted
        }

        func setRequestID(_ id: PHImageRequestID) {
            let cancel = lock.withLock {
                requestID = id
                return cancelRequested
            }
            if cancel { PHImageManager.default().cancelImageRequest(id) }
        }

        func complete(_ url: URL?, cancel: Bool = false) {
            let result: (CheckedContinuation<URL?, Never>?, PHImageRequestID?) = lock.withLock {
                guard !finished else { return (nil, nil) }
                finished = true
                cancelRequested = cancel
                defer { continuation = nil }
                return (continuation, cancel ? requestID : nil)
            }
            result.0?.resume(returning: url)
            if let id = result.1 { PHImageManager.default().cancelImageRequest(id) }
        }
    }
}
