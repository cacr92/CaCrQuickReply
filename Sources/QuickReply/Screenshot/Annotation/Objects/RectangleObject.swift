import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class RectangleObject: RectBasedAnnotation, @unchecked Sendable {
    public let id = ObjectID()
    public var style: StrokeStyle
    public var rect: CGRect
    public var cornerRadius: CGFloat = 0

    public init(rect: CGRect, style: StrokeStyle = StrokeStyle()) {
        self.rect = rect
        self.style = style
    }

    /// A stroke straddles the path, so half of it lies outside `rect`.
    public var bounds: CGRect {
        AnnotationGeometry.strokeBounds(rect, lineWidth: style.lineWidth, filled: style.filled)
    }

    private var path: CGPath {
        guard cornerRadius > 0 else { return CGPath(rect: rect, transform: nil) }
        return CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        AnnotationGeometry.hits(path, at: point, threshold: threshold, style: style)
    }

    public func render(in ctx: CGContext) {
        AnnotationRenderer.drawClosedShape(path, style: style, in: ctx)
    }

    public func copy() -> any AnnotationObject {
        let c = RectangleObject(rect: rect, style: style)
        c.cornerRadius = cornerRadius
        return c
    }
}
