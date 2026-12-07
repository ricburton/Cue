import SwiftUI
import AVKit
import os

/// Video-player and bookmarking families. Hearts are the bookmarks: every
/// layout can save the current moment, jump to saved ones and remove them.
struct VideoFamilyLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        switch d.layout {
        case .streamOverlay: StreamOverlayLayout(d: d, ctx: ctx)
        case .previewScrub: PreviewScrubLayout(d: d, ctx: ctx)
        case .filmstrip: FilmstripFamilyLayout(d: d, ctx: ctx)
        case .keyMoments: KeyMomentsLayout(d: d, ctx: ctx)
        case .savedMoments: SavedMomentsLayout(d: d, ctx: ctx)
        case .clipEditor: ClipEditorLayout(d: d, ctx: ctx)
        case .bookmarkSheet: BookmarkSheetLayout(d: d, ctx: ctx)
        case .favoritesJournal: FavoritesJournalLayout(d: d, ctx: ctx)
        case .pinboard: PinboardLayout(d: d, ctx: ctx)
        case .saveCards: SaveCardsLayout(d: d, ctx: ctx)
        case .highlightRows: HighlightRowsLayout(d: d, ctx: ctx)
        case .shortsFeed: ShortsFeedLayout(d: d, ctx: ctx)
        case .editorTimeline: EditorTimelineLayout(d: d, ctx: ctx)
        case .chapterList: ChapterListLayout(d: d, ctx: ctx)
        case .lessonTabs: LessonTabsLayout(d: d, ctx: ctx)
        case .inlineNote: InlineNoteLayout(d: d, ctx: ctx)
        case .liveEvents: LiveEventsLayout(d: d, ctx: ctx)
        case .annotations: AnnotationsLayout(d: d, ctx: ctx)
        case .remotePad: RemotePadLayout(d: d, ctx: ctx)
        case .photoViewer: PhotoViewerLayout(d: d, ctx: ctx)
        default: EmptyView()
        }
    }
}

// MARK: - Shared bookmark pieces

/// A saved moment as a frame. Tap plays it; long-press removes it.
private struct MomentTile: View {
    let ctx: MusicPlayerContext
    let heart: VideoBookmark
    let index: Int
    let palette: MusicPalette
    var radius: CGFloat = 12
    var showLabel = true

    var body: some View {
        Button { ctx.seek(heart.timestamp) } label: {
            VideoExperimentFrame(video: ctx.video, timestamp: heart.timestamp, contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .bottomLeading) {
                    if showLabel {
                        Text("Moment \(index + 1)")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "heart.fill").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(heartColor(palette))
                        .padding(6).background(.white, in: Circle()).padding(6)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(ctx.currentHeart?.id == heart.id ? palette.accent : .clear, lineWidth: 3)
                }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Play moment", systemImage: "play.fill") { ctx.seek(heart.timestamp) }
            Button("Remove moment", systemImage: "heart.slash", role: .destructive) { ctx.onDeleteBookmark(heart) }
        }
        .accessibilityLabel("Saved moment \(index + 1), track \(ctx.track(of: heart) + 1)")
        .accessibilityAction(named: "Remove") { ctx.onDeleteBookmark(heart) }
    }
}

private func heartColor(_ palette: MusicPalette) -> Color {
    palette.accent == palette.text ? .pink : palette.accent
}

private struct EmptyMoments: View {
    let palette: MusicPalette
    var title = "No saved moments yet"

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "heart").font(.system(size: 30, weight: .semibold)).foregroundStyle(heartColor(palette))
            Text(title).font(.headline)
            Text("Tap the heart while it plays to save a moment.").font(.subheadline).foregroundStyle(palette.dim)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }
}

/// Big save button used by most bookmark families.
private struct SaveMomentButton: View {
    let ctx: MusicPlayerContext
    let palette: MusicPalette
    var label = "Save moment"
    var filled = true

    var body: some View {
        Button(action: ctx.onToggleBookmark) {
            Label(ctx.isBookmarked ? "Saved" : label, systemImage: ctx.isBookmarked ? "heart.fill" : "heart")
                .font(.system(size: 15, weight: .bold))
                .padding(.horizontal, 18).frame(height: 44)
                .foregroundStyle(filled ? palette.background[0] : palette.text)
                .background(Capsule().fill(filled ? palette.accent : palette.surface))
                .symbolEffect(.bounce, value: ctx.isBookmarked)
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
        .sensoryFeedback(.success, trigger: ctx.isBookmarked)
    }
}

private struct VideoPane: View {
    let ctx: MusicPlayerContext
    var radius: CGFloat = 12
    var fill = false

    var body: some View {
        MusicArtwork(ctx: ctx, shape: .rounded(radius), fit: !fill)
            .aspectRatio(16 / 9, contentMode: .fit)
    }
}

private struct PlayPauseButton: View {
    let ctx: MusicPlayerContext
    var size: CGFloat = 64
    var glass = false
    var tint: Color = .white

    var body: some View {
        Button(action: ctx.onPlayPause) {
            Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .modifier(OptionalGlass(on: glass))
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
        .accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
    }
}

private struct OptionalGlass: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.glassEffect(.regular.interactive(), in: Circle()) } else { content }
    }
}

private func iconButton(_ symbol: String, label: String, size: CGFloat = 20, enabled: Bool = true, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: symbol).font(.system(size: size, weight: .semibold)).frame(width: 44, height: 44)
    }
    .buttonStyle(.plain)
    .disabled(!enabled)
    .opacity(enabled ? 1 : 0.35)
    .accessibilityLabel(label)
}

// MARK: 1 Streaming overlay (Netflix, Peacock, Disney+, HBO Max)

private struct StreamOverlayLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 0) {
            MusicTitle(ctx: ctx, design: d, size: 20, lines: 1).padding(.horizontal, 20)
            Spacer()
            HStack(spacing: 44) {
                iconButton("gobackward.60", label: "Back a minute", size: 30) { ctx.seek(ctx.currentTime - 60) }
                PlayPauseButton(ctx: ctx, size: 80, glass: d.transport == .glass, tint: d.palette.text)
                iconButton("goforward.60", label: "Forward a minute", size: 30) { ctx.seek(ctx.currentTime + 60) }
            }
            Spacer()
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 30).padding(.horizontal, 20)
            HStack(spacing: 0) {
                action(ctx.isBookmarked ? "heart.fill" : "heart", ctx.isBookmarked ? "Saved" : "Save", action: ctx.onToggleBookmark)
                action("backward.end", "Prev moment", enabled: ctx.hasPreviousHeart) { ctx.jumpHeart(forward: false) }
                action("forward.end", "Next moment", enabled: ctx.hasNextHeart) { ctx.jumpHeart(forward: true) }
                action("forward.frame", "Next track") { ctx.skipTrack(1) }
            }
            .padding(.top, 6)
        }
    }

    private func action(_ symbol: String, _ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(symbol == "heart.fill" ? heartColor(d.palette) : d.palette.text)
                Text(title).font(d.type.font(11, weight: .semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.plain)
        .disabled(!enabled || !ctx.isReady)
        .opacity(enabled ? 1 : 0.4)
    }
}

// MARK: 2 Preview scrub (Netflix, Disney+, Roku)

private struct PreviewScrubLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var drag: Double?

    var body: some View {
        GeometryReader { g in
            let width = g.size.width - 40
            let shown = drag ?? ctx.progress
            VStack(spacing: 16) {
                MusicTitle(ctx: ctx, design: d, size: 20).padding(.horizontal, 20)
                Spacer()
                ZStack(alignment: .bottomLeading) {
                    if let drag {
                        ExperimentScrubPreviewFrame(video: ctx.video, timestamp: drag * ctx.duration, duration: ctx.duration)
                            .frame(width: 200, height: 116)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(d.palette.accent, lineWidth: 3))
                            .offset(x: min(max(width * drag - 100, 0), width - 200), y: -60)
                            .transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity))
                    }
                    ZStack(alignment: .leading) {
                        Capsule().fill(d.palette.dim.opacity(0.35)).frame(height: drag == nil ? 6 : 12)
                        Capsule().fill(d.palette.accent).frame(width: width * shown, height: drag == nil ? 6 : 12)
                        ForEach(ctx.bookmarks) { heart in
                            Capsule().fill(Color.white).frame(width: 3, height: 18)
                                .offset(x: width * CGFloat(heart.timestamp / max(ctx.duration, 1)) - 1.5)
                        }
                        Circle().fill(d.palette.accent).frame(width: 24, height: 24)
                            .offset(x: width * shown - 12)
                    }
                    .frame(width: width, height: 44)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard ctx.isReady else { return }
                            var f = min(max(value.location.x / width, 0), 1)
                            if let near = ctx.bookmarks.first(where: { abs($0.timestamp / ctx.duration - f) * width < 12 }) {
                                f = near.timestamp / ctx.duration
                            }
                            withAnimation(.spring(duration: 0.25)) { drag = f }
                        }
                        .onEnded { _ in
                            if let drag { ctx.seek(fraction: drag) }
                            withAnimation(.spring(duration: 0.25)) { drag = nil }
                        })
                    .accessibilityElement()
                    .accessibilityLabel("Mix position")
                    .accessibilityAdjustableAction { direction in ctx.seek(ctx.currentTime + (direction == .increment ? 60 : -60)) }
                }
                .padding(.horizontal, 20)
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette)
                MusicHeartControls(ctx: ctx, palette: d.palette)
            }
        }
    }
}

// MARK: 3 Filmstrip (Tubi, Snapchat, Retro)

private struct FilmstripFamilyLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 16) {
            VideoPane(ctx: ctx).padding(.horizontal, 16)
            MusicTitle(ctx: ctx, design: d, size: 20).padding(.horizontal, 20)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 4) {
                        ForEach(ctx.timeline.sections) { section in
                            let isCurrent = section.id == ctx.trackIndex
                            let hearted = ctx.bookmarks.contains { ctx.track(of: $0) == section.id }
                            Button { ctx.seek(section.start) } label: {
                                MusicTrackFrame(ctx: ctx, section: section)
                                    .frame(width: isCurrent ? 120 : 86, height: isCurrent ? 76 : 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isCurrent ? d.palette.accent : .clear, lineWidth: 3))
                                    .overlay(alignment: .topTrailing) {
                                        if hearted { Image(systemName: "heart.fill").font(.system(size: 10)).foregroundStyle(heartColor(d.palette)).padding(4) }
                                    }
                            }
                            .buttonStyle(.plain)
                            .id(section.id)
                            .accessibilityLabel("Track \(section.id + 1)")
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(height: 80)
                .onAppear { proxy.scrollTo(ctx.trackIndex, anchor: .center) }
                .onChange(of: ctx.trackIndex) { _, i in withAnimation { proxy.scrollTo(i, anchor: .center) } }
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 26).padding(.horizontal, 20)
            Spacer(minLength: 0)
            HStack {
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.8)
                Spacer()
                SaveMomentButton(ctx: ctx, palette: d.palette, label: "Save")
            }
            .padding(.horizontal, 20)
        }
    }
}

// MARK: 4 Key moments (HBO Max live, Formula 1)

private struct KeyMomentsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VideoPane(ctx: ctx, radius: 0).overlay(alignment: .topLeading) {
                Text("KEY MOMENTS").font(d.type.font(11, weight: .black)).padding(6)
                    .background(d.palette.accent, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(d.palette.background[0]).padding(10)
            }
            HStack {
                MusicTitle(ctx: ctx, design: d, size: 18, lines: 1)
                PlayPauseButton(ctx: ctx, size: 48, glass: true, tint: d.palette.text)
            }
            .padding(.horizontal, 16)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 24).padding(.horizontal, 16)
            ScrollView {
                if ctx.sortedHearts.isEmpty {
                    EmptyMoments(palette: d.palette, title: "No key moments yet")
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                            VStack(alignment: .leading, spacing: 6) {
                                MomentTile(ctx: ctx, heart: heart, index: index, palette: d.palette, radius: 8, showLabel: false)
                                    .aspectRatio(16 / 10, contentMode: .fit)
                                HStack {
                                    Text("\(index + 1)").font(d.type.font(12, weight: .black))
                                        .padding(.horizontal, 6).background(d.palette.text, in: RoundedRectangle(cornerRadius: 3))
                                        .foregroundStyle(d.palette.background[0])
                                    Text("Track \(ctx.track(of: heart) + 1)").font(d.type.font(12, weight: .semibold))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            HStack { Spacer(); SaveMomentButton(ctx: ctx, palette: d.palette, label: "Mark key moment"); Spacer() }
        }
    }
}

// MARK: 5 Saved moments (Netflix "Moments You've Saved")

private struct SavedMomentsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VideoPane(ctx: ctx).padding(.horizontal, 16)
            HStack {
                PlayPauseButton(ctx: ctx, size: 44, tint: d.palette.text)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 24)
                SaveMomentButton(ctx: ctx, palette: d.palette, label: "Save", filled: false)
            }
            .padding(.horizontal, 16)
            Text("Moments You've Saved").font(d.type.font(22)).padding(.horizontal, 16)
            List {
                if ctx.sortedHearts.isEmpty {
                    EmptyMoments(palette: d.palette).listRowBackground(Color.clear)
                }
                ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                    Button { ctx.seek(heart.timestamp) } label: {
                        HStack(spacing: 12) {
                            VideoExperimentFrame(video: ctx.video, timestamp: heart.timestamp, contentMode: .fill)
                                .frame(width: 110, height: 62).clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(alignment: .bottomLeading) {
                                    Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(.white).padding(4)
                                }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Moment \(index + 1)").font(d.type.font(15, weight: .bold))
                                Text("Starts in track \(ctx.track(of: heart) + 1)").font(d.type.font(12, weight: .regular)).foregroundStyle(d.palette.dim)
                            }
                            Spacer()
                            if ctx.currentHeart?.id == heart.id { EqualizerBars(color: d.palette.accent).frame(width: 16, height: 14) }
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { ctx.onDeleteBookmark(heart) } }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

// MARK: 6 Clip a moment (Netflix, Whatnot, X, Posh)

private struct ClipEditorLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var drag: Double?

    /// The visible strip spans the current track, like a trimmer window.
    private var section: VideoExperimentTimeline.Section? {
        ctx.timeline.sections.isEmpty ? nil : ctx.timeline.sections[ctx.trackIndex]
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("Clip a Moment").font(d.type.font(17))
            MusicArtwork(ctx: ctx, shape: .rounded(18))
                .aspectRatio(4 / 5, contentMode: .fit)
                .frame(maxHeight: .infinity)
            if let section {
                GeometryReader { g in
                    let w = g.size.width
                    let f = drag ?? section.fraction(at: ctx.currentTime)
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(0..<8, id: \.self) { i in
                                VideoExperimentFrame(video: ctx.video, timestamp: section.start + section.duration * (Double(i) + 0.5) / 8, contentMode: .fill)
                                    .clipped()
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        RoundedRectangle(cornerRadius: 8).strokeBorder(d.palette.accent, lineWidth: 4)
                        HStack {
                            Image(systemName: "chevron.compact.left"); Spacer(); Image(systemName: "chevron.compact.right")
                        }
                        .font(.system(size: 20, weight: .black)).foregroundStyle(d.palette.background[0])
                        .padding(.horizontal, -2)
                        ForEach(ctx.bookmarks.filter { ctx.track(of: $0) == section.id }) { heart in
                            Image(systemName: "heart.fill").font(.system(size: 12)).foregroundStyle(.white)
                                .offset(x: w * section.fraction(at: heart.timestamp) - 6, y: -30)
                        }
                        Capsule().fill(.white).frame(width: 4, height: 66).offset(x: w * f - 2)
                            .shadow(radius: 3)
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { v in if ctx.isReady { drag = min(max(v.location.x / w, 0), 1) } }
                        .onEnded { _ in
                            if let drag { ctx.seek(section.timestamp(atFraction: drag)) }
                            drag = nil
                        })
                }
                .frame(height: 58)
                .accessibilityLabel("Track trimmer")
            }
            HStack {
                iconButton("backward.end.fill", label: "Previous track") { ctx.skipTrack(-1) }
                PlayPauseButton(ctx: ctx, size: 50, tint: d.palette.text)
                iconButton("forward.end.fill", label: "Next track") { ctx.skipTrack(1) }
                Spacer()
                SaveMomentButton(ctx: ctx, palette: d.palette, label: "Save clip")
            }
        }
        .padding(.horizontal, 20)
    }
}

// MARK: 7 Bookmark sheet (Brink)

private struct BookmarkSheetLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var showSheet = true

    var body: some View {
        VStack(spacing: 0) {
            MusicArtwork(ctx: ctx, shape: .rounded(16))
                .aspectRatio(1, contentMode: .fit)
                .padding(.horizontal, showSheet ? 60 : 24)
                .padding(.top, 8)
                .onTapGesture { withAnimation(.spring(duration: 0.4)) { showSheet.toggle() } }
            if !showSheet {
                Spacer()
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 28).padding(.horizontal, 24)
                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette)
                Button("Bookmark…") { withAnimation(.spring(duration: 0.4)) { showSheet = true } }
                    .font(.headline).padding(.top, 10)
                Spacer()
            } else {
                Spacer(minLength: 12)
                sheet.transition(.move(edge: .bottom))
            }
        }
    }

    private var sheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button("Close") { withAnimation(.spring(duration: 0.4)) { showSheet = false } }
                    .padding(.horizontal, 14).frame(height: 36).background(d.palette.background[0].opacity(0.6), in: Capsule())
                Spacer()
                Text("Bookmark").font(.headline)
                Spacer()
                Button(ctx.isBookmarked ? "Remove" : "Save", action: ctx.onToggleBookmark)
                    .padding(.horizontal, 14).frame(height: 36).background(d.palette.accent.opacity(0.9), in: Capsule())
                    .foregroundStyle(d.palette.background[0])
                    .disabled(!ctx.isReady)
            }
            .buttonStyle(.plain)
            Text("Mix").font(.caption.weight(.semibold)).foregroundStyle(d.palette.dim)
            VStack(alignment: .leading) {
                Text(ctx.title).font(d.type.font(16)).lineLimit(1)
                Text(ctx.subtitle).font(.caption).foregroundStyle(d.palette.dim)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(d.palette.background[0].opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            Text("Timeline").font(.caption.weight(.semibold)).foregroundStyle(d.palette.dim)
            VStack(alignment: .leading, spacing: 6) {
                HStack { Text("Selected moment").font(.subheadline.weight(.semibold)); Spacer(); PlayPauseButton(ctx: ctx, size: 30, tint: d.palette.text) }
                MusicScrubber(ctx: ctx, style: .waveform, palette: d.palette, height: 40)
            }
            .padding(12)
            .background(d.palette.background[0].opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            Text("\(ctx.bookmarks.count) saved in this mix").font(.caption).foregroundStyle(d.palette.dim)
        }
        .padding(18)
        .background(d.palette.surface, in: UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26))
    }
}

// MARK: 8 Favourites journal (TIDE favourites)

private struct FavoritesJournalLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(10)).frame(width: 64, height: 64)
                MusicTitle(ctx: ctx, design: d, size: 17, lines: 1)
                PlayPauseButton(ctx: ctx, size: 44, glass: true, tint: d.palette.text)
                iconButton(ctx.isBookmarked ? "heart.fill" : "heart", label: "Favourite this moment", action: ctx.onToggleBookmark)
                    .foregroundStyle(heartColor(d.palette))
            }
            .padding(.horizontal, 16)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 22).padding(.horizontal, 16)
            ScrollView {
                if ctx.sortedHearts.isEmpty { EmptyMoments(palette: d.palette, title: "No favourites yet") }
                VStack(alignment: .leading, spacing: 18) {
                    Text("Favourites").font(d.type.font(26).italic())
                    ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 0) {
                                Text(String(format: "%02d", index + 1)).font(d.type.font(26, weight: .regular))
                                Text("TRACK \(ctx.track(of: heart) + 1)").font(.system(size: 9, weight: .bold)).tracking(1).foregroundStyle(d.palette.dim)
                            }
                            .frame(width: 58)
                            MomentTile(ctx: ctx, heart: heart, index: index, palette: d.palette, radius: 14, showLabel: false)
                                .aspectRatio(1.1, contentMode: .fit)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: 9 Pinboard (Pinterest boards)

private struct PinboardLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VideoPane(ctx: ctx, radius: 22)
                HStack {
                    MusicTitle(ctx: ctx, design: d, size: 18, lines: 1)
                    PlayPauseButton(ctx: ctx, size: 46, tint: d.palette.text)
                    SaveMomentButton(ctx: ctx, palette: d.palette, label: "Pin")
                }
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 22)
                Text("Saved").font(d.type.font(22))
                if ctx.sortedHearts.isEmpty { EmptyMoments(palette: d.palette, title: "No pins yet") }
                HStack(alignment: .top, spacing: 10) {
                    column(0)
                    column(1)
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private func column(_ offset: Int) -> some View {
        let hearts = Array(ctx.sortedHearts.enumerated()).filter { $0.offset % 2 == offset }
        return VStack(spacing: 10) {
            ForEach(hearts, id: \.element.id) { index, heart in
                MomentTile(ctx: ctx, heart: heart, index: index, palette: d.palette, radius: 18)
                    .aspectRatio(index % 3 == 0 ? 0.72 : 1.05, contentMode: .fit)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: 10 Save cards (Rodeo "My Saves")

private struct SaveCardsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var filter = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("My Saves").font(d.type.font(32)).padding(.horizontal, 18)
            HStack {
                ForEach(Array(["Moments", "Tracks"].enumerated()), id: \.offset) { i, label in
                    Button(label) { filter = i }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14).frame(height: 34)
                        .background(Capsule().strokeBorder(d.palette.text, lineWidth: filter == i ? 1.5 : 0)
                            .background(Capsule().fill(d.palette.surface)))
                        .buttonStyle(.plain)
                }
                Spacer()
                SaveMomentButton(ctx: ctx, palette: d.palette, label: "Save")
            }
            .padding(.horizontal, 18)
            ScrollView {
                VStack(spacing: 12) {
                    nowPlaying
                    if filter == 0 {
                        if ctx.sortedHearts.isEmpty { EmptyMoments(palette: d.palette) }
                        ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                            card(title: "Moment \(index + 1)", detail: "Track \(ctx.track(of: heart) + 1)", timestamp: heart.timestamp,
                                 heart: heart, doing: ctx.currentHeart?.id == heart.id)
                        }
                    } else {
                        ForEach(ctx.timeline.sections) { section in
                            card(title: "Track \(section.id + 1)", detail: "\(ctx.bookmarks.filter { ctx.track(of: $0) == section.id }.count) saved",
                                 timestamp: section.start + 1, heart: nil, doing: section.id == ctx.trackIndex)
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var nowPlaying: some View {
        HStack(spacing: 12) {
            MusicArtwork(ctx: ctx, shape: .rounded(14)).frame(width: 74, height: 74)
            VStack(alignment: .leading, spacing: 6) {
                Text(ctx.title).font(d.type.font(18)).lineLimit(1)
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 18)
            }
            PlayPauseButton(ctx: ctx, size: 48, tint: d.palette.text)
        }
        .padding(12)
        .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 22))
    }

    private func card(title: String, detail: String, timestamp: TimeInterval, heart: VideoBookmark?, doing: Bool) -> some View {
        Button { ctx.seek(heart?.timestamp ?? timestamp - 1) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    VideoExperimentFrame(video: ctx.video, timestamp: timestamp, contentMode: .fill)
                        .frame(width: 80, height: 80).clipShape(RoundedRectangle(cornerRadius: 14))
                    VStack(alignment: .leading, spacing: 4) {
                        if doing {
                            Text("Playing now").font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.green, in: Capsule()).foregroundStyle(.white)
                        }
                        Text(title).font(d.type.font(20, weight: .black))
                        Text(detail).font(.subheadline).foregroundStyle(d.palette.dim)
                    }
                    Spacer()
                }
                Divider()
                HStack {
                    Label("Saved on Cue", systemImage: "bookmark.fill").font(.caption)
                    Spacer()
                    if let heart {
                        Button("Remove", systemImage: "trash") { ctx.onDeleteBookmark(heart) }
                            .labelStyle(.iconOnly).font(.caption).frame(width: 32, height: 32)
                    }
                }
            }
            .padding(14)
            .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
    }
}

// MARK: 11 Highlight rows (Apple TV "Best of", Weverse highlights)

private struct HighlightRowsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ZStack(alignment: .bottomLeading) {
                    VideoPane(ctx: ctx, radius: 0, fill: true)
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    HStack {
                        MusicTitle(ctx: ctx, design: d, size: 20, lines: 1, palette: .onBlack(accent: d.palette.accent, fallback: false))
                        PlayPauseButton(ctx: ctx, size: 48, glass: true)
                    }
                    .padding(14)
                }
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 22).padding(.horizontal, 16)
                row(title: "Best of your hearts", subtitle: "Moments you saved") {
                    if ctx.sortedHearts.isEmpty {
                        SaveMomentButton(ctx: ctx, palette: d.palette, label: "Save the first one")
                    }
                    ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                        MomentTile(ctx: ctx, heart: heart, index: index, palette: d.palette, radius: 14)
                            .frame(width: 220, height: 130)
                    }
                }
                row(title: "All tracks", subtitle: "Every five minutes of the mix") {
                    ForEach(ctx.timeline.sections) { section in
                        Button { ctx.seek(section.start) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                MusicTrackFrame(ctx: ctx, section: section)
                                    .frame(width: 150, height: 90).clipShape(RoundedRectangle(cornerRadius: 12))
                                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(section.id == ctx.trackIndex ? d.palette.accent : .clear, lineWidth: 3))
                                Text("Track \(section.id + 1)").font(d.type.font(13, weight: .semibold))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                HStack { Spacer(); SaveMomentButton(ctx: ctx, palette: d.palette); Spacer() }
            }
        }
    }

    private func row<Content: View>(title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title + "  ›").font(d.type.font(20))
                Text(subtitle).font(.subheadline).foregroundStyle(d.palette.dim)
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) { content() }.padding(.horizontal, 16)
            }
        }
    }
}

// MARK: 12 Shorts feed (LinkedIn video, Formula 1 Moments)

private struct ShortsFeedLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ZStack(alignment: .bottom) {
            MusicArtwork(ctx: ctx, shape: .rounded(0))
                .ignoresSafeArea()
                .padding(.top, -64).padding(.bottom, -96)
                .onTapGesture { ctx.onPlayPause() }
                .gesture(DragGesture(minimumDistance: 30).onEnded { v in
                    guard abs(v.translation.height) > abs(v.translation.width) else { return }
                    ctx.skipTrack(v.translation.height < 0 ? 1 : -1)
                })
                .accessibilityLabel("Video. Tap to play or pause, swipe up for next track")
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom).allowsHitTesting(false)
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(d.name.uppercased()).font(d.type.font(12, weight: .black)).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(d.palette.accent, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(d.palette.background[0])
                    MusicTitle(ctx: ctx, design: d, size: 20, palette: .onBlack(accent: d.palette.accent, fallback: false))
                    MusicScrubber(ctx: ctx, style: d.scrubber, palette: .onBlack(accent: d.palette.accent, fallback: false), height: 20)
                }
                VStack(spacing: 18) {
                    rail(ctx.isBookmarked ? "heart.fill" : "heart", "\(ctx.bookmarks.count)", tint: ctx.isBookmarked ? heartColor(d.palette) : .white,
                         label: "Favourite this moment", action: ctx.onToggleBookmark)
                    rail("arrow.uturn.backward", "Prev", label: "Previous moment", enabled: ctx.hasPreviousHeart) { ctx.jumpHeart(forward: false) }
                    rail("arrow.uturn.forward", "Next", label: "Next moment", enabled: ctx.hasNextHeart) { ctx.jumpHeart(forward: true) }
                    rail(ctx.isPlaying ? "pause.fill" : "play.fill", "", label: ctx.isPlaying ? "Pause" : "Play", action: ctx.onPlayPause)
                }
            }
            .padding(.horizontal, 16)
            .foregroundStyle(.white)
        }
    }

    private func rail(_ symbol: String, _ caption: String, tint: Color = .white, label: String, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 26, weight: .bold)).foregroundStyle(tint)
                    .shadow(radius: 4)
                if !caption.isEmpty { Text(caption).font(.caption.weight(.bold)) }
            }
            .frame(width: 52, height: 52)
        }
        .buttonStyle(.plain)
        .disabled(!enabled || !ctx.isReady)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

// MARK: 13 Editor timeline (Instagram, CapCut)

private struct EditorTimelineLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    private let pointsPerSecond: CGFloat = 1.2

    var body: some View {
        VStack(spacing: 10) {
            MusicArtwork(ctx: ctx, shape: .rounded(16))
                .aspectRatio(9 / 12, contentMode: .fit)
                .frame(maxHeight: .infinity)
            HStack {
                PlayPauseButton(ctx: ctx, size: 40, tint: d.palette.text)
                Spacer()
                Text(ctx.subtitle).font(.system(size: 13, weight: .medium, design: .monospaced)).foregroundStyle(d.palette.dim)
                Spacer()
                iconButton(ctx.isBookmarked ? "heart.fill" : "heart.badge.plus" , label: "Save moment", action: ctx.onToggleBookmark)
                    .foregroundStyle(heartColor(d.palette))
            }
            .padding(.horizontal, 12)
            GeometryReader { g in
                let offset = g.size.width / 2 - CGFloat(ctx.currentTime) * pointsPerSecond
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 0) {
                            ForEach(ctx.timeline.sections) { section in
                                MusicTrackFrame(ctx: ctx, section: section)
                                    .frame(width: CGFloat(section.duration) * pointsPerSecond, height: 44).clipped()
                                    .overlay(Rectangle().strokeBorder(.black.opacity(0.4), lineWidth: 0.5))
                            }
                        }
                        ZStack(alignment: .leading) {
                            Color.clear.frame(width: CGFloat(ctx.duration) * pointsPerSecond, height: 26)
                            ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                                Button { ctx.seek(heart.timestamp) } label: {
                                    Label("Moment \(index + 1)", systemImage: "heart.fill").font(.system(size: 11, weight: .bold))
                                        .padding(.horizontal, 8).frame(height: 24)
                                        .background(d.palette.accent, in: RoundedRectangle(cornerRadius: 5))
                                        .foregroundStyle(d.palette.background[0])
                                }
                                .buttonStyle(.plain)
                                .offset(x: CGFloat(heart.timestamp) * pointsPerSecond)
                            }
                        }
                        HStack(spacing: 2) {
                            ForEach(ctx.timeline.sections) { section in
                                Text("Track \(section.id + 1)").font(.system(size: 10, weight: .bold))
                                    .frame(width: CGFloat(section.duration) * pointsPerSecond - 2, height: 22, alignment: .leading)
                                    .padding(.leading, 4)
                                    .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 4))
                            }
                        }
                    }
                    .offset(x: offset)
                    Rectangle().fill(d.palette.text).frame(width: 2).offset(x: g.size.width / 2 - 1)
                }
                .frame(width: g.size.width, alignment: .leading)
                .clipped()
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 4).onEnded { v in
                    ctx.seek(ctx.currentTime - Double(v.translation.width / pointsPerSecond))
                })
                .accessibilityLabel("Timeline. Drag to move through the mix")
            }
            .frame(height: 118)
        }
    }
}

// MARK: 14 Chapter list (YouTube, IMDb playlist)

private struct ChapterListLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VideoPane(ctx: ctx, radius: 0)
                .overlay(alignment: .center) { PlayPauseButton(ctx: ctx, size: 60, glass: true).opacity(ctx.isPlaying ? 0.001 : 1) }
                .onTapGesture { ctx.onPlayPause() }
            MusicScrubber(ctx: ctx, style: .segments, palette: d.palette, height: 14).padding(.horizontal, 12)
            HStack {
                MusicTitle(ctx: ctx, design: d, size: 17, lines: 1)
                SaveMomentButton(ctx: ctx, palette: d.palette, label: "Save", filled: false)
            }
            .padding(.horizontal, 14)
            HStack { Text("Chapters").font(d.type.font(20)); Spacer(); Text("\(ctx.trackCount)").foregroundStyle(d.palette.dim) }
                .padding(.horizontal, 14)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(ctx.timeline.sections) { section in
                            let current = section.id == ctx.trackIndex
                            let saved = ctx.bookmarks.filter { ctx.track(of: $0) == section.id }
                            Button { ctx.seek(section.start) } label: {
                                HStack(spacing: 12) {
                                    MusicTrackFrame(ctx: ctx, section: section)
                                        .frame(width: 120, height: 68).clipShape(RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text("Track \(section.id + 1)").font(d.type.font(15, weight: .semibold))
                                        if !saved.isEmpty {
                                            Label("\(saved.count) saved", systemImage: "heart.fill").font(.caption).foregroundStyle(heartColor(d.palette))
                                        }
                                    }
                                    Spacer()
                                }
                                .padding(8)
                                .background(current ? d.palette.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .id(section.id)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .onAppear { proxy.scrollTo(ctx.trackIndex, anchor: .top) }
                .onChange(of: ctx.trackIndex) { _, i in withAnimation { proxy.scrollTo(i, anchor: .top) } }
            }
        }
    }
}

// MARK: 15 Lesson tabs (Udemy, MasterClass)

private struct LessonTabsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var tab = 0

    var body: some View {
        VStack(spacing: 10) {
            VideoPane(ctx: ctx, radius: 0)
            HStack {
                iconButton("backward.end.fill", label: "Previous track") { ctx.skipTrack(-1) }
                iconButton("gobackward.15", label: "Back 15 seconds") { ctx.seek(ctx.currentTime - 15) }
                PlayPauseButton(ctx: ctx, size: 48, tint: d.palette.text)
                iconButton("goforward.15", label: "Forward 15 seconds") { ctx.seek(ctx.currentTime + 15) }
                iconButton("forward.end.fill", label: "Next track") { ctx.skipTrack(1) }
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 20).padding(.horizontal, 16)
            Picker("Section", selection: $tab) {
                Text("Tracks").tag(0)
                Text("Moments (\(ctx.bookmarks.count))").tag(1)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            List {
                if tab == 0 {
                    ForEach(ctx.timeline.sections) { section in
                        Button { ctx.seek(section.start) } label: {
                            HStack {
                                Text("\(section.id + 1)").font(d.type.font(15, weight: .bold)).frame(width: 30)
                                VStack(alignment: .leading) {
                                    Text("Track \(section.id + 1)").font(d.type.font(15, weight: .semibold))
                                    Text(section.id == ctx.trackIndex ? "Now playing" : "Video").font(.caption).foregroundStyle(d.palette.dim)
                                }
                                Spacer()
                                Image(systemName: section.end <= ctx.currentTime ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(d.palette.accent)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(section.id == ctx.trackIndex ? d.palette.accent.opacity(0.15) : Color.clear)
                    }
                } else {
                    Button(ctx.isBookmarked ? "Remove this moment" : "Save this moment", systemImage: "heart", action: ctx.onToggleBookmark)
                        .listRowBackground(Color.clear)
                    ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                        Button { ctx.seek(heart.timestamp) } label: {
                            HStack {
                                VideoExperimentFrame(video: ctx.video, timestamp: heart.timestamp, contentMode: .fill)
                                    .frame(width: 70, height: 40).clipShape(RoundedRectangle(cornerRadius: 4))
                                Text("Moment \(index + 1) · Track \(ctx.track(of: heart) + 1)").font(d.type.font(14, weight: .semibold))
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { ctx.onDeleteBookmark(heart) } }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

// MARK: 16 Inline note (Notion, Amazon inline player)

private struct InlineNoteLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(ctx.title).font(d.type.font(30))
                Text("Listening notes").font(.subheadline).foregroundStyle(d.palette.dim)
                VStack(spacing: 8) {
                    VideoPane(ctx: ctx, radius: 10)
                    HStack(spacing: 10) {
                        PlayPauseButton(ctx: ctx, size: 36, tint: d.palette.text)
                        MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 20)
                        iconButton(ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", action: ctx.onToggleBookmark)
                            .foregroundStyle(heartColor(d.palette))
                    }
                }
                .padding(10)
                .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(d.palette.dim.opacity(0.2)))
                Text("Moments").font(d.type.font(20))
                if ctx.sortedHearts.isEmpty {
                    Text("☐  Tap ♥ in the player to add a moment").foregroundStyle(d.palette.dim)
                }
                ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                    Button { ctx.seek(heart.timestamp) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: heart.timestamp <= ctx.currentTime ? "checkmark.square.fill" : "square")
                                .foregroundStyle(d.palette.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Moment \(index + 1) — track \(ctx.track(of: heart) + 1)").font(d.type.font(16, weight: .regular))
                                    .strikethrough(heart.timestamp < ctx.currentTime - 30)
                                Text("Saved \(heart.createdAt.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(d.palette.dim)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { ctx.onDeleteBookmark(heart) } }
                }
            }
            .padding(.horizontal, 20)
        }
    }
}

// MARK: 17 Live events (HBO Max live, sports)

private struct LiveEventsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .topLeading) {
                VideoPane(ctx: ctx, radius: 14)
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 8, height: 8)
                        .opacity(ctx.isPlaying ? 1 : 0.4)
                    Text("LIVE").font(.system(size: 12, weight: .black))
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.red.opacity(0.85), in: Capsule())
                .foregroundStyle(.white)
                .padding(10)
            }
            .padding(.horizontal, 16)
            HStack {
                MusicTitle(ctx: ctx, design: d, size: 18, lines: 1)
                PlayPauseButton(ctx: ctx, size: 46, glass: true, tint: d.palette.text)
            }
            .padding(.horizontal, 16)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 22).padding(.horizontal, 16)
            HStack {
                Text("Key Moments").font(.subheadline.weight(.bold)).padding(.horizontal, 14).frame(height: 34)
                    .overlay(Capsule().strokeBorder(d.palette.text, lineWidth: 1.5))
                Text("Live Events").font(.subheadline).foregroundStyle(d.palette.dim)
                Spacer()
                SaveMomentButton(ctx: ctx, palette: d.palette, label: "Mark")
            }
            .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                        Button { ctx.seek(heart.timestamp) } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("T\(ctx.track(of: heart) + 1)").font(.system(size: 12, weight: .black))
                                    .padding(.horizontal, 6).padding(.vertical, 2).background(.white, in: RoundedRectangle(cornerRadius: 3))
                                    .foregroundStyle(.black)
                                Image(systemName: index % 3 == 0 ? "flame.fill" : index % 3 == 1 ? "bolt.fill" : "star.fill")
                                    .font(.title2).foregroundStyle(d.palette.accent)
                                Text("Moment \(index + 1)").font(.caption.weight(.semibold))
                            }
                            .padding(12).frame(width: 110, height: 120, alignment: .topLeading)
                            .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { ctx.onDeleteBookmark(heart) } }
                    }
                    if ctx.sortedHearts.isEmpty { Text("Mark a moment to build the event feed.").foregroundStyle(d.palette.dim) }
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 124)
            Spacer(minLength: 0)
        }
    }
}

// MARK: 18 Annotations (Fabric comments, Frame.io)

private struct AnnotationsLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 12) {
            ZStack(alignment: .bottom) {
                VideoPane(ctx: ctx, radius: 12)
                HStack(spacing: 10) {
                    PlayPauseButton(ctx: ctx, size: 34)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.35)).frame(height: 4)
                            Capsule().fill(.white).frame(width: g.size.width * ctx.progress, height: 4)
                            ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                                Button { ctx.seek(heart.timestamp) } label: {
                                    Text("\(index + 1)").font(.system(size: 10, weight: .black)).foregroundStyle(.white)
                                        .frame(width: 20, height: 20).background(d.palette.accent == d.palette.text ? Color.indigo : d.palette.accent, in: Circle())
                                        .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                                }
                                .buttonStyle(.plain)
                                .offset(x: g.size.width * CGFloat(heart.timestamp / max(ctx.duration, 1)) - 10)
                                .accessibilityLabel("Note \(index + 1)")
                            }
                        }
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                        .onTapGesture { location in ctx.seek(fraction: location.x / max(g.size.width, 1)) }
                    }
                    .frame(height: 28)
                }
                .padding(10)
                .background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .padding(.horizontal, 14)
            HStack {
                ForEach(["Notes \(ctx.bookmarks.count)", "Tracks", "Info"], id: \.self) { tab in
                    Text(tab).font(.subheadline.weight(.semibold)).padding(.horizontal, 12).frame(height: 32)
                        .background(d.palette.surface, in: Capsule())
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            List {
                ForEach(Array(ctx.sortedHearts.enumerated()), id: \.element.id) { index, heart in
                    Button { ctx.seek(heart.timestamp) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1)").font(.system(size: 12, weight: .black)).foregroundStyle(.white)
                                .frame(width: 26, height: 26).background(d.palette.accent == d.palette.text ? Color.indigo : d.palette.accent, in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text("You · track \(ctx.track(of: heart) + 1)").font(.caption.weight(.bold)).foregroundStyle(d.palette.dim)
                                Text("♥ Saved this moment").font(d.type.font(15, weight: .regular))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .swipeActions { Button("Resolve", systemImage: "checkmark", role: .destructive) { ctx.onDeleteBookmark(heart) } }
                }
                Button(ctx.isBookmarked ? "Remove note here" : "Add note here", systemImage: "plus.bubble", action: ctx.onToggleBookmark)
                    .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

// MARK: 19 Remote trackpad (Google TV remote)

private struct RemotePadLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var hint = "Swipe to seek · Tap to play"
    @State private var pulses = 0

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(10)).frame(width: 80, height: 50)
                MusicTitle(ctx: ctx, design: d, size: 16, lines: 1)
                PlayPauseButton(ctx: ctx, size: 44, tint: d.palette.text)
            }
            .padding(12)
            .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 18))
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 20)
            RoundedRectangle(cornerRadius: 30)
                .fill(d.palette.surface)
                .overlay(Text(hint).font(.footnote.weight(.semibold)).foregroundStyle(d.palette.dim).multilineTextAlignment(.center))
                .contentShape(RoundedRectangle(cornerRadius: 30))
                .onTapGesture { ctx.onPlayPause(); pulses += 1 }
                .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                    if abs(v.translation.width) > abs(v.translation.height) {
                        let seconds = v.translation.width > 0 ? 30.0 : -30.0
                        ctx.seek(ctx.currentTime + seconds)
                        hint = seconds > 0 ? "» 30 seconds" : "« 30 seconds"
                    } else {
                        ctx.skipTrack(v.translation.height < 0 ? 1 : -1)
                        hint = v.translation.height < 0 ? "Next track" : "Previous track"
                    }
                    pulses += 1
                })
                .sensoryFeedback(.impact(weight: .light), trigger: pulses)
                .accessibilityLabel("Trackpad")
                .accessibilityAdjustableAction { direction in ctx.seek(ctx.currentTime + (direction == .increment ? 30 : -30)) }
            HStack(spacing: 14) {
                remoteKey("backward.end.fill", label: "Previous moment", enabled: ctx.hasPreviousHeart) { ctx.jumpHeart(forward: false) }
                remoteKey(ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment", tint: heartColor(d.palette), action: ctx.onToggleBookmark)
                remoteKey("forward.end.fill", label: "Next moment", enabled: ctx.hasNextHeart) { ctx.jumpHeart(forward: true) }
            }
        }
        .padding(.horizontal, 18)
    }

    private func remoteKey(_ symbol: String, label: String, tint: Color? = nil, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                .foregroundStyle(tint ?? d.palette.text)
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(d.palette.surface, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled || !ctx.isReady)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }
}

// MARK: 20 Photo viewer (Google Photos, Apple Photos)

private struct PhotoViewerLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ctx.title).font(d.type.font(17)).lineLimit(1)
                    Text(ctx.subtitle).font(.caption).foregroundStyle(d.palette.dim)
                }
                Spacer()
                iconButton(ctx.isBookmarked ? "star.fill" : "star", label: "Favourite this moment", action: ctx.onToggleBookmark)
                    .foregroundStyle(ctx.isBookmarked ? Color.yellow : d.palette.text)
            }
            .padding(.horizontal, 16)
            MusicArtwork(ctx: ctx, shape: .square)
                .frame(maxHeight: .infinity)
                .onTapGesture { ctx.onPlayPause() }
            HStack(spacing: 10) {
                PlayPauseButton(ctx: ctx, size: 34, tint: d.palette.text)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            ForEach(0..<10, id: \.self) { i in
                                VideoExperimentFrame(video: ctx.video, timestamp: ctx.duration * (Double(i) + 0.5) / 10, contentMode: .fill).clipped()
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        ForEach(ctx.bookmarks) { heart in
                            Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                                .offset(x: g.size.width * CGFloat(heart.timestamp / max(ctx.duration, 1)) - 4, y: -22)
                        }
                        Capsule().fill(.white).frame(width: 4, height: 44).shadow(radius: 2)
                            .offset(x: g.size.width * ctx.progress - 2)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { location in ctx.seek(fraction: location.x / max(g.size.width, 1)) }
                }
                .frame(height: 38)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            HStack(spacing: 0) {
                bottom("square.and.arrow.up", "Share") {}
                    .disabled(true).opacity(0.4)
                bottom("backward.end", "Prev ★", enabled: ctx.hasPreviousHeart) { ctx.jumpHeart(forward: false) }
                bottom(ctx.isBookmarked ? "star.fill" : "star", "Favourite", action: ctx.onToggleBookmark)
                bottom("forward.end", "Next ★", enabled: ctx.hasNextHeart) { ctx.jumpHeart(forward: true) }
                bottom("trash", "Unstar", enabled: ctx.currentHeart != nil) {
                    if let heart = ctx.currentHeart { ctx.onDeleteBookmark(heart) }
                }
            }
        }
    }

    private func bottom(_ symbol: String, _ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 19))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.plain)
        .disabled(!enabled || !ctx.isReady)
        .opacity(enabled ? 1 : 0.35)
    }
}
