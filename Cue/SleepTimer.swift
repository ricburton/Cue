//
//  SleepTimer.swift
//  Cue
//
//  App-wide sleep timer for falling asleep to a mix: after N minutes, or at the end of the
//  current mix, playback fades out over 10 s and pauses. Whichever player is active (the
//  full audio or video player, or the background NowPlayingSession) listens for
//  `.cueSleepTimerFired`; "end of mix" is consumed by the player that reaches the end.
//

import AVFoundation
import AVKit
import UIKit
import Combine
import OSLog
import SwiftUI

private let sleepLog = Logger(subsystem: "Cue", category: "SleepTimer")

extension Notification.Name {
    static let cueSleepTimerFired = Notification.Name("CueSleepTimerFired")
}

@MainActor
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()

    enum Mode: Equatable {
        case at(Date)
        case endOfMix
        /// When the playhead of this mix reaches the next named moment (the track ends).
        case endOfTrack(mix: String, at: TimeInterval)
    }

    @Published private(set) var mode: Mode?
    private var task: Task<Void, Never>?

    static let choices = [15, 30, 45, 60, 90]

    func start(minutes: Int) {
        cancel()
        let deadline = Date().addingTimeInterval(TimeInterval(minutes * 60))
        mode = .at(deadline)
        sleepLog.info("Sleep timer: \(minutes) min")
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(deadline.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            self?.fire()
        }
    }

    func startEndOfMix() {
        cancel()
        mode = .endOfMix
        sleepLog.info("Sleep timer: end of this mix")
    }

    /// Stops when the current track (named moment) ends: position-based, so pausing is fine.
    func startEndOfTrack(identifier: String, at time: TimeInterval) {
        cancel()
        mode = .endOfTrack(mix: MomentsMediaIdentity.canonicalIdentifier(identifier), at: time)
        sleepLog.info("Sleep timer: end of this track at \(time, format: .fixed(precision: 0)) s")
    }

    private var lastTrackTime: TimeInterval?

    /// Called by players on each tick while playing. Fires when playback runs into the track's
    /// end. Skipping past it, or playing another mix, cancels the timer instead: the listener
    /// has moved on.
    func checkTrackEnd(identifier: String, time: TimeInterval) {
        guard case .endOfTrack(let mix, let end) = mode else { return }
        guard mix == MomentsMediaIdentity.canonicalIdentifier(identifier) else {
            sleepLog.info("Sleep timer: another mix started; end-of-track timer off")
            cancel()
            return
        }
        defer { lastTrackTime = time }
        guard time >= end - 0.5 else { return }
        if let previous = lastTrackTime, previous < end - 0.5, time - previous < 2.5 {
            fire()
        } else {
            sleepLog.info("Sleep timer: skipped past the track's end; timer off")
            cancel()
        }
    }

    /// Highlights is about to jump: that isn't the listener skipping. Reaching or passing the
    /// track's end that way counts as the track ending.
    func noteJump(identifier: String, to time: TimeInterval) {
        guard case .endOfTrack(let mix, let end) = mode, mix == MomentsMediaIdentity.canonicalIdentifier(identifier) else { return }
        if time >= end - 0.5 { fire() } else { lastTrackTime = time }
    }

    func cancel() {
        task?.cancel()
        task = nil
        mode = nil
        lastTrackTime = nil
    }

    /// Called by a player that just reached the end of its mix: true means stop, don't advance.
    func consumeEndOfMix() -> Bool {
        guard mode == .endOfMix else { return false }
        mode = nil
        sleepLog.info("Sleep timer: stopping at the end of the mix")
        return true
    }

    private func fire() {
        mode = nil
        task = nil
        sleepLog.info("Sleep timer fired")
        NotificationCenter.default.post(name: .cueSleepTimerFired, object: nil)
    }

    /// Bumped by `interruptFade()`: a fade in progress sees it, restores the volume and stops.
    private var fadeGeneration = 0

    /// The listener took over (play/pause, reopened the player): abandon any fade.
    func interruptFade() { fadeGeneration += 1 }

    /// Lowers the volume over `duration`, pauses, then restores the volume for next time.
    /// Interrupted fades restore the volume and leave playback as the listener set it.
    static func fadeOutAndPause(_ player: AVPlayer, duration: TimeInterval = 10, then: (() -> Void)? = nil) {
        PlaybackFade.cancel(player) // a mix still fading in: fade out from where it is
        let start = player.volume
        let generation = shared.fadeGeneration
        Task { @MainActor in
            let steps = 20
            for step in 1...steps {
                try? await Task.sleep(for: .seconds(duration / Double(steps)))
                guard shared.fadeGeneration == generation else { player.volume = start; return }
                player.volume = start * Float(steps - step) / Float(steps)
            }
            player.pause()
            player.volume = start
            then?()
        }
    }
}

/// Moon button with the timer choices; shows the minutes left while one is set.
struct SleepTimerButton: View {
    @ObservedObject private var timer = SleepTimer.shared
    var tint: Color = .white
    /// The mix playing and where its current track ends (the next named moment), if known.
    var trackEnd: (identifier: String, time: TimeInterval)? = nil

    var body: some View {
        Menu {
            if timer.mode != nil {
                Button("Turn Off Timer", systemImage: "moon.zzz", role: .destructive) { timer.cancel() }
                Divider()
            }
            ForEach(SleepTimer.choices, id: \.self) { minutes in
                Button(minutes < 60 ? "\(minutes) minutes" : minutes == 60 ? "1 hour" : "1½ hours") {
                    timer.start(minutes: minutes)
                }
            }
            if let trackEnd {
                Button("End of This Track") { timer.startEndOfTrack(identifier: trackEnd.identifier, at: trackEnd.time) }
            }
            Button("End of This Mix") { timer.startEndOfMix() }
        } label: {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                HStack(spacing: 4) {
                    Image(systemName: timer.mode == nil ? "moon" : "moon.fill")
                    if case .at(let deadline) = timer.mode {
                        Text("\(max(1, Int(ceil(deadline.timeIntervalSince(context.date) / 60)))) min")
                            .font(.caption.monospacedDigit().weight(.semibold))
                    } else if timer.mode == .endOfMix {
                        Text("End").font(.caption.weight(.semibold))
                    } else if case .endOfTrack = timer.mode {
                        Text("Track").font(.caption.weight(.semibold))
                    }
                }
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(tint.opacity(timer.mode == nil ? 0.8 : 1))
                .padding(.horizontal, 12)
                .frame(minWidth: 44, minHeight: 44)
                .background(Capsule().fill(.ultraThinMaterial).opacity(0.6))
            }
        }
        .accessibilityLabel(timer.mode == nil ? "Sleep timer" : "Sleep timer on")
    }
}

/// System AirPlay / Bluetooth output picker.
struct RoutePickerButton: UIViewRepresentable {
    var tint: UIColor = .white

    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = tint.withAlphaComponent(0.8)
        view.activeTintColor = .systemPink
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
