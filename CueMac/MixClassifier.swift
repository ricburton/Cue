//
//  MixClassifier.swift
//  CueMac
//
//  Decides whether a long video is a music mix (DJ set, live set, sound bath)
//  rather than personal footage.
//

import AVFoundation
import Foundation
import OSLog

nonisolated private let classifierLog = Logger(subsystem: "Cue.Mac", category: "Classifier")

nonisolated enum MixClassifier {
    /// Camera, phone and screen-recording names, plus date-stamped recordings.
    private static let personalName = try! NSRegularExpression(
        pattern: #"^(IMG|VID|PXL|MVI|DSC|DSCF|GOPR|GH\d|GX\d|DJI|MOV|RPReplay|Screen Recording|Trim)[_ -]?|^\d{4}-\d{2}-\d{2}[ _-]\d{2}[.-]\d{2}"#,
        options: [.caseInsensitive])

    static func looksPersonal(name: String) -> Bool {
        personalName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    /// Music mixes play continuously at an even level; home videos have camera
    /// metadata, speech gaps and bursty ambient sound.
    /// `asset` must belong to this classification, never a cached playback asset.
    /// Nil means unavailable; it must not be persisted as a negative verdict.
    @concurrent static func isMusicMix(_ asset: AVAsset, name: String, hasLocation: Bool,
                                      timeout: TimeInterval = 45) async -> Bool? {
        guard !Task.isCancelled else { return nil }
        if hasLocation || looksPersonal(name: name) { return false }
        guard timeout.isFinite, timeout > 0, permits.acquire() else { return nil }
        let run = OwnedRun(asset)
        let work = Task.detached(priority: .utility) {
            defer { permits.release() }
            guard !Task.isCancelled else { return nil as Bool? }
            return await evaluate(run, name: name)
        }
        defer { work.cancel(); run.cancel() }
        return await withTaskCancellationHandler {
            await MacPlaybackDeadline.value(timeout: timeout, shouldContinue: { true }) {
                await work.value
            }
        } onCancel: {
            work.cancel()
            run.cancel()
        }
    }

    @concurrent private static func evaluate(_ run: OwnedRun, name: String) async -> Bool? {
        guard let camera = await hasCameraMetadata(run.asset), !run.isCancelled else { return nil }
        if camera { return false }
        guard let flow = await audioFlow(run), !run.isCancelled else {
            classifierLog.info("Audio check unavailable: \(name, privacy: .private)")
            return nil
        }
        let music = flow.active >= 0.9 && flow.variation <= 0.8
        classifierLog.info("\(music ? "Music" : "Not music") active=\(flow.active) cv=\(flow.variation): \(name, privacy: .private)")
        return music
    }

    // Keep permits until the actual worker exits, even if a framework ignores
    // cancellation. Repeated retries cannot accumulate unlimited stuck decoders.
    private static let permits = Permits()
    private final class Permits: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func acquire() -> Bool { lock.withLock { guard count < 3 else { return false }; count += 1; return true } }
        func release() { lock.withLock { count -= 1 } }
    }

    private final class OwnedRun: @unchecked Sendable {
        private struct Cleanup: @unchecked Sendable {
            let asset: AVAsset
            let reader: AVAssetReader?
            func cancel() { reader?.cancelReading(); asset.cancelLoading() }
        }
        let asset: AVAsset
        private let lock = NSLock()
        private var cancelled = false
        private var reader: AVAssetReader?
        init(_ asset: AVAsset) { self.asset = asset }
        var isCancelled: Bool { lock.withLock { cancelled } }
        func use(_ reader: AVAssetReader) -> Bool {
            lock.withLock { guard !cancelled else { return false }; self.reader = reader; return true }
        }
        func clear(_ reader: AVAssetReader) {
            lock.withLock { if self.reader === reader { self.reader = nil } }
        }
        func cancel() {
            let cleanup: Cleanup? = lock.withLock {
                guard !cancelled else { return nil }
                cancelled = true
                let current = reader
                reader = nil
                return Cleanup(asset: asset, reader: current)
            }
            guard let cleanup else { return }
            // Framework cleanup must not hold the UI or deadline continuation.
            DispatchQueue.global(qos: .utility).async { cleanup.cancel() }
        }
    }

    private static func hasCameraMetadata(_ asset: AVAsset) async -> Bool? {
        guard !Task.isCancelled, let items = try? await asset.load(.metadata) else { return nil }
        let cameraKeys: [AVMetadataIdentifier] = [
            .quickTimeMetadataMake, .quickTimeMetadataModel, .quickTimeMetadataLocationISO6709,
            .commonIdentifierMake, .commonIdentifierModel, .commonIdentifierLocation
        ]
        return items.contains { item in item.identifier.map(cameraKeys.contains) ?? false }
    }

    /// Samples six 8-second windows spread across the mix and measures 50 ms loudness frames.
    private static func audioFlow(_ run: OwnedRun) async -> (active: Float, variation: Float)? {
        let asset = run.asset
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !run.isCancelled else { return nil }
        guard let track = tracks.first else { return (0, 0) }
        guard let duration = try? await asset.load(.duration).seconds,
              duration.isFinite, duration > 60, !run.isCancelled else { return nil }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 8000
        ]
        let frameLength = 400
        var frames: [Float] = []

        for window in 0..<6 {
            guard !Task.isCancelled, !run.isCancelled else { return nil }
            let start = duration * (Double(window) + 0.5) / 6
            guard let reader = try? AVAssetReader(asset: asset) else { return nil }
            reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                           duration: CMTime(seconds: 8, preferredTimescale: 600))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            guard reader.canAdd(output), run.use(reader) else { return nil }
            defer { reader.cancelReading(); run.clear(reader) }
            reader.add(output)
            guard reader.startReading() else { return nil }

            var samples: [Float] = []
            while let buffer = output.copyNextSampleBuffer() {
                guard !Task.isCancelled, !run.isCancelled,
                      let block = CMSampleBufferGetDataBuffer(buffer) else { return nil }
                // Copy rather than read through the data pointer: a non-contiguous block buffer's
                // pointer only covers its first segment, and reading `totalLength` past it is out of bounds.
                let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
                guard count > 0 else { continue }
                guard count <= 128_000 - samples.count else { return nil }
                var chunk = [Float](repeating: 0, count: count)
                let status = chunk.withUnsafeMutableBytes {
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size, destination: $0.baseAddress!)
                }
                guard status == kCMBlockBufferNoErr, chunk.allSatisfy(\.isFinite) else { return nil }
                samples.append(contentsOf: chunk)
            }
            guard reader.status == .completed, !run.isCancelled else { return nil }
            var index = 0
            while index + frameLength <= samples.count {
                var sum: Float = 0
                for j in index..<(index + frameLength) { sum += samples[j] * samples[j] }
                guard sum.isFinite else { return nil }
                frames.append((sum / Float(frameLength)).squareRoot())
                index += frameLength
            }
        }
        guard frames.count > 100 else { return nil }

        let peak = frames.sorted()[Int(Double(frames.count) * 0.95)]
        guard peak > 0.001 else { return (0, 0) } // silent
        let active = Float(frames.filter { $0 > peak * 0.1 }.count) / Float(frames.count)
        let mean = frames.reduce(0, +) / Float(frames.count)
        var variance: Float = 0
        for frame in frames { variance += (frame - mean) * (frame - mean) }
        guard mean.isFinite, variance.isFinite else { return nil }
        let variation = (variance / Float(frames.count)).squareRoot() / max(mean, 1e-6)
        return (active, variation)
    }
}
