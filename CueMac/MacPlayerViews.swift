//
//  MacPlayerViews.swift
//  CueMac
//
//  Full-bleed player: auto-hiding gradient controls (Hulu/TIDAL), a scrubber
//  segmented by moments with frame previews, and a moments side panel
//  (Frame.io/Skillshare chapter list).
//

import AppKit
import AVKit
import SwiftUI

struct MacPlayerScreen: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    @AppStorage("macShowMomentsPanel") private var showPanel = true
    @State private var controlsVisible = true
    @State private var hoveringControls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var hideDeadline = HideDeadline()

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                Color.black
                PlayerSurface(player: player.player)
                    .allowsHitTesting(false)

                // Only the picture handles surface clicks. Transport buttons and the
                // scrubber must never also trigger the parent's play/pause gesture.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { NSApp.keyWindow?.toggleFullScreen(nil) }
                    .onTapGesture { player.togglePlay(); revealControls() }

                // Only confirmed audio-only playback gets a visualisation layer.
                if let mix = player.mix, player.canShowVisualizations {
                    SynthLayer(player: player.player, mixID: mix.id, mixTitle: mix.title, chromeVisible: controlsVisible)
                }

                statusOverlay

                if let upNext = player.upNext {
                    UpNextCard(mix: upNext.mix, startsAt: upNext.startsAt)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(.trailing, 28)
                        .padding(.bottom, 140)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                if let state = player.trackID {
                    TrackIDCard(state: state)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 76)
                        .padding(.trailing, 20)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }

                if let toast = player.toast {
                    ToastPill(text: toast)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 76)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                VStack(spacing: 0) {
                    TopBar(showPanel: $showPanel)
                        .onHover { hoveringControls = $0 }
                    Spacer(minLength: 0)
                    BottomControls(showPanel: $showPanel)
                        .onHover { hoveringControls = $0 }
                }
                .opacity(controlsVisible ? 1 : 0)
                .allowsHitTesting(controlsVisible)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active = phase { revealControls() }
            }
            .animation(.easeInOut(duration: 0.25), value: controlsVisible)
            .animation(.spring(duration: 0.3), value: player.toast)
            .animation(.spring(duration: 0.3), value: player.trackID)
            .animation(.spring(duration: 0.35), value: player.upNext?.mix.id)

            if showPanel {
                MomentsPanel(clock: player.clock)
                    .frame(width: 300)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showPanel)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .ignoresSafeArea()
        .toolbar(.hidden, for: .windowToolbar)
        .navigationTitle(player.mix?.title ?? "Cue")
        .onChange(of: player.isPlaying) { _, playing in
            if playing { scheduleHide() } else { revealControls(autoHide: false) }
        }
        .onDisappear { cancelHide(); NSCursor.setHiddenUntilMouseMoves(false) }
    }

    @ViewBuilder private var statusOverlay: some View {
        if let download = player.download {
            VStack(spacing: 14) {
                Image(systemName: "icloud.and.arrow.down").font(.system(size: 40, weight: .light))
                Text("Downloading from iCloud").font(.title3.weight(.semibold))
                if let fraction = download {
                    ProgressView(value: fraction).frame(width: 260).tint(.white)
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .foregroundStyle(.white)
            .padding(32)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        } else if player.isLoading {
            ProgressView().controlSize(.large)
        } else if let error = player.errorMessage {
            ContentUnavailableView {
                Label("Can’t play", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Retry") {
                    guard let mix = player.mix else { return }
                    Task { await player.open(mix, at: player.currentTime, library: library) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func revealControls(autoHide: Bool = true) {
        if !controlsVisible { controlsVisible = true }
        if autoHide { scheduleHide() } else { cancelHide() }
    }

    private func cancelHide() {
        hideDeadline.generation += 1
        hideDeadline.running = false
        hideTask?.cancel()
        hideTask = nil
    }

    /// Mouse moves arrive ~60×/s; each just pushes the deadline back (a plain reference, so no
    /// redraw) instead of cancelling and creating a Task.
    private func scheduleHide() {
        hideDeadline.date = Date().addingTimeInterval(2.5)
        guard !hideDeadline.running else { return }
        hideDeadline.running = true
        hideDeadline.generation += 1
        let generation = hideDeadline.generation
        let deadline = hideDeadline
        hideTask = Task {
            defer { if deadline.generation == generation { deadline.running = false } }
            while !Task.isCancelled {
                let wait = hideDeadline.date.timeIntervalSinceNow
                if wait <= 0 { break }
                try? await Task.sleep(for: .seconds(wait))
            }
            guard !Task.isCancelled, player.isPlaying, !hoveringControls, player.download == nil else { return }
            controlsVisible = false
            NSCursor.setHiddenUntilMouseMoves(true)
        }
    }
}

private final class HideDeadline {
    var date = Date.distantPast
    var running = false
    var generation = 0
}

// MARK: - Up next

private struct UpNextCard: View {
    @EnvironmentObject private var library: MacLibrary
    @EnvironmentObject private var player: MacPlayer
    let mix: MacMix
    let startsAt: Date
    @State private var image: NSImage?

    var body: some View {
        HStack(spacing: 14) {
            Artwork(image: image, seed: mix.id)
                .frame(width: 128, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text("Up next in")
                    Text(timerInterval: Date()...max(startsAt, Date()), countsDown: true)
                        .monospacedDigit()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.7))
                Text(mix.title).font(.headline).lineLimit(2)
                HStack(spacing: 8) {
                    Button("Play Now") { player.playUpNext() }
                        .keyboardShortcut(.return, modifiers: [])
                    Button("Cancel") { player.cancelUpNext() }
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
            .frame(width: 220, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 6)
        .task(id: mix.id) { image = await library.thumbnail(for: mix) }
    }
}

// MARK: - AVPlayerView

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PassivePlayerView {
        let view = PassivePlayerView()
        view.player = player
        view.controlsStyle = .none
        // MacNowPlaying owns the system transport. AVKit's second controller
        // must not also publish or react to that same Now Playing session.
        view.updatesNowPlayingInfoCenter = false
        // This is a playback surface; paused-frame text inspection creates its
        // own interactive layer and can issue additional transport commands.
        view.allowsVideoFrameAnalysis = false
        view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = true
        return view
    }

    func updateNSView(_ view: PassivePlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// Keeps keyboard shortcuts flowing to the Playback menu instead of AVKit.
final class PassivePlayerView: AVPlayerView {
    override var acceptsFirstResponder: Bool { false }
}

// MARK: - Top bar

private struct TopBar: View {
    @EnvironmentObject private var player: MacPlayer
    @Binding var showPanel: Bool

    static func sleepLabel(_ sleep: MacPlayer.SleepTimer, now: Date) -> String {
        switch sleep {
        case .at(let deadline): return "\(max(1, Int(ceil(deadline.timeIntervalSince(now) / 60)))) min"
        case .endOfMix: return "End of mix"
        case .endOfTrack: return "End of track"
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            GlassIconButton(symbol: "chevron.left", help: "Back to library, keep playing (Esc)") { player.isMinimized = true }

            VStack(alignment: .leading, spacing: 2) {
                Text(player.mix?.title ?? "")
                    .font(.headline)
                    .lineLimit(1)
                Text(player.mix.map { "\($0.sourceName) · \(formatClock(player.duration > 0 ? player.duration : $0.duration))" } ?? "")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                if let moment = player.currentMoment {
                    Label(moment, systemImage: "music.note")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.pink)
                        .lineLimit(1)
                        .help("The named moment playing now")
                }
            }
            Spacer()
            if let sleep = player.sleepTimer {
                // The sleep timer is set: show it, tap to turn it off.
                Button { player.cancelSleepTimer() } label: {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Label(Self.sleepLabel(sleep, now: context.date), systemImage: "moon.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(.white.opacity(0.14), in: Capsule())
                    }
                }
                .buttonStyle(.plain)
                .help("Sleep timer on. Click to turn it off.")
            }
            GlassIconButton(symbol: "shazam.logo", help: "What's this track? (I)") { player.identifyTrack() }
            GlassIconButton(symbol: showPanel ? "sidebar.trailing" : "heart.text.square", help: "Moments panel") {
                showPanel.toggle()
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 84) // clear the traffic lights
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 40)
        .background(LinearGradient(colors: [.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom))
    }
}

// MARK: - Bottom controls

private struct BottomControls: View {
    @EnvironmentObject private var player: MacPlayer
    @Binding var showPanel: Bool
    @State private var volume: Double = 1

    var body: some View {
        VStack(spacing: 14) {
            MomentScrubber(clock: player.clock)
                .frame(height: 34)

            HStack(spacing: 20) {
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 26))
                        .frame(width: 32)
                }
                .buttonStyle(.plain)
                .help("Play/Pause (Space)")

                skipButton(forward: false)
                skipButton(forward: true)
                transport("backward.end.fill", "Previous moment ([)") { player.previousMoment() }
                transport("forward.end.fill", "Next moment (])") { player.nextMoment() }

                HStack(spacing: 8) {
                    Image(systemName: volume == 0 ? "speaker.slash.fill" : volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 14))
                        .frame(width: 20)
                        .onTapGesture { volume = volume == 0 ? 1 : 0 }
                    Slider(value: $volume, in: 0...1)
                        .controlSize(.mini)
                        .frame(width: 90)
                        .tint(.white)
                }

                ClockLabel(clock: player.clock, duration: player.duration)

                Spacer()

                Button { player.toggleMoment() } label: {
                    Label(player.isOnMoment ? "Saved" : "Save Moment",
                          systemImage: player.isOnMoment ? "heart.fill" : "heart")
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(player.isOnMoment ? AnyShapeStyle(Color.pink) : AnyShapeStyle(.white.opacity(0.14)), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Save moment (M)")

                transport("arrow.up.left.and.arrow.down.right", "Full screen (double-click)") {
                    NSApp.keyWindow?.toggleFullScreen(nil)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, 60)
        .padding(.bottom, 20)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom))
        .onAppear { volume = Double(player.userVolume) }
        .onChange(of: volume) { _, value in player.setUserVolume(Float(value)) }
    }

    private func transport(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17)).frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func skipButton(forward: Bool) -> some View {
        Button { player.skip(by: forward ? MacPlayer.skipInterval : -MacPlayer.skipInterval) } label: {
            VStack(spacing: 1) {
                Image(systemName: forward ? "goforward" : "gobackward").font(.system(size: 22))
                Text(forward ? "+6 min" : "−6 min").font(.system(size: 10, weight: .semibold))
            }
            .frame(minWidth: 38, minHeight: 38)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(forward ? "Forward 6 minutes" : "Back 6 minutes")
        .help(forward ? "Forward 6 minutes (→)" : "Back 6 minutes (←)")
    }
}

/// Only this label (not the whole control bar) redraws on each playback tick.
private struct ClockLabel: View {
    @ObservedObject var clock: PlaybackClock
    let duration: TimeInterval

    var body: some View {
        Text("\(formatClock(clock.time)) / \(formatClock(duration))")
            .font(.callout.monospacedDigit())
            .foregroundStyle(.white.opacity(0.8))
    }
}

/// Track split into segments at each moment (Hulu chapter style), hearts above,
/// and a frame preview while hovering. Click or drag to seek.
private struct MomentScrubber: View {
    @EnvironmentObject private var player: MacPlayer
    @EnvironmentObject private var library: MacLibrary
    @ObservedObject var clock: PlaybackClock
    @State private var dragFraction: Double?
    @State private var hoverFraction: Double?
    /// The frame and the 10 s bucket it shows, so a stale frame is never labelled with a new time.
    @State private var preview: (bucket: Int, image: NSImage)?

    private let trackY: CGFloat = 26

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let duration = max(player.duration, 1)
            let fraction = dragFraction ?? min(1, clock.time / duration)
            let moments = player.momentsForCurrentMix
            let cuts = moments.map { min(1, $0.timestamp / duration) }
            let active = hoverFraction != nil || dragFraction != nil

            ZStack(alignment: .topLeading) {
                SegmentedTrack(cuts: cuts, fraction: fraction, hover: hoverFraction)
                    .frame(width: width, height: active ? 6 : 4)
                    .position(x: width / 2, y: trackY)
                    .animation(.easeOut(duration: 0.15), value: active)

                ForEach(moments) { moment in
                    Image(systemName: "heart.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.pink)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .position(x: width * min(1, moment.timestamp / duration), y: trackY - 12)
                        .onTapGesture { player.seek(to: moment.timestamp) }
                        .help(formatClock(moment.timestamp))
                }

                Circle()
                    .fill(.white)
                    .frame(width: active ? 14 : 10, height: active ? 14 : 10)
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .position(x: width * fraction, y: trackY)

                if let hoverFraction {
                    HoverPreview(image: preview.flatMap { $0.bucket == Int(hoverFraction * duration / 10) ? $0.image : nil },
                                 time: hoverFraction * duration)
                        .position(x: min(max(width * hoverFraction, 90), width - 90), y: trackY - 78)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let f = min(max(0, value.location.x / width), 1)
                        dragFraction = f
                        hoverFraction = f
                        player.seek(to: f * duration, precise: false)
                    }
                    .onEnded { value in
                        let f = min(max(0, value.location.x / width), 1)
                        player.seek(to: f * duration)
                        dragFraction = nil
                    }
            )
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): hoverFraction = min(max(0, location.x / width), 1)
                case .ended: hoverFraction = nil
                }
            }
            // Frames are cached in 10-second buckets so hovering stays cheap.
            .task(id: hoverFraction.map { Int($0 * duration / 10) }) {
                guard let hoverFraction, let mix = player.mix else { return }
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                let bucket = Int(hoverFraction * duration / 10)
                if let image = await library.thumbnail(for: mix, at: Double(bucket) * 10, maxSize: CGSize(width: 320, height: 180)) {
                    preview = (bucket, image)
                }
            }
        }
    }
}

private struct SegmentedTrack: View {
    let cuts: [Double]
    let fraction: Double
    let hover: Double?

    var body: some View {
        Canvas { context, size in
            let gap: CGFloat = 3
            let edges = ([0] + cuts.filter { $0 > 0.002 && $0 < 0.998 } + [1]).sorted()
            for (start, end) in zip(edges, edges.dropFirst()) {
                let x0 = size.width * start + (start > 0 ? gap / 2 : 0)
                let x1 = size.width * end - (end < 1 ? gap / 2 : 0)
                guard x1 > x0 else { continue }
                let rect = CGRect(x: x0, y: 0, width: x1 - x0, height: size.height)
                let shape = Path(roundedRect: rect, cornerRadius: size.height / 2)
                context.fill(shape, with: .color(.white.opacity(0.25)))
                if let hover, hover > start {
                    let w = min(size.width * hover, x1) - x0
                    if w > 0 { context.fill(Path(roundedRect: CGRect(x: x0, y: 0, width: w, height: size.height), cornerRadius: size.height / 2), with: .color(.white.opacity(0.2))) }
                }
                if fraction > start {
                    let w = min(size.width * fraction, x1) - x0
                    if w > 0 { context.fill(Path(roundedRect: CGRect(x: x0, y: 0, width: w, height: size.height), cornerRadius: size.height / 2), with: .color(.pink)) }
                }
            }
        }
    }
}

private struct HoverPreview: View {
    let image: NSImage?
    let time: TimeInterval

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(width: 160, height: 90)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.25)))
            Text(formatClock(time))
                .font(.caption.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.black.opacity(0.7), in: Capsule())
        }
        .shadow(color: .black.opacity(0.5), radius: 10)
    }
}

// MARK: - Moments panel

private struct MomentsPanel: View {
    @EnvironmentObject private var player: MacPlayer
    @EnvironmentObject private var library: MacLibrary
    @ObservedObject var clock: PlaybackClock
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @State private var pendingTracklist: (mixID: String, entries: [TracklistImport.Entry])?
    @ObservedObject private var highlights = HighlightsMode.shared

    var body: some View {
        let moments = player.momentsForCurrentMix
        let current = moments.last { $0.timestamp <= clock.time + 0.5 }?.id

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Moments").font(.title3.weight(.bold))
                Text("\(moments.count)").foregroundStyle(.secondary)
                Spacer()
                if player.mix != nil, moments.count >= 2 {
                    Button { player.toggleHighlights() } label: {
                        Image(systemName: "sparkles")
                            .foregroundStyle(highlights.isOn(for: player.mix?.id ?? "") ? AnyShapeStyle(.pink) : AnyShapeStyle(.primary))
                    }
                    .buttonStyle(.plain)
                    .help("Play Highlights: 45 s of each moment (⇧H)")
                }
                if let mix = player.mix {
                    Button {
                        // A tracklist copied from YouTube / a tracklist site becomes named moments.
                        let text = NSPasteboard.general.string(forType: .string) ?? ""
                        let entries = TracklistImport.parse(text, duration: player.duration > 0 ? player.duration : nil)
                        if entries.isEmpty {
                            player.showMessage("No tracklist on the clipboard. Copy lines like “1:02:03 Artist – Title”.")
                        } else {
                            // Confirm first: whatever is on the clipboard shouldn't become moments unseen.
                            pendingTracklist = (mix.id, entries)
                        }
                    } label: { Image(systemName: "list.bullet.clipboard") }
                    .buttonStyle(.plain)
                    .help("Paste Tracklist: turn a copied tracklist into named moments")
                }
                if let mix = player.mix, moments.contains(where: { bookmarks.name(for: $0) != nil }) {
                    Button {
                        // Built on click, so renames made while paused are included.
                        guard let text = bookmarks.tracklistText(videoIdentifier: mix.id, title: mix.title) else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.plain)
                    .help("Copy tracklist (named moments with times)")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 44)
            .confirmationDialog(pendingTracklist.map { "Add \($0.entries.count) tracks as moments?" } ?? "",
                                isPresented: Binding(get: { pendingTracklist != nil }, set: { if !$0 { pendingTracklist = nil } }),
                                titleVisibility: .visible) {
                Button("Add \(pendingTracklist?.entries.count ?? 0) Tracks") {
                    if let pending = pendingTracklist {
                        let added = TracklistImport.apply(pending.entries, to: pending.mixID)
                        player.showMessage("Added \(added) tracks as moments")
                    }
                    pendingTracklist = nil
                }
                Button("Cancel", role: .cancel) { pendingTracklist = nil }
            } message: {
                let entries = pendingTracklist?.entries ?? []
                Text((entries.prefix(4).map { "\(formatClock($0.time))  \($0.name)" } + (entries.count > 4 ? ["…"] : [])).joined(separator: "\n"))
            }

            Button { player.toggleMoment() } label: {
                HStack {
                    Image(systemName: player.isOnMoment ? "heart.fill" : "plus")
                    Text(player.isOnMoment ? "Saved at \(formatClock(clock.time))" : "Save moment at \(formatClock(clock.time))")
                        .monospacedDigit()
                    Spacer()
                    Text("M").font(.caption.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                }
                .font(.callout.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(player.isOnMoment ? AnyShapeStyle(Color.pink.opacity(0.25)) : AnyShapeStyle(.white.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 14)

            Divider().opacity(0.4)

            if let mix = player.mix, !moments.isEmpty {
                ScrollViewReader { scroller in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(moments) { moment in
                                MomentRow(mix: mix, moment: moment, isCurrent: moment.id == current)
                                    .id(moment.id)
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: current) { _, id in
                        guard let id else { return }
                        withAnimation { scroller.scrollTo(id, anchor: .center) }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "heart").font(.system(size: 30, weight: .light))
                    Text("Save the best parts").font(.headline)
                    Text("Press M while a mix plays. Moments show up here and on the timeline, and [ ] jump between them.")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(white: 0.08))
        .overlay(alignment: .leading) { Rectangle().fill(.white.opacity(0.08)).frame(width: 1) }
    }
}

private struct MomentRow: View {
    @EnvironmentObject private var player: MacPlayer
    @EnvironmentObject private var library: MacLibrary
    let mix: MacMix
    let moment: VideoBookmark
    let isCurrent: Bool
    @ObservedObject private var bookmarks = BookmarkManager.shared
    @State private var image: NSImage?
    @State private var hovering = false
    @State private var naming = false
    @State private var draftName = ""

    var body: some View {
        Button { player.seek(to: moment.timestamp) } label: {
            HStack(spacing: 12) {
                Color.clear
                    .frame(width: 104, height: 58)
                    .overlay { Artwork(image: image, seed: mix.id) }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isCurrent ? Color.pink : .clear, lineWidth: 2))
                VStack(alignment: .leading, spacing: 3) {
                    Text(formatClock(moment.timestamp))
                        .font(.body.monospacedDigit().weight(.semibold))
                        .foregroundStyle(isCurrent ? .pink : .primary)
                    if let name = bookmarks.name(for: moment) {
                        Text(name).font(.caption.weight(.semibold)).lineLimit(2)
                    } else {
                        Text(moment.createdAt, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if hovering {
                    Button { draftName = bookmarks.name(for: moment) ?? ""; naming = true } label: {
                        Image(systemName: "pencil").font(.caption.weight(.bold)).frame(width: 22, height: 22)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Name this moment")
                    Button { BookmarkManager.shared.removeBookmark(moment) } label: {
                        Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 22, height: 22)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Delete moment")
                }
            }
            .padding(8)
            .background(hovering || isCurrent ? AnyShapeStyle(.white.opacity(0.07)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("Moment at \(formatClock(moment.timestamp))")
        .contextMenu {
            Button(bookmarks.name(for: moment) == nil ? "Name Moment…" : "Rename Moment…") {
                draftName = bookmarks.name(for: moment) ?? ""
                naming = true
            }
            if let file = player.localFileURL {
                let label = bookmarks.name(for: moment) ?? mix.title
                ShareLink(item: MomentClip(source: file, timestamp: moment.timestamp, title: mix.title, label: label),
                          preview: SharePreview("\(label) · \(formatClock(moment.timestamp))")) {
                    Text("Share 30-Second Clip…")
                }
            }
            Button("Delete Moment", role: .destructive) { BookmarkManager.shared.removeBookmark(moment) }
        }
        .onChange(of: naming) { _, open in player.isEditingText = open }
        .onDisappear { if naming { player.isEditingText = false } }
        .alert("Name This Moment", isPresented: $naming) {
            TextField("e.g. the sunrise drop", text: $draftName)
            Button("Save") { bookmarks.setName(draftName, for: moment) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Names sync to your other devices.")
        }
        .task(id: moment.id) {
            image = await library.thumbnail(for: mix, at: moment.timestamp, maxSize: CGSize(width: 240, height: 136))
        }
    }
}

// MARK: - Pieces

private struct GlassIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(.white.opacity(hovering ? 0.22 : 0.12), in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}

/// Track ID result: listening, the match (save it as a named moment, open in Apple Music), or why not.
private struct TrackIDCard: View {
    @EnvironmentObject private var player: MacPlayer
    let state: TrackIDState

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            switch state {
            case .listening:
                ProgressView().controlSize(.small)
                Text("Listening…").font(.callout.weight(.semibold))
            case .found(let match, let time):
                AsyncImage(url: match.artworkURL) { image in image.resizable().scaledToFill() } placeholder: {
                    Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity).background(.white.opacity(0.1))
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    Text(match.title).font(.callout.weight(.semibold)).lineLimit(2)
                    if let artist = match.artist { Text(artist).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1) }
                    HStack(spacing: 8) {
                        Button("Save as Moment") { player.saveIdentifiedTrack() }
                            .help("Heart \(formatClock(time)) and name it after this track")
                        if let url = match.appleMusicURL { Link("Apple Music", destination: url) }
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.top, 2)
                }
            case .message(let text):
                Image(systemName: "shazam.logo")
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            // Always offered, also while listening (cancels).
            Button { player.dismissTrackID() } label: { Image(systemName: "xmark").font(.caption.weight(.bold)) }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.6))
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: 320, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.15)))
        .shadow(color: .black.opacity(0.3), radius: 12)
    }
}

private struct ToastPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
            .shadow(color: .black.opacity(0.3), radius: 10)
    }
}
