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

    // The selection geometry calls the maxY edge “top”, while image coordinates start at minY.
    var selectionHandle: CaptureSelectionResizeHandle {
        switch self {
        case .topLeft: return .bottomLeft
        case .top: return .bottom
        case .topRight: return .bottomRight
        case .right: return .right
        case .bottomRight: return .topRight
        case .bottom: return .top
        case .bottomLeft: return .topLeft
        case .left: return .left
        }
    }
}

/// Draws the captured image plus the annotation document, and turns mouse
/// gestures into annotation objects. All geometry is kept in image pixels;
/// the view only scales it for display.
@MainActor
final class AnnotationCanvasView: NSView {
    let sourceImage: CGImage
    let document: AnnotationDocument
    var unverifiedJoins: [Int] = []

    var tool: AnnotationTool = .select {
        didSet {
            commitTextEditing()
            if tool != oldValue { previousToolSelection = tool == .select ? nil : document.selectedObjectID }
            draft = nil
            // Selection handles are only drawn for the select tool; switching
            // tools must clear them immediately instead of on the next edit.
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    // Object-only properties such as a highlighter’s opacity must not become drawing defaults.
    var drawingStyle: StrokeStyle {
        didSet {
            if drawingStyle.color != oldValue.color || drawingStyle.opacity != oldValue.opacity {
                inlineText.field?.updateColor(drawingStyle.inlineTextColor)
            }
        }
    }
    private var previousToolSelection: ObjectID?
    var styleSelection: (any AnnotationObject)? {
        document.selectedObjectID == previousToolSelection ? nil : document.selectedObject
    }
    var currentStyle: StrokeStyle { styleSelection?.style ?? drawingStyle }
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    /// Fires after any document mutation so the toolbar can refresh undo state.
    var onDocumentChanged: (() -> Void)?

    private var draft: (any AnnotationObject)?
    private var dragStart: CGPoint?
    private var objectDrag: (id: ObjectID, last: CGPoint, fromMargin: Bool)?
    private var dragUndoStarted = false
    private var resizeHandle: AnnotationResizeHandle?
    private var resizeStartBounds: CGRect?
    private var resizedObjectID: ObjectID?
    /// View region painted last frame, so the next repaint can clear the old one.
    private(set) var lastPaintedRect: CGRect = .zero
    /// A spotlight dims the whole canvas, so entering/leaving that state
    /// cannot be handled by the incremental dirty-rect path.
    private var lastSpotlightDimActive = false

    /// Inline text entry shown where the user clicked, so what they type is what
    /// the annotation renders. A modal alert cannot appear above the screen-level
    /// capture overlay and swallows mouse clicks.
    private let inlineText = InlineTextEditingSession()

    var isEditingText: Bool { inlineText.isEditing }
    /// Test seam: the inline field, so tests can type and commit without events.
    var textEditorField: AnnotationInlineTextView? { inlineText.field }
    /// Point size used for new text and the text-size toolbar control.
    var textPointSize: CGFloat = 28 {
        didSet { inlineText.updatePointSize(textPointSize, within: imageRect, displayScale: displayScale) }
    }

    var imageSize: CGSize {
        CGSize(width: sourceImage.width, height: sourceImage.height)
    }

    /// View points per image pixel; the toolbar converts text points with it.
    var displayScale: CGFloat {
        imageSize.width > 0 ? imageRect.width / imageSize.width : 1
    }

    init(sourceImage: CGImage, style: StrokeStyle = StrokeStyle()) {
        self.sourceImage = sourceImage
        drawingStyle = style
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
        _ = AnnotationRenderer.compose(
            document.objects,
            draft: draft,
            sourceImage: sourceImage,
            canvas: CGRect(origin: .zero, size: imageSize),
            extraSpotlight: (draft as? SpotlightObject)?.rect,
            in: ctx
        )
        ctx.restoreGState()

        // Keep review markers in view space, outside the document and its PNG export.
        for row in unverifiedJoins {
            let y = rect.minY + CGFloat(row) * displayScale
            for (edge, direction) in [(rect.minX, CGFloat(1)), (rect.maxX, CGFloat(-1))] {
                let marker = NSBezierPath()
                marker.move(to: CGPoint(x: edge, y: y - 6))
                marker.line(to: CGPoint(x: edge + 10 * direction, y: y))
                marker.line(to: CGPoint(x: edge, y: y + 6))
                marker.close()
                NSColor.systemOrange.setFill()
                marker.fill()
                NSColor.black.withAlphaComponent(0.65).setStroke()
                marker.stroke()
            }
        }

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
    private func nextOverlappingObject(at point: CGPoint, threshold: CGFloat) -> (any AnnotationObject)? {
        let hits = document.objectsAt(point: point, threshold: threshold)
        guard let selected = document.selectedObjectID,
            let index = hits.firstIndex(where: { $0.id == selected })
        else { return hits.first }
        return hits[(index + 1) % hits.count]
    }

    /// While an export snapshot is in flight, further edits would not be in the
    /// exported image; ignore input until it finishes.
    var isLocked = false

    // The document only represents the complete gesture after mouse-up.
    var isInteractionInProgress: Bool {
        dragStart != nil || objectDrag != nil || resizeHandle != nil
    }

    override func mouseDown(with event: NSEvent) {
        guard !isLocked else { return }
        // The click that finishes an inline label is consumed: reusing it would
        // commit the text and immediately open another empty editor.
        let wasEditingText = isEditingText
        commitTextEditing()
        window?.makeFirstResponder(self)
        guard !wasEditingText else { return }
        let viewPoint = convert(event.locationInWindow, from: nil)
        // The last dirty rect may have been reset by a full redraw or a completed drag.
        if tool == .select, let oldSelection = document.selectedObject {
            let oldHandles = ScreenshotGeometry.viewRect(
                fromImage: oldSelection.pathBounds, imageRect: imageRect, imageSize: imageSize)
            setNeedsDisplay(oldHandles.insetBy(dx: -6, dy: -6))
        }
        let rect = imageRect
        let inside = rect.contains(viewPoint)
        guard !rect.isEmpty, bounds.contains(viewPoint), inside || tool == .select else { return }
        let point = ScreenshotGeometry.imagePoint(fromView: viewPoint, imageRect: rect, imageSize: imageSize)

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
            // Outside the source, pick only the annotation itself, never the nearby image edge.
            let threshold = inside ? hitThreshold : 0
            let target =
                optionClick
                ? nextOverlappingObject(at: point, threshold: threshold)
                : document.objectAt(point: point, threshold: threshold)
            if let target {
                document.selectObject(id: target.id)
                objectDrag = (target.id, point, !inside)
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
        guard !isLocked else { return }
        let point = imagePoint(for: event)

        if let resizeHandle, let resizeStartBounds, let resizedObjectID {
            let newBounds = Self.resizedRect(
                resizeStartBounds,
                handle: resizeHandle,
                to: point,
                within: CGRect(origin: .zero, size: imageSize),
                minSize: 1
            )
            guard let target = document.selectedObject, target.id == resizedObjectID,
                target.pathBounds != newBounds
            else { return }
            if !dragUndoStarted {
                // Clamping can consume the entire drag without changing the annotation.
                document.beginDrag()
                dragUndoStarted = true
                onDocumentChanged?()
            }
            let oldBounds = target.bounds
            document.resizeObject(id: resizedObjectID, to: newBounds)
            repaint(image: oldBounds.union(newBounds))
            return
        }

        if let objectDrag {
            guard point != objectDrag.last else { return }
            if !dragUndoStarted {
                // Push the snapshot only once a real drag starts, so a plain
                // click does not add an invisible undo step.
                document.beginDrag()
                dragUndoStarted = true
                onDocumentChanged?()
            }
            document.moveObject(
                id: objectDrag.id,
                by: CGSize(width: point.x - objectDrag.last.x, height: point.y - objectDrag.last.y)
            )
            self.objectDrag?.last = point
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
        guard !isLocked else { return }
        if let draft, draft.isMeaningful {
            (draft as? FreehandObject)?.finishDrawing()
            document.addObject(draft)
            onDocumentChanged?()
            self.draft = nil
            repaint(image: draft.bounds)
        } else if draft != nil {
            self.draft = nil
            repaint(image: .zero)
        }
        if dragUndoStarted, let start = resizeStartBounds,
            let text = document.selectedObject as? TextObject, text.id == resizedObjectID,
            text.pathBounds.width != start.width || text.pathBounds.height > start.height
        {
            // Reflow once so a wrapped height never feeds back into font scaling during the drag.
            let old = text.bounds
            text.reflowBox(expandOnly: text.pathBounds.width == start.width)
            repaint(image: old.union(text.bounds))
            onDocumentChanged?()
        }
        objectDrag = nil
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
        // Keep a movable interior even when opposite hit areas would overlap.
        let interior = rect.insetBy(dx: min(6, rect.width / 4), dy: min(6, rect.height / 4))
        guard !interior.contains(point) else { return nil }
        let nearest = AnnotationResizeHandle.allCases.min {
            let a = $0.point(in: rect)
            let b = $1.point(in: rect)
            return hypot(point.x - a.x, point.y - a.y) < hypot(point.x - b.x, point.y - b.y)
        }
        guard let nearest else { return nil }
        let center = nearest.point(in: rect)
        return abs(point.x - center.x) <= 6 && abs(point.y - center.y) <= 6 ? nearest : nil
    }

    /// Applies one grip drag to the starting rect, clamped to the image.
    static func resizedRect(
        _ rect: CGRect,
        handle: AnnotationResizeHandle,
        to point: CGPoint,
        within bounds: CGRect,
        minSize: CGFloat
    ) -> CGRect {
        // An annotation can start outside the image. A selection only clamps its moving edges.
        let start = CaptureSelectionGeometry.clamp(CGPoint(x: rect.minX, y: rect.minY), to: bounds)
        let end = CaptureSelectionGeometry.clamp(CGPoint(x: rect.maxX, y: rect.maxY), to: bounds)
        var clipped = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        // A line may have zero extent along the axis that isn't being dragged.
        switch handle {
        case .left, .right: clipped.size.height = max(minSize, clipped.height)
        case .top, .bottom: clipped.size.width = max(minSize, clipped.width)
        default: break
        }
        let resized = CaptureSelectionGeometry.resize(
            clipped, handle: handle.selectionHandle, to: point, in: bounds,
            minSize: CGSize(width: minSize, height: minSize))
        return resized.intersection(bounds)
    }

    private var spotlightDimActive: Bool {
        draft is SpotlightObject || document.objects.contains { $0 is SpotlightObject }
    }

    static func needsFullRepaint(wasSpotlightDimActive: Bool, isActive: Bool) -> Bool {
        wasSpotlightDimActive != isActive
    }

    enum HistoryAction { case undo, redo }

    func performHistoryAction(_ action: HistoryAction) {
        guard !isLocked, !isInteractionInProgress else { return }
        switch action {
        case .undo: document.undo()
        case .redo: document.redo()
        }
        onDocumentChanged?()
        needsDisplay = true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // While typing, ⌘C/⌘S/⌘Z belong to the text editor, not the canvas.
        guard !isEditingText, let key = ScreenshotKey.commandKey(event)
        else {
            return super.performKeyEquivalent(with: event)
        }
        if key == "z" {
            performHistoryAction(event.modifierFlags.contains(.shift) ? .redo : .undo)
            return true
        }
        // The export snapshot froze the document; swallow the shortcuts this
        // canvas owns so it cannot mutate or start a second export while locked.
        if isLocked || isInteractionInProgress {
            return ["c", "s", "]", "}", "[", "{"].contains(key)
        }
        switch key {
        case "c":
            onCopy?()
            return true
        case "s":
            onSave?()
            return true
        case "]", "}":
            guard styleSelection != nil else { return true }
            if event.modifierFlags.contains(.shift) {
                document.bringSelectedToFront()
            } else {
                document.bringSelectedForward()
            }
            onDocumentChanged?()
            needsDisplay = true
            return true
        case "[", "{":
            guard styleSelection != nil else { return true }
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
        guard !isLocked, !isInteractionInProgress else { return }
        if let selected = styleSelection,
            let delta = ScreenshotKey.nudge(forKeyCode: event.keyCode, modifiers: event.modifierFlags)
        {
            let old = selected.bounds
            // A sustained key press is one undoable edit in image pixels.
            if !event.isARepeat { document.beginDrag() }
            document.moveObject(id: selected.id, by: CGSize(width: delta.dx, height: delta.dy))
            onDocumentChanged?()
            repaint(image: old.union(selected.bounds))
            return
        }

        switch event.keyCode {
        case 51, 117:  // Delete / forward delete
            guard styleSelection != nil else { return }
            document.removeSelected()
            onDocumentChanged?()
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
    }

    private func imagePoint(for event: NSEvent) -> CGPoint {
        let viewPoint = convert(event.locationInWindow, from: nil)
        let rect = imageRect
        // Keep the grab offset until the pointer returns to the source.
        let limits = objectDrag?.fromMargin == true ? bounds : rect
        return ScreenshotGeometry.imagePoint(
            fromView: CaptureSelectionGeometry.clamp(viewPoint, to: limits), imageRect: rect, imageSize: imageSize)
    }

    /// Builds the object for the active tool. Internal so tests can lock the
    /// tool-to-object mapping without synthesizing mouse events.
    func makeObject(
        from start: CGPoint,
        to end: CGPoint
    ) -> (any AnnotationObject)? {
        AnnotationObjectFactory.make(tool: tool, from: start, to: end, style: drawingStyle)
    }

    /// Shows an editable text field at the clicked spot, in the final style, so
    /// the user types directly on the image instead of into a modal dialog.
    func beginTextEditing(at point: CGPoint) {
        guard !isLocked else { return }
        commitTextEditing()
        // The inline field owns the edit now: keeping an older selection would
        // let toolbar style changes restyle that object while the user types.
        document.clearSelection()
        let rect = imageRect
        guard rect.width > 0, rect.height > 0, imageSize.width > 0 else { return }

        let displayScale = rect.width / imageSize.width
        let origin = CGPoint(
            x: rect.minX + point.x * displayScale,
            y: rect.minY + point.y * displayScale
        )
        let field = AnnotationInlineText.makeField(
            at: origin,
            within: rect,
            pointSize: textPointSize,
            displayScale: displayScale,
            textColor: drawingStyle.inlineTextColor,
            onCommit: { [weak self] in self?.commitTextEditing() },
            onCancel: { [weak self] in self?.cancelTextEditing() }
        )
        addSubview(field)

        // The field may be clamped near the image edge; commit at the position
        // actually shown rather than the raw click point.
        let clampedPoint = CGPoint(
            x: point.x + (field.frame.minX - origin.x) / displayScale,
            y: point.y + (field.frame.minY - origin.y) / displayScale
        )
        inlineText.begin(field: field, origin: clampedPoint)
        window?.makeFirstResponder(field)
    }

    /// Commits the inline text as an annotation; empty input is discarded.
    func commitTextEditing() {
        guard let finished = inlineText.finish(in: self), !finished.text.isEmpty else { return }
        let pixelsPerPoint =
            imageRect.width > 0 && imageSize.width > 0
            ? imageSize.width / imageRect.width : 1
        guard
            let object = AnnotationInlineText.makeTextObject(
                text: finished.text,
                fieldWidth: finished.width,
                pointSize: textPointSize,
                pixelsPerPoint: pixelsPerPoint,
                origin: finished.origin,
                style: drawingStyle
            )
        else { return }
        document.addObject(object)
        onDocumentChanged?()
        needsDisplay = true
    }

    /// Drops the inline text, leaving the document untouched.
    func cancelTextEditing() {
        _ = inlineText.finish(in: self)
    }

    /// Test seam: types into the inline field, as the field editor would.
    func setTextEditingValue(_ text: String) {
        inlineText.setText(text)
    }
}
