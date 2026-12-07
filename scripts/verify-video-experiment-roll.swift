// Run from the repository root:
// xcrun swiftc -swift-version 6 -default-isolation MainActor \
//   Cue/VideoExperimentRollGeometry.swift scripts/verify-video-experiment-roll.swift \
//   -o /tmp/cue-video-experiment-roll-verify && /tmp/cue-video-experiment-roll-verify

import Foundation

@main
struct VerifyVideoExperimentRoll {
    static func main() async {
        let checks = await Task.detached { verify() }.value
        print("Video experiment roll: \(checks) checks passed")
    }

    nonisolated static func verify() -> Int {
        var checks = 0
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }
        func close(_ actual: Double, _ expected: Double, _ message: String, tolerance: Double = 1e-7) {
            expect(abs(actual - expected) <= tolerance, message)
        }

        for (width, height) in [(402.0, 417.0), (393, 350), (852, 160), (852, 80), (768, 1000), (1024, 500)] {
            let geometry = VideoExperimentRollGeometry(width: width, height: height)
            expect(geometry.isValid && geometry.radius > 0, "Normal viewport creates a roll")
            expect(geometry.horizonAngle > 80 * .pi / 180, "Visible curvature includes more than eighty degrees")
            expect(geometry.horizonAngle < .pi / 2, "Camera tangent occurs before the backfacing plane")
            expect(geometry.visibleSourceHalfSpan > geometry.visibleScreenHalfSpan, "Curvature compresses arc length instead of hiding it early")
            let edge = geometry.sample(sourceY: geometry.visibleSourceHalfSpan)
            let edgeFacing = edge.normalZ * (geometry.focalLength - edge.depth) - edge.normalY * edge.surfaceY
            close(edgeFacing, 0, "Mesh limit is the true camera tangent", tolerance: 1e-8)
            expect(edge.visible, "The exact horizon vertex remains available for clipping")
            expect(!geometry.sample(sourceY: geometry.visibleSourceHalfSpan + 0.001).visible, "Backfacing vertices are occluded")

            for direction in [-1.0, 1.0] {
                let epsilon = 1e-5
                let join = direction * geometry.flatHalf
                let front = geometry.sample(sourceY: join)
                let corner = geometry.sample(sourceY: join + direction * epsilon)
                close(front.surfaceY, join, "Flat face retains its source coordinates")
                close(corner.surfaceY, join + direction * epsilon, "Corner joins with continuous unit tangent")
                close(corner.depth, 0, "Depth starts continuously")
                close(corner.normalY, 0, "Normal starts continuously", tolerance: 1e-6)
                close(corner.normalZ, 1, "Front normal is unchanged at join")

                let quarterSource = direction * (geometry.flatHalf + geometry.radius * .pi / 2)
                let quarter = geometry.sample(sourceY: quarterSource)
                let behind = geometry.sample(sourceY: quarterSource + direction * epsilon)
                close(quarter.surfaceY, direction * (geometry.flatHalf + geometry.radius), "Full ninety-degree corner exists in the surface")
                close(quarter.depth, -geometry.radius, "Quarter-circle reaches full depth")
                close(behind.surfaceY, quarter.surfaceY, "Receding plane has continuous y")
                close(behind.depth, quarter.depth - epsilon, "Receding plane has continuous depth tangent")
                expect(!quarter.visible && !behind.visible, "Surface behind the tangent is not drawn")
            }

            var previousY = -Double.infinity
            for step in 0...1000 {
                let sourceY = -geometry.visibleSourceHalfSpan + 2 * geometry.visibleSourceHalfSpan * Double(step) / 1000
                let point = geometry.sample(sourceY: sourceY)
                let opposite = geometry.sample(sourceY: -sourceY)
                close(point.surfaceY, -opposite.surfaceY, "Top and bottom positions mirror")
                close(point.depth, opposite.depth, "Top and bottom depths match")
                close(point.normalY, -opposite.normalY, "Normals mirror around the middle")
                close(point.normalZ, opposite.normalZ, "Both edges bend equally")
                close(point.normalY * point.normalY + point.normalZ * point.normalZ, 1, "Normals stay unit length")
                expect(point.visible && point.depth <= 0, "Every clipped mesh vertex lies on the visible receding face")

                let projected = geometry.project(sourceX: 0, sourceY: sourceY)
                expect(projected.y > previousY, "Front mesh ordering never folds or reverses")
                previousY = projected.y
                expect(projected.perspective > 0 && projected.perspective <= 1, "Shared camera has a positive denominator")

                for sourceX in [-width / 2, -width * 0.2, 0, width * 0.2, width / 2] {
                    let screen = geometry.project(sourceX: sourceX, sourceY: sourceY)
                    guard let hit = geometry.inverse(screenX: screen.x, screenY: screen.y) else {
                        preconditionFailure("A visible surface point must have an inverse")
                    }
                    close(hit.sourceX, sourceX, "Inverse restores the original column")
                    close(hit.sourceY, sourceY, "Inverse restores the same curved source row", tolerance: 1e-5)
                }
            }

            // An image crossing the bend is genuinely curved; one planar tile
            // transform cannot reproduce these three source vertices.
            let start = geometry.flatHalf + geometry.radius * 0.2
            let middle = geometry.flatHalf + geometry.radius * 0.6
            let end = geometry.flatHalf + geometry.radius
            let a = geometry.sample(sourceY: start)
            let b = geometry.sample(sourceY: middle)
            let c = geometry.sample(sourceY: end)
            expect(abs(b.depth - (a.depth + c.depth) / 2) > 0.1, "A tile must bend internally instead of remaining a rigid plane")

            expect(geometry.inverse(screenX: width / 2, screenY: 0) == nil, "White space beyond top silhouette is not hittable")
            expect(geometry.inverse(screenX: width / 2, screenY: height) == nil, "White space beyond bottom silhouette is not hittable")
            expect(geometry.inverse(screenX: 0, screenY: height / 2 + geometry.visibleScreenHalfSpan) == nil, "Outside the receded side boundary is not hittable")

            let flat = VideoExperimentRollGeometry(width: width, height: height, reducedMotion: true)
            for x in stride(from: 0.0, through: width, by: width / 8) {
                for y in stride(from: 0.0, through: height, by: height / 8) {
                    let screen = flat.project(contentX: x, contentY: y + 123, scrollOffset: 123)
                    close(screen.x, x, "Reduce Motion is exact horizontal identity")
                    close(screen.y, y, "Reduce Motion is ordinary native scrolling")
                    close(screen.perspective, 1, "Reduce Motion never scales")
                    let point = flat.sample(sourceY: y - height / 2)
                    expect(point.depth == 0 && point.normalZ == 1, "Reduce Motion has no depth or tilt")
                }
            }
        }

        // Four hours at five minutes per tile: all 48 real navigation slots can
        // move into the flat face and resolve to their own original content hit.
        let grid = VideoExperimentRollGeometry(width: 402, height: 417)
        let columns = 4
        let gap = 9.0
        let horizontalInset = 16.0
        let tileWidth = (grid.width - horizontalInset * 2 - gap * Double(columns - 1)) / Double(columns)
        let tileHeight = tileWidth / 1.4
        let pitch = tileHeight + gap
        let verticalInset = grid.height / 2 - tileHeight / 2
        let maximumOffset = 11 * pitch
        for index in 0..<48 {
            let row = index / columns
            let column = index % columns
            let x = horizontalInset + Double(column) * (tileWidth + gap) + tileWidth / 2
            let y = verticalInset + Double(row) * pitch + tileHeight / 2
            let offset = min(maximumOffset, max(0, y - grid.height / 2))
            let screen = grid.project(contentX: x, contentY: y, scrollOffset: offset)
            expect(screen.visible, "Every mix section reaches the front face")
            close(screen.y, grid.height / 2, "First, last, and middle rows can all be centred")
            guard let hit = grid.inverse(screenX: screen.x, screenY: screen.y, scrollOffset: offset) else {
                preconditionFailure("Every centred section must remain tappable")
            }
            close(hit.x, x, "Grid hit preserves the selected column")
            close(hit.y, y, "Grid hit preserves the selected section")
        }

        for offset in stride(from: 0.0, through: maximumOffset, by: maximumOffset / 20) {
            guard let range = grid.visibleContentYRange(scrollOffset: offset) else { preconditionFailure("Valid visible range") }
            for row in 0..<12 {
                let tileTop = verticalInset + Double(row) * pitch
                let tileBottom = tileTop + tileHeight
                let lower = max(tileTop, range.lowerBound)
                let upper = min(tileBottom, range.upperBound)
                guard lower < upper else { continue }
                var previous = -Double.infinity
                for strip in 0...32 {
                    let contentY = lower + (upper - lower) * Double(strip) / 32
                    let point = grid.project(contentX: 201, contentY: contentY, scrollOffset: offset)
                    expect(point.y >= previous, "Clipped 32-strip tile meshes preserve vertex ordering")
                    previous = point.y
                    expect(point.x.isFinite && point.y.isFinite, "Tessellated vertices remain finite")
                }
            }
        }

        for size in [0.0, -1, Double.nan, .infinity, .greatestFiniteMagnitude] {
            let invalid = VideoExperimentRollGeometry(width: size, height: size)
            expect(!invalid.isValid, "Invalid geometry is marked unusable")
            expect(!invalid.sample(sourceY: 0).visible, "Invalid geometry renders no visible vertices")
            expect(invalid.inverse(screenX: 0, screenY: 0) == nil, "Invalid geometry accepts no hit")
        }
        expect(grid.inverse(screenX: .nan, screenY: 0) == nil, "NaN touch is rejected")
        expect(grid.visibleContentYRange(scrollOffset: .infinity) == nil, "Invalid scroll offset is rejected")
        expect(!grid.project(sourceX: .infinity, sourceY: 0).visible, "Invalid vertices are rejected")

        return checks
    }
}
