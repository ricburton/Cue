import SwiftUI
import AVKit
import os

/// Listening modes and surfaces (designs 201–300): lock screen, widgets,
/// timers, workout, live chat, soundscapes, faders, output, stories, stats,
/// car, watch and bedside. Several change real playback: the sleep timer
/// pauses, faders and effects set volume and speed, the picker routes audio.
struct ModeFamilyLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        switch d.layout {
        case .lockScreen: LockScreenLayout(d: d, ctx: ctx)
        case .widgetStack: WidgetStackLayout(d: d, ctx: ctx)
        case .sleepTimer: SleepTimerLayout(d: d, ctx: ctx)
        case .focusTimer: FocusTimerLayout(d: d, ctx: ctx)
        case .workoutStats: WorkoutStatsLayout(d: d, ctx: ctx)
        case .liveChat: LiveChatLayout(d: d, ctx: ctx)
        case .reactions: ReactionsLayout(d: d, ctx: ctx)
        case .soundscapes: SoundscapesLayout(d: d, ctx: ctx)
        case .faders: FadersLayout(d: d, ctx: ctx)
        case .playbackEffects: PlaybackEffectsLayout(d: d, ctx: ctx)
        case .outputPicker: OutputPickerLayout(d: d, ctx: ctx)
        case .stories: StoriesLayout(d: d, ctx: ctx)
        case .streakCalendar: StreakCalendarLayout(d: d, ctx: ctx)
        case .statsDashboard: StatsDashboardLayout(d: d, ctx: ctx)
        case .carMode: CarModeLayout(d: d, ctx: ctx)
        case .watchFace: WatchFaceLayout(d: d, ctx: ctx)
        case .bigNumeral: BigNumeralLayout(d: d, ctx: ctx)
        case .breathing: BreathingLayout(d: d, ctx: ctx)
        case .bedside: BedsideLayout(d: d, ctx: ctx)
        case .marquee: MarqueeLayout(d: d, ctx: ctx)
        default: EmptyView()
        }
    }
}

// MARK: - Shared

private let modeLog = Logger(subsystem: "com.cue.app", category: "MusicModes")

private func heartTint(_ p: MusicPalette) -> Color { p.accent == p.text ? .pink : p.accent }

/// Real playback-rate and volume control on the shared player. Designs that
/// change these restore normal speed and volume when they disappear.
private enum PlayerTuning {
    static func setRate(_ rate: Float, on player: AVPlayer?) {
        guard let player else { return }
        player.defaultRate = rate
        if player.rate > 0 { player.rate = rate }
        modeLog.debug("Playback rate \(rate)")
    }

    /// The player's volume before a design changed it (the Sound Check level). Sliders scale
    /// it, and leaving the design puts it back, so a loud mix stays turned down.
    private static var baseVolume: (player: ObjectIdentifier, volume: Float)?

    static func setVolume(_ volume: Float, on player: AVPlayer?) {
        guard let player else { return }
        if baseVolume?.player != ObjectIdentifier(player) { baseVolume = (ObjectIdentifier(player), player.volume) }
        player.volume = min(max(volume, 0), 1) * (baseVolume?.volume ?? 1)
    }

    static func reset(_ player: AVPlayer?) {
        setRate(1, on: player)
        guard let player, let base = baseVolume, base.player == ObjectIdentifier(player) else { return }
        player.volume = base.volume
        baseVolume = nil
    }
}

private struct ModeButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 52
    var fill: Color = .clear
    var tint: Color = .primary
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Circle().fill(fill))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

private struct PlayToggle: View {
    let ctx: MusicPlayerContext
    var size: CGFloat = 64
    var fill: Color = .white
    var tint: Color = .black

    var body: some View {
        ModeButton(symbol: ctx.isPlaying ? "pause.fill" : "play.fill", label: ctx.isPlaying ? "Pause" : "Play",
                   size: size, fill: fill, tint: tint, enabled: ctx.isReady, action: ctx.onPlayPause)
    }
}

private func trackDigits(_ ctx: MusicPlayerContext) -> String { String(format: "%02d", ctx.trackIndex + 1) }

// MARK: 1 Lock screen (Live Activities: Future Pro, Life Reset, Oura, Box Box Club)

private struct LockScreenLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 6) {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                VStack(spacing: 0) {
                    Text(timeline.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        .font(.system(size: 17, weight: .semibold))
                    Text(timeline.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                        .font(d.type.font(92, weight: d.type == .light ? .light : .bold))
                        .monospacedDigit()
                }
                .foregroundStyle(d.palette.text.opacity(0.9))
            }
            Spacer()
            activity
            HStack {
                ModeButton(symbol: "flashlight.off.fill", label: "Flashlight", size: 50, fill: d.palette.surface.opacity(0.6), tint: d.palette.text) {}
                    .disabled(true)
                Spacer()
                ModeButton(symbol: "camera.fill", label: "Camera", size: 50, fill: d.palette.surface.opacity(0.6), tint: d.palette.text) {}
                    .disabled(true)
            }
            .padding(.horizontal, 30)
            .padding(.top, 20)
        }
    }

    private var activity: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(10)).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ctx.title).font(d.type.font(16)).lineLimit(1)
                    Text(ctx.subtitle).font(.caption).foregroundStyle(.white.opacity(0.6))
                }
                Spacer()
                Text(trackDigits(ctx)).font(d.type.font(30)).monospacedDigit()
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: .onBlack(accent: d.palette.accent, fallback: false), height: 16)
            HStack {
                ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 36,
                           fill: .white.opacity(0.15), tint: ctx.isBookmarked ? heartTint(d.palette) : .white, action: ctx.onToggleBookmark)
                Spacer()
                ModeButton(symbol: "backward.fill", label: "Previous track", size: 40, tint: .white) { ctx.skipTrack(-1) }
                PlayToggle(ctx: ctx, size: 44, fill: .white.opacity(0.15), tint: .white)
                ModeButton(symbol: "forward.fill", label: "Next track", size: 40, tint: .white) { ctx.skipTrack(1) }
            }
        }
        .padding(16)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
    }
}

// MARK: 2 Home widgets (pushr, Wispr Flow)

private struct WidgetStackLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    small { VStack(alignment: .leading) {
                        Image(systemName: "music.note").font(.title2).foregroundStyle(d.palette.accent)
                        Spacer()
                        Text(trackDigits(ctx)).font(d.type.font(40)).monospacedDigit()
                        Text("track").font(.caption).foregroundStyle(d.palette.dim)
                    } }
                    small { VStack(alignment: .leading) {
                        Image(systemName: "heart.fill").font(.title2).foregroundStyle(heartTint(d.palette))
                        Spacer()
                        Text("\(ctx.bookmarks.count)").font(d.type.font(40)).monospacedDigit()
                        Text("saved").font(.caption).foregroundStyle(d.palette.dim)
                    } }
                    .onTapGesture { ctx.onToggleBookmark() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Save moment")
                }
                medium
                large
            }
            .padding(.horizontal, 18)
        }
    }

    private func small<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 158)
            .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var medium: some View {
        HStack(spacing: 14) {
            MusicArtwork(ctx: ctx, shape: .rounded(14)).frame(width: 110, height: 110)
            VStack(alignment: .leading, spacing: 8) {
                Text(ctx.title).font(d.type.font(17)).lineLimit(2)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 14)
                HStack(spacing: 14) {
                    ModeButton(symbol: "backward.fill", label: "Previous track", size: 36, tint: d.palette.text) { ctx.skipTrack(-1) }
                    PlayToggle(ctx: ctx, size: 40, fill: d.palette.accent, tint: d.palette.background[0])
                    ModeButton(symbol: "forward.fill", label: "Next track", size: 36, tint: d.palette.text) { ctx.skipTrack(1) }
                }
            }
        }
        .padding(16)
        .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var large: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("This mix").font(d.type.font(18)); Spacer(); Image(systemName: "flame.fill").foregroundStyle(.orange); Text("\(ctx.bookmarks.count)") }
            HStack(spacing: 6) {
                ForEach(Array(ctx.timeline.sections.prefix(7)), id: \.id) { section in
                    let hearted = ctx.bookmarks.contains { ctx.track(of: $0) == section.id }
                    Button { ctx.seek(section.start) } label: {
                        VStack(spacing: 4) {
                            Image(systemName: hearted ? "checkmark" : (section.id == ctx.trackIndex ? "play.fill" : ""))
                                .font(.system(size: 12, weight: .black))
                                .foregroundStyle(hearted || section.id == ctx.trackIndex ? d.palette.background[0] : .clear)
                                .frame(width: 36, height: 56)
                                .background(Capsule().fill(hearted || section.id == ctx.trackIndex ? d.palette.text : d.palette.dim.opacity(0.25)))
                            Text("\(section.id + 1)").font(.caption2.weight(.bold))
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(16)
        .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

// MARK: 3 Sleep timer (Brink, Blinkist, Mindvalley)

private struct SleepTimerLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var minutes = 20
    @State private var endDate: Date?

    var body: some View {
        VStack(spacing: 20) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: d.art).frame(width: 64, height: 64)
                MusicTitle(ctx: ctx, design: d, size: 18, lines: 1)
                PlayToggle(ctx: ctx, size: 48, fill: d.palette.surface, tint: d.palette.text)
            }
            .padding(.horizontal, 20)
            Text("Sleep Timer").font(d.type.font(17))
            if let endDate {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let remaining = max(0, endDate.timeIntervalSince(timeline.date))
                    VStack(spacing: 6) {
                        Text("\(Int(remaining) / 60):\(String(format: "%02d", Int(remaining) % 60))")
                            .font(d.type.font(72, weight: .light)).monospacedDigit()
                        Text("until pause").font(.subheadline).foregroundStyle(d.palette.dim)
                    }
                }
            } else {
                ruler
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(minutes)").font(d.type.font(72, weight: .light)).monospacedDigit()
                    Text("MIN").font(.headline).foregroundStyle(d.palette.dim)
                }
                HStack {
                    ForEach([5, 15, 30, 45, 60], id: \.self) { value in
                        Button("\(value)") { minutes = value }
                            .font(.subheadline.weight(.semibold)).frame(width: 52, height: 36)
                            .background(Capsule().fill(minutes == value ? d.palette.accent : d.palette.surface))
                            .foregroundStyle(minutes == value ? d.palette.background[0] : d.palette.text)
                            .buttonStyle(.plain)
                    }
                }
            }
            Spacer()
            MusicHeartControls(ctx: ctx, palette: d.palette)
            Button(endDate == nil ? "Start" : "Cancel timer") {
                endDate = endDate == nil ? Date().addingTimeInterval(Double(minutes) * 60) : nil
                modeLog.debug("Sleep timer \(endDate == nil ? "cancelled" : "set for \(minutes) min")")
            }
            .font(.headline)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Capsule().fill(d.palette.text))
            .foregroundStyle(d.palette.background[0])
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
        }
        .task(id: endDate) {
            guard let endDate else { return }
            try? await Task.sleep(for: .seconds(max(0, endDate.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            // Pausing the shared player is picked up by the player's time observer.
            ctx.player?.pause()
            modeLog.debug("Sleep timer fired, paused playback")
            self.endDate = nil
        }
    }

    private var ruler: some View {
        GeometryReader { g in
            let step = g.size.width / 60
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0..<61, id: \.self) { i in
                        Rectangle().fill(d.palette.dim.opacity(i % 5 == 0 ? 0.9 : 0.4))
                            .frame(width: 1.5, height: i % 5 == 0 ? 26 : 14)
                            .frame(width: step)
                    }
                }
                Rectangle().fill(d.palette.accent).frame(width: 3, height: 40).offset(x: step * CGFloat(minutes) - 1.5)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                minutes = min(max(Int((v.location.x / step).rounded()), 1), 60)
            })
        }
        .frame(height: 44)
        .padding(.horizontal, 20)
        .sensoryFeedback(.selection, trigger: minutes)
        .accessibilityElement()
        .accessibilityLabel("Sleep timer minutes")
        .accessibilityValue("\(minutes)")
        .accessibilityAdjustableAction { direction in minutes = min(max(minutes + (direction == .increment ? 1 : -1), 1), 60) }
    }
}

// MARK: 4 Focus timer (Life Reset Pomodoro, Structured, Opal Quiet Hours)

private struct FocusTimerLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    private var section: VideoExperimentTimeline.Section? {
        ctx.timeline.sections.isEmpty ? nil : ctx.timeline.sections[ctx.trackIndex]
    }

    var body: some View {
        VStack(spacing: 16) {
            Text(d.name).font(d.type.font(17))
            Spacer()
            Text("Focus").font(.subheadline).foregroundStyle(d.palette.dim)
            if let section {
                let remaining = max(0, section.end - ctx.currentTime)
                Text("\(Int(remaining) / 60):\(String(format: "%02d", Int(remaining) % 60))")
                    .font(d.type.font(88)).monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.default, value: Int(remaining))
                Text("left in track \(section.id + 1)").font(.subheadline).foregroundStyle(d.palette.dim)
            }
            Spacer()
            HStack(spacing: 10) {
                pill("+1 min") { ctx.seek(ctx.currentTime - 60) }
                pill("Skip") { ctx.skipTrack(1) }
                pill(ctx.isBookmarked ? "♥ Saved" : "♡ Save", action: ctx.onToggleBookmark)
            }
            PlayToggle(ctx: ctx, size: 70, fill: d.palette.text, tint: d.palette.background[0])
            if let section {
                ProgressView(value: section.fraction(at: ctx.currentTime)).tint(d.palette.accent).padding(.horizontal, 24)
            }
        }
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16).frame(height: 38)
            .background(Capsule().fill(d.palette.surface.opacity(0.8)))
            .buttonStyle(.plain)
            .disabled(!ctx.isReady)
    }
}

// MARK: 5 Workout (Strava, Oura, pushr)

private struct WorkoutStatsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var started = Date()

    var body: some View {
        VStack(spacing: 18) {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let elapsed = Int(timeline.date.timeIntervalSince(started))
                Text(String(format: "%02d:%02d:%02d", elapsed / 3600, elapsed / 60 % 60, elapsed % 60))
                    .font(d.type.font(52)).monospacedDigit()
            }
            stat(trackDigits(ctx), "Track")
            stat("\(Int(ctx.progress * 100))%", "Mix complete")
            HStack(alignment: .bottom, spacing: 6) {
                ForEach(Array(ctx.timeline.sections.suffix(from: max(0, ctx.trackIndex - 3)).prefix(6)), id: \.id) { section in
                    let fraction = section.end <= ctx.currentTime ? 1 : section.fraction(at: ctx.currentTime)
                    Button { ctx.seek(section.start) } label: {
                        VStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(section.id == ctx.trackIndex ? d.palette.accent : d.palette.dim.opacity(0.3))
                                .frame(height: max(8, 70 * fraction))
                            Text("\(section.id + 1)").font(.caption2.weight(.bold))
                        }
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 90)
            Text("Splits (tracks)").font(.caption.weight(.semibold)).foregroundStyle(d.palette.dim)
            Spacer()
            HStack(spacing: 12) {
                ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 60,
                           fill: d.palette.surface, tint: heartTint(d.palette), action: ctx.onToggleBookmark)
                Button(action: ctx.onPlayPause) {
                    Label(ctx.isPlaying ? "Pause" : "Resume", systemImage: ctx.isPlaying ? "pause.fill" : "play.fill")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 60)
                        .background(Capsule().fill(d.palette.accent))
                        .foregroundStyle(d.palette.background[0])
                }
                .buttonStyle(.plain)
                .disabled(!ctx.isReady)
                ModeButton(symbol: "forward.end.fill", label: "Next track", size: 60, fill: d.palette.surface, tint: d.palette.text) { ctx.skipTrack(1) }
            }
            .padding(.horizontal, 18)
        }
        .padding(.horizontal, 18)
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(d.type.font(64, weight: .black)).monospacedDigit()
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(d.palette.dim)
        }
    }
}

// MARK: 6 Live chat (Weverse live, Whatnot, Substack live)

private struct LiveChatLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    /// The chat is your own activity: saved moments and track changes.
    private var messages: [(id: String, who: String, text: String)] {
        var lines: [(String, String, String)] = ctx.sortedHearts.enumerated().map { index, heart in
            ("h\(heart.id)", "you", "♥ saved moment \(index + 1) in track \(ctx.track(of: heart) + 1)")
        }
        lines.append(("now", "cue", "now playing track \(ctx.trackIndex + 1) of \(ctx.trackCount) 🔥"))
        return lines.map { (id: $0.0, who: $0.1, text: $0.2) }
    }

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                MusicArtwork(ctx: ctx, shape: .rounded(16)).aspectRatio(16 / 10, contentMode: .fit)
                HStack(spacing: 8) {
                    Text("● LIVE").font(.system(size: 12, weight: .black)).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.red, in: Capsule())
                    Label("\(max(1, ctx.bookmarks.count))", systemImage: "eye.fill").font(.caption.weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 4).background(.black.opacity(0.5), in: Capsule())
                }
                .foregroundStyle(.white).padding(10)
            }
            .padding(.horizontal, 12)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 16).padding(.horizontal, 16)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(messages, id: \.id) { message in
                            HStack(alignment: .top, spacing: 8) {
                                Circle().fill(message.who == "you" ? d.palette.accent : d.palette.dim).frame(width: 26, height: 26)
                                    .overlay(Text(message.who.prefix(1).uppercased()).font(.caption.weight(.black)).foregroundStyle(d.palette.background[0]))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(message.who).font(.caption.weight(.bold)).foregroundStyle(d.palette.dim)
                                    Text(message.text).font(d.type.font(15, weight: .medium))
                                }
                            }
                            .id(message.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                }
                .onChange(of: messages.count) { _, _ in withAnimation { proxy.scrollTo("now", anchor: .bottom) } }
                .onAppear { proxy.scrollTo("now", anchor: .bottom) }
            }
            HStack(spacing: 10) {
                Text("Send a heart to save this moment…").font(.subheadline).foregroundStyle(d.palette.dim)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 14)
                    .background(Capsule().fill(d.palette.surface))
                ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 44,
                           tint: heartTint(d.palette), action: ctx.onToggleBookmark)
                PlayToggle(ctx: ctx, size: 44, fill: d.palette.surface, tint: d.palette.text)
            }
            .padding(.horizontal, 12)
        }
    }
}

// MARK: 7 Reactions (IMDb reactions, Spotify comments)

private struct ReactionsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var floaters: [Floater] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Floater: Identifiable { let id = UUID(); let emoji: String; let x: CGFloat }
    private let emojis = ["❤️", "🔥", "🙌", "😮", "🥹"]

    var body: some View {
        VStack(spacing: 14) {
            MusicArtwork(ctx: ctx, shape: d.art).aspectRatio(1, contentMode: .fit).padding(.horizontal, 30)
                .overlay {
                    GeometryReader { g in
                        ForEach(floaters) { floater in
                            FloatingEmoji(emoji: floater.emoji, reduceMotion: reduceMotion)
                                .position(x: g.size.width * floater.x, y: g.size.height)
                        }
                    }
                    .allowsHitTesting(false)
                }
            MusicTitle(ctx: ctx, design: d, size: 20, alignment: .center)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 26).padding(.horizontal, 24)
            HStack(spacing: 10) {
                ForEach(emojis, id: \.self) { emoji in
                    Button {
                        floaters.append(Floater(emoji: emoji, x: .random(in: 0.2...0.8)))
                        if !ctx.isBookmarked { ctx.onToggleBookmark() }
                        let id = floaters.last?.id
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { floaters.removeAll { $0.id == id } }
                    } label: {
                        Text(emoji).font(.system(size: 30)).frame(width: 56, height: 56)
                            .background(Circle().fill(d.palette.surface))
                    }
                    .buttonStyle(.plain)
                    .disabled(!ctx.isReady)
                    .accessibilityLabel("React \(emoji) and save this moment")
                }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: floaters.count)
            MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.85)
        }
    }
}

private struct FloatingEmoji: View {
    let emoji: String
    let reduceMotion: Bool
    @State private var rise = false

    var body: some View {
        Text(emoji).font(.system(size: 40))
            .offset(y: rise && !reduceMotion ? -260 : 0)
            .opacity(rise ? 0 : 1)
            .scaleEffect(rise ? 1.4 : 0.8)
            .onAppear { withAnimation(.easeOut(duration: 1.5)) { rise = true } }
    }
}

// MARK: 8 Soundscapes (Oura, ElevenReader) — the volume slider is real

private struct SoundscapesLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var volume: Double = 1

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .circle).frame(width: 56, height: 56)
                MusicTitle(ctx: ctx, design: d, size: 18, lines: 1)
                PlayToggle(ctx: ctx, size: 46, fill: d.palette.text, tint: d.palette.background[0])
            }
            Text("Mix volume").font(.subheadline.weight(.semibold)).foregroundStyle(d.palette.dim)
            HStack {
                Image(systemName: "speaker.fill")
                Slider(value: $volume, in: 0...1).tint(d.palette.accent)
                Image(systemName: "speaker.wave.3.fill")
            }
            .onChange(of: volume) { _, value in PlayerTuning.setVolume(Float(value), on: ctx.player) }
            Text("Tracks").font(.subheadline.weight(.semibold)).foregroundStyle(d.palette.dim)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(ctx.timeline.sections) { section in
                            let current = section.id == ctx.trackIndex
                            Button { ctx.seek(section.start) } label: {
                                HStack(spacing: 12) {
                                    MusicTrackFrame(ctx: ctx, section: section).frame(width: 44, height: 44).clipShape(Circle())
                                    Text(soundscapeName(section.id)).font(d.type.font(16, weight: .medium))
                                    Spacer()
                                    if ctx.bookmarks.contains(where: { ctx.track(of: $0) == section.id }) {
                                        Image(systemName: "heart.fill").foregroundStyle(heartTint(d.palette))
                                    }
                                    if current { Image(systemName: "checkmark").foregroundStyle(d.palette.accent) }
                                }
                                .padding(.vertical, 10).padding(.horizontal, 12)
                                .background(current ? d.palette.surface : .clear)
                            }
                            .buttonStyle(.plain)
                            .id(section.id)
                            Divider().opacity(0.3)
                        }
                    }
                    .background(d.palette.surface.opacity(0.4), in: RoundedRectangle(cornerRadius: 14))
                }
                .onAppear { proxy.scrollTo(ctx.trackIndex, anchor: .center) }
            }
            MusicHeartControls(ctx: ctx, palette: d.palette).frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .onAppear { volume = Double(ctx.player?.volume ?? 1) }
        .onDisappear { PlayerTuning.reset(ctx.player) }
    }

    private func soundscapeName(_ index: Int) -> String {
        let names = ["Wave motion", "Forest floor", "Rainfall", "Harmonic field", "Breathing bells", "At the station",
                     "Pink static", "Ambient haze", "Calm ocean", "Casual coffeehouse", "Night drive", "Desert wind"]
        return "\(index + 1). \(names[index % names.count])"
    }
}

// MARK: 9 Faders (Opal mix levels) — volume and speed are real

private struct FadersLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var volume: Double = 1
    @State private var speed: Double = 0.5

    private var rate: Float { Float(0.5 + speed * 1.5) }

    var body: some View {
        VStack(spacing: 18) {
            MusicTitle(ctx: ctx, design: d, size: 22, alignment: .center)
            Text("Drag the faders to change the mix").font(.subheadline).foregroundStyle(d.palette.dim)
            HStack(spacing: 22) {
                fader(value: $volume, label: "Volume", symbol: "speaker.wave.2.fill")
                fader(value: $speed, label: String(format: "%.2g×", rate), symbol: "speedometer")
            }
            .frame(height: 260)
            HStack(spacing: 14) {
                MusicArtwork(ctx: ctx, shape: .circle).frame(width: 64, height: 64)
                    .overlay(Circle().strokeBorder(d.palette.accent, lineWidth: 2))
                PlayToggle(ctx: ctx, size: 64, fill: d.palette.text, tint: d.palette.background[0])
                ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 64,
                           fill: d.palette.surface, tint: heartTint(d.palette), action: ctx.onToggleBookmark)
                ModeButton(symbol: "arrow.counterclockwise", label: "Reset levels", size: 64, fill: d.palette.surface, tint: d.palette.text) {
                    volume = 1; speed = 1.0 / 3
                }
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 26).padding(.horizontal, 24)
        }
        .onChange(of: volume) { _, value in PlayerTuning.setVolume(Float(value), on: ctx.player) }
        .onChange(of: speed) { _, _ in PlayerTuning.setRate(rate, on: ctx.player) }
        .onAppear { speed = 1.0 / 3; volume = Double(ctx.player?.volume ?? 1) }
        .onDisappear { PlayerTuning.reset(ctx.player) }
    }

    private func fader(value: Binding<Double>, label: String, symbol: String) -> some View {
        VStack(spacing: 10) {
            GeometryReader { g in
                ZStack(alignment: .bottom) {
                    Capsule().fill(d.palette.surface.opacity(0.6))
                    Capsule().fill(d.palette.text).frame(height: max(40, g.size.height * value.wrappedValue))
                    Image(systemName: symbol).foregroundStyle(d.palette.background[0]).padding(.bottom, 14)
                }
                .contentShape(Capsule())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    let fraction = 1 - Double(v.location.y / max(g.size.height, 1))
                    value.wrappedValue = min(max(fraction, 0), 1)
                })
            }
            .frame(width: 88)
            Text(label).font(.caption.weight(.bold))
        }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(value.wrappedValue * 100)) percent")
        .accessibilityAdjustableAction { direction in
            value.wrappedValue = min(max(value.wrappedValue + (direction == .increment ? 0.1 : -0.1), 0), 1)
        }
    }
}

// MARK: 10 Playback effects (Brink, Moonly speed menu) — speed and skip are real

private struct PlaybackEffectsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var rate: Float = 1
    @State private var skip: Double = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(12)).frame(width: 70, height: 70)
                MusicTitle(ctx: ctx, design: d, size: 18)
            }
            section("Playback Speed") {
                HStack(spacing: 8) {
                    ForEach([Float(0.8), 1, 1.2, 1.5, 2], id: \.self) { value in
                        Button { rate = value } label: {
                            VStack(spacing: 2) {
                                Text(String(format: "%.1f×", value)).font(d.type.font(17))
                                Text(value < 1 ? "Slow" : value == 1 ? "Normal" : "Fast").font(.caption2)
                            }
                            .frame(maxWidth: .infinity, minHeight: 58)
                            .background(RoundedRectangle(cornerRadius: 14).fill(rate == value ? d.palette.accent : d.palette.surface))
                            .foregroundStyle(rate == value ? d.palette.background[0] : d.palette.text)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            section("Skip Buttons") {
                Picker("Skip", selection: $skip) {
                    ForEach([15.0, 30, 60, 120], id: \.self) { Text("\(Int($0))s").tag($0) }
                }
                .pickerStyle(.segmented)
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 24)
            HStack {
                ModeButton(symbol: "gobackward", label: "Skip back", size: 60, tint: d.palette.text) { ctx.seek(ctx.currentTime - skip) }
                Spacer()
                PlayToggle(ctx: ctx, size: 76, fill: d.palette.text, tint: d.palette.background[0])
                Spacer()
                ModeButton(symbol: "goforward", label: "Skip forward", size: 60, tint: d.palette.text) { ctx.seek(ctx.currentTime + skip) }
            }
            MusicHeartControls(ctx: ctx, palette: d.palette).frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 20)
        .onChange(of: rate) { _, value in PlayerTuning.setRate(value, on: ctx.player) }
        .onDisappear { PlayerTuning.reset(ctx.player) }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(d.palette.dim)
            content()
        }
    }
}

// MARK: 11 Output picker (Apple News AirPlay) — real route picker

private struct RoutePicker: UIViewRepresentable {
    let tint: UIColor
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.tintColor = tint
        view.activeTintColor = tint
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

private struct OutputPickerLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 18) {
            MusicArtwork(ctx: ctx, shape: d.art).aspectRatio(1, contentMode: .fit).padding(.horizontal, 40)
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    MusicArtwork(ctx: ctx, shape: .rounded(8)).frame(width: 46, height: 46)
                    VStack(alignment: .leading) {
                        Text(ctx.title).font(d.type.font(15)).lineLimit(1)
                        Text(ctx.subtitle).font(.caption).foregroundStyle(d.palette.dim)
                    }
                    Spacer()
                }
                HStack {
                    Image(systemName: "iphone").frame(width: 28)
                    Text("Choose where the mix plays").font(.subheadline.weight(.semibold))
                    Spacer()
                    RoutePicker(tint: UIColor(d.palette.accent)).frame(width: 44, height: 44)
                        .accessibilityLabel("AirPlay and Bluetooth output")
                }
                .padding(.horizontal, 14).frame(height: 54)
                .background(Capsule().fill(d.palette.text.opacity(0.12)))
            }
            .padding(16)
            .background(d.palette.surface.opacity(0.9), in: RoundedRectangle(cornerRadius: 26))
            .padding(.horizontal, 16)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 24).padding(.horizontal, 24)
            MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.85)
            MusicHeartControls(ctx: ctx, palette: d.palette)
        }
    }
}

// MARK: 12 Stories (Instagram / BeReal segments)

private struct StoriesLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var held = false

    private var window: [VideoExperimentTimeline.Section] {
        let sections = ctx.timeline.sections
        guard !sections.isEmpty else { return [] }
        let start = max(0, min(ctx.trackIndex - 3, sections.count - 8))
        return Array(sections[start..<min(sections.count, start + 8)])
    }

    var body: some View {
        ZStack(alignment: .top) {
            MusicArtwork(ctx: ctx, shape: .rounded(0))
                .padding(.top, -64).padding(.bottom, -96)
                .ignoresSafeArea()
            HStack(spacing: 0) {
                Color.clear.contentShape(Rectangle()).onTapGesture { ctx.skipTrack(-1) }
                    .accessibilityLabel("Previous track").accessibilityAddTraits(.isButton)
                Color.clear.contentShape(Rectangle()).onTapGesture { ctx.skipTrack(1) }
                    .accessibilityLabel("Next track").accessibilityAddTraits(.isButton)
            }
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.3).onEnded { _ in
                if ctx.isPlaying { ctx.onPlayPause(); held = true }
            })
            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(window) { section in
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.35))
                                Capsule().fill(.white).frame(width: g.size.width * (section.end <= ctx.currentTime ? 1 : section.fraction(at: ctx.currentTime)))
                            }
                        }
                        .frame(height: 3)
                    }
                }
                HStack(spacing: 10) {
                    MusicArtwork(ctx: ctx, shape: .circle).frame(width: 36, height: 36)
                        .overlay(Circle().strokeBorder(d.palette.accent, lineWidth: 2))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(ctx.title).font(d.type.font(14)).lineLimit(1)
                        Text(ctx.subtitle).font(.caption2).opacity(0.8)
                    }
                    Spacer()
                    if held || !ctx.isPlaying {
                        ModeButton(symbol: "play.fill", label: "Play", size: 36, tint: .white) { held = false; ctx.onPlayPause() }
                    }
                }
                Spacer()
                HStack(spacing: 10) {
                    Text("Tap sides to change track · hold to pause").font(.footnote)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.horizontal, 14)
                        .background(Capsule().strokeBorder(.white.opacity(0.6)))
                    ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 44,
                               tint: ctx.isBookmarked ? heartTint(d.palette) : .white, action: ctx.onToggleBookmark)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.5), radius: 4)
            .padding(.horizontal, 12)
        }
    }
}

// MARK: 13 Listening streak (Brink stats, Strava, Noom, Quizlet)

private struct StreakCalendarLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(ctx.bookmarks.count)").font(d.type.font(72, weight: .light))
                    Text("moment streak").font(d.type.font(18, weight: .medium)).foregroundStyle(d.palette.dim)
                    Spacer()
                    Image(systemName: "flame.fill").font(.largeTitle).foregroundStyle(.orange)
                }
                Text("Every square is a track. Heart moments to light it up.").font(.subheadline).foregroundStyle(d.palette.dim)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
                    ForEach(ctx.timeline.sections) { section in
                        let hearts = ctx.bookmarks.filter { ctx.track(of: $0) == section.id }.count
                        let played = section.end <= ctx.currentTime
                        Button { ctx.seek(section.start) } label: {
                            Text("\(section.id + 1)")
                                .font(.caption.weight(.bold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(RoundedRectangle(cornerRadius: 8).fill(
                                    hearts > 0 ? d.palette.accent.opacity(min(1, 0.45 + Double(hearts) * 0.25))
                                    : played ? d.palette.accent.opacity(0.18) : d.palette.surface))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(section.id == ctx.trackIndex ? d.palette.text : .clear, lineWidth: 2))
                                .foregroundStyle(hearts > 0 ? d.palette.background[0] : d.palette.text)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Track \(section.id + 1), \(hearts) saved")
                    }
                }
                HStack { Text("Less"); ForEach(0..<4, id: \.self) { i in RoundedRectangle(cornerRadius: 3).fill(d.palette.accent.opacity(0.18 + Double(i) * 0.27)).frame(width: 14, height: 14) }; Text("More") }
                    .font(.caption).foregroundStyle(d.palette.dim)
                HStack(spacing: 12) {
                    MusicArtwork(ctx: ctx, shape: .rounded(10)).frame(width: 60, height: 60)
                    MusicTitle(ctx: ctx, design: d, size: 16, lines: 1)
                    PlayToggle(ctx: ctx, size: 48, fill: d.palette.text, tint: d.palette.background[0])
                    ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 48,
                               fill: d.palette.surface, tint: heartTint(d.palette), action: ctx.onToggleBookmark)
                }
                .padding(12)
                .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 20))
            }
            .padding(.horizontal, 18)
        }
    }
}

// MARK: 14 Listening stats (Brink stats, Mindvalley progress)

private struct StatsDashboardLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 14) {
                    ring(ctx.progress, label: "Mix", value: "\(Int(ctx.progress * 100))%")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Listening Stats").font(d.type.font(22))
                        Text(ctx.title).font(.subheadline).foregroundStyle(d.palette.dim).lineLimit(1)
                        HStack { PlayToggle(ctx: ctx, size: 44, fill: d.palette.text, tint: d.palette.background[0])
                            ModeButton(symbol: "forward.end.fill", label: "Next track", size: 44, tint: d.palette.text) { ctx.skipTrack(1) } }
                    }
                    Spacer()
                }
                .card(d.palette)
                HStack(spacing: 12) {
                    tile("\(ctx.trackIndex + 1)", "Track", "music.note")
                    tile("\(ctx.trackCount)", "Tracks", "square.stack")
                    tile("\(ctx.bookmarks.count)", "Hearts", "heart.fill")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("Top tracks by hearts").font(d.type.font(17))
                    let ranked = ctx.timeline.sections.map { s in (s, ctx.bookmarks.filter { ctx.track(of: $0) == s.id }.count) }
                        .filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(5)
                    if ranked.isEmpty { Text("Heart moments to rank tracks.").foregroundStyle(d.palette.dim) }
                    ForEach(Array(ranked), id: \.0.id) { section, count in
                        Button { ctx.seek(section.start) } label: {
                            HStack(spacing: 10) {
                                MusicTrackFrame(ctx: ctx, section: section).frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 8))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Track \(section.id + 1)").font(.subheadline.weight(.semibold))
                                    Capsule().fill(d.palette.accent).frame(width: CGFloat(count) * 40, height: 6)
                                }
                                Spacer()
                                Text("\(count)♥").font(.caption.weight(.bold))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .card(d.palette)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 24).padding(.horizontal, 4)
                MusicHeartControls(ctx: ctx, palette: d.palette)
            }
            .padding(.horizontal, 16)
        }
    }

    private func ring(_ value: Double, label: String, value text: String) -> some View {
        ZStack {
            Circle().stroke(d.palette.dim.opacity(0.25), lineWidth: 10)
            Circle().trim(from: 0, to: value).stroke(d.palette.accent, style: StrokeStyle(lineWidth: 10, lineCap: .round)).rotationEffect(.degrees(-90))
            Text(text).font(d.type.font(18)).monospacedDigit()
        }
        .frame(width: 96, height: 96)
        .accessibilityLabel("\(label) \(text)")
    }

    private func tile(_ value: String, _ label: String, _ symbol: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(d.palette.accent)
            Text(value).font(d.type.font(26)).monospacedDigit()
            Text(label.uppercased()).font(.caption2.weight(.bold)).foregroundStyle(d.palette.dim)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 14)
        .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

private extension View {
    func card(_ palette: MusicPalette) -> some View {
        padding(14).background(palette.surface, in: RoundedRectangle(cornerRadius: 20))
    }
}

// MARK: 15 Car mode (CarPlay-style, glanceable)

private struct CarModeLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                MusicArtwork(ctx: ctx, shape: .rounded(14)).frame(width: 120, height: 120)
                VStack(alignment: .leading, spacing: 6) {
                    Text(ctx.title).font(d.type.font(26)).lineLimit(2).minimumScaleFactor(0.6)
                    Text(ctx.subtitle).font(d.type.font(18, weight: .semibold)).foregroundStyle(d.palette.dim)
                }
                Spacer()
            }
            MusicScrubber(ctx: ctx, style: .thick, palette: d.palette, height: 26)
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    big("backward.fill", "Previous track") { ctx.skipTrack(-1) }
                    big(ctx.isPlaying ? "pause.fill" : "play.fill", ctx.isPlaying ? "Pause" : "Play", highlight: true, action: ctx.onPlayPause)
                    big("forward.fill", "Next track") { ctx.skipTrack(1) }
                }
                GridRow {
                    big("backward.end.fill", "Previous favourite", enabled: ctx.hasPreviousHeart) { ctx.jumpHeart(forward: false) }
                    big(ctx.isBookmarked ? "heart.fill" : "heart", "Save moment", tint: heartTint(d.palette), action: ctx.onToggleBookmark)
                    big("forward.end.fill", "Next favourite", enabled: ctx.hasNextHeart) { ctx.jumpHeart(forward: true) }
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func big(_ symbol: String, _ label: String, highlight: Bool = false, tint: Color? = nil, enabled: Bool = true,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 40, weight: .bold))
                .foregroundStyle(highlight ? d.palette.background[0] : (tint ?? d.palette.text))
                .frame(maxWidth: .infinity, minHeight: 118)
                .background(RoundedRectangle(cornerRadius: 22).fill(highlight ? d.palette.accent : d.palette.surface))
        }
        .buttonStyle(.plain)
        .disabled(!enabled || !ctx.isReady)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

// MARK: 16 Watch face (Apple Watch Now Playing, crown ring)

private struct WatchFaceLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var dragFraction: Double?

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 64, style: .continuous).fill(Color.black)
                    .overlay(RoundedRectangle(cornerRadius: 64, style: .continuous).strokeBorder(d.palette.surface, lineWidth: 10))
                VStack(spacing: 10) {
                    HStack {
                        Text(ctx.title).font(.system(size: 15, weight: .semibold, design: d.type.design)).lineLimit(1)
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 30)) { t in
                            Text(t.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute())).font(.system(size: 15, weight: .semibold))
                        }
                    }
                    .foregroundStyle(d.palette.accent == d.palette.text ? .white : d.palette.accent)
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.2), lineWidth: 8)
                        Circle().trim(from: 0, to: dragFraction ?? ctx.progress)
                            .stroke(d.palette.accent == d.palette.text ? .white : d.palette.accent, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        MusicArtwork(ctx: ctx, shape: .circle).padding(16)
                        PlayToggle(ctx: ctx, size: 56, fill: .black.opacity(0.55), tint: .white)
                    }
                    .frame(width: 170, height: 170)
                    HStack {
                        ModeButton(symbol: "backward.fill", label: "Previous track", size: 44, tint: .white) { ctx.skipTrack(-1) }
                        Spacer()
                        ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 44,
                                   tint: ctx.isBookmarked ? heartTint(d.palette) : .white, action: ctx.onToggleBookmark)
                        Spacer()
                        ModeButton(symbol: "forward.fill", label: "Next track", size: 44, tint: .white) { ctx.skipTrack(1) }
                    }
                }
                .padding(28)
            }
            .frame(width: 300, height: 350)
            .overlay(alignment: .trailing) {
                // Digital crown: drag vertically to scrub.
                Capsule().fill(d.palette.surface).frame(width: 18, height: 56)
                    .overlay(VStack(spacing: 3) { ForEach(0..<6, id: \.self) { _ in Rectangle().fill(.black.opacity(0.3)).frame(height: 1) } }.padding(.horizontal, 3))
                    .offset(x: 14)
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard ctx.isReady else { return }
                            dragFraction = min(max(ctx.progress - v.translation.height / 1500, 0), 1)
                        }
                        .onEnded { _ in
                            if let dragFraction { ctx.seek(fraction: dragFraction) }
                            dragFraction = nil
                        })
                    .accessibilityLabel("Digital crown")
                    .accessibilityAdjustableAction { direction in ctx.seek(ctx.currentTime + (direction == .increment ? 60 : -60)) }
            }
            Text("Turn the crown to scrub").font(.footnote).foregroundStyle(d.palette.dim)
            Spacer()
        }
    }
}

// MARK: 17 Big numeral (Messages countdown, pushr sets)

private struct BigNumeralLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 18) {
            Text("TRACK").font(.system(size: 15, weight: .bold)).tracking(3).foregroundStyle(d.palette.dim)
            Text("\(ctx.trackIndex + 1)")
                .font(d.type.font(220, weight: .black))
                .minimumScaleFactor(0.4)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.spring(duration: 0.5), value: ctx.trackIndex)
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    Text("\(ctx.trackIndex + 1)").font(d.type.font(220, weight: .black)).minimumScaleFactor(0.4)
                        .scaleEffect(y: -0.35, anchor: .bottom).blur(radius: 6).opacity(0.15).offset(y: 60)
                        .accessibilityHidden(true)
                }
                .gesture(DragGesture(minimumDistance: 30).onEnded { v in ctx.skipTrack(v.translation.width < 0 || v.translation.height < 0 ? 1 : -1) })
                .accessibilityLabel("Track \(ctx.trackIndex + 1). Swipe to change")
            HStack(spacing: 10) {
                ModeButton(symbol: "sun.max.fill", label: "Save moment", size: 56, fill: d.palette.surface,
                           tint: ctx.isBookmarked ? heartTint(d.palette) : d.palette.text, action: ctx.onToggleBookmark)
                Text("TOTAL \(ctx.trackCount)").font(.subheadline.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 56).background(Capsule().fill(d.palette.surface))
            }
            HStack(spacing: 10) {
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 56)
                    .padding(.horizontal, 16).background(Capsule().fill(d.palette.surface))
                PlayToggle(ctx: ctx, size: 56, fill: d.palette.surface, tint: d.palette.text)
                ModeButton(symbol: "forward.end.fill", label: "Next track", size: 56, fill: d.palette.accent, tint: d.palette.background[0]) { ctx.skipTrack(1) }
            }
        }
        .padding(.horizontal, 18)
    }
}

// MARK: 18 Breathing (Alan, Breathwrk, Calm)

private struct BreathingLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            MusicTitle(ctx: ctx, design: d, size: 20, alignment: .center)
            Spacer()
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !ctx.isPlaying || reduceMotion)) { timeline in
                // Four seconds in, four out, tied to real time while playing.
                let phase: Double = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 8) / 8
                let breath: CGFloat = ctx.isPlaying && !reduceMotion ? CGFloat(0.5 - 0.5 * cos(phase * 2 * Double.pi)) : 0.5
                BreathRings(ctx: ctx, palette: d.palette, type: d.type, inhale: phase < 0.5, breath: breath)
            }
            Spacer()
            HStack(spacing: 28) {
                ModeButton(symbol: "backward.fill", label: "Previous track", size: 52, tint: d.palette.text) { ctx.skipTrack(-1) }
                PlayToggle(ctx: ctx, size: 72, fill: d.palette.surface, tint: d.palette.accent)
                ModeButton(symbol: ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", size: 52,
                           tint: heartTint(d.palette), action: ctx.onToggleBookmark)
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 22).padding(.horizontal, 30)
        }
    }
}

private struct BreathRings: View {
    let ctx: MusicPlayerContext
    let palette: MusicPalette
    let type: MusicType
    let inhale: Bool
    let breath: CGFloat

    var body: some View {
        VStack(spacing: 18) {
            Text(inhale ? "Inhale" : "Exhale").font(type.font(26, weight: .medium)).foregroundStyle(palette.dim)
            ZStack {
                ForEach(0..<3, id: \.self) { ring in
                    let size: CGFloat = 150 + 110 * breath + CGFloat(2 - ring) * 30
                    Circle().fill(palette.accent.opacity(0.12 + Double(ring) * 0.08)).frame(width: size, height: size)
                }
                let art: CGFloat = 150 + 60 * breath
                MusicArtwork(ctx: ctx, shape: .circle).frame(width: art, height: art)
            }
            .frame(height: 330)
        }
    }
}

// MARK: 19 Bedside (Me+ sleep tracking, Hatch)

private struct BedsideLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var holding = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Playing… put it down and rest.").font(.subheadline).foregroundStyle(d.palette.dim)
            TimelineView(.periodic(from: .now, by: 30)) { t in
                Text(t.date.formatted(.dateTime.hour().minute()))
                    .font(d.type.font(76, weight: .light)).monospacedDigit()
            }
            Text("Track \(ctx.trackIndex + 1) of \(ctx.trackCount)").font(.subheadline).underline().foregroundStyle(d.palette.dim)
            Spacer()
            HStack(spacing: 14) {
                Button(action: ctx.onPlayPause) { Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill").font(.title2) }
                    .buttonStyle(.plain).accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
                VStack(alignment: .leading, spacing: 2) {
                    Text(ctx.title).font(d.type.font(15)).lineLimit(1)
                    Text("\(ctx.trackCount - ctx.trackIndex - 1) tracks left · mix").font(.caption).foregroundStyle(d.palette.dim)
                }
                Spacer()
                Button(action: ctx.onToggleBookmark) {
                    Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart").foregroundStyle(heartTint(d.palette))
                }
                .buttonStyle(.plain).accessibilityLabel("Save moment")
            }
            .padding(14)
            .background(d.palette.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 16)
            Spacer()
            Text(holding ? "Release to stop" : "Hold to stop")
                .font(.headline)
                .frame(width: 220, height: 56)
                .background(Capsule().fill(d.palette.accent.opacity(holding ? 1 : 0.85)))
                .foregroundStyle(d.palette.background[0])
                .scaleEffect(holding ? 1.08 : 1)
                .animation(.spring(duration: 0.3), value: holding)
                .onLongPressGesture(minimumDuration: 1.0, pressing: { holding = $0 }) {
                    if ctx.isPlaying { ctx.onPlayPause() }
                    holding = false
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Hold to stop playback")
                .accessibilityAction { if ctx.isPlaying { ctx.onPlayPause() } }
            MusicScrubber(ctx: ctx, style: .hairline, palette: d.palette, height: 20).padding(.horizontal, 30)
        }
    }
}

// MARK: 20 Marquee (Weverse scrolling title, LED signs)

private struct MarqueeLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            GeometryReader { g in
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !ctx.isPlaying || reduceMotion)) { timeline in
                    let text = "\(ctx.title.uppercased()) ✦ TRACK \(ctx.trackIndex + 1) ✦ "
                    let width = CGFloat(text.count) * 30
                    let shift = reduceMotion ? 0 : CGFloat(timeline.date.timeIntervalSinceReferenceDate * 60).truncatingRemainder(dividingBy: width)
                    HStack(spacing: 0) {
                        ForEach(0..<3, id: \.self) { _ in
                            Text(text).font(d.type.font(52, weight: .black)).fixedSize()
                        }
                    }
                    .offset(x: -shift)
                    .frame(width: g.size.width, alignment: .leading)
                    .clipped()
                }
            }
            .frame(height: 70)
            .accessibilityLabel(ctx.title)
            MusicArtwork(ctx: ctx, shape: d.art).aspectRatio(1, contentMode: .fit).padding(.horizontal, 60)
                .shadow(color: d.palette.accent.opacity(0.5), radius: 30)
            HStack(spacing: 22) {
                Label("\(ctx.bookmarks.count)", systemImage: "heart.fill")
                Label("\(ctx.trackCount)", systemImage: "square.stack.fill")
                Label("\(Int(ctx.progress * 100))%", systemImage: "chart.bar.fill")
            }
            .font(.footnote.weight(.bold)).foregroundStyle(d.palette.dim)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 26).padding(.horizontal, 24)
            MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.85)
            MusicHeartControls(ctx: ctx, palette: d.palette)
        }
    }
}
