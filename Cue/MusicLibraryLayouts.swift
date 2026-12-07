import SwiftUI
import AVKit
import os

/// Browse, play and bookmarks (designs 301–400). Every layout combines a mix
/// selector over the whole library, the live player, and a view of saved
/// moments. Opening another mix saves this one's position; opening a heart
/// in another mix resumes that mix at the heart.
struct LibraryFamilyLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        switch d.layout {
        case .streamHome: StreamHomeLayout(d: d, ctx: ctx)
        case .top10Rail: Top10Layout(d: d, ctx: ctx)
        case .pickerGrid: PickerGridLayout(d: d, ctx: ctx)
        case .collectionDetail: CollectionDetailLayout(d: d, ctx: ctx)
        case .showPage: ShowPageLayout(d: d, ctx: ctx)
        case .swipeDeck: SwipeDeckLayout(d: d, ctx: ctx)
        case .momentsMap: MomentsMapLayout(d: d, ctx: ctx)
        case .journeyTimeline: JourneyTimelineLayout(d: d, ctx: ctx)
        case .searchBrowse: SearchBrowseLayout(d: d, ctx: ctx)
        case .recentsList: RecentsListLayout(d: d, ctx: ctx)
        case .posterShelf: PosterShelfLayout(d: d, ctx: ctx)
        case .splitPane: SplitPaneLayout(d: d, ctx: ctx)
        case .heartsInbox: HeartsInboxLayout(d: d, ctx: ctx)
        case .foldersBoard: FoldersBoardLayout(d: d, ctx: ctx)
        case .bentoDashboard: BentoLayout(d: d, ctx: ctx)
        case .spotlightHero: SpotlightHeroLayout(d: d, ctx: ctx)
        case .passport: PassportLayout(d: d, ctx: ctx)
        case .queueSheet: QueueSheetLayout(d: d, ctx: ctx)
        case .filmRollPicker: FilmRollLayout(d: d, ctx: ctx)
        case .channelGuide: ChannelGuideLayout(d: d, ctx: ctx)
        default: EmptyView()
        }
    }
}

// MARK: - Shared pieces

private func libHeart(_ p: MusicPalette) -> Color { p.accent == p.text ? .pink : p.accent }

/// A mix's cover: live video for the playing mix, its saved thumbnail otherwise.
private struct MixCover: View {
    let ctx: MusicPlayerContext
    let mix: VideoItem
    var radius: CGFloat = 12
    var live = true

    var body: some View {
        Group {
            if live, ctx.isCurrent(mix) {
                MusicArtwork(ctx: ctx, shape: .rounded(radius))
            } else {
                ZStack {
                    Color.black
                    if let image = mix.thumbnail {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        // Thumbnails load lazily elsewhere; decode a real frame instead.
                        VideoExperimentFrame(video: mix, timestamp: min(90, max(1, mix.duration / 3)), contentMode: .fill)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Thin progress line for a mix (live for the current one).
private struct MixProgress: View {
    let ctx: MusicPlayerContext
    let mix: VideoItem
    let palette: MusicPalette
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3))
                Capsule().fill(palette.accent).frame(width: g.size.width * ctx.progress(of: mix))
            }
        }
        .frame(height: height)
    }
}

private struct HeartFrame: View {
    let ctx: MusicPlayerContext
    let mix: VideoItem
    let heart: VideoBookmark
    var radius: CGFloat = 10

    var body: some View {
        VideoExperimentFrame(video: mix, timestamp: heart.timestamp, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Compact now-playing bar used under selectors.
private struct MiniPlayer: View {
    let ctx: MusicPlayerContext
    let d: MusicDesign
    var showScrubber = true

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                MusicArtwork(ctx: ctx, shape: .rounded(8)).frame(width: 64, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ctx.title).font(d.type.font(14)).lineLimit(1)
                    Text(ctx.subtitle).font(.caption2).foregroundStyle(d.palette.dim)
                }
                Spacer(minLength: 0)
                smallButton(ctx.isBookmarked ? "heart.fill" : "heart", label: "Save moment",
                            tint: ctx.isBookmarked ? libHeart(d.palette) : d.palette.text, action: ctx.onToggleBookmark)
                smallButton(ctx.isPlaying ? "pause.fill" : "play.fill", label: ctx.isPlaying ? "Pause" : "Play", action: ctx.onPlayPause)
                smallButton("forward.end.fill", label: "Next track") { ctx.skipTrack(1) }
            }
            if showScrubber { MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 14) }
        }
        .padding(10)
        .background(d.palette.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func smallButton(_ symbol: String, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .bold))
                .foregroundStyle(tint ?? d.palette.text).frame(width: 36, height: 40)
        }
        .buttonStyle(.plain)
        .disabled(!ctx.isReady)
        .accessibilityLabel(label)
    }
}

private func sectionHeader(_ title: String, _ d: MusicDesign, trailing: String? = nil) -> some View {
    HStack {
        Text(title).font(d.type.font(19))
        Spacer()
        if let trailing { Text(trailing).font(.caption.weight(.semibold)).foregroundStyle(d.palette.dim) }
    }
}

private func minutesLabel(_ seconds: TimeInterval) -> String {
    let m = Int(seconds / 60)
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

// MARK: 1 Streaming home (Hulu, Peacock, HBO Max, Tubi, Disney+)

private struct StreamHomeLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ZStack(alignment: .bottom) {
                    MusicArtwork(ctx: ctx, shape: .rounded(18)).aspectRatio(4 / 5, contentMode: .fit)
                    LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                    VStack(spacing: 10) {
                        Text("NOW PLAYING").font(.caption.weight(.black)).tracking(1.5).foregroundStyle(.white.opacity(0.8))
                        Text(ctx.title.uppercased()).font(d.type.font(30, weight: .black)).foregroundStyle(.white)
                            .multilineTextAlignment(.center).lineLimit(2)
                        HStack(spacing: 10) {
                            Button(action: ctx.onPlayPause) {
                                Label(ctx.isPlaying ? "PAUSE" : "PLAY", systemImage: ctx.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.subheadline.weight(.bold)).padding(.horizontal, 18).frame(height: 40)
                                    .background(d.palette.accent == d.palette.text ? .white : d.palette.accent, in: RoundedRectangle(cornerRadius: 6))
                                    .foregroundStyle(.black)
                            }
                            Button(action: ctx.onToggleBookmark) {
                                Label(ctx.isBookmarked ? "SAVED" : "SAVE", systemImage: ctx.isBookmarked ? "heart.fill" : "heart")
                                    .font(.subheadline.weight(.bold)).padding(.horizontal, 18).frame(height: 40)
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: 1.5))
                                    .foregroundStyle(.white)
                            }
                        }
                        .buttonStyle(.plain).disabled(!ctx.isReady)
                        MusicScrubber(ctx: ctx, style: d.scrubber, palette: .onBlack(accent: d.palette.accent, fallback: false), height: 16)
                    }
                    .padding(18)
                }
                sectionHeader("Continue Watching", d)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 12) {
                        ForEach(ctx.mixes) { mix in
                            Button { ctx.open(mix) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    MixCover(ctx: ctx, mix: mix, radius: 10, live: false).frame(width: 170, height: 96)
                                        .overlay(alignment: .bottom) { MixProgress(ctx: ctx, mix: mix, palette: d.palette).padding(6) }
                                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(ctx.isCurrent(mix) ? d.palette.accent : .clear, lineWidth: 2))
                                    Text(ctx.name(of: mix)).font(d.type.font(13, weight: .semibold)).lineLimit(1).frame(width: 170, alignment: .leading)
                                    Text(minutesLabel(mix.duration * (1 - ctx.progress(of: mix))) + " left").font(.caption2).foregroundStyle(d.palette.dim)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                sectionHeader("Your Moments", d, trailing: "\(ctx.allHearts.count)")
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(ctx.allHearts, id: \.heart.id) { item in
                            Button { ctx.open(item.mix, at: item.heart.timestamp) } label: {
                                HeartFrame(ctx: ctx, mix: item.mix, heart: item.heart).frame(width: 110, height: 160)
                                    .overlay(alignment: .topTrailing) { Image(systemName: "heart.fill").foregroundStyle(libHeart(d.palette)).padding(6) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Moment in \(ctx.name(of: item.mix))")
                        }
                        if ctx.allHearts.isEmpty { Text("Save moments to fill this row.").foregroundStyle(d.palette.dim) }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

// MARK: 2 Top 10 (Hypelist, Netflix Top 10)

private struct Top10Layout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    private var ranked: [VideoItem] {
        ctx.mixes.sorted { (ctx.isCurrent($0) ? ctx.bookmarks.count : ctx.hearts(for: $0).count) > (ctx.isCurrent($1) ? ctx.bookmarks.count : ctx.hearts(for: $1).count) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("Top \(min(10, ranked.count)) by hearts", d)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: -8) {
                    ForEach(Array(ranked.prefix(10).enumerated()), id: \.element.id) { index, mix in
                        Button { ctx.open(mix) } label: {
                            HStack(alignment: .bottom, spacing: -22) {
                                Text("\(index + 1)").font(.system(size: 120, weight: .black, design: .rounded))
                                    .foregroundStyle(d.palette.background[0])
                                    .shadow(color: d.palette.text, radius: 0, x: 2, y: 0).shadow(color: d.palette.text, radius: 0, x: -2, y: 0)
                                MixCover(ctx: ctx, mix: mix, radius: 12).frame(width: 118, height: 176)
                                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ctx.isCurrent(mix) ? d.palette.accent : .clear, lineWidth: 3))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Number \(index + 1), \(ctx.name(of: mix))")
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(height: 190)
            sectionHeader("Moments in \(ctx.title)", d, trailing: "\(ctx.bookmarks.count)")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(ctx.sortedHearts) { heart in
                        Button { ctx.seek(heart.timestamp) } label: {
                            HeartFrame(ctx: ctx, mix: ctx.video, heart: heart).frame(width: 150, height: 96)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { ctx.onDeleteBookmark(heart) } }
                    }
                }
            }
            .frame(height: 100)
            Spacer(minLength: 0)
            MiniPlayer(ctx: ctx, d: d)
        }
        .padding(.horizontal, 16)
    }
}

// MARK: 3 Picker grid (LinkedIn, Google Photos, Halide, Claude asset picker)

private struct PickerGridLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 10) {
            MusicArtwork(ctx: ctx, shape: .rounded(14), fit: true).aspectRatio(16 / 9, contentMode: .fit)
            MiniPlayer(ctx: ctx, d: d)
            HStack {
                Text("Choose a mix").font(d.type.font(17))
                Spacer()
                Text("\(ctx.mixes.count) videos").font(.caption).foregroundStyle(d.palette.dim)
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 3), spacing: 3) {
                    ForEach(ctx.mixes) { mix in
                        Button { ctx.open(mix) } label: {
                            MixCover(ctx: ctx, mix: mix, radius: 2, live: false)
                                .aspectRatio(1, contentMode: .fill)
                                .frame(minHeight: 110)
                                .clipped()
                                .overlay(alignment: .bottomTrailing) {
                                    Text(minutesLabel(mix.duration)).font(.caption2.weight(.bold)).padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white).padding(4)
                                }
                                .overlay(alignment: .topLeading) {
                                    let count = ctx.isCurrent(mix) ? ctx.bookmarks.count : ctx.hearts(for: mix).count
                                    if count > 0 {
                                        Label("\(count)", systemImage: "heart.fill").font(.caption2.weight(.bold))
                                            .padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.55), in: Capsule())
                                            .foregroundStyle(.white).padding(4)
                                    }
                                }
                                .overlay {
                                    if ctx.isCurrent(mix) {
                                        Rectangle().strokeBorder(d.palette.accent, lineWidth: 3)
                                            .overlay(alignment: .topTrailing) {
                                                Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(d.palette.accent).background(Circle().fill(.white)).padding(5)
                                            }
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ctx.name(of: mix))
                        .accessibilityAddTraits(ctx.isCurrent(mix) ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.horizontal, 12)
    }
}

// MARK: 4 Collection (Brink "Starred", Apple Music playlist)

private struct CollectionDetailLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    private var hearted: [VideoItem] {
        ctx.mixes.filter { ctx.isCurrent($0) ? !ctx.bookmarks.isEmpty : !ctx.hearts(for: $0).isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ZStack {
                    ForEach(Array(hearted.prefix(3).enumerated().reversed()), id: \.element.id) { index, mix in
                        MixCover(ctx: ctx, mix: mix, radius: 18).frame(width: 170, height: 170)
                            .rotationEffect(.degrees(Double(index) * 8 - 8))
                            .offset(x: CGFloat(index) * 16 - 16)
                            .shadow(radius: 8)
                    }
                    if hearted.isEmpty { MusicArtwork(ctx: ctx, shape: .rounded(18)).frame(width: 170, height: 170) }
                }
                .frame(height: 200)
                Text("YOUR FAVOURITES").font(.caption.weight(.bold)).tracking(2).foregroundStyle(d.palette.dim)
                Text("Starred").font(d.type.font(36))
                Text("\(ctx.allHearts.count) moments · \(hearted.count) mixes").font(.subheadline).foregroundStyle(d.palette.dim)
                HStack(spacing: 10) {
                    Button {
                        if let latest = ctx.allHearts.max(by: { $0.heart.createdAt < $1.heart.createdAt }) {
                            ctx.open(latest.mix, at: latest.heart.timestamp)
                        } else { ctx.onPlayPause() }
                    } label: {
                        Label("Play Latest", systemImage: "play.fill").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                            .background(Capsule().fill(d.palette.accent)).foregroundStyle(d.palette.background[0])
                    }
                    Button(action: ctx.onToggleBookmark) {
                        Label(ctx.isBookmarked ? "Starred" : "Star this", systemImage: ctx.isBookmarked ? "star.fill" : "star")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                            .background(Capsule().fill(d.palette.surface)).foregroundStyle(libHeart(d.palette))
                    }
                }
                .buttonStyle(.plain).disabled(!ctx.isReady)
                sectionHeader("Moments", d)
                ForEach(ctx.allHearts, id: \.heart.id) { item in
                    Button { ctx.open(item.mix, at: item.heart.timestamp) } label: {
                        HStack(spacing: 12) {
                            HeartFrame(ctx: ctx, mix: item.mix, heart: item.heart).frame(width: 64, height: 64)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(ctx.name(of: item.mix)).font(d.type.font(15)).lineLimit(1)
                                Text("Track \(Int(item.heart.timestamp / 300) + 1)").font(.caption).foregroundStyle(d.palette.dim)
                            }
                            Spacer()
                            Image(systemName: ctx.isCurrent(item.mix) && ctx.currentHeart?.id == item.heart.id ? "waveform" : "play.circle")
                                .font(.title3).foregroundStyle(d.palette.accent)
                        }
                    }
                    .buttonStyle(.plain)
                }
                MiniPlayer(ctx: ctx, d: d)
            }
            .padding(.horizontal, 18)
        }
    }
}

// MARK: 5 Show page (Tubi, Peacock, Disney+ series page)

private struct ShowPageLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var tab = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MusicArtwork(ctx: ctx, shape: .rounded(0), fit: true).aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottom) { MusicScrubber(ctx: ctx, style: .hairline, palette: .onBlack(accent: d.palette.accent, fallback: false), height: 12) }
            VStack(alignment: .leading, spacing: 8) {
                Text(ctx.title).font(d.type.font(26)).lineLimit(2)
                Text("Mix · \(minutesLabel(ctx.duration)) · \(ctx.trackCount) tracks · \(ctx.bookmarks.count) ♥").font(.subheadline).foregroundStyle(d.palette.dim)
                HStack(spacing: 10) {
                    Button(action: ctx.onPlayPause) {
                        Label(ctx.isPlaying ? "Pause" : "Play Track \(ctx.trackIndex + 1)", systemImage: ctx.isPlaying ? "pause.fill" : "play.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                            .background(Capsule().fill(d.palette.accent)).foregroundStyle(d.palette.background[0])
                    }
                    Button(action: ctx.onToggleBookmark) {
                        Image(systemName: ctx.isBookmarked ? "bookmark.fill" : "bookmark").font(.title3).frame(width: 48, height: 48)
                            .background(Circle().fill(d.palette.surface))
                    }
                    .accessibilityLabel("Save moment")
                }
                .buttonStyle(.plain).disabled(!ctx.isReady)
                Picker("Section", selection: $tab) {
                    Text("Tracks").tag(0); Text("Mixes").tag(1); Text("Moments").tag(2)
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 16)
            List {
                switch tab {
                case 0:
                    ForEach(ctx.timeline.sections) { section in
                        Button { ctx.seek(section.start) } label: {
                            HStack(spacing: 12) {
                                MusicTrackFrame(ctx: ctx, section: section).frame(width: 110, height: 62).clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading) {
                                    Text("\(section.id + 1). Track \(section.id + 1)").font(d.type.font(15, weight: .semibold))
                                    Text("5m").font(.caption).foregroundStyle(d.palette.dim)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(section.id == ctx.trackIndex ? d.palette.accent.opacity(0.15) : Color.clear)
                    }
                case 1:
                    ForEach(ctx.mixes) { mix in
                        Button { ctx.open(mix) } label: {
                            HStack(spacing: 12) {
                                MixCover(ctx: ctx, mix: mix, radius: 6, live: false).frame(width: 110, height: 62)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(ctx.name(of: mix)).font(d.type.font(15, weight: .semibold)).lineLimit(1)
                                    MixProgress(ctx: ctx, mix: mix, palette: d.palette).frame(width: 120)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(ctx.isCurrent(mix) ? d.palette.accent.opacity(0.15) : Color.clear)
                    }
                default:
                    ForEach(ctx.allHearts, id: \.heart.id) { item in
                        Button { ctx.open(item.mix, at: item.heart.timestamp) } label: {
                            HStack(spacing: 12) {
                                HeartFrame(ctx: ctx, mix: item.mix, heart: item.heart, radius: 6).frame(width: 110, height: 62)
                                Text(ctx.name(of: item.mix)).font(d.type.font(14, weight: .semibold)).lineLimit(2)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

// MARK: 6 Swipe deck (Tinder)

private struct SwipeDeckLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var index = 0
    @State private var drag: CGSize = .zero

    private var deck: [VideoItem] { ctx.mixes }
    private var top: VideoItem? { deck.isEmpty ? nil : deck[index % deck.count] }

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                if deck.count > 1 {
                    MixCover(ctx: ctx, mix: deck[(index + 1) % deck.count], radius: 26, live: false)
                        .scaleEffect(0.94).offset(y: 14).opacity(0.7)
                }
                if let top {
                    ZStack(alignment: .bottomLeading) {
                        MixCover(ctx: ctx, mix: top, radius: 26)
                        LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                            .clipShape(RoundedRectangle(cornerRadius: 26))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(ctx.name(of: top)).font(d.type.font(28, weight: .black))
                            HStack(spacing: 6) {
                                chip("\(minutesLabel(top.duration))")
                                chip("\(ctx.isCurrent(top) ? ctx.bookmarks.count : ctx.hearts(for: top).count) ♥")
                                if ctx.isCurrent(top) { chip("Playing") }
                            }
                        }
                        .foregroundStyle(.white).padding(20)
                        if drag.width > 40 { stamp("PLAY", .green).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading) }
                        if drag.width < -40 { stamp("NEXT", .red).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing) }
                    }
                    .offset(drag)
                    .rotationEffect(.degrees(Double(drag.width / 20)))
                    .gesture(DragGesture()
                        .onChanged { drag = $0.translation }
                        .onEnded { v in
                            if v.translation.width > 120 { play(top) } else if v.translation.width < -120 { skip() }
                            withAnimation(.spring(duration: 0.4)) { drag = .zero }
                        })
                    .accessibilityLabel("\(ctx.name(of: top)). Swipe right to play, left for next")
                }
            }
            .aspectRatio(0.72, contentMode: .fit)
            .padding(.horizontal, 22)
            HStack(spacing: 18) {
                round("arrow.uturn.left", .yellow, size: 52, label: "Previous mix") { withAnimation { index = (index - 1 + max(deck.count, 1)) % max(deck.count, 1) } }
                round("xmark", .pink, size: 64, label: "Next mix") { skip() }
                round(ctx.isBookmarked ? "star.fill" : "star", .blue, size: 52, label: "Save moment", action: ctx.onToggleBookmark)
                round("heart.fill", .green, size: 64, label: "Play this mix") { if let top { play(top) } }
                round(ctx.isPlaying ? "pause.fill" : "play.fill", .white, size: 52, label: ctx.isPlaying ? "Pause" : "Play", action: ctx.onPlayPause)
            }
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 18).padding(.horizontal, 24)
        }
        .onAppear { index = deck.firstIndex { ctx.isCurrent($0) } ?? 0 }
        .sensoryFeedback(.selection, trigger: index)
    }

    private func play(_ mix: VideoItem) { ctx.open(mix) }
    private func skip() { withAnimation(.spring(duration: 0.35)) { index = (index + 1) % max(deck.count, 1) } }

    private func chip(_ text: String) -> some View {
        Text(text).font(.caption.weight(.bold)).padding(.horizontal, 8).padding(.vertical, 4).background(.white.opacity(0.2), in: Capsule())
    }

    private func stamp(_ text: String, _ color: Color) -> some View {
        Text(text).font(.system(size: 36, weight: .black)).foregroundStyle(color)
            .padding(8).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color, lineWidth: 4))
            .rotationEffect(.degrees(text == "PLAY" ? -15 : 15)).padding(24)
    }

    private func round(_ symbol: String, _ color: Color, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size * 0.4, weight: .black)).foregroundStyle(color)
                .frame(width: size, height: size).background(Circle().fill(Color.black.opacity(0.85)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: 7 Moments map (corner, Hypelist, Places, Polarsteps)

private struct MomentsMapLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var focused: VideoItem.ID?

    private func point(for mix: VideoItem, in size: CGSize) -> CGPoint {
        // Pure hash spread so pins scatter across the whole map.
        let seed = MusicLevels.seed(mix.id)
        let fx = Double(seed % 997) / 997
        let fy = Double((seed / 997) % 991) / 991
        return CGPoint(x: size.width * (0.1 + 0.8 * fx), y: size.height * (0.08 + 0.62 * fy))
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { g in
                ZStack {
                    Canvas { context, size in
                        // Stylised streets and water, deterministic.
                        for i in 0..<14 {
                            var path = Path()
                            let y = size.height * CGFloat(i) / 14
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addCurve(to: CGPoint(x: size.width, y: y + 40), control1: CGPoint(x: size.width * 0.3, y: y - 30), control2: CGPoint(x: size.width * 0.7, y: y + 60))
                            context.stroke(path, with: .color(d.palette.text.opacity(0.08)), lineWidth: i % 4 == 0 ? 6 : 2)
                        }
                        context.fill(Path(ellipseIn: CGRect(x: size.width * 0.55, y: size.height * 0.05, width: size.width * 0.6, height: size.height * 0.3)),
                                     with: .color(d.palette.accent.opacity(0.12)))
                    }
                    ForEach(ctx.mixes) { mix in
                        let p = point(for: mix, in: g.size)
                        let hearts = ctx.isCurrent(mix) ? ctx.bookmarks.count : ctx.hearts(for: mix).count
                        Button { focused = mix.id; ctx.open(mix) } label: {
                            VStack(spacing: 2) {
                                MixCover(ctx: ctx, mix: mix, radius: 22, live: false).frame(width: 44, height: 44)
                                    .overlay(Circle().strokeBorder(ctx.isCurrent(mix) ? d.palette.accent : .white, lineWidth: 3))
                                    .clipShape(Circle())
                                if hearts > 0 {
                                    Text("\(hearts)♥").font(.caption2.weight(.black)).padding(.horizontal, 5)
                                        .background(Capsule().fill(libHeart(d.palette))).foregroundStyle(.white)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                        .position(p)
                        .accessibilityLabel(ctx.name(of: mix))
                    }
                }
            }
            VStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(ctx.sortedHearts) { heart in
                            Button { ctx.seek(heart.timestamp) } label: {
                                HeartFrame(ctx: ctx, mix: ctx.video, heart: heart, radius: 14).frame(width: 130, height: 84)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(height: 86)
                HStack(spacing: 12) {
                    MusicArtwork(ctx: ctx, shape: .rounded(14)).frame(width: 110, height: 70)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(ctx.title).font(d.type.font(18, weight: .black)).lineLimit(1)
                        Text("\(ctx.bookmarks.count) saves · \(ctx.subtitle)").font(.caption).foregroundStyle(d.palette.dim)
                        MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 12)
                    }
                    VStack {
                        Button(action: ctx.onToggleBookmark) { Image(systemName: ctx.isBookmarked ? "bookmark.fill" : "bookmark").frame(width: 40, height: 40) }
                            .accessibilityLabel("Save moment")
                        Button(action: ctx.onPlayPause) { Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill").frame(width: 40, height: 40) }
                            .accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 22))
            }
            .padding(.horizontal, 12)
        }
    }
}

// MARK: 8 Journey (Life Reset journey, Journal timeline)

private struct JourneyTimelineLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 10) {
            MiniPlayer(ctx: ctx, d: d).padding(.horizontal, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Journey").font(d.type.font(34, weight: .black)).padding(.bottom, 12)
                    ForEach(Array(ctx.mixes.enumerated()), id: \.element.id) { index, mix in
                        let hearts = ctx.isCurrent(mix) ? ctx.sortedHearts : ctx.hearts(for: mix)
                        HStack(alignment: .top, spacing: 14) {
                            VStack(spacing: 0) {
                                RoundedRectangle(cornerRadius: 8).fill(ctx.isCurrent(mix) ? d.palette.accent : d.palette.surface)
                                    .frame(width: 34, height: 34)
                                    .overlay(Image(systemName: ctx.isCurrent(mix) ? "play.fill" : "music.note").font(.caption.weight(.bold))
                                        .foregroundStyle(ctx.isCurrent(mix) ? d.palette.background[0] : d.palette.text))
                                Rectangle().fill(d.palette.dim.opacity(0.4)).frame(width: 2).frame(maxHeight: .infinity)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Button { ctx.open(mix) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Mix \(index + 1)").font(.caption.weight(.bold)).foregroundStyle(d.palette.dim)
                                        Text(ctx.name(of: mix)).font(d.type.font(18)).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                                    ForEach(hearts.prefix(4)) { heart in
                                        Button { ctx.open(mix, at: heart.timestamp) } label: {
                                            HeartFrame(ctx: ctx, mix: mix, heart: heart).frame(height: 70)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    if hearts.isEmpty {
                                        RoundedRectangle(cornerRadius: 10).strokeBorder(d.palette.dim.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                                            .frame(height: 70)
                                            .overlay(Label("Add moments", systemImage: "plus").font(.caption).foregroundStyle(d.palette.dim))
                                    }
                                }
                            }
                            .padding(.bottom, 22)
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }
}

// MARK: 9 Search & browse (Tubi genres, Shazam, Matter, Hulu search)

private struct SearchBrowseLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var query = ""

    private var results: [VideoItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return q.isEmpty ? ctx.mixes : ctx.mixes.filter { ctx.name(of: $0).lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(d.palette.dim)
                TextField("What do you want to hear?", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(d.palette.dim) }
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14).frame(height: 48)
            .background(Capsule().fill(d.palette.surface))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if query.isEmpty {
                        sectionHeader("Moments", d, trailing: "\(ctx.allHearts.count)")
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(ctx.allHearts.prefix(6), id: \.heart.id) { item in
                                Button { ctx.open(item.mix, at: item.heart.timestamp) } label: {
                                    HeartFrame(ctx: ctx, mix: item.mix, heart: item.heart, radius: 14).frame(height: 90)
                                        .overlay(alignment: .bottomLeading) {
                                            Text(ctx.name(of: item.mix)).font(d.type.font(13, weight: .bold)).foregroundStyle(.white)
                                                .lineLimit(1).shadow(radius: 3).padding(8)
                                        }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    sectionHeader(query.isEmpty ? "All mixes" : "Results (\(results.count))", d)
                    ForEach(results) { mix in
                        Button { ctx.open(mix) } label: {
                            HStack(spacing: 12) {
                                MixCover(ctx: ctx, mix: mix, radius: 8, live: false).frame(width: 96, height: 54)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ctx.name(of: mix)).font(d.type.font(15, weight: .semibold)).lineLimit(1)
                                    Text("Mix · \(minutesLabel(mix.duration))").font(.caption).foregroundStyle(d.palette.dim)
                                }
                                Spacer()
                                if ctx.isCurrent(mix) { EqualizerBars(color: d.palette.accent).frame(width: 16, height: 14) }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    if results.isEmpty { Text("No mixes match “\(query)”.").foregroundStyle(d.palette.dim) }
                }
            }
            MiniPlayer(ctx: ctx, d: d)
        }
        .padding(.horizontal, 14)
    }
}

// MARK: 10 Recents (pliability, Oura session history)

private struct RecentsListLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recents").font(d.type.font(28)).padding(.bottom, 4)
                ForEach(ctx.mixes) { mix in
                    if ctx.isCurrent(mix) {
                        VStack(alignment: .leading, spacing: 10) {
                            MusicArtwork(ctx: ctx, shape: .rounded(12), fit: true).aspectRatio(16 / 9, contentMode: .fit)
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Session").font(.caption.weight(.bold)).foregroundStyle(d.palette.accent)
                                    Text(ctx.name(of: mix)).font(d.type.font(18)).lineLimit(1)
                                }
                                Spacer()
                                MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.55)
                            }
                            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 18)
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(ctx.sortedHearts) { heart in
                                        Button { ctx.seek(heart.timestamp) } label: {
                                            HeartFrame(ctx: ctx, mix: mix, heart: heart, radius: 8).frame(width: 90, height: 54)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Button(action: ctx.onToggleBookmark) {
                                        Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart.badge.plus").frame(width: 54, height: 54)
                                            .background(RoundedRectangle(cornerRadius: 8).fill(d.palette.background[0]))
                                            .foregroundStyle(libHeart(d.palette))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Save moment")
                                }
                            }
                        }
                        .padding(12)
                        .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 18))
                    } else {
                        Button { ctx.open(mix) } label: {
                            HStack(spacing: 14) {
                                MixCover(ctx: ctx, mix: mix, radius: 8, live: false).frame(width: 120, height: 68)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Session").font(.caption.weight(.bold)).foregroundStyle(d.palette.accent)
                                    Text(ctx.name(of: mix)).font(d.type.font(16)).lineLimit(1)
                                    Text("\(minutesLabel(mix.duration)) · \(ctx.hearts(for: mix).count) ♥").font(.caption).foregroundStyle(d.palette.dim)
                                }
                                Spacer()
                                Image(systemName: "play.fill").frame(width: 36, height: 36).background(Circle().fill(d.palette.surface))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

// MARK: 11 Cover flow (iPod Cover Flow, Liven carousel)

private struct PosterShelfLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 16) {
            GeometryReader { outer in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: -40) {
                        ForEach(ctx.mixes) { mix in
                            GeometryReader { g in
                                let mid = g.frame(in: .global).midX - outer.frame(in: .global).midX
                                let angle = Double(max(-60, min(60, -mid / 3)))
                                Button { ctx.open(mix) } label: {
                                    MixCover(ctx: ctx, mix: mix, radius: 8)
                                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(ctx.isCurrent(mix) ? d.palette.accent : .clear, lineWidth: 3))
                                        .shadow(color: .black.opacity(0.5), radius: 10, y: 8)
                                }
                                .buttonStyle(.plain)
                                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                                .scaleEffect(1 - min(abs(mid) / 900, 0.25))
                                .accessibilityLabel(ctx.name(of: mix))
                            }
                            .frame(width: 200, height: 200)
                        }
                    }
                    .padding(.horizontal, outer.size.width / 2 - 100)
                    .frame(height: outer.size.height)
                }
            }
            .frame(height: 230)
            Text(ctx.title).font(d.type.font(22)).lineLimit(1)
            Text(ctx.subtitle).font(.subheadline).foregroundStyle(d.palette.dim)
            MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 26).padding(.horizontal, 24)
            MusicTransport(ctx: ctx, style: d.transport, palette: d.palette, scale: 0.85)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(ctx.sortedHearts) { heart in
                        Button { ctx.seek(heart.timestamp) } label: {
                            HeartFrame(ctx: ctx, mix: ctx.video, heart: heart, radius: 40).frame(width: 80, height: 80)
                                .overlay(Circle().strokeBorder(libHeart(d.palette), lineWidth: ctx.currentHeart?.id == heart.id ? 3 : 0))
                        }
                        .buttonStyle(.plain)
                    }
                    Button(action: ctx.onToggleBookmark) {
                        Image(systemName: ctx.isBookmarked ? "heart.fill" : "plus").font(.title3).frame(width: 80, height: 80)
                            .background(Circle().fill(d.palette.surface)).foregroundStyle(libHeart(d.palette))
                    }
                    .buttonStyle(.plain).accessibilityLabel("Save moment")
                }
                .padding(.horizontal, 20)
            }
        }
    }
}

// MARK: 12 Split pane (Hulu player + list, iPad-style)

private struct SplitPaneLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var tab = 1

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottomLeading) {
                MusicArtwork(ctx: ctx, shape: .rounded(0)).frame(maxHeight: .infinity)
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 8) {
                    MusicTitle(ctx: ctx, design: d, size: 20, lines: 1, palette: .onBlack(accent: d.palette.accent, fallback: false))
                    HStack {
                        MusicTransport(ctx: ctx, style: .plain, palette: .onBlack(accent: d.palette.accent, fallback: false), scale: 0.6)
                        Spacer()
                        Button(action: ctx.onToggleBookmark) {
                            Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart").font(.title2).foregroundStyle(ctx.isBookmarked ? libHeart(d.palette) : .white)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Save moment")
                    }
                    MusicScrubber(ctx: ctx, style: d.scrubber, palette: .onBlack(accent: d.palette.accent, fallback: false), height: 14)
                }
                .padding(14)
            }
            .frame(height: 330)
            .clipped()
            HStack(spacing: 0) {
                ForEach(Array(["Tracks", "Mixes", "Moments"].enumerated()), id: \.offset) { i, title in
                    Button(title) { tab = i }
                        .font(.subheadline.weight(tab == i ? .bold : .medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(alignment: .bottom) { Rectangle().fill(tab == i ? d.palette.accent : .clear).frame(height: 3) }
                        .buttonStyle(.plain)
                }
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    if tab == 0 {
                        ForEach(ctx.timeline.sections) { s in
                            row(title: "Track \(s.id + 1)", detail: s.id == ctx.trackIndex ? "Playing" : "", active: s.id == ctx.trackIndex) {
                                MusicTrackFrame(ctx: ctx, section: s)
                            } action: { ctx.seek(s.start) }
                        }
                    } else if tab == 1 {
                        ForEach(ctx.mixes) { mix in
                            row(title: ctx.name(of: mix), detail: minutesLabel(mix.duration), active: ctx.isCurrent(mix)) {
                                MixCover(ctx: ctx, mix: mix, radius: 6, live: false)
                            } action: { ctx.open(mix) }
                        }
                    } else {
                        ForEach(ctx.allHearts, id: \.heart.id) { item in
                            row(title: ctx.name(of: item.mix), detail: "Track \(Int(item.heart.timestamp / 300) + 1)",
                                active: ctx.isCurrent(item.mix) && ctx.currentHeart?.id == item.heart.id) {
                                HeartFrame(ctx: ctx, mix: item.mix, heart: item.heart, radius: 6)
                            } action: { ctx.open(item.mix, at: item.heart.timestamp) }
                        }
                    }
                }
                .padding(12)
            }
        }
    }

    private func row<Thumb: View>(title: String, detail: String, active: Bool, @ViewBuilder thumb: () -> Thumb,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                thumb().frame(width: 96, height: 54).clipShape(RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(d.type.font(15, weight: .semibold)).lineLimit(1)
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(d.palette.dim) }
                }
                Spacer()
                if active { EqualizerBars(color: d.palette.accent).frame(width: 16, height: 14) }
            }
            .padding(8)
            .background(active ? d.palette.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

// MARK: 13 Hearts inbox (Matter highlights, Readwise)

private struct HeartsInboxLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 10) {
            List {
                Section {
                    HStack(spacing: 10) {
                        tile("Recents", "clock.fill", .indigo) { if let first = ctx.mixes.first { ctx.open(first) } }
                        tile("Favourites", "star.fill", .yellow) { ctx.jumpHeart(forward: true) }
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                ForEach(ctx.mixes) { mix in
                    let hearts = ctx.isCurrent(mix) ? ctx.sortedHearts : ctx.hearts(for: mix)
                    if !hearts.isEmpty || ctx.isCurrent(mix) {
                        Section {
                            ForEach(hearts) { heart in
                                Button { ctx.open(mix, at: heart.timestamp) } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        Rectangle().fill(libHeart(d.palette)).frame(width: 3)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("“Moment in track \(Int(heart.timestamp / 300) + 1)”").font(d.type.font(15, weight: .regular))
                                            Text("Saved \(heart.createdAt.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(d.palette.dim)
                                        }
                                        Spacer()
                                        HeartFrame(ctx: ctx, mix: mix, heart: heart, radius: 6).frame(width: 70, height: 44)
                                    }
                                }
                                .buttonStyle(.plain)
                                .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { BookmarkManager.shared.removeBookmark(heart) } }
                            }
                            if hearts.isEmpty { Text("No highlights yet — tap ♥ while it plays.").foregroundStyle(d.palette.dim) }
                        } header: {
                            Button { ctx.open(mix) } label: {
                                HStack {
                                    Text(ctx.name(of: mix)).font(d.type.font(15, weight: .bold)).lineLimit(1)
                                    if ctx.isCurrent(mix) { EqualizerBars(color: d.palette.accent).frame(width: 14, height: 12) }
                                    Spacer()
                                    Text("\(hearts.count)").foregroundStyle(d.palette.dim)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                        .listRowBackground(d.palette.surface)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            MiniPlayer(ctx: ctx, d: d).padding(.horizontal, 14)
        }
    }

    private func tile(_ title: String, _ symbol: String, _ color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(title).font(d.type.font(16))
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}

// MARK: 14 Folders (Freeform boards, Apple News, Brink playlists)

private struct FoldersBoardLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    @State private var open: VideoItem.ID?

    var body: some View {
        VStack(spacing: 12) {
            MiniPlayer(ctx: ctx, d: d)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 18) {
                    ForEach(ctx.mixes) { mix in
                        let hearts = ctx.isCurrent(mix) ? ctx.sortedHearts : ctx.hearts(for: mix)
                        Button {
                            withAnimation(.spring(duration: 0.4)) { open = open == mix.id ? nil : mix.id }
                            ctx.open(mix)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottom) {
                                    ForEach(Array(hearts.prefix(3).enumerated()), id: \.element.id) { i, heart in
                                        HeartFrame(ctx: ctx, mix: mix, heart: heart, radius: 8)
                                            .frame(width: 110, height: 80)
                                            .rotationEffect(.degrees(Double(i - 1) * (open == mix.id ? 14 : 5)))
                                            .offset(y: open == mix.id ? -30 : -12)
                                    }
                                    if hearts.isEmpty {
                                        MixCover(ctx: ctx, mix: mix, radius: 8, live: false).frame(width: 110, height: 80).offset(y: -12)
                                    }
                                    UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 16, bottomTrailingRadius: 16, topTrailingRadius: 16)
                                        .fill(LinearGradient(colors: [d.palette.accent.opacity(0.9), d.palette.accent.opacity(0.6)], startPoint: .top, endPoint: .bottom))
                                        .frame(height: 70)
                                        .overlay(alignment: .bottomTrailing) {
                                            if ctx.isCurrent(mix) { Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.white).padding(8) }
                                        }
                                }
                                .frame(height: 130)
                                Text(ctx.name(of: mix)).font(d.type.font(14)).lineLimit(1)
                                Text("\(hearts.count) moments").font(.caption).foregroundStyle(d.palette.dim)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 16)
    }
}

// MARK: 15 Bento (Box Box Club, Fabric home)

private struct BentoLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    private var nextMix: VideoItem? {
        guard let i = ctx.mixes.firstIndex(where: { ctx.isCurrent($0) }), ctx.mixes.count > 1 else { return nil }
        return ctx.mixes[(i + 1) % ctx.mixes.count]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                ZStack(alignment: .bottomLeading) {
                    MusicArtwork(ctx: ctx, shape: .rounded(26)).frame(height: 230)
                    LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom).clipShape(RoundedRectangle(cornerRadius: 26))
                    HStack {
                        MusicTitle(ctx: ctx, design: d, size: 20, lines: 1, palette: .onBlack(accent: d.palette.accent, fallback: false))
                        Button(action: ctx.onPlayPause) {
                            Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill").font(.title2).frame(width: 54, height: 54)
                                .background(Circle().fill(.white)).foregroundStyle(.black)
                        }
                        .buttonStyle(.plain).accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
                    }
                    .padding(16)
                }
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 20).padding(.horizontal, 6)
                HStack(spacing: 10) {
                    bento(color: d.palette.accent) {
                        VStack(alignment: .leading) {
                            Image(systemName: "heart.fill").font(.title2)
                            Spacer()
                            Text("\(ctx.allHearts.count)").font(d.type.font(38, weight: .black))
                            Text("moments saved").font(.caption.weight(.bold))
                        }
                        .foregroundStyle(d.palette.background[0])
                    } action: { ctx.onToggleBookmark() }
                    VStack(spacing: 10) {
                        bento(color: d.palette.surface) {
                            Label("Next mix", systemImage: "forward.end.fill").font(d.type.font(15))
                        } action: { if let nextMix { ctx.open(nextMix) } }
                        bento(color: d.palette.surface) {
                            Label("Random moment", systemImage: "dice.fill").font(d.type.font(15))
                        } action: {
                            if let pick = ctx.allHearts.randomElement() { ctx.open(pick.mix, at: pick.heart.timestamp) }
                        }
                    }
                }
                .frame(height: 170)
                bento(color: d.palette.surface) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Library").font(d.type.font(17))
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(ctx.mixes) { mix in
                                    Button { ctx.open(mix) } label: {
                                        MixCover(ctx: ctx, mix: mix, radius: 12, live: false).frame(width: 88, height: 88)
                                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ctx.isCurrent(mix) ? d.palette.accent : .clear, lineWidth: 3))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(ctx.name(of: mix))
                                }
                            }
                        }
                    }
                } action: {}
            }
            .padding(.horizontal, 14)
        }
    }

    private func bento<Content: View>(color: Color, @ViewBuilder content: () -> Content, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(16)
                .background(color, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

// MARK: 16 Spotlight (Peacock hero, Apple TV)

private struct SpotlightHeroLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 14) {
            ZStack(alignment: .bottom) {
                MusicArtwork(ctx: ctx, shape: .rounded(24))
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom).clipShape(RoundedRectangle(cornerRadius: 24))
                VStack(spacing: 10) {
                    Text(ctx.title).font(d.type.font(34, weight: .black)).foregroundStyle(.white).multilineTextAlignment(.center).lineLimit(2)
                    Text("\(ctx.bookmarks.count) MOMENTS · \(ctx.trackCount) TRACKS").font(.caption.weight(.bold)).tracking(1)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.5), in: Capsule()).foregroundStyle(.white)
                    Button(action: ctx.onPlayPause) {
                        Label(ctx.isPlaying ? "PAUSE" : "WATCH TRACK \(ctx.trackIndex + 1)", systemImage: ctx.isPlaying ? "pause.fill" : "play.fill")
                            .font(.headline).padding(.horizontal, 24).frame(height: 48)
                            .background(Capsule().fill(d.palette.accent == d.palette.text ? .yellow : d.palette.accent))
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain).disabled(!ctx.isReady)
                    MusicScrubber(ctx: ctx, style: d.scrubber, palette: .onBlack(accent: d.palette.accent, fallback: false), height: 16)
                }
                .padding(18)
            }
            .frame(maxHeight: .infinity)
            HStack {
                Text("Because you saved these").font(d.type.font(17))
                Spacer()
                Button(action: ctx.onToggleBookmark) { Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart").foregroundStyle(libHeart(d.palette)) }
                    .buttonStyle(.plain).accessibilityLabel("Save moment")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(ctx.allHearts, id: \.heart.id) { item in
                        Button { ctx.open(item.mix, at: item.heart.timestamp) } label: {
                            HeartFrame(ctx: ctx, mix: item.mix, heart: item.heart, radius: 10).frame(width: 96, height: 136)
                                .overlay(alignment: .bottomLeading) {
                                    Text(ctx.name(of: item.mix)).font(.caption2.weight(.bold)).foregroundStyle(.white).lineLimit(2).shadow(radius: 3).padding(6)
                                }
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(ctx.mixes.filter { !ctx.isCurrent($0) }) { mix in
                        Button { ctx.open(mix) } label: {
                            MixCover(ctx: ctx, mix: mix, radius: 10, live: false).frame(width: 96, height: 136).opacity(0.85)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(ctx.name(of: mix))
                    }
                }
            }
            .frame(height: 140)
        }
        .padding(.horizontal, 14)
    }
}

// MARK: 17 Passport (Flighty passport)

private struct PassportLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    private var totalMinutes: Int { Int(ctx.mixes.reduce(0) { $0 + $1.duration } / 60) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 12) {
                    ZStack {
                        Canvas { context, size in
                            // Routes between mixes, one arc per saved moment.
                            let hearts = ctx.allHearts
                            for (i, item) in hearts.enumerated() {
                                let a = CGPoint(x: size.width * 0.2, y: size.height * 0.7)
                                let seed = MusicLevels.seed(item.heart.id.uuidString)
                                let b = CGPoint(x: size.width * (0.3 + 0.65 * MusicLevels.level(i, seed: seed)), y: size.height * (0.15 + 0.6 * MusicLevels.level(i + 9, seed: seed)))
                                var path = Path(); path.move(to: a)
                                path.addQuadCurve(to: b, control: CGPoint(x: (a.x + b.x) / 2, y: min(a.y, b.y) - 40))
                                context.stroke(path, with: .color(d.palette.accent.opacity(0.8)), lineWidth: 1.5)
                                context.fill(Path(ellipseIn: CGRect(x: b.x - 3, y: b.y - 3, width: 6, height: 6)), with: .color(libHeart(d.palette)))
                            }
                        }
                        MusicArtwork(ctx: ctx, shape: .circle).frame(width: 54, height: 54).position(x: 70, y: 110)
                    }
                    .frame(height: 160)
                    .background(d.palette.background[0].opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                    Text("MY CUE PASSPORT").font(.system(size: 15, weight: .black, design: .monospaced)).foregroundStyle(d.palette.accent)
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(ctx.mixes.count)").font(d.type.font(56, weight: .black))
                        Text("mixes").font(d.type.font(22))
                        Spacer()
                    }
                    HStack {
                        stat("Moments", "\(ctx.allHearts.count)")
                        stat("Listening", "\(totalMinutes / 60)h \(totalMinutes % 60)m")
                        stat("Tracks", "\(ctx.mixes.reduce(0) { $0 + max(1, Int(($1.duration / 300).rounded(.up))) })")
                    }
                    Text("CUE<<\(ctx.title.uppercased().replacingOccurrences(of: " ", with: "<"))<<<<<<<<<<<<")
                        .font(.system(size: 11, design: .monospaced)).lineLimit(1).foregroundStyle(d.palette.dim)
                }
                .padding(18)
                .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 22))
                .overlay(alignment: .top) { Rectangle().fill(d.palette.accent).frame(height: 8).clipShape(UnevenRoundedRectangle(topLeadingRadius: 22, topTrailingRadius: 22)) }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ctx.mixes) { mix in
                            Button { ctx.open(mix) } label: {
                                Text(String(ctx.name(of: mix).prefix(12))).font(.caption.weight(.bold)).padding(.horizontal, 10).frame(height: 32)
                                    .background(Capsule().fill(ctx.isCurrent(mix) ? d.palette.accent : d.palette.surface))
                                    .foregroundStyle(ctx.isCurrent(mix) ? d.palette.background[0] : d.palette.text)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                MiniPlayer(ctx: ctx, d: d)
            }
            .padding(.horizontal, 16)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(d.palette.dim)
            Text(value).font(d.type.font(17)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: 18 Up next (Brink continue listening, ElevenReader)

private struct QueueSheetLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    MusicArtwork(ctx: ctx, shape: .rounded(12)).frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("CONTINUE LISTENING").font(.caption2.weight(.black)).tracking(1).foregroundStyle(d.palette.dim)
                        Text(ctx.title).font(d.type.font(19)).lineLimit(2)
                        Text(ctx.subtitle).font(.caption).foregroundStyle(d.palette.dim)
                    }
                }
                MusicScrubber(ctx: ctx, style: d.scrubber, palette: d.palette, height: 16)
                HStack(spacing: 10) {
                    Button(action: ctx.onPlayPause) {
                        Label(ctx.isPlaying ? "Playing" : "Resume", systemImage: ctx.isPlaying ? "pause.fill" : "play.fill")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 46)
                            .background(Capsule().fill(d.palette.background[0])).foregroundStyle(d.palette.text)
                    }
                    Button(action: ctx.onToggleBookmark) {
                        Image(systemName: ctx.isBookmarked ? "heart.fill" : "heart").frame(width: 46, height: 46)
                            .background(Circle().fill(d.palette.background[0])).foregroundStyle(libHeart(d.palette))
                    }
                    .accessibilityLabel("Save moment")
                }
                .buttonStyle(.plain).disabled(!ctx.isReady)
            }
            .padding(16)
            .background(d.palette.accent.opacity(0.35), in: RoundedRectangle(cornerRadius: 24))
            List {
                Section("Up next") {
                    ForEach(upNext) { mix in
                        Button { ctx.open(mix) } label: {
                            HStack(spacing: 12) {
                                MixCover(ctx: ctx, mix: mix, radius: 8, live: false).frame(width: 60, height: 60)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(ctx.name(of: mix)).font(d.type.font(15)).lineLimit(1)
                                    Text("\(minutesLabel(mix.duration)) · \(ctx.hearts(for: mix).count) moments").font(.caption).foregroundStyle(d.palette.dim)
                                }
                                Spacer()
                                Image(systemName: "line.3.horizontal").foregroundStyle(d.palette.dim)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                Section("Saved in this mix") {
                    ForEach(ctx.sortedHearts) { heart in
                        Button { ctx.seek(heart.timestamp) } label: {
                            HStack {
                                HeartFrame(ctx: ctx, mix: ctx.video, heart: heart, radius: 6).frame(width: 60, height: 36)
                                Text("Track \(Int(heart.timestamp / 300) + 1)").font(d.type.font(14, weight: .medium))
                            }
                        }
                        .buttonStyle(.plain)
                        .swipeActions { Button("Remove", systemImage: "trash", role: .destructive) { ctx.onDeleteBookmark(heart) } }
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .padding(.horizontal, 14)
    }

    private var upNext: [VideoItem] {
        guard let i = ctx.mixes.firstIndex(where: { ctx.isCurrent($0) }) else { return ctx.mixes }
        return Array(ctx.mixes[(i + 1)...]) + Array(ctx.mixes[..<i])
    }
}

// MARK: 19 Film roll (Posh choose video, Polarsteps trim)

private struct FilmRollLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext

    var body: some View {
        VStack(spacing: 12) {
            Text("Choose Mix").font(d.type.font(17))
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(ctx.mixes) { mix in
                            Button { ctx.open(mix) } label: {
                                MixCover(ctx: ctx, mix: mix, radius: 0, live: false).frame(width: 64, height: 46).clipped()
                                    .overlay(Rectangle().strokeBorder(ctx.isCurrent(mix) ? d.palette.accent : .clear, lineWidth: 4))
                            }
                            .buttonStyle(.plain)
                            .id(mix.id)
                            .accessibilityLabel(ctx.name(of: mix))
                        }
                    }
                    .padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(d.palette.accent.opacity(0.5), lineWidth: 2))
                }
                .onAppear { proxy.scrollTo(ctx.video.id, anchor: .center) }
            }
            MusicArtwork(ctx: ctx, shape: .rounded(4), fit: true).frame(maxHeight: .infinity)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    HStack(spacing: 0) {
                        ForEach(0..<9, id: \.self) { i in
                            VideoExperimentFrame(video: ctx.video, timestamp: ctx.duration * (Double(i) + 0.5) / 9, contentMode: .fill).clipped()
                        }
                    }
                    ForEach(ctx.sortedHearts) { heart in
                        Button { ctx.seek(heart.timestamp) } label: {
                            Image(systemName: "heart.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(libHeart(d.palette))
                                .padding(4).background(Circle().fill(.white))
                        }
                        .buttonStyle(.plain)
                        .offset(x: g.size.width * CGFloat(heart.timestamp / max(ctx.duration, 1)) - 11, y: -30)
                    }
                    Rectangle().fill(.white).frame(width: 3, height: 58).offset(x: g.size.width * ctx.progress - 1.5).shadow(radius: 2)
                }
                .contentShape(Rectangle())
                .onTapGesture { location in ctx.seek(fraction: location.x / max(g.size.width, 1)) }
            }
            .frame(height: 50)
            .padding(.top, 20)
            .accessibilityLabel("Mix timeline")
            HStack {
                Button("Previous") { ctx.skipTrack(-1) }
                Spacer()
                Button(action: ctx.onPlayPause) { Image(systemName: ctx.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 32)) }
                    .accessibilityLabel(ctx.isPlaying ? "Pause" : "Play")
                Spacer()
                Button(ctx.isBookmarked ? "Saved ♥" : "Save ♡", action: ctx.onToggleBookmark)
            }
            .font(.headline)
            .buttonStyle(.plain)
            .disabled(!ctx.isReady)
        }
        .padding(.horizontal, 16)
    }
}

// MARK: 20 Channel guide (Tubi Live TV, Google TV guide)

private struct ChannelGuideLayout: View {
    let d: MusicDesign
    let ctx: MusicPlayerContext
    private let cellWidth: CGFloat = 92

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                MusicArtwork(ctx: ctx, shape: .rounded(14), fit: true).aspectRatio(16 / 9, contentMode: .fit)
                Text("● LIVE  CH \(ctx.mixes.firstIndex { ctx.isCurrent($0) }.map { $0 + 1 } ?? 1)")
                    .font(.caption.weight(.black)).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Color.red, in: Capsule()).foregroundStyle(.white).padding(10)
            }
            MiniPlayer(ctx: ctx, d: d, showScrubber: false)
            ScrollView([.vertical, .horizontal], showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(ctx.mixes.enumerated()), id: \.element.id) { index, mix in
                        let hearts = ctx.isCurrent(mix) ? ctx.sortedHearts : ctx.hearts(for: mix)
                        let tracks = max(1, Int((mix.duration / 300).rounded(.up)))
                        HStack(spacing: 4) {
                            Button { ctx.open(mix) } label: {
                                HStack(spacing: 6) {
                                    Text("\(index + 1)").font(.caption.weight(.black)).frame(width: 20)
                                    MixCover(ctx: ctx, mix: mix, radius: 4, live: false).frame(width: 44, height: 30)
                                }
                                .frame(width: 80, height: 46)
                                .background(d.palette.surface, in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Channel \(index + 1), \(ctx.name(of: mix))")
                            ForEach(0..<min(tracks, 40), id: \.self) { t in
                                let saved = hearts.contains { Int($0.timestamp / 300) == t }
                                let live = ctx.isCurrent(mix) && t == ctx.trackIndex
                                Button { ctx.open(mix, at: Double(t) * 300) } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(live ? "NOW" : "Track \(t + 1)").font(.caption.weight(.bold)).lineLimit(1)
                                        if saved { Image(systemName: "heart.fill").font(.caption2).foregroundStyle(libHeart(d.palette)) }
                                    }
                                    .padding(6)
                                    .frame(width: cellWidth, height: 46, alignment: .topLeading)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(live ? d.palette.accent : d.palette.surface.opacity(0.6)))
                                    .foregroundStyle(live ? d.palette.background[0] : d.palette.text)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 12)
    }
}
