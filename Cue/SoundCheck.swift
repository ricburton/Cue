//
//  SoundCheck.swift
//  Cue
//
//  Evens out loudness between mixes, like Sound Check in Apple Music. YouTube and SoundCloud
//  rips vary by 6–10 dB, so going from one set to the next used to mean reaching for the
//  volume. Each mix is measured once, from a file already on the device (ten 4 s windows
//  spread across the set, RMS over all channels), and players turn loud mixes down to a
//  common level. Nothing is ever boosted (AVPlayer.volume tops out at 1) and nothing is
//  downloaded to measure. Shared by the iPhone and Mac apps.
//

import AVFoundation
import OSLog

nonisolated private let soundCheckLog = Logger(subsystem: "Cue", category: "SoundCheck")

extension Notification.Name {
    /// Sound Check was switched on or off: players re-apply their volume.
    nonisolated static let cueSoundCheckChanged = Notification.Name("CueSoundCheckChanged")
}

nonisolated enum SoundCheck {
    /// Settings toggle (on by default).
    static let enabledKey = "soundCheckEnabled"
    private static let levelsKey = "soundCheckLevels"
    /// Mixes measured louder than this are turned down to it (dBFS RMS).
    static let targetLevel: Float = -16
    /// Never turn a mix down by more than this, whatever the measurement says.
    private static let maximumCut: Float = -9
    /// Stored for files that can't be measured (no audio, under a minute, silent,
    /// unreadable), so they aren't decoded again on every play. Plays at full volume.
    private static let unmeasurable: Float = 1_000
    private static let measuredAtKey = "soundCheckMeasuredAt"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// The measured level of a mix, if it has been measured.
    static func level(for identifier: String) -> Float? {
        let levels = UserDefaults.standard.dictionary(forKey: levelsKey) as? [String: Double]
        return levels?[MomentsMediaIdentity.canonicalIdentifier(identifier)].map(Float.init)
    }

    /// Player volume for a mix: 1 when off, unmeasured, or already at or below the target.
    static func volume(for identifier: String) -> Float {
        guard isEnabled, let level = level(for: identifier) else { return 1 }
        return volume(forLevel: level)
    }

    static func volume(forLevel level: Float) -> Float {
        guard level < unmeasurable else { return 1 }
        let cut = min(0, max(targetLevel - level, maximumCut))
        return pow(10, cut / 20)
    }

    /// Measures a local file once and remembers it. Returns the volume to use, or nil when
    /// it can't be measured (not a local file, no audio track, unreadable).
    static func prepare(identifier: String, url: URL) async -> Float? {
        guard isEnabled, url.isFileURL else { return nil }
        if level(for: identifier) != nil { return volume(for: identifier) }
        guard let measured = await measure(url: url) else {
            store(unmeasurable, for: identifier)
            soundCheckLog.info("Can't measure \(identifier, privacy: .public); plays at full volume")
            return nil
        }
        store(measured, for: identifier)
        soundCheckLog.info("Measured \(identifier, privacy: .public): \(measured, format: .fixed(precision: 1)) dB → volume \(volume(forLevel: measured), format: .fixed(precision: 2))")
        return volume(for: identifier)
    }

    /// Sets a player's volume for a mix now, and measures it in the background if needed
    /// (applied only if the player is still on the same item by then).
    @MainActor static func apply(to player: AVPlayer, identifier: String, localURL: URL?) {
        player.volume = volume(for: identifier)
        guard level(for: identifier) == nil, let localURL, let item = player.currentItem else { return }
        Task { [weak player] in
            guard let gain = await prepare(identifier: identifier, url: localURL),
                  let player, player.currentItem === item else { return }
            // A fade in progress reads the new level itself; don't jump ahead of it.
            if !PlaybackFade.isFading(player) { player.volume = gain }
        }
    }

    private static func store(_ level: Float, for identifier: String) {
        let key = MomentsMediaIdentity.canonicalIdentifier(identifier)
        var levels = UserDefaults.standard.dictionary(forKey: levelsKey) as? [String: Double] ?? [:]
        var measuredAt = UserDefaults.standard.dictionary(forKey: measuredAtKey) as? [String: Double] ?? [:]
        levels[key] = Double(level)
        measuredAt[key] = Date().timeIntervalSince1970
        // Bounded: past 600 mixes, forget the ones measured longest ago.
        while levels.count > 600, let oldest = levels.keys.min(by: { (measuredAt[$0] ?? 0) < (measuredAt[$1] ?? 0) }) {
            levels.removeValue(forKey: oldest)
            measuredAt.removeValue(forKey: oldest)
        }
        UserDefaults.standard.set(levels, forKey: levelsKey)
        UserDefaults.standard.set(measuredAt, forKey: measuredAtKey)
    }

    /// RMS level in dBFS over ten 4 s windows from 10% to 90% of the file (skipping intros
    /// and outros). Silence-only windows are ignored so a quiet break doesn't skew a set.
    @concurrent static func measure(url: URL) async -> Float? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 60 else { return nil }
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM,
                                       AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true,
                                       AVLinearPCMIsNonInterleaved: false,
                                       AVLinearPCMIsBigEndianKey: false]
        var total: Double = 0
        var count: Double = 0
        for index in 0..<10 {
            let start = duration * (0.1 + 0.8 * Double(index) / 9)
            guard let reader = try? AVAssetReader(asset: asset) else { return nil }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return nil }
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(seconds: min(start, duration - 5), preferredTimescale: 600),
                                           duration: CMTime(seconds: 4, preferredTimescale: 600))
            guard reader.startReading() else { continue }
            var windowTotal: Double = 0
            var windowCount: Double = 0
            while let buffer = output.copyNextSampleBuffer() {
                guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
                let length = CMBlockBufferGetDataLength(block)
                let sampleCount = length / 4
                var samples = [Float](repeating: 0, count: sampleCount)
                // Copy out: a block buffer need not be contiguous.
                guard samples.withUnsafeMutableBytes({ bytes in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: sampleCount * 4, destination: bytes.baseAddress!)
                }) == kCMBlockBufferNoErr else { continue }
                for sample in samples { windowTotal += Double(sample * sample) }
                windowCount += Double(sampleCount)
            }
            reader.cancelReading()
            // Skip near-silent windows (below about −50 dBFS).
            if windowCount > 0, windowTotal / windowCount > 1e-5 {
                total += windowTotal
                count += windowCount
            }
            if Task.isCancelled { return nil }
        }
        guard count > 0 else { return nil }
        return Float(10 * log10(total / count))
    }
}

/// Eases the next mix in when one follows another on its own, so a set doesn't start at full
/// volume straight after the last one's applause. The target is re-read on every step, so a
/// Sound Check measurement or a volume change during the fade is respected. Stops if the
/// player moves to another item.
enum PlaybackFade {
    /// Set just before a player moves on to the next mix by itself; the next player to start
    /// fades in (and clears it). Views are recreated on a mix change, so this bridges them.
    @MainActor static var fadeNextStart = false

    /// Fades in progress, by player: a newer fade (or `cancel`) takes over from an older one.
    @MainActor private static var active: [ObjectIdentifier: UUID] = [:]

    @MainActor static func isFading(_ player: AVPlayer) -> Bool { active[ObjectIdentifier(player)] != nil }

    /// Stops a fade-in where it is (e.g. the sleep timer starts fading out instead).
    @MainActor static func cancel(_ player: AVPlayer) { active[ObjectIdentifier(player)] = nil }

    @MainActor static func fadeIn(_ player: AVPlayer, duration: TimeInterval = 3, target: @escaping @MainActor () -> Float) {
        guard let item = player.currentItem else { return }
        let key = ObjectIdentifier(player)
        let token = UUID()
        active[key] = token
        player.volume = 0
        Task { @MainActor [weak player] in
            defer { if active[key] == token { active[key] = nil } }
            let steps = 15
            for step in 1...steps {
                try? await Task.sleep(for: .seconds(duration / Double(steps)))
                guard active[key] == token, let player, player.currentItem === item else { return }
                player.volume = target() * Float(step) / Float(steps)
            }
        }
    }
}
