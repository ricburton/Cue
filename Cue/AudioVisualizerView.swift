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

    private let visualizerCount = 8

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

                FireVisualizer(analyzer: analyzer)
                    .tag(5)

                OrbitalVisualizer(analyzer: analyzer)
                    .tag(6)

                Bars3DVisualizer(analyzer: analyzer)
                    .tag(7)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            // Custom page indicator
            HStack(spacing: 6) {
                ForEach(0..<visualizerCount, id: \.self) { index in
                    Circle()
                        .fill(index == selectedIndex ? Color.white : Color.white.opacity(0.3))
                        .frame(width: 6, height: 6)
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
        Canvas { context, size in
            let barCount = analyzer.frequencyBands.count
            let spacing: CGFloat = 2
            let barWidth = (size.width - CGFloat(barCount - 1) * spacing - 16) / CGFloat(barCount)
            let startX: CGFloat = 8

            for index in 0..<barCount {
                let height = CGFloat(analyzer.frequencyBands[index]) * size.height
                let x = startX + CGFloat(index) * (barWidth + spacing)
                let y = size.height - max(4, height)
                let hue = Double(index) / Double(barCount) * 0.7

                let rect = CGRect(x: x, y: y, width: barWidth, height: max(4, height))
                let path = RoundedRectangle(cornerRadius: 2).path(in: rect)

                context.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(hue: hue, saturation: 0.8, brightness: 1.0),
                            Color(hue: hue + 0.1, saturation: 0.9, brightness: 0.7)
                        ]),
                        startPoint: CGPoint(x: x, y: y),
                        endPoint: CGPoint(x: x, y: size.height)
                    )
                )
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
    @State private var frameCount: Int = 0

    struct Particle {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var baseSize: CGFloat
        var hue: Double
    }

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                Canvas { context, size in
                    let bass = CGFloat(analyzer.bassLevel)

                    for particle in particles {
                        let pulsedSize = particle.baseSize * (1 + bass * 0.5)
                        let rect = CGRect(
                            x: particle.x - pulsedSize / 2,
                            y: particle.y - pulsedSize / 2,
                            width: pulsedSize,
                            height: pulsedSize
                        )

                        context.fill(
                            Circle().path(in: rect),
                            with: .color(Color(hue: particle.hue, saturation: 0.8, brightness: 0.9).opacity(0.7))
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
        particles = (0..<50).map { _ in
            Particle(
                x: CGFloat.random(in: 0...size.width),
                y: CGFloat.random(in: 0...size.height),
                vx: CGFloat.random(in: -1...1),
                vy: CGFloat.random(in: -1...1),
                baseSize: CGFloat.random(in: 3...8),
                hue: Double.random(in: 0...1)
            )
        }
    }

    private func updateParticles(in size: CGSize) {
        let bass = CGFloat(analyzer.bassLevel)
        let treble = CGFloat(analyzer.trebleLevel)

        for i in 0..<particles.count {
            particles[i].x += particles[i].vx * (1 + bass * 3)
            particles[i].y += particles[i].vy * (1 + treble * 2)

            if particles[i].x < 0 { particles[i].x = size.width }
            if particles[i].x > size.width { particles[i].x = 0 }
            if particles[i].y < 0 { particles[i].y = size.height }
            if particles[i].y > size.height { particles[i].y = 0 }
        }
    }
}

// MARK: - Fluid Gradient Visualizer

struct FluidGradientVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer
    @State private var phase: Double = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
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
                phase += 0.03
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

// MARK: - Fire Visualizer

struct FireVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer
    @State private var flames: [Flame] = []
    @State private var phase: Double = 0

    struct Flame: Identifiable {
        let id = UUID()
        var x: CGFloat
        var y: CGFloat
        var size: CGFloat
        var speed: CGFloat
        var hue: Double
    }

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                Canvas { context, size in
                    let bass = CGFloat(analyzer.bassLevel)
                    let mid = CGFloat(analyzer.midLevel)

                    // Draw flames from bottom
                    for flame in flames {
                        let pulsedSize = flame.size * (1 + bass * 0.8)
                        let gradient = RadialGradient(
                            gradient: Gradient(colors: [
                                Color(hue: flame.hue, saturation: 0.9, brightness: 1.0),
                                Color(hue: flame.hue + 0.05, saturation: 0.8, brightness: 0.6).opacity(0.5),
                                Color.clear
                            ]),
                            center: .center,
                            startRadius: 0,
                            endRadius: pulsedSize
                        )

                        let rect = CGRect(
                            x: flame.x - pulsedSize,
                            y: flame.y - pulsedSize,
                            width: pulsedSize * 2,
                            height: pulsedSize * 2
                        )
                        context.fill(Ellipse().path(in: rect), with: .radialGradient(
                            Gradient(colors: [
                                Color(hue: flame.hue, saturation: 0.9, brightness: 1.0),
                                Color(hue: flame.hue + 0.05, saturation: 0.8, brightness: 0.6).opacity(0.5),
                                Color.clear
                            ]),
                            center: CGPoint(x: flame.x, y: flame.y),
                            startRadius: 0,
                            endRadius: pulsedSize
                        ))
                    }

                    // Add frequency bars at bottom as embers
                    let barCount = analyzer.frequencyBands.count
                    let barWidth = size.width / CGFloat(barCount)
                    for i in 0..<barCount {
                        let height = CGFloat(analyzer.frequencyBands[i]) * size.height * 0.3
                        let hue = 0.05 + Double(i) / Double(barCount) * 0.1  // Orange to red
                        let rect = CGRect(
                            x: CGFloat(i) * barWidth,
                            y: size.height - height,
                            width: barWidth - 1,
                            height: height
                        )
                        context.fill(
                            Rectangle().path(in: rect),
                            with: .linearGradient(
                                Gradient(colors: [
                                    Color(hue: hue, saturation: 1.0, brightness: 1.0),
                                    Color(hue: hue - 0.02, saturation: 0.9, brightness: 0.5)
                                ]),
                                startPoint: CGPoint(x: 0, y: size.height - height),
                                endPoint: CGPoint(x: 0, y: size.height)
                            )
                        )
                    }
                }
                .onChange(of: timeline.date) { _, _ in
                    updateFlames(in: geometry.size)
                }
            }
            .onAppear {
                initializeFlames(in: geometry.size)
            }
        }
        .background(
            LinearGradient(
                gradient: Gradient(colors: [Color.black, Color(hue: 0.02, saturation: 0.8, brightness: 0.15)]),
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private func initializeFlames(in size: CGSize) {
        flames = (0..<30).map { _ in
            Flame(
                x: CGFloat.random(in: 0...size.width),
                y: CGFloat.random(in: size.height * 0.5...size.height),
                size: CGFloat.random(in: 15...40),
                speed: CGFloat.random(in: 2...5),
                hue: Double.random(in: 0.02...0.12)  // Red to orange
            )
        }
    }

    private func updateFlames(in size: CGSize) {
        let bass = CGFloat(analyzer.bassLevel)

        for i in 0..<flames.count {
            flames[i].y -= flames[i].speed * (1 + bass * 2)
            flames[i].x += CGFloat.random(in: -2...2)

            // Reset flame at bottom when it reaches top
            if flames[i].y < 0 {
                flames[i].y = size.height + 20
                flames[i].x = CGFloat.random(in: 0...size.width)
            }
        }
    }
}

// MARK: - Orbital Visualizer

struct OrbitalVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer
    @State private var rotation: Double = 0

    var body: some View {
        GeometryReader { geometry in
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let maxRadius = min(geometry.size.width, geometry.size.height) * 0.4

            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                ZStack {
                    // Multiple orbital rings
                    ForEach(0..<4, id: \.self) { ring in
                        OrbitalRing(
                            analyzer: analyzer,
                            center: center,
                            radius: maxRadius * (0.3 + CGFloat(ring) * 0.25),
                            particleCount: 8 + ring * 4,
                            rotation: rotation + Double(ring) * 30,
                            color: ringColor(for: ring)
                        )
                    }

                    // Center pulsing core
                    let coreSize = 30 + CGFloat(analyzer.amplitude) * 40
                    Circle()
                        .fill(
                            RadialGradient(
                                gradient: Gradient(colors: [
                                    .white,
                                    Color(hue: 0.6, saturation: 0.8, brightness: 1.0),
                                    Color(hue: 0.7, saturation: 0.9, brightness: 0.5).opacity(0)
                                ]),
                                center: .center,
                                startRadius: 0,
                                endRadius: coreSize
                            )
                        )
                        .frame(width: coreSize * 2, height: coreSize * 2)
                        .position(center)
                }
                .onChange(of: timeline.date) { _, _ in
                    rotation += 0.5 + Double(analyzer.amplitude) * 2
                }
            }
        }
        .background(Color.black)
    }

    private func ringColor(for index: Int) -> Color {
        switch index {
        case 0: return .cyan
        case 1: return .blue
        case 2: return .purple
        default: return .pink
        }
    }
}

struct OrbitalRing: View {
    @ObservedObject var analyzer: AudioAnalyzer
    let center: CGPoint
    let radius: CGFloat
    let particleCount: Int
    let rotation: Double
    let color: Color

    var body: some View {
        Canvas { context, size in
            for i in 0..<particleCount {
                let angle = (Double(i) / Double(particleCount)) * .pi * 2 + rotation * .pi / 180
                let bandIndex = i % analyzer.frequencyBands.count
                let amplitude = CGFloat(analyzer.frequencyBands[bandIndex])

                let particleRadius = radius + amplitude * 30
                let x = center.x + cos(angle) * particleRadius
                let y = center.y + sin(angle) * particleRadius

                let particleSize = 4 + amplitude * 12

                let rect = CGRect(
                    x: x - particleSize / 2,
                    y: y - particleSize / 2,
                    width: particleSize,
                    height: particleSize
                )

                context.fill(
                    Circle().path(in: rect),
                    with: .radialGradient(
                        Gradient(colors: [color, color.opacity(0)]),
                        center: CGPoint(x: x, y: y),
                        startRadius: 0,
                        endRadius: particleSize
                    )
                )
            }

            // Draw orbital path
            var path = Path()
            path.addEllipse(in: CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            ))
            context.stroke(path, with: .color(color.opacity(0.2)), lineWidth: 1)
        }
    }
}

// MARK: - 3D Bars Visualizer

struct Bars3DVisualizer: View {
    @ObservedObject var analyzer: AudioAnalyzer

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let barCount = analyzer.frequencyBands.count
                let spacing: CGFloat = 4
                let barWidth = (size.width - CGFloat(barCount - 1) * spacing - 32) / CGFloat(barCount)
                let startX: CGFloat = 16
                let depth: CGFloat = 8

                // Draw bars from back to front for proper layering
                for index in 0..<barCount {
                    let height = CGFloat(analyzer.frequencyBands[index]) * size.height * 0.8
                    let x = startX + CGFloat(index) * (barWidth + spacing)
                    let y = size.height - max(8, height)

                    // Hue based on frequency
                    let hue = Double(index) / Double(barCount) * 0.8

                    // Main bar face (front)
                    let mainRect = CGRect(x: x, y: y, width: barWidth, height: max(8, height))

                    // Top face (3D effect)
                    var topPath = Path()
                    topPath.move(to: CGPoint(x: x, y: y))
                    topPath.addLine(to: CGPoint(x: x + depth, y: y - depth))
                    topPath.addLine(to: CGPoint(x: x + barWidth + depth, y: y - depth))
                    topPath.addLine(to: CGPoint(x: x + barWidth, y: y))
                    topPath.closeSubpath()

                    // Right face (3D effect)
                    var rightPath = Path()
                    rightPath.move(to: CGPoint(x: x + barWidth, y: y))
                    rightPath.addLine(to: CGPoint(x: x + barWidth + depth, y: y - depth))
                    rightPath.addLine(to: CGPoint(x: x + barWidth + depth, y: y - depth + max(8, height)))
                    rightPath.addLine(to: CGPoint(x: x + barWidth, y: y + max(8, height)))
                    rightPath.closeSubpath()

                    // Draw right face (darker)
                    context.fill(rightPath, with: .color(Color(hue: hue, saturation: 0.8, brightness: 0.4)))

                    // Draw top face (lighter)
                    context.fill(topPath, with: .color(Color(hue: hue, saturation: 0.6, brightness: 0.9)))

                    // Draw main face with gradient
                    context.fill(
                        RoundedRectangle(cornerRadius: 2).path(in: mainRect),
                        with: .linearGradient(
                            Gradient(colors: [
                                Color(hue: hue, saturation: 0.8, brightness: 1.0),
                                Color(hue: hue + 0.05, saturation: 0.9, brightness: 0.6)
                            ]),
                            startPoint: CGPoint(x: x, y: y),
                            endPoint: CGPoint(x: x, y: y + max(8, height))
                        )
                    )

                    // Highlight on front face
                    let highlightRect = CGRect(x: x + 2, y: y + 2, width: 3, height: max(4, height - 4))
                    context.fill(
                        RoundedRectangle(cornerRadius: 1).path(in: highlightRect),
                        with: .color(Color.white.opacity(0.3))
                    )
                }
            }
        }
        .background(
            LinearGradient(
                gradient: Gradient(colors: [
                    Color(hue: 0.7, saturation: 0.3, brightness: 0.1),
                    Color.black
                ]),
                startPoint: .top,
                endPoint: .bottom
            )
        )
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
