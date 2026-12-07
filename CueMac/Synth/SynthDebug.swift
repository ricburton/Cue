//
//  SynthDebug.swift
//  CueMac
//
//  DEBUG-only hooks for checking the synth inside the running app without
//  touching the UI (the app can stay in the background):
//
//    CUE_MAC_AUTOPLAY=<mix id, file path, or title fragment>  open that mix on launch
//    CUE_MAC_AUTOPLAY_START=<seconds>                          start position
//    CUE_SYNTH_SNAPSHOTS=<seconds>                             save the synth's frame every N s to
//                                                              <container tmp>/SynthSnapshots/
//    CUE_SYNTH_CYCLE=1                                         step to the next visual after each snapshot
//    CUE_MAC_SILENT=1                                          mute the autoplayed mix (analysis still runs)
//    CUE_MAC_PLAYBACK_REPORT=1                                 record 90 s of playback health in the app's temp folder
//    CUE_MAC_PLAYBACK_REPORT_SECONDS=720                       override the recording length
//
//  e.g. open -g --env CUE_MAC_AUTOPLAY="Le Youth" --env CUE_SYNTH_SNAPSHOTS=8 Cue.app
//

#if DEBUG
import AppKit
import AVFoundation
import Metal

enum SynthDebug {
    static let environment = ProcessInfo.processInfo.environment

    static var snapshotInterval: Double? { environment["CUE_SYNTH_SNAPSHOTS"].flatMap(Double.init) }

    static var cyclesVisuals: Bool { environment["CUE_SYNTH_CYCLE"] == "1" }

    /// Snapshot runs happen in the background; without this App Nap throttles their timer to a crawl.
    static let snapshotActivity: NSObjectProtocol? = snapshotInterval == nil ? nil
        : ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                reason: "Synth snapshot run")

    static var snapshotFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SynthSnapshots", isDirectory: true)
    }

    /// Opens the requested mix once the library has loaded.
    static func autoplay(library: MacLibrary, player: MacPlayer) async {
        guard let query = environment["CUE_MAC_AUTOPLAY"], !query.isEmpty else { return }
        let start = environment["CUE_MAC_AUTOPLAY_START"].flatMap(Double.init)
        for _ in 0..<120 {
            if let mix = library.mix(withID: query) ?? library.mix(withID: "file:" + query)
                ?? library.allMedia.first(where: { $0.title.localizedCaseInsensitiveContains(query) }) {
                synthLog.info("Autoplay \(mix.title) at \(start ?? 0)")
                if environment["CUE_MAC_SILENT"] == "1" { player.player.isMuted = true }
                await player.open(mix, at: start, library: library)
                if environment["CUE_MAC_PLAYBACK_REPORT"] == "1" {
                    await recordPlayback(player)
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        synthLog.error("Autoplay found no mix matching \(query)")
    }

    /// Passive integration evidence from the actual window's player, including pauses and seeks
    /// performed through the UI. Opt-in only; never reads or modifies a second media item.
    private static func recordPlayback(_ model: MacPlayer) async {
        let started = ProcessInfo.processInfo.systemUptime
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("CuePlaybackReport.json")
        let seconds = min(3600, max(1, environment["CUE_MAC_PLAYBACK_REPORT_SECONDS"].flatMap(Double.init) ?? 90))
        var stalls = 0
        let observer = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.playbackStalledNotification, object: model.player.currentItem, queue: .main
        ) { _ in MainActor.assumeIsolated { stalls += 1 } }
        defer { NotificationCenter.default.removeObserver(observer) }
        var samples: [[String: Any]] = []
        while ProcessInfo.processInfo.systemUptime - started < seconds {
            guard !Task.isCancelled, let item = model.player.currentItem else { break }
            samples.append([
                "elapsed": ProcessInfo.processInfo.systemUptime - started,
                "position": model.player.currentTime().seconds,
                "rate": model.player.rate,
                "intentToPlay": model.isPlaying,
                "seeking": model.playbackIsSeeking,
                "stallNotifications": stalls,
                "status": model.player.timeControlStatus.rawValue,
                "waiting": model.player.reasonForWaitingToPlay?.rawValue ?? "",
                "bufferEmpty": item.isPlaybackBufferEmpty,
                "error": item.error?.localizedDescription ?? model.errorMessage ?? ""
            ])
            // Keep diagnostic disk writes off the per-frame path: sample four times
            // a second, checkpoint every five seconds, and flush once at the end.
            if samples.count % 20 == 1,
               let data = try? JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: url, options: .atomic)
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if let data = try? JSONSerialization.data(withJSONObject: samples, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
        synthLog.info("Playback report: \(url.path, privacy: .public)")
    }

    /// Reads a finished drawable copy back and writes it as PNG with a log line of engine state.
    static func writeSnapshot(_ texture: MTLTexture, index: Int, note: String) {
        let width = texture.width, height = texture.height, bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        texture.getBytes(&bytes, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return }
        try? FileManager.default.createDirectory(at: snapshotFolder, withIntermediateDirectories: true)
        let url = snapshotFolder.appendingPathComponent(String(format: "snap-%03d.png", index))
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        synthLog.info("Snapshot \(url.path, privacy: .public) · \(note, privacy: .public)")
    }
}
#endif
