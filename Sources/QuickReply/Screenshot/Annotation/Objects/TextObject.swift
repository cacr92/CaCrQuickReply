import AppKit
import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation

public final class TextObject: AnnotationObject, @unchecked Sendable {
    private static let glyphTraceStrokeWidth: CGFloat = 3.0

    public let id = ObjectID()
    public var style: StrokeStyle
    public var text: String
    public var origin: CGPoint
    public var boxSize: CGSize? {
        didSet { resizeReference = nil }
    }
    public var fontSize: CGFloat {
        didSet { resizeReference = nil }
    }
    private var resizeReference: (height: CGFloat, fontSize: CGFloat)?
    public var fontName: String
    public var fillColor: AnnotationColor?
    public var outlineColor: AnnotationColor?
    public var glyphStrokeColor: AnnotationColor?

    public init(
        text: String,
        origin: CGPoint,
        boxSize: CGSize? = nil,
        fontSize: CGFloat = 48,
        fontName: String = ".AppleSystemUIFontMedium",
        fillColor: AnnotationColor? = nil,
        outlineColor: AnnotationColor? = nil,
        glyphStrokeColor: AnnotationColor? = nil,
        style: StrokeStyle = StrokeStyle()
    ) {
        self.text = text
        self.origin = origin
        self.boxSize = boxSize
        self.fontSize = fontSize
        self.fontName = fontName
        self.fillColor = fillColor
        self.outlineColor = outlineColor
        self.glyphStrokeColor = glyphStrokeColor
        self.style = style
    }

    /// Bounding box for a multi-line label, in image pixels. `TextObject` adds
    /// 4 px padding on each side when it draws into `boxSize`.
    static func textBoxSize(text: String, font: NSFont, maxWidth: CGFloat) -> CGSize {
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return CGSize(width: ceil(measured.width) + 2 * boxPadding, height: ceil(measured.height) + 2 * boxPadding)
    }

    private var font: NSFont {
        NSFont(name: fontName, size: fontSize) ?? NSFont.safeSystemFont(ofSize: fontSize, weight: .medium)
    }

    func reflowBox(expandOnly: Bool = false) {
        guard let boxSize else { return }
        let measured = Self.textBoxSize(text: text, font: font, maxWidth: max(1, boxSize.width - 2 * Self.boxPadding))
        // Preserve the grip and scale reference when a vertical drag already fits the text.
        if expandOnly && measured.height <= boxSize.height && measured.width <= boxSize.width { return }
        self.boxSize = CGSize(width: max(boxSize.width, measured.width), height: measured.height)
    }

    private var fillAttributes: [NSAttributedString.Key: Any] {
        return [
            .font: font,
            .foregroundColor: style.color.nsColor.withAlphaComponent(style.opacity),
        ]
    }

    private var traceAttributes: [NSAttributedString.Key: Any]? {
        guard let glyphStrokeColor else { return nil }
        var attrs = fillAttributes
        attrs[.strokeColor] = glyphStrokeColor.nsColor
        attrs[.strokeWidth] = Self.glyphTraceStrokeWidth
        return attrs
    }

    private var textBounds: CGRect {
        if let boxSize {
            return CGRect(origin: origin, size: boxSize)
        }
        let size = (text as NSString).size(withAttributes: fillAttributes)
        return CGRect(origin: origin, size: size)
    }

    static let boxPadding: CGFloat = 4

    private var effectPadding: CGFloat {
        let boxEffectPadding = (fillColor != nil || outlineColor != nil) ? Self.boxPadding : 0
        let glyphStrokePadding = glyphStrokeColor == nil ? 0 : max(Self.boxPadding, ceil(fontSize * 0.03))
        return max(boxEffectPadding, glyphStrokePadding)
    }

    private var effectBounds: CGRect {
        textBounds.insetBy(dx: -effectPadding, dy: -effectPadding)
    }

    private var boxedTextRect: CGRect {
        textBounds.insetBy(dx: Self.boxPadding, dy: Self.boxPadding)
    }

    public var bounds: CGRect {
        (fillColor != nil || outlineColor != nil || glyphStrokeColor != nil) ? effectBounds : textBounds
    }

    public var pathBounds: CGRect { textBounds }

    public func resize(to newBounds: CGRect) {
        // Keep the original scale through the six-pixel floor until an explicit size edit or reflow.
        let reference = resizeReference ?? (height: textBounds.height, fontSize: fontSize)
        let scale = reference.height > 0 ? newBounds.height / reference.height : 1
        origin = newBounds.origin
        boxSize = newBounds.size
        fontSize = max(6, reference.fontSize * scale)
        if reference.height > 0 { resizeReference = reference }
    }

    public func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
        bounds.insetBy(dx: -threshold, dy: -threshold).contains(point)
    }

    public func render(in ctx: CGContext) {
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        if fillColor != nil || outlineColor != nil {
            let path = NSBezierPath(roundedRect: effectBounds, xRadius: 4, yRadius: 4)
            if let fillColor {
                fillColor.nsColor.withAlphaComponent(0.5).setFill()
                path.fill()
            }
            if let outlineColor {
                outlineColor.nsColor.setStroke()
                path.lineWidth = 2
                path.stroke()
            }
        }
        if let traceAttributes {
            drawText(with: traceAttributes)
        }
        drawText(with: fillAttributes)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawText(with attributes: [NSAttributedString.Key: Any]) {
        if boxSize != nil {
            (text as NSString).draw(
                with: boxedTextRect,
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: attributes
            )
        } else {
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }
    }

    public func move(by delta: CGSize) {
        origin.x += delta.width
        origin.y += delta.height
    }

    public func copy() -> any AnnotationObject {
        let copy = TextObject(
            text: text,
            origin: origin,
            boxSize: boxSize,
            fontSize: fontSize,
            fontName: fontName,
            fillColor: fillColor,
            outlineColor: outlineColor,
            glyphStrokeColor: glyphStrokeColor,
            style: style
        )
        copy.resizeReference = resizeReference
        return copy
    }
}
