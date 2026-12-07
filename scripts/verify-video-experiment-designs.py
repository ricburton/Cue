#!/usr/bin/env python3
"""Source-backed pure math checks; does not launch or control any UI."""
from pathlib import Path
import hashlib
import subprocess

root = Path(__file__).resolve().parent.parent
timeline = root / 'Cue/VideoExperimentTimeline.swift'
ribbon = root / 'Cue/VideoExperimentRibbonView.swift'
focus = root / 'Cue/VideoExperimentFocusDesigns.swift'

def run(source):
    result = subprocess.run(['swift', '-'], input=source, text=True, capture_output=True)
    print(result.stdout, end='')
    if result.stderr:
        print(result.stderr, end='')
    if result.returncode:
        raise SystemExit(result.returncode)

for path in [timeline, ribbon, focus]:
    print(f'SHA256 {path.name} {hashlib.sha256(path.read_bytes()).hexdigest()}')

# These are the exact transforms used by Ribbon; assert its current dimensions
# so a future UI geometry change cannot silently keep testing stale constants.
ribbon_source = ribbon.read_text()
assert 'private let frameWidth: CGFloat = 164' in ribbon_source
assert 'private let gap: CGFloat = 6' in ribbon_source
assert 'section.fraction(at: timestamp) * frameWidth' in ribbon_source
assert 'section.timestamp(atFraction: (offset - CGFloat(index) * pitch) / frameWidth)' in ribbon_source
run(timeline.read_text() + r'''
var checks = 0
for duration in [0.25, 30.0, 300.0, 301.0, 599.5, 600.0, 7200.0, 7237.25] {
    let timeline = VideoExperimentTimeline(duration: duration, sectionDuration: 300)
    func offset(_ time: Double) -> Double {
        let section = timeline.section(at: time)!
        return Double(section.id) * 170 + section.fraction(at: time) * 164
    }
    func timestamp(_ x: Double) -> Double {
        let index = Int(min(Double(timeline.sections.count - 1), max(0, x / 170)))
        return timeline.sections[index].timestamp(atFraction: (x - Double(index) * 170) / 164)
    }
    for step in 0...1000 {
        let time = duration * Double(step) / 1000
        precondition(abs(timestamp(offset(time)) - time) < 0.00000001)
        checks += 1
    }
    for section in timeline.sections {
        if section.id < timeline.sections.count - 1 {
            for gapStep in 0...12 {
                let x = Double(section.id) * 170 + 164 + Double(gapStep) / 2
                precondition(abs(timestamp(x) - section.end) < 0.00000001)
                checks += 1
            }
        }
    }
    let contentEnd = Double(timeline.sections.count) * 164 + Double(timeline.sections.count - 1) * 6
    precondition(abs(timestamp(contentEnd) - duration) < 0.00000001)
    precondition(timestamp(-100) == 0)
    precondition(timestamp(contentEnd + 100) == duration)
    checks += 3
}
precondition(checks == 8682)
print("Ribbon mapping passed \(checks) checks: roundtrips, gaps, partial spans, overscroll, exact end")
''')

# Extract the actual pure production helper, not a copied implementation.
focus_source = focus.read_text()
navigation = focus_source[focus_source.index('nonisolated enum FocusDesignNavigation {'):]
run('import Foundation\n' + navigation + r'''
var checks = 0
let counts = [-1, 0, 1, 2, 3, 5, 10, 1000, Int.max]
let indices: [Int?] = [nil, Int.min, -1, 0, 1, 2, 999, Int.max]
for count in counts {
    for index in indices {
        let expected = count <= 0 ? nil : Optional(min(max(index ?? 0, 0), count - 1))
        let clamped = FocusDesignNavigation.clamp(index, count: count)
        precondition(clamped == expected)
        checks += 1
        let neighbours = FocusDesignNavigation.neighbours(of: index ?? 0, count: count)
        let expectedNeighbours: [Int] = expected.map { center in
            (-2...2).compactMap { delta in
                let value = center.addingReportingOverflow(delta)
                return !value.overflow && value.partialValue >= 0 && value.partialValue < count ? value.partialValue : nil
            }
        } ?? []
        precondition(neighbours == expectedNeighbours)
        checks += 1
        precondition(neighbours.count <= 5 && neighbours == neighbours.sorted() && Set(neighbours).count == neighbours.count && neighbours.allSatisfy { $0 >= 0 && $0 < count })
        checks += 1
    }
}
let gestures: [(CGFloat, CGFloat, CGFloat, Int)] = [
    (0, 0, 100, 0),
    (17, 100, 100, 0), (-17, -100, 100, 0),
    (18, 74, 100, 0), (-18, -74, 100, 0),
    (18, 75, 100, -1), (-18, -75, 100, 1),
    (49, 49, 100, 0), (-49, -49, 100, 0),
    (50, 0, 100, -1), (-50, 0, 100, 1),
    (30, -100, 100, 0), (-30, 100, 100, 0),
    (30, 100, 100, -1), (-30, -100, 100, 1),
    (100, -100, 100, -1), (-100, 100, 100, 1),
    (23, 23, 44, 0), (24, 24, 44, -1), (-24, -24, 44, 1),
    (63, 63, 1000, 0), (64, 64, 1000, -1), (-64, -64, 1000, 1),
    (.nan, 100, 100, 0), (100, .nan, 100, 0),
    (.infinity, 100, 100, 0), (100, .infinity, 100, 0),
    (100, 100, .nan, 0), (100, 100, .infinity, 0),
    (100, 100, 0, 0), (100, 100, -1, 0), (-.infinity, -100, 100, 0)
]
precondition(gestures.count == 32)
for (translation, prediction, step, expected) in gestures {
    precondition(FocusDesignNavigation.committedDirection(translation: translation, predictedTranslation: prediction, step: step) == expected)
    checks += 1
}
precondition(checks == 248)
print("Focus/Stack navigation passed \(checks) checks: 216 bounds/window assertions and 32 gesture cases")
''')
