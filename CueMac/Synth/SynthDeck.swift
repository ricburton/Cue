//
//  SynthDeck.swift
//  CueMac
//
//  Which visual is showing. The listener flicks through the deck by hand; with
//  auto-cycle on, the deck also moves on by itself every phrase or so and when
//  a drop lands.
//

import Foundation

nonisolated struct SynthTransition {
    var from: Int
    var start: Double
    var duration: Double
    var fromStart: Double
    var fromStartBeat: Double
    var fromVariant: Float

    func progress(at time: Double) -> Double { duration > 0 ? min(1, max(0, (time - start) / duration)) : 1 }
}

@MainActor
final class SynthDeck {
    let visuals: [SynthVisual]
    private(set) var current = 0
    private(set) var started: Double = 0
    private(set) var startedBeat: Double = 0
    private(set) var variant: Float = 0
    private(set) var transition: SynthTransition?
    var autoCycle = false

    private var rng = SynthRandom(seed: 1)
    private var order: [Int] = []
    private var orderCursor = 0
    private var plannedBars: Double = 32
    private var plannedSeconds: Double = 60
    private var lastBarPhase: Float = 0
    private var lastBeatIndex: Double?
    /// The visual's beat base is taken from the first features seen after it starts.
    private var needsBeatAnchor = true

    init(visuals: [SynthVisual] = SynthVisuals.all) {
        self.visuals = visuals
    }

    var currentVisual: SynthVisual { visuals[current] }

    /// New mix: reshuffle the auto-cycle order from the mix's seed.
    func reseed(_ seed: UInt64) {
        rng = SynthRandom(seed: seed ^ 0xD1_4EC7)
        order = rng.shuffled(Array(visuals.indices))
        orderCursor = 0
    }

    /// Shows a visual (crossfading from the current one unless `cut`).
    func select(_ index: Int, time: Double, cut: Bool = false) {
        let index = min(max(index, 0), visuals.count - 1)
        guard index != current || cut else { return }
        if !cut {
            // If this interrupts a crossfade that still mostly shows the outgoing visual, keep fading from it.
            var from = current, fromStart = started, fromBeat = startedBeat, fromVariant = variant
            if let t = transition, t.progress(at: time) < 0.5 {
                from = t.from
                fromStart = t.fromStart
                fromBeat = t.fromStartBeat
                fromVariant = t.fromVariant
            }
            transition = SynthTransition(from: from, start: time, duration: 0.6, fromStart: fromStart,
                                         fromStartBeat: fromBeat, fromVariant: fromVariant)
        } else {
            transition = nil
        }
        current = index
        started = time
        needsBeatAnchor = true
        variant = rng.float()
        plannedBars = [16, 32, 32][rng.int(3)]
        plannedSeconds = 45 + rng.unit() * 30
        synthLog.info("Visual → \(self.visuals[index].name)")
    }

    func step(_ delta: Int, time: Double) {
        let count = visuals.count
        select(((current + delta) % count + count) % count, time: time)
    }

    /// Advances crossfades and auto-cycle. Returns true when the visual changed this frame.
    @discardableResult
    func update(time: Double, features f: SynthFeatures) -> Bool {
        if needsBeatAnchor {
            startedBeat = f.beatIndex
            needsBeatAnchor = false
        } else if let last = lastBeatIndex {
            // Keep the bar count continuous across any jump in the beat source.
            let jump = f.beatIndex - last
            if jump < 0 || jump > 4 {
                startedBeat += jump
                lastBarPhase = f.barPhase
            }
        }
        lastBeatIndex = f.beatIndex
        defer { lastBarPhase = f.barPhase }
        if let t = transition, t.progress(at: time) >= 1 { transition = nil }
        guard autoCycle, transition == nil, visuals.count > 1 else { return false }

        let elapsed = time - started
        let bars = (f.beatIndex - startedBeat) / 4
        let barStarted = f.barPhase < lastBarPhase - 0.5
        let due: Bool
        if f.confidence >= 0.35 {
            due = (f.dropFired && bars >= 8) || (barStarted && bars >= plannedBars - 0.5) || elapsed > plannedSeconds * 2
        } else {
            due = elapsed >= plannedSeconds
        }
        guard due else { return false }
        if order.isEmpty { reseed(1) }
        var next = order[orderCursor % order.count]
        orderCursor += 1
        if next == current {
            next = order[orderCursor % order.count]
            orderCursor += 1
        }
        select(next, time: time)
        return true
    }
}
