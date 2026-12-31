import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class EllipseObject: RectBasedAnnotation, @unchecked Sendable {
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

    private var path: CGPath { CGPath(ellipseIn: rect, transform: nil) }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        guard !rect.isEmpty else { return false }
        return AnnotationGeometry.hits(path, at: point, threshold: threshold, style: style)
    }

    public func render(in ctx: CGContext) {
        AnnotationRenderer.drawClosedShape(path, style: style, in: ctx)
    }

    public func copy() -> any AnnotationObject {
        EllipseObject(rect: rect, style: style)
    }
}
