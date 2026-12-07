import SwiftUI
import AVKit

/// Source-backed viewer families, rendered around the experiment's existing player.
/// 7f5d0f2: original black viewer; 00720cf: blurred/inset viewer;
/// 79c2b71: glass detail sheet; f16476a: inline expanded glass;
/// 68bf745: bookmark glass; 7a101c8: 70/30 landscape sidebar;
/// 386ddc5: skips above transport; 6b038a1/d5f1864: full-screen/timed;
/// 811a72a: same full-screen viewer with interval time labels removed.
///
/// Presentation adaptation: the historical modal sheet/expanded overlay is inline
/// below the persistent design switcher, so changing design never recreates media.
/// Its entry motion and video drag-to-dismiss remain recognizable. Drag dismissal
/// belongs to the video area so it does not intercept timeline gestures. The
/// landscape sidebar scrolls when the experiment's persistent chrome reduces room.
struct VideoExperimentHistoricalView: View {
    let style: VideoExperimentStyle
    let video: VideoItem
    let player: AVPlayer?
    let duration: TimeInterval
    let currentTime: TimeInterval
    let isPlaying: Bool
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onPlayPause: () -> Void
    let onToggleBookmark: () -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    let onChooseMix: () -> Void

    @State private var hasAppeared = false
    @State private var dismissProgress: CGFloat = 0
    @State private var bookmarkScrollOffset: CGFloat = 0
    @State private var isScrollingBookmarks = false

    private var safeDuration: TimeInterval {
        duration.isFinite && duration > 0 ? duration : max(0, video.duration.isFinite ? video.duration : 0)
    }

    private var position: TimeInterval {
        min(max(currentTime.isFinite ? currentTime : 0, 0), safeDuration)
    }

    private var assetIdentifier: String { video.assetIdentifier ?? video.id }
    private var isEarly: Bool { style == .original || style == .blurred }
    private var hasConventionalSlider: Bool {
        isEarly || style == .glassSheet || style == .expandedGlass
    }
    private var isSidebar: Bool { style == .sidebarGlass || style == .sidebarTransport }
    private var isFullscreen: Bool { style == .fullscreenTimed || style == .fullscreenClean }
    private var previousBookmark: VideoBookmark? {
        bookmarks.filter { $0.timestamp < position - 0.5 }.max { $0.timestamp < $1.timestamp }
    }
    private var nextBookmark: VideoBookmark? {
        bookmarks.filter { $0.timestamp > position + 0.5 }.min { $0.timestamp < $1.timestamp }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                background
                if geometry.size.width > geometry.size.height && isFullscreen {
                    fullscreenLandscape
                } else if geometry.size.width > geometry.size.height && isSidebar {
                    sidebarLandscape(size: geometry.size)
                } else {
                    portrait(size: geometry.size)
                }
            }
            .foregroundStyle(.white)
            .preferredColorScheme(.dark)
            .opacity(1 - dismissProgress)
            .offset(y: style == .glassSheet && !hasAppeared ? geometry.size.height : 0)
            .scaleEffect(style == .expandedGlass && !hasAppeared ? 0.96 : 1)
            .opacity(style == .expandedGlass && !hasAppeared ? 0 : 1)
            .clipped()
        }
        .onAppear { withAnimation(.easeOut(duration: 0.3)) { hasAppeared = true } }
        .onChange(of: style) { _, _ in dismissProgress = 0 }
        .accessibilityIdentifier("experiment.history.\(style.rawValue)")
    }

    @ViewBuilder
    private var background: some View {
        if style != .original, let player {
            BlurredBackgroundVideoView(player: player)
                .allowsHitTesting(false)
        } else {
            Color.black
        }
    }

    private func portrait(size: CGSize) -> some View {
        VStack(spacing: 0) {
            videoSurface
                .padding(style == .blurred || style == .glassSheet || style == .expandedGlass ? 12 : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if style == .original {
                        Button("Done", action: onChooseMix)
                            .padding(16)
                    }
                }

            if hasConventionalSlider {
                HistoricalNotchedSlider(duration: safeDuration, currentTime: position, onSeek: seek)
                    .frame(height: 44)
                    .padding(.horizontal, 20)
                    .padding(.bottom, isEarly ? 0 : 12)
            } else {
                bookmarkNavigation.padding(.bottom, 12)
                bookmarkTimelines
            }

            if isEarly {
                originalTransport.padding(.vertical, 20)
            } else if style == .sidebarTransport {
                legacyTwoWayTransport
                    .padding(.top, 20)
                    .padding(.bottom, size.height * 0.10)
            } else if isFullscreen {
                AudioPlayerControls(
                    isPlaying: isPlaying,
                    onPlayPause: onPlayPause,
                    onSkipBackward: { skip(minutes: -$0) },
                    onSkipForward: { skip(minutes: $0) }
                )
                .padding(.top, 20)
                .padding(.bottom, size.height * 0.10)
            } else {
                glassTransport
                    .padding(.top, 20)
                    .padding(.bottom, size.height * 0.10)
            }
        }
    }

    private func sidebarLandscape(size: CGSize) -> some View {
        HStack(spacing: 0) {
            videoSurface
                .padding(.top, 8)
                .frame(width: size.width * 0.70)
            ScrollView(.vertical) {
                VStack(spacing: 0) {
                    bookmarkNavigation.padding(.top, 20).padding(.bottom, 12)
                    bookmarkTimelines
                    if style == .sidebarTransport {
                        // 386ddc5 keeps 52pt skip tiles above the 60pt play button.
                        // Allow horizontal overflow to remain reachable on narrow sidebars.
                        ScrollView(.horizontal, showsIndicators: false) {
                            legacyTwoWayTransport.frame(minWidth: 342)
                        }
                        .padding(.top, 12)
                    } else {
                        sidebarGlassTransport.padding(.top, 12)
                    }
                }
                .padding(.bottom, 20)
            }
            .frame(width: size.width * 0.30)
        }
    }

    private var fullscreenLandscape: some View {
        ZStack(alignment: .bottom) {
            videoSurface
            HStack(spacing: 40) {
                Button { skip(minutes: -1) } label: {
                    Image(systemName: "gobackward.60").font(.system(size: 24, weight: .medium))
                }
                .accessibilityLabel("Back one minute")
                Button(action: onPlayPause) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 32, weight: .medium))
                }
                .accessibilityLabel(isPlaying ? "Pause" : "Play")
                Button { skip(minutes: 1) } label: {
                    Image(systemName: "goforward.60").font(.system(size: 24, weight: .medium))
                }
                .accessibilityLabel("Forward one minute")
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 16)
            .background(.ultraThinMaterial.opacity(0.8), in: Capsule())
            .padding(.bottom, 20)
        }
    }

    private var videoSurface: some View {
        ZStack {
            if let player {
                CustomVideoPlayerView(player: player)
            } else {
                Color.black
                ProgressView().tint(.white)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 50)
                .onChanged { value in
                    guard style == .expandedGlass,
                          value.translation.height > abs(value.translation.width) else { return }
                    dismissProgress = min(1, value.translation.height / 200)
                }
                .onEnded { value in
                    if style != .original,
                       value.translation.height > 100,
                       value.translation.height > abs(value.translation.width) {
                        onChooseMix()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dismissProgress = 0 }
                    }
                }
        )
        .accessibilityIdentifier("experiment.history.video")
    }

    private var originalTransport: some View {
        HStack(spacing: 20) {
            Button(action: onPlayPause) {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 44))
            }
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            ForEach([15, 30], id: \.self) { minutes in
                Button { skip(minutes: minutes) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "forward.fill")
                        Text("\(minutes)m")
                    }
                    .font(.headline)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                }
                .accessibilityLabel("Forward \(minutes) minutes")
            }
        }
    }

    /// 79c2b71/f16476a/68bf745/7a101c8 all use these four 64pt glass tiles.
    private var glassTransport: some View {
        HStack(spacing: 20) {
            Button(action: onPlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 32, weight: .semibold))
                    .frame(width: 64, height: 64)
                    .background(historicalGlass(radius: 16))
            }
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            ForEach([1, 15, 30], id: \.self) { minutes in
                Button { skip(minutes: minutes) } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "forward.fill").font(.system(size: 16, weight: .semibold))
                        Text("\(minutes)m").font(.system(size: 14, weight: .medium))
                    }
                    .frame(width: 64, height: 64)
                    .background(historicalGlass(radius: 16))
                }
                .accessibilityLabel("Forward \(minutes) minutes")
            }
        }
        .buttonStyle(.plain)
    }

    private var sidebarGlassTransport: some View {
        VStack(spacing: 12) {
            Button(action: onPlayPause) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .frame(width: 56, height: 56)
                    .background(historicalGlass(radius: 14))
            }
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
            VStack(spacing: 8) {
                ForEach([1, 15, 30], id: \.self) { minutes in
                    Button { skip(minutes: minutes) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.fill")
                            Text("\(minutes)m")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 56, height: 44)
                        .background(historicalGlass(radius: 12))
                    }
                    .accessibilityLabel("Forward \(minutes) minutes")
                }
            }
        }
    }

    private var legacyTwoWayTransport: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach([-15, -5, -1, 1, 5, 15], id: \.self) { minutes in
                    LiquidGlassButton(
                        action: { skip(minutes: minutes) },
                        icon: minutes < 0 ? "chevron.backward" : "chevron.forward",
                        text: "\(abs(minutes))",
                        size: 52,
                        cornerRadius: 14
                    )
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("\(minutes < 0 ? "Back" : "Forward") \(abs(minutes)) minutes")
                }
            }
            .padding(.horizontal, 12)
            LiquidGlassButton(
                action: onPlayPause,
                icon: isPlaying ? "pause.fill" : "play.fill",
                size: 60,
                cornerRadius: 16,
                isPrimary: true,
                isFullWidth: true
            )
            .padding(.horizontal, 12)
            .accessibilityLabel(isPlaying ? "Pause" : "Play")
        }
    }

    private func historicalGlass(radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.1)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
    }

    private var bookmarkNavigation: some View {
        BookmarkControls(
            videoIdentifier: assetIdentifier,
            currentTime: position,
            isBookmarked: bookmarks.contains { abs($0.timestamp - round(position)) < 1 },
            hasNextBookmark: nextBookmark != nil,
            hasPreviousBookmark: previousBookmark != nil,
            onToggleBookmark: onToggleBookmark,
            onPreviousBookmark: { if let bookmark = previousBookmark { seek(bookmark.timestamp) } },
            onNextBookmark: { if let bookmark = nextBookmark { seek(bookmark.timestamp) } }
        )
    }

    private var bookmarkTimelines: some View {
        VStack(spacing: 8) {
            BookmarkScrubberView(
                imageSource: video.imageSource,
                duration: safeDuration,
                currentTime: Binding(get: { position }, set: seek),
                bookmarks: bookmarks,
                scrollOffset: $bookmarkScrollOffset,
                isUserScrolling: $isScrollingBookmarks,
                onThumbnailTap: seek,
                onDeleteBookmark: onDeleteBookmark
            )
            .padding(.horizontal, 12)

            if safeDuration >= 900 {
                HistoricalIntervalStrip(
                    imageSource: video.imageSource,
                    duration: safeDuration,
                    currentTime: position,
                    showsTimes: style != .fullscreenClean,
                    onSeek: seek
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    private func seek(_ time: TimeInterval) {
        guard time.isFinite else { return }
        onSeek(min(max(time, 0), safeDuration))
    }

    private func skip(minutes: Int) { seek(position + Double(minutes) * 60) }
}

/// Exact conventional-slider vocabulary from 7f5d0f2 through f16476a.
private struct HistoricalNotchedSlider: View {
    let duration: TimeInterval
    let currentTime: TimeInterval
    let onSeek: (TimeInterval) -> Void
    @State private var scrubPosition: TimeInterval?

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width)
            let progress = duration > 0 ? min(max((scrubPosition ?? currentTime) / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.3)).frame(height: 8)
                RoundedRectangle(cornerRadius: 4).fill(.white).frame(width: width * progress, height: 8)
                ForEach(0..<max(0, Int(min(duration / 900, 10_000))), id: \.self) { index in
                    Rectangle().fill(.white.opacity(0.35)).frame(width: 2, height: 8)
                        .offset(x: width * Double(index + 1) * 900 / max(duration, 1) - 1)
                }
                Circle().fill(.white).frame(width: 32, height: 32)
                    .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 2)
                    .offset(x: width * progress - 16)
            }
            .frame(height: 44)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in scrubPosition = min(max(value.location.x / width, 0), 1) * duration }
                    .onEnded { value in
                        onSeek(min(max(value.location.x / width, 0), 1) * duration)
                        scrubPosition = nil
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Playback position")
            .accessibilityValue(experimentTimestamp(scrubPosition ?? currentTime))
            .accessibilityAdjustableAction { direction in
                onSeek(min(max(currentTime + (direction == .increment ? 15 : -15), 0), duration))
            }
        }
    }
}

/// The 60×45 strip from 68bf745; 811a72a removes only its 9pt time text.
private struct HistoricalIntervalStrip: View {
    let imageSource: VideoImageSource
    let duration: TimeInterval
    let currentTime: TimeInterval
    let showsTimes: Bool
    let onSeek: (TimeInterval) -> Void

    private var timestamps: [TimeInterval] {
        [1] + (1...max(1, Int(min(duration / 900, 10_000)))).map { Double($0) * 900 }.filter { $0 <= duration }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 6) {
                ForEach(timestamps, id: \.self) { timestamp in
                    HistoricalIntervalCell(
                        imageSource: imageSource,
                        timestamp: timestamp,
                        isCurrent: currentTime >= timestamp && currentTime < min(timestamp == 1 ? 900 : timestamp + 900, duration + 1),
                        showsTime: showsTimes,
                        onTap: { onSeek(timestamp) }
                    )
                }
            }
            .padding(.horizontal, 9)
            .padding(.top, 6)
        }
        .frame(height: 73)
        .background(.ultraThinMaterial.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct HistoricalIntervalCell: View {
    let imageSource: VideoImageSource
    let timestamp: TimeInterval
    let isCurrent: Bool
    let showsTime: Bool
    let onTap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(.gray.opacity(0.3))
                    if let image {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        ProgressView().tint(.white).scaleEffect(0.5)
                    }
                }
                .frame(width: 60, height: 45)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay {
                    if isCurrent { RoundedRectangle(cornerRadius: 6).stroke(.white, lineWidth: 1.5) }
                }
                if showsTime {
                    Text(label).font(.system(size: 9)).foregroundStyle(.white.opacity(0.75))
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Jump to \(experimentTimestamp(timestamp))")
        .task(id: "\(imageSource.contentIdentifier)-\(timestamp)") {
            image = nil
            let nextImage = await VideoThumbnailCache.shared.thumbnail(for: imageSource, at: timestamp)
            guard !Task.isCancelled else { return }
            image = nextImage
        }
    }

    private var label: String {
        let minutes = Int(timestamp) / 60
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h\(minutes % 60)m"
    }
}
