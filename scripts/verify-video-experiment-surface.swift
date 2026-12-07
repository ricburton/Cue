// Run from the repository root:
// xcrun swiftc -swift-version 6 -default-isolation MainActor \
//   Cue/VideoExperimentSurface.swift scripts/verify-video-experiment-surface.swift \
//   -o /tmp/cue-video-experiment-surface-verify && /tmp/cue-video-experiment-surface-verify

import Foundation

@main
struct VerifyVideoExperimentSurface {
    static func main() async {
        let checks = await Task.detached { verify() }.value
        print("Video experiment surface: \(checks) checks passed")
    }

    nonisolated static func verify() -> Int {
        var checks = 0
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            checks += 1
            precondition(condition(), message)
        }
        func close(_ actual: Double, _ expected: Double, _ message: String, tolerance: Double = 1e-8) {
            expect(abs(actual - expected) <= tolerance, message)
        }
        func projectedY(_ sample: VideoExperimentSurface.Sample, height: Double) -> Double {
            let focal = VideoExperimentSurface.focalLength
            return height / 2 + (sample.surfaceY - height / 2) * focal / (focal - sample.depth)
        }

        for height in [48.0, 100, 180, 250, 400, 600, 844, 1024, 1366, 2000] {
            let middle = height / 2
            let radius = VideoExperimentSurface.radius(height: height)
            let band = VideoExperimentSurface.flatHalfBand(height: height)
            let maxAngle = VideoExperimentSurface.maximumAngle(height: height)
            expect(radius > 0 && radius <= 120, "Radius remains positive and bounded")
            expect(maxAngle > 0 && maxAngle < .pi / 2, "Visible roll cannot turn away from camera")

            let center = VideoExperimentSurface.sample(forCenterY: middle, viewportHeight: height)
            expect(center.surfaceY == middle && center.depth == 0 && center.rotationRadians == 0 && center.opacity == 1,
                   "Centre is perfectly flat and readable")

            let epsilon = 1e-5
            for direction in [-1.0, 1.0] {
                let boundary = middle + direction * band
                let atBoundary = VideoExperimentSurface.sample(forCenterY: boundary, viewportHeight: height)
                let justOutside = VideoExperimentSurface.sample(forCenterY: boundary + direction * epsilon, viewportHeight: height)
                close(atBoundary.surfaceY, boundary, "Flat-to-roll position is continuous")
                close(justOutside.surfaceY, boundary + direction * epsilon, "The curved sheet starts with unit spacing", tolerance: 1e-9)
                close(justOutside.depth, 0, "Depth has no jump", tolerance: 1e-9)
                close(justOutside.rotationRadians, 0, "Rotation has no jump", tolerance: 1e-5)

                let cap = VideoExperimentSurface.sample(forCenterY: middle + direction * (band + radius * maxAngle + 0.01), viewportHeight: height)
                expect(cap.opacity == 0, "Rows disappear before the angle clamps")
            }

            var previousProjected = -Double.infinity
            var previousOpacity = 1.0
            for step in 0...1000 {
                let distance = Double(step) / 1000 * (band + radius * maxAngle + 20)
                let bottom = VideoExperimentSurface.sample(forCenterY: middle + distance, viewportHeight: height)
                let top = VideoExperimentSurface.sample(forCenterY: middle - distance, viewportHeight: height)
                close(top.surfaceY + bottom.surfaceY, height, "Surface positions are top/bottom symmetric")
                close(top.depth, bottom.depth, "Both edges recede equally")
                close(top.rotationRadians, -bottom.rotationRadians, "Top and bottom bend in opposite directions")
                close(top.opacity, bottom.opacity, "Edge fading is symmetric")
                expect(bottom.depth <= 0, "No tile moves in front of the centre plane")
                expect((0...1).contains(bottom.opacity), "Opacity remains bounded")
                expect(bottom.opacity <= previousOpacity + 1e-12, "Fade cannot brighten toward an edge")
                previousOpacity = bottom.opacity

                let projected = projectedY(bottom, height: height)
                expect(projected >= previousProjected - 1e-9, "Projected row order never reverses")
                if step > 0, bottom.opacity > 0 {
                    expect(projected > previousProjected, "Visible row centres remain strictly separated")
                }
                previousProjected = projected

                let angle = abs(bottom.rotationRadians)
                let spacingNumerator = (VideoExperimentSurface.focalLength + radius) * cos(angle)
                    - radius - band * sin(angle)
                expect(spacingNumerator > 0, "Visible tangent spacing stays on the near side of the projection horizon")
            }

            let positions = stride(from: -height, through: height * 2, by: max(1, height / 50)).map { $0 }
            let forward = positions.map { VideoExperimentSurface.sample(forCenterY: $0, viewportHeight: height) }
            let backward = positions.reversed().map { VideoExperimentSurface.sample(forCenterY: $0, viewportHeight: height) }.reversed()
            expect(forward.elementsEqual(backward), "Reversing scroll direction produces exactly the same surface")

            // Verify tangent tile quads, not just their centres. This is the same
            // local-v/shared-camera projection used by the SwiftUI homography.
            func projectedEdge(center: Double, localY: Double) -> (y: Double, opacity: Double) {
                let sample = VideoExperimentSurface.sample(forCenterY: center, viewportHeight: height)
                let worldY = sample.surfaceY - middle + localY * cos(sample.rotationRadians)
                let worldZ = sample.depth + localY * sin(sample.rotationRadians)
                let denominator = VideoExperimentSurface.focalLength - worldZ
                expect(denominator > 0, "Every tile corner remains in front of the camera plane")
                return (worldY * VideoExperimentSurface.focalLength / denominator, sample.opacity)
            }
            for tileHeight in [50.0, 70, 90] {
                for step in 0...200 {
                    let center = Double(step) / 200 * height
                    let upperBottom = projectedEdge(center: center, localY: tileHeight / 2)
                    let lowerTop = projectedEdge(center: center + tileHeight + 9, localY: -tileHeight / 2)
                    if min(upperBottom.opacity, lowerTop.opacity) > 0.02 {
                        expect(lowerTop.y > upperBottom.y, "Visible neighboring tile quads never overlap across a nine-point grid gap")
                    }
                }
            }
        }

        for height in [0.0, -100, Double.nan, .infinity, -.infinity, .greatestFiniteMagnitude] {
            for center in [0.0, 10, Double.nan, .infinity, -.infinity] {
                let sample = VideoExperimentSurface.sample(forCenterY: center, viewportHeight: height)
                expect(sample.surfaceY.isFinite && sample.depth.isFinite && sample.rotationRadians.isFinite && sample.opacity.isFinite,
                       "Invalid or extreme geometry cannot produce NaN or infinity")
            }
        }

        return checks
    }
}
