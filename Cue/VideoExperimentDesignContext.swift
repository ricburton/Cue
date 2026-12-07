import SwiftUI

/// Navigation designs share the actual media and callbacks of the expanded player.
/// Browsing belongs to each design; committing a position always uses this seek.
struct VideoExperimentDesignContext {
    let video: VideoItem
    let duration: TimeInterval
    let currentTime: TimeInterval
    let bookmarks: [VideoBookmark]
    let isReady: Bool
    let onSeek: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void

    init(video: VideoItem, duration: TimeInterval, currentTime: TimeInterval,
         bookmarks: [VideoBookmark], isReady: Bool = true, onSeek: @escaping (TimeInterval) -> Void,
         onDeleteBookmark: @escaping (VideoBookmark) -> Void) {
        self.video = video
        self.duration = duration
        self.currentTime = currentTime
        self.bookmarks = bookmarks
        self.isReady = isReady
        self.onDeleteBookmark = onDeleteBookmark
        let timeline = VideoExperimentTimeline(duration: duration, sectionDuration: 300)
        self.onSeek = { timestamp in
            guard isReady, timestamp.isFinite, timeline.duration > 0 else { return }
            onSeek(timeline.clampedTimestamp(timestamp))
        }
    }

    var timeline: VideoExperimentTimeline {
        VideoExperimentTimeline(duration: duration, sectionDuration: 300)
    }

    var activeIndex: Int? { timeline.sectionIndex(at: currentTime) }

    func bookmarks(in section: VideoExperimentTimeline.Section) -> [VideoBookmark] {
        bookmarks.filter { timeline.sectionIndex(at: $0.timestamp) == section.id }
    }
}

/// A cancellable, real frame from the currently imported Photos asset.
struct VideoExperimentFrame: View {
    let video: VideoItem
    let timestamp: TimeInterval
    var contentMode: ContentMode = .fit
    @State private var thumbnail: UIImage?

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color(uiColor: .secondarySystemBackground)
                if let image = thumbnail ?? video.thumbnail {
                    Color.black
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                } else {
                    Image(systemName: "video")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(video.imageSource.contentIdentifier)-\(timestamp)") {
            thumbnail = nil
            let cached = await VideoThumbnailCache.shared.getCachedThumbnail(
                for: video.imageSource, at: timestamp
            )
            guard !Task.isCancelled else { return }
            thumbnail = cached
            let image = await VideoExperimentFrameCache.shared.thumbnail(
                for: video.imageSource, at: timestamp
            )
            guard !Task.isCancelled else { return }
            if let image { thumbnail = image }
        }
    }
}

/// Layouts supply their own size. The complete card is one native button, with
/// exact saved moments available through its context and accessibility actions.
struct VideoExperimentThumbnailCard: View {
    let context: VideoExperimentDesignContext
    let section: VideoExperimentTimeline.Section
    var isCurrent: Bool? = nil
    var cornerRadius: CGFloat = 12
    var onSelect: (() -> Void)? = nil

    private var current: Bool { isCurrent ?? (context.activeIndex == section.id) }
    private var favourites: [VideoBookmark] { context.bookmarks(in: section) }

    var body: some View {
        Button {
            if let onSelect { onSelect() } else { context.onSeek(section.start) }
        } label: {
            GeometryReader { geometry in
                VideoExperimentFrame(video: context.video, timestamp: min(section.start + 1, (section.start + section.end) / 2))
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .overlay(alignment: .bottomLeading) {
                        if current {
                            Image(systemName: "play.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.65), radius: 2)
                                .padding(9)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if current {
                            Capsule()
                                .fill(.white)
                                .frame(width: max(0, geometry.size.width - 12) * section.fraction(at: context.currentTime), height: 2)
                                .padding(6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if !favourites.isEmpty {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.pink)
                                .padding(5)
                                .background(.white, in: Circle())
                                .padding(6)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius)
                            .strokeBorder(current ? Color.accentColor : favourites.isEmpty ? .primary.opacity(0.12) : .pink,
                                          lineWidth: current ? 2.5 : favourites.isEmpty ? 0.5 : 1.5)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        }
        .buttonStyle(VideoExperimentCardPressStyle())
        .accessibilityLabel("Video section starting at \(Int(section.start / 60)) minutes")
        .accessibilityValue(current ? "Current section" : favourites.isEmpty ? "" : "Contains favourites")
        .accessibilityIdentifier("experiment.concept.section.\(section.id)")
        .accessibilityActions {
            ForEach(favourites) { bookmark in
                Button("Jump to favourite at \(experimentTimestamp(bookmark.timestamp))") { context.onSeek(bookmark.timestamp) }
                Button("Remove favourite at \(experimentTimestamp(bookmark.timestamp))") { context.onDeleteBookmark(bookmark) }
            }
        }
        .contextMenu {
            ForEach(favourites) { bookmark in
                Button("Play favourite at \(experimentTimestamp(bookmark.timestamp))", systemImage: "heart.fill") { context.onSeek(bookmark.timestamp) }
                Button("Remove favourite at \(experimentTimestamp(bookmark.timestamp))", systemImage: "heart.slash", role: .destructive) { context.onDeleteBookmark(bookmark) }
            }
        }
    }
}

private struct VideoExperimentCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
