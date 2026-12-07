//
//  MacNowPlaying.swift
//  CueMac
//
//  Control Center / media keys / AirPods: Now Playing info and remote commands for MacPlayer.
//  Transport skips jump six minutes; named moments remain in the Playback menu.
//

import AppKit
import MediaPlayer

@MainActor
final class MacNowPlaying {
    private weak var player: MacPlayer?
    private var targets: [(MPRemoteCommand, Any)] = []
    private var artworkMixID: String?

    init(player: MacPlayer) {
        self.player = player
    }

    /// Commands are registered only while a mix is open, so media keys fall through to
    /// other apps (Music, browsers) when Cue has nothing to play.
    private func registerCommands() {
        guard targets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ handler: @escaping @MainActor (MacPlayer, MPRemoteCommandEvent) -> Bool) {
            command.isEnabled = true
            let target = command.addTarget(handler: Self.onMain { [weak self] event in
                guard let player = self?.player, player.mix != nil else { return .noActionableNowPlayingItem }
                return handler(player, event) ? .success : .commandFailed
            })
            targets.append((command, target))
        }
        add(center.playCommand) { player, _ in player.play(); return true }
        add(center.pauseCommand) { player, _ in player.pause(); return true }
        add(center.togglePlayPauseCommand) { player, _ in player.togglePlay(); return true }
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: MacPlayer.skipInterval)]
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: MacPlayer.skipInterval)]
        add(center.skipForwardCommand) { player, _ in player.skip(by: MacPlayer.skipInterval); return true }
        add(center.skipBackwardCommand) { player, _ in player.skip(by: -MacPlayer.skipInterval); return true }
        add(center.nextTrackCommand) { player, _ in player.skip(by: MacPlayer.skipInterval); return true }
        add(center.previousTrackCommand) { player, _ in player.skip(by: -MacPlayer.skipInterval); return true }
        add(center.changePlaybackPositionCommand) { player, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            player.seek(to: event.positionTime)
            return true
        }
    }

    /// Built outside the main actor so the closures aren't inferred @MainActor (MediaPlayer may
    /// call them on another thread, which would trip the runtime isolation check).
    nonisolated private static func onMain(
        _ body: @escaping @MainActor (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus
    ) -> (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        { event in
            if Thread.isMainThread { return MainActor.assumeIsolated { body(event) } }
            return DispatchQueue.main.sync { MainActor.assumeIsolated { body(event) } }
        }
    }

    /// Gradient (stable per mix, same hash as `Artwork`) with a waveform and the title.
    nonisolated static func generatedCover(seed: String, title: String, side: CGFloat = 600) -> NSImage {
        let hash = seed.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        let hue = CGFloat(hash % 360) / 360
        let first = NSColor(hue: hue, saturation: 0.55, brightness: 0.45, alpha: 1)
        let second = NSColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.25, alpha: 1)
        return NSImage(size: NSSize(width: side, height: side), flipped: true) { rect in
            NSGradient(starting: first, ending: second)?.draw(in: rect, angle: 45)
            let label = title.components(separatedBy: " - ").first ?? title
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            (label as NSString).draw(with: NSRect(x: side * 0.08, y: side * 0.08, width: side * 0.84, height: side * 0.5),
                                     options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                     attributes: [.font: NSFont.systemFont(ofSize: side * 0.11, weight: .heavy),
                                                  .foregroundColor: NSColor.white.withAlphaComponent(0.92),
                                                  .paragraphStyle: paragraph])
            if let wave = NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: side * 0.35, weight: .light)) {
                wave.draw(in: NSRect(x: side * 0.5, y: side * 0.55, width: side * 0.42, height: side * 0.35),
                          from: .zero, operation: .sourceOver, fraction: 0.18)
            }
            return true
        }
    }

    nonisolated private static func artwork(_ image: NSImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func unregisterCommands() {
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets.removeAll()
    }

    /// Full refresh; call on open, play/pause, seek and duration changes. The system
    /// extrapolates elapsed time from the rate, so no per-tick updates are needed.
    func update(library: MacLibrary? = nil) {
        let center = MPNowPlayingInfoCenter.default()
        guard let player, let mix = player.mix else {
            center.nowPlayingInfo = nil
            center.playbackState = .stopped
            artworkMixID = nil
            unregisterCommands()
            return
        }
        registerCommands()
        var info = center.nowPlayingInfo ?? [:]
        if artworkMixID != mix.id { info.removeValue(forKey: MPMediaItemPropertyArtwork) }
        info[MPMediaItemPropertyTitle] = mix.title
        // The named moment playing now reads better than the source ("Photos") when there is one.
        info[MPMediaItemPropertyArtist] = player.currentMoment ?? mix.sourceName
        info[MPMediaItemPropertyPlaybackDuration] = player.duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = player.currentTime
        info[MPNowPlayingInfoPropertyPlaybackRate] = player.isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyMediaType] = mix.hasVideo ? MPNowPlayingInfoMediaType.video.rawValue
                                                               : MPNowPlayingInfoMediaType.audio.rawValue
        center.nowPlayingInfo = info
        center.playbackState = player.isPlaying ? .playing : .paused

        if let library, artworkMixID != mix.id {
            artworkMixID = mix.id
            let id = mix.id
            Task { [weak self] in
                // Audio-only mixes have no frame: use a cover generated from the mix.
                let image = await library.thumbnail(for: mix) ?? Self.generatedCover(seed: mix.id, title: mix.title)
                guard self?.player?.mix?.id == id else { return }
                let artwork = Self.artwork(image)
                var current = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
                current[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = current
            }
        }
    }
}
