import Foundation

/// A flat central sheet with matching cylindrical rolls above and below it.
/// All coordinates are in the scroll viewport; there is no velocity or history.
nonisolated enum VideoExperimentSurface {
    static let focalLength: Double = 700
    private static let preferredMaximumAngle = Double.pi / 3

    nonisolated struct Sample: Equatable, Sendable {
        /// The unprojected surface position, measured from the viewport's top.
        let surfaceY: Double
        /// Negative values recede behind the flat middle of the sheet.
        let depth: Double
        /// Positive above the middle, negative below; rotate about the x axis.
        let rotationRadians: Double
        let opacity: Double
    }

    static func radius(height: Double) -> Double {
        guard height.isFinite, height > 0 else { return 0 }
        // Scale down in landscape, without making portrait rolls excessively deep.
        return min(120, height * 0.24)
    }

    static func flatHalfBand(height: Double) -> Double {
        guard height.isFinite, height > 0 else { return 0 }
        return max(0, height / 2 - radius(height: height) * preferredMaximumAngle)
    }

    static func maximumAngle(height: Double) -> Double {
        let radius = radius(height: height)
        guard radius > 0 else { return 0 }
        let band = flatHalfBand(height: height)
        let cameraRadius = focalLength + radius

        // Shared-camera perspective has a horizon before 90 degrees:
        // (F + R) cos(theta) - R - band sin(theta) = 0.
        // Fade fully before that horizon so projected rows never reverse order.
        let horizon = acos(radius / hypot(cameraRadius, band))
            - atan2(band, cameraRadius)
        return min(preferredMaximumAngle, max(0, horizon * 0.84))
    }

    static func sample(forCenterY centerY: Double, viewportHeight height: Double) -> Sample {
        let safeCenter = centerY.isFinite ? centerY : (height.isFinite ? max(0, height / 2) : 0)
        let radius = radius(height: height)
        let maximumAngle = maximumAngle(height: height)
        guard radius > 0, maximumAngle > 0 else {
            return Sample(surfaceY: safeCenter, depth: 0, rotationRadians: 0, opacity: 1)
        }

        let middle = height / 2
        let displacement = safeCenter - middle
        let distance = abs(displacement)
        let band = flatHalfBand(height: height)
        guard distance > band else {
            return Sample(surfaceY: safeCenter, depth: 0, rotationRadians: 0, opacity: 1)
        }

        let direction: Double = displacement < 0 ? -1 : 1
        let angle = min((distance - band) / radius, maximumAngle)
        let surfaceY = middle + direction * (band + radius * sin(angle))
        let depth = -radius * (1 - cos(angle))
        let fadeStart = maximumAngle * 0.20
        let fade = min(1, max(0, (angle - fadeStart) / (maximumAngle - fadeStart)))
        let smoothFade = fade * fade * (3 - 2 * fade)

        // The clamp occurs only where opacity is already zero; no visible stack
        // of rows gathers at the cap. The caller must disable hits at zero opacity.
        return Sample(
            surfaceY: surfaceY,
            depth: depth,
            rotationRadians: -direction * angle,
            opacity: 1 - smoothFade
        )
    }
}
