import SwiftUI
import AVKit

/// Uses the same imported Photos library as Videos, and the existing player lifecycle.
struct VideoExperimentTab: View {
    @ObservedObject var viewModel: VideoPlayerViewModel
    @State private var selectedVideo: VideoItem?
    @State private var isDismissing = false
    @State private var showVideoPicker = false
    @State private var style: VideoExperimentStyle = .musicExplorer
    @Namespace private var playerNamespace

    var body: some View {
        Group {
            if let video = selectedVideo {
                VideoPlayerExpandedView(
                    video: video,
                    allVideos: viewModel.videos,
                    namespace: playerNamespace,
                    isDismissing: $isDismissing,
                    onDismiss: { selectedVideo = nil },
                    onVideoEnd: { finished in
                        guard let index = viewModel.videos.firstIndex(where: { $0.id == finished.id }),
                              !viewModel.videos.isEmpty else { return }
                        // Auto-advance starts at zero, including a library with just one mix.
                        PlaybackStateManager.shared.clearState()
                        selectedVideo = viewModel.videos[(index + 1) % viewModel.videos.count]
                    },
                    isExperiment: true,
                    experimentStyle: $style,
                    onSelectVideo: { next in selectedVideo = next }
                )
                .id(video.id)
            } else {
                NavigationStack {
                    Group {
                        if viewModel.isLoading && viewModel.videos.isEmpty {
                            ProgressView("Loading mixes…")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if viewModel.videos.isEmpty {
                            ContentUnavailableView {
                                Label("Choose a video mix", systemImage: "video")
                            } description: {
                                Text("Explore your mixes as image tiles, with hearts for your favourite moments.")
                            } actions: {
                                Button("Choose videos") { showVideoPicker = true }
                                    .buttonStyle(.borderedProminent)
                            }
                        } else {
                            List {
                                Section {
                                    ForEach(viewModel.videos) { video in
                                        Button {
                                            selectedVideo = video
                                        } label: {
                                            HStack(spacing: 14) {
                                                ZStack {
                                                    RoundedRectangle(cornerRadius: 8)
                                                        .fill(.quaternary)
                                                    if let thumbnail = video.thumbnail {
                                                        Image(uiImage: thumbnail)
                                                            .resizable()
                                                            .scaledToFill()
                                                    } else {
                                                        Image(systemName: "video")
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }
                                                .frame(width: 76, height: 52)
                                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                                VStack(alignment: .leading, spacing: 5) {
                                                    Text(video.name)
                                                        .font(.body.weight(.medium))
                                                        .lineLimit(2)
                                                    if !style.usesCompactChrome {
                                                        Text(experimentTimestamp(video.duration))
                                                            .font(.caption.monospacedDigit())
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }
                                                Spacer(minLength: 0)
                                                LocalMediaBadge(video: video)
                                                Image(systemName: "play.fill")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .padding(.vertical, 5)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityIdentifier("experiment.mix.\(video.id)")
                                    }
                                } header: {
                                    Text("Your mixes")
                                } footer: {
                                    Text("Choose a mix, then compare viewer designs using the switcher above.")
                                }
                            }
                        }
                    }
                    .navigationTitle("Mixes")
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaInset(edge: .top) {
                        VideoExperimentStyleSwitcher(style: $style)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.horizontal, 16)
                    }
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Choose videos", systemImage: "plus") { showVideoPicker = true }
                        }
                    }
                    .sheet(isPresented: $showVideoPicker) {
                        CustomVideoPickerView(selectedVideos: $viewModel.videos)
                    }
                }
            }
        }
        .statusBar(hidden: true)
        #if DEBUG && targetEnvironment(simulator)
        // Simulator review: CUE_EXPERIMENT_STYLE=<rawValue> opens the first mix
        // (or CUE_EXPERIMENT_MIX=<index>) directly in that design.
        .onChange(of: viewModel.videos.count, initial: true) { _, count in
            let environment = ProcessInfo.processInfo.environment
            guard selectedVideo == nil, count > 0,
                  let raw = environment["CUE_EXPERIMENT_STYLE"],
                  let requested = VideoExperimentStyle(rawValue: raw) else { return }
            style = requested
            let index = Int(environment["CUE_EXPERIMENT_MIX"] ?? "") ?? 0
            selectedVideo = viewModel.videos[min(max(index, 0), count - 1)]
        }
        #endif
    }
}

struct VideoExperimentPlayerLayout: View {
    @Binding var style: VideoExperimentStyle
    let video: VideoItem
    let player: AVPlayer?
    let duration: TimeInterval
    let currentTime: TimeInterval
    let isPlaying: Bool
    let isLoading: Bool
    let loadingError: String?
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onPlayPause: () -> Void
    let onToggleBookmark: () -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    let onRetry: () -> Void
    let onChooseMix: () -> Void
    var library: [VideoItem] = []
    var onSelectVideo: (VideoItem) -> Void = { _ in }

    private var timeline: VideoExperimentTimeline {
        VideoExperimentTimeline(duration: duration > 0 ? duration : video.duration)
    }

    private var hasBookmark: Bool {
        bookmarks.contains { abs($0.timestamp - round(currentTime)) < 1 }
    }

    private var designContext: VideoExperimentDesignContext {
        VideoExperimentDesignContext(video: video, duration: timeline.duration,
                                     currentTime: currentTime, bookmarks: bookmarks,
                                     isReady: player != nil && !isLoading && loadingError == nil,
                                     onSeek: onSeek, onDeleteBookmark: onDeleteBookmark)
    }

    var body: some View {
        if style == .musicExplorer {
            MusicExplorerView(
                style: $style,
                ctx: MusicPlayerContext(
                    video: video, player: player, duration: timeline.duration, currentTime: currentTime,
                    isPlaying: isPlaying, isReady: designContext.isReady, bookmarks: bookmarks,
                    isBookmarked: hasBookmark, onSeek: onSeek, onPlayPause: onPlayPause,
                    onToggleBookmark: onToggleBookmark, onDeleteBookmark: onDeleteBookmark,
                    library: library, onSelectVideo: onSelectVideo
                ),
                isLoading: isLoading,
                loadingError: loadingError,
                onRetry: onRetry,
                onChooseMix: onChooseMix
            )
        } else {
            standardLayout
        }
    }

    private var standardLayout: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if !style.usesCompactChrome {
                    VideoExperimentStyleSwitcher(style: $style)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 16)
                }
                if !style.usesPinnedPlayer {
                    VideoExperimentHistoricalView(
                        style: style,
                        video: video,
                        player: player,
                        duration: timeline.duration,
                        currentTime: currentTime,
                        isPlaying: isPlaying,
                        bookmarks: bookmarks,
                        onSeek: onSeek,
                        onPlayPause: onPlayPause,
                        onToggleBookmark: onToggleBookmark,
                        onDeleteBookmark: onDeleteBookmark,
                        onChooseMix: onChooseMix
                    )
                    .id(style)
                    .overlay {
                        if let loadingError {
                            VStack(spacing: 12) {
                                Text(loadingError)
                                Button("Retry", action: onRetry)
                            }
                            .padding()
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                } else {
                ZStack {
                    Color.black
                    if let player, loadingError == nil {
                        CustomVideoPlayerView(player: player)
                            .overlay {
                                if isLoading {
                                    ProgressView("Loading video…")
                                        .tint(.white)
                                        .foregroundStyle(.white)
                                }
                            }
                    } else if let loadingError {
                        VStack(spacing: 10) {
                            Text(loadingError)
                                .font(.callout)
                                .multilineTextAlignment(.center)
                            Button("Retry", action: onRetry)
                                .buttonStyle(.bordered)
                        }
                        .foregroundStyle(.white)
                        .padding()
                    } else {
                        ProgressView("Loading video…")
                            .tint(.white)
                            .foregroundStyle(.white)
                    }
                }
                .frame(height: geometry.size.height * 0.34)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 12)
                .accessibilityIdentifier("experiment.video")

                HStack(spacing: 8) {
                    Button("Mixes", systemImage: "chevron.left", action: onChooseMix)
                        .labelStyle(.iconOnly)
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("Choose another mix")
                    if style.usesCompactChrome {
                        Spacer()
                        VideoExperimentStyleSwitcher(style: $style, compact: true)
                    } else {
                        Text(video.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button(action: onToggleBookmark) {
                        Image(systemName: hasBookmark ? "heart.fill" : "heart")
                            .foregroundStyle(hasBookmark ? .pink : .primary)
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(hasBookmark ? "Remove bookmark" : "Bookmark this moment")
                    .accessibilityIdentifier("experiment.bookmark")
                    .disabled(player == nil || isLoading || loadingError != nil)
                    Button(action: onPlayPause) {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(isPlaying ? "Pause" : "Play")
                    .accessibilityIdentifier("experiment.playPause")
                    .disabled(player == nil || isLoading || loadingError != nil)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)

                if style == .tiles {
                    VideoExperimentTileGrid(
                        video: video,
                        duration: timeline.duration,
                        currentTime: currentTime,
                        isReady: designContext.isReady,
                        bookmarks: bookmarks,
                        onSeek: onSeek,
                        onDeleteBookmark: onDeleteBookmark
                    )
                    .disabled(player == nil || isLoading || loadingError != nil)
                } else if style == .tiles2 {
                    VideoExperimentRollingTilesView(context: designContext)
                        .disabled(!designContext.isReady)
                        .allowsHitTesting(designContext.isReady)
                } else if VideoExperimentStyle.navigationDesigns.contains(style) {
                    newDesign
                        .id(style)
                        .disabled(player == nil || isLoading || loadingError != nil)
                        .allowsHitTesting(player != nil && !isLoading && loadingError == nil)
                } else {
                    VideoExperimentScrubber(
                    video: video,
                    timeline: timeline,
                    currentTime: currentTime,
                    bookmarks: bookmarks,
                    onSeek: onSeek,
                    onDeleteBookmark: onDeleteBookmark
                )
                .disabled(player == nil || isLoading || loadingError != nil)
                }
                }
            }
            .padding(.top, 4)
        }
        .background(Color(uiColor: .systemBackground))
    }

    @ViewBuilder private var newDesign: some View {
        switch style {
        case .ribbon: VideoExperimentRibbonView(context: designContext)
        case .focus: VideoExperimentFocusView(context: designContext)
        case .stack: VideoExperimentStackView(context: designContext)
        case .atlas: VideoExperimentAtlasView(context: designContext)
        case .orbit: VideoExperimentOrbitView(context: designContext)
        case .peek: VideoExperimentPeekView(context: designContext)
        case .filmstrip: VideoExperimentFilmstripView(context: designContext)
        case .glassRemote: VideoExperimentGlassRemoteView(context: designContext)
        case .chapters: VideoExperimentChaptersView(context: designContext)
        case .moments: VideoExperimentMomentsView(context: designContext)
        default: EmptyView()
        }
    }
}

private struct VideoExperimentScrubber: View {
    let video: VideoItem
    let timeline: VideoExperimentTimeline
    let currentTime: TimeInterval
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    @State private var followsPlayback = true

    private var activeSection: Int? { timeline.sectionIndex(at: currentTime) }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 4) {
                HStack {
                    Text("6-minute sections")
                        .font(.caption.weight(.medium))
                    Spacer()
                    Text("\(experimentTimestamp(currentTime)) / \(experimentTimestamp(timeline.duration))")
                        .font(.caption.monospacedDigit())
                        .accessibilityIdentifier("experiment.position")
                    Button {
                        followsPlayback = true
                        if let activeSection { proxy.scrollTo(activeSection, anchor: .center) }
                    } label: {
                        Image(systemName: "location.fill")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Show playing section")
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 16)
                .padding(.trailing, 4)

                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(timeline.sections) { section in
                            VideoExperimentSectionRow(
                                video: video,
                                section: section,
                                currentTime: currentTime,
                                isCurrent: activeSection == section.id,
                                bookmarks: bookmarks.filter { timeline.sectionIndex(at: $0.timestamp) == section.id },
                                onSeek: { timestamp in
                                    followsPlayback = true
                                    onSeek(timestamp)
                                },
                                onDeleteBookmark: onDeleteBookmark
                            )
                            .id(section.id)
                        }
                        HStack {
                            Text("End · \(experimentTimestamp(timeline.duration))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.top, 5)
                        .padding(.bottom, 16)
                    }
                    .padding(.horizontal, 16)
                }
                .accessibilityIdentifier("experiment.sections")
                .scrollBounceBehavior(.basedOnSize)
                .onScrollPhaseChange { _, phase in
                    // Browsing the mix should never be pulled back by playback ticks.
                    if phase == .interacting { followsPlayback = false }
                }
                .onAppear {
                    if let activeSection { proxy.scrollTo(activeSection, anchor: .center) }
                }
                .onChange(of: activeSection) { _, section in
                    if followsPlayback, let section { proxy.scrollTo(section, anchor: .center) }
                }
            }
        }
    }
}

private struct VideoExperimentSectionRow: View {
    let video: VideoItem
    let section: VideoExperimentTimeline.Section
    let currentTime: TimeInterval
    let isCurrent: Bool
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 10) {
            Text(experimentTimestamp(section.start))
                .font(.caption2.monospacedDigit().weight(isCurrent ? .bold : .regular))
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .frame(width: 52, alignment: .trailing)

            GeometryReader { geometry in
                let inset: CGFloat = 12
                let trackWidth = max(1, geometry.size.width - inset * 2)
                let progress = section.fraction(at: currentTime)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(uiColor: .secondarySystemBackground))
                    if let image = thumbnail ?? video.thumbnail {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: 36)
                            .clipped()
                            .opacity(0.35)
                    }
                    Rectangle()
                        .fill(Color.primary.opacity(isCurrent ? 0.2 : 0.08))
                        .frame(width: progress <= 0 ? 0 : progress >= 1 ? geometry.size.width : inset + trackWidth * progress)
                    if isCurrent {
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: 3, height: 24)
                            .offset(x: inset + trackWidth * section.fraction(at: currentTime) - 1.5)
                    }
                }
                .frame(height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.primary.opacity(isCurrent ? 0.8 : 0.1), lineWidth: isCurrent ? 1.5 : 0.5)
                }
                .frame(height: 44)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    // Resolve the closest marker so neighbouring hearts cannot steal taps.
                    let closest = bookmarks.min {
                        abs(inset + trackWidth * section.fraction(at: $0.timestamp) - location.x)
                            < abs(inset + trackWidth * section.fraction(at: $1.timestamp) - location.x)
                    }
                    if let closest,
                       abs(inset + trackWidth * section.fraction(at: closest.timestamp) - location.x) <= 12 {
                        onSeek(closest.timestamp)
                    } else {
                        onSeek(section.timestamp(atFraction: (location.x - inset) / trackWidth))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Section \(section.id + 1), \(experimentTimestamp(section.start)) to \(experimentTimestamp(section.end))")
                .accessibilityValue(isCurrent ? "Playing at \(experimentTimestamp(currentTime))" : "\(bookmarks.count) bookmarks")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onSeek(section.start) }
                .accessibilityActions {
                    ForEach(bookmarks) { bookmark in
                        Button("Jump to bookmark at \(experimentTimestamp(bookmark.timestamp))") { onSeek(bookmark.timestamp) }
                        Button("Remove bookmark at \(experimentTimestamp(bookmark.timestamp))") { onDeleteBookmark(bookmark) }
                    }
                }
                .accessibilityAdjustableAction { direction in
                    let position = min(max(currentTime, section.start), section.end)
                    switch direction {
                    case .increment: onSeek(min(section.end, position + 15))
                    case .decrement: onSeek(max(section.start, position - 15))
                    @unknown default: break
                    }
                }
                .accessibilityIdentifier("experiment.section.\(section.id)")
                .contextMenu {
                    ForEach(bookmarks) { bookmark in
                        Button("Jump to \(experimentTimestamp(bookmark.timestamp))", systemImage: "heart.fill") { onSeek(bookmark.timestamp) }
                        Button("Remove \(experimentTimestamp(bookmark.timestamp)) bookmark", systemImage: "heart.slash", role: .destructive) { onDeleteBookmark(bookmark) }
                    }
                }

                ForEach(bookmarks) { bookmark in
                    Image(systemName: "heart.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.pink)
                        .padding(3)
                        .background(Color(uiColor: .systemBackground).opacity(0.9), in: Circle())
                        .position(x: inset + trackWidth * section.fraction(at: bookmark.timestamp), y: 22)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(height: 44)
        }
        .task(id: "\(video.imageSource.contentIdentifier)-\(section.id)") {
            thumbnail = nil
            let image = await VideoThumbnailCache.shared.thumbnail(
                for: video.imageSource,
                at: min(section.start + 1, section.end / 2 + section.start / 2)
            )
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
    }
}

func experimentTimestamp(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite, seconds > 0, seconds < Double(Int.max) else { return "0:00" }
    let total = Int(seconds)
    if total >= 3600 {
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
    return String(format: "%d:%02d", total / 60, total % 60)
}
