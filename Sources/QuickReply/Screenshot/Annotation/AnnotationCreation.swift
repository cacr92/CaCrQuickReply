import AppKit

/// Creation logic shared by the quick bar (drag inside the selection) and the
/// editor canvas (drag with a tool active), so both produce the same objects.
enum AnnotationObjectFactory {
    static func make(
        tool: AnnotationTool,
        from start: CGPoint,
        to end: CGPoint,
        style: StrokeStyle,
        redactionColor: AnnotationColor = .black
    ) -> (any AnnotationObject)? {
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        switch tool {
        case .rectangle:
            return RectangleObject(rect: rect, style: style)
        case .ellipse:
            return EllipseObject(rect: rect, style: style)
        case .arrow:
            return ArrowObject(start: start, end: end, style: style)
        case .line:
            return LineObject(start: start, end: end, style: style)
        case .freehand:
            return FreehandObject(points: start == end ? [start] : [start, end], style: style)
        case .pixelate:
            return PixelateObject(rect: rect, blockSize: 12)
        case .redact:
            return PixelateObject(rect: rect, solidColor: redactionColor)
        case .spotlight:
            return SpotlightObject(rect: rect, style: style)
        case .highlighter:
            var highlight = style
            highlight.color = .yellow
            highlight.opacity = 0.35
            highlight.filled = true
            highlight.lineWidth = 12
            return RectangleObject(rect: rect, style: highlight)
        case .select, .text:
            return nil
        }
    }
}

extension StrokeStyle {
    var inlineTextColor: NSColor { color.nsColor.withAlphaComponent(opacity) }
}

/// Inline text is placed and committed identically by the capture overlay and
/// the editor canvas; only the window-level handling differs at the call site.
@MainActor
enum AnnotationInlineText {
    /// Builds the field shown at `point`, clamped inside the visible area.
    static func makeField(
        at point: CGPoint,
        within bounds: CGRect,
        pointSize: CGFloat,
        displayScale: CGFloat = 1,
        textColor: NSColor,
        onCommit: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> AnnotationInlineTextView {
        let font = NSFont.systemFont(ofSize: pointSize, weight: .medium)
        // The renderer pads every text box in image pixels, while NSTextView lays out in points.
        let padding = TextObject.boxPadding * displayScale
        let frame = fieldFrame(at: point, within: bounds, font: font, padding: padding)
        let field = AnnotationInlineTextView.make(frame: frame, font: font, textColor: textColor, padding: padding)
        field.maxHeight = max(1, bounds.maxY - frame.minY)
        field.onCommit = onCommit
        field.onCancel = onCancel
        field.setAccessibilityIdentifier("annotationTextEditor")
        return field
    }

    fileprivate static func fieldFrame(at point: CGPoint, within bounds: CGRect, font: NSFont, padding: CGFloat)
        -> CGRect
    {
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        // Near the right/bottom edge the field would otherwise extend past the
        // selection and commit text at a position the user cannot see.
        let width = min(320 + 2 * padding, max(1, bounds.width), max(60 + 2 * padding, bounds.maxX - point.x))
        let x = min(max(point.x, bounds.minX), max(bounds.minX, bounds.maxX - width))
        let y = min(
            max(point.y, bounds.minY),
            max(bounds.minY, bounds.maxY - min(lineHeight + 2 * padding, bounds.height))
        )
        let remainingHeight = max(1, bounds.maxY - y)
        let height = min(lineHeight * 3 + 2 * padding, remainingHeight)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Creates the annotation for committed text, or nil when it is empty.
    static func makeTextObject(
        text: String,
        fieldWidth: CGFloat,
        pointSize: CGFloat,
        pixelsPerPoint: CGFloat,
        origin: CGPoint,
        style: StrokeStyle
    ) -> TextObject? {
        guard !text.isEmpty else { return nil }
        let fontSize = pointSize * pixelsPerPoint
        // The field soft-wraps without inserting newlines, so measuring only
        // explicit "\n" text would commit wrapped text as a clipped single line.
        let boxSize = TextObject.textBoxSize(
            text: text,
            font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
            maxWidth: fieldWidth * pixelsPerPoint
        )
        return TextObject(
            text: text,
            origin: origin,
            boxSize: boxSize,
            fontSize: fontSize,
            style: style
        )
    }
}

/// Shared inline-text lifecycle for the capture overlay and the editor canvas:
/// the finishing guard, view removal and first-responder handoff must behave
/// identically in both places; window-level handling stays at the call site.
@MainActor
final class InlineTextEditingSession {
    private(set) var field: AnnotationInlineTextView?
    private(set) var origin: CGPoint = .zero
    private var isFinishing = false

    var isEditing: Bool { field != nil }

    func begin(field: AnnotationInlineTextView, origin: CGPoint) {
        self.field = field
        self.origin = origin
        #if QUICKREPLY_UI_TEST
            // The VM can edit prefilled labels without injecting keyboard input.
            if let text = ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_EDITOR_TEXT"] {
                setText(text)
            }
        #endif
    }

    func updatePointSize(_ size: CGFloat, within bounds: CGRect, displayScale: CGFloat) {
        guard let field, displayScale > 0, !bounds.isEmpty, field.font?.pointSize != size else { return }
        let font = NSFont.systemFont(ofSize: size, weight: .medium)
        let point = field.frame.origin
        let frame = AnnotationInlineText.fieldFrame(
            at: point, within: bounds, font: font, padding: field.textContainerInset.width)
        // A larger first line may move the field up. Keep the committed pixel origin aligned.
        origin.x += (frame.minX - point.x) / displayScale
        origin.y += (frame.minY - point.y) / displayScale
        field.updateFont(font, frame: frame, within: bounds)
    }

    /// Ends the edit once, returning trimmed text and the field width so the
    /// caller can build the annotation. Returns nil when nothing is being edited
    /// or a finish is already in progress.
    func finish(in view: NSView) -> (text: String, width: CGFloat, origin: CGPoint)? {
        guard !isFinishing, let field else { return nil }
        isFinishing = true
        let text = field.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let width = max(1, field.frame.width - 2 * field.textContainerInset.width)
        let origin = self.origin
        self.field = nil
        view.window?.makeFirstResponder(view)
        field.removeFromSuperview()
        isFinishing = false
        return (text, width, origin)
    }

    func setText(_ text: String) {
        field?.string = text
    }
}
