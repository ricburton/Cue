// Run from the repository root:
// xcrun swiftc -swift-version 6 -default-isolation MainActor \
//   Cue/VideoExperimentTimeline.swift scripts/verify-video-experiment.swift \
//   -o /tmp/cue-video-experiment-verify && /tmp/cue-video-experiment-verify

import Foundation

@main
struct VerifyVideoExperiment {
    static func main() async {
        // Exercise the model outside MainActor even when the app defaults to it.
        let checks = await Task.detached { verify() }.value
        print("Video experiment timeline: \(checks) checks passed")
    }

    nonisolated static func verify() -> Int {
        var checks = 0

        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }

        func close(_ actual: Double, _ expected: Double, _ message: String) {
            expect(abs(actual - expected) < 0.000_001, message)
        }

        for (duration, expectedCount) in [(3600.0, 12), (14_400, 48), (3678.85, 13), (299.0, 1), (300.0, 1), (300.25, 2)] {
            let tiles = VideoExperimentTimeline(duration: duration, sectionDuration: 300)
            expect(tiles.sections.count == expectedCount, "Five-minute image tile count")
            expect(tiles.sections.last?.end == duration, "Five-minute tiles include final partial")
            for tile in tiles.sections {
                expect(tile.duration > 0 && tile.duration <= 300, "Every tile covers at most five minutes")
                expect(tiles.sectionIndex(at: tile.start) == tile.id, "Tile boundaries map to following tile")
                close(tile.timestamp(atFraction: 0.5), (tile.start + tile.end) / 2, "Tile midpoint includes partial duration")
            }
        }
        let oracleTiles = VideoExperimentTimeline(duration: 3678.85, sectionDuration: 300)
        expect(oracleTiles.sectionIndex(at: 736) == 2, "First real sample favourite belongs in third tile")
        expect(oracleTiles.sectionIndex(at: 2206) == 7, "Second real sample favourite belongs in eighth tile")
        expect(VideoExperimentTimeline(duration: 3600, sectionDuration: 0).sections.isEmpty, "Invalid tile interval is safe")

        for duration in [0, -1, Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            let timeline = VideoExperimentTimeline(duration: duration)
            expect(timeline.duration == 0, "Invalid durations normalize to zero")
            expect(timeline.sections.isEmpty, "Invalid durations have no sections")
            expect(timeline.sectionIndex(at: 0) == nil, "Empty timelines have no active section")
            expect(timeline.section(at: 0) == nil, "Empty timelines have no row")
            expect(timeline.clampedTimestamp(42) == 0, "Empty timelines cannot seek")
        }

        for (duration, count) in [(0.25, 1), (359.5, 1), (360, 1), (360.25, 2), (720, 2), (721, 3), (36_017.5, 101)] {
            let timeline = VideoExperimentTimeline(duration: duration)
            expect(timeline.sections.count == count, "Six-minute section count for \(duration)")
            expect(timeline.sections.first?.start == 0, "Coverage begins at zero")
            expect(timeline.sections.last?.end == duration, "Coverage ends exactly at mix duration")
            expect(timeline.sectionIndex(at: duration) == count - 1, "Mix end belongs to final row")
            expect(timeline.sectionIndex(at: duration + 100) == count - 1, "Later times clamp to final row")
            expect(timeline.sectionIndex(at: -100) == 0, "Earlier times clamp to first row")

            for section in timeline.sections {
                expect(section.id == section.index, "Stable section identity")
                expect(section.duration > 0 && section.duration <= 360, "Positive duration of at most six minutes")
                expect(timeline.sectionIndex(at: section.start) == section.index, "Exact boundary belongs to new row")
                expect(timeline.section(at: section.start) == section, "Section lookup agrees with index lookup")
                close(section.fraction(at: section.start), 0, "Progress starts at leading edge")
                close(section.fraction(at: section.end), 1, "Progress ends at trailing edge")
                close(section.timestamp(atFraction: 0), section.start, "Leading-edge seek")
                close(section.timestamp(atFraction: 1), section.end, "Trailing-edge seek")

                if section.index < count - 1 {
                    expect(section.duration == 360, "Every full row is exactly six minutes")
                    expect(section.end == timeline.sections[section.index + 1].start, "No gaps or overlap")
                }

                for fraction in [0.0, 0.01, 0.25, 0.5, 0.75, 0.99, 1.0] {
                    let timestamp = section.timestamp(atFraction: fraction)
                    close(section.fraction(at: timestamp), fraction, "Seek and progress mapping round-trip")
                }
            }
        }

        let timeline = VideoExperimentTimeline(duration: 755)
        expect(timeline.sectionIndex(at: 359.999) == 0, "Time immediately before boundary stays in earlier row")
        expect(timeline.sectionIndex(at: 360) == 1, "Bookmark on boundary appears in next row")
        expect(timeline.sectionIndex(at: 720) == 2, "Final partial section begins at twelve minutes")
        expect(timeline.clampedTimestamp(.nan) == 0, "NaN timestamp is safe")
        expect(timeline.clampedTimestamp(.infinity) == 755, "Positive infinity clamps to end")
        expect(timeline.clampedTimestamp(-.infinity) == 0, "Negative infinity clamps to start")
        let partial = timeline.sections[2]
        close(partial.timestamp(atFraction: 0.5), 737.5, "Half-width seeks halfway through partial final row")
        close(partial.fraction(at: 737.5), 0.5, "Final-row bookmark uses actual remaining duration")
        for fraction in [-Double.infinity, -1, Double.nan] {
            expect(partial.timestamp(atFraction: fraction) == 720, "Invalid/negative tap position clamps to row start")
        }
        for fraction in [1.1, Double.infinity] {
            expect(partial.timestamp(atFraction: fraction) == 755, "Tap after row clamps to row end")
        }
        expect(partial.fraction(at: -.infinity) == 0, "Progress before row clamps to zero")
        expect(partial.fraction(at: .nan) == 0, "Unknown progress is safe")
        expect(partial.fraction(at: .infinity) == 1, "Progress beyond row clamps to full")

        // A multi-year duration must remain constant-space and usable by a lazy UI.
        let longTimeline = VideoExperimentTimeline(duration: 360 * 1_000_000_000 + 42)
        expect(longTimeline.sections.count == 1_000_000_001, "Long timeline has accurate lazy count")
        expect(longTimeline.sections.last?.duration == 42, "Long timeline preserves final partial section")
        expect(longTimeline.sections[500_000_000].start == 180_000_000_000, "Long timeline supports direct row lookup")

        return checks
    }
}
