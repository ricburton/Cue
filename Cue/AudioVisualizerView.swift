//
//  AudioVisualizerView.swift
//  Cue
//
//  Swipeable container for audio visualizers
//

import SwiftUI

struct AudioVisualizerView: View {
    @ObservedObject var analyzer: AudioAnalyzer
    @Binding var selectedIndex: Int

    private let visualizerNames = ["Spectrum", "Circular", "Particles", "Fluid", "Waveform"]

    var body: some View {
        VStack(spacing: 8) {
            TabView(selection: $selectedIndex) {
                SpectrumBarsVisualizer(analyzer: analyzer)
                    .tag(0)

                CircularWaveformVisualizer(analyzer: analyzer)
                    .tag(1)

                ParticleFieldVisualizer(analyzer: analyzer)
                    .tag(2)

                FluidGradientVisualizer(analyzer: analyzer)
                    .tag(3)

                WaveformVisualizer(analyzer: analyzer)
                    .tag(4)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            // Custom page indicator
            HStack(spacing: 8) {
                ForEach(0..<5, id: \.self) { index in
                    Circle()
                        .fill(index == selectedIndex ? Color.white : Color.white.opacity(0.3))
                        .frame(width: 8, height: 8)
                        .animation(.easeInOut(duration: 0.2), value: selectedIndex)
                }
            }
            .padding(.bottom, 8)
        }
    }
}

// MARK: - Spectrum Bars Visualizer

struct SpectrumBarsVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer

    var body: some View {
        GeometryReader { geometry in
            VStack {
                Spacer()
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(0..<analyzer.frequencyBands.count, id: \.self) { index in
                        let height = CGFloat(analyzer.frequencyBands[index]) * geometry.size.height
                        let hue = Double(index) / Double(analyzer.frequencyBands.count) * 0.7

                        RoundedRectangle(cornerRadius: 2)
                            .fill(
                                LinearGradient(
                                    gradient: Gradient(colors: [
                                        Color(hue: hue, saturation: 0.8, brightness: 1.0),
                                        Color(hue: hue + 0.1, saturation: 0.9, brightness: 0.7)
                                    ]),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(height: max(4, height))
                            .animation(.easeOut(duration: 0.1), value: analyzer.frequencyBands[index])
                    }
                }
                .padding(.horizontal, 8)
            }
        }
        .background(Color.black.opacity(0.3))
    }
}

// MARK: - Circular Waveform Visualizer

struct CircularWaveformVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer

    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let baseRadius = min(geometry.size.width, geometry.size.height) * 0.3

            ZStack {
                // Multiple rings
                ForEach(0..<3, id: \.self) { ring in
                    CircularWaveformRing(
                        analyzer: analyzer,
                        center: center,
                        baseRadius: baseRadius + CGFloat(ring) * 30,
                        bandOffset: ring * 10,
                        color: ringColor(for: ring)
                    )
                }

                // Center glow
                Circle()
                    .fill(
                        RadialGradient(
                            gradient: Gradient(colors: [
                                Color.white.opacity(0.5 * Double(analyzer.amplitude)),
                                Color.clear
                            ]),
                            center: .center,
                            startRadius: 0,
                            endRadius: baseRadius * 0.5
                        )
                    )
                    .frame(width: baseRadius, height: baseRadius)
                    .position(center)
                    .animation(.easeOut(duration: 0.15), value: analyzer.amplitude)
            }
        }
        .background(Color.black.opacity(0.3))
    }

    private func ringColor(for index: Int) -> Color {
        switch index {
        case 0: return .purple
        case 1: return .blue
        default: return .cyan
        }
    }
}

struct CircularWaveformRing: View {
    @ObservedObject var analyzer: AudioAnalyzer
    let center: CGPoint
    let baseRadius: CGFloat
    let bandOffset: Int
    let color: Color

    var body: some View {
        Canvas { context, size in
            let points = 64
            var path = Path()

            for i in 0..<points {
                let angle = Double(i) / Double(points) * .pi * 2
                let bandIndex = min((i + bandOffset) % analyzer.frequencyBands.count, analyzer.frequencyBands.count - 1)
                let amplitude = CGFloat(analyzer.frequencyBands[bandIndex]) * 50

                let radius = baseRadius + amplitude
                let x = center.x + cos(angle) * radius
                let y = center.y + sin(angle) * radius

                if i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
            path.closeSubpath()

            context.stroke(
                path,
                with: .color(color.opacity(0.8)),
                lineWidth: 2
            )
        }
    }
}

// MARK: - Particle Field Visualizer

struct ParticleFieldVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer
    @State private var particles: [Particle] = []

    struct Particle: Identifiable {
        let id = UUID()
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var size: CGFloat
        var hue: Double
    }

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    // Update and draw particles
                    for particle in particles {
                        let rect = CGRect(
                            x: particle.x - particle.size / 2,
                            y: particle.y - particle.size / 2,
                            width: particle.size,
                            height: particle.size
                        )

                        let color = Color(
                            hue: particle.hue,
                            saturation: 0.8,
                            brightness: 0.9
                        )

                        context.fill(
                            Circle().path(in: rect),
                            with: .color(color.opacity(0.7))
                        )
                    }
                }
                .onChange(of: timeline.date) { _, _ in
                    updateParticles(in: geometry.size)
                }
            }
            .onAppear {
                initializeParticles(in: geometry.size)
            }
        }
        .background(Color.black.opacity(0.3))
    }

    private func initializeParticles(in size: CGSize) {
        particles = (0..<100).map { _ in
            Particle(
                x: CGFloat.random(in: 0...size.width),
                y: CGFloat.random(in: 0...size.height),
                vx: CGFloat.random(in: -1...1),
                vy: CGFloat.random(in: -1...1),
                size: CGFloat.random(in: 2...6),
                hue: Double.random(in: 0...1)
            )
        }
    }

    private func updateParticles(in size: CGSize) {
        let bass = CGFloat(analyzer.bassLevel)
        let treble = CGFloat(analyzer.trebleLevel)

        for i in 0..<particles.count {
            // Move particles
            particles[i].x += particles[i].vx * (1 + bass * 3)
            particles[i].y += particles[i].vy * (1 + treble * 2)

            // Wrap around edges
            if particles[i].x < 0 { particles[i].x = size.width }
            if particles[i].x > size.width { particles[i].x = 0 }
            if particles[i].y < 0 { particles[i].y = size.height }
            if particles[i].y > size.height { particles[i].y = 0 }

            // Pulse size with bass
            particles[i].size = CGFloat.random(in: 2...6) * (1 + bass)
        }
    }
}

// MARK: - Fluid Gradient Visualizer

struct FluidGradientVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer
    @State private var phase: Double = 0

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let bass = Double(analyzer.bassLevel)
                let mid = Double(analyzer.midLevel)
                let treble = Double(analyzer.trebleLevel)

                // Create morphing gradient
                let colors: [Color] = [
                    Color(hue: (phase * 0.1).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.3 + bass * 0.5),
                    Color(hue: (phase * 0.1 + 0.3).truncatingRemainder(dividingBy: 1), saturation: 0.8, brightness: 0.4 + mid * 0.4),
                    Color(hue: (phase * 0.1 + 0.6).truncatingRemainder(dividingBy: 1), saturation: 0.6, brightness: 0.2 + treble * 0.6)
                ]

                // Draw multiple overlapping gradients
                for i in 0..<3 {
                    let offset = Double(i) * 0.3
                    let centerX = size.width * (0.3 + 0.4 * sin(phase + offset))
                    let centerY = size.height * (0.3 + 0.4 * cos(phase * 0.7 + offset))

                    context.fill(
                        Rectangle().path(in: CGRect(origin: .zero, size: size)),
                        with: .radialGradient(
                            Gradient(colors: [colors[i].opacity(0.6), colors[i].opacity(0)]),
                            center: CGPoint(x: centerX, y: centerY),
                            startRadius: 0,
                            endRadius: size.width * 0.6
                        )
                    )
                }
            }
            .onChange(of: timeline.date) { _, _ in
                phase += 0.02
            }
        }
        .background(Color.black)
    }
}

// MARK: - Waveform Visualizer

struct WaveformVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let midY = size.height / 2

                // Draw waveform
                var path = Path()
                path.move(to: CGPoint(x: 0, y: midY))

                for i in 0..<analyzer.waveformSamples.count {
                    let x = CGFloat(i) / CGFloat(analyzer.waveformSamples.count) * size.width
                    let y = midY + CGFloat(analyzer.waveformSamples[i]) * size.height * 0.4

                    if i == 0 {
                        path.move(to: CGPoint(x: x, y: y))
                    } else {
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                }

                // Gradient stroke
                context.stroke(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [.cyan, .purple, .pink]),
                        startPoint: CGPoint(x: 0, y: midY),
                        endPoint: CGPoint(x: size.width, y: midY)
                    ),
                    lineWidth: 3
                )

                // Mirror waveform
                var mirrorPath = Path()
                for i in 0..<analyzer.waveformSamples.count {
                    let x = CGFloat(i) / CGFloat(analyzer.waveformSamples.count) * size.width
                    let y = midY - CGFloat(analyzer.waveformSamples[i]) * size.height * 0.4

                    if i == 0 {
                        mirrorPath.move(to: CGPoint(x: x, y: y))
                    } else {
                        mirrorPath.addLine(to: CGPoint(x: x, y: y))
                    }
                }

                context.stroke(
                    mirrorPath,
                    with: .linearGradient(
                        Gradient(colors: [.cyan.opacity(0.5), .purple.opacity(0.5), .pink.opacity(0.5)]),
                        startPoint: CGPoint(x: 0, y: midY),
                        endPoint: CGPoint(x: size.width, y: midY)
                    ),
                    lineWidth: 2
                )

                // Center line
                context.stroke(
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: midY))
                        p.addLine(to: CGPoint(x: size.width, y: midY))
                    },
                    with: .color(.white.opacity(0.2)),
                    lineWidth: 1
                )
            }
        }
        .background(Color.black.opacity(0.3))
    }
}

// MARK: - Preview

#Preview {
    AudioVisualizerView(
        analyzer: AudioAnalyzer(),
        selectedIndex: .constant(0)
    )
    .frame(height: 300)
    .background(Color.black)
}
