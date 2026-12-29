import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class FreehandObject: AnnotationObject, @unchecked Sendable {
    public let id = ObjectID()
    public var style: StrokeStyle
    public var points: [CGPoint]
    private var _cachedPath: CGPath?
    /// While drawing, append raw segments and union bounds; rebuilding the
    /// smoothed path on every mouse move made a long stroke quadratic.
    private var _draftPath: CGMutablePath?
    private var _draftBounds: CGRect?

    public init(points: [CGPoint] = [], style: StrokeStyle = StrokeStyle()) {
        self.points = points
        self.style = style
    }

    /// Raw point extent, without `bounds`' stroke padding: a click leaves only
    /// the initial point and must not become a dot.
    public var isMeaningful: Bool {
        guard let first = points.first else { return false }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for point in points.dropFirst() {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        return maxX - minX >= 1 || maxY - minY >= 1
    }

    public func addPoint(_ point: CGPoint) {
        // A zero-length segment makes the smoothed curve overshoot the adjacent samples.
        guard points.last != point else { return }
        points.append(point)
        if let path = _draftPath {
            path.addLine(to: point)
        } else {
            // The object is seeded with the mouse-down point, so the draft has
            // to start there or the first drag segment is never drawn.
            let path = CGMutablePath()
            if let previous = points.dropLast().last {
                path.move(to: previous)
                path.addLine(to: point)
            } else {
                path.move(to: point)
            }
            _draftPath = path
        }
        if _draftBounds == nil {
            for seeded in points.dropLast() {
                let rect = CGRect(
                    x: seeded.x - style.lineWidth, y: seeded.y - style.lineWidth,
                    width: style.lineWidth * 2, height: style.lineWidth * 2
                )
                _draftBounds = _draftBounds.map { $0.union(rect) } ?? rect
            }
        }
        let pointRect = CGRect(
            x: point.x - style.lineWidth, y: point.y - style.lineWidth,
            width: style.lineWidth * 2, height: style.lineWidth * 2
        )
        _draftBounds = _draftBounds.map { $0.union(pointRect) } ?? pointRect
        _cachedPath = nil
    }

    /// Exposed for tests: true between the first drag point and commit.
    var isDrawing: Bool { _draftPath != nil }

    /// Exposed for tests: the cheap drag path built so far.
    var draftPath: CGPath? { _draftPath }

    /// Switches from the cheap drag path to the final smoothed path.
    public func finishDrawing() {
        _draftPath = nil
        _draftBounds = nil
        _cachedPath = nil
    }

    /// Invalidate cached smoothed path after external point mutations.
    public func invalidateCache() {
        _cachedPath = nil
        _draftPath = nil
        _draftBounds = nil
    }

    private var smoothPath: CGPath {
        if let cached = _cachedPath { return cached }
        let path = BezierSmoothing.smoothPath(from: points)
        _cachedPath = path
        return path
    }

    public var bounds: CGRect {
        if let _draftBounds { return _draftBounds }
        return smoothPath.boundingBoxOfPath.insetBy(dx: -style.lineWidth, dy: -style.lineWidth)
    }

    public var pathBounds: CGRect {
        guard let first = points.first else { return .zero }
        var rect = CGRect(origin: first, size: .zero)
        for point in points.dropFirst() {
            rect = rect.union(CGRect(origin: point, size: .zero))
        }
        return rect
    }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        let strokedPath = smoothPath.copy(
            strokingWithWidth: style.lineWidth + threshold * 2,
            lineCap: .round, lineJoin: .round, miterLimit: 0
        )
        return strokedPath.contains(point)
    }

    public func render(in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(style.color.cgColor)
        ctx.setLineWidth(style.lineWidth)
        ctx.setAlpha(style.opacity)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        style.pattern.apply(to: ctx, lineWidth: style.lineWidth)
        ctx.addPath(_draftPath ?? smoothPath)
        ctx.strokePath()
        ctx.restoreGState()
    }

    public func move(by delta: CGSize) {
        for i in 0..<points.count {
            points[i].x += delta.width
            points[i].y += delta.height
        }
        _cachedPath = nil
        _draftPath = nil
        _draftBounds = nil
    }

    public func resize(to newBounds: CGRect) {
        let old = pathBounds
        for index in points.indices {
            points[index] = AnnotationGeometry.mapPoint(points[index], from: old, to: newBounds)
        }
        invalidateCache()
    }

    public func copy() -> any AnnotationObject {
        FreehandObject(points: points, style: style)
    }
}
