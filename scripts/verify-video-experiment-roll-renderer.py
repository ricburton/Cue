#!/usr/bin/env python3
"""Portable source-backed checks of the actual Tiles 2 mesh and hit methods.

Run from any directory: python3 scripts/verify-video-experiment-roll-renderer.py
Compiles extracted production Swift in a temporary directory. No app/UI/GPU work.
The fragment-shape oracle tests mathematical shape coverage, not edge antialiasing.
"""
from pathlib import Path
import hashlib
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
RENDERER = ROOT / 'Cue/VideoExperimentRollRenderer.swift'
GEOMETRY = ROOT / 'Cue/VideoExperimentRollGeometry.swift'
SHADER = ROOT / 'Cue/VideoExperimentRollShaders.metal'
CONTROLLER = ROOT / 'Cue/VideoExperimentRollingTilesView.swift'
source = RENDERER.read_text()


def declaration(text, marker):
    start = text.index(marker)
    opening = text.index('{', start)
    depth = 1
    cursor = opening + 1
    while depth:
        depth += (text[cursor] == '{') - (text[cursor] == '}')
        cursor += 1
    return text[start:cursor]


declarations = '\n'.join(declaration(source, marker) for marker in [
    'struct VideoExperimentRollGrid:',
    'struct VideoExperimentRollVertex {',
    'struct VideoExperimentRollHit {'
])
methods = '\n'.join(declaration(source, marker).replace('private func ', 'func ', 1) for marker in [
    'private func mesh(', 'private func screen(', 'private func bounds(', 'func hitTest('
])
packet = declaration(source, 'private struct Packet {').replace('private ', '', 1)

# Keep the independent coverage/heart oracle explicitly tied to production policy.
shader = SHADER.read_text()
controller = CONTROLLER.read_text()
for expression in [
    'float radius = min(9.0, min(size.x, size.y) * 0.24);',
    'float2 center = float2(size.x - 15.0, 15.0);',
    'return float4(color * coverage, coverage);'
]:
    assert expression in shader, f'Review changed fragment policy: {expression}'
heart_start = controller.index('        let p = CGPoint(x: hit.uv.x * grid.tileWidth')
heart_end = controller.index('\n        if inHeart', heart_start)
heart_policy = controller[heart_start:heart_end]

harness = r'''
final class RendererHarness {
    PACKET
    var grid: VideoExperimentRollGrid
    var offset = 0.0
    var displayedVertices: [VideoExperimentRollVertex] = []
    var displayedPackets: [Packet] = []
    var displayedSize = CGSize.zero
    var displayedOffset = 0.0
    var displayedBounds: [Int: CGRect] = [:]
    init(grid: VideoExperimentRollGrid) { self.grid = grid }
    func prepare(reducedMotion: Bool) {
        let geometry = VideoExperimentRollGeometry(width: grid.width, height: grid.height, reducedMotion: reducedMotion)
        let generated = mesh(geometry: geometry)
        displayedVertices = generated.vertices
        displayedPackets = generated.packets
        displayedSize = CGSize(width: grid.width, height: grid.height)
        displayedOffset = offset
        displayedBounds = bounds(vertices: generated.vertices, packets: generated.packets)
    }
    func heartContains(_ hit: VideoExperimentRollHit) -> Bool {
        HEART_POLICY
        return inHeart
    }
    METHODS
}
'''.replace('PACKET', packet).replace('HEART_POLICY', heart_policy).replace('METHODS', methods)

checks = r'''
var categories: [String: Int] = [:]
var maximumUVError = 0.0
var maximumVertexError = 0.0
var tinyRenderedPackets = 0
var curvedPackets = 0
func expect(_ condition: Bool, _ kind: String, _ description: String) {
    categories[kind, default: 0] += 1
    precondition(condition, "\(kind): \(description)")
}

// Forward the actual homogeneous triangle before perspective division. This is
// independent of the production inverse barycentric calculation under test.
func forward(_ harness: RendererHarness, _ triangle: Int, _ beta: SIMD3<Double>) -> (CGPoint, CGPoint) {
    let a = harness.displayedVertices[triangle]
    let b = harness.displayedVertices[triangle + 1]
    let c = harness.displayedVertices[triangle + 2]
    let clip = SIMD4<Double>(a.position) * beta.x + SIMD4<Double>(b.position) * beta.y + SIMD4<Double>(c.position) * beta.z
    let uv = SIMD2<Double>(a.uv) * beta.x + SIMD2<Double>(b.uv) * beta.y + SIMD2<Double>(c.uv) * beta.z
    return (CGPoint(x: (clip.x / clip.w + 1) * harness.grid.width / 2,
                    y: (1 - clip.y / clip.w) * harness.grid.height / 2),
            CGPoint(x: uv.x, y: uv.y))
}

func forwardUV(_ harness: RendererHarness, _ packet: RendererHarness.Packet, _ uv: CGPoint) -> CGPoint? {
    for index in stride(from: packet.start, to: packet.start + packet.count, by: 3) {
        let a = SIMD2<Double>(harness.displayedVertices[index].uv)
        let b = SIMD2<Double>(harness.displayedVertices[index + 1].uv)
        let c = SIMD2<Double>(harness.displayedVertices[index + 2].uv)
        let determinant = (b.y - c.y) * (a.x - c.x) + (c.x - b.x) * (a.y - c.y)
        let u = ((b.y - c.y) * (uv.x - c.x) + (c.x - b.x) * (uv.y - c.y)) / determinant
        let v = ((c.y - a.y) * (uv.x - c.x) + (a.x - c.x) * (uv.y - c.y)) / determinant
        let t = 1 - u - v
        if min(u, v, t) >= -1e-8 { return forward(harness, index, SIMD3(u, v, t)).0 }
    }
    return nil
}

// An independent nearest-point/circle definition of the rounded rectangle.
func roundedContains(_ uv: CGPoint, _ grid: VideoExperimentRollGrid) -> Bool {
    let radius = min(9, min(grid.tileWidth, grid.tileHeight) * 0.24)
    let x = uv.x * grid.tileWidth, y = uv.y * grid.tileHeight
    let nearestX = min(max(x, radius), grid.tileWidth - radius)
    let nearestY = min(max(y, radius), grid.tileHeight - radius)
    return hypot(x - nearestX, y - nearestY) <= radius
}

let sizes: [(Double, Double)] = [(402, 417), (393, 350), (852, 160), (852, 80), (768, 1000), (1024, 500)]
for (width, height) in sizes {
    // 47 leaves a partial final row in several viewports; 1 covers a short mix.
    for count in [1, 47] {
        let grid = VideoExperimentRollGrid(width: width, height: height, count: count)
        for reduced in [false, true] {
            let geometry = VideoExperimentRollGeometry(width: width, height: height, reducedMotion: reduced)
            let harness = RendererHarness(grid: grid)
            for fraction in [0.0, 0.237, 0.613, 1.0] {
                harness.offset = max(0, grid.contentHeight - height) * fraction
                harness.prepare(reducedMotion: reduced)
                let packets = harness.displayedPackets
                expect(Set(packets.map(\.index)).count == packets.count, "cell", "No duplicate mesh packets")
                for packet in packets {
                    expect(packet.index >= 0 && packet.index < count, "cell", "Partial-row packet indices stay in the library")
                    let rect = grid.rect(packet.index)
                    let uniqueVertices = stride(from: packet.start, to: packet.start + packet.count, by: 3)
                    var depths = Set<Int>()
                    for index in uniqueVertices {
                        let vertex = harness.displayedVertices[index]
                        let x = rect.minX + Double(vertex.uv.x) * rect.width
                        let y = rect.minY + Double(vertex.uv.y) * rect.height
                        let expected = geometry.project(contentX: x, contentY: y, scrollOffset: harness.offset)
                        let actual = harness.screen(vertex)
                        let error = hypot(actual.x - expected.x, actual.y - expected.y)
                        maximumVertexError = max(maximumVertexError, error)
                        expect(error < 0.0002, "vertex", "Homogeneous mesh matches the production surface camera")
                        expect(vertex.position.z >= 0 && vertex.position.z <= vertex.position.w, "clip", "Visible geometry lies within Metal near/far depth planes")
                        expect(vertex.uv.y >= -0.000001 && vertex.uv.y <= 1.000001, "clip", "Tangent clipping retains original card UVs")
                        depths.insert(Int((vertex.position.z * 1000).rounded()))
                    }
                    if depths.count > 3 { curvedPackets += 1 }
                    if harness.displayedBounds[packet.index] == nil {
                        tinyRenderedPackets += 1
                        continue // Existing renderer deliberately omits sub-2pt hit bounds.
                    }
                    let triangleCount = packet.count / 3
                    let sampleTriangles = Set([0, 1, triangleCount / 4, triangleCount / 2, max(0, triangleCount - 2), triangleCount - 1])
                    for triangle in sampleTriangles {
                        for beta in [SIMD3<Double>(0.2, 0.3, 0.5), SIMD3<Double>(0.65, 0.2, 0.15)] {
                            let (point, expectedUV) = forward(harness, packet.start + triangle * 3, beta)
                            let hit = harness.hitTest(point)
                            if roundedContains(expectedUV, grid) {
                                expect(hit?.index == packet.index, "UV", "An opaque triangle sample resolves to its actual cell")
                                if let hit {
                                    let error = hypot(hit.uv.x - expectedUV.x, hit.uv.y - expectedUV.y)
                                    maximumUVError = max(maximumUVError, error)
                                    expect(error < 0.003, "UV", "Perspective-correct hit UV matches homogeneous forward UV")
                                }
                            } else {
                                expect(hit == nil, "corner", "Transparent rounded-corner fragments reject taps")
                            }
                        }
                    }
                    for uv in [CGPoint(x: 0.002, y: 0.002), CGPoint(x: 0.998, y: 0.002), CGPoint(x: 0.002, y: 0.998), CGPoint(x: 0.998, y: 0.998)] {
                        if let point = forwardUV(harness, packet, uv) {
                            expect(harness.hitTest(point) == nil, "corner", "Clipped and uncut source corners remain transparent")
                        }
                    }
                    let heartCenter = CGPoint(x: (grid.tileWidth - 15) / grid.tileWidth, y: 15 / grid.tileHeight)
                    for delta in [0.0, -11.5, -12.5] {
                        let uv = CGPoint(x: heartCenter.x + delta / grid.tileWidth, y: heartCenter.y)
                        guard let point = forwardUV(harness, packet, uv), roundedContains(uv, grid) else { continue }
                        guard let hit = harness.hitTest(point) else { preconditionFailure("Visible heart source point must resolve to a card") }
                        expect(hit.index == packet.index, "heart", "The displayed heart and image select the same cell")
                        expect(harness.heartContains(hit) == (abs(delta) <= 12), "heart", "Same-source heart centre and expanded hit boundary remain aligned")
                    }
                }
                expect(harness.hitTest(CGPoint(x: -1, y: height / 2)) == nil, "gap", "Outside viewport is not a tile")
                expect(harness.hitTest(CGPoint(x: width + 1, y: height / 2)) == nil, "gap", "Outside opposite viewport edge is not a tile")
                if !reduced {
                    expect(harness.hitTest(CGPoint(x: width / 2, y: 0)) == nil, "gap", "White space above tangent rejects taps")
                    expect(harness.hitTest(CGPoint(x: width / 2, y: height)) == nil, "gap", "White space below tangent rejects taps")
                }
                if let packet = packets.first, let point = forwardUV(harness, packet, CGPoint(x: 0.5, y: 0.5)) {
                    harness.offset += 1
                    expect(harness.hitTest(point) == nil, "freshness", "A new scroll offset rejects a stale displayed mesh")
                    harness.offset = harness.displayedOffset
                    harness.displayedSize = .zero
                    expect(harness.hitTest(point) == nil, "freshness", "A changed viewport rejects a stale displayed mesh")
                    harness.displayedSize = CGSize(width: width, height: height)
                }
            }
            // Centre every actual cell to test index selection and adjacent gaps.
            for index in 0..<count {
                harness.offset = grid.centeredOffset(for: index)
                harness.prepare(reducedMotion: reduced)
                let rect = grid.rect(index)
                let center = geometry.project(contentX: rect.midX, contentY: rect.midY, scrollOffset: harness.offset)
                expect(harness.hitTest(CGPoint(x: center.x, y: center.y))?.index == index, "cell", "Every first/middle/last section resolves to itself")
                let rightGap = geometry.project(contentX: rect.maxX + grid.gap / 2, contentY: rect.midY, scrollOffset: harness.offset)
                expect(harness.hitTest(CGPoint(x: rightGap.x, y: rightGap.y)) == nil, "gap", "Horizontal inter-cell gaps reject taps")
                let lowerGap = geometry.project(contentX: rect.midX, contentY: rect.maxY + grid.gap / 2, scrollOffset: harness.offset)
                expect(harness.hitTest(CGPoint(x: lowerGap.x, y: lowerGap.y)) == nil, "gap", "Vertical inter-cell gaps reject taps")
            }
        }
    }
}
expect(curvedPackets > 0, "curve", "Actual renderer tessellation changes depth within individual cards")
print("Tiles 2 renderer: \(categories.values.reduce(0, +)) checks passed")
for key in categories.keys.sorted() { print("  \(key): \(categories[key]!)") }
print("Maximum UV error: \(maximumUVError); maximum vertex screen error: \(maximumVertexError)pt")
print("Curved card packets: \(curvedPackets); rendered packets below the existing hit-bound threshold: \(tinyRenderedPackets)")
'''

for path in [GEOMETRY, RENDERER, SHADER, CONTROLLER]:
    print(f'SHA256 {path.name} {hashlib.sha256(path.read_bytes()).hexdigest()}', flush=True)
with tempfile.TemporaryDirectory(prefix='cue-roll-renderer-') as temporary:
    swift = Path(temporary) / 'main.swift'
    binary = Path(temporary) / 'verify'
    swift.write_text('import Foundation\nimport CoreGraphics\n' + GEOMETRY.read_text() + '\n' + declarations + '\n' + harness + checks)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-default-isolation', 'MainActor', str(swift), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
