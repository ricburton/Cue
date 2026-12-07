//
//  SynthRenderer.swift
//  CueMac
//
//  Per frame: step and draw the particle system if the visual uses it, render
//  the current visual (and the outgoing one during a crossfade) at an adaptive
//  resolution, composite into a feedback buffer the visuals can read next
//  frame, then bloom, grade and grain into the output.
//

import Metal
import QuartzCore
import simd

@MainActor
final class SynthRenderer {
    struct Frame {
        var current: SynthUniforms
        var currentVisual: SynthVisual
        var previous: SynthUniforms?
        var previousVisual: SynthVisual?
        var transition = SynthTransitionUniforms()
        var post = SynthPostUniforms()
        var palette: [SIMD4<Float>]
        var signal: [Float]
        /// Spectrum history, newest row first (historyRows × spectrumBins), when it changed this frame.
        var history: [UInt8]?
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    let library: MTLLibrary
    /// Fraction of the output resolution visuals render at; adapts to GPU time unless fixed.
    var renderScale: Float = 0.8
    var adaptiveScale = true
    var maxScenePixels = 2_600_000

    private var pipelines: [String: MTLRenderPipelineState] = [:]
    private var missing: Set<String> = []
    private var pending: Set<String> = []
    private var transitionPipeline: MTLRenderPipelineState?
    private var brightPipeline: MTLRenderPipelineState?
    private var particlePipeline: MTLRenderPipelineState?
    private var particleUpdate: MTLComputePipelineState?
    private var postPipelines: [MTLPixelFormat.RawValue: MTLRenderPipelineState] = [:]
    private var sceneA: MTLTexture?
    private var sceneB: MTLTexture?
    private var feedback: [MTLTexture] = []
    private var bright: MTLTexture?
    private var particleTexture: MTLTexture?
    private var particleBuffer: MTLBuffer?
    private var particleMode = SynthVisual.Particles.none
    private var particleLayerDirty = false
    private let historyTexture: MTLTexture?
    private var feedbackIndex = 0
    private var needsClear = true
    private let timing = SynthGPUTiming()
    private var lastScaleChange: CFTimeInterval = 0

    /// `asyncPipelines`: compile visuals in the background (app); off for the harness,
    /// which renders synchronously and compiles each visual on first use.
    init?(device: MTLDevice, libraryURL: URL? = nil, asyncPipelines: Bool = true) {
        self.device = device
        guard let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        do {
            if let libraryURL {
                library = try device.makeLibrary(URL: libraryURL)
            } else {
                library = try device.makeDefaultLibrary(bundle: .main)
            }
        } catch {
            synthLog.error("Synth Metal library failed to load: \(error.localizedDescription)")
            return nil
        }
        let history = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: SynthSlots.spectrumBins,
                                                               height: SynthSlots.historyRows, mipmapped: false)
        history.usage = .shaderRead
        historyTexture = device.makeTexture(descriptor: history)
        let zeros = [UInt8](repeating: 0, count: SynthSlots.spectrumBins * SynthSlots.historyRows)
        historyTexture?.replace(region: MTLRegionMake2D(0, 0, SynthSlots.spectrumBins, SynthSlots.historyRows), mipmapLevel: 0,
                                withBytes: zeros, bytesPerRow: SynthSlots.spectrumBins)
        particleBuffer = device.makeBuffer(length: MemoryLayout<SynthParticle>.stride * SynthSlots.particleCount,
                                           options: .storageModePrivate)

        transitionPipeline = makePipeline("synth_transition", format: .rgba16Float)
        brightPipeline = makePipeline("synth_bright", format: .rgba16Float)
        particlePipeline = makeParticlePipeline()
        if let kernel = library.makeFunction(name: "synth_particles_update") {
            particleUpdate = try? device.makeComputePipelineState(function: kernel)
        }
        _ = postPipeline(for: .bgra8Unorm)
        if let fallback = makePipeline("viz_fallback", format: .rgba16Float) { pipelines["viz_fallback"] = fallback }
        if asyncPipelines { precompileVisuals() }
    }

    /// Average GPU milliseconds per frame over the last second.
    var gpuMilliseconds: Double { timing.average * 1000 }

    func hasVisual(_ function: String) -> Bool { library.makeFunction(name: function) != nil }

    /// Forget feedback history (new mix, harness visual switch).
    func clearHistory() {
        needsClear = true
        particleMode = .none
    }

    func sceneSize(forOutputWidth width: Int, height: Int) -> (Int, Int) {
        var scale = renderScale
        let pixels = Float(width * height)
        if pixels * scale * scale > Float(maxScenePixels) { scale = sqrt(Float(maxScenePixels) / pixels) }
        return (max(64, Int(Float(width) * scale)), max(36, Int(Float(height) * scale)))
    }

    func encode(_ frame: Frame, commandBuffer: MTLCommandBuffer, output: MTLTexture) {
        // Keep renderScale equal to the scale actually used, so adaptation isn't lost above the cap.
        let outputPixels = Float(output.width * output.height)
        let cap = min(1, sqrt(Float(maxScenePixels) / max(outputPixels, 1)))
        if renderScale > cap { renderScale = cap }
        if adaptiveScale { adaptScale(cap: cap, outputPixels: outputPixels) }
        let (width, height) = sceneSize(forOutputWidth: output.width, height: output.height)
        ensureTargets(width: width, height: height)
        guard let sceneA, let sceneB, let bright, let particleTexture, feedback.count == 2 else { return }
        if needsClear {
            for texture in feedback + [sceneA, sceneB, particleTexture] { clear(texture, commandBuffer: commandBuffer) }
            needsClear = false
        }
        if let history = frame.history, let historyTexture {
            history.withUnsafeBytes {
                historyTexture.replace(region: MTLRegionMake2D(0, 0, SynthSlots.spectrumBins, SynthSlots.historyRows),
                                       mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: SynthSlots.spectrumBins)
            }
        }
        let history = feedback[feedbackIndex]
        let target = feedback[1 - feedbackIndex]

        var current = frame.current
        current.res = SIMD4(Float(width), Float(height), Float(width) / Float(height), 1 / Float(height))
        stepParticles(for: frame.currentVisual, uniforms: &current, frame: frame, into: particleTexture, commandBuffer: commandBuffer)
        drawVisual(frame.currentVisual.function, uniforms: current, frame: frame, feedback: history, particles: particleTexture,
                   into: sceneA, commandBuffer: commandBuffer)

        var transition = frame.transition
        if var previous = frame.previous, let visual = frame.previousVisual {
            previous.res = current.res
            drawVisual(visual.function, uniforms: previous, frame: frame, feedback: history, particles: particleTexture,
                       into: sceneB, commandBuffer: commandBuffer)
        } else {
            transition.a.x = 1
        }
        transition.a.w = current.res.z

        // Composite (and hold for next frame's feedback).
        if let pipeline = transitionPipeline, let encoder = beginPass(target, commandBuffer: commandBuffer, clear: false) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&transition, length: MemoryLayout<SynthTransitionUniforms>.stride, index: 0)
            encoder.setFragmentTexture(sceneA, index: 0)
            encoder.setFragmentTexture(sceneB, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        var post = frame.post
        post.c.x = Float(output.width)
        post.c.y = Float(output.height)
        if post.a.x > 0.001, let pipeline = brightPipeline, let encoder = beginPass(bright, commandBuffer: commandBuffer, clear: false) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&post, length: MemoryLayout<SynthPostUniforms>.stride, index: 0)
            encoder.setFragmentTexture(target, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            if let blit = commandBuffer.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: bright)
                blit.endEncoding()
            }
        }

        if let pipeline = postPipeline(for: output.pixelFormat), let encoder = beginPass(output, commandBuffer: commandBuffer, clear: false) {
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&post, length: MemoryLayout<SynthPostUniforms>.stride, index: 0)
            encoder.setFragmentTexture(target, index: 0)
            encoder.setFragmentTexture(bright, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        feedbackIndex = 1 - feedbackIndex
        let timing = self.timing
        commandBuffer.addCompletedHandler { buffer in
            let seconds = buffer.gpuEndTime - buffer.gpuStartTime
            if seconds > 0 { timing.record(seconds) }
        }
    }

    // MARK: - Passes

    /// Advances the particle simulation for particle visuals and draws it into the particle layer.
    private func stepParticles(for visual: SynthVisual, uniforms: inout SynthUniforms, frame: Frame, into texture: MTLTexture,
                               commandBuffer: MTLCommandBuffer) {
        guard visual.particles != .none, let particleBuffer, let particleUpdate, let particlePipeline else {
            if particleLayerDirty, frame.previousVisual?.particles ?? .none == .none {
                clear(texture, commandBuffer: commandBuffer)
                particleLayerDirty = false
            }
            particleMode = .none
            return
        }
        uniforms.extra.w = Float(visual.particles.rawValue)
        uniforms.extra.z = particleMode == visual.particles ? 0 : 1
        particleMode = visual.particles
        particleLayerDirty = true

        if let compute = commandBuffer.makeComputeCommandEncoder() {
            compute.setComputePipelineState(particleUpdate)
            compute.setBuffer(particleBuffer, offset: 0, index: 0)
            compute.setBytes(&uniforms, length: MemoryLayout<SynthUniforms>.stride, index: 1)
            let width = particleUpdate.threadExecutionWidth
            compute.dispatchThreads(MTLSize(width: SynthSlots.particleCount, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
            compute.endEncoding()
        }
        if let encoder = beginPass(texture, commandBuffer: commandBuffer, clear: true) {
            encoder.setRenderPipelineState(particlePipeline)
            encoder.setVertexBuffer(particleBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<SynthUniforms>.stride, index: 1)
            frame.palette.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 2) }
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: SynthSlots.particleCount)
            encoder.endEncoding()
        }
    }

    private func drawVisual(_ function: String, uniforms: SynthUniforms, frame: Frame, feedback: MTLTexture,
                            particles: MTLTexture, into texture: MTLTexture, commandBuffer: MTLCommandBuffer) {
        guard let pipeline = visualPipeline(function) ?? visualPipeline("viz_fallback"),
              let encoder = beginPass(texture, commandBuffer: commandBuffer, clear: false) else { return }
        var uniforms = uniforms
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SynthUniforms>.stride, index: 0)
        frame.palette.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 1) }
        frame.signal.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
        encoder.setFragmentTexture(historyTexture, index: 0)
        encoder.setFragmentTexture(feedback, index: 1)
        encoder.setFragmentTexture(particles, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    private func beginPass(_ texture: MTLTexture, commandBuffer: MTLCommandBuffer, clear: Bool) -> MTLRenderCommandEncoder? {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = clear ? .clear : .dontCare
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store
        return commandBuffer.makeRenderCommandEncoder(descriptor: pass)
    }

    func clear(_ texture: MTLTexture, commandBuffer: MTLCommandBuffer) {
        beginPass(texture, commandBuffer: commandBuffer, clear: true)?.endEncoding()
    }

    // MARK: - Resources

    private func ensureTargets(width: Int, height: Int) {
        if let sceneA, sceneA.width == width, sceneA.height == height, feedback.count == 2 { return }
        func make(_ w: Int, _ h: Int, mipmapped: Bool = false) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: mipmapped)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            return device.makeTexture(descriptor: descriptor)
        }
        sceneA = make(width, height)
        sceneB = make(width, height)
        feedback = [make(width, height), make(width, height)].compactMap { $0 }
        bright = make(max(1, width / 2), max(1, height / 2), mipmapped: true)
        particleTexture = make(width, height)
        needsClear = true
        synthLog.info("Synth targets \(width)×\(height) (scale \(self.renderScale, format: .fixed(precision: 2)))")
    }

    private func adaptScale(cap: Float, outputPixels: Float) {
        let now = CACurrentMediaTime()
        guard now - lastScaleChange > 1.5, timing.sampleCount >= 20 else { return }
        let ms = gpuMilliseconds
        let floorScale = min(cap, sqrt(500_000 / max(outputPixels, 1)))
        var scale = renderScale
        if ms > 11 { scale = max(floorScale, renderScale * 0.88) }
        else if ms < 5.5 { scale = min(cap, renderScale * 1.06) }
        if abs(scale - renderScale) > 0.01 {
            renderScale = scale
            lastScaleChange = now
            timing.reset()
        }
    }

    /// Compiles every visual's pipeline in the background, so flicking to one never stalls the
    /// main thread; until a pipeline is ready the fallback stands in.
    private func precompileVisuals() {
        guard let vertex = library.makeFunction(name: "synth_vertex") else { return }
        for visual in SynthVisuals.all {
            guard let fragment = library.makeFunction(name: visual.function) else {
                missing.insert(visual.function)
                continue
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = visual.function
            descriptor.vertexFunction = vertex
            descriptor.fragmentFunction = fragment
            descriptor.colorAttachments[0].pixelFormat = .rgba16Float
            pending.insert(visual.function)
            let name = visual.function
            device.makeRenderPipelineState(descriptor: descriptor) { @Sendable [weak self] state, error in
                let box = SynthPipelineBox(state: state)
                Task { @MainActor in
                    guard let self else { return }
                    self.pending.remove(name)
                    if let state = box.state { self.pipelines[name] = state } else {
                        self.missing.insert(name)
                        synthLog.error("Pipeline \(name) failed: \(error?.localizedDescription ?? "unknown")")
                    }
                }
            }
        }
    }

    private func visualPipeline(_ function: String) -> MTLRenderPipelineState? {
        if let pipeline = pipelines[function] { return pipeline }
        guard !missing.contains(function), !pending.contains(function) else { return nil }
        guard let pipeline = makePipeline(function, format: .rgba16Float) else {
            missing.insert(function)
            synthLog.error("Visual function \(function) is missing; using the fallback")
            return nil
        }
        pipelines[function] = pipeline
        return pipeline
    }

    private func postPipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let pipeline = postPipelines[format.rawValue] { return pipeline }
        let pipeline = makePipeline("synth_post", format: format)
        postPipelines[format.rawValue] = pipeline
        return pipeline
    }

    private func makePipeline(_ fragment: String, format: MTLPixelFormat) -> MTLRenderPipelineState? {
        guard let vertex = library.makeFunction(name: "synth_vertex"),
              let fragmentFunction = library.makeFunction(name: fragment) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = fragment
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragmentFunction
        descriptor.colorAttachments[0].pixelFormat = format
        do {
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            synthLog.error("Pipeline \(fragment) failed: \(error.localizedDescription)")
            return nil
        }
    }

    /// Additive point sprites into the particle layer.
    private func makeParticlePipeline() -> MTLRenderPipelineState? {
        guard let vertex = library.makeFunction(name: "synth_particle_vertex"),
              let fragment = library.makeFunction(name: "synth_particle_fragment") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "synth_particles"
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.inputPrimitiveTopology = .point
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .rgba16Float
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .one
        do {
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            synthLog.error("Particle pipeline failed: \(error.localizedDescription)")
            return nil
        }
    }
}

/// Carries a compiled pipeline from Metal's completion thread back to the main actor.
nonisolated struct SynthPipelineBox: @unchecked Sendable {
    let state: MTLRenderPipelineState?
}

/// GPU frame times, written from Metal's completion thread.
nonisolated final class SynthGPUTiming: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Double] = []

    func record(_ seconds: Double) {
        lock.lock()
        samples.append(seconds)
        if samples.count > 60 { samples.removeFirst(samples.count - 60) }
        lock.unlock()
    }

    var average: Double {
        lock.lock()
        defer { lock.unlock() }
        return samples.isEmpty ? 0 : samples.reduce(0, +) / Double(samples.count)
    }

    var sampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return samples.count
    }

    func reset() {
        lock.lock()
        samples.removeAll()
        lock.unlock()
    }
}
