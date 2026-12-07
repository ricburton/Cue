import SwiftUI

/// A native snapping contact sheet. The middle card is large and square to the
/// viewer; neighbouring cards turn inward. Moving through cards never seeks.
struct VideoExperimentFocusView: View {
    let context: VideoExperimentDesignContext
    @State private var focusedIndex: Int?
    @State private var followsPlayback = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { context.timeline.sections.count }
    private var visibleIndex: Int? { FocusDesignNavigation.clamp(focusedIndex ?? context.activeIndex, count: count) }

    var body: some View {
        GeometryReader { geometry in
            let carouselHeight = max(44, geometry.size.height - 60)
            let availableCardHeight = max(44, carouselHeight - 28)
            let preferredCardWidth = min(420, max(72, geometry.size.width * 0.64))
            let cardWidth = geometry.size.width > geometry.size.height
                ? min(preferredCardWidth, availableCardHeight * 1.4) : preferredCardWidth
            let cardHeight = min(cardWidth / 1.4, availableCardHeight)
            let sideInset = max(0, (geometry.size.width - cardWidth) / 2)

            VStack(spacing: 4) {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(context.timeline.sections) { section in
                            FocusCarouselCard(
                                context: context,
                                section: section,
                                viewportWidth: geometry.size.width,
                                cardWidth: cardWidth,
                                reduceMotion: reduceMotion,
                                onSelect: {
                                    followsPlayback = false
                                    context.onSeek(section.start)
                                }
                            )
                            .frame(width: cardWidth, height: cardHeight)
                            .id(section.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, max(8, (carouselHeight - cardHeight) / 2))
                }
                .coordinateSpace(name: "experiment.focus.carousel")
                .contentMargins(.horizontal, sideInset, for: .scrollContent)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne, anchor: .center))
                .scrollPosition(id: $focusedIndex, anchor: .center)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onScrollPhaseChange { _, phase in
                    if phase == .tracking || phase == .interacting { followsPlayback = false }
                }
                .frame(height: carouselHeight)
                .background(Color(uiColor: .systemBackground))
                .accessibilityIdentifier("experiment.focus.carousel")

                FocusDesignNavigationControls(
                    axis: .horizontal,
                    canGoPrevious: (visibleIndex ?? 0) > 0,
                    canGoNext: visibleIndex.map { $0 < count - 1 } ?? false,
                    canReturnToPlayback: context.activeIndex != nil && visibleIndex != context.activeIndex,
                    onPrevious: { browse(by: -1) },
                    onNext: { browse(by: 1) },
                    onReturnToPlayback: returnToPlayback
                )
                .frame(height: 48)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onAppear { initializePosition() }
        .onChange(of: context.video.id) { _, _ in initializePosition() }
        .onChange(of: count) { _, _ in
            focusedIndex = FocusDesignNavigation.clamp(focusedIndex ?? context.activeIndex, count: count)
        }
        .onChange(of: context.activeIndex) { _, newIndex in
            guard followsPlayback, let newIndex else { return }
            withAnimation(navigationAnimation) { focusedIndex = newIndex }
        }
        .accessibilityIdentifier("experiment.focus")
    }

    private var navigationAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)
    }

    private func initializePosition() {
        followsPlayback = true
        focusedIndex = FocusDesignNavigation.clamp(context.activeIndex, count: count)
    }

    private func browse(by direction: Int) {
        guard let index = visibleIndex,
              let destination = FocusDesignNavigation.clamp(index + direction, count: count) else { return }
        followsPlayback = false
        withAnimation(navigationAnimation) { focusedIndex = destination }
    }

    private func returnToPlayback() {
        guard let index = context.activeIndex else { return }
        followsPlayback = true
        withAnimation(navigationAnimation) { focusedIndex = index }
    }
}

private struct FocusCarouselCard: View {
    let context: VideoExperimentDesignContext
    let section: VideoExperimentTimeline.Section
    let viewportWidth: CGFloat
    let cardWidth: CGFloat
    let reduceMotion: Bool
    let onSelect: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let frame = geometry.frame(in: .named("experiment.focus.carousel"))
            let distance = min(1, max(-1, (frame.midX - viewportWidth / 2) / max(1, cardWidth + 12)))

            VideoExperimentThumbnailCard(
                context: context,
                section: section,
                cornerRadius: 18,
                onSelect: onSelect
            )
            // Transform the button and its hit region together, never just the image.
            .rotation3DEffect(.degrees(reduceMotion ? 0 : -distance * 22), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
            .scaleEffect(reduceMotion ? 1 : 1 - abs(distance) * 0.12)
            .opacity(reduceMotion ? 1 : 1 - abs(distance) * 0.2)
            .shadow(color: .black.opacity(reduceMotion ? 0.08 : 0.12), radius: 8, x: 0, y: 4)
        }
    }
}

/// A discrete deck. A vertical gesture promotes a neighbouring image without
/// changing playback; only the front card's native button commits a seek.
struct VideoExperimentStackView: View {
    let context: VideoExperimentDesignContext
    @State private var frontIndex: Int?
    @State private var followsPlayback = true
    @State private var dragOffset: CGFloat = 0
    @State private var isDragging = false
    @GestureState private var deckGestureActive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var count: Int { context.timeline.sections.count }
    private var visibleIndex: Int? { FocusDesignNavigation.clamp(frontIndex ?? context.activeIndex, count: count) }

    var body: some View {
        GeometryReader { geometry in
            let deckHeight = max(44, geometry.size.height - 60)
            let availableCardHeight = max(44, deckHeight * 0.67)
            let preferredCardWidth = min(520, max(72, geometry.size.width - 48))
            let cardWidth = geometry.size.width > geometry.size.height
                ? min(preferredCardWidth, availableCardHeight * 1.4) : preferredCardWidth
            let cardHeight = min(cardWidth / 1.4, availableCardHeight)
            let spread = min(28, max(12, (deckHeight - cardHeight) / 4))
            let gestureStep = max(44, min(100, cardHeight * 0.55))

            VStack(spacing: 4) {
                ZStack {
                    if let front = visibleIndex {
                        ForEach(FocusDesignNavigation.neighbours(of: front, count: count), id: \.self) { index in
                            let relative = CGFloat(index - front)
                            let progress = reduceMotion ? 0 : min(1, max(-1, -dragOffset / gestureStep))
                            let position = relative - progress

                            VideoExperimentThumbnailCard(
                                context: context,
                                section: context.timeline.sections[index],
                                cornerRadius: 18,
                                onSelect: {
                                    guard !isDragging, index == visibleIndex else { return }
                                    followsPlayback = false
                                    context.onSeek(context.timeline.sections[index].start)
                                }
                            )
                            .frame(width: cardWidth, height: cardHeight)
                            .scaleEffect(max(0.80, 1 - abs(position) * 0.065))
                            .rotationEffect(.degrees(reduceMotion ? 0 : Double(position) * 1.6))
                            .offset(y: position * spread)
                            .opacity(max(0.28, 1 - abs(position) * 0.20))
                            .shadow(color: .black.opacity(index == front ? 0.16 : 0.08), radius: index == front ? 10 : 4, x: 0, y: 4)
                            .zIndex(10 - Double(abs(position)))
                            .allowsHitTesting(index == front && !isDragging)
                            .accessibilityHidden(index != front)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: deckHeight)
                .contentShape(Rectangle())
                .highPriorityGesture(deckGesture(step: gestureStep))
                .clipped()
                .accessibilityIdentifier("experiment.stack.deck")

                FocusDesignNavigationControls(
                    axis: .vertical,
                    canGoPrevious: (visibleIndex ?? 0) > 0,
                    canGoNext: visibleIndex.map { $0 < count - 1 } ?? false,
                    canReturnToPlayback: context.activeIndex != nil && visibleIndex != context.activeIndex,
                    onPrevious: { browse(by: -1) },
                    onNext: { browse(by: 1) },
                    onReturnToPlayback: returnToPlayback
                )
                .frame(height: 48)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: geometry.size) { _, _ in resetDrag() }
        }
        .onAppear { initializePosition() }
        .onChange(of: context.video.id) { _, _ in initializePosition() }
        .onChange(of: count) { _, _ in
            frontIndex = FocusDesignNavigation.clamp(frontIndex ?? context.activeIndex, count: count)
            resetDrag()
        }
        .onChange(of: context.isReady) { _, _ in resetDrag() }
        .onChange(of: deckGestureActive) { _, active in
            // Cancelled recognizers may reset without delivering onEnded.
            if !active { resetDrag() }
        }
        .onChange(of: context.activeIndex) { _, newIndex in
            guard followsPlayback, !isDragging, let newIndex else { return }
            withAnimation(navigationAnimation) { frontIndex = newIndex }
        }
        .accessibilityIdentifier("experiment.stack")
    }

    private var navigationAnimation: Animation? {
        reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)
    }

    private func initializePosition() {
        followsPlayback = true
        frontIndex = FocusDesignNavigation.clamp(context.activeIndex, count: count)
        resetDrag()
    }

    private func resetDrag() {
        dragOffset = 0
        isDragging = false
    }

    private func browse(by direction: Int) {
        resetDrag()
        guard let index = visibleIndex,
              let destination = FocusDesignNavigation.clamp(index + direction, count: count) else { return }
        followsPlayback = false
        withAnimation(navigationAnimation) {
            frontIndex = destination
            dragOffset = 0
        }
    }

    private func returnToPlayback() {
        resetDrag()
        guard let index = context.activeIndex else { return }
        followsPlayback = true
        withAnimation(navigationAnimation) {
            frontIndex = index
            dragOffset = 0
        }
    }

    private func deckGesture(step: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 18)
            .updating($deckGestureActive) { _, active, _ in active = true }
            .onChanged { value in
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                followsPlayback = false
                isDragging = true
                let direction = value.translation.height < 0 ? 1 : -1
                let index = visibleIndex ?? 0
                let canMove = direction > 0 ? index < count - 1 : index > 0
                dragOffset = min(step, max(-step, value.translation.height)) * (canMove ? 1 : 0.18)
            }
            .onEnded { value in
                let wasVertical = abs(value.translation.height) > abs(value.translation.width)
                let direction = FocusDesignNavigation.committedDirection(
                    translation: value.translation.height,
                    predictedTranslation: value.predictedEndTranslation.height,
                    step: step
                )
                isDragging = false
                if wasVertical && direction != 0 {
                    browse(by: direction)
                } else {
                    withAnimation(navigationAnimation) { dragOffset = 0 }
                }
            }
    }
}

/// The same explicit navigation remains usable with VoiceOver, Switch Control,
/// Reduce Motion, or when a swipe is inconvenient. Visible chrome stays icon-only.
private struct FocusDesignNavigationControls: View {
    let axis: Axis
    let canGoPrevious: Bool
    let canGoNext: Bool
    let canReturnToPlayback: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onReturnToPlayback: () -> Void

    var body: some View {
        HStack(spacing: 24) {
            navigationButton(
                symbol: axis == .horizontal ? "chevron.left" : "chevron.up",
                label: "Browse previous section",
                enabled: canGoPrevious,
                action: onPrevious
            )
            navigationButton(
                symbol: "scope",
                label: "Show playing section",
                enabled: canReturnToPlayback,
                action: onReturnToPlayback
            )
            navigationButton(
                symbol: axis == .horizontal ? "chevron.right" : "chevron.down",
                label: "Browse next section",
                enabled: canGoNext,
                action: onNext
            )
        }
        .foregroundStyle(.primary)
    }

    private func navigationButton(symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.28)
        .accessibilityLabel(label)
        .accessibilityIdentifier("experiment.navigation.\(symbol)")
    }
}

/// Pure bounds and gesture decisions, kept separate from views for review.
nonisolated enum FocusDesignNavigation {
    static func clamp(_ index: Int?, count: Int) -> Int? {
        guard count > 0 else { return nil }
        return min(max(index ?? 0, 0), count - 1)
    }

    static func neighbours(of index: Int, count: Int) -> [Int] {
        guard let index = clamp(index, count: count) else { return [] }
        let first = index - min(2, index)
        let last = index + min(2, count - 1 - index)
        return Array(first...last)
    }

    /// A short flick and a slow deliberate pull both promote exactly one card.
    static func committedDirection(translation: CGFloat, predictedTranslation: CGFloat, step: CGFloat) -> Int {
        guard translation.isFinite, predictedTranslation.isFinite, step.isFinite, step > 0 else { return 0 }
        let threshold = max(24, min(64, step * 0.5))
        if abs(translation) >= threshold { return translation < 0 ? 1 : -1 }
        if abs(translation) >= 18,
           abs(predictedTranslation) >= threshold * 1.5,
           translation * predictedTranslation > 0 {
            return translation < 0 ? 1 : -1
        }
        return 0
    }
}
