import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class LineObject: AnnotationObject, @unchecked Sendable {
    public let id = ObjectID()
    public var style: StrokeStyle
    public var start: CGPoint
    public var end: CGPoint
    public var controlPoint: CGPoint?

    public init(start: CGPoint, end: CGPoint, style: StrokeStyle = StrokeStyle()) {
        self.start = start
        self.end = end
        self.style = style
    }

    /// Endpoints only: `bounds` pads by the stroke width, so a click would
    /// otherwise look like a 2×2 drawing.
    public var isMeaningful: Bool {
        abs(end.x - start.x) >= 1 || abs(end.y - start.y) >= 1
    }

    public var bounds: CGRect {
        let padding = max(style.lineWidth, 1)
        let minX = min(start.x, end.x) - padding
        let minY = min(start.y, end.y) - padding
        let maxX = max(start.x, end.x) + padding
        let maxY = max(start.y, end.y) + padding
        if let controlPoint {
            return CGRect(
                x: min(minX, controlPoint.x - padding),
                y: min(minY, controlPoint.y - padding),
                width: max(maxX, controlPoint.x + padding) - min(minX, controlPoint.x - padding),
                height: max(maxY, controlPoint.y + padding) - min(minY, controlPoint.y - padding)
            )
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public var pathBounds: CGRect {
        let control = controlPoint ?? start
        let minX = min(min(start.x, end.x), control.x)
        let minY = min(min(start.y, end.y), control.y)
        let maxX = max(max(start.x, end.x), control.x)
        let maxY = max(max(start.y, end.y), control.y)
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        if let controlPoint {
            return AnnotationGeometry.distanceToQuadraticCurve(
                point: point,
                start: start,
                control: controlPoint,
                end: end
            ) <= threshold + style.lineWidth / 2
        }

        return AnnotationGeometry.distanceToSegment(point: point, start: start, end: end)
            <= threshold + style.lineWidth / 2
    }

    public func render(in ctx: CGContext) {
        ctx.saveGState()
        ctx.setStrokeColor(style.color.cgColor)
        ctx.setLineWidth(style.lineWidth)
        ctx.setAlpha(style.opacity)
        ctx.setLineCap(.round)
        style.pattern.apply(to: ctx, lineWidth: style.lineWidth)
        ctx.move(to: start)
        if let controlPoint {
            ctx.addQuadCurve(to: end, control: controlPoint)
        } else {
            ctx.addLine(to: end)
        }
        ctx.strokePath()
        ctx.restoreGState()
    }

    public func move(by delta: CGSize) {
        start.x += delta.width
        start.y += delta.height
        end.x += delta.width
        end.y += delta.height
        controlPoint?.x += delta.width
        controlPoint?.y += delta.height
    }

    public func resize(to newBounds: CGRect) {
        let old = pathBounds
        start = AnnotationGeometry.mapPoint(start, from: old, to: newBounds)
        end = AnnotationGeometry.mapPoint(end, from: old, to: newBounds)
        controlPoint = controlPoint.map {
            AnnotationGeometry.mapPoint($0, from: old, to: newBounds)
        }
    }

    public func copy() -> any AnnotationObject {
        let copy = LineObject(start: start, end: end, style: style)
        copy.controlPoint = controlPoint
        return copy
    }
}
