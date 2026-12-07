import Foundation

/// One continuous sheet, sampled per mesh vertex: flat front, quarter-cylinder
/// top/bottom corners, then receding planes. The camera is shared by every tile.
nonisolated struct VideoExperimentRollGeometry: Sendable {
    let width: Double
    let height: Double
    let reducedMotion: Bool
    let isValid: Bool
    let radius: Double
    let flatHalf: Double
    let focalLength: Double
    let horizonAngle: Double
    let visibleSourceHalfSpan: Double
    let visibleScreenHalfSpan: Double

    nonisolated struct SurfacePoint: Equatable, Sendable {
        /// World y relative to the viewport centre; depth recedes below zero.
        let surfaceY: Double
        let depth: Double
        let normalY: Double
        let normalZ: Double
        let visible: Bool
    }

    nonisolated struct ProjectedPoint: Equatable, Sendable {
        /// Pixel coordinates from the viewport's top-left corner.
        let x: Double
        let y: Double
        /// F / (F - depth). For homogeneous vertices use clipW = F - depth.
        let perspective: Double
        let visible: Bool
    }

    nonisolated struct SourcePoint: Equatable, Sendable {
        /// Original, unbent coordinates relative to the viewport centre.
        let sourceX: Double
        let sourceY: Double
    }

    nonisolated struct ContentPoint: Equatable, Sendable {
        let x: Double
        let y: Double
    }

    init(width: Double, height: Double, reducedMotion: Bool = false) {
        let valid = width.isFinite && height.isFinite && width > 0 && height > 0
            && max(width, height) < Double.greatestFiniteMagnitude / 16
        let safeWidth = valid ? width : 1
        let safeHeight = valid ? height : 1
        self.width = safeWidth
        self.height = safeHeight
        self.reducedMotion = reducedMotion
        self.isValid = valid

        let focal = max(240, safeHeight * 3.5)
        self.focalLength = focal
        if reducedMotion || !valid {
            self.radius = 0
            self.flatHalf = safeHeight / 2
            self.horizonAngle = 0
            self.visibleSourceHalfSpan = safeHeight / 2
            self.visibleScreenHalfSpan = safeHeight / 2
            return
        }

        let corner = min(safeWidth * 0.22, safeHeight * 0.26)
        let inset = min(12, safeHeight * 0.035)
        let flat = max(0, safeHeight / 2 - corner - inset)
        // N dot (camera - surface) = 0 at the tangent. Equivalently:
        // (F + R) cos(theta) - R - flat sin(theta) = 0.
        let tangent = acos(corner / hypot(focal + corner, flat))
            - atan2(flat, focal + corner)
        let limit = min(Double.pi / 2, max(0, tangent))
        let edgeY = flat + corner * sin(limit)
        let edgeDepth = -corner * (1 - cos(limit))
        self.radius = corner
        self.flatHalf = flat
        self.horizonAngle = limit
        self.visibleSourceHalfSpan = flat + corner * limit
        self.visibleScreenHalfSpan = edgeY * focal / (focal - edgeDepth)
    }

    func sample(sourceY: Double) -> SurfacePoint {
        guard isValid, sourceY.isFinite else {
            return SurfacePoint(surfaceY: 0, depth: 0, normalY: 0, normalZ: 1, visible: false)
        }
        let rawDistance = abs(sourceY)
        let visible = rawDistance <= visibleSourceHalfSpan + max(1, height) * 1e-12
        // Content-offset subtraction can move a clipped edge by a few ulps.
        // Snap only that rounding error onto the actual tangent.
        let distance = visible ? min(rawDistance, visibleSourceHalfSpan) : rawDistance
        guard !reducedMotion, radius > 0, distance > flatHalf else {
            return SurfacePoint(surfaceY: sourceY < 0 ? -distance : distance, depth: 0, normalY: 0, normalZ: 1, visible: visible)
        }

        let direction: Double = sourceY < 0 ? -1 : 1
        let rolledDistance = distance - flatHalf
        let quarterLength = radius * Double.pi / 2
        if rolledDistance <= quarterLength {
            let angle = rolledDistance / radius
            return SurfacePoint(
                surfaceY: direction * (flatHalf + radius * sin(angle)),
                depth: -radius * (1 - cos(angle)),
                normalY: direction * sin(angle),
                normalZ: cos(angle),
                visible: visible
            )
        }

        // Continuing the sheet after the rounded corner keeps position and its
        // first derivative continuous. This plane is occluded by the front lip.
        return SurfacePoint(
            surfaceY: direction * (flatHalf + radius),
            depth: -radius - (rolledDistance - quarterLength),
            normalY: direction,
            normalZ: 0,
            visible: false
        )
    }

    func project(sourceX: Double, sourceY: Double) -> ProjectedPoint {
        guard isValid, sourceX.isFinite, sourceY.isFinite else {
            return ProjectedPoint(x: width / 2, y: height / 2, perspective: 1, visible: false)
        }
        let point = sample(sourceY: sourceY)
        let perspective = focalLength / (focalLength - point.depth)
        return ProjectedPoint(
            x: width / 2 + sourceX * perspective,
            y: height / 2 + point.surfaceY * perspective,
            perspective: perspective,
            visible: point.visible && abs(sourceX) <= width / 2
        )
    }

    /// Invert the same continuous front surface, never its occluded second root.
    /// Bisection is bounded and monotonic; it avoids the cancellation error of a
    /// ray/cylinder quadratic near the tangent. It runs only for hit testing.
    func inverse(screenX: Double, screenY: Double) -> SourcePoint? {
        guard isValid, screenX.isFinite, screenY.isFinite,
              screenX >= 0, screenX <= width, screenY >= 0, screenY <= height else { return nil }
        let target = screenY - height / 2
        let distance = abs(target)
        let tolerance = max(1, height) * 1e-12
        guard distance <= visibleScreenHalfSpan + tolerance else { return nil }

        let sourceDistance: Double
        if reducedMotion || distance <= flatHalf {
            sourceDistance = distance
        } else if abs(distance - visibleScreenHalfSpan) <= tolerance {
            sourceDistance = visibleSourceHalfSpan
        } else {
            var lower = flatHalf
            var upper = visibleSourceHalfSpan
            for _ in 0..<64 {
                let middle = lower + (upper - lower) / 2
                let point = sample(sourceY: middle)
                let projected = point.surfaceY * focalLength / (focalLength - point.depth)
                if projected < distance { lower = middle } else { upper = middle }
            }
            sourceDistance = lower + (upper - lower) / 2
        }

        let sourceY = target < 0 ? -sourceDistance : sourceDistance
        let point = sample(sourceY: sourceY)
        let perspective = focalLength / (focalLength - point.depth)
        let sourceX = (screenX - width / 2) / perspective
        guard sourceX.isFinite, abs(sourceX) <= width / 2 + max(1, width) * 1e-12 else { return nil }
        return SourcePoint(sourceX: min(max(sourceX, -width / 2), width / 2), sourceY: sourceY)
    }

    /// Native scrolling supplies an ordinary content offset; the mesh uses the
    /// expanded source span so rows entering the curved lip are not culled early.
    func visibleContentYRange(scrollOffset: Double) -> ClosedRange<Double>? {
        guard isValid, scrollOffset.isFinite else { return nil }
        let middle = scrollOffset + height / 2
        let lower = middle - visibleSourceHalfSpan
        let upper = middle + visibleSourceHalfSpan
        guard lower.isFinite, upper.isFinite else { return nil }
        return lower...upper
    }

    func project(contentX: Double, contentY: Double, scrollOffset: Double) -> ProjectedPoint {
        guard scrollOffset.isFinite else {
            return ProjectedPoint(x: width / 2, y: height / 2, perspective: 1, visible: false)
        }
        return project(sourceX: contentX - width / 2, sourceY: contentY - scrollOffset - height / 2)
    }

    func inverse(screenX: Double, screenY: Double, scrollOffset: Double) -> ContentPoint? {
        guard scrollOffset.isFinite, let point = inverse(screenX: screenX, screenY: screenY) else { return nil }
        let contentY = point.sourceY + scrollOffset + height / 2
        guard contentY.isFinite else { return nil }
        return ContentPoint(x: point.sourceX + width / 2, y: contentY)
    }
}
