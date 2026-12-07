import SwiftUI

/// The film moves beneath a stationary playhead. A drag previews a position and
/// commits once it settles; a tap in an image seeks to that point within its span.
struct VideoExperimentRibbonView: View {
    let context: VideoExperimentDesignContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position = ScrollPosition(x: 0)
    private enum ScrubSource { case filmstrip, overview }
    @State private var scrubSource: ScrubSource?
    @State private var filmstripMoved = false
    @GestureState private var overviewGestureActive = false
    @State private var overviewGestureInvalidated = false
    @State private var previewTime: TimeInterval?
    @State private var didInitialize = false
    private let frameWidth: CGFloat = 164
    private let gap: CGFloat = 6

    private var shownTime: TimeInterval { previewTime ?? context.currentTime }
    private var pitch: CGFloat { frameWidth + gap }

    private var sectionContext: VideoExperimentDesignContext {
        VideoExperimentDesignContext(video: context.video, duration: context.duration,
                                     currentTime: context.currentTime, bookmarks: context.bookmarks,
                                     isReady: context.isReady, onSeek: { commit($0) },
                                     onDeleteBookmark: context.onDeleteBookmark)
    }

    var body: some View {
        GeometryReader { viewport in
            let compact = viewport.size.height < 220
            let cardHeight = compact
                ? max(44, min(148, viewport.size.height - 80))
                : max(44, min(148, viewport.size.height * 0.48))
            VStack(spacing: compact ? 10 : 26) {
                if !compact { Spacer(minLength: 0) }
                filmstrip(width: viewport.size.width, cardHeight: cardHeight)
                overview
                    .frame(height: compact ? 42 : 56)
                    .padding(.horizontal, 24)
                if !compact {
                    navigation
                    Spacer(minLength: 0)
                }
            }
            .padding(.vertical, compact ? 4 : 18)
            .frame(maxHeight: .infinity)
            .onAppear { alignToPlayback() }
            .onChange(of: context.currentTime) { _, _ in
                if scrubSource == nil { alignToPlayback() }
            }
            .onChange(of: context.duration) { _, _ in invalidateScrubbing(); alignToPlayback() }
            .onChange(of: context.isReady) { _, ready in
                if !ready { invalidateScrubbing() } else { alignToPlayback() }
            }
            .onChange(of: viewport.size) { _, _ in invalidateScrubbing(); alignToPlayback() }
            .onChange(of: overviewGestureActive) { _, active in
                if active { overviewGestureInvalidated = false }
                if !active, scrubSource == .overview {
                    cancelScrubbing()
                    alignToPlayback()
                }
            }
        }
        .accessibilityIdentifier("experiment.ribbon")
    }

    private func filmstrip(width: CGFloat, cardHeight: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: gap) {
                ForEach(context.timeline.sections) { section in
                    RibbonSection(context: sectionContext, section: section)
                        .frame(width: frameWidth, height: cardHeight)
                        .id(section.id)
                }
            }
            .padding(.horizontal, width / 2)
            .padding(.vertical, 10)
        }
        .frame(height: cardHeight + 20)
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.x
        } action: { _, offset in
            if scrubSource == .filmstrip { previewTime = timestamp(forOffset: offset) }
        }
        .onScrollPhaseChange { _, phase, geometry in
            if phase == .tracking, scrubSource != .overview {
                // Touching a coasting strip stops it at the browsed position.
                if scrubSource != .filmstrip { filmstripMoved = false }
                scrubSource = .filmstrip
            } else if phase == .interacting, scrubSource != .overview {
                scrubSource = .filmstrip
                filmstripMoved = true
                previewTime = timestamp(forOffset: geometry.geometry.contentOffset.x)
            } else if phase == .idle, scrubSource == .filmstrip {
                let timestamp = timestamp(forOffset: geometry.geometry.contentOffset.x)
                let shouldCommit = filmstripMoved
                scrubSource = nil
                filmstripMoved = false
                previewTime = nil
                if shouldCommit { context.onSeek(timestamp) }
                else { alignToPlayback() }
            }
        }
        .overlay {
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 2, height: cardHeight + 18)
                .overlay(alignment: .top) {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .accessibilityIdentifier("experiment.ribbon.filmstrip")
    }

    private var overview: some View {
        GeometryReader { geometry in
            let duration = max(1, context.timeline.duration)
            let fraction = min(1, max(0, shownTime / duration))
            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(context.timeline.sections) { section in
                        VideoExperimentFrame(video: context.video, timestamp: section.start + min(1, section.duration / 2), contentMode: .fill)
                            .frame(width: geometry.size.width * section.duration / duration)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))

                ForEach(context.bookmarks) { bookmark in
                    Capsule()
                        .fill(.pink)
                        .frame(width: 3, height: geometry.size.height - 8)
                        .position(x: geometry.size.width * min(1, max(0, bookmark.timestamp / duration)), y: geometry.size.height / 2)
                }
                RoundedRectangle(cornerRadius: 3)
                    .fill(.white)
                    .frame(width: 4, height: geometry.size.height + 6)
                    .shadow(color: .black.opacity(0.25), radius: 2)
                    .offset(x: min(geometry.size.width - 4, max(0, geometry.size.width * fraction - 2)))
            }
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
            .contentShape(Rectangle())
            .onTapGesture { point in
                let timestamp = closestTimestamp(at: point.x, width: geometry.size.width)
                commit(timestamp)
            }
            .gesture(DragGesture(minimumDistance: 6)
                .updating($overviewGestureActive) { _, active, _ in active = true }
                .onChanged { gesture in
                    guard !overviewGestureInvalidated else { return }
                    scrubSource = .overview
                    previewTime = context.timeline.clampedTimestamp(gesture.location.x / max(1, geometry.size.width) * duration)
                    if let previewTime { align(to: previewTime, animated: false) }
                }
                .onEnded { gesture in
                    guard !overviewGestureInvalidated else { return }
                    let timestamp = closestTimestamp(at: gesture.location.x, width: geometry.size.width)
                    commit(timestamp)
                })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Whole mix")
            .accessibilityValue("\(experimentTimestamp(context.currentTime))")
            .accessibilityAdjustableAction { direction in
                let delta: TimeInterval = direction == .increment ? 30 : -30
                commit(context.timeline.clampedTimestamp(context.currentTime + delta))
            }
            .accessibilityIdentifier("experiment.ribbon.overview")
        }
    }

    private var navigation: some View {
        HStack(spacing: 32) {
            Button {
                let index = max(0, (context.activeIndex ?? 0) - 1)
                if context.timeline.sections.indices.contains(index) { commit(context.timeline.sections[index].start) }
            } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel("Previous section")
                .disabled((context.activeIndex ?? 0) == 0)
            Button {
                cancelScrubbing()
                alignToPlayback(animated: true)
            } label: {
                Image(systemName: "location.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Show playing section")
            Button {
                let index = min(context.timeline.sections.count - 1, (context.activeIndex ?? 0) + 1)
                if context.timeline.sections.indices.contains(index) { commit(context.timeline.sections[index].start) }
            } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .accessibilityLabel("Next section")
                .disabled((context.activeIndex ?? 0) >= context.timeline.sections.count - 1)
        }
        .font(.system(size: 15, weight: .medium))
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
    }

    private func closestTimestamp(at x: CGFloat, width: CGFloat) -> TimeInterval {
        let duration = context.timeline.duration
        if let closest = context.bookmarks.min(by: {
            abs($0.timestamp / max(1, duration) * width - x) < abs($1.timestamp / max(1, duration) * width - x)
        }), abs(closest.timestamp / max(1, duration) * width - x) < 9 {
            return closest.timestamp
        }
        return context.timeline.clampedTimestamp(x / max(1, width) * duration)
    }

    private func commit(_ timestamp: TimeInterval) {
        guard context.isReady, timestamp.isFinite else { return }
        // A deliberate card/heart/control action supersedes any coasting gesture.
        cancelScrubbing()
        context.onSeek(timestamp)
        align(to: timestamp, animated: true)
    }

    private func cancelScrubbing() {
        scrubSource = nil
        filmstripMoved = false
        previewTime = nil
    }

    private func invalidateScrubbing() {
        // A recognizer may still deliver onEnded after rotation or media changes.
        // Keep this invalidation through GestureState reset until a new drag starts.
        if overviewGestureActive { overviewGestureInvalidated = true }
        cancelScrubbing()
    }

    private func timestamp(forOffset offset: CGFloat) -> TimeInterval {
        guard offset.isFinite, !context.timeline.sections.isEmpty else { return 0 }
        let index = Int(min(CGFloat(context.timeline.sections.count - 1), max(0, offset / pitch)))
        let section = context.timeline.sections[index]
        return section.timestamp(atFraction: (offset - CGFloat(index) * pitch) / frameWidth)
    }

    private func alignToPlayback(animated: Bool = false) {
        guard !context.timeline.sections.isEmpty else { return }
        align(to: context.currentTime, animated: animated && didInitialize)
        didInitialize = true
    }

    private func align(to timestamp: TimeInterval, animated: Bool) {
        guard let section = context.timeline.section(at: timestamp) else { return }
        let offset = CGFloat(section.id) * pitch + section.fraction(at: timestamp) * frameWidth
        withAnimation(animated && !reduceMotion ? .easeInOut(duration: 0.25) : nil) {
            position.scrollTo(x: offset)
        }
    }
}

private struct RibbonSection: View {
    let context: VideoExperimentDesignContext
    let section: VideoExperimentTimeline.Section
    private var favourites: [VideoBookmark] { context.bookmarks(in: section) }

    var body: some View {
        GeometryReader { geometry in
            VideoExperimentFrame(video: context.video, timestamp: section.start + min(1, section.duration / 2))
                .clipShape(RoundedRectangle(cornerRadius: 10))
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
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1), lineWidth: 0.5) }
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .onTapGesture { point in context.onSeek(section.timestamp(atFraction: point.x / max(1, geometry.size.width))) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Video section starting at \(Int(section.start / 60)) minutes")
                .accessibilityValue(favourites.isEmpty ? "" : "Contains favourites")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { context.onSeek(section.start) }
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
                .accessibilityIdentifier("experiment.ribbon.section.\(section.id)")
        }
    }
}
