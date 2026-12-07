//
//  AudioAnalyzer.swift
//  Cue
//
//  Real-time audio analysis for visualizations using FFT
//  Analyzes actual audio from AVPlayer for responsive visualizations
//

import Foundation
import AVFoundation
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

    // FFT setup
    private var fftSetup: vDSP_DFT_Setup?
    private let fftSize = 1024
    private var realBuffer: [Float] = []
    private var imagBuffer: [Float] = []
    private var magnitudes: [Float] = []

    // Audio engine for real analysis
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isRealAnalysisActive = false

    // Fallback animation state (when real audio not available)
    private var phase: Double = 0
    private var beatPhase: Double = 0
    private var dropPhase: Double = 0
    private var isActive = false
    private var useSimulation = true

    // Smoothing
    private let smoothingFactor: Float = 0.4
    private var beatIntensity: Float = 1.0

    init() {
        setupFFT()
    }

    deinit {
        if let fftSetup { vDSP_DFT_DestroySetup(fftSetup) }
    }

    // MARK: - FFT Setup

    private func setupFFT() {
        fftSetup = vDSP_DFT_zop_CreateSetup(
            nil,
            vDSP_Length(fftSize),
            .FORWARD
        )
        realBuffer = [Float](repeating: 0, count: fftSize)
        imagBuffer = [Float](repeating: 0, count: fftSize)
        magnitudes = [Float](repeating: 0, count: fftSize / 2)
    }

    // MARK: - Process Real Audio Buffer

    func processAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameCount = Int(buffer.frameLength)

        // Copy samples to real buffer
        let sampleCount = min(frameCount, fftSize)
        for i in 0..<sampleCount {
            realBuffer[i] = channelData[i]
        }

        // Zero pad if needed
        if sampleCount < fftSize {
            for i in sampleCount..<fftSize {
                realBuffer[i] = 0
            }
        }

        // Apply Hann window
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        vDSP_vmul(realBuffer, 1, window, 1, &realBuffer, 1, vDSP_Length(fftSize))

        // Zero imaginary buffer
        imagBuffer = [Float](repeating: 0, count: fftSize)

        // Perform FFT
        guard let fftSetup = fftSetup else { return }
        var realOut = [Float](repeating: 0, count: fftSize)
        var imagOut = [Float](repeating: 0, count: fftSize)

        vDSP_DFT_Execute(fftSetup, realBuffer, imagBuffer, &realOut, &imagOut)

        // Calculate magnitudes
        var complex = DSPSplitComplex(realp: &realOut, imagp: &imagOut)
        vDSP_zvabs(&complex, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))

        // Convert to dB and normalize
        var minDb: Float = -80
        var multiplier: Float = 1.0 / 80.0
        vDSP_vdbcon(magnitudes, 1, &minDb, &magnitudes, 1, vDSP_Length(fftSize / 2), 0)
        vDSP_vsmul(magnitudes, 1, &multiplier, &magnitudes, 1, vDSP_Length(fftSize / 2))

        // Clamp to 0-1
        for i in 0..<magnitudes.count {
            magnitudes[i] = max(0, min(1, magnitudes[i] + 1))
        }

        // Update on main thread
        Task { @MainActor in
            self.updateFromFFT()
        }
    }

    private func updateFromFFT() {
        useSimulation = false
        isActive = true
        // Work on copies: writing @Published arrays element by element sent ~100 change
        // notifications per update, each redrawing every observer.
        var frequencyBands = self.frequencyBands
        var waveformSamples = self.waveformSamples
        defer {
            self.frequencyBands = frequencyBands
            self.waveformSamples = waveformSamples
        }

        // Map FFT bins to frequency bands (logarithmic scale)
        let binCount = magnitudes.count
        for i in 0..<frequencyBands.count {
            let lowBin = Int(pow(Float(binCount), Float(i) / Float(frequencyBands.count)))
            let highBin = Int(pow(Float(binCount), Float(i + 1) / Float(frequencyBands.count)))

            var sum: Float = 0
            let range = max(1, highBin - lowBin)
            for bin in lowBin..<min(highBin, binCount) {
                sum += magnitudes[bin]
            }
            let value = sum / Float(range)

            // Smooth the value
            frequencyBands[i] = frequencyBands[i] * (1 - smoothingFactor) + value * smoothingFactor
        }

        // Calculate levels
        let bandCount = frequencyBands.count
        bassLevel = frequencyBands[0..<bandCount/3].reduce(0, +) / Float(bandCount/3)
        midLevel = frequencyBands[bandCount/3..<2*bandCount/3].reduce(0, +) / Float(bandCount/3)
        trebleLevel = frequencyBands[2*bandCount/3..<bandCount].reduce(0, +) / Float(bandCount/3)
        amplitude = (bassLevel + midLevel + trebleLevel) / 3

        // Update waveform from real buffer
        let step = fftSize / waveformSamples.count
        for i in 0..<waveformSamples.count {
            waveformSamples[i] = waveformSamples[i] * 0.7 + realBuffer[i * step] * 0.3
        }
    }

    // MARK: - Fallback Simulation Update

    func update() {
        if !useSimulation { return }

        isActive = true
        phase += 0.08
        beatPhase += 0.12
        dropPhase += 0.03

        generateSimulatedData()
    }

    func stop() {
        isActive = false
        useSimulation = true

        // Fade out
        for i in 0..<frequencyBands.count {
            frequencyBands[i] *= 0.85
        }
        amplitude *= 0.85
        bassLevel *= 0.85
        midLevel *= 0.85
        trebleLevel *= 0.85
    }

    // MARK: - Simulated Data (fallback)

    private func generateSimulatedData() {
        var frequencyBands = self.frequencyBands
        var waveformSamples = self.waveformSamples
        defer {
            self.frequencyBands = frequencyBands
            self.waveformSamples = waveformSamples
        }
        let mainBeat = pow((sin(beatPhase * 2) + 1) / 2, 1.5)
        let subBeat = pow((sin(beatPhase * 4) + 1) / 2, 2.0)
        let drop = sin(dropPhase) > 0.9 ? Float(1.5) : Float(1.0)

        if beatPhase.truncatingRemainder(dividingBy: .pi) < 0.1 {
            beatIntensity = Float.random(in: 0.7...1.3)
        }

        for i in 0..<frequencyBands.count {
            let bandFreq = Float(i) / Float(frequencyBands.count)

            let bassWeight = max(0, 1 - bandFreq * 2.5)
            let bassComponent = bassWeight * Float(mainBeat) * 0.95 * beatIntensity * drop

            let midWeight = 1 - abs(bandFreq - 0.4) * 2.5
            let midComponent = max(0, midWeight) * sin(Float(phase) * (3 + bandFreq * 4)) * 0.5

            let trebleWeight = max(0, bandFreq - 0.5) * 2
            let trebleComponent = trebleWeight * Float.random(in: 0.2...0.7) * Float(subBeat) * 1.2

            var value = bassComponent + midComponent + trebleComponent
            value *= Float.random(in: 0.85...1.15)
            value = max(0, min(1, value))

            frequencyBands[i] = frequencyBands[i] * (1 - smoothingFactor) + value * smoothingFactor
        }

        let bandCount = frequencyBands.count
        bassLevel = min(1, frequencyBands[0..<bandCount/3].reduce(0, +) / Float(bandCount/3) * 1.3)
        midLevel = min(1, frequencyBands[bandCount/3..<2*bandCount/3].reduce(0, +) / Float(bandCount/3) * 1.2)
        trebleLevel = min(1, frequencyBands[2*bandCount/3..<bandCount].reduce(0, +) / Float(bandCount/3) * 1.4)
        amplitude = min(1, (bassLevel * 1.2 + midLevel + trebleLevel * 0.8) / 3)

        for i in 0..<waveformSamples.count {
            let t = Float(i) / Float(waveformSamples.count)
            let mainWave = sin(Float(phase) * 12 + t * .pi * 6) * amplitude
            let subWave = sin(Float(phase) * 8 + t * .pi * 3) * bassLevel * 0.5
            let noise = Float.random(in: -0.15...0.15) * trebleLevel
            waveformSamples[i] = waveformSamples[i] * 0.6 + (mainWave + subWave + noise) * 0.4
        }
    }

    // MARK: - Convenience

    var normalizedBass: CGFloat { CGFloat(bassLevel) }
    var normalizedMid: CGFloat { CGFloat(midLevel) }
    var normalizedTreble: CGFloat { CGFloat(trebleLevel) }
    var normalizedAmplitude: CGFloat { CGFloat(amplitude) }
}
