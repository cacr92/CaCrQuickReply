import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class EllipseObject: AnnotationObject, @unchecked Sendable {
    public let id = ObjectID()
    public var style: StrokeStyle
    public var rect: CGRect

    public init(rect: CGRect, style: StrokeStyle = StrokeStyle()) {
        self.rect = rect
        self.style = style
    }

    /// A stroke straddles the path, so half of it lies outside `rect`.
    public var bounds: CGRect {
        AnnotationGeometry.strokeBounds(rect, lineWidth: style.lineWidth, filled: style.filled)
    }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        guard !rect.isEmpty else { return false }
        return AnnotationGeometry.hits(
            CGPath(ellipseIn: rect, transform: nil), at: point, threshold: threshold, style: style)
    }

    public func render(in ctx: CGContext) {
        ctx.saveGState()
        ctx.setAlpha(style.opacity)
        if style.filled {
            ctx.setFillColor(style.color.cgColor)
            ctx.fillEllipse(in: rect)
        } else {
            ctx.setStrokeColor(style.color.cgColor)
            ctx.setLineWidth(style.lineWidth)
            // Dotted uses zero-length dashes; a butt cap draws nothing for them.
            ctx.setLineCap(style.pattern == .dotted ? .round : .butt)
            style.pattern.apply(to: ctx, lineWidth: style.lineWidth)
            ctx.strokeEllipse(in: rect)
        }
        ctx.restoreGState()
    }

    public func move(by delta: CGSize) {
        rect.origin.x += delta.width
        rect.origin.y += delta.height
    }

    public func resize(to newBounds: CGRect) {
        rect = newBounds
    }

    public func copy() -> any AnnotationObject {
        EllipseObject(rect: rect, style: style)
    }
}
