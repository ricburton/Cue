//
//  SynchronizedScrubbersView.swift
//  Cue
//
//  Mix-shape timeline with 5-minute thumbnail segments
//

import SwiftUI

struct SynchronizedScrubbersView: View {
    let imageSource: VideoImageSource
    let duration: TimeInterval
    @Binding var currentTime: TimeInterval
    let bookmarks: [VideoBookmark]
    let expandedForLongMix: Bool
    let onThumbnailTap: (TimeInterval) -> Void
    let onDeleteBookmark: (VideoBookmark) -> Void

    @State private var segments: [MixShapeSegment] = []
    @State private var measuredGridWidth: CGFloat = 0

    private let columnsPerRow = 6
    private let segmentDuration: TimeInterval = 300
    private let cellSpacing: CGFloat = 8
    private let scrollThresholdRows = 6
    private let thumbnailAspectRatio: CGFloat = 16 / 9
    private let rowOverflowGrace: TimeInterval = 150
    private let scrollFadeHeight: CGFloat = 28

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(minimum: 0, maximum: .infinity), spacing: cellSpacing),
            count: columnsPerRow
        )
    }

    private var loadKey: String {
        "\(imageSource.contentIdentifier)-\(Int(duration.rounded()))"
    }

    private var displayedSegments: [MixShapeSegment] {
        if segments.isEmpty {
            return buildSegments(for: duration)
        }

        return segments
    }

    private var rowCount: Int {
        guard !displayedSegments.isEmpty else { return 0 }
        return Int(ceil(Double(displayedSegments.count) / Double(columnsPerRow)))
    }

    private var shouldScrollVertically: Bool {
        rowCount >= scrollThresholdRows
    }

    private var effectiveGridWidth: CGFloat {
        if measuredGridWidth > 0 {
            return measuredGridWidth
        }

        return 300
    }

    private var cellWidth: CGFloat {
        let totalSpacing = CGFloat(columnsPerRow - 1) * cellSpacing
        return max((effectiveGridWidth - totalSpacing) / CGFloat(columnsPerRow), 0)
    }

    private var cellHeight: CGFloat {
        cellWidth / thumbnailAspectRatio
    }

    private var scrollViewportHeight: CGFloat {
        gridHeight(forVisibleRows: min(visibleRowsBeforeScroll, rowCount))
    }

    private var visibleRowsBeforeScroll: Int {
        expandedForLongMix ? 7 : 5
    }

    var body: some View {
        Group {
            if displayedSegments.isEmpty {
                EmptyView()
            } else if shouldScrollVertically {
                ScrollView(.vertical, showsIndicators: false) {
                    gridContent
                }
                .frame(height: scrollViewportHeight)
                .overlay {
                    if shouldScrollVertically {
                        scrollFadeOverlay
                    }
                }
            } else {
                gridContent
            }
        }
        .background(
            GeometryReader { geometry in
                Color.clear
                    .onAppear {
                        measuredGridWidth = geometry.size.width
                    }
                    .onChange(of: geometry.size.width) { _, newValue in
                        measuredGridWidth = newValue
                    }
            }
        )
        .task(id: loadKey) {
            await loadSegments()
        }
    }

    private var scrollFadeOverlay: some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [Color.black.opacity(0.55), .clear],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: scrollFadeHeight)

            Spacer(minLength: 0)

            LinearGradient(
                colors: [.clear, Color.black.opacity(0.7)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: scrollFadeHeight + 4)
        }
        .allowsHitTesting(false)
    }

    private var gridContent: some View {
        // currentTime ticks 10×/s: group bookmarks and find the current segment once per
        // render rather than once per cell (a 4-hour mix has 48 cells).
        let segments = displayedSegments
        let bySegment: [Int: [VideoBookmark]] = segments.isEmpty ? [:] : Dictionary(grouping: bookmarks) {
            min(max(Int($0.timestamp / segmentDuration), 0), segments.count - 1)
        }
        let current = segments.isEmpty ? nil : min(max(Int(currentTime / segmentDuration), 0), segments.count - 1)
        let ended = currentTime >= duration
        return LazyVGrid(columns: columns, spacing: cellSpacing) {
            ForEach(segments) { segment in
                segmentCell(for: segment, bookmarks: bySegment[segment.index] ?? [],
                            isPast: current != nil && (ended || segment.index < current!),
                            isCurrent: current != nil && (ended ? segment.index == segments.count - 1 : segment.index == current))
            }
        }
        .frame(maxWidth: effectiveGridWidth, alignment: .top)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    @ViewBuilder
    private func segmentCell(for segment: MixShapeSegment, bookmarks segmentBookmarks: [VideoBookmark],
                             isPast: Bool, isCurrent: Bool) -> some View {
        let cell = MixShapeSegmentCell(
            image: segment.image,
            isPast: isPast,
            isCurrent: isCurrent,
            bookmarkCount: segmentBookmarks.count,
            onTap: {
                onThumbnailTap(segment.startTime)
            }
        )
        .accessibilityLabel(accessibilityLabel(for: segment, bookmarkCount: segmentBookmarks.count))

        if segmentBookmarks.isEmpty {
            cell
        } else {
            cell.contextMenu {
                ForEach(segmentBookmarks) { bookmark in
                    Button("Go to \(formatTime(bookmark.timestamp))") {
                        onThumbnailTap(bookmark.timestamp)
                    }
                }

                ForEach(segmentBookmarks) { bookmark in
                    Button("Delete \(formatTime(bookmark.timestamp))", role: .destructive) {
                        onDeleteBookmark(bookmark)
                    }
                }
            }
        }
    }

    private func accessibilityLabel(for segment: MixShapeSegment, bookmarkCount: Int) -> String {
        let rangeText = "\(formatTime(segment.startTime)) to \(formatTime(segment.endTime))"
        if bookmarkCount == 0 {
            return "Segment \(rangeText)"
        }
        if bookmarkCount == 1 {
            return "Segment \(rangeText), 1 bookmark"
        }
        return "Segment \(rangeText), \(bookmarkCount) bookmarks"
    }

    private func formatTime(_ time: TimeInterval) -> String {
        let totalSeconds = max(Int(time.rounded()), 0)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }

        return String(format: "%d:%02d", minutes, seconds)
    }

    private func gridHeight(forVisibleRows visibleRows: Int) -> CGFloat {
        guard visibleRows > 0 else { return 0 }
        return CGFloat(visibleRows) * cellHeight + CGFloat(max(visibleRows - 1, 0)) * cellSpacing
    }

    private func buildSegments(for duration: TimeInterval) -> [MixShapeSegment] {
        guard duration > 0 else { return [] }

        let segmentCount = segmentCount(for: duration)

        return (0..<segmentCount).map { index in
            let startTime = Double(index) * segmentDuration
            let endTime = min(startTime + segmentDuration, duration)
            return MixShapeSegment(
                index: index,
                startTime: startTime,
                endTime: endTime,
                previewTimestamp: previewTimestamp(forStartTime: startTime, endTime: endTime),
                image: nil
            )
        }
    }

    private func segmentCount(for duration: TimeInterval) -> Int {
        let baseSegmentCount = Int(duration / segmentDuration)
        let remainder = duration.truncatingRemainder(dividingBy: segmentDuration)

        if remainder == 0 {
            return max(1, baseSegmentCount)
        }

        let isAtFullRowBoundary = baseSegmentCount > 0 && baseSegmentCount.isMultiple(of: columnsPerRow * 2)
        if isAtFullRowBoundary && remainder <= rowOverflowGrace {
            return baseSegmentCount
        }

        return max(1, Int(ceil(duration / segmentDuration)))
    }

    private func previewTimestamp(forStartTime startTime: TimeInterval, endTime: TimeInterval) -> TimeInterval {
        if endTime - startTime > 1 {
            return startTime + 1
        }

        return max(startTime, endTime - 0.1)
    }

    private func loadSegments() async {
        guard duration > 0 else {
            await MainActor.run {
                segments = []
            }
            return
        }

        let initialSegments = buildSegments(for: duration)
        await MainActor.run {
            segments = initialSegments
        }

        guard !Task.isCancelled else { return }

        let cache = VideoThumbnailCache.shared
        let maxConcurrentLoads = 6

        await withTaskGroup(of: (Int, UIImage?).self) { group in
            var nextIndex = 0

            func enqueueNextTask() {
                guard nextIndex < initialSegments.count else { return }
                let segment = initialSegments[nextIndex]
                let index = nextIndex
                nextIndex += 1

                group.addTask {
                    let image = await cache.thumbnail(for: imageSource, at: segment.previewTimestamp)
                    return (index, image)
                }
            }

            for _ in 0..<min(maxConcurrentLoads, initialSegments.count) {
                enqueueNextTask()
            }

            while let (index, image) = await group.next() {
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard index < segments.count else { return }
                    segments[index].image = image
                }

                enqueueNextTask()
            }
        }
    }
}

private struct MixShapeSegment: Identifiable {
    let index: Int
    let startTime: TimeInterval
    let endTime: TimeInterval
    let previewTimestamp: TimeInterval
    var image: UIImage?

    var id: Int { index }
}

private struct MixShapeSegmentCell: View {
    let image: UIImage?
    let isPast: Bool
    let isCurrent: Bool
    let bookmarkCount: Int
    let onTap: () -> Void

    private let aspectRatio: CGFloat = 16 / 9

    var body: some View {
        Button(action: onTap) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .overlay {
                        if let image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .overlay {
                        if isPast {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(0.34))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.white.opacity(isCurrent ? 0.95 : 0.12), lineWidth: isCurrent ? 1.5 : 0.5)
                    }

                if bookmarkCount > 0 {
                    MixShapeBookmarkBadge(count: bookmarkCount)
                }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

private struct MixShapeBookmarkBadge: View {
    let count: Int

    var body: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: count > 1 ? 18 : 20, weight: .bold))
        .foregroundStyle(
            LinearGradient(
                colors: [Color.red.opacity(0.78), Color.pink.opacity(0.62)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .shadow(color: Color.black.opacity(0.18), radius: 4, x: 0, y: 2)
        .allowsHitTesting(false)
    }
}
