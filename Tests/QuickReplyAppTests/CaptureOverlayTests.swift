import AppKit
import Testing

@testable import QuickReply

/// Pure logic behind the capture overlay: window suggestion, keyboard map,
/// quick-bar placement and the quick-bar model. Adapted from snapper (MIT).
@MainActor
struct CaptureOverlayTests {
    // MARK: - Window selection

    @Test func selectableWindowsAreNormalLayersOfUsableSize() {
        let own: pid_t = 42
        #expect(WindowDetector.isSelectable(layer: 0, size: CGSize(width: 400, height: 300), ownerPID: 7, ownPID: own))
        #expect(WindowDetector.isSelectable(layer: 3, size: CGSize(width: 400, height: 300), ownerPID: 7, ownPID: own))
        // Desktop-level and Dock-level windows are not capturable app windows.
        #expect(
            !WindowDetector.isSelectable(layer: -1, size: CGSize(width: 400, height: 300), ownerPID: 7, ownPID: own))
        #expect(
            !WindowDetector.isSelectable(layer: 999, size: CGSize(width: 400, height: 300), ownerPID: 7, ownPID: own))
        // Tiny windows (menus, tooltips) and our own overlay are skipped.
        #expect(!WindowDetector.isSelectable(layer: 0, size: CGSize(width: 40, height: 300), ownerPID: 7, ownPID: own))
        #expect(!WindowDetector.isSelectable(layer: 0, size: CGSize(width: 400, height: 30), ownerPID: 7, ownPID: own))
        #expect(
            !WindowDetector.isSelectable(layer: 0, size: CGSize(width: 400, height: 300), ownerPID: own, ownPID: own))
        // Unknown owners (system UI without an app) are not ours, so they stay.
        #expect(
            WindowDetector.isSelectable(layer: 0, size: CGSize(width: 400, height: 300), ownerPID: nil, ownPID: own))
    }

    @Test func frontToBackSortUsesZOrderAndKeepsUnknownWindowsLast() {
        let items = [10, 11, 12, 13] as [CGWindowID]
        let sorted = WindowDetector.sortedFrontToBack(items, id: { $0 }, zOrder: [12, 10])
        // 12 is frontmost, then 10, then the two not in the z-order keep their order.
        #expect(sorted == [12, 10, 11, 13])
    }

    @Test func hitTestPicksTheFrontmostWindowUnderThePoint() {
        let front = DetectedWindow(
            id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 200), title: nil, appName: nil)
        let back = DetectedWindow(
            id: 2, frame: CGRect(x: 0, y: 0, width: 400, height: 400), title: nil, appName: nil)
        #expect(WindowDetector.hitTest([front, back], at: CGPoint(x: 50, y: 50))?.id == 1)
        #expect(WindowDetector.hitTest([front, back], at: CGPoint(x: 300, y: 300))?.id == 2)
        #expect(WindowDetector.hitTest([front, back], at: CGPoint(x: 900, y: 900)) == nil)
    }

    @Test func coordinateConversionsRoundTrip() {
        let maxY = WindowDetector.primaryMaxY
        let cg = CGRect(x: 100, y: 50, width: 300, height: 200)
        let appKit = WindowDetector.cgToAppKit(cg)
        // The CG rect's top edge (y=50) becomes the AppKit rect's top (maxY).
        #expect(appKit == CGRect(x: 100, y: maxY - 250, width: 300, height: 200))
        #expect(appKit.maxY == maxY - 50)

        let point = CGPoint(x: 120, y: 340)
        let roundTripped = WindowDetector.cgToAppKit(
            CGRect(origin: WindowDetector.appKitToCG(point), size: .zero))
        #expect(roundTripped.origin == point)
    }

    @Test func localRectPlacesWindowInsideTheOverlayView() {
        // Secondary display to the left of the primary, overlay view is flipped.
        // Its height is tied to the primary's so the CG flip stays resolution-independent.
        let screenFrame = CGRect(x: -1440, y: 0, width: 1440, height: WindowDetector.primaryMaxY)
        let cgWindow = CGRect(x: -1400, y: 100, width: 500, height: 400)
        let local = WindowDetector.localRect(cgRect: cgWindow, screenFrame: screenFrame)
        // Local x is screen-relative; local y counts down from the screen's top edge.
        #expect(local == CGRect(x: 40, y: 100, width: 500, height: 400))
    }

    // MARK: - Keyboard

    @Test func keyMapMatchesEscapeReturnAndL() {
        #expect(CaptureOverlayKey.action(forKeyCode: 53) == .cancel)
        #expect(CaptureOverlayKey.action(forKeyCode: 36) == .confirm)
        #expect(CaptureOverlayKey.action(forKeyCode: 76) == .confirm)
        #expect(CaptureOverlayKey.action(forKeyCode: 37) == .scrollCapture)
        #expect(CaptureOverlayKey.action(forKeyCode: 0) == nil)
    }

    // MARK: - Quick bar placement

    @Test func quickBarSitsUnderTheSelection() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let selection = CGRect(x: 300, y: 200, width: 400, height: 200)
        let frame = CaptureQuickBarPlacement.frame(
            barSize: CGSize(width: 320, height: 40), selection: selection, bounds: bounds)
        #expect(frame.midX == selection.midX)
        #expect(frame.minY == selection.maxY + 8)
    }

    @Test func quickBarFlipsAboveWhenTheBottomIsTooClose() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let selection = CGRect(x: 300, y: 700, width: 400, height: 90)
        let frame = CaptureQuickBarPlacement.frame(
            barSize: CGSize(width: 320, height: 40), selection: selection, bounds: bounds)
        #expect(frame.maxY <= selection.minY)
        #expect(frame.minY >= bounds.minY)
    }

    @Test func quickBarStaysInsideTheScreenHorizontally() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let selection = CGRect(x: 950, y: 100, width: 40, height: 40)
        let frame = CaptureQuickBarPlacement.frame(
            barSize: CGSize(width: 320, height: 40), selection: selection, bounds: bounds)
        #expect(frame.minX >= bounds.minX)
        #expect(frame.maxX <= bounds.maxX)
    }

    // MARK: - Quick bar model

    @Test func selectingADrawingToolTogglesIt() {
        let model = CaptureQuickBarModel()
        #expect(model.activeTool == nil)
        #expect(model.select(.rectangle) == .rectangle)
        #expect(model.activeTool == .rectangle)
        // Tapping the same tool again clears it, like the editor toolbar.
        #expect(model.select(.rectangle) == nil)
        #expect(model.activeTool == nil)
        #expect(model.select(.arrow) == .arrow)
        #expect(model.select(.copy) == nil)
        #expect(model.activeTool == .arrow)
    }

    @Test func quickBarBuildsTheObjectEachToolDraws() {
        let model = CaptureQuickBarModel()
        let start = CGPoint(x: 20, y: 30)
        let end = CGPoint(x: 60, y: 90)

        model.select(.rectangle)
        let rectangle = model.makeObject(from: start, to: end)
        #expect(rectangle is RectangleObject)
        #expect(rectangle?.bounds == CGRect(x: 20, y: 30, width: 40, height: 60))

        model.select(.arrow)
        #expect(model.makeObject(from: start, to: end) is ArrowObject)

        model.select(.pixelate)
        #expect(model.makeObject(from: start, to: end) is PixelateObject)

        // Highlighting forces a wide translucent yellow fill regardless of style.
        model.style = StrokeStyle(color: .blue, lineWidth: 3)
        model.select(.highlighter)
        let highlight = model.makeObject(from: start, to: end)
        #expect(highlight is RectangleObject)
        #expect(highlight?.style.color == .yellow)
        #expect(highlight?.style.filled == true)
        #expect((highlight?.style.opacity ?? 1) < 1)
    }

    @Test func noToolMeansNoObject() {
        let model = CaptureQuickBarModel()
        #expect(model.makeObject(from: .zero, to: CGPoint(x: 10, y: 10)) == nil)
        model.select(.text)
        // Text needs a prompt, not a drag.
        #expect(model.makeObject(from: .zero, to: CGPoint(x: 10, y: 10)) == nil)
    }

    // MARK: - Quick bar view

    @Test func quickBarRendersOffscreenAndFitsItsButtons() {
        _ = NSApplication.shared
        let model = CaptureQuickBarModel()
        let bar = CaptureQuickBarView(model: model)
        // AppKit's constraint-based layout needs a window before it will draw.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = bar
        bar.layoutSubtreeIfNeeded()
        let size = bar.fittingSize
        #expect(size.width > 200)
        #expect(size.height > 20)
        bar.frame = CGRect(origin: .zero, size: size)
        bar.layoutSubtreeIfNeeded()

        if let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds) {
            bar.cacheDisplay(in: bar.bounds, to: rep)
            #expect(rep.pixelsWide > 0)
        }
        window.contentView = nil
    }

    // MARK: - Overlay interaction

    @Test func overlayWindowIsANonactivatingKeyPanel() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        let window = CaptureOverlayWindow(screen: screen)
        defer { window.orderOut(nil) }
        // A plain window would need the app to be active before it can become
        // key; a hotkey-triggered capture runs in the background.
        #expect(window.styleMask.contains(.nonactivatingPanel))
        #expect(window.canBecomeKey)
        #expect(!window.canBecomeMain)
        #expect(window.level == .screenSaver)
    }

    @Test func overlayTakesTheMouseWithoutActivatingTheApp() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first)
        let window = CaptureOverlayWindow(screen: screen)
        defer { window.orderOut(nil) }
        let view = CaptureOverlayView(screenFrame: screen.frame, scale: screen.backingScaleFactor)
        window.contentView = view

        // Capture runs with the app inactive, and AppKit drops an inactive
        // app's first click unless the view opts in; without these the press
        // and drag reach the window underneath instead of drawing a selection.
        #expect(view.acceptsFirstMouse(for: nil))
        #expect(!view.mouseDownCanMoveWindow)
        #expect(!window.ignoresMouseEvents)
        #expect(!window.isMovable)
    }

    @Test func draggingASelectionRevealsTheQuickBarAndCopyHandsBack() throws {
        let (window, overlay) = makeOverlay()
        var copied: (CGRect, [any AnnotationObject])?
        var confirmed: CGRect?
        overlay.onQuickCopy = { copied = ($0, $1) }
        overlay.onConfirm = { confirmed = $0 }

        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 100, y: 100), in: overlay))
        overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 400, y: 300), in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 400, y: 300), in: overlay))

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        #expect(!bar.isHidden, "the quick bar should appear once a region is dragged")
        #expect(bar.frame.width > 0 && bar.frame.height > 0, "the quick bar must have a real size")
        #expect(overlay.bounds.contains(bar.frame), "the quick bar must be on screen")
        // Dragging must not also fire the plain-click confirm path.
        #expect(confirmed == nil)

        let copy = try #require(findButton("copy", in: bar))
        copy.performClick(nil)

        #expect(copied?.0 == CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(copied?.1.isEmpty == true)
        window.contentView = nil
    }

    @Test func rightClickCancelsTheCapture() {
        let (window, overlay) = makeOverlay()
        var cancelled = false
        overlay.onCancel = { cancelled = true }

        overlay.rightMouseDown(with: mouseEvent(.rightMouseDown, at: CGPoint(x: 200, y: 200), in: overlay))

        #expect(cancelled)
        window.contentView = nil
    }

    @Test func clickingASuggestedWindowCapturesItWithoutDragging() {
        let (window, overlay) = makeOverlay()
        var confirmed: CGRect?
        overlay.onConfirm = { confirmed = $0 }

        let primaryMaxY = WindowDetector.primaryMaxY
        overlay.detectedWindows = [
            DetectedWindow(
                id: 1,
                frame: CGRect(x: 0, y: 0, width: 1200, height: primaryMaxY),
                title: nil,
                appName: nil
            )
        ]
        let point = CGPoint(x: 300, y: 300)
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: point, in: overlay))
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay))

        #expect(confirmed != nil, "a plain click on the suggested window should capture it")
        window.contentView = nil
    }

    // MARK: - Interaction helpers

    private func makeOverlay() -> (NSWindow, CaptureOverlayView) {
        _ = NSApplication.shared
        // The view height tracks the primary display so the CG flip matches production.
        let frame = CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY)
        let overlay = CaptureOverlayView(screenFrame: frame, scale: 2)
        let window = NSWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = overlay
        overlay.layoutSubtreeIfNeeded()
        return (window, overlay)
    }

    /// Synthesises a mouse event at a point in the overlay's flipped view space.
    private func mouseEvent(
        _ type: NSEvent.EventType, at point: CGPoint, in view: NSView, clickCount: Int = 1
    ) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: view.convert(point, to: nil),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: 1
        )!
    }

    private func findButton(_ identifier: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.identifier?.rawValue == identifier {
            return button
        }
        for subview in view.subviews {
            if let found = findButton(identifier, in: subview) { return found }
        }
        return nil
    }
}
