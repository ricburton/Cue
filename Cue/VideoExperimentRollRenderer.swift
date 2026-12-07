import MetalKit
import UIKit
import simd

struct VideoExperimentRollGrid: Equatable {
    let width: Double
    let height: Double
    let count: Int
    let columns: Int
    let tileWidth: Double
    let tileHeight: Double
    let gap = 9.0
    let left: Double
    let padding: Double

    init(width: Double, height: Double, count: Int) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.count = max(0, count)
        columns = max(1, Int((max(1, width - 32) + 9) / 81))
        tileWidth = min(120, max(1, (width - 32 - Double(columns - 1) * 9) / Double(columns)))
        tileHeight = tileWidth / 1.4
        left = (width - Double(columns) * tileWidth - Double(columns - 1) * 9) / 2
        padding = max(16, (height - tileHeight) / 2)
    }
    var rows: Int { count == 0 ? 0 : (count - 1) / columns + 1 }
    var pitch: Double { tileHeight + gap }
    var contentHeight: Double { max(height, padding * 2 + Double(rows) * pitch - gap) }
    func rect(_ index: Int) -> CGRect {
        CGRect(x: left + Double(index % columns) * (tileWidth + gap),
               y: padding + Double(index / columns) * pitch, width: tileWidth, height: tileHeight)
    }
    func centeredOffset(for index: Int) -> Double {
        min(max(0, rect(index).midY - height / 2), max(0, contentHeight - height))
    }
    func indices(offset: Double, span: Double, extraRows: Int = 0) -> [Int] {
        guard count > 0 else { return [] }
        let center = offset + height / 2
        let first = max(0, min(rows - 1, Int(floor((center - span - padding - tileHeight) / pitch)) - extraRows))
        let last = max(first, min(rows - 1, Int(ceil((center + span - padding) / pitch)) + extraRows))
        return Array((first * columns)..<min(count, (last + 1) * columns))
    }
}

struct VideoExperimentRollVertex {
    var position: SIMD4<Float>
    var uv: SIMD2<Float>
    var surface: SIMD2<Float>
}
private struct RollCardUniform {
    var metrics: SIMD4<Float>
    var image: SIMD4<Float>
}
struct VideoExperimentRollHit {
    let index: Int
    let uv: CGPoint
}

/// One mesh/camera drives the image, border, progress, heart, and hit coordinates.
final class VideoExperimentRollRenderer: NSObject, MTKViewDelegate {
    private struct Texture { let value: MTLTexture; let aspect: Float }
    private struct Packet { let index: Int; let start: Int; let count: Int }
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let textureLoader: MTKTextureLoader
    private let heart: MTLTexture
    private let neutral: Texture
    private var placeholder: Texture
    private var textures: [Int: Texture] = [:]
    private var vertexBuffers: [MTLBuffer] = []
    private var bufferIndex = 0
    private let inFlight = DispatchSemaphore(value: 3)
    private let capacity = 65_536
    private var needsRetry = false
    private var submittedFrame = 0
    private var presentedFrame = 0
    private var interactionEpoch = 0
    private weak var view: MTKView?
    private var displayedVertices: [VideoExperimentRollVertex] = []
    private var displayedPackets: [Packet] = []
    private var displayedSize = CGSize.zero
    private var displayedOffset = Double.nan
    private(set) var displayedBounds: [Int: CGRect] = [:]
    var context: VideoExperimentDesignContext?
    var grid = VideoExperimentRollGrid(width: 1, height: 1, count: 0)
    var offset = 0.0
    var reducedMotion = false
    var onRendered: (() -> Void)?

    init(view: MTKView) throws {
        guard let device = view.device, let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertex = library.makeFunction(name: "cueRollVertex"),
              let fragment = library.makeFunction(name: "cueRollFragment") else {
            throw NSError(domain: "Cue.Roll", code: 1, userInfo: [NSLocalizedDescriptionKey: "The curved renderer is unavailable."])
        }
        self.device = device
        self.queue = queue
        textureLoader = MTKTextureLoader(device: device)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let blank = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            UIColor.secondarySystemBackground.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let blankTexture = try textureLoader.newTexture(cgImage: blank.cgImage!, options: [.SRGB: false])
        placeholder = Texture(value: blankTexture, aspect: 1.4)
        neutral = placeholder
        let heartImage = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).image { _ in
            UIImage(systemName: "heart.fill")?.withTintColor(.white, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 2, y: 4, width: 60, height: 56))
        }
        heart = try textureLoader.newTexture(cgImage: heartImage.cgImage!, options: [.SRGB: false])
        for _ in 0..<3 {
            guard let buffer = device.makeBuffer(length: capacity * MemoryLayout<VideoExperimentRollVertex>.stride, options: .storageModeShared) else {
                throw NSError(domain: "Cue.Roll", code: 2)
            }
            vertexBuffers.append(buffer)
        }
        super.init()
        self.view = view
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.preferredFramesPerSecond = 60
        #if targetEnvironment(simulator)
        // Simulator's Metal SDK omits MTLDrawable.addPresentedHandler.
        view.presentsWithTransaction = true
        #endif
    }

    func setPlaceholder(_ image: UIImage?) {
        textures.removeAll()
        placeholder = neutral
        if let cg = image?.cgImage, let value = try? textureLoader.newTexture(cgImage: cg, options: [.SRGB: false]) {
            placeholder = Texture(value: value, aspect: Float(cg.width) / Float(cg.height))
        }
        invalidate()
    }
    func setImage(_ image: UIImage, index: Int) {
        guard let cg = image.cgImage,
              let value = try? textureLoader.newTexture(cgImage: cg, options: [.SRGB: false]) else { return }
        textures[index] = Texture(value: value, aspect: Float(cg.width) / Float(cg.height))
        invalidate()
    }
    func retainImages(_ indices: Set<Int>) { textures = textures.filter { indices.contains($0.key) } }
    func invalidateInteraction() {
        interactionEpoch += 1
        displayedVertices.removeAll()
        displayedPackets.removeAll()
        displayedBounds.removeAll()
        displayedSize = .zero
    }
    func invalidate() { view?.setNeedsDisplay() }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { invalidate() }

    func draw(in view: MTKView) {
        guard let context, grid.count > 0, grid.count == context.timeline.sections.count,
              grid.width > 1, grid.height > 1 else { return }
        guard inFlight.wait(timeout: .now()) == .success else { needsRetry = true; return }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else {
            inFlight.signal(); return
        }
        needsRetry = false
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            inFlight.signal(); return
        }
        let geometry = VideoExperimentRollGeometry(width: grid.width, height: grid.height, reducedMotion: reducedMotion)
        let generated = mesh(geometry: geometry)
        guard generated.vertices.count <= capacity else { encoder.endEncoding(); inFlight.signal(); return }
        let buffer = vertexBuffers[bufferIndex]
        bufferIndex = (bufferIndex + 1) % vertexBuffers.count
        generated.vertices.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress { buffer.contents().copyMemory(from: base, byteCount: bytes.count) }
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.setCullMode(.none)
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.setFragmentTexture(heart, index: 1)
        let active = context.activeIndex
        let favoriteIndices = Set(context.bookmarks.compactMap { context.timeline.sectionIndex(at: $0.timestamp) })
        for packet in generated.packets {
            let section = context.timeline.sections[packet.index]
            let texture = textures[packet.index] ?? placeholder
            let flags = (active == packet.index ? 1 : 0) + (favoriteIndices.contains(packet.index) ? 2 : 0)
            var uniforms = RollCardUniform(
                metrics: SIMD4(Float(grid.tileWidth), Float(grid.tileHeight), Float(section.fraction(at: context.currentTime)), Float(flags)),
                image: SIMD4(texture.aspect, 0, 0, 0)
            )
            encoder.setFragmentTexture(texture.value, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<RollCardUniform>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: packet.start, vertexCount: packet.count)
        }
        encoder.endEncoding()
        submittedFrame += 1
        let frameID = submittedFrame
        let epoch = interactionEpoch
        let size = CGSize(width: grid.width, height: grid.height)
        let frameOffset = offset
        let frameBounds = bounds(vertices: generated.vertices, packets: generated.packets)
        let publishSnapshot: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, epoch == self.interactionEpoch, frameID > self.presentedFrame else { return }
                self.presentedFrame = frameID
                self.displayedVertices = generated.vertices
                self.displayedPackets = generated.packets
                self.displayedSize = size
                self.displayedOffset = frameOffset
                self.displayedBounds = frameBounds
                self.onRendered?()
            }
        }
        #if !targetEnvironment(simulator)
        drawable.addPresentedHandler { _ in publishSnapshot() }
        #endif
        let semaphore = inFlight
        command.addCompletedHandler { [weak self] _ in
            semaphore.signal()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.needsRetry else { return }
                self.needsRetry = false
                self.invalidate()
            }
        }
        #if targetEnvironment(simulator)
        // Synchronize Metal and UIKit using Apple's transaction presentation path.
        command.commit()
        command.waitUntilScheduled()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(publishSnapshot)
        drawable.present()
        CATransaction.commit()
        #else
        command.present(drawable)
        command.commit()
        #endif
    }

    private func mesh(geometry: VideoExperimentRollGeometry) -> (vertices: [VideoExperimentRollVertex], packets: [Packet]) {
        var vertices: [VideoExperimentRollVertex] = []
        var packets: [Packet] = []
        for index in grid.indices(offset: offset, span: geometry.visibleSourceHalfSpan) {
            let rect = grid.rect(index)
            let top = rect.minY - offset - grid.height / 2
            let bottom = top + rect.height
            let startY = max(top, -geometry.visibleSourceHalfSpan)
            let endY = min(bottom, geometry.visibleSourceHalfSpan)
            guard endY > startY else { continue }
            let segments = max(1, Int(ceil((endY - startY) / 1.5)))
            let first = vertices.count
            func vertex(_ x: Double, _ y: Double) -> VideoExperimentRollVertex {
                let sample = geometry.sample(sourceY: y)
                let w = geometry.focalLength - sample.depth
                return VideoExperimentRollVertex(
                    position: SIMD4(Float(2 * x * geometry.focalLength / grid.width), Float(-2 * sample.surfaceY * geometry.focalLength / grid.height), Float(-sample.depth), Float(w)),
                    uv: SIMD2(Float((x + grid.width / 2 - rect.minX) / rect.width), Float((y - top) / rect.height)),
                    surface: SIMD2(Float(0.68 + 0.32 * sample.normalZ), 0)
                )
            }
            let left = rect.minX - grid.width / 2
            let right = rect.maxX - grid.width / 2
            for segment in 0..<segments {
                let y0 = startY + (endY - startY) * Double(segment) / Double(segments)
                let y1 = startY + (endY - startY) * Double(segment + 1) / Double(segments)
                let a = vertex(left, y0), b = vertex(right, y0), c = vertex(left, y1), d = vertex(right, y1)
                vertices.append(contentsOf: [a, b, c, b, d, c])
            }
            packets.append(Packet(index: index, start: first, count: vertices.count - first))
        }
        return (vertices, packets)
    }

    private func screen(_ vertex: VideoExperimentRollVertex) -> CGPoint {
        CGPoint(x: Double(vertex.position.x / vertex.position.w + 1) * grid.width / 2,
                y: Double(1 - vertex.position.y / vertex.position.w) * grid.height / 2)
    }
    private func bounds(vertices: [VideoExperimentRollVertex], packets: [Packet]) -> [Int: CGRect] {
        var result: [Int: CGRect] = [:]
        for packet in packets {
            let points = vertices[packet.start..<(packet.start + packet.count)].map(screen)
            guard let first = points.first else { continue }
            var rect = CGRect(origin: first, size: .zero)
            for point in points { rect = rect.union(CGRect(origin: point, size: .zero)) }
            if rect.height >= 2 { result[packet.index] = rect }
        }
        return result
    }

    /// Perspective-correct triangle interpolation matches Metal's fragment UVs.
    func hitTest(_ point: CGPoint) -> VideoExperimentRollHit? {
        guard displayedSize == CGSize(width: grid.width, height: grid.height), displayedOffset == offset else { return nil }
        for packet in displayedPackets.reversed() {
            guard displayedBounds[packet.index]?.contains(point) == true else { continue }
            for index in stride(from: packet.start, to: packet.start + packet.count, by: 3) {
                let a = displayedVertices[index], b = displayedVertices[index + 1], c = displayedVertices[index + 2]
                let pa = screen(a), pb = screen(b), pc = screen(c)
                let denominator = (pb.y - pc.y) * (pa.x - pc.x) + (pc.x - pb.x) * (pa.y - pc.y)
                guard abs(denominator) > 0.000001 else { continue }
                let u = ((pb.y - pc.y) * (point.x - pc.x) + (pc.x - pb.x) * (point.y - pc.y)) / denominator
                let v = ((pc.y - pa.y) * (point.x - pc.x) + (pa.x - pc.x) * (point.y - pc.y)) / denominator
                let t = 1 - u - v
                guard u >= -0.00001, v >= -0.00001, t >= -0.00001 else { continue }
                let weights = SIMD3(Float(u) / a.position.w, Float(v) / b.position.w, Float(t) / c.position.w)
                let uv = (a.uv * weights.x + b.uv * weights.y + c.uv * weights.z) / (weights.x + weights.y + weights.z)
                let p = CGPoint(x: Double(uv.x) * grid.tileWidth, y: Double(uv.y) * grid.tileHeight)
                let radius = min(9, min(grid.tileWidth, grid.tileHeight) * 0.24)
                let qx = abs(p.x - grid.tileWidth / 2) - (grid.tileWidth / 2 - radius)
                let qy = abs(p.y - grid.tileHeight / 2) - (grid.tileHeight / 2 - radius)
                let distance = hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - radius
                guard distance <= 0 else { return nil }
                return VideoExperimentRollHit(index: packet.index, uv: CGPoint(x: Double(uv.x), y: Double(uv.y)))
            }
        }
        return nil
    }
}
