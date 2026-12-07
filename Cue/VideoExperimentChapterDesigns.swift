import SwiftUI
import os

private let chapterLog = Logger(subsystem: "com.cue.app", category: "VideoExperimentChapters")

/// Position in the mix becomes colour: warm at the start, cool at the end.
nonisolated enum MixSpectrum {
    static func color(at fraction: Double, saturation: Double = 0.78, brightness: Double = 0.98) -> Color {
        let clamped = fraction.isFinite ? min(max(fraction, 0), 1) : 0
        // Coral → amber → lime → teal → violet.
        return Color(hue: 0.02 + clamped * 0.76, saturation: saturation, brightness: brightness)
    }

    static func color(for timestamp: TimeInterval, duration: TimeInterval) -> Color {
        color(at: duration > 0 ? timestamp / duration : 0)
    }
}

// MARK: - Chapters (YouTube / Lovi)

/// Colour: fifteen-minute chapters, each with its own hue, as a gapped YouTube
/// chapter bar above a snapping Lovi-style card carousel.
struct VideoExperimentChaptersView: View {
    let context: VideoExperimentDesignContext
    @State private var focusedChapter: Int?
    @State private var followsPlayback = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var chapters: VideoExperimentTimeline {
        let length: TimeInterval = context.duration >= 45 * 60 ? 15 * 60 : max(60, context.duration / 4)
        return VideoExperimentTimeline(duration: context.duration, sectionDuration: length)
    }
    private var activeChapter: Int? { chapters.sectionIndex(at: context.currentTime) }

    private func hue(_ index: Int) -> Color {
        MixSpectrum.color(at: chapters.sections.count > 1 ? Double(index) / Double(chapters.sections.count - 1) : 0)
    }

    var body: some View {
        GeometryReader { geometry in
            let cardWidth = min(360, geometry.size.width * 0.76)
            let cardHeight = min(cardWidth * 0.9, max(80, geometry.size.height - 130))
            let accent = hue(activeChapter ?? 0)

            VStack(spacing: 18) {
                chapterBar
                    .frame(height: 30)
                    .padding(.horizontal, 16)
                    .padding(.top, 14)

                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(chapters.sections) { chapter in
                            chapterCard(chapter, width: cardWidth, height: cardHeight)
                                .id(chapter.id)
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.vertical, 18)
                }
                .contentMargins(.horizontal, max(16, (geometry.size.width - cardWidth) / 2), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $focusedChapter, anchor: .center)
                .scrollIndicators(.hidden)
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { followsPlayback = false }
                }
                .frame(height: cardHeight + 36)

                if !followsPlayback {
                    Button {
                        followsPlayback = true
                        withAnimation(animation) { focusedChapter = activeChapter }
                    } label: {
                        Label("Show playing chapter", systemImage: "scope")
                            .labelStyle(.iconOnly)
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 64, height: 40)
                            .background(accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .transition(.scale.combined(with: .opacity))
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background {
                LinearGradient(colors: [accent.opacity(0.35), Color.black], startPoint: .top, endPoint: .bottom)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: activeChapter)
            }
        }
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .onAppear { focusedChapter = activeChapter }
        .onChange(of: activeChapter) { _, chapter in
            guard followsPlayback, let chapter else { return }
            chapterLog.debug("Chapter advanced to \(chapter, privacy: .public)")
            withAnimation(animation) { focusedChapter = chapter }
        }
        .sensoryFeedback(.selection, trigger: activeChapter)
        .accessibilityIdentifier("experiment.chapters")
    }

    private var animation: Animation? { reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.15) }

    private var chapterBar: some View {
        GeometryReader { geometry in
            let gap: CGFloat = 4
            let count = CGFloat(max(1, chapters.sections.count))
            let unit = (geometry.size.width - gap * (count - 1)) / CGFloat(max(1, context.duration))
            HStack(spacing: gap) {
                ForEach(chapters.sections) { chapter in
                    let isActive = chapter.id == activeChapter
                    let fill = chapter.end <= context.currentTime ? 1 : chapter.fraction(at: context.currentTime)
                    ZStack(alignment: .leading) {
                        Capsule().fill(hue(chapter.id).opacity(0.25))
                        Capsule().fill(hue(chapter.id))
                            .frame(width: max(0, CGFloat(chapter.duration) * unit * fill))
                            .shadow(color: isActive ? hue(chapter.id) : .clear, radius: 6)
                    }
                    .frame(width: max(2, CGFloat(chapter.duration) * unit), height: isActive ? 14 : 7)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        let width = max(1, CGFloat(chapter.duration) * unit)
                        followsPlayback = true
                        context.onSeek(chapter.timestamp(atFraction: Double(location.x / width)))
                    }
                    .overlay {
                        ForEach(context.bookmarks.filter { chapters.sectionIndex(at: $0.timestamp) == chapter.id }) { bookmark in
                            Circle().fill(.white)
                                .frame(width: 7, height: 7)
                                .position(x: CGFloat(chapter.fraction(at: bookmark.timestamp)) * max(1, CGFloat(chapter.duration) * unit),
                                          y: geometry.size.height / 2)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.3), value: activeChapter)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Chapters")
        .accessibilityValue("Chapter \((activeChapter ?? 0) + 1) of \(chapters.sections.count)")
        .accessibilityAdjustableAction { direction in
            let target = min(max((activeChapter ?? 0) + (direction == .increment ? 1 : -1), 0), chapters.sections.count - 1)
            context.onSeek(chapters.sections[target].start)
        }
    }

    private func chapterCard(_ chapter: VideoExperimentTimeline.Section, width: CGFloat, height: CGFloat) -> some View {
        let isActive = chapter.id == activeChapter
        let color = hue(chapter.id)
        let hearts = context.bookmarks.filter { chapters.sectionIndex(at: $0.timestamp) == chapter.id }
        return Button {
            followsPlayback = true
            chapterLog.debug("Chapter card \(chapter.id, privacy: .public) selected")
            context.onSeek(chapter.start)
        } label: {
            VStack(spacing: 0) {
                VideoExperimentFrame(video: context.video, timestamp: min(chapter.start + 1, (chapter.start + chapter.end) / 2), contentMode: .fill)
                    .frame(height: height * 0.74)
                    .clipped()
                ZStack(alignment: .leading) {
                    color.opacity(isActive ? 1 : 0.55)
                    HStack(spacing: 6) {
                        if isActive {
                            EqualizerBars(color: .black)
                                .frame(width: 18, height: 14)
                        }
                        Spacer(minLength: 0)
                        ForEach(hearts.prefix(3)) { _ in
                            Image(systemName: "heart.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.black.opacity(0.75))
                        }
                    }
                    .padding(.horizontal, 12)
                    if isActive {
                        GeometryReader { g in
                            Rectangle().fill(.black.opacity(0.28))
                                .frame(width: g.size.width * chapter.fraction(at: context.currentTime))
                        }
                        .allowsHitTesting(false)
                    }
                }
                .frame(height: height * 0.26)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(isActive ? color : .white.opacity(0.08), lineWidth: isActive ? 3 : 1)
            }
            .shadow(color: isActive ? color.opacity(0.6) : .black.opacity(0.5), radius: isActive ? 24 : 10, y: 8)
            .scaleEffect(isActive || reduceMotion ? 1 : 0.92)
            .animation(reduceMotion ? nil : .spring(duration: 0.35), value: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Chapter \(chapter.id + 1), starting at \(Int(chapter.start / 60)) minutes")
        .accessibilityValue(isActive ? "Playing" : hearts.isEmpty ? "" : "\(hearts.count) favourites")
        .accessibilityIdentifier("experiment.chapters.card.\(chapter.id)")
        .contextMenu {
            ForEach(hearts) { bookmark in
                Button("Play favourite at \(experimentTimestamp(bookmark.timestamp))", systemImage: "heart.fill") { context.onSeek(bookmark.timestamp) }
                Button("Remove favourite at \(experimentTimestamp(bookmark.timestamp))", systemImage: "heart.slash", role: .destructive) { context.onDeleteBookmark(bookmark) }
            }
        }
    }
}

/// Small animated "now playing" bars; static under Reduce Motion.
struct EqualizerBars: View {
    var color: Color = .white
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 12, paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<3, id: \.self) { bar in
                    let level = reduceMotion ? 0.6 : 0.35 + 0.65 * abs(sin(t * (3.1 + Double(bar) * 1.7) + Double(bar)))
                    Capsule().fill(color)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .scaleEffect(x: 1, y: level, anchor: .bottom)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Moments (MasterClass / HBO Max key moments)

/// Colour: saved hearts become a gallery of key moments. A spectrum rail maps
/// every moment across the whole mix; rows carry the colour of their position.
struct VideoExperimentMomentsView: View {
    let context: VideoExperimentDesignContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var moments: [VideoBookmark] { context.bookmarks.sorted { $0.timestamp < $1.timestamp } }
    private var playingMoment: VideoBookmark? {
        moments.last { $0.timestamp <= context.currentTime + 1 && context.currentTime - $0.timestamp < 300 }
    }

    var body: some View {
        VStack(spacing: 14) {
            rail
                .frame(height: 44)
                .padding(.horizontal, 16)
                .padding(.top, 10)

            if moments.isEmpty {
                emptyState
            } else {
                HStack(spacing: 14) {
                    jumpButton(symbol: "chevron.left", label: "Previous moment",
                               target: moments.last { $0.timestamp < context.currentTime - 3 })
                    jumpButton(symbol: "chevron.right", label: "Next moment",
                               target: moments.first { $0.timestamp > context.currentTime + 1 })
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(moments) { moment in
                                row(moment).id(moment.id)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                    }
                    .onChange(of: playingMoment?.id) { _, id in
                        guard let id else { return }
                        withAnimation(reduceMotion ? nil : .smooth) { proxy.scrollTo(id, anchor: .center) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.06, green: 0.05, blue: 0.09))
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.selection, trigger: playingMoment?.id)
        .accessibilityIdentifier("experiment.moments")
    }

    private var rail: some View {
        GeometryReader { geometry in
            let mapping = ExperimentScrubMapping(duration: context.duration, width: geometry.size.width, inset: 10)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(LinearGradient(colors: (0...6).map { MixSpectrum.color(at: Double($0) / 6) },
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: 8)
                    .opacity(0.9)
                Rectangle().fill(.black.opacity(0.55))
                    .frame(width: max(0, geometry.size.width - mapping.x(for: context.currentTime)), height: 8)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                ForEach(moments) { moment in
                    Button { context.onSeek(moment.timestamp) } label: {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(MixSpectrum.color(for: moment.timestamp, duration: context.duration))
                            .padding(5)
                            .background(Circle().fill(.black))
                            .overlay(Circle().strokeBorder(.white.opacity(playingMoment?.id == moment.id ? 1 : 0.2), lineWidth: 1.5))
                            .frame(width: 30, height: 44)
                    }
                    .buttonStyle(.plain)
                    .offset(x: mapping.x(for: moment.timestamp) - 15)
                    .accessibilityLabel("Favourite at \(experimentTimestamp(moment.timestamp))")
                }
                Capsule().fill(.white)
                    .frame(width: 4, height: 26)
                    .offset(x: mapping.x(for: context.currentTime) - 2)
                    .allowsHitTesting(false)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 0)
            ZStack {
                ForEach(0..<3, id: \.self) { ring in
                    Circle()
                        .strokeBorder(MixSpectrum.color(at: Double(ring) / 3).opacity(0.5), lineWidth: 2)
                        .frame(width: 70 + CGFloat(ring) * 34, height: 70 + CGFloat(ring) * 34)
                }
                Image(systemName: "heart.fill")
                    .font(.system(size: 40, weight: .bold))
                    .foregroundStyle(LinearGradient(colors: [MixSpectrum.color(at: 0), MixSpectrum.color(at: 0.9)],
                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                    .symbolEffect(.pulse, isActive: !reduceMotion)
            }
            Text("Heart a moment and it lands here")
                .font(.title3.weight(.bold))
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
    }

    private func row(_ moment: VideoBookmark) -> some View {
        let color = MixSpectrum.color(for: moment.timestamp, duration: context.duration)
        let isPlaying = playingMoment?.id == moment.id
        let position = context.duration > 0 ? moment.timestamp / context.duration : 0
        return Button {
            chapterLog.debug("Moment selected at \(moment.timestamp, privacy: .public)s")
            context.onSeek(moment.timestamp)
        } label: {
            HStack(spacing: 14) {
                VideoExperimentFrame(video: context.video, timestamp: moment.timestamp, contentMode: .fill)
                    .frame(width: 128, height: 76)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        if isPlaying {
                            EqualizerBars()
                                .frame(width: 16, height: 14)
                                .padding(8)
                        }
                    }
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(color)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(.white.opacity(0.12))
                            Capsule().fill(color).frame(width: max(6, g.size.width * position))
                        }
                    }
                    .frame(height: 5)
                }
                Spacer(minLength: 0)
                Image(systemName: isPlaying ? "waveform" : "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(isPlaying ? color : .white.opacity(0.6))
                    .symbolEffect(.variableColor.iterative, isActive: isPlaying && !reduceMotion)
                    .frame(width: 36)
            }
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [color.opacity(isPlaying ? 0.45 : 0.18), .white.opacity(0.03)],
                                         startPoint: .leading, endPoint: .trailing))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(isPlaying ? color : .white.opacity(0.06), lineWidth: isPlaying ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Favourite at \(experimentTimestamp(moment.timestamp))")
        .accessibilityValue(isPlaying ? "Playing" : "")
        .accessibilityActions {
            Button("Remove favourite") { context.onDeleteBookmark(moment) }
        }
        .contextMenu {
            Button("Remove favourite", systemImage: "heart.slash", role: .destructive) { context.onDeleteBookmark(moment) }
        }
        .accessibilityIdentifier("experiment.moments.row.\(moment.id)")
    }

    private func jumpButton(symbol: String, label: String, target: VideoBookmark?) -> some View {
        Button {
            if let target { context.onSeek(target.timestamp) }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .heavy))
                .foregroundStyle(.black)
                .frame(width: 72, height: 40)
                .background(target.map { MixSpectrum.color(for: $0.timestamp, duration: context.duration) } ?? .gray.opacity(0.4),
                            in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(target == nil)
        .accessibilityLabel(label)
    }
}
