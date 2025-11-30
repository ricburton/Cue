//
//  ThumbnailTimelineView.swift
//  Cue
//
//  Created for thumbnail timeline feature
//

import SwiftUI
import AVFoundation

struct ThumbnailTimelineView: View {
    let assetIdentifier: String
    let duration: TimeInterval
    @Binding var currentTime: TimeInterval
    let onThumbnailTap: (TimeInterval) -> Void
    let bookmarks: [VideoBookmark]
    let onDeleteBookmark: (VideoBookmark) -> Void

    @State private var thumbnails: [(timestamp: TimeInterval, image: UIImage?)] = []
    @State private var scrollViewProxy: ScrollViewProxy?
    @State private var userIsScrolling = false
    @State private var scrollTimer: Timer?

    private let thumbnailWidth: CGFloat = 120  // 50% larger (was 80)
    private let thumbnailHeight: CGFloat = 90  // 50% larger (was 60)
    private let thumbnailSpacing: CGFloat = 12  // 50% larger (was 8)
    
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: thumbnailSpacing) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { index, item in
                        ThumbnailView(
                            timestamp: item.timestamp,
                            image: item.image,
                            width: thumbnailWidth,
                            height: thumbnailHeight,
                            isCurrentTime: isCurrentThumbnail(timestamp: item.timestamp),
                            onTap: {
                                onThumbnailTap(item.timestamp)
                            }
                        )
                        .id(index)
                    }
                }
                .padding(.horizontal, 18)  // 50% larger (was 12)
                .padding(.top, 12) // 50% larger spacing at the top (was 8)
            }
            .frame(height: thumbnailHeight + 57) // 50% larger extra height (was 38)
            .background(
                RoundedRectangle(cornerRadius: 18)  // 50% larger corner radius (was 12)
                    .fill(.ultraThinMaterial)
                    .opacity(0.5)
            )
            .simultaneousGesture(
                DragGesture()
                    .onChanged { _ in
                        // User started scrolling manually
                        userIsScrolling = true
                        scrollTimer?.invalidate()
                    }
                    .onEnded { _ in
                        // Keep userIsScrolling true for 5 seconds after user stops
                        scrollTimer?.invalidate()
                        scrollTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { _ in
                            userIsScrolling = false
                        }
                    }
            )
            .onAppear {
                scrollViewProxy = proxy
                loadThumbnails()
            }
            .onChange(of: currentTime) { _, _ in
                // Only auto-scroll if user isn't manually scrolling
                if !userIsScrolling {
                    scrollToCurrentThumbnail()
                }
            }
        }
    }
    
    private func isCurrentThumbnail(timestamp: TimeInterval) -> Bool {
        // Find which thumbnail range the current time falls into
        guard let currentIndex = thumbnails.firstIndex(where: { $0.timestamp > currentTime }) else {
            // Current time is after all thumbnails
            return thumbnails.last?.timestamp == timestamp
        }
        
        if currentIndex == 0 {
            // Current time is before first thumbnail
            return thumbnails.first?.timestamp == timestamp
        }
        
        // Current time is between two thumbnails, highlight the previous one
        return thumbnails[currentIndex - 1].timestamp == timestamp
    }
    
    private func scrollToCurrentThumbnail() {
        guard let proxy = scrollViewProxy else { return }
        
        // Find the current thumbnail index
        let currentIndex: Int
        if let index = thumbnails.firstIndex(where: { $0.timestamp > currentTime }) {
            currentIndex = max(0, index - 1)
        } else {
            currentIndex = thumbnails.count - 1
        }
        
        withAnimation(.easeInOut(duration: 0.3)) {
            proxy.scrollTo(currentIndex, anchor: .center)
        }
    }
    
    private func loadThumbnails() {
        Task {
            let cache = VideoThumbnailCache.shared
            let timestamps = await cache.getThumbnailTimestamps(for: duration)

            // Initialize with placeholder thumbnails
            await MainActor.run {
                self.thumbnails = timestamps.map { (timestamp: $0, image: nil) }
            }

            // Load thumbnails asynchronously
            for (index, timestamp) in timestamps.enumerated() {
                let thumbnail = await cache.thumbnail(for: assetIdentifier, at: timestamp)
                await MainActor.run {
                    if index < self.thumbnails.count {
                        self.thumbnails[index] = (timestamp: timestamp, image: thumbnail)
                    }
                }
            }
        }
    }
}

struct ThumbnailView: View {
    let timestamp: TimeInterval
    let image: UIImage?
    let width: CGFloat
    let height: CGFloat
    let isCurrentTime: Bool
    let onTap: () -> Void
    
    var body: some View {
        VStack(spacing: 9) {  // 50% larger spacing (was 6)
            ZStack {
                RoundedRectangle(cornerRadius: 12)  // 50% larger corner radius (was 8)
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: width, height: height)

                if let image = image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 12))  // 50% larger (was 8)
                } else {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(1.05)  // 50% larger (was 0.7)
                }

                // Highlight border for current thumbnail
                if isCurrentTime {
                    RoundedRectangle(cornerRadius: 12)  // 50% larger (was 8)
                        .stroke(Color.white, lineWidth: 3)  // 50% thicker (was 2)
                        .frame(width: width, height: height)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }

            // Timestamp label
            Text(formatTimestamp(timestamp))
                .font(.caption)  // Larger font (was .caption2)
                .foregroundColor(.white.opacity(0.85))  // Slightly more visible
        }
    }
    
    private func formatTimestamp(_ timestamp: TimeInterval) -> String {
        // Round to nearest minute
        let totalMinutes = Int((timestamp + 30) / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 && minutes > 0 {
            return "\(hours)h \(minutes)m"
        } else if hours > 0 {
            return "\(hours)h"
        } else {
            return "\(max(1, minutes))m"
        }
    }
}

struct BookmarkThumbnailView: View {
    let timestamp: TimeInterval
    let image: UIImage?
    let width: CGFloat
    let height: CGFloat
    let bookmarkId: UUID
    let isLongPressed: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 9) {
            ZStack(alignment: .topTrailing) {
                // Thumbnail with border
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.gray.opacity(0.3))
                        .frame(width: width, height: height)

                    if let image = image {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: width, height: height)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    } else {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.05)
                    }

                    // Red border for bookmarks
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(
                            LinearGradient(
                                gradient: Gradient(colors: [
                                    Color.red.opacity(0.9),
                                    Color.pink.opacity(0.8)
                                ]),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 3
                        )
                        .frame(width: width, height: height)
                }

                // Delete button (X) - only show when long pressed
                if isLongPressed {
                    Button(action: onDelete) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 28))
                            .foregroundColor(.red)
                            .background(
                                Circle()
                                    .fill(Color.white)
                                    .frame(width: 24, height: 24)
                            )
                            .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 1)
                    }
                    .offset(x: 8, y: -8)
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }
            .onLongPressGesture(minimumDuration: 0.5) {
                onLongPress()
            }

            // Heart icon and timestamp
            HStack(spacing: 4) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 11))
                    .foregroundColor(.red)

                Text(formatBookmarkTimestamp(timestamp))
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
            }
        }
    }

    private func formatBookmarkTimestamp(_ timestamp: TimeInterval) -> String {
        // Round to nearest minute
        let totalMinutes = Int((timestamp + 30) / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60

        if hours > 0 && minutes > 0 {
            return "\(hours)h \(minutes)m"
        } else if hours > 0 {
            return "\(hours)h"
        } else {
            return "\(max(1, minutes))m"
        }
    }
}
