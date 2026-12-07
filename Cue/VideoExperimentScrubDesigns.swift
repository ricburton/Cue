import SwiftUI
import os

private let scrubLog = Logger(subsystem: "com.cue.app", category: "VideoExperimentScrub")

// MARK: - Shared scrubbing pieces

/// Maps a horizontal position to mix time and back, snapping to nearby hearts
/// so a saved moment is always reachable exactly.
nonisolated struct ExperimentScrubMapping {
    let duration: TimeInterval
    let width: CGFloat
    var inset: CGFloat = 0

    private var track: CGFloat { max(1, width - inset * 2) }

    func x(for timestamp: TimeInterval) -> CGFloat {
        guard duration > 0, timestamp.isFinite else { return inset }
        return inset + track * CGFloat(min(max(timestamp / duration, 0), 1))
    }

    func timestamp(for x: CGFloat) -> TimeInterval {
        guard duration > 0, x.isFinite else { return 0 }
        return Double(min(max((x - inset) / track, 0), 1)) * duration
    }

    func snapped(_ x: CGFloat, to bookmarks: [VideoBookmark], radius: CGFloat = 14) -> (TimeInterval, VideoBookmark?) {
        let closest = bookmarks.min { abs(self.x(for: $0.timestamp) - x) < abs(self.x(for: $1.timestamp) - x) }
        if let closest, abs(self.x(for: closest.timestamp) - x) <= radius {
            return (closest.timestamp, closest)
        }
        return (timestamp(for: x), nil)
    }
}

/// Scrubbing previews keep the previous frame on screen until the next decode
/// arrives, so dragging never flashes empty. Requests are quantised.
struct ExperimentScrubPreviewFrame: View {
    let video: VideoItem
    let timestamp: TimeInterval
    let duration: TimeInterval
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    private var quantised: TimeInterval {
        let step = max(10, duration / 240)
        return (timestamp / step).rounded(.down) * step + min(1, step / 2)
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                if let image = image ?? video.thumbnail {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .transition(.opacity)
                }
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(video.imageSource.contentIdentifier)-\(quantised)") {
            let frame = await VideoExperimentFrameCache.shared.thumbnail(for: video.imageSource, at: quantised)
            guard !Task.isCancelled, let frame else { return }
            withAnimation(.easeOut(duration: 0.12)) { image = frame }
        }
    }
}

private func adjacentBookmark(in bookmarks: [VideoBookmark], from time: TimeInterval, forward: Bool) -> VideoBookmark? {
    let sorted = bookmarks.sorted { $0.timestamp < $1.timestamp }
    return forward
        ? sorted.first { $0.timestamp > time + 1 }
        : sorted.last { $0.timestamp < time - 3 }
}

// MARK: - Peek (Netflix / Disney+)

/// Bold: the whole surface is one scrub target. A huge frame preview rises
/// while dragging over a thick red slab; releasing commits the seek.
struct VideoExperimentPeekView: View {
    let context: VideoExperimentDesignContext
    @State private var dragTime: TimeInterval?
    @State private var snappedHeart: UUID?
    @State private var commits = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let netflixRed = Color(red: 0.90, green: 0.04, blue: 0.08)

    private var shownTime: TimeInterval { dragTime ?? context.currentTime }
    private var isScrubbing: Bool { dragTime != nil }

    var body: some View {
        GeometryReader { geometry in
            let slabHeight: CGFloat = isScrubbing ? 76 : 56
            let mapping = ExperimentScrubMapping(duration: context.duration, width: geometry.size.width - 32)

            VStack(spacing: 18) {
                ExperimentScrubPreviewFrame(video: context.video, timestamp: shownTime, duration: context.duration)
                    .clipShape(RoundedRectangle(cornerRadius: isScrubbing ? 22 : 14, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: isScrubbing ? 22 : 14, style: .continuous)
                            .strokeBorder(isScrubbing ? Self.netflixRed : .white.opacity(0.08), lineWidth: isScrubbing ? 4 : 1)
                    }
                    .overlay(alignment: .topTrailing) {
                        if snappedHeart != nil {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 28, weight: .black))
                                .foregroundStyle(.white)
                                .padding(14)
                                .background(Self.netflixRed, in: Circle())
                                .padding(14)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .saturation(isScrubbing ? 1 : 0.35)
                    .brightness(isScrubbing ? 0 : -0.18)
                    .scaleEffect(isScrubbing && !reduceMotion ? 1.0 : 0.94)
                    .shadow(color: isScrubbing ? Self.netflixRed.opacity(0.55) : .clear, radius: 28, y: 10)
                    .frame(maxHeight: .infinity)

                slab(mapping: mapping)
                    .frame(height: slabHeight)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .gesture(scrub(mapping: mapping))
            .animation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.25), value: isScrubbing)
            .animation(reduceMotion ? nil : .spring(duration: 0.2), value: snappedHeart)
        }
        .background(Color.black)
        .sensoryFeedback(.selection, trigger: snappedHeart)
        .sensoryFeedback(.impact(weight: .heavy), trigger: commits)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Scrub the whole mix")
        .accessibilityValue(experimentTimestamp(context.currentTime))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: context.onSeek(context.currentTime + 60)
            case .decrement: context.onSeek(context.currentTime - 60)
            @unknown default: break
            }
        }
        .accessibilityActions {
            ForEach(context.bookmarks) { bookmark in
                Button("Jump to favourite at \(experimentTimestamp(bookmark.timestamp))") { context.onSeek(bookmark.timestamp) }
            }
        }
        .accessibilityIdentifier("experiment.peek")
    }

    private func slab(mapping: ExperimentScrubMapping) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.12))
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Self.netflixRed)
                .frame(width: max(0, mapping.x(for: shownTime)))
            ForEach(context.bookmarks) { bookmark in
                Capsule()
                    .fill(snappedHeart == bookmark.id ? Color.white : Color.white.opacity(0.75))
                    .frame(width: snappedHeart == bookmark.id ? 6 : 3)
                    .padding(.vertical, 10)
                    .offset(x: mapping.x(for: bookmark.timestamp) - 1.5)
            }
            RoundedRectangle(cornerRadius: 3)
                .fill(.white)
                .frame(width: 6)
                .shadow(color: .black.opacity(0.5), radius: 4)
                .offset(x: mapping.x(for: shownTime) - 3)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func scrub(mapping: ExperimentScrubMapping) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                guard context.isReady, abs(value.translation.width) >= abs(value.translation.height) || dragTime != nil else { return }
                let (time, heart) = mapping.snapped(value.location.x - 16, to: context.bookmarks)
                if dragTime == nil { scrubLog.debug("Peek scrub began") }
                dragTime = time
                snappedHeart = heart?.id
            }
            .onEnded { _ in
                guard let time = dragTime else { return }
                scrubLog.debug("Peek commit \(time, privacy: .public)s")
                context.onSeek(time)
                commits += 1
                dragTime = nil
                snappedHeart = nil
            }
    }
}

// MARK: - Filmstrip (Tubi)

/// Colour: a Tubi-yellow filmstrip over deep violet. Five neighbouring frames
/// follow the browse position; the centre one is outlined and commits on tap.
struct VideoExperimentFilmstripView: View {
    let context: VideoExperimentDesignContext
    @State private var browseTime: TimeInterval?
    @State private var dragOffset: CGFloat = 0
    @State private var isScrubbingBar = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let tubiYellow = Color(red: 1.0, green: 0.87, blue: 0.0)
    private static let violetTop = Color(red: 0.16, green: 0.05, blue: 0.36)
    private static let violetBottom = Color(red: 0.05, green: 0.02, blue: 0.14)

    private var timeline: VideoExperimentTimeline { context.timeline }
    private var centerTime: TimeInterval { browseTime ?? context.currentTime }
    private var centerIndex: Int { timeline.sectionIndex(at: centerTime) ?? 0 }
    private var isBrowsing: Bool { browseTime != nil }

    var body: some View {
        GeometryReader { geometry in
            let cardWidth = min(220, geometry.size.width * 0.46)
            let cardHeight = min(cardWidth * 0.62, max(60, geometry.size.height - 130))
            let step = cardWidth * 0.62 + 10

            VStack(spacing: 20) {
                Spacer(minLength: 0)
                ZStack {
                    ForEach(-2...2, id: \.self) { offset in
                        let index = centerIndex + offset
                        if index >= 0, index < timeline.sections.count {
                            card(for: timeline.sections[index], offset: offset, width: cardWidth, height: cardHeight)
                                .offset(x: CGFloat(offset) * step + dragOffset)
                                .zIndex(Double(3 - abs(offset)))
                        }
                    }
                }
                .frame(height: cardHeight + 24)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(swipe(step: step))

                bar(width: geometry.size.width - 40)
                    .frame(height: 44)
                    .padding(.horizontal, 20)

                HStack(spacing: 14) {
                    pill(symbol: "chevron.left", label: "Browse previous section") { browse(by: -1) }
                        .disabled(centerIndex == 0)
                    pill(symbol: "scope", label: "Show playing section", prominent: isBrowsing) {
                        withAnimation(animation) { browseTime = nil }
                    }
                    .disabled(!isBrowsing)
                    pill(symbol: "chevron.right", label: "Browse next section") { browse(by: 1) }
                        .disabled(centerIndex >= timeline.sections.count - 1)
                }
                Spacer(minLength: 0)
            }
        }
        .background(LinearGradient(colors: [Self.violetTop, Self.violetBottom], startPoint: .top, endPoint: .bottom))
        .sensoryFeedback(.selection, trigger: centerIndex)
        .onChange(of: context.video.id) { _, _ in browseTime = nil }
        .accessibilityIdentifier("experiment.filmstrip")
    }

    private var animation: Animation? { reduceMotion ? nil : .spring(duration: 0.32, bounce: 0.18) }

    private func card(for section: VideoExperimentTimeline.Section, offset: Int, width: CGFloat, height: CGFloat) -> some View {
        let isCenter = offset == 0
        let isPlaying = context.activeIndex == section.id
        let hasHeart = !context.bookmarks(in: section).isEmpty
        let scale: CGFloat = isCenter ? 1 : (abs(offset) == 1 ? 0.78 : 0.6)
        return Button {
            if isCenter {
                context.onSeek(browseTime.map { section.timestamp(atFraction: section.fraction(at: $0)) } ?? section.start)
                withAnimation(animation) { browseTime = nil }
            } else {
                withAnimation(animation) { browseTime = section.start + 1 }
            }
        } label: {
            VideoExperimentFrame(video: context.video, timestamp: min(section.start + 1, (section.start + section.end) / 2), contentMode: .fill)
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .bottom) {
                    if isPlaying {
                        GeometryReader { g in
                            Capsule().fill(Self.tubiYellow)
                                .frame(width: g.size.width * section.fraction(at: context.currentTime), height: 4)
                                .frame(maxHeight: .infinity, alignment: .bottom)
                        }
                        .padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if hasHeart {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(Self.violetBottom)
                            .padding(6)
                            .background(Color(red: 1, green: 0.35, blue: 0.75), in: Circle())
                            .padding(6)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isCenter ? Self.tubiYellow : .white.opacity(0.1), lineWidth: isCenter ? 4 : 1)
                }
                .shadow(color: isCenter ? Self.tubiYellow.opacity(0.45) : .black.opacity(0.4), radius: isCenter ? 22 : 8, y: 6)
                .saturation(isCenter ? 1 : 0.55)
                .opacity(isCenter ? 1 : 0.8)
                .scaleEffect(scale)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Video section starting at \(Int(section.start / 60)) minutes")
        .accessibilityValue(isPlaying ? "Current section" : hasHeart ? "Contains favourites" : "")
        .accessibilityHint(isCenter ? "Plays this section" : "Browses to this section")
        .accessibilityIdentifier("experiment.filmstrip.section.\(section.id)")
    }

    private func bar(width: CGFloat) -> some View {
        let mapping = ExperimentScrubMapping(duration: context.duration, width: width, inset: 10)
        return ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.18)).frame(height: 6)
                .padding(.horizontal, 10)
            Capsule().fill(Self.tubiYellow).frame(width: max(0, mapping.x(for: context.currentTime) - 10), height: 6)
                .offset(x: 10)
                .shadow(color: Self.tubiYellow.opacity(0.8), radius: 6)
            ForEach(context.bookmarks) { bookmark in
                Circle().fill(Color(red: 1, green: 0.35, blue: 0.75))
                    .frame(width: 9, height: 9)
                    .offset(x: mapping.x(for: bookmark.timestamp) - 4.5)
            }
            if isBrowsing {
                Circle().strokeBorder(.white, lineWidth: 3)
                    .frame(width: 26, height: 26)
                    .offset(x: mapping.x(for: centerTime) - 13)
            }
            Circle().fill(Self.tubiYellow)
                .frame(width: isScrubbingBar ? 26 : 18, height: isScrubbingBar ? 26 : 18)
                .offset(x: mapping.x(for: context.currentTime) - (isScrubbingBar ? 13 : 9))
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard context.isReady else { return }
                    isScrubbingBar = true
                    browseTime = mapping.snapped(value.location.x, to: context.bookmarks).0
                }
                .onEnded { value in
                    isScrubbingBar = false
                    let (time, _) = mapping.snapped(value.location.x, to: context.bookmarks)
                    scrubLog.debug("Filmstrip bar commit \(time, privacy: .public)s")
                    context.onSeek(time)
                    withAnimation(animation) { browseTime = nil }
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mix position")
        .accessibilityValue(experimentTimestamp(context.currentTime))
        .accessibilityAdjustableAction { direction in
            context.onSeek(context.currentTime + (direction == .increment ? 60 : -60))
        }
    }

    private func swipe(step: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard abs(value.translation.width) > abs(value.translation.height) else { return }
                dragOffset = value.translation.width
            }
            .onEnded { value in
                let moved = Int((-value.predictedEndTranslation.width / step).rounded())
                let clamped = max(-3, min(3, moved))
                withAnimation(animation) {
                    dragOffset = 0
                    if clamped != 0 { shift(by: clamped) }
                }
            }
    }

    private func browse(by delta: Int) {
        withAnimation(animation) { shift(by: delta) }
    }

    private func shift(by delta: Int) {
        let target = min(max(centerIndex + delta, 0), timeline.sections.count - 1)
        browseTime = timeline.sections[target].start + 1
    }

    private func pill(symbol: String, label: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(prominent ? Self.violetBottom : .white)
                .frame(width: 58, height: 44)
                .background(prominent ? Self.tubiYellow : .white.opacity(0.14), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Glass remote (Apple TV / Apple Store)

/// Bold Liquid Glass: the current frame becomes a blurred full-bleed backdrop
/// under oversized glass controls and a thick glass scrubber with a floating
/// frame bubble.
struct VideoExperimentGlassRemoteView: View {
    let context: VideoExperimentDesignContext
    @State private var dragTime: TimeInterval?
    @State private var commits = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var timeline: VideoExperimentTimeline { context.timeline }
    private var previousHeart: VideoBookmark? { adjacentBookmark(in: context.bookmarks, from: context.currentTime, forward: false) }
    private var nextHeart: VideoBookmark? { adjacentBookmark(in: context.bookmarks, from: context.currentTime, forward: true) }

    var body: some View {
        GeometryReader { geometry in
            let barWidth = geometry.size.width - 40
            let mapping = ExperimentScrubMapping(duration: context.duration, width: barWidth, inset: 22)
            let big = max(56, min(112, (geometry.size.width - 80) / 3.24, geometry.size.height * 0.26))

            ZStack {
                ExperimentScrubPreviewFrame(video: context.video, timestamp: dragTime ?? context.currentTime, duration: context.duration)
                    .blur(radius: 34)
                    .scaleEffect(1.3)
                    .overlay(Color.black.opacity(0.35))
                    .clipped()
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    Spacer(minLength: 8)
                    GlassEffectContainer(spacing: 18) {
                        HStack(spacing: 18) {
                            glassButton(symbol: "heart.circle", size: big * 0.62, tint: .pink,
                                        label: "Previous favourite", enabled: previousHeart != nil) {
                                if let previousHeart { commit(previousHeart.timestamp) }
                            }
                            glassButton(symbol: "backward.fill", size: big, tint: nil,
                                        label: "Previous section", enabled: (context.activeIndex ?? 0) > 0) {
                                step(by: -1)
                            }
                            glassButton(symbol: "forward.fill", size: big, tint: nil,
                                        label: "Next section",
                                        enabled: (context.activeIndex ?? 0) < timeline.sections.count - 1) {
                                step(by: 1)
                            }
                            glassButton(symbol: "heart.circle.fill", size: big * 0.62, tint: .pink,
                                        label: "Next favourite", enabled: nextHeart != nil) {
                                if let nextHeart { commit(nextHeart.timestamp) }
                            }
                        }
                    }
                    Spacer(minLength: 8)

                    ZStack(alignment: .leading) {
                        if let dragTime {
                            ExperimentScrubPreviewFrame(video: context.video, timestamp: dragTime, duration: context.duration)
                                .frame(width: 150, height: 92)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .padding(5)
                                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
                                .offset(x: min(max(mapping.x(for: dragTime) - 80, 0), barWidth - 160), y: -86)
                                .transition(.scale(scale: 0.6, anchor: .bottom).combined(with: .opacity))
                        }
                        scrubber(mapping: mapping)
                    }
                    .frame(width: barWidth, height: 56)
                    .padding(.bottom, 18)
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0.3), value: dragTime == nil)
        }
        .clipped()
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.impact(weight: .medium), trigger: commits)
        .accessibilityIdentifier("experiment.glassRemote")
    }

    private func scrubber(mapping: ExperimentScrubMapping) -> some View {
        let shown = dragTime ?? context.currentTime
        return ZStack(alignment: .leading) {
            Capsule().fill(.white.opacity(0.9))
                .frame(width: max(0, mapping.x(for: shown) - 14), height: 10)
                .offset(x: 14)
            ForEach(context.bookmarks) { bookmark in
                Circle().fill(.pink)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                    .offset(x: mapping.x(for: bookmark.timestamp) - 5)
            }
            Circle().fill(.white)
                .frame(width: dragTime == nil ? 22 : 30)
                .shadow(color: .black.opacity(0.3), radius: 6)
                .offset(x: mapping.x(for: shown) - (dragTime == nil ? 11 : 15))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .glassEffect(.regular.interactive(), in: Capsule())
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard context.isReady else { return }
                    dragTime = mapping.snapped(value.location.x, to: context.bookmarks).0
                }
                .onEnded { _ in
                    if let dragTime { commit(dragTime) }
                    dragTime = nil
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Mix position")
        .accessibilityValue(experimentTimestamp(context.currentTime))
        .accessibilityAdjustableAction { direction in
            commit(context.currentTime + (direction == .increment ? 60 : -60))
        }
    }

    private func glassButton(symbol: String, size: CGFloat, tint: Color?, label: String,
                             enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .bold))
                .foregroundStyle(tint ?? .white)
                .frame(width: size, height: size)
                .glassEffect(tint.map { .regular.tint($0.opacity(0.25)).interactive() } ?? .regular.interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled || !context.isReady)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
        .accessibilityIdentifier("experiment.glassRemote.\(symbol)")
    }

    private func step(by delta: Int) {
        guard let active = context.activeIndex else { return }
        let target = min(max(active + delta, 0), timeline.sections.count - 1)
        commit(timeline.sections[target].start)
    }

    private func commit(_ time: TimeInterval) {
        scrubLog.debug("Glass remote commit \(time, privacy: .public)s")
        context.onSeek(time)
        commits += 1
    }
}
