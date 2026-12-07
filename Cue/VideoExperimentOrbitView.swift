import SwiftUI

/// Browsing rotates real section images around a dial; only a card tap seeks.
struct VideoExperimentOrbitView: View {
    let context: VideoExperimentDesignContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: Double = 0
    @State private var followsPlayback = true
    @State private var dragInProgress = false
    @State private var dragUsesAngle = false
    @State private var dragHasUsableAngle = true
    @State private var lastDragAngle: Double = 0
    @State private var lastDragTranslation: CGFloat = 0
    @GestureState private var gestureIsActive = false

    private let stepAngle = 62.0 * Double.pi / 180
    private var sectionCount: Int { context.timeline.sections.count }
    private var focusedIndex: Int { Int(clamped(position).rounded()) }

    private var visibleIndices: [Int] {
        guard sectionCount > 0 else { return [] }
        let lower = max(0, Int(clamped(position).rounded(.down)) - 3)
        let upper = min(sectionCount - 1, Int(clamped(position).rounded(.up)) + 3)
        return Array(lower...upper)
    }

    /// Exact favourite actions and ordinary card taps both bring their section
    /// into focus, then commit through the same shared playback callback.
    private var selectionContext: VideoExperimentDesignContext {
        VideoExperimentDesignContext(
            video: context.video,
            duration: context.duration,
            currentTime: context.currentTime,
            bookmarks: context.bookmarks,
            isReady: context.isReady,
            onSeek: { timestamp in
                followsPlayback = true
                if let index = context.timeline.sectionIndex(at: timestamp) {
                    settle(at: index)
                }
                context.onSeek(timestamp)
            },
            onDeleteBookmark: context.onDeleteBookmark
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let layout = OrbitLayout(size: geometry.size)
            VStack(spacing: 0) {
                ZStack {
                    Color.clear
                    if sectionCount == 0 {
                        Image(systemName: "circle.dashed")
                            .font(.largeTitle)
                            .foregroundStyle(.tertiary)
                            .accessibilityLabel("No video sections available")
                    } else if reduceMotion {
                        flatCards(layout: layout)
                    } else {
                        orbitalCards(layout: layout)
                    }

                }
                .frame(height: layout.stageHeight)
                .contentShape(Rectangle())
                .coordinateSpace(name: "experiment.orbit.dial")
                .simultaneousGesture(dialGesture(layout: layout))

                HStack(spacing: 26) {
                    previousButton
                    Button(action: showPlayingSection) {
                        Image(systemName: "location.fill")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(followsPlayback ? .primary : .secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(context.activeIndex == nil)
                    .accessibilityLabel("Show playing section")
                    .accessibilityIdentifier("experiment.orbit.playing")
                    nextButton
                }
                .frame(maxWidth: .infinity)
                .frame(height: layout.controlsHeight)
            }
            .onChange(of: geometry.size) { _, _ in finishDrag() }
        }
        .accessibilityIdentifier("experiment.orbit")
        .onAppear { showPlayingSection(animated: false) }
        .onChange(of: context.video.id) { _, _ in showPlayingSection(animated: false) }
        .onChange(of: context.activeIndex) { _, index in
            if followsPlayback, !dragInProgress, let index { settle(at: index) }
        }
        .onChange(of: sectionCount) { _, _ in
            if followsPlayback {
                showPlayingSection(animated: false)
            } else {
                position = clamped(position)
            }
        }
        .onChange(of: reduceMotion) { _, _ in
            dragInProgress = false
            position = Double(focusedIndex)
        }
        .onChange(of: gestureIsActive) { _, active in
            // Also settles cancelled gestures, whose onEnded may not be called.
            if !active { finishDrag() }
        }
    }

    private func orbitalCards(layout: OrbitLayout) -> some View {
        ZStack {
            if sectionCount > 1 {
                Ellipse()
                    .stroke(Color.primary.opacity(0.055), lineWidth: 1)
                    .frame(width: layout.radiusX * 2, height: layout.radiusY * 2)
                    .position(layout.center)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

            ForEach(visibleIndices, id: \.self) { index in
                let relative = Double(index) - position
                let angle = relative * stepAngle
                let distance = abs(relative)
                let scale = 0.40 + 0.60 / (1 + 2 * distance * distance)
                let edgeFade = 1 - min(1, max(0, (distance - 2.15) / 0.75))
                let opacity = max(0, 1 - min(distance, 2) * 0.14) * edgeFade

                card(at: index)
                    .frame(width: layout.focusWidth * scale, height: layout.focusHeight * scale)
                    .rotationEffect(.radians(-relative * 0.19))
                    .shadow(color: .black.opacity(distance < 0.5 ? 0.12 : 0.045), radius: distance < 0.5 ? 9 : 4, y: 4)
                    .position(
                        x: layout.center.x + layout.radiusX * sin(angle),
                        y: layout.center.y + layout.radiusY * cos(angle)
                    )
                    .opacity(opacity)
                    .zIndex(10 - distance)
                    .allowsHitTesting(opacity > 0.12)
                    .accessibilityHidden(opacity <= 0.12)
            }
        }
    }

    /// Keep spatial positions still with Reduce Motion; only the images change.
    private func flatCards(layout: OrbitLayout) -> some View {
        ZStack {
            ForEach([-1, 0, 1], id: \.self) { offset in
                let index = focusedIndex + offset
                if index >= 0, index < sectionCount {
                    let scale = offset == 0 ? 1.0 : 0.52
                    card(at: index)
                        .frame(width: layout.focusWidth * scale, height: layout.focusHeight * scale)
                        .opacity(offset == 0 ? 1 : 0.65)
                        .position(
                            x: layout.center.x + CGFloat(offset) * layout.radiusX,
                            y: layout.stageHeight / 2
                        )
                        .zIndex(offset == 0 ? 1 : 0)
                }
            }
        }
    }

    private func card(at index: Int) -> some View {
        VideoExperimentThumbnailCard(
            context: selectionContext,
            section: context.timeline.sections[index],
            cornerRadius: 10
        )
        .accessibilityAddTraits(index == focusedIndex ? .isSelected : [])
        .accessibilityHint("Double-tap to play this section. Drag around the dial to browse.")
        .accessibilityIdentifier("experiment.orbit.section.\(index)")
    }

    private var previousButton: some View {
        Button { browse(by: -1) } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(sectionCount == 0 || focusedIndex == 0)
        .accessibilityLabel("Browse previous section")
        .accessibilityIdentifier("experiment.orbit.previous")
    }

    private var nextButton: some View {
        Button { browse(by: 1) } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(sectionCount == 0 || focusedIndex == sectionCount - 1)
        .accessibilityLabel("Browse next section")
        .accessibilityIdentifier("experiment.orbit.next")
    }

    private func dialGesture(layout: OrbitLayout) -> some Gesture {
        DragGesture(minimumDistance: 10, coordinateSpace: .named("experiment.orbit.dial"))
            .updating($gestureIsActive) { _, active, _ in active = true }
            .onChanged { value in
                guard sectionCount > 1 else { return }
                if !dragInProgress {
                    dragInProgress = true
                    followsPlayback = false
                    lastDragTranslation = 0
                    lastDragAngle = layout.angle(at: value.startLocation)
                    dragHasUsableAngle = true
                    dragUsesAngle = !reduceMotion && !layout.isCompact
                        && layout.radialDistance(to: value.startLocation) > 0.45
                }

                let delta: Double
                if dragUsesAngle {
                    // The angle is undefined at the dial's hub. Ignore that
                    // region, then establish a fresh tangent when leaving it.
                    guard layout.radialDistance(to: value.location) > 0.25 else {
                        dragHasUsableAngle = false
                        return
                    }
                    let angle = layout.angle(at: value.location)
                    guard dragHasUsableAngle else {
                        lastDragAngle = angle
                        dragHasUsableAngle = true
                        return
                    }
                    // Unwrap each increment, so crossing the dial's top has no jump.
                    let change = atan2(sin(angle - lastDragAngle), cos(angle - lastDragAngle))
                    delta = -change / stepAngle
                    lastDragAngle = angle
                } else {
                    let change = value.translation.width - lastDragTranslation
                    delta = -Double(change / max(54, layout.focusWidth * 0.72))
                    lastDragTranslation = value.translation.width
                }
                // Clamp each increment: reversing at either endpoint responds
                // immediately, without unwinding an invisible overscroll amount.
                position = clamped(position + delta)
            }
            .onEnded { _ in finishDrag() }
    }

    private func finishDrag() {
        guard dragInProgress else { return }
        dragInProgress = false
        settle(at: focusedIndex)
    }

    private func browse(by amount: Int) {
        guard sectionCount > 0 else { return }
        followsPlayback = false
        dragInProgress = false
        settle(at: min(max(focusedIndex + amount, 0), sectionCount - 1))
    }

    private func showPlayingSection() { showPlayingSection(animated: true) }

    private func showPlayingSection(animated: Bool) {
        followsPlayback = true
        dragInProgress = false
        settle(at: context.activeIndex ?? 0, animated: animated)
    }

    private func settle(at index: Int, animated: Bool = true) {
        let target = clamped(Double(index))
        if animated && !reduceMotion {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) { position = target }
        } else {
            position = target
        }
    }

    private func clamped(_ value: Double) -> Double {
        guard value.isFinite, sectionCount > 0 else { return 0 }
        return min(max(value, 0), Double(sectionCount - 1))
    }
}

private struct OrbitLayout {
    let isCompact: Bool
    let stageHeight: CGFloat
    let controlsHeight: CGFloat
    let focusWidth: CGFloat
    let focusHeight: CGFloat
    let radiusX: CGFloat
    let radiusY: CGFloat
    let center: CGPoint

    init(size: CGSize) {
        let width = max(1, size.width)
        let height = max(1, size.height)
        isCompact = height < 230
        controlsHeight = isCompact ? 44 : 56
        stageHeight = max(1, height - controlsHeight)
        focusWidth = min(isCompact ? 156 : 180, width * (isCompact ? 0.36 : 0.40), stageHeight * (isCompact ? 1.05 : 0.62))
        focusHeight = focusWidth / 1.4
        radiusX = min(isCompact ? 240 : 180, width * (isCompact ? 0.29 : 0.34))
        radiusY = max(0, min(stageHeight * (isCompact ? 0.22 : 0.34), (stageHeight - focusHeight) / 2 - (isCompact ? 4 : 10)))
        center = CGPoint(x: width / 2, y: stageHeight / 2 - focusHeight * (isCompact ? 0.04 : 0.10))
    }

    func angle(at point: CGPoint) -> Double {
        atan2(Double((point.x - center.x) / max(1, radiusX)), Double((point.y - center.y) / max(1, radiusY)))
    }

    func radialDistance(to point: CGPoint) -> Double {
        hypot(Double((point.x - center.x) / max(1, radiusX)), Double((point.y - center.y) / max(1, radiusY)))
    }
}
