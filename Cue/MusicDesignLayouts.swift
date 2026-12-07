import SwiftUI
import AVKit
import os

/// Renders one catalogue entry as a complete, working player.
struct MusicDesignView: View {
    let design: MusicDesign
    let ctx: MusicPlayerContext
    var topInset: CGFloat = 64
    var bottomInset: CGFloat = 96

    var body: some View {
        ZStack {
            MusicBackdrop(ctx: ctx, style: design.background, palette: design.palette)
            layout
                .padding(.top, topInset)
                .padding(.bottom, bottomInset)
        }
        .foregroundStyle(design.palette.text)
        .tint(design.palette.accent)
        .environment(\.colorScheme, design.palette.dark ? .dark : .light)
        .accessibilityIdentifier("music.design.\(design.id)")
    }

    @ViewBuilder private var layout: some View {
        switch design.layout {
        case .classic: ClassicLayout(d: design, ctx: ctx)
        case .canvas: CanvasLayout(d: design, ctx: ctx)
        case .vinyl: VinylLayout(d: design, ctx: ctx)
        case .turntable: TurntableLayout(d: design, ctx: ctx)
        case .clickWheel: ClickWheelLayout(d: design, ctx: ctx)
        case .retroPanel: RetroPanelLayout(d: design, ctx: ctx)
        case .waveform: WaveformLayout(d: design, ctx: ctx)
        case .bigType: BigTypeLayout(d: design, ctx: ctx)
        case .orb: OrbLayout(d: design, ctx: ctx)
        case .card: CardLayout(d: design, ctx: ctx)
        case .splitQueue: SplitQueueLayout(d: design, ctx: ctx)
        case .dotMatrix: DotMatrixLayout(d: design, ctx: ctx)
        case .deck: DeckLayout(d: design, ctx: ctx)
        case .glassHUD: GlassHUDLayout(d: design, ctx: ctx)
        case .lyrics: LyricsLayout(d: design, ctx: ctx)
        case .stackList: StackListLayout(d: design, ctx: ctx)
        case .terminal: TerminalLayout(d: design, ctx: ctx)
        case .island: IslandLayout(d: design, ctx: ctx)
        case .sheet: SheetLayout(d: design, ctx: ctx)
        case .sideRail: SideRailLayout(d: design, ctx: ctx)
        default:
            if design.layout.group == 3 {
                LibraryFamilyLayout(d: design, ctx: ctx)
            } else if design.layout.group == 2 {
                ModeFamilyLayout(d: design, ctx: ctx)
            } else {
                VideoFamilyLayout(d: design, ctx: ctx)
            }
        }
    }
}

// MARK: - Classic (Apple Music, Matter, Nibble, Calm Sleep)

private struct ClassicLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width - 48, g.size.height * 0.46)
            VStack(spacing: 18) {
                Spacer(minLength: 0)
                MusicArtwork(ctx: ctx, shape: d.art, spinning: d.art == .circle)
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(d.palette.dark ? 0.5 : 0.18), radius: 24, y: 12)
                    .scaleEffect(ctx.isPlaying ? 1 : 0.9)
                    .animation(.spring(duration: 0.45, bounce: 0.3), value: ctx.isPlaying)
                Spacer(minLength: 0)
                MusicTitle(ctx: ctx, design: d, size: 22)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 36)
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette)
                MusicHeartControls(ctx: ctx, palette: d.palette)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Canvas (Spotify, Breathwrk, Opal, Oura)

private struct CanvasLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(6))
                    .frame(width: 52, height: 52)
                MusicTitle(ctx: ctx, design: d, size: 22, lines: 1)
                Button(action: ctx.onToggleBookmark) {
                    Image(systemName: ctx.isBookmarked ? "checkmark.circle.fill" : "plus.circle")
                        .font(.system(size: 28))
                        .foregroundStyle(ctx.isBookmarked ? d.palette.accent : d.palette.text)
                        .symbolEffect(.bounce, value: ctx.isBookmarked)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 30)
            HStack {
                Button { ctx.jumpHeart(forward: false) } label: { Image(systemName: "shuffle") }
                    .accessibilityLabel("Previous favourite")
                    .disabled(!ctx.hasPreviousHeart)
                Spacer()
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.9)
                Spacer()
                Button { ctx.jumpHeart(forward: true) } label: { Image(systemName: "repeat") }
                    .accessibilityLabel("Next favourite")
                    .disabled(!ctx.hasNextHeart)
            }
            .font(.system(size: 20, weight: .semibold))
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 22)
    }
}

// MARK: - Vinyl (Liven, Bump, Instagram)

private struct VinylLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width - 60, g.size.height * 0.5)
            VStack(spacing: 18) {
                Spacer(minLength: 0)
                ZStack(alignment: .topTrailing) {
                    Record(ctx: ctx, palette: d.palette, labelFraction: 0.42)
                        .frame(width: side, height: side)
                    Tonearm(playing: ctx.isPlaying, color: d.palette.dim)
                        .frame(width: side * 0.22, height: side * 0.7)
                        .offset(x: side * 0.12, y: -side * 0.04)
                }
                Spacer(minLength: 0)
                MusicTitle(ctx: ctx, design: d, size: 22, alignment: .center)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 34)
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette)
                MusicHeartControls(ctx: ctx, palette: d.palette)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
    }
}

struct Record: View {
    let ctx: MusicPlayerContext
    let palette: MusicPalette
    var labelFraction: CGFloat = 0.4

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(Color(white: 0.06))
                ForEach(0..<14, id: \.self) { ring in
                    Circle().strokeBorder(Color.white.opacity(ring % 3 == 0 ? 0.08 : 0.035), lineWidth: 1)
                        .padding(side * (0.04 + CGFloat(ring) * 0.021))
                }
                Circle().fill(AngularGradient(colors: [.white.opacity(0.0), .white.opacity(0.12), .white.opacity(0.0),
                                                       .white.opacity(0.1), .white.opacity(0.0)], center: .center))
                MusicArtwork(ctx: ctx, shape: .circle)
                    .frame(width: side * labelFraction, height: side * labelFraction)
                Circle().fill(palette.background[0]).frame(width: side * 0.04)
            }
            .frame(width: side, height: side)
            .modifier(RecordSpin(active: ctx.isPlaying))
            .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

private struct RecordSpin: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double = 0

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !active || reduceMotion)) { timeline in
            content.rotationEffect(.degrees(active && !reduceMotion
                ? timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8 * 360
                : 0))
        }
    }
}

private struct Tonearm: View {
    let playing: Bool
    let color: Color

    var body: some View {
        ZStack(alignment: .top) {
            Circle().fill(color).frame(width: 22, height: 22)
            Capsule().fill(color).frame(width: 5)
                .padding(.top, 10)
            RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 16, height: 26)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .rotationEffect(.degrees(playing ? 22 : 4), anchor: .top)
        .animation(.spring(duration: 0.8, bounce: 0.2), value: playing)
        .accessibilityHidden(true)
    }
}

// MARK: - Turntable (MD Vinyl, Poolsuite Mixtapes)

private struct TurntableLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        GeometryReader { g in
            let side = g.size.width * 1.15
            VStack(alignment: .leading, spacing: 16) {
                Record(ctx: ctx, palette: d.palette, labelFraction: 0.48)
                    .frame(width: side, height: side)
                    .offset(x: -side * 0.28)
                    .frame(width: g.size.width, height: min(side, g.size.height * 0.55), alignment: .leading)
                    .clipped()
                    .overlay(alignment: .topTrailing) {
                        Tonearm(playing: ctx.isPlaying, color: d.palette.dim)
                            .frame(width: 40, height: min(side, g.size.height * 0.55) * 0.7)
                            .padding(.trailing, 30)
                    }
                MusicTitle(ctx: ctx, design: d, size: 24)
                    .padding(.horizontal, 24)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 30)
                    .padding(.horizontal, 24)
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    turntableButton(ctx.isPlaying ? "PAUSE" : "PLAY", action: ctx.onPlayPause)
                    Spacer()
                    turntableButton("◀︎◀︎") { ctx.skipTrack(-1) }
                    turntableButton("▶︎▶︎") { ctx.skipTrack(1) }
                    turntableButton(ctx.isBookmarked ? "♥︎" : "♡", action: ctx.onToggleBookmark)
                }
                .padding(.horizontal, 24)
            }
        }
    }

    private func turntableButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(d.type.font(13, weight: .bold))
                .frame(minWidth: 58, minHeight: 38)
                .background(Capsule().fill(d.palette.surface))
                .overlay(Capsule().strokeBorder(d.palette.dim.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
    }
}

// MARK: - Click wheel (Brink iPod)

private struct ClickWheelLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var lastAngle: Double?
    @State private var scrubTime: TimeInterval?
    @State private var ticks = 0

    var body: some View {
        GeometryReader { g in
            let wheel = min(g.size.width - 90, g.size.height * 0.42)
            VStack(spacing: 22) {
                screen
                    .frame(height: max(160, g.size.height * 0.36))
                Spacer(minLength: 0)
                ZStack {
                    Circle().fill(d.palette.surface)
                        .overlay(Circle().fill(Color.white.opacity(0.28)))
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                    Text("MENU").font(.system(size: 15, weight: .bold)).foregroundStyle(Color.gray)
                        .offset(y: -wheel * 0.36)
                        .onTapGesture { ctx.onToggleBookmark() }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Favourite this moment")
                    Image(systemName: "backward.end.alt.fill").foregroundStyle(Color.gray)
                        .offset(x: -wheel * 0.36)
                        .onTapGesture { ctx.skipTrack(-1) }
                        .accessibilityAddTraits(.isButton).accessibilityLabel("Previous track")
                    Image(systemName: "forward.end.alt.fill").foregroundStyle(Color.gray)
                        .offset(x: wheel * 0.36)
                        .onTapGesture { ctx.skipTrack(1) }
                        .accessibilityAddTraits(.isButton).accessibilityLabel("Next track")
                    Image(systemName: "playpause.fill").foregroundStyle(Color.gray)
                        .offset(y: wheel * 0.36)
                        .onTapGesture { ctx.onPlayPause() }
                        .accessibilityAddTraits(.isButton).accessibilityLabel("Play or pause")
                    Circle().fill(d.palette.surface)
                        .overlay(Circle().fill(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .bottom)))
                        .frame(width: wheel * 0.38)
                        .onTapGesture { ctx.onPlayPause() }
                        .accessibilityAddTraits(.isButton).accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
                }
                .font(.system(size: 18, weight: .bold))
                .frame(width: wheel, height: wheel)
                .gesture(wheelScrub(side: wheel))
                .sensoryFeedback(.selection, trigger: ticks)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 30)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 36).fill(d.palette.surface)
                .overlay(RoundedRectangle(cornerRadius: 36).fill(LinearGradient(colors: [.white.opacity(0.18), .black.opacity(0.12)], startPoint: .top, endPoint: .bottom))))
            .padding(.horizontal, 18)
        }
    }

    private var screen: some View {
        VStack(spacing: 8) {
            HStack {
                Spacer()
                Text(scrubTime == nil ? "Now Playing" : "Scrubbing").font(.system(size: 13, weight: .semibold))
                Spacer()
                Image(systemName: ctx.isPlaying ? "play.fill" : "pause.fill").font(.system(size: 10))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(LinearGradient(colors: [Color(white: 0.9), Color(white: 0.75)], startPoint: .top, endPoint: .bottom))
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(4))
                    .frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ctx.title).font(.system(size: 15, weight: .bold)).lineLimit(2)
                    Text(ctx.subtitle).font(.system(size: 12)).foregroundStyle(Color.gray)
                    if !ctx.bookmarks.isEmpty {
                        Label("\(ctx.bookmarks.count)", systemImage: "heart.fill").font(.system(size: 11)).foregroundStyle(Color.pink)
                    }
                }
                .foregroundStyle(Color.black)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            GeometryReader { bar in
                let fraction = scrubTime.map { ctx.duration > 0 ? $0 / ctx.duration : 0 } ?? ctx.progress
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color(white: 0.85))
                    Rectangle().fill(LinearGradient(colors: [Color(red: 0.5, green: 0.7, blue: 1), Color(red: 0.2, green: 0.45, blue: 0.9)], startPoint: .top, endPoint: .bottom))
                        .frame(width: bar.size.width * fraction)
                }
            }
            .frame(height: 8)
            .padding(.horizontal, 10)
            Spacer(minLength: 0)
        }
        .background(Color(white: 0.98))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.black, lineWidth: 6))
    }

    /// Circular drag on the wheel scrubs: one full turn moves a tenth of the mix.
    private func wheelScrub(side: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard ctx.isReady else { return }
                let center = CGPoint(x: side / 2, y: side / 2)
                let angle = atan2(value.location.y - center.y, value.location.x - center.x)
                if let lastAngle {
                    var delta = angle - lastAngle
                    if delta > .pi { delta -= 2 * .pi }
                    if delta < -.pi { delta += 2 * .pi }
                    let base = scrubTime ?? ctx.currentTime
                    let next = min(max(base + delta / (2 * .pi) * ctx.duration / 10, 0), ctx.duration)
                    if Int(next / 30) != Int(base / 30) { ticks += 1 }
                    scrubTime = next
                }
                lastAngle = angle
            }
            .onEnded { _ in
                if let scrubTime { ctx.seek(scrubTime) }
                scrubTime = nil
                lastAngle = nil
            }
    }
}

// MARK: - Retro hardware (Poolsuite FM)

private struct RetroPanelLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 6) {
                Text("HIGH QUALITY ULTRA SUMMER SOUND")
                    .font(.system(size: 10, weight: .heavy).italic())
                    .foregroundStyle(.white)
                MusicArtwork(ctx: ctx, shape: .rounded(2))
                    .aspectRatio(1.25, contentMode: .fit)
                Text("ELECTRONIC SHOCK PROTECTION  ·  CUE SOUND")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.black))
            panel {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ctx.title).font(d.type.font(15)).lineLimit(1)
                        Text(ctx.subtitle).font(d.type.font(11, weight: .regular)).foregroundStyle(d.palette.dim)
                    }
                    Spacer()
                    Button(action: ctx.onToggleBookmark) {
                        Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart")
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")
                }
            }
            panel { MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 22) }
            HStack(spacing: 10) {
                retroKey(ctx.isPlaying ? "pause.fill" : "play.fill", highlighted: true, label: ctx.isPlaying ? "Pause" : "Play", action: ctx.onPlayPause)
                Grille().frame(width: 70, height: 44)
                retroKey("backward.end.fill", label: "Previous track") { ctx.skipTrack(-1) }
                retroKey("forward.end.fill", label: "Next track") { ctx.skipTrack(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    private func panel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8).fill(d.palette.surface))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(d.palette.text, lineWidth: 1.5))
    }

    private func retroKey(_ symbol: String, highlighted: Bool = false, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .black))
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(RoundedRectangle(cornerRadius: 6).fill(highlighted ? d.palette.accent : d.palette.surface))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(d.palette.text, lineWidth: 1.5))
                .shadow(color: d.palette.text, radius: 0, x: 2, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
        .accessibilityLabel(label)
    }
}

private struct Grille: View {
    var body: some View {
        VStack(spacing: 2) {
            Text("DYNAMIC\nSTEREO").font(.system(size: 6, weight: .black)).multilineTextAlignment(.center)
            Canvas { context, size in
                for row in 0..<4 {
                    for column in 0..<12 {
                        let rect = CGRect(x: CGFloat(column) * size.width / 12 + 1, y: CGFloat(row) * size.height / 4 + 1, width: 2.5, height: 2.5)
                        context.fill(Path(ellipseIn: rect), with: .foreground)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Waveform (SoundCloud, ElevenLabs, Journal)

private struct WaveformLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                MusicArtwork(ctx: ctx, shape: d.art)
                    .frame(width: 84, height: 84)
                MusicTitle(ctx: ctx, design: d, size: 20)
            }
            Spacer(minLength: 0)
            MusicScrubber(ctx: ctx, style: .waveform, palette: d.palette, height: 150)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 18).fill(d.palette.surface.opacity(0.5)))
            Spacer(minLength: 0)
            HStack {
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.9)
                Spacer()
                MusicHeartControls(ctx: ctx, palette: d.palette, spacing: 4)
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - Big type (Neuecast, Apple Photos memories, Forest)

private struct BigTypeLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(ctx.subtitle.uppercased())
                .font(d.type.font(13, weight: .semibold))
                .tracking(2)
                .foregroundStyle(d.palette.dim)
            Text(d.type == .mono ? ctx.title.uppercased() : ctx.title)
                .font(d.type.font(64))
                .minimumScaleFactor(0.3)
                .lineLimit(5)
                .foregroundStyle(d.palette.text)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 30)
            HStack {
                Button(action: ctx.onToggleBookmark) {
                    Image(systemName: ctx.isBookmarked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 22)).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")
                Spacer()
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.85)
                Spacer()
                Button { ctx.jumpHeart(forward: true) } label: {
                    Image(systemName: "text.line.first.and.arrowtriangle.forward").font(.system(size: 20)).frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .disabled(!ctx.hasNextHeart)
                .accessibilityLabel("Next favourite")
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
    }
}

// MARK: - Orb (Moonly, Noom, Mindvalley)

private struct OrbLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width - 120, g.size.height * 0.34)
            VStack(spacing: 22) {
                MusicTitle(ctx: ctx, design: d, size: 24, alignment: .center)
                    .padding(.top, 8)
                Spacer(minLength: 0)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !ctx.isPlaying || reduceMotion)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    ZStack {
                        ForEach(0..<4, id: \.self) { ring in
                            let pulse = ctx.isPlaying && !reduceMotion ? 0.04 * sin(t * 1.6 + Double(ring)) : 0
                            Circle()
                                .strokeBorder(d.palette.accent.opacity(0.5 - Double(ring) * 0.1), lineWidth: 2)
                                .frame(width: side * (1.2 + CGFloat(ring) * 0.28 + CGFloat(pulse)),
                                       height: side * (1.2 + CGFloat(ring) * 0.28 + CGFloat(pulse)))
                        }
                        MusicArtwork(ctx: ctx, shape: .circle)
                            .frame(width: side, height: side)
                            .overlay(Circle().strokeBorder(d.palette.accent, lineWidth: 3))
                        Button(action: ctx.onPlayPause) {
                            Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 30, weight: .bold))
                                .frame(width: 76, height: 76)
                                .glassEffect(.regular.interactive(), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!ctx.isReady)
                        .accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
                    }
                }
                .frame(height: min(side * 1.9, g.size.height * 0.62))
                .clipped()
                Spacer(minLength: 0)
                HStack(spacing: 40) {
                    Button { ctx.skipTrack(-1) } label: { Image(systemName: "gobackward").frame(width: 44, height: 44) }
                        .accessibilityLabel("Previous track")
                    Button(action: ctx.onToggleBookmark) {
                        Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")
                    Button { ctx.skipTrack(1) } label: { Image(systemName: "goforward").frame(width: 44, height: 44) }
                        .accessibilityLabel("Next track")
                }
                .font(.system(size: 22, weight: .semibold))
                .buttonStyle(.plain)
                .disabled(!ctx.isReady)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 34)
                    .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

// MARK: - Floating card (TIDE)

private struct CardLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 16) {
                    current
                    ForEach(upcoming) { section in
                        Button { ctx.seek(section.start) } label: {
                            HStack(spacing: 14) {
                                MusicTrackFrame(ctx: ctx, section: section)
                                    .frame(width: 70, height: 70)
                                    .clipShape(Circle())
                                Text("Track \(section.id + 1)").font(d.type.font(18))
                                Spacer()
                                if !ctx.bookmarks.filter({ ctx.timeline.sectionIndex(at: $0.timestamp) == section.id }).isEmpty {
                                    Image(systemName: "heart.fill").foregroundStyle(d.palette.accent)
                                }
                            }
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: 26).fill(d.palette.surface.opacity(0.7)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 20)
                .id("top")
            }
            .onChange(of: ctx.trackIndex) { _, _ in withAnimation { proxy.scrollTo("top", anchor: .top) } }
        }
    }

    private var upcoming: [VideoExperimentTimeline.Section] {
        let sections = ctx.timeline.sections
        guard !sections.isEmpty else { return [] }
        return (1...min(8, sections.count)).compactMap { offset in
            let index = ctx.trackIndex + offset
            return index < sections.count ? sections[index] : nil
        }
    }

    private var current: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(d.palette.dim)
                Spacer()
                MusicArtwork(ctx: ctx, shape: .circle)
                    .frame(width: 190, height: 190)
                Spacer()
                Image(systemName: "waveform").foregroundStyle(d.palette.dim)
            }
            HStack(alignment: .bottom) {
                MusicTitle(ctx: ctx, design: d, size: 30)
                Button(action: ctx.onToggleBookmark) {
                    Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart")
                        .frame(width: 48, height: 48)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")
                Button(action: ctx.onPlayPause) {
                    Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 48, height: 48)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
            }
            .buttonStyle(.plain)
            .disabled(!ctx.isReady)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 26)
        }
        .padding(20)
        .background {
            ZStack {
                if let player = ctx.player { BlurredBackgroundVideoView(player: player) }
                d.palette.surface.opacity(0.55)
            }
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).strokeBorder(.white.opacity(0.12)))
    }
}

// MARK: - Player + queue (Shazam, Hulu, NYTimes)

private struct SplitQueueLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 12) {
            MusicArtwork(ctx: ctx, shape: d.art, fit: true)
                .aspectRatio(16 / 9, contentMode: .fit)
                .padding(.horizontal, 12)
            HStack {
                MusicTitle(ctx: ctx, design: d, size: 18, lines: 1)
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.7)
            }
            .padding(.horizontal, 16)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 24)
                .padding(.horizontal, 16)
            ScrollViewReader { proxy in
                List {
                    ForEach(ctx.timeline.sections) { section in
                        row(section).id(section.id)
                            .listRowBackground(section.id == ctx.trackIndex ? d.palette.accent.opacity(0.18) : Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onAppear { proxy.scrollTo(ctx.trackIndex, anchor: .top) }
                .onChange(of: ctx.trackIndex) { _, index in withAnimation { proxy.scrollTo(index, anchor: .top) } }
            }
        }
    }

    private func row(_ section: VideoExperimentTimeline.Section) -> some View {
        let isCurrent = section.id == ctx.trackIndex
        let hearts = ctx.bookmarks.filter { ctx.timeline.sectionIndex(at: $0.timestamp) == section.id }
        return Button { ctx.seek(section.start) } label: {
            HStack(spacing: 12) {
                MusicTrackFrame(ctx: ctx, section: section)
                    .frame(width: 88, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(isCurrent ? "NOW PLAYING" : "UP NEXT").font(d.type.font(10, weight: .heavy)).foregroundStyle(d.palette.accent)
                        .opacity(isCurrent || section.id == ctx.trackIndex + 1 ? 1 : 0)
                    Text("Track \(section.id + 1)").font(d.type.font(16, weight: .semibold))
                }
                Spacer()
                if !hearts.isEmpty { Image(systemName: "heart.fill").foregroundStyle(Color.pink) }
                if isCurrent { EqualizerBars(color: d.palette.accent).frame(width: 16, height: 14) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(d.palette.text)
    }
}

// MARK: - Dot matrix (Perplexity)

private struct DotMatrixLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            MusicArtwork(ctx: ctx, shape: d.art)
                .frame(width: 120, height: 120)
                .opacity(0.9)
            Text(ctx.title)
                .font(d.type.font(26, weight: .regular))
                .multilineTextAlignment(.center)
                .lineLimit(3)
            MusicScrubber(ctx: ctx, style: .dotMatrix, palette: d.palette, height: 40)
            MusicHeartControls(ctx: ctx, palette: d.palette)
            Spacer()
            Button(action: ctx.onPlayPause) {
                Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .frame(width: 60, height: 60)
                    .background(Circle().fill(d.palette.surface))
                    .overlay(Circle().strokeBorder(d.palette.dim.opacity(0.4)))
            }
            .buttonStyle(.plain)
            .disabled(!ctx.isReady)
            .accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
        }
        .padding(.horizontal, 20)
    }
}

// MARK: - DJ deck (Spotify mix, djay)

private struct DeckLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var lastAngle: Double?
    @State private var jogTime: TimeInterval?

    var body: some View {
        GeometryReader { g in
            let platter = min(g.size.width - 60, g.size.height * 0.45)
            VStack(spacing: 14) {
                HStack {
                    MusicTitle(ctx: ctx, design: d, size: 17, lines: 1)
                    Text("\(Int(118 + ctx.progress * 10)) BPM")
                        .font(.system(size: 13, weight: .heavy, design: .monospaced))
                        .foregroundStyle(d.palette.accent)
                }
                MusicScrubber(ctx: ctx, style: .waveform, palette: d.palette, height: 46)
                ZStack {
                    Circle().fill(d.palette.surface)
                    Circle().strokeBorder(d.palette.accent.opacity(0.7), lineWidth: 3).padding(6)
                    Record(ctx: ctx, palette: d.palette, labelFraction: 0.55)
                        .padding(18)
                    Capsule().fill(d.palette.accent).frame(width: 4, height: platter * 0.12)
                        .offset(y: -platter / 2 + platter * 0.08)
                }
                .frame(width: platter, height: platter)
                .gesture(jog(side: platter))
                .accessibilityLabel("Jog wheel")
                .accessibilityAdjustableAction { direction in
                    ctx.seek(ctx.currentTime + (direction == .increment ? 15 : -15))
                }
                pads
                HStack(spacing: 12) {
                    deckButton(ctx.isPlaying ? "pause.fill" : "play.fill", tint: d.palette.accent, label: "Play or pause", action: ctx.onPlayPause)
                    deckButton("backward.end.fill", tint: d.palette.surface, label: "Previous track") { ctx.skipTrack(-1) }
                    deckButton("forward.end.fill", tint: d.palette.surface, label: "Next track") { ctx.skipTrack(1) }
                    deckButton(ctx.isBookmarked ? "heart.fill" : "heart", tint: d.palette.surface,
                               label: "Set cue", action: ctx.onToggleBookmark)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    /// Hearts become hot cues. Empty pads set a cue at the playhead.
    private var pads: some View {
        let hearts = ctx.sortedHearts
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(0..<8, id: \.self) { index in
                let heart = index < hearts.count ? hearts[index] : nil
                let hue = Double(index) / 8
                Button {
                    if let heart { ctx.seek(heart.timestamp) } else { ctx.onToggleBookmark() }
                } label: {
                    Text(heart == nil ? "+" : "\(index + 1)")
                        .font(.system(size: 15, weight: .heavy, design: .monospaced))
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .fill(heart == nil ? d.palette.surface : Color(hue: hue, saturation: 0.8, brightness: 0.95)))
                        .foregroundStyle(heart == nil ? d.palette.dim : .black)
                }
                .buttonStyle(.plain)
                .disabled(!ctx.isReady)
                .accessibilityLabel(heart == nil ? "Set cue \(index + 1)" : "Jump to cue \(index + 1)")
            }
        }
    }

    private func deckButton(_ symbol: String, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .bold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 10).fill(tint))
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
        .accessibilityLabel(label)
    }

    /// One platter turn nudges the mix by a minute, like a jog wheel.
    private func jog(side: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard ctx.isReady else { return }
                let angle = atan2(value.location.y - side / 2, value.location.x - side / 2)
                if let lastAngle {
                    var delta = angle - lastAngle
                    if delta > .pi { delta -= 2 * .pi }
                    if delta < -.pi { delta += 2 * .pi }
                    jogTime = min(max((jogTime ?? ctx.currentTime) + delta / (2 * .pi) * 60, 0), ctx.duration)
                }
                lastAngle = angle
            }
            .onEnded { _ in
                if let jogTime { ctx.seek(jogTime) }
                jogTime = nil
                lastAngle = nil
            }
    }
}

// MARK: - Glass HUD (Apple TV, Apple Store, Calm Sleep)

private struct GlassHUDLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                MusicTitle(ctx: ctx, design: d, size: 24, lines: 2)
                Spacer()
            }
            .padding(.horizontal, 20)
            Spacer()
            GlassEffectContainer(spacing: 20) {
                HStack(spacing: 20) {
                    glass("gobackward", size: 64, label: "Previous track") { ctx.skipTrack(-1) }
                    glass(ctx.isPlaying ? "pause.fill" : "play.fill", size: 92, label: ctx.isPlaying ? "Pause" : "Play", action: ctx.onPlayPause)
                    glass("goforward", size: 64, label: "Next track") { ctx.skipTrack(1) }
                }
            }
            Spacer()
            HStack(spacing: 12) {
                MusicScrubber(ctx: ctx, style: .glass, palette: d.palette, height: 44)
                glass(ctx.isBookmarked ? "heart.fill" : "heart", size: 44, label: ctx.isBookmarked ? "Remove favourite" : "Favourite this moment",
                      action: ctx.onToggleBookmark)
            }
            .padding(.horizontal, 16)
        }
    }

    private func glass(_ symbol: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .bold))
                .frame(width: size, height: size)
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
        .accessibilityLabel(label)
    }
}

// MARK: - Lyrics scroll (Shazam lyrics, Brink transcript)

private struct LyricsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(8)).frame(width: 56, height: 56)
                MusicTitle(ctx: ctx, design: d, size: 17, lines: 1)
            }
            .padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(ctx.timeline.sections) { section in
                            line(section).id(section.id)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 120)
                }
                .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .top, endPoint: .bottom))
                .onAppear { proxy.scrollTo(ctx.trackIndex, anchor: .center) }
                .onChange(of: ctx.trackIndex) { _, index in withAnimation(.smooth) { proxy.scrollTo(index, anchor: .center) } }
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 26).padding(.horizontal, 20)
            MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.85)
        }
    }

    private func line(_ section: VideoExperimentTimeline.Section) -> some View {
        let isCurrent = section.id == ctx.trackIndex
        let isPast = section.id < ctx.trackIndex
        let hearts = ctx.bookmarks.filter { ctx.timeline.sectionIndex(at: $0.timestamp) == section.id }.count
        return Button { ctx.seek(section.start) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(lyric(for: section.id))
                    .font(d.type.font(isCurrent ? 34 : 28))
                    .foregroundStyle(isCurrent ? d.palette.text : d.palette.dim.opacity(isPast ? 0.5 : 0.8))
                    .blur(radius: isCurrent ? 0 : 0.6)
                    .multilineTextAlignment(.leading)
                if hearts > 0 { Image(systemName: "heart.fill").font(.system(size: 18)).foregroundStyle(Color.pink) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .scaleEffect(isCurrent ? 1 : 0.96, anchor: .leading)
            .animation(.spring(duration: 0.4), value: isCurrent)
        }
        .buttonStyle(.plain)
    }

    /// Placeholder lines per track, since mixes carry no lyrics.
    private func lyric(for index: Int) -> String {
        let lines = ["Here comes the drop", "Hands up in the dark", "Hold this feeling", "Lights over the crowd",
                     "Bassline rolling in", "Don't stop the night", "Lost inside the sound", "One more record",
                     "Sunrise on the floor", "Feel the room breathe"]
        return lines[index % lines.count]
    }
}

// MARK: - Stacked list (Spotify Kids, Polarsteps)

private struct StackListLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(ctx.timeline.sections) { section in
                            if section.id == ctx.trackIndex {
                                ZStack(alignment: .bottomLeading) {
                                    MusicArtwork(ctx: ctx, shape: .square)
                                        .aspectRatio(1.1, contentMode: .fit)
                                    LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
                                    MusicTitle(ctx: ctx, design: d, size: 20,
                                               palette: .onBlack(accent: d.palette.accent, fallback: !d.palette.dark))
                                        .padding(16)
                                }
                                .id(section.id)
                            } else {
                                Button { ctx.seek(section.start) } label: {
                                    HStack(spacing: 14) {
                                        MusicTrackFrame(ctx: ctx, section: section)
                                            .frame(width: 56, height: 56)
                                            .clipShape(RoundedRectangle(cornerRadius: d.art == .circle ? 28 : 8))
                                        Text("Track \(section.id + 1)").font(d.type.font(17))
                                        Spacer()
                                        if ctx.bookmarks.contains(where: { ctx.timeline.sectionIndex(at: $0.timestamp) == section.id }) {
                                            Image(systemName: "heart.fill").foregroundStyle(d.palette.accent)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(section.id)
                            }
                        }
                    }
                }
                .onAppear { proxy.scrollTo(ctx.trackIndex, anchor: .center) }
                .onChange(of: ctx.trackIndex) { _, index in withAnimation { proxy.scrollTo(index, anchor: .center) } }
            }
            VStack(spacing: 6) {
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 16)
                HStack {
                    Button(action: ctx.onToggleBookmark) {
                        Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart").foregroundStyle(ctx.isBookmarked ? d.palette.accent : d.palette.text)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")
                    Spacer()
                    MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.75)
                    Spacer()
                    Image(systemName: "airplayaudio").frame(width: 44, height: 44).accessibilityHidden(true)
                }
                .font(.system(size: 22))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .background(d.palette.surface)
        }
    }
}

// MARK: - Terminal

private struct TerminalLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bar: String {
        let cells = 28
        let filled = Int(ctx.progress * Double(cells))
        return "[" + String(repeating: "█", count: filled) + String(repeating: "░", count: cells - filled) + "]"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("cue@mix:~$ play \"\(ctx.title)\"").lineLimit(2)
            Text("> status  : \(ctx.isPlaying ? "PLAYING" : "PAUSED")")
            Text("> track   : \(ctx.trackIndex + 1)/\(ctx.trackCount)")
            Text("> hearts  : \(String(repeating: "♥", count: min(ctx.bookmarks.count, 12)))\(ctx.bookmarks.isEmpty ? "none" : "")")
            MusicArtwork(ctx: ctx, shape: .square)
                .aspectRatio(16 / 9, contentMode: .fit)
                .saturation(0)
                .colorMultiply(d.palette.accent)
                .overlay(Rectangle().strokeBorder(d.palette.accent, lineWidth: 1))
            GeometryReader { g in
                Text(bar)
                    .font(.system(size: 13, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(width: g.size.width, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { location in ctx.seek(fraction: location.x / max(g.size.width, 1)) }
            }
            .frame(height: 24)
            .accessibilityLabel("Mix position")
            .accessibilityValue("\(Int(ctx.progress * 100)) percent")
            HStack(spacing: 10) {
                key("[PREV]") { ctx.skipTrack(-1) }
                key(ctx.isPlaying ? "[PAUSE]" : "[PLAY]", action: ctx.onPlayPause)
                key("[NEXT]") { ctx.skipTrack(1) }
                key(ctx.isBookmarked ? "[UNHEART]" : "[HEART]", action: ctx.onToggleBookmark)
            }
            TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                Text(Int(timeline.date.timeIntervalSinceReferenceDate * 2) % 2 == 0 || reduceMotion ? "█" : " ")
            }
            Spacer()
        }
        .font(.system(size: 15, weight: .medium, design: .monospaced))
        .foregroundStyle(d.palette.text)
        .shadow(color: d.palette.accent.opacity(0.6), radius: 4)
        .padding(.horizontal, 18)
    }

    private func key(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
    }
}

// MARK: - Island (Future Pro, Live Activities)

private struct IslandLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var expanded = true

    private var inner: MusicPalette { .onBlack(accent: d.palette.accent, fallback: !d.palette.dark) }

    var body: some View {
        VStack {
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    MusicArtwork(ctx: ctx, shape: .rounded(10)).frame(width: expanded ? 54 : 30, height: expanded ? 54 : 30)
                    if expanded {
                        MusicTitle(ctx: ctx, design: d, size: 16, lines: 1, palette: inner)
                    } else {
                        Spacer()
                    }
                    EqualizerBars(color: inner.accent).frame(width: 18, height: 16).opacity(ctx.isPlaying ? 1 : 0.3)
                }
                if expanded {
                    MusicScrubber(ctx: ctx, style: d.scrubber, palette: inner, height: 18)
                    HStack {
                        Button(action: ctx.onToggleBookmark) {
                            Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel(ctx.isBookmarked ? "Remove favourite" : "Favourite this moment")
                        Spacer()
                        MusicTransport(ctx: ctx, style: .plain, palette: inner, scale: 0.6)
                        Spacer()
                        Button { withAnimation(.spring(duration: 0.4, bounce: 0.3)) { expanded = false } } label: {
                            Image(systemName: "chevron.up").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Collapse")
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(expanded ? 18 : 10)
            .background(Color.black, in: RoundedRectangle(cornerRadius: expanded ? 38 : 24, style: .continuous))
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
            .onTapGesture { withAnimation(.spring(duration: 0.4, bounce: 0.3)) { expanded = true } }
            .padding(.horizontal, expanded ? 12 : 90)
            Spacer()
            if d.background != .video {
                MusicArtwork(ctx: ctx, shape: .rounded(28))
                    .aspectRatio(1, contentMode: .fit)
                    .padding(.horizontal, 40)
                    .shadow(color: .black.opacity(0.3), radius: 24, y: 12)
                Spacer()
            }
            if !expanded {
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette)
                    .transition(.opacity)
            }
        }
    }
}

// MARK: - Bottom sheet (Mindvalley, Tinder, Life Reset)

private struct SheetLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            MusicArtwork(ctx: ctx, shape: d.art, spinning: d.art == .circle)
                .frame(width: 200, height: 200)
                .shadow(radius: 20)
            Spacer()
            VStack(spacing: 16) {
                Capsule().fill(d.palette.dim.opacity(0.4)).frame(width: 40, height: 5)
                MusicTitle(ctx: ctx, design: d, size: 22, alignment: .center)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 30)
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.9)
                MusicHeartControls(ctx: ctx, palette: d.palette)
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .background(d.palette.surface.opacity(0.92), in: UnevenRoundedRectangle(topLeadingRadius: 30, topTrailingRadius: 30))
        }
    }
}

// MARK: - Side rail (Noom landscape, Apple Fitness)

private struct SideRailLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var dragFraction: Double?

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 18) {
                MusicArtwork(ctx: ctx, shape: d.art)
                    .aspectRatio(0.8, contentMode: .fit)
                MusicTitle(ctx: ctx, design: d, size: 24, lines: 3)
                Spacer(minLength: 0)
                VStack(spacing: 10) {
                    MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.8)
                    MusicHeartControls(ctx: ctx, palette: d.palette, spacing: 12)
                }
                .frame(maxWidth: .infinity)
            }
            rail
        }
        .padding(.horizontal, 18)
    }

    /// Vertical scrubber: top is the start of the mix.
    private var rail: some View {
        GeometryReader { g in
            let fraction = dragFraction ?? ctx.progress
            ZStack(alignment: .top) {
                Capsule().fill(d.palette.dim.opacity(0.3)).frame(width: 6)
                Capsule().fill(d.palette.accent).frame(width: 6, height: g.size.height * fraction)
                ForEach(ctx.bookmarks) { heart in
                    Image(systemName: "heart.fill").font(.system(size: 10)).foregroundStyle(Color.pink)
                        .offset(x: -14, y: g.size.height * (ctx.duration > 0 ? heart.timestamp / ctx.duration : 0) - 5)
                }
                Circle().fill(d.palette.text).frame(width: dragFraction == nil ? 18 : 28)
                    .offset(y: g.size.height * fraction - (dragFraction == nil ? 9 : 14))
            }
            .frame(width: 44, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard ctx.isReady else { return }
                    dragFraction = min(max(value.location.y / g.size.height, 0), 1)
                }
                .onEnded { _ in
                    if let dragFraction { ctx.seek(fraction: dragFraction) }
                    dragFraction = nil
                })
        }
        .frame(width: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mix position")
        .accessibilityValue("\(Int(ctx.progress * 100)) percent")
        .accessibilityAdjustableAction { direction in
            ctx.seek(ctx.currentTime + (direction == .increment ? 60 : -60))
        }
    }
}
