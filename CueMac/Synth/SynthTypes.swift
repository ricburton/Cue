//
//  SynthTypes.swift
//  CueMac
//
//  Values shared by the synth engine, renderer and harness.
//

import Foundation
import OSLog
import simd

let synthLog = Logger(subsystem: "Cue.Mac", category: "Synth")

/// Mirrors `SynthUniforms` in SynthShared.h. Only SIMD4<Float> fields, so Swift and Metal layouts match.
nonisolated struct SynthUniforms {
    var time = SIMD4<Float>.zero
    var res = SIMD4<Float>.zero
    var audio = SIMD4<Float>.zero
    var hits = SIMD4<Float>.zero
    var beat = SIMD4<Float>.zero
    var flow = SIMD4<Float>.zero
    var tone = SIMD4<Float>.zero
    var misc = SIMD4<Float>.zero
    var hist = SIMD4<Float>.zero
    var extra = SIMD4<Float>.zero
}

nonisolated struct SynthTransitionUniforms {
    var a = SIMD4<Float>.zero
    var b = SIMD4<Float>.zero
}

nonisolated struct SynthPostUniforms {
    var a = SIMD4<Float>.zero
    var b = SIMD4<Float>.zero
    var c = SIMD4<Float>.zero
}

/// Mirrors `SynthParticle` in SynthCore.metal (32 bytes).
nonisolated struct SynthParticle {
    var pos = SIMD2<Float>.zero
    var vel = SIMD2<Float>.zero
    var life: Float = 0
    var seed: Float = 0
    var age: Float = 0
    var heat: Float = 0
}

nonisolated enum SynthSlots {
    static let paletteCount = 8
    static let spectrumBins = 64
    static let waveCount = 256
    static var signalCount: Int { spectrumBins + waveCount }
    /// Spectrum history depth (rows) and how fast it scrolls.
    static let historyRows = 256
    static let historyRate: Double = 30
    static let particleCount = 120_000
}

/// One analysis snapshot: everything a visual can react to.
nonisolated struct SynthFeatures {
    var level: Float = 0
    var bass: Float = 0
    var mid: Float = 0
    var high: Float = 0
    var kick: Float = 0
    var snare: Float = 0
    var hat: Float = 0
    var onset: Float = 0
    var beatPhase: Float = 0
    var barPhase: Float = 0
    var beatIndex: Double = 0
    var bpm: Float = 120
    var energy: Float = 0
    var build: Float = 0
    var drop: Float = 0
    var brightness: Float = 0
    var confidence: Float = 0
    var flux: Float = 0
    var silence: Float = 1
    var isLive = false
    var spectrum = [Float](repeating: 0, count: SynthSlots.spectrumBins)
    var wave = [Float](repeating: 0, count: SynthSlots.waveCount)

    /// Events since the previous snapshot.
    var kickFired = false
    var dropFired = false
    var beatsElapsed = 0

    var bar: Double { beatIndex / 4 }
}

/// Deterministic randomness: the same mix always gets the same colours and order.
nonisolated struct SynthRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    init(string: String, salt: UInt64 = 0) {
        self.init(seed: SynthRandom.fnv1a(string) ^ salt)
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func float() -> Float { Float(unit()) }
    mutating func int(_ upper: Int) -> Int { upper <= 1 ? 0 : Int(next() % UInt64(upper)) }

    mutating func shuffled<T>(_ items: [T]) -> [T] {
        var result = items
        guard result.count > 1 else { return result }
        for i in stride(from: result.count - 1, to: 0, by: -1) {
            result.swapAt(i, int(i + 1))
        }
        return result
    }

    static func fnv1a(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01B3
        }
        return hash
    }
}

extension SIMD4 where Scalar == Float {
    /// sRGB hex like 0xFF4F1F.
    nonisolated init(hex: UInt32) {
        self.init(Float((hex >> 16) & 0xFF) / 255, Float((hex >> 8) & 0xFF) / 255, Float(hex & 0xFF) / 255, 1)
    }
}
