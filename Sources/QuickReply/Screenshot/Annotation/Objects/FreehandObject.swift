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
    /// the initial duplicate point and must not become a dot.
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
        points.append(point)
        if let path = _draftPath {
            path.addLine(to: point)
        } else {
            let path = CGMutablePath()
            path.move(to: point)
            _draftPath = path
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

    public func copy() -> any AnnotationObject {
        FreehandObject(points: points, style: style)
    }
}
