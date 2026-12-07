//
//  SynthScriptedAudio.swift
//  CueMac
//
//  A deterministic stand-in for analysis: a 16-bar club arrangement (groove,
//  build, drop, groove) or an ambient swell. The harness renders scenes against
//  it, and the live engine falls back to it when a mix has no tappable audio.
//

import Foundation

nonisolated enum SynthScriptedAudio {
    enum Mode: String { case club, ambient }

    static let clubBPM: Float = 124
    static var barSeconds: Double { 240 / Double(clubBPM) }
    /// The drop lands on bar 8 of every 16.
    static var dropTime: Double { barSeconds * 8 }

    static func features(at t: Double, mode: Mode, previous: SynthFeatures?) -> SynthFeatures {
        var f = mode == .club ? club(t) : ambient(t)
        f.isLive = false
        if let previous {
            f.beatsElapsed = max(0, Int(f.beatIndex) - Int(previous.beatIndex))
            // One kick per beat whenever the arrangement has a kick (not through the build).
            f.kickFired = f.beatsElapsed > 0 && f.kick > 0.5
            f.dropFired = f.drop > 0.97 && previous.drop < 0.97
        }
        return f
    }

    private static func club(_ t: Double) -> SynthFeatures {
        var f = SynthFeatures()
        let bpm = clubBPM
        let beatSeconds = 60 / Double(bpm)
        let beats = t / beatSeconds
        let beat = floor(beats)
        let phase = beats - beat
        let barInLoop = Int(beat / 4).quotientAndRemainder(dividingBy: 16).remainder
        let beatInBar = Int(beat).quotientAndRemainder(dividingBy: 4).remainder
        let sinceBeat = phase * beatSeconds

        let building = (4..<8).contains(barInLoop)
        let buildProgress = building ? (Double(barInLoop - 4) + (Double(beatInBar) + phase) / 4) / 4 : 0
        let dropped = barInLoop >= 8
        let loopStart = floor(t / (barSeconds * 16)) * barSeconds * 16
        let sinceDrop = t - loopStart - dropTime

        let kick = building ? 0 : exp(-sinceBeat / 0.13)
        let snare: Double = {
            if building {
                // Roll in stages (2, 4, 8, 16 hits per beat), each phase-continuous within its bar.
                let rate = pow(2, 1 + floor(3.999 * buildProgress))
                let beatsIntoBuild = buildProgress * 16
                let local = (beatsIntoBuild * rate).truncatingRemainder(dividingBy: 1) / rate * beatSeconds
                return exp(-local / 0.06) * (0.4 + 0.6 * buildProgress)
            }
            return beatInBar % 2 == 1 ? exp(-sinceBeat / 0.12) : 0
        }()
        let eighth = (beats * 2).truncatingRemainder(dividingBy: 2)
        let hatLocal = (eighth >= 1 ? eighth - 1 : eighth + 1) * beatSeconds / 2
        let hat = exp(-hatLocal / 0.05) * (dropped ? 1 : 0.7)

        f.bpm = bpm
        f.beatIndex = beat
        f.beatPhase = Float(phase)
        f.barPhase = Float((Double(beatInBar) + phase) / 4)
        f.kick = Float(kick)
        f.snare = Float(snare)
        f.hat = Float(hat)
        f.onset = Float(max(kick, snare, hat * 0.6))
        f.bass = Float(building ? 0.12 : (dropped ? 0.8 : 0.6) + 0.2 * kick)
        f.mid = Float(0.35 + 0.45 * snare + (building ? 0.2 * buildProgress : 0))
        f.high = Float(0.25 + 0.5 * hat + (building ? 0.45 * buildProgress : 0))
        f.level = Float(building ? 0.45 + 0.4 * buildProgress : (dropped ? 0.9 : 0.7) + 0.1 * kick)
        f.energy = Float(building ? 0.45 + 0.3 * buildProgress : (dropped ? 0.9 : 0.62))
        f.build = Float(buildProgress)
        f.drop = Float(dropped && sinceDrop >= 0 ? exp(-sinceDrop / 2.5) : 0)
        f.brightness = Float(0.35 + 0.25 * Double(f.high))
        f.confidence = 0.92
        f.flux = f.onset * 0.8
        f.silence = 0
        fillSignal(&f, t: t)
        return f
    }

    private static func ambient(_ t: Double) -> SynthFeatures {
        var f = SynthFeatures()
        let breathBPM: Float = 60
        let beats = t * Double(breathBPM) / 60
        let swell = 0.5 + 0.5 * sin(t * 2 * .pi / 14)
        let shimmer = 0.5 + 0.5 * sin(t * 2 * .pi / 3.3 + 1.2)
        f.bpm = breathBPM
        f.beatIndex = floor(beats)
        f.beatPhase = Float(beats - floor(beats))
        f.barPhase = Float((floor(beats).truncatingRemainder(dividingBy: 4) + beats - floor(beats)) / 4)
        f.kick = 0
        f.snare = 0
        f.hat = Float(max(0, sin(t * 7.1) * sin(t * 2.3)) * 0.3)
        f.onset = f.hat * 0.5
        f.bass = Float(0.2 + 0.2 * swell)
        f.mid = Float(0.3 + 0.25 * swell)
        f.high = Float(0.2 + 0.3 * shimmer)
        f.level = Float(0.35 + 0.3 * swell)
        f.energy = Float(0.18 + 0.12 * swell)
        f.build = 0
        f.drop = 0
        f.brightness = Float(0.3 + 0.2 * shimmer)
        f.confidence = 0.08
        f.flux = Float(0.1 * shimmer)
        f.silence = 0
        fillSignal(&f, t: t)
        return f
    }

    /// Plausible spectrum and waveform shaped by the current band levels and hits.
    private static func fillSignal(_ f: inout SynthFeatures, t: Double) {
        let bins = SynthSlots.spectrumBins
        for b in 0..<bins {
            let x = Double(b) / Double(bins - 1)
            let low = exp(-pow((x - 0.08) / 0.09, 2)) * Double(f.bass + 0.5 * f.kick)
            let mid = exp(-pow((x - 0.42) / 0.18, 2)) * Double(f.mid + 0.4 * f.snare)
            let high = exp(-pow((x - 0.8) / 0.16, 2)) * Double(f.high + 0.5 * f.hat)
            let wobble = 0.85 + 0.15 * sin(Double(b) * 1.7 + t * 3.1) * sin(Double(b) * 0.37 + t * 1.3)
            f.spectrum[b] = Float(min(1, (low + mid + high) * wobble))
        }
        let count = SynthSlots.waveCount
        for i in 0..<count {
            let tau = t + Double(i) / 44_100 * 4
            let kick = Double(f.kick) * sin(2 * .pi * 52 * tau)
            let body = Double(f.mid) * 0.5 * sin(2 * .pi * 220 * tau + sin(2 * .pi * 3 * tau))
            let air = Double(f.hat) * 0.4 * sin(2 * .pi * 3_100 * tau) * sin(Double(i) * 12.9898)
            f.wave[i] = Float(max(-1, min(1, kick + body + air)))
        }
    }
}
