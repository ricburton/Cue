#if DEBUG && targetEnvironment(simulator)
import Foundation
import AVFoundation

/// Opt-in, isolated-Simulator integration probe. Never enabled in device/release builds.
@MainActor
enum CatalogPlaybackProbe {
    private static var ran = false
    static func runIfRequested() async {
        guard !ran, let identifier = ProcessInfo.processInfo.environment["CUE_MEDIA_PROBE"] else { return }
        ran = true
        let diagnostics = CatalogTransferDiagnostics.shared
        diagnostics.record("probe.entered", ["itemID": identifier])
        let transfer = CatalogMediaTransfer.shared
        var report: [String: Any] = ["id": identifier, "simulatorOnly": true]
        let start = Date()
        let monotonicStart = ProcessInfo.processInfo.systemUptime
        let noSeek = ProcessInfo.processInfo.environment["CUE_MEDIA_PROBE_NO_SEEK"] == "1"
        report["seekSuppressed"] = noSeek
        diagnostics.record("probe.start", ["itemID": identifier, "noSeek": noSeek])
        guard let item = MediaCatalogStore.shared.items.first(where: { $0.id == identifier }) else {
            write(["error":"Probe item missing from catalog", "id":identifier]); return
        }
        report["localBefore"] = transfer.localURL(for: item) != nil
        diagnostics.record("probe.selection", ["itemID": item.id, "localBefore": report["localBefore"] as? Bool ?? false])
        transfer.startSaving(item)
        transfer.startSaving(item) // duplicate first taps must coalesce.
        let playerItem = transfer.playerItem(for: item)
        report["playerUsesLocalFile"] = (playerItem.asset as? AVURLAsset)?.url.isFileURL ?? false
        let player = CuePlaybackPlayer(playerItem: playerItem)
        player.automaticallyWaitsToMinimizeStalling = false
        let readyObservation = playerItem.observe(\.status, options: [.initial, .new]) { observed, _ in
            diagnostics.record(observed.status == .readyToPlay ? "player.ready" : "player.itemStatus",
                               ["status": observed.status.rawValue])
        }
        let controlObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { observed, _ in
            diagnostics.record(observed.timeControlStatus == .playing ? "player.playing" : "player.timeControlStatus",
                               ["status": observed.timeControlStatus.rawValue,
                                "waitingReason": observed.reasonForWaitingToPlay?.rawValue ?? ""])
        }
        defer {
            readyObservation.invalidate()
            controlObservation.invalidate()
        }
        diagnostics.record("player.playInvoked")
        player.play()
        var observedPlaying = false
        var seekStarted = false
        let stopAfter = Double(ProcessInfo.processInfo.environment["CUE_MEDIA_PROBE_STOP_AFTER"] ?? "0") ?? 0
        while Date().timeIntervalSince(start) < 90 {
            let time = player.currentTime().seconds
            if !observedPlaying, time.isFinite, time > 0.05 {
                observedPlaying = true
                report["firstPlaybackSeconds"] = Date().timeIntervalSince(start)
                report["firstPlaybackMonotonicSeconds"] = ProcessInfo.processInfo.systemUptime - monotonicStart
                diagnostics.record("probe.playbackAdvanced", ["playbackTime": time, "elapsedMonotonicSeconds": ProcessInfo.processInfo.systemUptime - monotonicStart])
                report["savedAtFirstPlayback"] = transfer.localURL(for: item) != nil
                report["muted"] = player.isMuted && player.volume == 0
            }
            if observedPlaying && !seekStarted && !noSeek {
                seekStarted = true
                let target = min(item.duration * 0.8, item.duration - 2)
                diagnostics.record("probe.seekInvoked", ["target": target])
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                    diagnostics.record("probe.seekCompletion", ["finished": finished])
                }
                for _ in 0..<100 {
                    if abs(player.currentTime().seconds - target) < 2 { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                report["seekPosition"] = player.currentTime().seconds
            }
            if let state = transfer.states[item.id] {
                report["progress"] = state.progress
                report["phase"] = String(describing: state.phase)
                report["downloadedBytes"] = state.downloadedBytes
                if let error = state.errorMessage { report["transferError"] = error } else { report.removeValue(forKey: "transferError") }
            }
            if let error = player.currentItem?.error { report["playbackError"] = error.localizedDescription }
            if observedPlaying && transfer.localURL(for: item) != nil { break }
            if stopAfter > 0 && Date().timeIntervalSince(start) > stopAfter { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        report["elapsedSeconds"] = Date().timeIntervalSince(start)
        report["played"] = observedPlaying
        report["localAfter"] = transfer.localURL(for: item) != nil
        report["localFile"] = transfer.localURL(for: item)?.lastPathComponent
        if let error = player.currentItem?.error { report["playbackError"] = error.localizedDescription }
        diagnostics.record("probe.finished", ["played": observedPlaying, "elapsedMonotonicSeconds": ProcessInfo.processInfo.systemUptime - monotonicStart])
        player.pause()
        write(report)
    }

    private static func write(_ report: [String: Any]) {
        var report = report
        report["transferTrace"] = CatalogTransferDiagnostics.shared.snapshot()
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("catalog-probe.json")
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
#endif
