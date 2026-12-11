//
//  BookmarkScrubberView.swift
//  Cue
//
//  Bookmark-only scrubber that shows bookmark thumbnails
//

import SwiftUI
import AVFoundation

struct BookmarkScrubberView: View {
    let assetIdentifier: String
    let duration: TimeInterval
    @Binding var currentTime: TimeInterval
    let bookmarks: [VideoBookmark]
    @Binding var scrollOffset: CGFloat
    @Binding var isUserScrolling: Bool
    let onThumbnailTap: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void

    @State private var bookmarkThumbnails: [UUID: UIImage] = [:]
    @State private var longPressedBookmarkId: UUID?
    @State private var scrollViewProxy: ScrollViewProxy?
    @State private var previousBookmarkCount = 0

    private let thumbnailWidth: CGFloat = 120
    private let thumbnailHeight: CGFloat = 90
    private let thumbnailSpacing: CGFloat = 12

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: thumbnailSpacing) {
                    ForEach(Array(bookmarks.enumerated()), id: \.element.id) { index, bookmark in
                        BookmarkThumbnailView(
                            timestamp: bookmark.timestamp,
                            image: bookmarkThumbnails[bookmark.id],
                            width: thumbnailWidth,
                            height: thumbnailHeight,
                            bookmarkId: bookmark.id,
                            isLongPressed: longPressedBookmarkId == bookmark.id,
                            onTap: {
                                if longPressedBookmarkId == bookmark.id {
                                    withAnimation {
                                        longPressedBookmarkId = nil
                                    }
                                } else {
                                    onThumbnailTap(bookmark.timestamp)
                                }
                            },
                            onLongPress: {
                                withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                    longPressedBookmarkId = bookmark.id
                                }
                            },
                            onDelete: {
                                withAnimation {
                                    longPressedBookmarkId = nil
                                }
                                onDeleteBookmark(bookmark)
                            }
                        )
                        .id(index)
                        .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .background(
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: ScrollOffsetPreferenceKey.self,
                            value: geometry.frame(in: .named("scroll")).minX
                        )
                    }
                )
            }
            .coordinateSpace(name: "scroll")
            .frame(height: thumbnailHeight + 57)
            .background(
                RoundedRectangle(cornerRadius: 18)
                    .fill(.ultraThinMaterial)
                    .opacity(0.5)
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { _ in
                        isUserScrolling = true
                    }
                    .onEnded { _ in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                            isUserScrolling = false
                        }
                    }
            )
            .onPreferenceChange(ScrollOffsetPreferenceKey.self) { value in
                scrollOffset = value
            }
            .onAppear {
                scrollViewProxy = proxy
                // Pre-populate thumbnails synchronously from cache on appear
                Task {
                    let cache = VideoThumbnailCache.shared
                    for bookmark in bookmarks {
                        if let cached = await cache.getCachedThumbnail(for: assetIdentifier, at: bookmark.timestamp) {
                            bookmarkThumbnails[bookmark.id] = cached
                        }
                    }
                    // Then load any missing ones
                    await loadMissingThumbnails()
                }
            }
            .task(id: bookmarks.count) {
                // Use task(id:) to ensure thumbnails load before view updates
                // This runs when bookmark count changes and WAITS for completion
                let cache = VideoThumbnailCache.shared

                // Identify new bookmarks (those not in our dictionary yet)
                let newBookmarks = bookmarks.filter { bookmarkThumbnails[$0.id] == nil }

                // For each new bookmark, try to load from cache first
                for bookmark in newBookmarks {
                    if let cached = await cache.getCachedThumbnail(for: assetIdentifier, at: bookmark.timestamp) {
                        bookmarkThumbnails[bookmark.id] = cached
                        print("✅ Loaded cached thumbnail for new bookmark at \(bookmark.timestamp)")
                    } else {
                        print("⚠️ No cached thumbnail found for bookmark at \(bookmark.timestamp), will generate")
                    }
                }

                // Then trigger background generation for any still missing
                await loadMissingThumbnails()
            }
        }
    }

    private func loadMissingThumbnails() async {
        let cache = VideoThumbnailCache.shared

        // Generate any missing thumbnails concurrently
        await withTaskGroup(of: (UUID, UIImage?)?.self) { group in
            for bookmark in bookmarks {
                // Skip if we already have it
                if bookmarkThumbnails[bookmark.id] != nil {
                    continue
                }

                group.addTask {
                    // Generate thumbnail if not cached
                    if let thumbnail = await cache.thumbnail(for: self.assetIdentifier, at: bookmark.timestamp) {
                        return (bookmark.id, thumbnail)
                    }
                    return nil
                }
            }

            // Collect results as they complete
            for await result in group {
                if let (bookmarkId, thumbnail) = result {
                    bookmarkThumbnails[bookmarkId] = thumbnail
                }
            }
        }
    }

    private func generateThumbnail(at timestamp: TimeInterval) async -> UIImage? {
        let cache = VideoThumbnailCache.shared
        return await cache.thumbnail(for: assetIdentifier, at: timestamp)
    }
}

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
