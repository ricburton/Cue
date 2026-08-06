//
//  AudioAnalyzer.swift
//  Cue
//
//  Audio analysis for visualizations using simulated data
//  Creates responsive, music-like visualizations
//

import Foundation
import Accelerate
import Combine

@MainActor
class AudioAnalyzer: ObservableObject {
    // Published data for visualizers
    @Published var frequencyBands: [Float] = Array(repeating: 0, count: 32)
    @Published var amplitude: Float = 0
    @Published var bassLevel: Float = 0
    @Published var midLevel: Float = 0
    @Published var trebleLevel: Float = 0
    @Published var waveformSamples: [Float] = Array(repeating: 0, count: 64)

    // Animation state
    private var phase: Double = 0
    private var beatPhase: Double = 0
    private var dropPhase: Double = 0
    private var isActive = false

    // More responsive smoothing
    private let smoothingFactor: Float = 0.5  // Faster response

    // Beat detection simulation
    private var beatIntensity: Float = 1.0

    init() {
        // Initialize with zeros
    }

    // MARK: - Update (called from player's time observer)

    func update() {
        isActive = true
        phase += 0.08  // Faster animation
        beatPhase += 0.12
        dropPhase += 0.03

        // Generate simulated audio data based on time
        generateSimulatedData()
    }

    func stop() {
        isActive = false
        // Fade out quickly
        for i in 0..<frequencyBands.count {
            frequencyBands[i] *= 0.85
        }
        amplitude *= 0.85
        bassLevel *= 0.85
        midLevel *= 0.85
        trebleLevel *= 0.85
    }

    // MARK: - Simulated Data Generation

    private func generateSimulatedData() {
        // More dynamic beat simulation with drops
        let mainBeat = pow((sin(beatPhase * 2) + 1) / 2, 1.5)
        let subBeat = pow((sin(beatPhase * 4) + 1) / 2, 2.0)
        let drop = sin(dropPhase) > 0.9 ? Float(1.5) : Float(1.0)  // Occasional intensity spikes

        // Simulate beat detection with random intensification
        if beatPhase.truncatingRemainder(dividingBy: .pi) < 0.1 {
            beatIntensity = Float.random(in: 0.7...1.3)
        }

        // Generate frequency bands with more pronounced characteristics
        for i in 0..<frequencyBands.count {
            let bandFreq = Float(i) / Float(frequencyBands.count)

            // Enhanced bass (low frequencies) - strong pulse
            let bassWeight = max(0, 1 - bandFreq * 2.5)
            let bassComponent = bassWeight * Float(mainBeat) * 0.95 * beatIntensity * drop

            // Mid frequencies - melodic variation
            let midWeight = 1 - abs(bandFreq - 0.4) * 2.5
            let midComponent = max(0, midWeight) * sin(Float(phase) * (3 + bandFreq * 4)) * 0.5

            // Treble (high frequencies) - crisp sparkle
            let trebleWeight = max(0, bandFreq - 0.5) * 2
            let trebleComponent = trebleWeight * Float.random(in: 0.2...0.7) * Float(subBeat) * 1.2

            // Combine with more dynamic range
            var value = bassComponent + midComponent + trebleComponent
            value *= Float.random(in: 0.85...1.15)  // More variation
            value = max(0, min(1, value))

            // Faster, more responsive smoothing
            frequencyBands[i] = frequencyBands[i] * (1 - smoothingFactor) + value * smoothingFactor
        }

        // Calculate overall levels with boosted response
        let bandCount = frequencyBands.count
        bassLevel = frequencyBands[0..<bandCount/3].reduce(0, +) / Float(bandCount/3) * 1.3
        midLevel = frequencyBands[bandCount/3..<2*bandCount/3].reduce(0, +) / Float(bandCount/3) * 1.2
        trebleLevel = frequencyBands[2*bandCount/3..<bandCount].reduce(0, +) / Float(bandCount/3) * 1.4
        amplitude = (bassLevel * 1.2 + midLevel + trebleLevel * 0.8) / 3

        // Clamp levels
        bassLevel = min(1, bassLevel)
        midLevel = min(1, midLevel)
        trebleLevel = min(1, trebleLevel)
        amplitude = min(1, amplitude)

        // Generate more dynamic waveform
        for i in 0..<waveformSamples.count {
            let t = Float(i) / Float(waveformSamples.count)
            let mainWave = sin(Float(phase) * 12 + t * .pi * 6) * amplitude
            let subWave = sin(Float(phase) * 8 + t * .pi * 3) * bassLevel * 0.5
            let noise = Float.random(in: -0.15...0.15) * trebleLevel
            waveformSamples[i] = waveformSamples[i] * 0.6 + (mainWave + subWave + noise) * 0.4
        }
    }

    // MARK: - Convenience

    var normalizedBass: CGFloat {
        CGFloat(bassLevel)
    }

    var normalizedMid: CGFloat {
        CGFloat(midLevel)
    }

    var normalizedTreble: CGFloat {
        CGFloat(trebleLevel)
    }

    var normalizedAmplitude: CGFloat {
        CGFloat(amplitude)
    }
}
