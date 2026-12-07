import SwiftUI

/// Five-minute sections read like a contact sheet: left to right, then down.
struct VideoExperimentTileGrid: View {
    let video: VideoItem
    let duration: TimeInterval
    let currentTime: TimeInterval
    let isReady: Bool
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    @State private var followsPlayback = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var timeline: VideoExperimentTimeline {
        VideoExperimentTimeline(duration: duration, sectionDuration: 5 * 60)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                tiles
            }
            .background(Color(uiColor: .systemBackground))
            .contentShape(Rectangle())
            .accessibilityIdentifier("experiment.tiles")
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.always, axes: .vertical)
            .onScrollPhaseChange { _, phase, context in
                if phase == .tracking || phase == .interacting { followsPlayback = false }
                #if DEBUG
                print("Tile surface: phase=\(phase) offset=\(context.geometry.contentOffset.y) content=\(context.geometry.contentSize.height) viewport=\(context.geometry.containerSize.height)")
                #endif
            }
            .onChange(of: timeline.sectionIndex(at: currentTime)) { _, index in
                if followsPlayback, let index {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
            }
            .onAppear {
                if let index = timeline.sectionIndex(at: currentTime) { proxy.scrollTo(index, anchor: .center) }
            }
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 120), spacing: 9)], spacing: 9) {
            ForEach(timeline.sections) { section in
                VideoExperimentImageTile(
                    video: video,
                    section: section,
                    currentTime: currentTime,
                    isReady: isReady,
                    isCurrent: timeline.sectionIndex(at: currentTime) == section.id,
                    bookmarks: bookmarks.filter { timeline.sectionIndex(at: $0.timestamp) == section.id },
                    onSeek: { timestamp in
                        // Seeking a visible card must not move it under the finger.
                        followsPlayback = false
                        onSeek(timestamp)
                    },
                    onDeleteBookmark: onDeleteBookmark
                )
                .id(section.id)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
    }
}

private struct VideoExperimentImageTile: View {
    let video: VideoItem
    let section: VideoExperimentTimeline.Section
    let currentTime: TimeInterval
    let isReady: Bool
    let isCurrent: Bool
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void
    @State private var thumbnail: UIImage?
    @ObservedObject private var transfers = CatalogMediaTransfer.shared
    @ObservedObject private var localVideos = CatalogLocalVideos.shared

    private var frameRequestIdentity: String {
        let local = video.catalogItem.map { transfers.localURL(for: $0) != nil } ?? true
        return "\(video.imageSource.contentIdentifier)|\(section.start)|\(isReady)|\(local)"
    }

    var body: some View {
        Button { onSeek(section.start) } label: {
            GeometryReader { geometry in
                ZStack {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(Color(uiColor: .secondarySystemBackground))
                    if let thumbnail = thumbnail ?? video.thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    } else if let item = video.catalogItem {
                        CatalogArtworkView(item: item, refresh: 0)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    } else {
                        Image(systemName: "video")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(alignment: .bottomLeading) {
                    if isCurrent {
                        VStack(alignment: .leading, spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.7), radius: 2)
                                .padding(.leading, 7)
                            Rectangle()
                                .fill(.white)
                                .frame(width: geometry.size.width * section.fraction(at: currentTime), height: 3)
                        }
                        .padding(.bottom, 4)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !bookmarks.isEmpty {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.pink)
                            .padding(5)
                            .background(.white, in: Circle())
                            .padding(5)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(isCurrent ? Color.accentColor : bookmarks.isEmpty ? Color.primary.opacity(0.12) : .pink,
                                      lineWidth: isCurrent ? 3 : bookmarks.isEmpty ? 0.5 : 1.5)
                }
            }
            .aspectRatio(1.4, contentMode: .fit)
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Video section starting at \(Int(section.start / 60)) minutes")
        .accessibilityValue(isCurrent ? "Current section" : bookmarks.isEmpty ? "" : "Contains favourites")
        .accessibilityIdentifier("experiment.tile.\(section.id)")
        .accessibilityActions {
            ForEach(bookmarks) { bookmark in
                Button("Jump to favourite") { onSeek(bookmark.timestamp) }
                Button("Remove favourite") { onDeleteBookmark(bookmark) }
            }
        }
        .contextMenu {
            ForEach(bookmarks) { bookmark in
                Button("Play favourite", systemImage: "heart.fill") { onSeek(bookmark.timestamp) }
                Button("Remove favourite", systemImage: "heart.slash", role: .destructive) { onDeleteBookmark(bookmark) }
            }
        }
        .task(id: frameRequestIdentity) {
            guard isReady else { return }
            let timestamp = min(section.start + 1, (section.start + section.end) / 2)
            // A transient missing range must not leave a tile blank permanently.
            // The shared decoder limits concurrency and cancels off-screen work.
            for attempt in 0..<3 {
                guard !Task.isCancelled else { return }
                if let image = await VideoExperimentFrameCache.shared.thumbnail(for: video.imageSource, at: timestamp) {
                    guard !Task.isCancelled else { return }
                    thumbnail = image
                    return
                }
                if attempt < 2 { try? await Task.sleep(for: .milliseconds(500 * (attempt + 1))) }
            }
        }
    }
}
