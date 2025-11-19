//
//  IntervalScrubberView.swift
//  Cue
//
//  Small 15-minute interval scrubber
//

import SwiftUI
import AVFoundation

struct IntervalScrubberView: View {
    let assetIdentifier: String
    let duration: TimeInterval
    @Binding var currentTime: TimeInterval
    @Binding var scrollOffset: CGFloat
    @Binding var isUserScrolling: Bool
    let onThumbnailTap: (TimeInterval) -> Void

    @State private var thumbnails: [(timestamp: TimeInterval, image: UIImage?)] = []
    @State private var scrollViewProxy: ScrollViewProxy?

    private let thumbnailWidth: CGFloat = 60  // Half of 120
    private let thumbnailHeight: CGFloat = 45  // Half of 90
    private let thumbnailSpacing: CGFloat = 6  // Half of 12

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: thumbnailSpacing) {
                    ForEach(Array(thumbnails.enumerated()), id: \.offset) { index, item in
                        IntervalThumbnailView(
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
                .padding(.horizontal, 9)  // Half of 18
                .padding(.top, 6)  // Half of 12
                .background(
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: IntervalScrollOffsetPreferenceKey.self,
                            value: geometry.frame(in: .named("intervalScroll")).minX
                        )
                    }
                )
            }
            .coordinateSpace(name: "intervalScroll")
            .frame(height: thumbnailHeight + 28)  // Half of 57
            .background(
                RoundedRectangle(cornerRadius: 9)  // Half of 18
                    .fill(.ultraThinMaterial)
                    .opacity(0.4)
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
            .onPreferenceChange(IntervalScrollOffsetPreferenceKey.self) { value in
                scrollOffset = value
            }
            .onAppear {
                scrollViewProxy = proxy
                loadThumbnails()
            }
        }
    }

    private func isCurrentThumbnail(timestamp: TimeInterval) -> Bool {
        guard let currentIndex = thumbnails.firstIndex(where: { $0.timestamp > currentTime }) else {
            return thumbnails.last?.timestamp == timestamp
        }

        if currentIndex == 0 {
            return thumbnails.first?.timestamp == timestamp
        }

        return thumbnails[currentIndex - 1].timestamp == timestamp
    }

    private func loadThumbnails() {
        Task {
            let cache = VideoThumbnailCache.shared
            let timestamps = await cache.getThumbnailTimestamps(for: duration)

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

struct IntervalThumbnailView: View {
    let timestamp: TimeInterval
    let image: UIImage?
    let width: CGFloat
    let height: CGFloat
    let isCurrentTime: Bool
    let onTap: () -> Void

    var body: some View {
        VStack(spacing: 4) {  // Smaller spacing
            ZStack {
                RoundedRectangle(cornerRadius: 6)  // Smaller corner radius
                    .fill(Color.gray.opacity(0.3))
                    .frame(width: width, height: height)

                if let image = image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: height)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                } else {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.5)
                }

                if isCurrentTime {
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.white, lineWidth: 1.5)
                        .frame(width: width, height: height)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onTap()
            }

            Text(formatTimestamp(timestamp))
                .font(.system(size: 9))  // Smaller font
                .foregroundColor(.white.opacity(0.75))
        }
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
}

struct IntervalScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}
