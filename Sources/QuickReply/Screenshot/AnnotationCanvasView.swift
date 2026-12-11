import AppKit

/// The eight resize grips around a selected annotation.
enum AnnotationResizeHandle: CaseIterable, Equatable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    var affectsLeft: Bool { [.topLeft, .left, .bottomLeft].contains(self) }
    var affectsRight: Bool { [.topRight, .right, .bottomRight].contains(self) }
    var affectsTop: Bool { [.topLeft, .top, .topRight].contains(self) }
    var affectsBottom: Bool { [.bottomLeft, .bottom, .bottomRight].contains(self) }
}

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
    var currentStyle: StrokeStyle
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    /// Fires after any document mutation so the toolbar can refresh undo state.
    var onDocumentChanged: (() -> Void)?

    private var draft: (any AnnotationObject)?
    private var dragStart: CGPoint?
    private var draggedObjectID: ObjectID?
    private var lastDragPoint: CGPoint?
    private var dragUndoStarted = false
    private var resizeHandle: AnnotationResizeHandle?
    private var resizeStartBounds: CGRect?
    private var resizedObjectID: ObjectID?
    /// View region painted last frame, so the next repaint can clear the old one.
    private var lastPaintedRect: CGRect = .zero
    /// A spotlight dims the whole canvas, so entering/leaving that state
    /// cannot be handled by the incremental dirty-rect path.
    private var lastSpotlightDimActive = false

    /// Inline text entry shown where the user clicked, so what they type is what
    /// the annotation renders. A modal alert cannot appear above the screen-level
    /// capture overlay and swallows mouse clicks.
    private var textEditor: AnnotationInlineTextView?
    private var textEditorImageOrigin: CGPoint = .zero
    private var isFinishingText = false

    var isEditingText: Bool { textEditor != nil }
    /// Test seam: the inline field, so tests can type and commit without events.
    var textEditorField: AnnotationInlineTextView? { textEditor }
    /// Point size used for new text and the text-size toolbar control.
    var textPointSize: CGFloat = 28

    var imageSize: CGSize {
        CGSize(width: sourceImage.width, height: sourceImage.height)
    }

    /// View points per image pixel; the toolbar converts text points with it.
    var displayScale: CGFloat {
        imageSize.width > 0 ? imageRect.width / imageSize.width : 1
    }

    init(sourceImage: CGImage, style: StrokeStyle = StrokeStyle()) {
        self.sourceImage = sourceImage
        currentStyle = style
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

        // Handles and the dashed box belong to the select tool; drawing another
        // shape must not look like the previous one is still selected.
        if tool == .select, let selected = document.selectedObject {
            let viewRect = ScreenshotGeometry.viewRect(
                fromImage: selected.pathBounds,
                imageRect: rect,
                imageSize: imageSize
            )
            let path = NSBezierPath(rect: viewRect.insetBy(dx: -2, dy: -2))
            path.lineWidth = 1
            let dash: [CGFloat] = [4, 3]
            path.setLineDash(dash, count: dash.count, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()

            for handle in AnnotationResizeHandle.allCases {
                let center = handle.point(in: viewRect)
                let grip = CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)
                NSColor.windowBackgroundColor.setFill()
                grip.fill()
                NSColor.controlAccentColor.setStroke()
                NSBezierPath(rect: grip).stroke()
            }
        }
    }

    private func draw(_ object: any AnnotationObject, in ctx: CGContext) {
        if let pixelate = object as? PixelateObject {
            _ = pixelate.renderWithSource(in: ctx, sourceImage: sourceImage)
        } else {
            object.render(in: ctx)
        }
    }

    /// Repaints only the view region covered by an image-space rect (plus last
    /// frame's), so dragging an annotation does not redraw the whole image.
    /// An empty rect just clears what was painted last frame.
    private func repaint(image imageSpaceRect: CGRect, padding: CGFloat = 12) {
        let dimActive = spotlightDimActive
        if Self.needsFullRepaint(wasSpotlightDimActive: lastSpotlightDimActive, isActive: dimActive) {
            lastSpotlightDimActive = dimActive
            lastPaintedRect = .zero
            needsDisplay = true
            return
        }
        lastSpotlightDimActive = dimActive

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

    /// Option-click cycles front-to-back through objects under the pointer.
    private func nextOverlappingObject(
        after hit: any AnnotationObject,
        at point: CGPoint
    ) -> any AnnotationObject {
        let hits = document.objectsAt(point: point, threshold: hitThreshold)
        guard let selected = document.selectedObject,
            let index = hits.firstIndex(where: { $0.id == selected.id })
        else { return hit }
        return hits[(index + 1) % hits.count]
    }

    override func mouseDown(with event: NSEvent) {
        // The click that finishes an inline label is consumed: reusing it would
        // commit the text and immediately open another empty editor.
        let wasEditingText = isEditingText
        commitTextEditing()
        window?.makeFirstResponder(self)
        guard !wasEditingText else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        // The letterbox around a scaled image is background, not image edge.
        guard let point = imagePointInBounds(for: event) else {
            if tool == .select {
                document.clearSelection()
                onDocumentChanged?()
                repaint(image: .zero)
            }
            return
        }

        switch tool {
        case .select:
            let optionClick =
                event.modifierFlags.intersection([.command, .option, .control, .shift])
                == .option
            if !optionClick, let selected = document.selectedObject,
                let handle = resizeHandle(atViewPoint: viewPoint)
            {
                resizeHandle = handle
                resizeStartBounds = selected.pathBounds
                resizedObjectID = selected.id
                dragUndoStarted = false
                return
            }
            if let hit = document.objectAt(point: point, threshold: hitThreshold) {
                let target = optionClick ? nextOverlappingObject(after: hit, at: point) : hit
                document.selectObject(id: target.id)
                draggedObjectID = target.id
                lastDragPoint = point
                dragUndoStarted = false
            } else {
                document.clearSelection()
            }
            // The toolbar mirrors the selected object's style.
            onDocumentChanged?()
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

        if let resizeHandle, let resizeStartBounds, let resizedObjectID {
            if !dragUndoStarted {
                // One undo step for the whole resize gesture.
                document.beginDrag()
                dragUndoStarted = true
                onDocumentChanged?()
            }
            let oldBounds = document.selectedObject?.bounds ?? resizeStartBounds
            let newBounds = Self.resizedRect(
                resizeStartBounds,
                handle: resizeHandle,
                to: point,
                within: CGRect(origin: .zero, size: imageSize),
                minSize: 1
            )
            document.resizeObject(id: resizedObjectID, to: newBounds)
            repaint(image: oldBounds.union(newBounds))
            return
        }

        if let draggedObjectID, let lastDragPoint {
            if !dragUndoStarted {
                // Push the snapshot only once a real drag starts, so a plain
                // click does not add an invisible undo step.
                document.beginDrag()
                dragUndoStarted = true
                onDocumentChanged?()
            }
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
        if let draft, draft.isMeaningful {
            (draft as? FreehandObject)?.finishDrawing()
            document.addObject(draft)
            onDocumentChanged?()
            self.draft = nil
            repaint(image: draft.bounds)
        } else {
            self.draft = nil
            repaint(image: .zero)
        }
        draggedObjectID = nil
        lastDragPoint = nil
        dragUndoStarted = false
        dragStart = nil
        resizeHandle = nil
        resizeStartBounds = nil
        resizedObjectID = nil
    }

    /// Keep the hit target at least 8 screen points wide even when a large
    /// image is displayed scaled down.
    private var hitThreshold: CGFloat {
        let scale = imageRect.width / imageSize.width
        return Self.hitThreshold(displayScale: scale)
    }

    static func hitThreshold(displayScale: CGFloat) -> CGFloat {
        guard displayScale > 0 else { return 8 }
        return max(8, 8 / displayScale)
    }

    /// Internal for tests: which grip (if any) is under a point in view space.
    func resizeHandle(atViewPoint point: CGPoint) -> AnnotationResizeHandle? {
        guard let selected = document.selectedObject else { return nil }
        let rect = ScreenshotGeometry.viewRect(
            fromImage: selected.pathBounds, imageRect: imageRect, imageSize: imageSize)
        return AnnotationResizeHandle.allCases.first { handle in
            let center = handle.point(in: rect)
            return abs(point.x - center.x) <= 6 && abs(point.y - center.y) <= 6
        }
    }

    /// Applies one grip drag to the starting rect, clamped to the image.
    static func resizedRect(
        _ rect: CGRect,
        handle: AnnotationResizeHandle,
        to point: CGPoint,
        within bounds: CGRect,
        minSize: CGFloat
    ) -> CGRect {
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY
        if handle.affectsLeft { minX = point.x }
        if handle.affectsRight { maxX = point.x }
        if handle.affectsTop { minY = point.y }
        if handle.affectsBottom { maxY = point.y }

        minX = min(max(minX, bounds.minX), bounds.maxX)
        maxX = min(max(maxX, bounds.minX), bounds.maxX)
        minY = min(max(minY, bounds.minY), bounds.maxY)
        maxY = min(max(maxY, bounds.minY), bounds.maxY)

        if maxX - minX < minSize {
            if handle.affectsLeft {
                minX = max(bounds.minX, maxX - minSize)
            } else {
                maxX = min(bounds.maxX, minX + minSize)
            }
        }
        if maxY - minY < minSize {
            if handle.affectsTop {
                minY = max(bounds.minY, maxY - minSize)
            } else {
                maxY = min(bounds.maxY, minY + minSize)
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 28 screen points converted to image pixels at the current display scale,
    /// so text keeps the same visual size as the quick-bar prompt.
    static func textFontSize(displayScale: CGFloat) -> CGFloat {
        guard displayScale > 0 else { return 28 }
        return 28 / displayScale
    }

    private var spotlightDimActive: Bool {
        draft is SpotlightObject || document.objects.contains { $0 is SpotlightObject }
    }

    static func needsFullRepaint(wasSpotlightDimActive: Bool, isActive: Bool) -> Bool {
        wasSpotlightDimActive != isActive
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
        case "]", "}":
            if event.modifierFlags.contains(.shift) {
                document.bringSelectedToFront()
            } else {
                document.bringSelectedForward()
            }
            onDocumentChanged?()
            needsDisplay = true
            return true
        case "[", "{":
            if event.modifierFlags.contains(.shift) {
                document.sendSelectedToBack()
            } else {
                document.sendSelectedBackward()
            }
            onDocumentChanged?()
            needsDisplay = true
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Arrow keys nudge the selection by pixels (Shift = 10 px).
        if let selected = document.selectedObject,
            event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        {
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let delta: CGSize?
            switch event.keyCode {
            case 123: delta = CGSize(width: -step, height: 0)
            case 124: delta = CGSize(width: step, height: 0)
            case 125: delta = CGSize(width: 0, height: step)
            case 126: delta = CGSize(width: 0, height: -step)
            default: delta = nil
            }
            if let delta {
                let old = selected.bounds
                // Key repeat moves the object many times; one snapshot per
                // burst keeps a single undo from stepping back only 1 px.
                if !event.isARepeat {
                    document.beginDrag()
                }
                document.moveObject(id: selected.id, by: delta)
                onDocumentChanged?()
                repaint(image: old.union(selected.bounds))
                return
            }
        }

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
        clampedImagePoint(convert(event.locationInWindow, from: nil))
    }

    /// Nil when the click landed in the letterbox around the fitted image.
    private func imagePointInBounds(for event: NSEvent) -> CGPoint? {
        let viewPoint = convert(event.locationInWindow, from: nil)
        guard imageRect.contains(viewPoint) else { return nil }
        return clampedImagePoint(viewPoint)
    }

    private func clampedImagePoint(_ viewPoint: CGPoint) -> CGPoint {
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
            return PixelateObject(rect: rect, blockSize: 12)
        case .spotlight:
            return SpotlightObject(rect: rect, style: currentStyle)
        case .highlighter:
            var style = currentStyle
            style.color = .yellow
            style.opacity = 0.35
            style.filled = true
            style.lineWidth = 12
            return RectangleObject(rect: rect, style: style)
        case .select, .text:
            return nil
        }
    }

    /// Shows an editable text field at the clicked spot, in the final style, so
    /// the user types directly on the image instead of into a modal dialog.
    func beginTextEditing(at point: CGPoint) {
        commitTextEditing()
        // The inline field owns the edit now: keeping an older selection would
        // let toolbar style changes restyle that object while the user types.
        document.clearSelection()
        let rect = imageRect
        guard rect.width > 0, rect.height > 0 else { return }

        let displayScale = rect.width / imageSize.width
        let font = NSFont.systemFont(ofSize: textPointSize, weight: .medium)
        let origin = CGPoint(
            x: rect.minX + point.x * displayScale,
            y: rect.minY + point.y * displayScale
        )
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let remainingHeight = max(lineHeight, rect.maxY - origin.y)
        let height = min(max(lineHeight * 3, lineHeight), remainingHeight)
        let width = max(60, min(320, rect.maxX - origin.x))
        let field = AnnotationInlineTextView.make(
            frame: CGRect(x: origin.x, y: origin.y, width: width, height: height),
            font: font,
            textColor: currentStyle.color.nsColor.withAlphaComponent(currentStyle.opacity)
        )
        field.maxHeight = remainingHeight
        field.onCommit = { [weak self] in self?.commitTextEditing() }
        field.onCancel = { [weak self] in self?.cancelTextEditing() }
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
        let text = field.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = textEditorImageOrigin
        let viewWidth = field.frame.width
        textEditor = nil
        window?.makeFirstResponder(self)
        field.removeFromSuperview()
        isFinishingText = false

        guard !text.isEmpty else { return }
        let displayScale = imageSize.width > 0 ? imageRect.width / imageSize.width : 1
        let fontSize = displayScale > 0 ? textPointSize / displayScale : textPointSize
        let boxSize =
            text.contains("\n")
            ? Self.textBoxSize(
                text: text,
                font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                maxWidth: viewWidth / max(displayScale, 0.001)
            )
            : nil
        document.addObject(
            TextObject(
                text: text,
                origin: origin,
                boxSize: boxSize,
                fontSize: fontSize,
                style: currentStyle
            )
        )
        onDocumentChanged?()
        needsDisplay = true
    }

    /// Bounding box for a multi-line label, in image pixels. `TextObject` adds
    /// 4 px padding on each side when it draws into `boxSize`.
    static func textBoxSize(text: String, font: NSFont, maxWidth: CGFloat) -> CGSize {
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        )
        return CGSize(width: ceil(measured.width) + 8, height: ceil(measured.height) + 8)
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
        textEditor?.string = text
    }
}
