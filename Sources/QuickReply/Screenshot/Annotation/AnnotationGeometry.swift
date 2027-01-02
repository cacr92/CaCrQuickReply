// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import CoreGraphics
import Foundation

/// The eight resize grips in the flipped coordinate space of the overlay and canvas.
enum AnnotationResizeHandle: CaseIterable, Equatable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    // The selection geometry calls the maxY edge “top”, while image coordinates start at minY.
    var selectionHandle: CaptureSelectionResizeHandle {
        switch self {
        case .topLeft: return .bottomLeft
        case .top: return .bottom
        case .topRight: return .bottomRight
        case .right: return .right
        case .bottomRight: return .topRight
        case .bottom: return .top
        case .bottomLeft: return .topLeft
        case .left: return .left
        }
    }
}

enum AnnotationGeometry {
    static func hits(_ path: CGPath, at point: CGPoint, threshold: CGFloat, style: StrokeStyle) -> Bool {
        if style.filled && path.contains(point) { return true }
        let width = 2 * max(0, threshold) + (style.filled ? 0 : style.lineWidth)
        guard width > 0 else { return false }
        // The picking tolerance is in image pixels, independent of the two radii.
        return path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .miter, miterLimit: 10)
            .contains(point)
    }

    static func distanceToQuadraticCurve(
        point: CGPoint,
        start: CGPoint,
        control: CGPoint,
        end: CGPoint
    ) -> CGFloat {
        var best = CGFloat.greatestFiniteMagnitude
        var previous = start

        for i in 1...32 {
            let t = CGFloat(i) / 32
            let current = quadraticPoint(t: t, start: start, control: control, end: end)
            best = min(best, distanceToSegment(point: point, start: previous, end: current))
            previous = current
        }

        return best
    }

    static func quadraticPoint(
        t: CGFloat,
        start: CGPoint,
        control: CGPoint,
        end: CGPoint
    ) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
            y: u * u * start.y + 2 * u * t * control.y + t * t * end.y
        )
    }

    static func distanceToSegment(point: CGPoint, start: CGPoint, end: CGPoint) -> CGFloat {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let lengthSq = dx * dx + dy * dy
        guard lengthSq > 0 else { return hypot(point.x - start.x, point.y - start.y) }

        var t = ((point.x - start.x) * dx + (point.y - start.y) * dy) / lengthSq
        t = max(0, min(1, t))
        let projection = CGPoint(x: start.x + t * dx, y: start.y + t * dy)
        return hypot(point.x - projection.x, point.y - projection.y)
    }

    /// A stroke straddles the path, so half of it lies outside the rect.
    static func strokeBounds(_ rect: CGRect, lineWidth: CGFloat, filled: Bool) -> CGRect {
        filled ? rect : rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
    }

    /// Maps a point proportionally from one rect to another, for resizing
    /// geometry that is stored as points rather than a rect.
    static func mapPoint(_ point: CGPoint, from old: CGRect, to new: CGRect) -> CGPoint {
        let x =
            old.width == 0
            ? new.midX
            : new.minX + (point.x - old.minX) / old.width * new.width
        let y =
            old.height == 0
            ? new.midY
            : new.minY + (point.y - old.minY) / old.height * new.height
        return CGPoint(x: x, y: y)
    }

    static func curveEndAngle(start: CGPoint, control: CGPoint?, end: CGPoint) -> CGFloat {
        if let control, hypot(end.x - control.x, end.y - control.y) > 0 {
            return atan2(end.y - control.y, end.x - control.x)
        }
        return atan2(end.y - start.y, end.x - start.x)
    }

    /// Points along a straight line or quadratic curve from `start` to `end`.
    static func curvePoints(start: CGPoint, control: CGPoint?, end: CGPoint, count: Int) -> [CGPoint] {
        let c = control ?? CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        return (0...count).map { i in
            quadraticPoint(t: CGFloat(i) / CGFloat(count), start: start, control: c, end: end)
        }
    }
}
