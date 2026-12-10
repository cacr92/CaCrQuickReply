import AppKit

/// Draws the captured image plus the annotation document, and turns mouse
/// gestures into annotation objects. All geometry is kept in image pixels;
/// the view only scales it for display.
@MainActor
final class AnnotationCanvasView: NSView {
    let sourceImage: CGImage
    let document: AnnotationDocument

    var tool: AnnotationTool = .select {
        didSet {
            commitTextEditing()
            draft = nil
            window?.invalidateCursorRects(for: self)
        }
    }
    var currentStyle = StrokeStyle(color: .red, lineWidth: 3)
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    /// Fires after any document mutation so the toolbar can refresh undo state.
    var onDocumentChanged: (() -> Void)?

    private var draft: (any AnnotationObject)?
    private var dragStart: CGPoint?
    private var draggedObjectID: ObjectID?
    private var lastDragPoint: CGPoint?
    /// View region painted last frame, so the next repaint can clear the old one.
    private var lastPaintedRect: CGRect = .zero

    /// Inline text entry shown where the user clicked, so what they type is what
    /// the annotation renders. A modal alert cannot appear above the screen-level
    /// capture overlay and swallows mouse clicks.
    private var textEditor: NSTextField?
    private var textEditorImageOrigin: CGPoint = .zero
    private var isFinishingText = false

    var isEditingText: Bool { textEditor != nil }
    /// Test seam: the inline field, so tests can type and commit without events.
    var textEditorField: NSTextField? { textEditor }

    var imageSize: CGSize {
        CGSize(width: sourceImage.width, height: sourceImage.height)
    }

    init(sourceImage: CGImage) {
        self.sourceImage = sourceImage
        document = AnnotationDocument(
            imageSize: CGSize(width: sourceImage.width, height: sourceImage.height)
        )
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    var imageRect: CGRect {
        ScreenshotGeometry.imageRect(imageSize: imageSize, in: bounds)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == .select ? .arrow : .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // Repaint only the dirty region so dragging an annotation does not
        // redraw the whole scaled source image every frame.
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: dirtyRect)

        NSColor.controlBackgroundColor.setFill()
        bounds.fill()

        let rect = imageRect
        guard !rect.isEmpty else { return }

        NSImage(cgImage: sourceImage, size: rect.size).draw(in: rect)

        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(
            x: rect.width / imageSize.width,
            y: rect.height / imageSize.height
        )
        // Spotlights dim everything outside their rect in one shared layer;
        // their per-object render is intentionally empty.
        SpotlightObject.renderDim(
            for: document.objects,
            extra: (draft as? SpotlightObject)?.rect,
            canvas: CGRect(origin: .zero, size: imageSize),
            in: ctx
        )
        for object in document.objects {
            draw(object, in: ctx)
        }
        if let draft {
            draw(draft, in: ctx)
        }
        ctx.restoreGState()

        if let selected = document.selectedObject {
            let viewRect = ScreenshotGeometry.viewRect(
                fromImage: selected.bounds,
                imageRect: rect,
                imageSize: imageSize
            )
            let path = NSBezierPath(rect: viewRect.insetBy(dx: -2, dy: -2))
            path.lineWidth = 1
            let dash: [CGFloat] = [4, 3]
            path.setLineDash(dash, count: dash.count, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()
        }
    }

    private func draw(_ object: any AnnotationObject, in ctx: CGContext) {
        if let pixelate = object as? PixelateObject {
            pixelate.renderWithSource(in: ctx, sourceImage: sourceImage)
        } else {
            object.render(in: ctx)
        }
    }

    /// Repaints only the view region covered by an image-space rect (plus last
    /// frame's), so dragging an annotation does not redraw the whole image.
    /// An empty rect just clears what was painted last frame.
    private func repaint(image imageSpaceRect: CGRect, padding: CGFloat = 12) {
        let viewRect: CGRect
        if imageSpaceRect.isNull || imageSpaceRect.isEmpty {
            viewRect = .zero
        } else {
            viewRect = ScreenshotGeometry.viewRect(
                fromImage: imageSpaceRect, imageRect: imageRect, imageSize: imageSize)
        }
        setNeedsDisplay(
            ScreenshotGeometry.repaintRect(
                previous: lastPaintedRect, next: viewRect, padding: padding, bounds: bounds))
        lastPaintedRect = viewRect.isEmpty ? .zero : viewRect.insetBy(dx: -padding, dy: -padding)
    }

    // MARK: - Interaction

    override func mouseDown(with event: NSEvent) {
        commitTextEditing()
        window?.makeFirstResponder(self)
        let point = imagePoint(for: event)

        switch tool {
        case .select:
            if let hit = document.objectAt(point: point) {
                document.selectObject(id: hit.id)
                document.beginDrag()
                draggedObjectID = hit.id
                lastDragPoint = point
            } else {
                document.clearSelection()
            }
            repaint(image: document.selectedObject?.bounds ?? .zero)
        case .text:
            beginTextEditing(at: point)
        default:
            dragStart = point
            draft = makeObject(from: point, to: point)
            repaint(image: draft?.bounds ?? .zero)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = imagePoint(for: event)

        if let draggedObjectID, let lastDragPoint {
            document.moveObject(
                id: draggedObjectID,
                by: CGSize(
                    width: point.x - lastDragPoint.x,
                    height: point.y - lastDragPoint.y
                )
            )
            self.lastDragPoint = point
            repaint(image: document.selectedObject?.bounds ?? .zero)
        } else if let dragStart {
            if let freehand = draft as? FreehandObject {
                freehand.addPoint(point)
            } else {
                draft = makeObject(from: dragStart, to: point)
            }
            repaint(image: draft?.bounds ?? .zero)
        }
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        // The field is placed in view space; commit before the image rescales.
        commitTextEditing()
    }

    override func mouseUp(with event: NSEvent) {
        if let draft, isMeaningful(draft) {
            document.addObject(draft)
            onDocumentChanged?()
            repaint(image: draft.bounds)
        } else {
            repaint(image: .zero)
        }
        draft = nil
        draggedObjectID = nil
        lastDragPoint = nil
        dragStart = nil
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // While typing, ⌘C/⌘S/⌘Z belong to the text editor, not the canvas.
        guard !isEditingText,
            event.modifierFlags.contains(.command),
            let key = event.charactersIgnoringModifiers?.lowercased()
        else {
            return super.performKeyEquivalent(with: event)
        }
        switch key {
        case "z":
            if event.modifierFlags.contains(.shift) {
                document.redo()
            } else {
                document.undo()
            }
            onDocumentChanged?()
            needsDisplay = true
            return true
        case "c":
            onCopy?()
            return true
        case "s":
            onSave?()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117:  // Delete / forward delete
            document.removeSelected()
            onDocumentChanged?()
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
    }

    private func imagePoint(for event: NSEvent) -> CGPoint {
        let viewPoint = convert(event.locationInWindow, from: nil)
        let point = ScreenshotGeometry.imagePoint(
            fromView: viewPoint,
            imageRect: imageRect,
            imageSize: imageSize
        )
        return CGPoint(
            x: min(max(point.x, 0), imageSize.width),
            y: min(max(point.y, 0), imageSize.height)
        )
    }

    /// Builds the object for the active tool. Internal so tests can lock the
    /// tool-to-object mapping without synthesizing mouse events.
    func makeObject(
        from start: CGPoint,
        to end: CGPoint
    ) -> (any AnnotationObject)? {
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        switch tool {
        case .rectangle:
            return RectangleObject(rect: rect, style: currentStyle)
        case .ellipse:
            return EllipseObject(rect: rect, style: currentStyle)
        case .arrow:
            return ArrowObject(start: start, end: end, style: currentStyle)
        case .line:
            return LineObject(start: start, end: end, style: currentStyle)
        case .freehand:
            return FreehandObject(points: [start, end], style: currentStyle)
        case .pixelate:
            return PixelateObject(rect: rect, blockSize: 12, mode: .pixelate)
        case .spotlight:
            return SpotlightObject(rect: rect, style: currentStyle)
        case .highlighter:
            var style = currentStyle
            style.color = .yellow
            style.opacity = 0.35
            style.filled = true
            style.lineWidth = 12
            return RectangleObject(rect: rect, style: style)
        case .select, .text, .counter:
            return nil
        }
    }

    private func isMeaningful(_ object: any AnnotationObject) -> Bool {
        let bounds = object.bounds
        return bounds.width >= 1 || bounds.height >= 1
    }

    /// Text annotations are drawn at this size in image pixels (see `TextObject`).
    static let textFontSize: CGFloat = 28

    /// Shows an editable text field at the clicked spot, in the final style, so
    /// the user types directly on the image instead of into a modal dialog.
    func beginTextEditing(at point: CGPoint) {
        commitTextEditing()
        let rect = imageRect
        guard rect.width > 0, rect.height > 0 else { return }

        let displayScale = rect.width / imageSize.width
        let fontSize = Self.textFontSize * displayScale
        let font = NSFont.systemFont(ofSize: fontSize, weight: .medium)
        let origin = CGPoint(
            x: rect.minX + point.x * displayScale,
            y: rect.minY + point.y * displayScale
        )
        let height = ceil(font.ascender - font.descender + font.leading)
        let width = max(40, min(240, rect.maxX - origin.x))
        let field = NSTextField(frame: CGRect(x: origin.x, y: origin.y, width: width, height: height))
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = currentStyle.color.nsColor.withAlphaComponent(currentStyle.opacity)
        field.delegate = self
        field.setAccessibilityIdentifier("annotationTextEditor")
        addSubview(field)

        textEditor = field
        textEditorImageOrigin = point
        window?.makeFirstResponder(field)
    }

    /// Commits the inline text as an annotation; empty input is discarded.
    func commitTextEditing() {
        guard !isFinishingText, let field = textEditor else { return }
        isFinishingText = true
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = textEditorImageOrigin
        textEditor = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        isFinishingText = false

        guard !text.isEmpty else { return }
        document.addObject(
            TextObject(text: text, origin: origin, fontSize: Self.textFontSize, style: currentStyle)
        )
        onDocumentChanged?()
        needsDisplay = true
    }

    /// Drops the inline text, leaving the document untouched.
    func cancelTextEditing() {
        guard !isFinishingText, let field = textEditor else { return }
        isFinishingText = true
        textEditor = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        isFinishingText = false
    }

    /// Test seam: types into the inline field, as the field editor would.
    func setTextEditingValue(_ text: String) {
        textEditor?.stringValue = text
    }
}

extension AnnotationCanvasView: NSTextFieldDelegate {
    func control(
        _ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            commitTextEditing()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelTextEditing()
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        commitTextEditing()
    }
}
