//
//  SynthHarness.swift
//  synth-harness
//
//  Offline renderer for the Mac synth's visuals, built as a command-line tool
//  from CueMac/Synth by scripts/synth-harness.sh. Renders each visual against a
//  scripted club arrangement, beatless ambient audio and (optionally) real
//  audio into PNG frames and one contact sheet per visual.
//
//    synth-harness -synthRender nebula,orb -synthOut /tmp/out [-synthSize 960x540]
//        [-synthMetallib lib.metallib] [-synthAudio mix.mp4 -synthAudioStart 1800]
//        [-synthMix id] [-synthPalette n] [-synthBench 1]
//    synth-harness -synthAnalyze 600 -synthAudio mix.mp4 -synthAudioStart 1200
//

import AppKit
import AVFoundation
import CoreText
import ImageIO
import Metal
import UniformTypeIdentifiers

@MainActor
enum SynthHarness {
    /// Runs the harness on the main run loop, then exits the process.
    static func runAndExit() -> Never {
        var finished = false
        var status: Int32 = 0
        Task { @MainActor in
            status = await run() ? 0 : 1
            finished = true
        }
        while !finished { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01)) }
        exit(status)
    }

    private static func value(_ flag: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    private enum Mode: String {
        case club, ambient, real
    }

    private struct Capture {
        let mode: Mode
        let time: Double
        let label: String
    }

    // MARK: - Run

    static func run() async -> Bool {
        let out = URL(fileURLWithPath: value("-synthOut") ?? NSTemporaryDirectory() + "SynthRender", isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let size = (value("-synthSize") ?? "960x540").split(separator: "x").compactMap { Int($0) }
        let width = size.count == 2 ? size[0] : 960, height = size.count == 2 ? size[1] : 540
        let library = value("-synthMetallib").map { URL(fileURLWithPath: $0) }

        guard let engine = SynthEngine(libraryURL: library, asyncPipelines: false) else {
            print("HARNESS ERROR: Metal library failed to load")
            return false
        }
        engine.renderer.adaptiveScale = false
        engine.renderer.renderScale = 1
        engine.setMix(id: value("-synthMix") ?? "harness-mix", title: "Harness")
        if let palette = value("-synthPalette").flatMap(Int.init) { engine.setPalette(index: palette) }
        print("PALETTE \(engine.paletteName)")

        let audioURL = value("-synthAudio").map { URL(fileURLWithPath: $0) }
        if let seconds = value("-synthAnalyze").flatMap(Double.init), let audioURL {
            let start = Double(value("-synthAudioStart") ?? "0") ?? 0
            analyzeOnly(engine: engine, samples: await decodeAudio(audioURL, start: start, seconds: seconds), start: start)
            return true
        }
        var realAudio: [Float] = []
        if let audioURL {
            realAudio = await decodeAudio(audioURL, start: Double(value("-synthAudioStart") ?? "600") ?? 600, seconds: 26)
        }

        let requested = value("-synthRender") ?? "all"
        let keys = requested == "all" ? SynthVisuals.all.map(\.key) : requested.split(separator: ",").map(String.init)
        var ok = true
        for key in keys {
            guard let index = SynthVisuals.index(of: key) else {
                print("HARNESS ERROR: unknown visual \(key)")
                ok = false
                continue
            }
            let visual = SynthVisuals.all[index]
            if !engine.renderer.hasVisual(visual.function) {
                print("HARNESS WARNING: \(visual.function) not in library; fallback shown")
            }
            if value("-synthBench") != "only" {
                var frames: [CGImage] = [], labels: [String] = [], warnings: [String] = []
                for mode in [Mode.club, .ambient, .real] where mode != .real || !realAudio.isEmpty {
                    let result = render(engine: engine, index: index, mode: mode, width: width, height: height, audio: realAudio)
                    for (i, image) in result.frames.enumerated() {
                        writePNG(image, to: out.appendingPathComponent(String(format: "%@-%@-%d.png", key, mode.rawValue, i)))
                    }
                    frames += result.frames
                    labels += result.labels
                    warnings += result.warnings
                    if let analysis = result.analysis { print("ANALYSIS \(key): \(analysis)") }
                }
                let sheet = out.appendingPathComponent("\(key)-sheet.png")
                writeSheet(frames, labels: labels, to: sheet, title: "\(visual.name.uppercased()) — \(engine.paletteName)")
                if !warnings.isEmpty { print("WARN \(key): \(warnings.joined(separator: "; "))") }
                print("SHEET \(sheet.path)")
            }
            if value("-synthBench") != nil {
                let (average, p95) = bench(engine: engine, index: index)
                print(String(format: "BENCH %@ avg %.2f ms p95 %.2f ms @1920x1080", key, average, p95))
            }
        }
        return ok
    }

    // MARK: - Rendering

    private struct Result {
        var frames: [CGImage]
        var labels: [String]
        var warnings: [String]
        var analysis: String?
    }

    private static func captures(for mode: Mode) -> [Capture] {
        switch mode {
        case .club:
            let bar = SynthScriptedAudio.barSeconds
            let bars: [(Double, String)] = [(1.0, "downbeat"), (2.6, "groove"), (6.5, "build"), (8.0, "DROP"), (8.3, "drop+"), (12.0, "peak")]
            return bars.map { Capture(mode: mode, time: $0.0 * bar, label: String(format: "club bar %.1f %@", $0.0, $0.1)) }
        case .ambient:
            return [6.0, 14.0, 22.0].map { Capture(mode: mode, time: $0, label: String(format: "ambient %.0fs", $0)) }
        case .real:
            return [9.0, 17.0, 25.0].map { Capture(mode: mode, time: $0, label: String(format: "real %.0fs", $0)) }
        }
    }

    private static func render(engine: SynthEngine, index: Int, mode: Mode, width: Int, height: Int, audio: [Float]) -> Result {
        let output = makeOutput(width: width, height: height, device: engine.device)
        engine.harnessShow(index)
        engine.analyzer.ring.bumpGeneration()

        let captures = captures(for: mode)
        let fps = 60.0, dt = 1 / fps
        let last = captures.map(\.time).max() ?? 0
        // The first frame at or after each capture time, so "downbeat" frames land on the hit.
        var captureFrames = Dictionary(uniqueKeysWithValues: captures.enumerated().map { (Int(ceil($1.time * fps - 1e-6)), $0) })
        var frames = [CGImage?](repeating: nil, count: captures.count)
        var labels = [String](repeating: "", count: captures.count)
        var stats: [[String: Double]] = []
        var previous: SynthFeatures?
        var kicks = 0
        let samplesPerFrame = 44_100 / 60

        for frameIndex in 0...Int(ceil(last * fps)) {
            let t = Double(frameIndex) * dt
            var f: SynthFeatures
            switch mode {
            case .club, .ambient:
                f = SynthScriptedAudio.features(at: t, mode: mode == .club ? .club : .ambient, previous: previous)
            case .real:
                let begin = frameIndex * samplesPerFrame
                if begin + samplesPerFrame <= audio.count {
                    audio.withUnsafeBufferPointer {
                        engine.analyzer.ring.write(mono: UnsafeBufferPointer(rebasing: $0[begin..<(begin + samplesPerFrame)]), sampleRate: 44_100)
                    }
                }
                engine.analyzer.update(dt: dt)
                f = engine.analyzer.features
                if f.kickFired { kicks += 1 }
            }
            previous = f
            let frame = engine.advance(features: f, mediaTime: t, dt: dt)
            guard let buffer = engine.renderer.queue.makeCommandBuffer() else { continue }
            engine.renderer.encode(frame, commandBuffer: buffer, output: output)
            buffer.commit()
            if let slot = captureFrames.removeValue(forKey: frameIndex) {
                buffer.waitUntilCompleted()
                if let image = readback(output) {
                    frames[slot] = image
                    stats.append(imageStats(output))
                    labels[slot] = String(format: "%@ · k%.1f b%.1f e%.1f", captures[slot].label, f.kick, f.bass, f.energy)
                }
            } else if frameIndex % 8 == 0 {
                buffer.waitUntilCompleted()
            }
        }

        var warnings: [String] = []
        for (i, s) in stats.enumerated() {
            if (s["lumaStd"] ?? 0) < 0.012 { warnings.append("\(mode.rawValue) frame \(i) is nearly uniform") }
            if (s["black"] ?? 0) > 0.985 { warnings.append("\(mode.rawValue) frame \(i) is almost entirely black") }
            if (s["white"] ?? 0) > 0.8 { warnings.append("\(mode.rawValue) frame \(i) is mostly blown out") }
        }
        var analysis: String?
        if mode == .real {
            let f = engine.analyzer.features
            analysis = String(format: "bpm %.1f conf %.2f kicks %d drops %d energy %.2f", f.bpm, f.confidence, kicks,
                              engine.analyzer.drops, f.energy)
        }
        return Result(frames: frames.compactMap { $0 }, labels: labels, warnings: warnings, analysis: analysis)
    }

    private static func bench(engine: SynthEngine, index: Int) -> (Double, Double) {
        let output = makeOutput(width: 1920, height: 1080, device: engine.device)
        engine.harnessShow(index)
        var times: [Double] = []
        var previous: SynthFeatures?
        for i in 0..<240 {
            let t = Double(i) / 60 + 14
            let f = SynthScriptedAudio.features(at: t, mode: .club, previous: previous)
            previous = f
            let frame = engine.advance(features: f, mediaTime: t, dt: 1 / 60)
            guard let buffer = engine.renderer.queue.makeCommandBuffer() else { continue }
            engine.renderer.encode(frame, commandBuffer: buffer, output: output)
            buffer.commit()
            buffer.waitUntilCompleted()
            if i >= 20 { times.append((buffer.gpuEndTime - buffer.gpuStartTime) * 1000) }
        }
        times.sort()
        let average = times.reduce(0, +) / Double(max(times.count, 1))
        let p95 = times.isEmpty ? 0 : times[min(times.count - 1, Int(Double(times.count) * 0.95))]
        return (average, p95)
    }

    // MARK: - Analysis only

    /// Runs the analyzer over minutes of real audio at 60 fps and prints tempo, kicks and drops.
    private static func analyzeOnly(engine: SynthEngine, samples: [Float], start: Double) {
        let perFrame = 44_100 / 60
        var kicks = 0, frame = 0
        var line: [String] = []
        let frames = samples.count / perFrame
        engine.analyzer.ring.bumpGeneration()
        while frame < frames {
            samples.withUnsafeBufferPointer {
                engine.analyzer.ring.write(mono: UnsafeBufferPointer(rebasing: $0[(frame * perFrame)..<((frame + 1) * perFrame)]), sampleRate: 44_100)
            }
            engine.analyzer.update(dt: 1.0 / 60)
            let f = engine.analyzer.features
            if f.kickFired { kicks += 1 }
            if f.dropFired { print(String(format: "DROP at %.1fs (mix %.1fs)", Double(frame) / 60, start + Double(frame) / 60)) }
            if frame % 600 == 0 {
                line.append(String(format: "%.0fs:%.1f/%.2f/k%d/e%.2f", Double(frame) / 60, f.bpm, f.confidence, kicks, f.energy))
            }
            frame += 1
        }
        let minutes = Double(frames) / 3600
        print(String(format: "ANALYZE %.1f min · kicks/min %.0f · drops %d", minutes, Double(kicks) / max(minutes, 0.01), engine.analyzer.drops))
        print("TRACE " + line.joined(separator: " "))
    }

    // MARK: - Images

    private static func makeOutput(width: Int, height: Int, device: MTLDevice) -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        return device.makeTexture(descriptor: descriptor)!
    }

    private static func readback(_ texture: MTLTexture) -> CGImage? {
        let bytesPerRow = texture.width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        texture.getBytes(&data, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func imageStats(_ texture: MTLTexture) -> [String: Double] {
        let bytesPerRow = texture.width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * texture.height)
        texture.getBytes(&data, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        var sum = 0.0, sumSq = 0.0, black = 0.0, white = 0.0, n = 0.0
        var i = 0
        while i < data.count {
            let b = Double(data[i]) / 255, g = Double(data[i + 1]) / 255, r = Double(data[i + 2]) / 255
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            sum += luma; sumSq += luma * luma
            if luma < 0.02 { black += 1 }
            if luma > 0.98 { white += 1 }
            n += 1
            i += 4 * 7
        }
        let mean = sum / n
        return ["lumaMean": mean, "lumaStd": sqrt(max(0, sumSq / n - mean * mean)), "black": black / n, "white": white / n]
    }

    private static func writePNG(_ image: CGImage, to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    private static func writeSheet(_ frames: [CGImage], labels: [String], to url: URL, title: String, columns: Int = 4) {
        guard !frames.isEmpty else { return }
        let cellW = 480, cellH = 270, label = 20, header = 30, gap = 6
        let rows = (frames.count + columns - 1) / columns
        let width = columns * cellW + (columns + 1) * gap
        let height = header + rows * (cellH + label + gap) + gap
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        func text(_ string: String, at point: CGPoint, size: CGFloat, alpha: CGFloat = 1) {
            let font = NSFont.monospacedSystemFont(ofSize: size, weight: .semibold)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
                .font: font, .foregroundColor: NSColor(white: 1, alpha: alpha),
            ]))
            context.textPosition = point
            CTLineDraw(line, context)
        }
        text(title, at: CGPoint(x: gap + 4, y: height - 22), size: 14)
        for (i, frame) in frames.enumerated() {
            let col = i % columns, row = i / columns
            let x = gap + col * (cellW + gap)
            let yTop = header + row * (cellH + label + gap)
            let rect = CGRect(x: x, y: height - yTop - cellH, width: cellW, height: cellH)
            context.interpolationQuality = .high
            context.draw(frame, in: rect)
            if i < labels.count { text(labels[i], at: CGPoint(x: CGFloat(x + 4), y: rect.minY - 15), size: 11, alpha: 0.8) }
        }
        if let image = context.makeImage() { writePNG(image, to: url) }
    }

    // MARK: - Media

    private static func decodeAudio(_ url: URL, start: Double, seconds: Double) async -> [Float] {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first,
              let reader = try? AVAssetReader(asset: asset) else { return [] }
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: seconds, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            AVNumberOfChannelsKey: 1, AVSampleRateKey: 44_100,
        ])
        reader.add(output)
        guard reader.startReading() else { return [] }
        var samples: [Float] = []
        while let buffer = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(buffer) {
            let length = CMBlockBufferGetDataLength(block)
            var chunk = [Float](repeating: 0, count: length / 4)
            chunk.withUnsafeMutableBytes { _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }
            samples.append(contentsOf: chunk)
        }
        return samples
    }
}
