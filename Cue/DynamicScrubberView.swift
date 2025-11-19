//
//  DynamicScrubberView.swift
//  Cue
//
//  Scrubber with thumbnails every 15 minutes, hearts above for bookmarks
//

import SwiftUI
import AVFoundation

struct DynamicScrubberView: View {
    let assetIdentifier: String
    let duration: TimeInterval
    @Binding var currentTime: TimeInterval
    let bookmarks: [VideoBookmark]
    let onSeek: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void

    @State private var thumbnails: [(timestamp: TimeInterval, image: UIImage?)] = []
    @State private var longPressedBookmarkId: UUID?

    private let thumbnailWidth: CGFloat = 120
    private let thumbnailHeight: CGFloat = 90

    var body: some View {
        VStack(spacing: 12) {
            // Hearts positioned based on time through mix
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    ForEach(bookmarks) { bookmark in
                        let position = heartPosition(for: bookmark, in: geometry)

                        Button(action: {
                            if longPressedBookmarkId == bookmark.id {
                                withAnimation {
                                    longPressedBookmarkId = nil
                                }
                            } else {
                                onSeek(bookmark.timestamp)
                            }
                        }) {
                            ZStack {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 24))
                                    .foregroundStyle(
                                        LinearGradient(
                                            gradient: Gradient(colors: [
                                                Color.red.opacity(0.9),
                                                Color.pink.opacity(0.8)
                                            ]),
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .shadow(color: .red.opacity(0.4), radius: 4, x: 0, y: 2)

                                if longPressedBookmarkId == bookmark.id {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .foregroundColor(.white)
                                        .background(
                                            Circle()
                                                .fill(Color.red)
                                                .frame(width: 20, height: 20)
                                        )
                                        .offset(x: 12, y: -12)
                                        .onTapGesture {
                                            withAnimation {
                                                longPressedBookmarkId = nil
                                            }
                                            onDeleteBookmark(bookmark)
                                        }
                                }
                            }
                        }
                        .onLongPressGesture(minimumDuration: 0.5) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
                                longPressedBookmarkId = bookmark.id
                            }
                        }
                        .offset(x: position, y: 0)
                    }
                }
            }
            .frame(height: 40)

            // Scrollable thumbnails every 15 minutes
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { index, item in
                        VStack(spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.gray.opacity(0.3))
                                    .frame(width: thumbnailWidth, height: thumbnailHeight)

                                if let image = item.image {
                                    Image(uiImage: image)
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                        .frame(width: thumbnailWidth, height: thumbnailHeight)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                } else {
                                    ProgressView()
                                        .tint(.white)
                                        .scaleEffect(0.6)
                                }

                                // Highlight if current time is within this thumbnail's range
                                if isCurrentThumbnail(index: index) {
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(Color.white, lineWidth: 3)
                                        .frame(width: thumbnailWidth, height: thumbnailHeight)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onSeek(item.timestamp)
                            }

                            Text(formatTimestamp(item.timestamp))
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(.white.opacity(0.8))
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
            .frame(height: thumbnailHeight + 30)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(.ultraThinMaterial)
                    .opacity(0.4)
            )

            // Time display below scrubber
            Text(formatTime(currentTime) + " / " + formatTime(duration))
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundColor(.white.opacity(0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(.ultraThinMaterial)
                        .opacity(0.6)
                )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .onAppear {
            loadThumbnails()
        }
    }

    private func heartPosition(for bookmark: VideoBookmark, in geometry: GeometryProxy) -> CGFloat {
        // Position hearts based on percentage through the mix
        let progress = bookmark.timestamp / duration
        return geometry.size.width * CGFloat(progress)
    }

    private func isCurrentThumbnail(index: Int) -> Bool {
        guard index < thumbnails.count else { return false }

        let currentThumbnail = thumbnails[index]
        let nextTimestamp = index + 1 < thumbnails.count ? thumbnails[index + 1].timestamp : duration

        return currentTime >= currentThumbnail.timestamp && currentTime < nextTimestamp
    }

    private func formatTimestamp(_ timestamp: TimeInterval) -> String {
        let totalMinutes = Int(timestamp) / 60

        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        } else {
            let hours = totalMinutes / 60
            let remainingMinutes = totalMinutes % 60
            if remainingMinutes == 0 {
                return "\(hours)h"
            } else {
                return "\(hours)h\(remainingMinutes)m"
            }
        }
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let totalSeconds = Int(time)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        } else {
            return String(format: "%d:%02d", minutes, seconds)
        }
    }

    private func loadThumbnails() {
        Task {
            let cache = VideoThumbnailCache.shared

            // Generate thumbnails every 15 minutes (900 seconds)
            let thumbnailInterval: TimeInterval = 900
            let thumbnailCount = max(1, Int(ceil(duration / thumbnailInterval)))

            var timestamps: [TimeInterval] = []
            for i in 0..<thumbnailCount {
                let timestamp = min(Double(i) * thumbnailInterval, duration)
                timestamps.append(timestamp)
            }

            await MainActor.run {
                self.thumbnails = timestamps.map { (timestamp: $0, image: nil) }
            }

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
