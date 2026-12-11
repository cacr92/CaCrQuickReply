import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

/// Keeps an area bright while everything outside every spotlight is dimmed.
/// The dimming is drawn once for all spotlights by `renderDim`, so several
/// spotlights share one shade instead of stacking.
public final class SpotlightObject: AnnotationObject, @unchecked Sendable {
    public static let defaultDimOpacity: CGFloat = 0.55
    public static let defaultCornerRadius: CGFloat = 8

    public let id = ObjectID()
    public var style: StrokeStyle
    public var rect: CGRect
    public var dimOpacity: CGFloat = SpotlightObject.defaultDimOpacity
    public var cornerRadius: CGFloat = SpotlightObject.defaultCornerRadius

    public init(rect: CGRect, style: StrokeStyle = StrokeStyle()) {
        self.rect = rect
        self.style = style
    }

    public var bounds: CGRect { rect }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        rect.insetBy(dx: -threshold, dy: -threshold).contains(point)
    }

    /// Drawn by `renderDim` instead.
    public func render(in ctx: CGContext) {}

    public func move(by delta: CGSize) {
        rect.origin.x += delta.width
        rect.origin.y += delta.height
    }

    public func resize(to newBounds: CGRect) {
        rect = newBounds
    }

    public func copy() -> any AnnotationObject {
        let copy = SpotlightObject(rect: rect, style: style)
        copy.dimOpacity = dimOpacity
        copy.cornerRadius = cornerRadius
        return copy
    }

    /// Dims `canvas` except inside every spotlight among `objects` (plus `extra`, e.g. one being drawn).
    public static func renderDim(
        for objects: [any AnnotationObject], extra: CGRect? = nil, canvas: CGRect, in ctx: CGContext
    ) {
        let spots = objects.compactMap { $0 as? SpotlightObject }
        guard !spots.isEmpty || extra != nil else { return }
        // One shared dim layer; the strongest requested opacity wins.
        let opacity = spots.map(\.dimOpacity).max() ?? defaultDimOpacity
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(CGColor(gray: 0, alpha: opacity))
        ctx.fill(canvas)
        ctx.setBlendMode(.clear)
        for spot in spots {
            ctx.addPath(
                CGPath(
                    roundedRect: spot.rect, cornerWidth: spot.cornerRadius,
                    cornerHeight: spot.cornerRadius, transform: nil))
            ctx.fillPath()
        }
        if let extra {
            ctx.addPath(
                CGPath(
                    roundedRect: extra, cornerWidth: defaultCornerRadius,
                    cornerHeight: defaultCornerRadius, transform: nil))
            ctx.fillPath()
        }
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}
