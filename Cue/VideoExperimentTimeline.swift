import Foundation

/// Whole-mix sections: five-minute tiles and the earlier six-minute row comparison.
nonisolated struct VideoExperimentTimeline: Sendable {
    static let sectionDuration: TimeInterval = 6 * 60

    let duration: TimeInterval
    let sections: Sections

    init(duration: TimeInterval, sectionDuration: TimeInterval = Self.sectionDuration) {
        let count = max(1, (duration / sectionDuration).rounded(.up))
        guard duration.isFinite, duration > 0, sectionDuration.isFinite, sectionDuration > 0, count < Double(Int.max) else {
            self.duration = 0
            self.sections = Sections(duration: 0, sectionDuration: Self.sectionDuration, count: 0)
            return
        }

        self.duration = duration
        self.sections = Sections(duration: duration, sectionDuration: sectionDuration, count: Int(count))
    }

    /// Unknown timestamps start at zero; infinities and out-of-range times clamp.
    func clampedTimestamp(_ timestamp: TimeInterval) -> TimeInterval {
        guard !timestamp.isNaN else { return 0 }
        return min(max(timestamp, 0), duration)
    }

    /// Internal boundaries belong to the following row; the mix end to the last.
    func sectionIndex(at timestamp: TimeInterval) -> Int? {
        guard !sections.isEmpty else { return nil }
        let timestamp = clampedTimestamp(timestamp)
        if timestamp >= duration { return sections.count - 1 }
        return min(Int(timestamp / sections.sectionDuration), sections.count - 1)
    }

    func section(at timestamp: TimeInterval) -> Section? {
        guard let index = sectionIndex(at: timestamp) else { return nil }
        return sections[index]
    }

    nonisolated struct Section: Identifiable, Equatable, Sendable {
        let index: Int
        let start: TimeInterval
        let end: TimeInterval

        var id: Int { index }
        var duration: TimeInterval { end - start }

        /// Progress and bookmark positions share the same mapping as seeking.
        func fraction(at timestamp: TimeInterval) -> Double {
            guard duration > 0, !timestamp.isNaN else { return 0 }
            return min(max((timestamp - start) / duration, 0), 1)
        }

        /// The entire width of a final partial row represents its actual duration.
        func timestamp(atFraction fraction: Double) -> TimeInterval {
            guard !fraction.isNaN else { return start }
            let fraction = min(max(fraction, 0), 1)
            return min(start + fraction * duration, end)
        }
    }

    /// Generates rows on demand, including for unusually long duration metadata.
    nonisolated struct Sections: RandomAccessCollection, Sendable {
        typealias Index = Int
        typealias Element = Section

        private let duration: TimeInterval
        let sectionDuration: TimeInterval
        let count: Int

        fileprivate init(duration: TimeInterval, sectionDuration: TimeInterval, count: Int) {
            self.duration = duration
            self.sectionDuration = sectionDuration
            self.count = count
        }

        var startIndex: Int { 0 }
        var endIndex: Int { count }

        subscript(index: Int) -> Section {
            precondition(index >= 0 && index < count, "Timeline section index is out of bounds")
            let start = Double(index) * sectionDuration
            let end = index == count - 1
                ? duration
                : Double(index + 1) * sectionDuration
            return Section(index: index, start: start, end: end)
        }
    }
}
