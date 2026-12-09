import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
    }
}

/// Dims every display and lets the user drag out a capture region. The
/// confirmed rect is in the target display's local top-left point space.
@MainActor
final class CaptureOverlayController {
    /// Sole strong owner of the overlay windows; releasing the array releases
    /// them and AppKit takes them off screen on dealloc.
    private var windows: [CaptureOverlayWindow] = []
    private var completion: ((ScreenshotSelection?) -> Void)?
    private var finished = false

    func start(completion: @escaping (ScreenshotSelection?) -> Void) {
        guard windows.isEmpty else { return }
        self.completion = completion
        finished = false

        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            let window = CaptureOverlayWindow(screen: screen)
            let view = CaptureOverlayView(screen: screen)
            view.onConfirm = { [weak self] rect in
                self?.finish(
                    selection: ScreenshotSelection(
                        rect: rect,
                        displayID: displayID,
                        scale: screen.backingScaleFactor,
                        screenFrame: screen.frame,
                        screenVisibleFrame: screen.visibleFrame
                    )
                )
            }
            view.onCancel = { [weak self] in self?.finish(selection: nil) }
            window.contentView = view
            windows.append(window)
        }

        guard !windows.isEmpty else {
            finish(selection: nil)
            return
        }

        NSApp.activate()
        for window in windows {
            window.orderFrontRegardless()
        }
        // Put the keyboard focus on the display under the pointer so Esc and
        // Enter work where the user is looking.
        let pointer = NSEvent.mouseLocation
        let active = windows.first { $0.frame.contains(pointer) } ?? windows[0]
        active.makeKeyAndOrderFront(nil)
        if let view = active.contentView {
            active.makeFirstResponder(view)
        }
    }

    /// Escape path shared with the overlay view; safe to call at any time.
    func cancel() {
        finish(selection: nil)
    }

    private func finish(selection: ScreenshotSelection?) {
        guard !finished else { return }
        finished = true
        close()
        completion?(selection)
        completion = nil
    }

    private func close() {
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
    }
}

private final class CaptureOverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class CaptureOverlayView: NSView {
    var onConfirm: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private let screen: NSScreen
    private enum DragMode {
        case creating
        case moving
        case resizing(CaptureSelectionResizeHandle)
    }

    private var dragMode: DragMode?
    private var dragStart: CGPoint?
    private var selectionAtDragStart: CGRect = .zero
    private var selection: CGRect = .zero

    init(screen: NSScreen) {
        self.screen = screen
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        ctx.setFillColor(NSColor.black.withAlphaComponent(0.28).cgColor)
        ctx.fill(bounds)

        guard selection.width > 0, selection.height > 0 else { return }

        // Punch the selected region out of the dim layer.
        ctx.setBlendMode(.clear)
        ctx.fill(selection)
        ctx.setBlendMode(.normal)

        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(selection.insetBy(dx: 0.5, dy: 0.5))

        drawHandles(in: ctx)
        drawInfoLabel(in: ctx)
    }

    private func drawHandles(in ctx: CGContext) {
        let points = [
            CGPoint(x: selection.minX, y: selection.minY),
            CGPoint(x: selection.midX, y: selection.minY),
            CGPoint(x: selection.maxX, y: selection.minY),
            CGPoint(x: selection.maxX, y: selection.midY),
            CGPoint(x: selection.maxX, y: selection.maxY),
            CGPoint(x: selection.midX, y: selection.maxY),
            CGPoint(x: selection.minX, y: selection.maxY),
            CGPoint(x: selection.minX, y: selection.midY),
        ]
        for point in points {
            let rect = CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fill(rect)
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
            ctx.setLineWidth(1)
            ctx.stroke(rect)
        }
    }

    private func drawInfoLabel(in ctx: CGContext) {
        let scale = screen.backingScaleFactor
        let pixelSize =
            "\(Int((selection.width * scale).rounded())) × \(Int((selection.height * scale).rounded()))"
        let text = "\(pixelSize) · ↵ 确认 · esc 取消"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        var origin = CGPoint(x: selection.minX, y: selection.maxY + 8)
        if origin.y + textSize.height + 6 > bounds.maxY {
            origin.y = selection.maxY - textSize.height - 8
        }
        if origin.x + textSize.width + 12 > bounds.maxX {
            origin.x = bounds.maxX - textSize.width - 12
        }
        let background = CGRect(
            x: origin.x - 6,
            y: origin.y - 3,
            width: textSize.width + 12,
            height: textSize.height + 6
        )
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.65).cgColor)
        ctx.fill(background)
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard selection.width >= 8, selection.height >= 8,
            let target = CaptureSelectionGeometry.hitTarget(
                at: point, selectionRect: selection, hitSlop: 6)
        else {
            NSCursor.crosshair.set()
            return
        }
        switch target {
        case .move:
            NSCursor.openHand.set()
        case .resize(let handle):
            switch handle {
            case .top, .bottom:
                NSCursor.resizeUpDown.set()
            case .left, .right:
                NSCursor.resizeLeftRight.set()
            case .topLeft, .topRight, .bottomLeft, .bottomRight:
                NSCursor.crosshair.set()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        // Double-click inside an existing selection confirms it.
        if event.clickCount >= 2, selection.width >= 8, selection.height >= 8,
            selection.contains(point)
        {
            onConfirm?(selection)
            return
        }

        if selection.width >= 8, selection.height >= 8,
            let target = CaptureSelectionGeometry.hitTarget(
                at: point, selectionRect: selection, hitSlop: 6)
        {
            switch target {
            case .move: dragMode = .moving
            case .resize(let handle): dragMode = .resizing(handle)
            }
            selectionAtDragStart = selection
        } else {
            dragMode = .creating
            selection = .zero
        }
        dragStart = point
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragMode, let dragStart else { return }
        let current = convert(event.locationInWindow, from: nil)

        switch dragMode {
        case .creating:
            if event.modifierFlags.contains(.shift) {
                selection = CaptureSelectionGeometry.rect(
                    from: dragStart,
                    to: current,
                    in: bounds,
                    minSize: CGSize(width: 1, height: 1),
                    aspectRatio: 1
                )
            } else {
                selection = CaptureSelectionGeometry.rect(
                    from: dragStart,
                    to: current,
                    in: bounds,
                    minSize: CGSize(width: 1, height: 1)
                )
            }
        case .moving:
            selection = CaptureSelectionGeometry.move(
                selectionAtDragStart,
                by: CGVector(
                    dx: current.x - dragStart.x,
                    dy: current.y - dragStart.y
                ),
                in: bounds
            )
        case .resizing(let handle):
            selection = CaptureSelectionGeometry.resize(
                selectionAtDragStart,
                handle: handle,
                to: current,
                in: bounds,
                minSize: CGSize(width: 8, height: 8)
            )
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = nil
        dragStart = nil
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:  // Escape
            onCancel?()
        case 36, 76:  // Return / keypad Enter
            confirmIfValid()
        default:
            super.keyDown(with: event)
        }
    }

    private func confirmIfValid() {
        guard selection.width >= 8, selection.height >= 8 else { return }
        onConfirm?(selection)
    }
}
