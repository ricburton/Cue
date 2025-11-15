//
//  SynchronizedScrubbersView.swift
//  Cue
//
//  Manages synchronized bookmark and interval scrubbers
//

import SwiftUI
import AVFoundation

struct SynchronizedScrubbersView: View {
    let assetIdentifier: String
    let duration: TimeInterval
    @Binding var currentTime: TimeInterval
    let bookmarks: [VideoBookmark]
    let onThumbnailTap: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void

    @State private var bookmarkScrollOffset: CGFloat = 0
    @State private var intervalScrollOffset: CGFloat = 0
    @State private var isUserScrollingBookmarks = false
    @State private var isUserScrollingIntervals = false

    var body: some View {
        VStack(spacing: 8) {
            // Bookmark scrubber (larger) - only show if bookmarks exist
            if !bookmarks.isEmpty {
                BookmarkScrubberView(
                    assetIdentifier: assetIdentifier,
                    duration: duration,
                    currentTime: $currentTime,
                    bookmarks: bookmarks,
                    scrollOffset: $bookmarkScrollOffset,
                    isUserScrolling: $isUserScrollingBookmarks,
                    onThumbnailTap: onThumbnailTap,
                    onDeleteBookmark: onDeleteBookmark
                )
                .padding(.horizontal, 12)
            }

            // Interval scrubber (smaller, always visible for videos >= 15 minutes)
            if duration >= 900 {
                IntervalScrubberView(
                    assetIdentifier: assetIdentifier,
                    duration: duration,
                    currentTime: $currentTime,
                    scrollOffset: $intervalScrollOffset,
                    isUserScrolling: $isUserScrollingIntervals,
                    onThumbnailTap: onThumbnailTap
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .onChange(of: bookmarkScrollOffset) { _ in
            if isUserScrollingBookmarks {
                syncIntervalToBookmark()
            }
        }
        .onChange(of: intervalScrollOffset) { _ in
            if isUserScrollingIntervals {
                syncBookmarkToInterval()
            }
        }
    }

    private func syncIntervalToBookmark() {
        // When user scrolls bookmarks, sync the interval scrubber proportionally
        guard !isUserScrollingIntervals else { return }
        intervalScrollOffset = bookmarkScrollOffset
    }

    private func syncBookmarkToInterval() {
        // When user scrolls intervals, sync the bookmark scrubber proportionally
        guard !isUserScrollingBookmarks else { return }
        bookmarkScrollOffset = intervalScrollOffset
    }
}
