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

    @Test func hoverSkipsWindowsNoLongerPresentInTheOnscreenList() {
        let candidates = [CGWindowID(10), 11, 12].map { id in
            DetectedWindow(
                id: id, frame: CGRect(x: Int(id) * 10, y: 0, width: 100, height: 100),
                title: nil, appName: nil, ownerPID: nil)
        }
        let ranked = WindowDetector.suggestions(candidates, zOrder: [99, 12, 11, 12])
        #expect(ranked.map(\.id) == [12, 11])
        #expect(WindowDetector.hitTest(ranked, at: CGPoint(x: 105, y: 20)) == nil)
        #expect(WindowDetector.hitTest(ranked, at: CGPoint(x: 125, y: 20))?.id == 12)
        #expect(WindowDetector.suggestions(candidates, zOrder: []).isEmpty)
    }

    @Test func frontToBackSortUsesZOrderAndKeepsUnknownWindowsLast() {
        let items = [10, 11, 12, 13] as [CGWindowID]
        let sorted = WindowDetector.sortedFrontToBack(items, id: { $0 }, zOrder: [12, 10])
        // 12 is frontmost, then 10, then the two not in the z-order keep their order.
        #expect(sorted == [12, 10, 11, 13])
    }

    @Test func hitTestPicksTheFrontmostWindowUnderThePoint() {
        let front = DetectedWindow(
            id: 1, frame: CGRect(x: 0, y: 0, width: 200, height: 200), title: nil, appName: nil,
            ownerPID: nil)
        let back = DetectedWindow(
            id: 2, frame: CGRect(x: 0, y: 0, width: 400, height: 400), title: nil, appName: nil,
            ownerPID: nil)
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

    @Test func clippedLocalRectKeepsHoverInsideTheOverlay() {
        let screenFrame = CGRect(x: -1440, y: 0, width: 1440, height: WindowDetector.primaryMaxY)
        let bounds = CGRect(origin: .zero, size: screenFrame.size)

        // The window starts at local x=1340 and extends 200 points off-screen.
        let clipped = WindowDetector.clippedLocalRect(
            cgRect: CGRect(x: -100, y: 100, width: 300, height: 400),
            screenFrame: screenFrame,
            bounds: bounds
        )
        #expect(clipped == CGRect(x: 1340, y: 100, width: 100, height: 400))

        // A window wholly outside this display is not selectable.
        #expect(
            WindowDetector.clippedLocalRect(
                cgRect: CGRect(x: 100, y: 100, width: 300, height: 400),
                screenFrame: screenFrame,
                bounds: bounds
            ) == nil)

        // A sliver below the minimum capture size is not selectable.
        #expect(
            WindowDetector.clippedLocalRect(
                cgRect: CGRect(x: -1, y: 100, width: 300, height: 400),
                screenFrame: screenFrame,
                bounds: bounds
            ) == nil)
    }

    @Test func regionLookupRetriesAfterThePointerHasNoAccessibleElement() {
        let window = DetectedWindow(
            id: 3,
            frame: CGRect(x: 100, y: 50, width: 600, height: 400),
            title: nil,
            appName: nil,
            ownerPID: 9
        )
        let provider = RegionProviderStub(result: .noElement)
        var lookup = WindowRegionLookup()

        #expect(
            lookup.region(
                at: CGPoint(x: 200, y: 200), in: window, forceWindow: false, provider: provider)
                == window.frame)
        let subregion = CGRect(x: 150, y: 100, width: 200, height: 150)
        provider.result = .region(subregion)
        #expect(
            lookup.region(
                at: CGPoint(x: 250, y: 250), in: window, forceWindow: false, provider: provider)
                == subregion,
            "a later pointer location in the same window must retry AX hit testing")
        #expect(provider.calls == 2)
    }

    /// AX answers are synchronous; a tiny mouse move must reuse the last one
    /// instead of round-tripping on every mouse-moved event.
    @Test func regionLookupReusesTheAnswerUntilThePointerMovesFarEnough() {
        let window = DetectedWindow(
            id: 6,
            frame: CGRect(x: 100, y: 50, width: 600, height: 400),
            title: nil,
            appName: nil,
            ownerPID: 9
        )
        let subregion = CGRect(x: 150, y: 100, width: 200, height: 150)
        let provider = RegionProviderStub(result: .region(subregion))
        var lookup = WindowRegionLookup()

        #expect(
            lookup.region(
                at: CGPoint(x: 200, y: 200), in: window, forceWindow: false, provider: provider)
                == subregion)
        #expect(
            lookup.region(
                at: CGPoint(x: 201, y: 201), in: window, forceWindow: false, provider: provider)
                == subregion)
        #expect(provider.calls == 1, "a move smaller than the threshold reuses the last answer")

        _ = lookup.region(
            at: CGPoint(x: 220, y: 200), in: window, forceWindow: false, provider: provider)
        #expect(provider.calls == 2)
    }

    @Test func unavailableRegionLookupCachesTheWholeWindowFallback() {
        let window = DetectedWindow(
            id: 5,
            frame: CGRect(x: 100, y: 50, width: 600, height: 400),
            title: nil,
            appName: nil,
            ownerPID: 9
        )
        let provider = RegionProviderStub(result: .unavailable)
        var lookup = WindowRegionLookup()

        #expect(
            lookup.region(at: .zero, in: window, forceWindow: false, provider: provider)
                == window.frame)
        provider.result = .region(CGRect(x: 150, y: 100, width: 200, height: 150))
        #expect(
            lookup.region(
                at: CGPoint(x: 200, y: 200), in: window, forceWindow: false, provider: provider)
                == window.frame)
        #expect(provider.calls == 1)
    }

    @Test func optionBypassesTheRegionLookup() {
        let window = DetectedWindow(
            id: 4,
            frame: CGRect(x: 100, y: 50, width: 600, height: 400),
            title: nil,
            appName: nil,
            ownerPID: 9
        )
        let provider = RegionProviderStub(
            result: .region(CGRect(x: 150, y: 100, width: 200, height: 150)))
        var lookup = WindowRegionLookup()

        #expect(
            lookup.region(at: .zero, in: window, forceWindow: true, provider: provider)
                == window.frame)
        #expect(provider.calls == 0)
    }

    @Test func axMissesAreRetriedButUnsupportedAndTimedOutLookupsAreUnavailable() {
        #expect(
            AccessibilityWindowRegionProvider.failureResult(for: .noValue) == .noElement)
        #expect(
            AccessibilityWindowRegionProvider.failureResult(for: .notImplemented) == .unavailable)
        #expect(
            AccessibilityWindowRegionProvider.failureResult(for: .apiDisabled) == .unavailable)
        #expect(
            AccessibilityWindowRegionProvider.failureResult(for: .cannotComplete) == .unavailable)
    }

    /// AX attributes arrive untyped; reinterpreting a CFString as AXValue or
    /// AXUIElement would crash, so the type must be checked first.
    @Test func axCastsRejectUnexpectedCFTypes() throws {
        var point = CGPoint(x: 1, y: 2)
        let value = try #require(AXValueCreate(.cgPoint, &point))
        #expect(AccessibilityWindowRegionProvider.asAXValue(value) != nil)
        #expect(AccessibilityWindowRegionProvider.asAXValue("text" as CFString) == nil)

        let element = AXUIElementCreateSystemWide()
        #expect(AccessibilityWindowRegionProvider.asAXElement(element) != nil)
        #expect(AccessibilityWindowRegionProvider.asAXElement("text" as CFString) == nil)
    }

    @Test func elementRegionIsClippedToItsWindowAndTinyOnesAreRejected() {
        let windowRect = CGRect(x: 100, y: 100, width: 400, height: 300)

        let pane = CGRect(x: 120, y: 140, width: 200, height: 150)
        #expect(AccessibilityWindowRegionProvider.clippedRegion(pane, in: windowRect) == pane)

        // A region hanging off the window edge is clipped instead of captured outside.
        let edge = CGRect(x: 400, y: 140, width: 200, height: 100)
        #expect(
            AccessibilityWindowRegionProvider.clippedRegion(edge, in: windowRect)
                == CGRect(x: 400, y: 140, width: 100, height: 100))

        // Glyph-sized elements climb to a parent rather than becoming a sliver.
        #expect(
            AccessibilityWindowRegionProvider.clippedRegion(
                CGRect(x: 150, y: 150, width: 10, height: 10), in: windowRect) == nil)

        // Mostly outside the window: another window of the same app owns it.
        #expect(
            AccessibilityWindowRegionProvider.clippedRegion(
                CGRect(x: 450, y: 100, width: 300, height: 300), in: windowRect) == nil)
    }

    // MARK: - Keyboard
    // MARK: - Keyboard

    @Test func keyMapMatchesEscapeReturnAndL() {
        #expect(CaptureOverlayKey.action(forKeyCode: 53, characters: nil) == .cancel)
        #expect(CaptureOverlayKey.action(forKeyCode: 36, characters: nil) == .confirm)
        #expect(CaptureOverlayKey.action(forKeyCode: 76, characters: nil) == .confirm)
        #expect(CaptureOverlayKey.action(forKeyCode: 37, characters: "l") == .scrollCapture)
        // Dvorak places L on another physical key; the character still wins.
        #expect(CaptureOverlayKey.action(forKeyCode: 35, characters: "l") == .scrollCapture)
        #expect(CaptureOverlayKey.action(forKeyCode: 37, characters: "n") == nil)
        #expect(CaptureOverlayKey.action(forKeyCode: 0, characters: "a") == nil)
        // A non-Latin input source cannot type "l"; the physical L key is the
        // fallback there, but only on that key.
        #expect(CaptureOverlayKey.action(forKeyCode: 37, characters: "д") == .scrollCapture)
        #expect(CaptureOverlayKey.action(forKeyCode: 37, characters: nil) == .scrollCapture)
        #expect(CaptureOverlayKey.action(forKeyCode: 35, characters: "д") == nil)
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

    @Test func quickBarSitsOnTheSelectionWhenTheBottomIsTooClose() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let selection = CGRect(x: 300, y: 700, width: 400, height: 90)
        let frame = CaptureQuickBarPlacement.frame(
            barSize: CGSize(width: 320, height: 40), selection: selection, bounds: bounds)
        // No room below: the bar overlays the selection's bottom edge instead of
        // flipping above; the user can drag it off the region.
        #expect(frame.minY >= selection.minY)
        #expect(frame.maxY <= selection.maxY)
        #expect(bounds.contains(frame))
    }

    @Test(arguments: [(CGFloat(280), CGFloat(288)), (280.5, 232.5)])
    func quickBarRespectsTheLastFittingRowAndInsetEdges(bottom: CGFloat, expectedY: CGFloat) {
        let bounds = CGRect(x: 12, y: 32, width: 600, height: 300)
        let selection = CGRect(x: 550, y: 100, width: 50, height: bottom - 100)
        let frame = CaptureQuickBarPlacement.frame(
            barSize: CGSize(width: 320, height: 40), selection: selection, bounds: bounds)
        #expect(frame == CGRect(x: 288, y: expectedY, width: 320, height: 40))
        let moved = CaptureQuickBarPlacement.moved(frame: frame, by: CGVector(dx: -600, dy: -300), in: bounds)
        #expect(moved == CGRect(x: 16, y: 36, width: 320, height: 40))
    }

    @Test(arguments: [CGFloat(0), 32])
    func displayCutoutInsetsOnlyAffectControls(_ top: CGFloat) throws {
        let (window, overlay) = makeOverlay(
            controlInsets: NSEdgeInsets(top: top, left: 12, bottom: 10, right: 18))
        defer { window.contentView = nil }
        var selected: CGRect?
        overlay.onQuickCopy = { rect, _ in selected = rect }
        drag(overlay, from: .zero, to: CGPoint(x: 100, y: 12))
        let bar = try #require(overlay.subviews.compactMap { $0 as? CaptureQuickBarView }.first)
        #expect(overlay.infoLabelFrame.minY >= top)
        #expect(overlay.infoLabelFrame.minX >= 12)
        #expect(bar.frame.minX >= 16 && bar.frame.minY >= top + 4)
        if top > 0 { #expect(!bar.frame.intersects(overlay.infoLabelFrame)) }
        bar.beginDrag(at: .zero)
        bar.updateDrag(to: CGPoint(x: -2000, y: -2000))
        #expect(bar.frame.minX == 16 && bar.frame.minY == top + 4)
        bar.updateDrag(to: CGPoint(x: 5000, y: 5000))
        #expect(bar.frame.maxX <= overlay.bounds.maxX - 22 && bar.frame.maxY <= overlay.bounds.maxY - 14)
        bar.endDrag()
        overlay.keyDown(with: keyEvent(36))
        #expect(selected == CGRect(x: 0, y: 0, width: 100, height: 12))
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func movingTheQuickBarStaysOnScreen() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let frame = CGRect(x: 100, y: 100, width: 320, height: 40)
        let moved = CaptureQuickBarPlacement.moved(
            frame: frame, by: CGVector(dx: 50, dy: 60), in: bounds)
        #expect(moved.origin == CGPoint(x: 150, y: 160))

        let clamped = CaptureQuickBarPlacement.moved(
            frame: frame, by: CGVector(dx: -5000, dy: 5000), in: bounds)
        #expect(clamped.minX >= bounds.minX)
        #expect(clamped.maxY <= bounds.maxY)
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

    /// An active drawing tool turns drags inside the selection into
    /// annotations, so the pointer must not promise a move.
    @Test func drawingToolKeepsTheCrosshairInsideTheSelection() {
        let selection = CGRect(x: 100, y: 100, width: 200, height: 100)
        let inside = CGPoint(x: 200, y: 150)
        #expect(
            CaptureOverlayView.pointerCursor(
                at: inside, selection: selection, hasDrawingTool: false) == .openHand)
        #expect(
            CaptureOverlayView.pointerCursor(
                at: inside, selection: selection, hasDrawingTool: true) == .crosshair)
        // Just outside the edge, the resize cursor still applies.
        let edge = CGPoint(x: 97, y: 150)
        #expect(
            CaptureOverlayView.pointerCursor(
                at: edge, selection: selection, hasDrawingTool: true)
                == .resizeLeftRight)
    }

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

    @Test(arguments: CaptureQuickBarModel.Tool.allCases)
    func onlyDrawingToolsCanChangeTheActiveTool(_ tool: CaptureQuickBarModel.Tool) {
        let drawing: [CaptureQuickBarModel.Tool: AnnotationTool] = [
            .rectangle: .rectangle, .arrow: .arrow, .text: .text,
            .pixelate: .pixelate, .redact: .redact, .highlighter: .highlighter,
        ]
        let model = CaptureQuickBarModel()
        #expect(tool.isDrawingTool == (drawing[tool] != nil))
        #expect(model.select(tool) == drawing[tool])
        if drawing[tool] != nil {
            #expect(model.activeTool == tool)
            #expect(model.select(tool) == nil)
            #expect(model.activeTool == nil)
        } else {
            #expect(model.activeTool == nil)
            model.select(.arrow)
            #expect(model.select(tool) == nil)
            #expect(model.activeTool == .arrow)
        }
    }

    @Test func overlayQuickBarStartsWithSavedStyle() {
        let view = CaptureOverlayView(
            screenFrame: CGRect(x: 0, y: 0, width: 1200, height: 900),
            scale: 2,
            style: StrokeStyle(color: .green, lineWidth: 7),
            regionProvider: RegionProviderStub(result: .noElement)
        )
        #expect(view.quickBarModel.style.color == .green)
        #expect(view.quickBarModel.style.lineWidth == 7)
    }

    @Test func quickBarBuildsTheObjectEachToolDraws() {
        let model = CaptureQuickBarModel()
        let start = CGPoint(x: 20, y: 30)
        let end = CGPoint(x: 60, y: 90)

        model.select(.rectangle)
        let rectangle = model.makeObject(from: start, to: end)
        #expect(rectangle is RectangleObject)
        #expect((rectangle as? RectangleObject)?.rect == CGRect(x: 20, y: 30, width: 40, height: 60))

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
        // Text is placed by the inline editor, not a drag.
        #expect(model.makeObject(from: .zero, to: CGPoint(x: 10, y: 10)) == nil)
    }

    // MARK: - Multi-display focus

    /// Each screen has its own overlay window; only the one under the pointer
    /// is key at first. Clicking or typing on another display must move key
    /// status there, or Return/Esc and inline text keep going to the first one.
    @Test func interactingWithAnOverlayMakesItsWindowKey() throws {
        let (firstHost, firstOverlay) = makeOverlay()
        let (secondHost, secondOverlay) = makeOverlay()
        let firstWindow = try #require(firstHost as? KeyRecordingWindow)
        let secondWindow = try #require(secondHost as? KeyRecordingWindow)

        // Click-drag on the second display: its window must take key status so
        // Return/Esc and inline typing reach this overlay, not the first one.
        secondOverlay.mouseDown(
            with: mouseEvent(.leftMouseDown, at: CGPoint(x: 100, y: 100), in: secondOverlay))
        secondOverlay.mouseDragged(
            with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 400, y: 300), in: secondOverlay))
        secondOverlay.mouseUp(
            with: mouseEvent(.leftMouseUp, at: CGPoint(x: 400, y: 300), in: secondOverlay))

        #expect(secondWindow.didMakeKey, "clicking a display must move key status there")
        #expect(secondWindow.firstResponder === secondOverlay)

        secondOverlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        #expect(secondWindow.firstResponder === secondOverlay.textEditorField)
        secondOverlay.cancelTextEditing()

        firstOverlay.mouseDown(
            with: mouseEvent(.leftMouseDown, at: CGPoint(x: 100, y: 100), in: firstOverlay))
        #expect(firstWindow.didMakeKey, "the other display must be able to take focus back")
        firstWindow.contentView = nil
        secondWindow.contentView = nil
    }

    // MARK: - Long-screenshot entry

    @Test(arguments: CaptureQuickBarModel.Tool.allCases.filter(\.isDrawingTool))
    func scrollingNeverDropsCompletedAnnotations(_ tool: CaptureQuickBarModel.Tool) {
        let (window, view) = makeOverlay()
        defer { window.contentView = nil }
        var calls = 0
        view.onScrollCapture = { _ in calls += 1 }
        drag(view)
        view.quickBarModel.select(tool)
        let start = CGPoint(x: 165, y: 170)
        if tool == .text {
            view.beginTextEditing(at: start)
            view.setTextEditingValue("保留")
            view.commitTextEditing()
        } else {
            drag(view, from: start, to: CGPoint(x: 285, y: 220))
        }
        view.keyDown(with: keyEvent(37))
        #expect(calls == 0 && view.annotations.count == 1)
        #expect(window.accessibilityTitle()?.contains("撤销全部标注后可长截图") == true)
        #expect(view.performKeyEquivalent(with: commandZ(shift: false)))
        view.keyDown(with: keyEvent(37))
        #expect(calls == 1 && view.annotations.isEmpty)
        #expect(window.accessibilityTitle()?.contains("L 长截图") == true)
        #expect(view.performKeyEquivalent(with: commandZ(shift: true)))
        view.keyDown(with: keyEvent(37))
        #expect(calls == 1 && view.annotations.count == 1)
    }

    @Test func movingSelectionBlocksScrollingUntilMouseUp() {
        let (window, view) = makeOverlay()
        defer { window.contentView = nil }
        var calls = 0
        view.onScrollCapture = { _ in calls += 1 }
        drag(view)
        let point = CGPoint(x: 150, y: 150)
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: view))
        view.keyDown(with: keyEvent(37))
        #expect(calls == 0)
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: view))
        view.keyDown(with: keyEvent(37))
        #expect(calls == 1)
    }

    @Test func lateSnapshotAlignsTheMosaicWithRealPixels() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 800, height: 300)
        let view = CaptureOverlayView(
            screenFrame: frame, scale: 2, regionProvider: RegionProviderStub(result: .noElement))
        let window = KeyRecordingWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        view.layoutSubtreeIfNeeded()
        drag(view, from: CGPoint(x: 30, y: 50), to: CGPoint(x: 490, y: 200))
        view.quickBarModel.select(.pixelate)
        drag(view, from: CGPoint(x: 286, y: 122), to: CGPoint(x: 462, y: 181))
        let mask = try #require(view.annotations.first as? PixelateObject)
        view.setFrozenSnapshot(makeVerticalStripedImage(width: 800, height: 330, stripe: 4))
        #expect(window.accessibilityTitle()?.contains("460 × 165") == true)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: frame))
        view.cacheDisplay(in: frame, to: bitmap)
        #expect(mask.redactionBuildCount == 1)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func infoHintMatchesOverlayPurpose() {
        let screenshot = CaptureOverlayView.infoText(
            pixelSize: "10 × 20", purpose: .screenshot)
        #expect(screenshot.contains("↵ 复制"))
        #expect(screenshot.contains("L 长截图"))
        #expect(screenshot.contains("Esc 取消"))

        let protected = CaptureOverlayView.infoText(pixelSize: "10 × 20", purpose: .screenshot, hasAnnotations: true)
        #expect(protected.contains("撤销全部标注后可长截图"))
        #expect(!protected.contains("L 长截图"))
        #expect(protected.contains("Esc 取消"))

        let scrolling = CaptureOverlayView.infoText(
            pixelSize: "10 × 20", purpose: .scrollCapture)
        #expect(scrolling.contains("开始长截图"))
        #expect(scrolling.contains("Esc 取消"))
        #expect(!scrolling.contains("复制"))
    }

    @Test(arguments: [true, false])
    func scrollingHintTracksSelectionIndependentOfSnapshotOrder(snapshotFirst: Bool) {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        overlay.purpose = .scrollCapture
        let snapshot = makeTopRedBottomBlueImage(
            width: Int(overlay.bounds.width), height: Int(overlay.bounds.height))
        if snapshotFirst { overlay.setFrozenSnapshot(snapshot) }
        #expect(window.accessibilityTitle()?.isEmpty != false)
        drag(overlay)
        #expect(window.accessibilityTitle()?.contains("↵ 或 L 开始长截图") == true)
        if !snapshotFirst { overlay.setFrozenSnapshot(snapshot) }
        #expect(window.accessibilityTitle() == "300 × 200 · ↵ 或 L 开始长截图 · Esc 取消")
        drag(overlay, from: CGPoint(x: 400, y: 300), to: CGPoint(x: 480, y: 360))
        #expect(window.accessibilityTitle() == "380 × 260 · ↵ 或 L 开始长截图 · Esc 取消")
        drag(overlay, from: .zero, to: .zero)
        #expect(window.accessibilityTitle()?.isEmpty != false)
        #expect(!overlay.isQuickBarVisible && !window.isVisible && !window.isKeyWindow)
    }

    /// The 长截图 menu/hotkey reuses the selection overlay; there Return and a
    /// double click must start stitching, not copy or open the annotation editor.
    @Test func scrollCapturePurposeTurnsConfirmAndDoubleClickIntoLongCapture() {
        let (window, overlay) = makeOverlay()
        overlay.purpose = .scrollCapture
        var scrolls = 0
        var copies = 0
        var edits = 0
        overlay.onScrollCapture = { _ in scrolls += 1 }
        overlay.onQuickCopy = { _, _ in copies += 1 }
        overlay.onEdit = { _, _ in edits += 1 }

        drag(overlay)

        #expect(!overlay.isQuickBarVisible, "a scrolling capture has no quick-annotation bar")

        overlay.keyDown(with: keyEvent(36))
        #expect(scrolls == 1)

        overlay.mouseDown(
            with: mouseEvent(
                .leftMouseDown, at: CGPoint(x: 200, y: 200), in: overlay, clickCount: 2))
        #expect(scrolls == 2)

        #expect(copies == 0)
        #expect(edits == 0)
        window.contentView = nil
    }

    // MARK: - Inline text

    @Test func textToolEditsInlineAndCommitsAtTheClickPoint() throws {
        let (window, overlay) = makeOverlay()
        drag(overlay)

        overlay.quickBarModel.select(.text)
        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        let field = try #require(overlay.textEditorField)
        #expect(overlay.isEditingText)
        // What the field shows must match the final render: same size and colour.
        #expect(field.font?.pointSize == 28)
        #expect(field.textColor == overlay.quickBarModel.style.color.nsColor)

        overlay.setTextEditingValue("  标注  ")
        overlay.commitTextEditing()

        #expect(!overlay.isEditingText)
        #expect(overlay.textEditorField == nil)
        let text = try #require(overlay.annotations.first as? TextObject)
        #expect(text.text == "标注")
        // The overlay is 2x; (200,150) in view space is (200,100) in pixels.
        #expect(text.origin == CGPoint(x: 200, y: 100))
        #expect(text.fontSize == 56)
        window.contentView = nil
    }

    @Test func inlineOverlayReflectsColorBeforeCommit() throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        drag(overlay)
        overlay.quickBarModel.select(.text)
        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        overlay.setTextEditingValue("文字")
        let field = try #require(overlay.textEditorField)
        let level = window.level
        overlay.quickBarModel.selectColor(.blue)
        #expect(field.textColor == AnnotationColor.blue.nsColor)
        #expect(field.insertionPointColor == AnnotationColor.blue.nsColor)
        #expect(field.font?.pointSize == 28)
        #expect(overlay.isEditingText && overlay.annotations.isEmpty)
        #expect(window.level == level)
        overlay.commitTextEditing()
        let text = try #require(overlay.annotations.first as? TextObject)
        #expect(text.style.color == .blue)
        #expect(text.fontSize == 56)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func inlineTextFieldIsClampedToTheSelection() throws {
        let (window, overlay) = makeOverlay()
        drag(overlay)

        overlay.quickBarModel.select(.text)
        overlay.beginTextEditing(at: CGPoint(x: 396, y: 296))
        let field = try #require(overlay.textEditorField)
        let selection = CGRect(x: 100, y: 100, width: 300, height: 200)
        #expect(selection.contains(field.frame))

        overlay.setTextEditingValue("标注")
        overlay.commitTextEditing()
        let text = try #require(overlay.annotations.first as? TextObject)
        // The committed text starts where the clamped field was shown, not at
        // the raw click point outside the selection.
        #expect(
            text.origin
                == CGPoint(
                    x: (field.frame.minX - selection.minX) * 2, y: (field.frame.minY - selection.minY) * 2))
        #expect(field.textContainerOrigin == CGPoint(x: 2, y: 2))
        #expect(CGRect(origin: .zero, size: overlay.annotationSize(for: selection)).contains(text.pathBounds))
        window.contentView = nil
    }

    /// Finishing a label outside the selection must not clear the quick-bar
    /// annotations with the same click.
    @Test func clickOutsideWhileEditingTextKeepsTheCommittedAnnotation() throws {
        let (window, overlay) = makeOverlay()
        drag(overlay)

        overlay.quickBarModel.select(.text)
        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        overlay.setTextEditingValue("标注")

        // The click that finishes the label is consumed; it must not start a
        // new selection or clear the annotations that were already drawn.
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 50, y: 50), in: overlay))

        #expect(!overlay.isEditingText)
        #expect(overlay.annotations.count == 1)
        let text = try #require(overlay.annotations.first as? TextObject)
        #expect(text.text == "标注")
        window.contentView = nil
    }

    /// Clicking inside the selection to finish text must not open a second,
    /// empty inline editor on the same click.
    @Test func clickInsideWhileEditingTextDoesNotOpenAnotherEditor() {
        let (window, overlay) = makeOverlay()
        drag(overlay)

        overlay.quickBarModel.select(.text)
        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        overlay.setTextEditingValue("标注")

        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 250, y: 200), in: overlay))

        #expect(!overlay.isEditingText)
        #expect(overlay.textEditorField == nil)
        #expect(overlay.annotations.count == 1)
        window.contentView = nil
    }

    @Test func escapeCancelsInlineTextWithoutAddingAnAnnotation() {
        let (window, overlay) = makeOverlay()
        drag(overlay)

        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        overlay.setTextEditingValue("discard")
        overlay.cancelTextEditing()

        #expect(!overlay.isEditingText)
        #expect(overlay.annotations.isEmpty)
        window.contentView = nil
    }

    @Test func emptyInlineTextIsDiscarded() {
        let (window, overlay) = makeOverlay()
        drag(overlay)

        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        overlay.setTextEditingValue("   ")
        overlay.commitTextEditing()

        #expect(overlay.annotations.isEmpty)
        window.contentView = nil
    }

    /// The overlay normally sits at .screenSaver; while typing, that level hides
    /// the IME candidate window, so it must drop below it and restore afterwards.
    @Test func inlineTextEditingTemporarilyLowersTheOverlayLevel() {
        let (window, overlay) = makeOverlay()
        window.level = .screenSaver
        drag(overlay)

        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        #expect(window.level == .statusBar)
        overlay.setTextEditingValue("标注")
        overlay.commitTextEditing()
        #expect(window.level == .screenSaver)

        // The cancel path must restore the level too.
        overlay.beginTextEditing(at: CGPoint(x: 200, y: 150))
        #expect(window.level == .statusBar)
        overlay.cancelTextEditing()
        #expect(window.level == .screenSaver)
        window.contentView = nil
    }

    // MARK: - Quick bar view

    @Test func quickBarHasItsFittingSizeBeforeItJoinsTheOverlay() {
        _ = NSApplication.shared
        let bar = CaptureQuickBarView(model: CaptureQuickBarModel())
        let initial = bar.frame.size
        #expect(initial.width > 200)
        #expect(initial.height > 20)
        #expect(initial == bar.fittingSize)
    }

    @Test(arguments: ["extractText", "replyWithText"])
    func extractingTextCommitsInlineLabelsAndLocksTheSelectionUntilCancellation(_ command: String) throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        drag(overlay)
        overlay.beginTextEditing(at: CGPoint(x: 120, y: 140))
        overlay.setTextEditingValue("取字")
        var inputs: [String] = []
        var cancelled = 0
        overlay.onCancel = { cancelled += 1 }
        overlay.onQuickCopy = { _, _ in Issue.record("Return must not export a pending OCR selection") }
        overlay.onExtractText = { [weak overlay] rect, objects, action in
            #expect(action == (command == "extractText" ? .copy : .reply))
            #expect(rect == CGRect(x: 100, y: 100, width: 300, height: 200))
            inputs = objects.compactMap { ($0 as? TextObject)?.text }
            overlay?.showExtractionProgress()
        }
        TestSupport.click(try #require(findButton(command, in: overlay)))
        #expect(!overlay.isEditingText && !overlay.isQuickBarVisible)
        #expect(inputs == ["取字"])
        #expect(window.accessibilityTitle() == "正在提取文字 · Esc 取消")
        overlay.setFrozenSnapshot(makeTopRedBottomBlueImage(width: 1200, height: 800))
        #expect(window.accessibilityTitle() == "正在提取文字 · Esc 取消")
        overlay.keyDown(with: keyEvent(36))
        drag(overlay)
        #expect(!overlay.isQuickBarVisible)
        overlay.keyDown(with: keyEvent(53))
        #expect(cancelled == 1)
    }

    @Test func textExtractionButtonIsVisibleAtBothBarWidths() throws {
        _ = NSApplication.shared
        for width: CGFloat in [704, 960] {
            let frame = NSRect(x: 0, y: 0, width: width, height: 90)
            let window = KeyRecordingWindow(
                contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSView(frame: frame)
            window.contentView = host
            defer { window.contentView = nil }
            let bar = CaptureQuickBarView(model: CaptureQuickBarModel())
            host.addSubview(bar)
            bar.layoutSubtreeIfNeeded()
            let size = bar.fittingSize
            bar.frame = CGRect(x: floor((width - size.width) / 2), y: 20, width: size.width, height: size.height)
            try recordOverlay(host, name: "Bar\(Int(width))")
            #expect(size.width <= width - 8)
            let button = findButton("extractText", in: bar)
            #expect(button?.toolTip == "提取文字并复制")
            #expect(button?.image != nil)
            let reply = findButton("replyWithText", in: bar)
            #expect(reply?.toolTip == "取字并回复")
            #expect(reply?.image != nil && reply !== button)
            let stack = try #require(bar.subviews.first { $0 is NSStackView } as? NSStackView)
            for item in stack.arrangedSubviews.compactMap({ $0 as? NSButton }) {
                #expect(
                    !item.isHidden && !item.frame.isEmpty && host.bounds.contains(item.convert(item.bounds, to: host)))
            }
            #expect(!window.isVisible && !window.isKeyWindow)
        }
    }

    @Test func quickBarRendersOffscreenAndFitsItsButtons() throws {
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

        let rep = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
        bar.cacheDisplay(in: bar.bounds, to: rep)
        #expect(rep.pixelsWide > 0)
        #expect(rep.pixelsHigh > 0)
        window.contentView = nil
    }

    /// The active tool must be visible on the bar: setting the model is not
    /// enough if the button type ignores `state` when drawing.
    @Test func quickBarToolButtonRendersItsSelectedState() throws {
        _ = NSApplication.shared
        let model = CaptureQuickBarModel()
        let bar = CaptureQuickBarView(model: model)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = bar
        bar.layoutSubtreeIfNeeded()
        bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
        bar.layoutSubtreeIfNeeded()

        func renderedPNG() throws -> Data {
            let rep = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
            bar.cacheDisplay(in: bar.bounds, to: rep)
            return try #require(rep.representation(using: .png, properties: [:]))
        }

        let unselected = try renderedPNG()
        model.select(.rectangle)
        bar.refresh()
        let selected = try renderedPNG()
        #expect(unselected != selected, "the selected tool needs a visible state")
        window.contentView = nil
    }

    /// The visual selection is invisible to VoiceOver (icon tint and a layer
    /// border), so the bar must also publish it as an accessibility value.
    @Test func quickBarExposesSelectionThroughAccessibility() throws {
        _ = NSApplication.shared
        let model = CaptureQuickBarModel()
        let bar = CaptureQuickBarView(model: model)
        bar.layoutSubtreeIfNeeded()
        let buttons = bar.subviews
            .flatMap { ($0 as? NSStackView)?.arrangedSubviews ?? $0.subviews }
            .compactMap { $0 as? NSButton }
        func button(_ identifier: String) throws -> NSButton {
            try #require(buttons.first { $0.identifier?.rawValue == identifier })
        }

        let rectangle = try button("rectangle")
        #expect(rectangle.accessibilityValue() as? String == nil)
        model.select(.rectangle)
        bar.refresh()
        #expect(rectangle.accessibilityValue() as? String == "已选择")

        let blue = try button("color:blue")
        #expect(blue.toolTip == "蓝色")
        #expect(blue.accessibilityLabel() == "蓝色")
        #expect(blue.accessibilityValue() as? String == nil)
        for color in AnnotationColor.allCases {
            model.style.color = color
            bar.refresh()
            let chosen = try button("color:\(color.rawValue)")
            #expect(chosen.accessibilityValue() as? String == "已选择")
            #expect(chosen.image != nil, "The selected swatch needs a mark independent of tint")
            let marked = buttons.filter { $0.identifier?.rawValue.hasPrefix("color:") == true && $0.image != nil }
            #expect(marked == [chosen])
        }
        #expect(try button("color:red").accessibilityValue() as? String == nil)

        let thick = try button("lineWidth:6")
        #expect(thick.accessibilityValue() as? String == nil)
        model.style.lineWidth = 6
        bar.refresh()
        #expect(thick.accessibilityValue() as? String == "已选择")
        #expect(try button("lineWidth:3").accessibilityValue() as? String == nil)
    }

    /// Dragging refreshes the bar on every mouse-move frame; the baked symbol
    /// images must be reused instead of rebuilt each time.
    @Test func quickBarCachesBakedToolIcons() {
        _ = NSApplication.shared
        let model = CaptureQuickBarModel()
        let bar = CaptureQuickBarView(model: model)
        let baseline = bar.cachedIconCount
        for _ in 0..<10 {
            bar.refresh()
        }
        #expect(bar.cachedIconCount == baseline)

        for tool in CaptureQuickBarModel.Tool.allCases {
            model.select(tool)
            bar.refresh()
        }
        for preset in CaptureQuickBarModel.lineWidthPresets {
            model.selectLineWidth(preset.width)
            bar.refresh()
        }
        #expect(
            bar.cachedIconCount
                <= (CaptureQuickBarModel.Tool.allCases.count
                    + CaptureQuickBarModel.lineWidthPresets.count) * 2)
    }

    // MARK: - Overlay interaction

    @Test func quickBarWidthButtonChangesStyleDrawnObjectsAndPersists() throws {
        let (window, overlay) = makeOverlay()
        var saved: StrokeStyle?
        overlay.onStyleChanged = { saved = $0 }
        drag(overlay)

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let thick = try #require(findButton("lineWidth:6", in: bar))
        TestSupport.click(thick)
        #expect(overlay.quickBarModel.style.lineWidth == 6)
        #expect(saved?.lineWidth == 6)
        #expect(thick.accessibilityValue() as? String == "已选择")

        TestSupport.click(try #require(findButton("rectangle", in: bar)))
        drag(overlay, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 250))

        let rectangle = try #require(overlay.annotations.first as? RectangleObject)
        #expect(rectangle.style.lineWidth == 6)
        window.contentView = nil
    }

    @Test(arguments: [CaptureQuickBarModel.Tool.pixelate, .highlighter, .text, .arrow, .rectangle])
    func inactiveQuickBarPresetsCannotOverwriteTheNextShape(tool: CaptureQuickBarModel.Tool) throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        var changes = [StrokeStyle]()
        overlay.onStyleChanged = { changes.append($0) }
        drag(overlay)
        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let swatch = try #require(findButton("color:blue", in: bar))
        let width = try #require(findButton("lineWidth:6", in: bar))
        let toggle = try #require(findButton(tool.rawValue, in: bar))
        TestSupport.click(toggle)
        let allowsColor = tool == .text || tool == .arrow || tool == .rectangle
        let allowsWidth = tool == .arrow || tool == .rectangle
        #expect(swatch.isEnabled == allowsColor)
        #expect(width.isEnabled == allowsWidth)
        // A stale action can arrive after a switch, even when the button is disabled.
        let model = overlay.quickBarModel
        model.selectColor(.blue)
        model.selectLineWidth(6)
        #expect(changes.count == (allowsWidth ? 2 : allowsColor ? 1 : 0))
        TestSupport.click(toggle)
        #expect(swatch.isEnabled && width.isEnabled)
        TestSupport.click(try #require(findButton("rectangle", in: bar)))
        drag(overlay, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 250))
        let rectangle = try #require(overlay.annotations.first as? RectangleObject)
        #expect(rectangle.style.color == (allowsColor ? .blue : .red))
        #expect(rectangle.style.lineWidth == (allowsWidth ? 6 : 3))
        #expect(!window.isVisible && !window.isKeyWindow)
    }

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
        overlay.onEdit = { rect, _ in confirmed = rect }

        drag(overlay)

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        #expect(!bar.isHidden, "the quick bar should appear once a region is dragged")
        #expect(bar.frame.width > 0 && bar.frame.height > 0, "the quick bar must have a real size")
        #expect(overlay.bounds.contains(bar.frame), "the quick bar must be on screen")
        // Dragging must not also fire the plain-click confirm path.
        #expect(confirmed == nil)

        let copy = try #require(findButton("copy", in: bar))
        TestSupport.click(copy)

        #expect(copied?.0 == CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(copied?.1.isEmpty == true)
        window.contentView = nil
    }

    @Test func selectionGripsAreDrawnAtAllEightResizeTargets() throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        window.colorSpace = .sRGB
        drag(overlay)
        let rect = CGRect(x: 100, y: 100, width: 300, height: 200)
        let bitmap = try #require(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
        overlay.cacheDisplay(in: overlay.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / overlay.bounds.width
        let handles = AnnotationResizeHandle.allCases
        #expect(handles.count == 8)
        for handle in handles {
            let center = handle.point(in: rect)
            let hit = CaptureSelectionGeometry.hitTarget(at: center, selectionRect: rect, hitSlop: 3)
            #expect(hit == .resize(handle.selectionHandle))
            // Sample outside the white inner rim, where only a grip can be white.
            let x = center.x + (center.x - rect.midX) / rect.width * 3
            let y = center.y + (center.y - rect.midY) / rect.height * 3
            let color = try #require(bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
            #expect(min(color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent) > 0.9)
        }
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    /// The overlay preview must draw the frozen display snapshot upright and
    /// undimmed inside the selection instead of the live desktop.
    @Test func frozenSnapshotRendersUprightAndUndimmedInsideTheSelection() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 100, height: 100)
        let overlay = CaptureOverlayView(screenFrame: frame, scale: 1)
        let window = KeyRecordingWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        // Match the synthetic primaries instead of converting through the host display profile.
        window.colorSpace = .sRGB
        window.contentView = overlay
        overlay.layoutSubtreeIfNeeded()
        overlay.setFrozenSnapshot(makeTopRedBottomBlueImage(width: 100, height: 100))
        #expect(overlay.frozenSnapshot?.width == 100)
        overlay.purpose = .scrollCapture

        drag(overlay, from: CGPoint(x: 10, y: 30), to: CGPoint(x: 90, y: 90))

        let rep = try #require(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
        overlay.cacheDisplay(in: overlay.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / overlay.bounds.width
        let top = try #require(
            rep.colorAt(x: Int(30 * scale), y: Int(40 * scale))?.usingColorSpace(.deviceRGB))
        let bottom = try #require(
            rep.colorAt(x: Int(30 * scale), y: Int(75 * scale))?.usingColorSpace(.deviceRGB))
        #expect(top.redComponent > 0.8 && top.blueComponent < 0.2, "top must stay red, not flipped")
        #expect(bottom.blueComponent > 0.8 && bottom.redComponent < 0.2, "bottom must stay blue")
        window.contentView = nil
    }

    /// The overlay preview must pixelate the frozen snapshot itself, matching
    /// the exported crop, instead of drawing the placeholder grid.
    @Test func pixelatePreviewRedactsFrozenSnapshotAndCachesTheCrop() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 900, height: 300)
        let overlay = CaptureOverlayView(screenFrame: frame, scale: 1)
        let window = KeyRecordingWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = overlay
        overlay.layoutSubtreeIfNeeded()
        overlay.setFrozenSnapshot(makeVerticalStripedImage(width: 900, height: 300, stripe: 4))

        drag(overlay, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 350, y: 190))

        let bar = try #require(
            overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let tool = try #require(findButton("pixelate", in: bar))
        TestSupport.click(tool)
        drag(overlay, from: CGPoint(x: 150, y: 80), to: CGPoint(x: 250, y: 160))
        let pixelate = try #require(overlay.annotations.first as? PixelateObject)

        func render() throws -> NSBitmapImageRep {
            let rep = try #require(overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds))
            overlay.cacheDisplay(in: overlay.bounds, to: rep)
            return rep
        }
        func color(_ rep: NSBitmapImageRep, atX x: Int, y: Int) throws -> NSColor {
            let scale = CGFloat(rep.pixelsWide) / overlay.bounds.width
            return try #require(
                rep.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))?
                    .usingColorSpace(.deviceRGB))
        }

        let rep = try render()
        let buildsAfterFirstRender = pixelate.redactionBuildCount
        #expect(buildsAfterFirstRender > 0)
        // Both points sit in one 12 px mosaic block but in different 4 px
        // source stripes: real pixelation makes them equal, the grid does not.
        let first = try color(rep, atX: 163, y: 125)
        let second = try color(rep, atX: 167, y: 125)
        #expect(abs(first.redComponent - second.redComponent) < 0.03)
        #expect(abs(first.greenComponent - second.greenComponent) < 0.03)
        #expect(abs(first.blueComponent - second.blueComponent) < 0.03)

        _ = try render()
        #expect(
            pixelate.redactionBuildCount == buildsAfterFirstRender,
            "a redraw should reuse the cached selection crop")
        window.contentView = nil
    }

    @Test func doubleClickWithoutAnnotationsUsesTheSameEditorRequest() throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        var edited: (CGRect, [any AnnotationObject])?
        overlay.onEdit = { edited = ($0, $1) }
        drag(overlay)
        overlay.mouseDown(
            with: mouseEvent(.leftMouseDown, at: CGPoint(x: 200, y: 200), in: overlay, clickCount: 2))
        let request = try #require(edited)
        #expect(request.0 == CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(request.1.isEmpty)
    }

    @Test func doubleClickKeepsQuickBarAnnotations() throws {
        let (window, overlay) = makeOverlay()
        var edited: (CGRect, [any AnnotationObject])?
        overlay.onEdit = { edited = ($0, $1) }

        drag(overlay)

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let rectangle = try #require(findButton("rectangle", in: bar))
        TestSupport.click(rectangle)
        drag(overlay, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 250))

        overlay.mouseDown(
            with: mouseEvent(.leftMouseDown, at: CGPoint(x: 200, y: 200), in: overlay, clickCount: 2))

        #expect(edited?.0 == CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(edited?.1.count == 1)
        window.contentView = nil
    }

    @Test func arrowKeysLeaveReservedCombinationsAndOtherKeysAlone() {
        for modifier in [NSEvent.ModifierFlags.control, .option, .command] {
            #expect(ScreenshotKey.nudge(forKeyCode: 123, modifiers: modifier) == nil)
            #expect(ScreenshotKey.nudge(forKeyCode: 124, modifiers: [modifier, .shift]) == nil)
        }
        #expect(ScreenshotKey.nudge(forKeyCode: 36, modifiers: []) == nil)
    }

    @Test(arguments: [UInt16(123), 124, 125, 126])
    func arrowKeysMoveTheSelectionAndDrawingInTheSameDirection(code: UInt16) {
        let axes: [CGVector] = [.init(dx: -1, dy: 0), .init(dx: 1, dy: 0), .init(dx: 0, dy: 1), .init(dx: 0, dy: -1)]
        let axis = axes[Int(code) - 123]
        let rect = CGRect(x: 80, y: 90, width: 240, height: 160)
        for step in [CGFloat(1), 10] {
            let (window, view) = makeOverlay()
            defer { window.contentView = nil }
            drag(view, from: rect.origin, to: CGPoint(x: rect.maxX, y: rect.maxY))
            let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage(width: 400, height: 300))
            let box = RectangleObject(rect: rect)
            canvas.document.addObject(box)
            var copied: CGRect?
            view.onQuickCopy = { area, _ in copied = area }
            let modifiers: NSEvent.ModifierFlags =
                step == 1 ? [.function, .numericPad] : [.function, .numericPad, .shift]
            let arrow = TestSupport.keyEvent(code, modifiers: modifiers, window: window)
            view.keyDown(with: arrow)
            canvas.keyDown(with: arrow)
            view.keyDown(with: keyEvent(36))
            let expected = rect.offsetBy(dx: axis.dx * step, dy: axis.dy * step)
            #expect(copied == expected)
            #expect(box.rect == expected)
        }
    }

    @Test func arrowNudgesMoveOnlyTheReadySelectionAndKeepTheMosaicAnchored() throws {
        _ = NSApplication.shared
        let frame = CGRect(x: 0, y: 0, width: 820, height: 410)
        let window = KeyRecordingWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let overlay = CaptureOverlayView(
            screenFrame: frame, scale: 2, regionProvider: RegionProviderStub(result: .noElement))
        window.contentView = overlay
        defer { window.contentView = nil }
        overlay.setFrozenSnapshot(TestSupport.makeRowIndexedImage(width: 1640, height: 820))
        drag(overlay, from: CGPoint(x: 240, y: 100), to: CGPoint(x: 540, y: 300))
        overlay.quickBarModel.select(.pixelate)
        drag(overlay, from: CGPoint(x: 300, y: 140), to: CGPoint(x: 380, y: 240))
        let mask = try #require(overlay.annotations.first as? PixelateObject)
        let originalMask = mask.rect
        func arrow(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = []) {
            let characters: [UInt16: String] = [123: "\u{f702}", 124: "\u{f703}", 125: "\u{f701}", 126: "\u{f700}"]
            overlay.keyDown(
                with: TestSupport.keyEvent(code, characters: characters[code], modifiers: modifiers, window: window))
        }
        arrow(123)
        #expect(mask.rect == originalMask)
        overlay.quickBarModel.select(.pixelate)
        for flags in [NSEvent.ModifierFlags.option, .command, .control] { arrow(124, flags) }
        #expect(mask.rect == originalMask)
        let bar = try #require(findView("captureQuickBar", in: overlay))
        let oldBar = bar.frame
        arrow(124, [.shift, .numericPad, .function])
        arrow(125)
        #expect(mask.rect == originalMask.offsetBy(dx: -20, dy: -2))
        #expect(bar.frame == oldBar.offsetBy(dx: 10, dy: 1))
        try recordOverlay(overlay, name: "Nudge")
        arrow(123)
        arrow(126, .shift)
        var copied: CGRect?
        overlay.onQuickCopy = { rect, _ in copied = rect }
        arrow(36)
        #expect(copied == CGRect(x: 249, y: 91, width: 300, height: 200))
        #expect(mask.rect == originalMask.offsetBy(dx: -18, dy: 18))
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func edgeAndDragNudgesDoNotInvalidateRedo() throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        drag(overlay, from: .zero, to: CGPoint(x: 400, y: 300))
        overlay.quickBarModel.select(.rectangle)
        drag(overlay, from: CGPoint(x: 80, y: 80), to: CGPoint(x: 220, y: 140))
        overlay.quickBarModel.select(.rectangle)
        TestSupport.click(try #require(findButton("undo", in: overlay)))
        let redo = try #require(findButton("redo", in: overlay))
        overlay.keyDown(with: keyEvent(123))
        overlay.keyDown(with: keyEvent(126))
        #expect(redo.isEnabled)
        let point = CGPoint(x: 200, y: 150)
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay))
        overlay.keyDown(with: keyEvent(124))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay))
        #expect(redo.isEnabled)
        overlay.keyDown(with: keyEvent(124))
        #expect(!redo.isEnabled)
    }

    @Test func arrowNudgeChangesTheConfirmedScrollingRegion() {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        overlay.purpose = .scrollCapture
        var rect: CGRect?
        overlay.onScrollCapture = { rect = $0 }
        drag(overlay)
        overlay.keyDown(with: keyEvent(125))
        overlay.keyDown(with: keyEvent(36))
        #expect(rect == CGRect(x: 100, y: 101, width: 300, height: 200))
    }

    @Test(arguments: [true, false]) func clickPreservesRedoUntilGeometryChanges(resize: Bool) throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        func gesture(_ start: CGPoint, to end: CGPoint? = nil) {
            overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: overlay))
            if let end { overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: overlay)) }
            overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: end ?? start, in: overlay))
        }
        gesture(CGPoint(x: 100, y: 100), to: CGPoint(x: 400, y: 300))
        overlay.quickBarModel.select(.rectangle)
        gesture(CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 250))
        overlay.quickBarModel.select(.rectangle)
        let undo = try #require(findButton("undo", in: overlay))
        let redo = try #require(findButton("redo", in: overlay))
        TestSupport.click(undo)
        let start = resize ? CGPoint(x: 400, y: 300) : CGPoint(x: 200, y: 200)
        gesture(start)
        gesture(start, to: start)
        #expect(redo.isEnabled)
        TestSupport.click(redo)
        #expect(overlay.annotations.count == 1)
        TestSupport.click(undo)
        #expect(redo.isEnabled)
        gesture(start, to: CGPoint(x: start.x + 20, y: start.y))
        #expect(!redo.isEnabled)
        #expect(overlay.annotations.isEmpty)
    }

    /// Undo/redo must work from the bar buttons and from ⌘Z / ⇧⌘Z, and a new
    /// stroke after an undo must discard the redo history.
    @Test func quickBarUndoesAndRedoesAnnotations() throws {
        let (window, overlay) = makeOverlay()
        drag(overlay)

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let undo = try #require(findButton("undo", in: bar))
        let redo = try #require(findButton("redo", in: bar))
        #expect(!undo.isEnabled)
        #expect(!redo.isEnabled)

        overlay.quickBarModel.select(.rectangle)
        for (start, end) in [
            (CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 250)),
            (CGPoint(x: 260, y: 200), CGPoint(x: 320, y: 280)),
        ] {
            drag(overlay, from: start, to: end)
        }
        #expect(overlay.annotations.count == 2)
        #expect(undo.isEnabled)
        #expect(!redo.isEnabled)

        TestSupport.click(undo)
        #expect(overlay.annotations.count == 1)
        #expect(redo.isEnabled)
        TestSupport.click(redo)
        #expect(overlay.annotations.count == 2)
        #expect(!redo.isEnabled)

        // The shortcuts take the same path without the bar.
        #expect(overlay.performKeyEquivalent(with: commandZ(shift: false)))
        #expect(overlay.annotations.count == 1)
        #expect(overlay.performKeyEquivalent(with: commandZ(shift: true)))
        #expect(overlay.annotations.count == 2)

        // A fresh stroke invalidates the redo stack.
        #expect(overlay.performKeyEquivalent(with: commandZ(shift: false)))
        #expect(redo.isEnabled)
        drag(overlay, from: CGPoint(x: 280, y: 150), to: CGPoint(x: 330, y: 200))
        #expect(overlay.annotations.count == 2)
        #expect(!redo.isEnabled)
        window.contentView = nil
    }

    /// The selection origin is the annotation coordinate origin, so moving the
    /// selection must shift annotations the other way or a mosaic slides off
    /// the sensitive pixels it was covering.
    @Test func movingTheSelectionKeepsAnnotationsOverTheSameContent() throws {
        let (window, overlay) = makeOverlay()
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onQuickCopy = { copied = ($0, $1) }

        drag(overlay)

        overlay.quickBarModel.select(.rectangle)
        drag(overlay, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 250))
        overlay.quickBarModel.select(.rectangle)  // Toggle the drawing tool off.
        let rectangle = try #require(overlay.annotations.first as? RectangleObject)
        // 2x scale: (150,150) view point is (100,100) pixels into the capture.
        #expect(rectangle.rect == CGRect(x: 100, y: 100, width: 200, height: 200))

        drag(overlay, from: CGPoint(x: 250, y: 200), to: CGPoint(x: 300, y: 250))

        // The selection moved 50 points (100 pixels) right and down; the
        // annotation moved the opposite way to stay on the same screen content.
        #expect(rectangle.rect == CGRect(x: 0, y: 0, width: 200, height: 200))
        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        TestSupport.click(try #require(findButton("copy", in: bar)))
        #expect(copied?.0 == CGRect(x: 150, y: 150, width: 300, height: 200))
        #expect((copied?.1.first as? RectangleObject)?.rect == CGRect(x: 0, y: 0, width: 200, height: 200))
        window.contentView = nil
    }

    @Test func resizingFromTheTopLeftKeepsAnnotationsOverTheSameContent() throws {
        let (window, overlay) = makeOverlay()
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onQuickCopy = { copied = ($0, $1) }

        drag(overlay)

        overlay.quickBarModel.select(.rectangle)
        drag(overlay, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 250))
        overlay.quickBarModel.select(.rectangle)  // Toggle the drawing tool off.
        let rectangle = try #require(overlay.annotations.first as? RectangleObject)

        // Drag the visual top-left corner outward by 10 points.
        drag(overlay, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 90, y: 90))

        // The origin moved 10 points (20 pixels) up-left, so the annotation
        // moved 20 pixels down-right to keep its screen position.
        #expect(rectangle.rect == CGRect(x: 120, y: 120, width: 200, height: 200))
        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        TestSupport.click(try #require(findButton("copy", in: bar)))
        #expect(copied?.0 == CGRect(x: 90, y: 90, width: 310, height: 210))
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

    @Test func clickingASuggestedWindowSelectsItAndShowsTheQuickBar() async throws {
        let (window, overlay) = makeOverlay()
        var confirmed: CGRect?
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onEdit = { rect, _ in confirmed = rect }
        overlay.onQuickCopy = { copied = ($0, $1) }

        let primaryMaxY = WindowDetector.primaryMaxY
        overlay.detectedWindows = [
            DetectedWindow(
                id: 1,
                frame: CGRect(x: 0, y: 0, width: 1200, height: primaryMaxY),
                title: nil,
                appName: nil,
                ownerPID: nil
            )
        ]
        let point = CGPoint(x: 300, y: 300)
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: point, in: overlay))
        await overlay.waitForHoverLookup()
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay))

        // A click keeps the suggested window selected and reveals the quick
        // bar; the annotation editor only opens from an explicit action.
        #expect(confirmed == nil, "a click on a suggested window must not open the editor")
        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        #expect(!bar.isHidden, "the quick bar should appear for the suggested window")

        let copy = try #require(findButton("copy", in: bar))
        TestSupport.click(copy)
        #expect(copied?.0 == overlay.bounds, "copy should hand back the suggested window rect")
        window.contentView = nil
    }

    @Test func suggestedWindowSurvivesSmallPointerJitter() async throws {
        let (window, overlay) = makeOverlay()
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onQuickCopy = { copied = ($0, $1) }

        overlay.detectedWindows = [
            DetectedWindow(
                id: 1,
                frame: CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY),
                title: nil,
                appName: nil,
                ownerPID: nil
            )
        ]
        let start = CGPoint(x: 300, y: 300)
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: start, in: overlay))
        await overlay.waitForHoverLookup()
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: overlay))
        // A 1-2 pt hand tremor must not replace the suggested window with a
        // tiny free selection.
        overlay.mouseDragged(
            with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 302, y: 301), in: overlay))
        overlay.mouseUp(
            with: mouseEvent(.leftMouseUp, at: CGPoint(x: 302, y: 301), in: overlay))

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        #expect(!bar.isHidden, "pointer jitter must keep the suggested window selected")
        let copy = try #require(findButton("copy", in: bar))
        TestSupport.click(copy)
        #expect(copied?.0 == overlay.bounds)
        window.contentView = nil
    }

    /// A stray click leaves a 1-2 pt selection if not discarded; that phantom
    /// selection suppresses the window suggestion and the user must click
    /// twice to get it back.
    @Test func tinyDragKeepsTheWindowSuggestion() async throws {
        let screenFrame = CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY)
        let subregion = CGRect(x: 100, y: 100, width: 300, height: 220)
        let provider = RegionProviderStub(result: .region(subregion))
        let (window, overlay) = makeOverlay(regionProvider: provider)
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onQuickCopy = { copied = ($0, $1) }

        // No windows known yet, so this press starts a free selection.
        let point = CGPoint(x: 300, y: 300)
        drag(overlay, from: point, to: CGPoint(x: 302, y: 301))

        overlay.detectedWindows = [
            DetectedWindow(id: 1, frame: screenFrame, title: nil, appName: nil, ownerPID: 7)
        ]
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: point, in: overlay))
        await overlay.waitForHoverLookup()

        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay))

        let bar = try #require(
            overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        #expect(!bar.isHidden, "a tiny drag must not swallow the window suggestion")
        let copy = try #require(findButton("copy", in: bar))
        TestSupport.click(copy)
        #expect(copied?.0 == WindowDetector.localRect(cgRect: subregion, screenFrame: screenFrame))
        window.contentView = nil
    }

    @Test(arguments: [true, false])
    func firstDragFromSuggestedWindowHonorsShift(square: Bool) throws {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        overlay.detectedWindows = [
            DetectedWindow(
                id: 1, frame: CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY),
                title: nil, appName: nil, ownerPID: 7)
        ]
        let start = CGPoint(x: 160, y: 160)
        let end = CGPoint(x: 380, y: 280)
        let flags: NSEvent.ModifierFlags = square ? [.shift] : []
        var copied: CGRect?
        overlay.onQuickCopy = { rect, _ in copied = rect }
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: overlay, modifierFlags: [.option]))
        overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: overlay, modifierFlags: flags))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: overlay, modifierFlags: flags))
        TestSupport.click(try #require(findButton("copy", in: overlay)))
        let rect = try #require(copied)
        #expect((rect.width == rect.height) == square)
        #expect(rect.origin == start)
    }

    @Test func nearbyPointerCannotReuseAnAdjacentRegion() {
        let window = DetectedWindow(
            id: 7, frame: CGRect(x: 0, y: 0, width: 500, height: 400), title: nil, appName: nil, ownerPID: 42)
        var lookup = WindowRegionLookup()
        let rect = CGRect(x: 100, y: 100, width: 100, height: 80)
        _ = lookup.record(.region(rect), at: CGPoint(x: 199, y: 120), in: window)
        #expect(lookup.cachedRegion(at: CGPoint(x: 201, y: 120), in: window, forceWindow: false) == nil)
    }

    @Test(arguments: [4, 7, 8, 9])
    func clippedWindowMustBeLargeEnoughForClickAndReturn(width: Int) {
        let (window, view) = makeOverlay()
        defer { window.contentView = nil }
        let frame = CGRect(x: width - 100, y: 100, width: 100, height: 200)
        view.detectedWindows = [DetectedWindow(id: 1, frame: frame, title: nil, appName: nil, ownerPID: nil)]
        let point = CGPoint(x: 2, y: 200)
        let expected = width < 8 ? nil : CGRect(x: 0, y: 100, width: width, height: 200)
        view.mouseMoved(with: mouseEvent(.mouseMoved, at: point, in: view, modifierFlags: [.option]))
        #expect(view.hoverRect == expected)
        var copied: CGRect?
        view.onQuickCopy = { rect, _ in copied = rect }
        view.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: view, modifierFlags: [.option]))
        view.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: view, modifierFlags: [.option]))
        #expect(view.isQuickBarVisible == (expected != nil))
        view.keyDown(with: keyEvent(36))
        #expect(copied == expected)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func optionSupersedesInFlightAndQueuedHover() async throws {
        let rect = CGRect(x: 100, y: 100, width: 300, height: 200)
        let (window, overlay) = makeOverlay(regionProvider: RegionProviderStub(result: .region(rect)))
        defer { window.contentView = nil }
        overlay.detectedWindows = [DetectedWindow(id: 3, frame: overlay.bounds, title: nil, appName: nil, ownerPID: 4)]
        let point = CGPoint(x: 150, y: 150)
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: point, in: overlay))
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 180, y: 150), in: overlay))
        overlay.flagsChanged(with: flagsEvent(modifierFlags: [.option], in: overlay))
        await overlay.waitForHoverLookup()
        #expect(overlay.hoverRect == overlay.bounds)
        var copied: CGRect?
        overlay.onQuickCopy = { rect, _ in copied = rect }
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay, modifierFlags: [.option]))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay, modifierFlags: [.option]))
        let copy = try #require(findButton("copy", in: overlay))
        TestSupport.click(copy)
        #expect(copied == overlay.bounds)
    }

    @Test(arguments: [true, false]) func pointerOutsideOldSuggestionCannotSelectIt(moved: Bool) async {
        let region = CGRect(x: 100, y: 100, width: 100, height: 100)
        let (window, overlay) = makeOverlay(regionProvider: RegionProviderStub(result: .region(region)))
        defer { window.contentView = nil }
        overlay.detectedWindows = [DetectedWindow(id: 3, frame: overlay.bounds, title: nil, appName: nil, ownerPID: 4)]
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 199, y: 150), in: overlay))
        await overlay.waitForHoverLookup()
        let outside = CGPoint(x: 201, y: 150)
        if moved { overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: outside, in: overlay)) }
        if moved { #expect(overlay.hoverRect == nil) }
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: outside, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: outside, in: overlay))
        #expect(!overlay.isQuickBarVisible)
        await overlay.waitForHoverLookup()
    }

    @Test func hoveringSuggestsTheSubregionUnderThePointer() async throws {
        let screenFrame = CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY)
        let subregion = CGRect(x: 100, y: 100, width: 300, height: 220)
        let provider = RegionProviderStub(result: .region(subregion))
        let (window, overlay) = makeOverlay(regionProvider: provider)
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onQuickCopy = { copied = ($0, $1) }

        overlay.detectedWindows = [
            DetectedWindow(
                id: 1,
                frame: screenFrame,
                title: nil,
                appName: nil,
                ownerPID: 7
            )
        ]
        let point = CGPoint(x: 300, y: 300)
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: point, in: overlay))
        await overlay.waitForHoverLookup()
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay))

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let copy = try #require(findButton("copy", in: bar))
        TestSupport.click(copy)
        #expect(
            copied?.0 == WindowDetector.localRect(cgRect: subregion, screenFrame: screenFrame),
            "the hovered element region, not the whole window, should be captured")
        window.contentView = nil
    }

    /// The AX hit test is a cross-process round trip; running it during
    /// mouseMoved stalls the overlay, so it must happen off the main thread.
    @Test func hoverLookupRunsOffTheMainThread() async {
        let screenFrame = CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY)
        let provider = ThreadRecordingRegionProvider(
            result: .region(CGRect(x: 100, y: 100, width: 300, height: 200)))
        let (window, overlay) = makeOverlay(regionProvider: provider)
        overlay.detectedWindows = [
            DetectedWindow(id: 1, frame: screenFrame, title: nil, appName: nil, ownerPID: 7)
        ]

        overlay.mouseMoved(
            with: mouseEvent(.mouseMoved, at: CGPoint(x: 300, y: 300), in: overlay))
        await overlay.waitForHoverLookup()

        #expect(provider.wasCalled, "the lookup must still run")
        #expect(!provider.calledOnMainThread, "the accessibility lookup must not block the main thread")
        window.contentView = nil
    }

    @Test(arguments: ["frame", "scale", "id", "added"])
    func displayChangesCancelOnceAndIgnoreTransientEmptyLayouts(_ change: String) throws {
        _ = NSApplication.shared
        let overlay = CaptureOverlayController()
        let center = NotificationCenter()
        overlay.screenNotifications = center
        var layout = overlay.currentLayout()
        let id = try #require(layout.keys.first)
        var completions = 0
        overlay.start(presentOnScreen: false) { output in
            #expect(output == nil)
            completions += 1
        }
        func notify() { center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil) }
        overlay.currentLayout = { [:] }
        notify()
        overlay.currentLayout = { layout }
        notify()
        #expect(completions == 0)
        switch change {
        case "frame": layout[id]?.frame.origin.x -= 640
        case "scale": layout[id]?.scale += 1
        case "id": layout[.max] = layout.removeValue(forKey: id)
        default: layout[.max] = layout[id]
        }
        notify()
        #expect(completions == 1)
        #expect(overlay.views.isEmpty)
        notify()
        overlay.cancel()
        #expect(completions == 1)
    }

    @Test func lKeepsTheSelectedPixelsWhenTheFirstLiveSampleIsFaded() async throws {
        _ = NSApplication.shared
        let overlay = CaptureOverlayController()
        var result: CaptureOverlayResult?
        overlay.start(presentOnScreen: false) { result = $0 }
        let view = try #require(overlay.views.first)
        view.window?.setContentSize(CGSize(width: 520, height: 380))
        let paper = TestSupport.makeImage(width: Int(view.bounds.width), height: Int(view.bounds.height), color: .white)
        let area = CGRect(x: 30, y: 60, width: 440, height: 180)
        let lines = ["01   产品说明和使用范围", "02   准备工作", "03   选择需要截取的区域", "04   向下滚动页面", "05   检查截图内容", "06   保存图片"]
        func page(opacity: CGFloat) throws -> CGImage {
            let labels = lines.enumerated().map { index, line in
                TextObject(
                    text: line, origin: CGPoint(x: 52, y: 67 + index * 45), fontSize: 23,
                    style: StrokeStyle(color: .black, opacity: opacity))
            }
            return try #require(AnnotationRenderer.render(sourceImage: paper, objects: labels))
        }
        let original = try page(opacity: 1)
        view.setFrozenSnapshot(original)
        drag(view, from: area.origin, to: CGPoint(x: area.maxX, y: area.maxY))
        view.keyDown(with: keyEvent(37))
        guard case .scrollCapture(let selection, let initialFrame) = result else {
            Issue.record("L did not start scrolling")
            return
        }
        #expect(selection.rect == area)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(captureRect: selection.rect, displayID: selection.displayID))
        let transition = try page(opacity: 0.55)
        let faded = try #require(transition.cropping(to: area))
        let scrolled = try #require(original.cropping(to: area.offsetBy(dx: 0, dy: 90)))
        let (frames, feed) = AsyncStream<CGImage>.makeStream()
        feed.yield(faded)
        feed.yield(scrolled)
        feed.finish()
        controller.sleepBeforeFrame = { _ in }
        controller.captureFrameOverride = { [weak controller] in
            for await frame in frames { return frame }
            controller?.finish()
            return scrolled
        }
        controller.verticalOffsetOverride = { _, later, _ in later === scrolled ? 90 : 0 }
        let output: CGImage? = await withCheckedContinuation { continuation in
            controller.start(initialFrame: initialFrame, onProgress: { _ in }) { image, failure, _ in
                #expect(failure == nil)
                continuation.resume(returning: image)
            }
        }
        let merged = try #require(output)
        let expected = try #require(original.cropping(to: CGRect(x: 30, y: 60, width: 440, height: 270)))
        Attachment.record(try #require(ScreenshotService.pngData(from: merged)), named: "Scroll-Text.png")
        let reference = try #require(ScrollStitcher.snapshot(expected))
        #expect(ScrollCaptureController.framesLookIdentical(merged, reference))
    }

    @Test(arguments: [CaptureOverlayPurpose.screenshot, .scrollCapture])
    func scrollingDoesNotFadeTheFrozenOverlayIntoTheFirstFrame(_ purpose: CaptureOverlayPurpose) throws {
        _ = NSApplication.shared
        let overlay = CaptureOverlayController()
        var result: CaptureOverlayResult?
        overlay.start(purpose: purpose, presentOnScreen: false) { result = $0 }
        let view = try #require(overlay.views.first)
        let window = try #require(view.window)
        view.setFrozenSnapshot(makeVerticalStripedImage(width: 800, height: 600, stripe: 1))
        drag(view)
        view.keyDown(with: keyEvent(purpose == .screenshot ? 37 : 36))
        guard case .scrollCapture(let selection, let initialFrame) = result else {
            Issue.record("Expected the scrolling capture handoff")
            return
        }
        let first = try #require(initialFrame)
        let snapshot = try #require(view.frozenSnapshot)
        let native = try #require(
            ScrollCaptureController.cropFrame(snapshot, captureRect: selection.rect, displaySize: view.bounds.size))
        #expect(ScrollCaptureController.framesLookIdentical(first, native))
        #expect(window.animationBehavior == .none)
        #expect(!window.isVisible && !window.isKeyWindow)
        #expect(window.contentView == nil)
    }

    @Test func scrollingCancelsAPendingFreezeBeforeShowingNewWindows() throws {
        _ = NSApplication.shared
        let overlay = CaptureOverlayController(prepareSnapshots: {
            { _, _ in throw ScreenshotError.missingFrozenImage }
        })
        var result: CaptureOverlayResult?
        overlay.start(presentOnScreen: false) { result = $0 }
        let view = try #require(overlay.views.first)
        let screen = view.bounds
        let selection = ScreenshotSelection(
            rect: screen, displayID: 1, scale: 1, screenFrame: screen, screenVisibleFrame: screen)
        overlay.beginSnapshots([(view, selection)], excluding: [])
        guard case .pending(let task, _) = overlay.takeSnapshot(from: view, rect: screen, keepUntilClose: true) else {
            Issue.record("Expected a pending screen capture")
            return
        }
        drag(view)
        view.keyDown(with: keyEvent(37))
        #expect(task.isCancelled)
        guard case .scrollCapture(_, nil) = result else {
            Issue.record("Only the filtered live session may supply the missing first frame")
            return
        }
    }

    @Test(arguments: ["copy", "edit", "scroll"])
    func displayIsRecheckedBeforeHandingOffSelection(_ action: String) throws {
        _ = NSApplication.shared
        let overlay = CaptureOverlayController()
        var cancelled = false
        overlay.start(presentOnScreen: false) { cancelled = $0 == nil }
        let view = try #require(overlay.views.first)
        overlay.currentLayout = { [:] }
        switch action {
        case "copy": view.onQuickCopy?(view.bounds, [])
        case "edit": view.onEdit?(view.bounds, [])
        default: view.onScrollCapture?(view.bounds)
        }
        #expect(cancelled)
        #expect(!overlay.hasPendingCompletion)
    }

    /// The coordinator drops its overlay reference from the completion, which
    /// may release the controller; finish must clear the callback first and
    /// touch nothing afterwards.
    @Test func cancelClearsTheCompletionBeforeInvokingIt() {
        _ = NSApplication.shared
        let overlay = CaptureOverlayController()
        var completed = false
        var clearedBeforeCallback = false
        overlay.start(presentOnScreen: false) { result in
            completed = true
            #expect(result == nil)
            clearedBeforeCallback = !overlay.hasPendingCompletion
        }

        overlay.cancel()

        #expect(completed)
        #expect(
            clearedBeforeCallback,
            "the completion must already be cleared when it runs, so it cannot be followed by a self access")
    }

    /// Cancelling a task cannot interrupt the blocking AX call, so positions
    /// that arrive during a lookup must collapse into one pending query
    /// instead of stacking a lookup per mouse move.
    @Test func rapidPointerMovesCollapseIntoOnePendingLookup() async throws {
        let screenFrame = CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY)
        let provider = PointRecordingRegionProvider(result: .noElement)
        let (window, overlay) = makeOverlay(regionProvider: provider)
        // A resting pointer near either endpoint would seed a cache hit before the synthetic moves.
        overlay.hoverContext = { ([], CGPoint(x: screenFrame.minX - 1, y: screenFrame.midY)) }
        overlay.detectedWindows = [
            DetectedWindow(id: 1, frame: screenFrame, title: nil, appName: nil, ownerPID: 7)
        ]
        await overlay.waitForHoverLookup()
        try #require(provider.points.isEmpty)

        let first = CGPoint(x: 100, y: 100)
        let last = CGPoint(x: 300, y: 300)
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: first, in: overlay))
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 200, y: 200), in: overlay))
        overlay.mouseMoved(with: mouseEvent(.mouseMoved, at: last, in: overlay))
        await overlay.waitForHoverLookup()

        func cgPoint(_ point: CGPoint) -> CGPoint {
            WindowDetector.appKitToCG(
                CGPoint(
                    x: screenFrame.minX + point.x,
                    y: screenFrame.maxY - point.y))
        }
        #expect(
            provider.points.count == 2,
            "only the first and the latest pointer position need an AX lookup")
        #expect(provider.points == [cgPoint(first), cgPoint(last)])
        window.contentView = nil
    }

    @Test func optionKeepsTheWholeWindowSuggested() throws {
        let screenFrame = CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY)
        let provider = RegionProviderStub(result: .region(CGRect(x: 100, y: 100, width: 300, height: 200)))
        let (window, overlay) = makeOverlay(regionProvider: provider)
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onQuickCopy = { copied = ($0, $1) }

        overlay.detectedWindows = [
            DetectedWindow(id: 1, frame: screenFrame, title: nil, appName: nil, ownerPID: 7)
        ]
        let point = CGPoint(x: 300, y: 300)
        overlay.mouseMoved(
            with: mouseEvent(.mouseMoved, at: point, in: overlay, modifierFlags: [.option]))
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay))

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let copy = try #require(findButton("copy", in: bar))
        TestSupport.click(copy)
        #expect(copied?.0 == overlay.bounds, "Option must force the whole window")
        window.contentView = nil
    }

    @Test func stationaryOptionFollowsThePointerAcrossDisplays() async throws {
        let top = WindowDetector.primaryMaxY
        let secondaryFrame = CGRect(x: -510, y: top - 410, width: 510, height: 310)
        let windowRect = CGRect(x: -460, y: 130, width: 410, height: 240)
        let part = CGRect(x: -350, y: 190, width: 160, height: 95)
        let pointer = CGPoint(x: -270, y: top - 230)
        let (window, primary) = makeOverlay()
        let secondary = CaptureOverlayView(
            screenFrame: secondaryFrame, scale: 1, regionProvider: RegionProviderStub(result: .region(part)))
        let other = KeyRecordingWindow(
            contentRect: secondaryFrame, styleMask: [.borderless], backing: .buffered, defer: false)
        other.contentView = secondary
        defer {
            window.contentView = nil
            other.contentView = nil
        }
        primary.hoverContext = { [weak primary, weak secondary] in
            ([primary, secondary].compactMap { $0 }, pointer)
        }
        secondary.setFrozenSnapshot(TestSupport.makeRowIndexedImage(width: 510, height: 310))
        primary.detectedWindows = [DetectedWindow(id: 1, frame: primary.bounds, title: nil, appName: nil, ownerPID: 7)]
        secondary.detectedWindows = [DetectedWindow(id: 2, frame: windowRect, title: nil, appName: nil, ownerPID: 8)]
        primary.mouseMoved(
            with: mouseEvent(.mouseMoved, at: CGPoint(x: 120, y: 160), in: primary, modifierFlags: .option))
        secondary.mouseMoved(with: mouseEvent(.mouseMoved, at: CGPoint(x: 240, y: 130), in: secondary))
        await secondary.waitForHoverLookup()
        let subregion = CGRect(x: 160, y: 90, width: 160, height: 95)
        #expect(secondary.hoverRect == subregion)
        primary.flagsChanged(with: flagsEvent(modifierFlags: .option, in: primary))
        #expect(secondary.hoverRect == CGRect(x: 50, y: 30, width: 410, height: 240))
        #expect(primary.hoverRect == nil)
        try recordOverlay(secondary, name: "Option")
        primary.flagsChanged(with: flagsEvent(modifierFlags: [], in: primary))
        await secondary.waitForHoverLookup()
        #expect(secondary.hoverRect == subregion)
        let start = CGPoint(x: 80, y: 110)
        primary.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: primary))
        primary.flagsChanged(with: flagsEvent(modifierFlags: .option, in: primary))
        #expect(secondary.hoverRect == subregion)
        primary.mouseUp(with: mouseEvent(.leftMouseUp, at: start, in: primary))
        #expect(!window.isKeyWindow && !other.isKeyWindow && !window.isVisible && !other.isVisible)
    }

    private func recordOverlay(_ view: NSView, name: String) throws {
        for theme in [AppTheme.light, .dark] {
            view.appearance = theme.appearance
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            Attachment.record(
                try #require(rep.representation(using: .png, properties: [:])), named: "\(name)-\(theme.rawValue).png")
        }
    }

    @Test func releasingOptionReturnsToTheSubregion() async throws {
        let screenFrame = CGRect(x: 0, y: 0, width: 1200, height: WindowDetector.primaryMaxY)
        let subregion = CGRect(x: 100, y: 100, width: 300, height: 220)
        let provider = RegionProviderStub(result: .region(subregion))
        let (window, overlay) = makeOverlay(regionProvider: provider)
        var copied: (CGRect, [any AnnotationObject])?
        overlay.onQuickCopy = { copied = ($0, $1) }

        overlay.detectedWindows = [
            DetectedWindow(id: 1, frame: screenFrame, title: nil, appName: nil, ownerPID: 7)
        ]
        let point = CGPoint(x: 300, y: 300)
        overlay.mouseMoved(
            with: mouseEvent(.mouseMoved, at: point, in: overlay, modifierFlags: [.option]))
        // The pointer stays put; toggling the modifier must refresh the hover.
        overlay.flagsChanged(
            with: flagsEvent(modifierFlags: [], in: overlay))
        await overlay.waitForHoverLookup()
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: point, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: point, in: overlay))

        let bar = try #require(overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" })
        let copy = try #require(findButton("copy", in: bar))
        TestSupport.click(copy)
        #expect(copied?.0 == WindowDetector.localRect(cgRect: subregion, screenFrame: screenFrame))
        window.contentView = nil
    }

    @Test func privacyRedactionIsAvailableWithoutActivatingTheSelection() throws {
        let (window, overlay) = makeOverlay(width: 400)
        defer { window.contentView = nil }
        drag(overlay, from: CGPoint(x: 40, y: 100), to: CGPoint(x: 325, y: 265))
        let button = try #require(findButton("redact", in: overlay))
        #expect(button.toolTip == "隐私遮挡")
        TestSupport.click(button)
        #expect(findView("privacyReview", in: overlay) != nil)
        try recordOverlay(overlay, name: "ManualPrivacy")
        var copies = 0
        overlay.onQuickCopy = { _, _ in copies += 1 }
        overlay.keyDown(with: TestSupport.keyEvent(36))
        #expect(copies == 0 && overlay.annotations.isEmpty)
        overlay.keyDown(with: TestSupport.keyEvent(53))
        #expect(overlay.isQuickBarVisible && overlay.quickBarModel.activeTool == nil)
        TestSupport.click(button)
        overlay.finishPrivacy(.manual(.purple))
        drag(overlay, from: CGPoint(x: 50, y: 110), to: CGPoint(x: 140, y: 132))
        let manual = try #require(overlay.annotations.first as? PixelateObject)
        #expect(manual.solidColor == .purple)
        #expect(manual.rect == CGRect(x: 20, y: 20, width: 180, height: 44))
        TestSupport.click(button)
        TestSupport.click(button)
        let batch = ObjectID()
        let covers = [40, 150].map {
            PixelateObject(rect: CGRect(x: 0, y: $0, width: 20, height: 20), solidColor: .white, batch: batch)
        }
        overlay.finishPrivacy(.apply(covers))
        #expect(overlay.annotations.count == 3)
        #expect(overlay.performKeyEquivalent(with: commandZ(shift: false)))
        #expect(overlay.annotations.map(\.id) == [manual.id])
        #expect(overlay.performKeyEquivalent(with: commandZ(shift: true)))
        #expect(overlay.annotations.map(\.id) == [manual.id] + covers.map(\.id))
        #expect(overlay.performKeyEquivalent(with: commandZ(shift: false)))
        TestSupport.click(button)
        overlay.finishPrivacy(.apply([PixelateObject(rect: manual.rect, solidColor: .red)]))
        #expect(!overlay.quickBarModel.canRedo)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func quickBarWrapsInsideHorizontalSafeArea() throws {
        let insets = NSEdgeInsets(top: 32, left: 50, bottom: 12, right: 54)
        let (window, overlay) = makeOverlay(width: 704, controlInsets: insets)
        defer { window.contentView = nil }
        drag(overlay, from: CGPoint(x: 50, y: 80), to: CGPoint(x: 350, y: 290))
        let bar = try #require(findView("captureQuickBar", in: overlay) as? CaptureQuickBarView)
        let safe = CGRect(x: 54, y: 36, width: 592, height: overlay.bounds.height - 52)
        #expect(safe.contains(bar.frame))
        bar.beginDrag(at: .zero)
        bar.updateDrag(to: CGPoint(x: 2000, y: 2000))
        bar.endDrag()
        #expect(safe.contains(bar.frame))
    }

    @Test(arguments: [400, 510, 600, 640, 704, 960])
    func quickBarFitsTheOverlayBeforeAndAfterDragging(width: Int) throws {
        let (window, overlay) = makeOverlay(width: CGFloat(width))
        defer { window.contentView = nil }
        drag(overlay, from: CGPoint(x: 50, y: 100), to: CGPoint(x: 350, y: 300))
        let bar = try #require(findView("captureQuickBar", in: overlay) as? CaptureQuickBarView)
        let ids =
            CaptureQuickBarModel.Tool.allCases.map(\.rawValue)
            + AnnotationColor.allCases.map { "color:\($0.rawValue)" }
            + CaptureQuickBarModel.lineWidthPresets.map { "lineWidth:\(Int($0.width))" }
        try recordOverlay(overlay, name: "NarrowBar\(width)")
        for offset: CGFloat in [0, -2000, 2000] {
            bar.beginDrag(at: .zero)
            bar.updateDrag(to: CGPoint(x: offset, y: offset))
            bar.endDrag()
            overlay.layoutSubtreeIfNeeded()
            #expect(overlay.bounds.insetBy(dx: 4, dy: 4).contains(bar.frame))
            let handle = try #require(findView("quickBarDragHandle", in: bar))
            #expect(overlay.bounds.contains(handle.convert(handle.bounds, to: overlay)))
            #expect(handle.convert(handle.bounds, to: bar).minX >= 8)
            for id in ids {
                let button = try #require(findButton(id, in: bar))
                let frame = button.convert(button.bounds, to: overlay)
                #expect(
                    !button.isHiddenOrHasHiddenAncestor && !frame.isEmpty && overlay.bounds.contains(frame), "\(id)")
                if button.isEnabled {
                    let target = bar.hitTest(CGPoint(x: frame.midX, y: frame.midY))
                    #expect(target === button, "\(id)")
                }
            }
        }
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func draggingTheQuickBarMovesItAndPinsIt() throws {
        let (window, overlay) = makeOverlay()
        drag(overlay, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 300))

        let bar = try #require(
            overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" }
                as? CaptureQuickBarView)
        let handle = try #require(findView("quickBarDragHandle", in: bar))
        let before = bar.frame

        let start = CGPoint(x: handle.bounds.midX, y: handle.bounds.midY)
        let end = CGPoint(x: start.x + 80, y: start.y + 40)
        handle.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: handle))
        handle.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: handle))
        handle.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: handle))

        #expect(bar.isUserPositioned)
        #expect(bar.frame.origin == CGPoint(x: before.origin.x + 80, y: before.origin.y + 40))

        // Adjusting the selection afterwards must leave the moved bar alone so
        // it cannot cover the handle under the pointer.
        drag(overlay, from: CGPoint(x: 500, y: 300), to: CGPoint(x: 560, y: 360))
        #expect(bar.frame.origin == CGPoint(x: before.origin.x + 80, y: before.origin.y + 40))
        window.contentView = nil
    }

    @Test(arguments: [true, false])
    func draggingTheQuickBarTracksMultipleDragEvents(usingHandle: Bool) throws {
        let (window, overlay) = makeOverlay()
        drag(overlay, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 300))

        let bar = try #require(
            overlay.subviews.first { $0.accessibilityIdentifier() == "captureQuickBar" }
                as? CaptureQuickBarView)
        bar.layoutSubtreeIfNeeded()
        let target: NSView = usingHandle ? try #require(findView("quickBarDragHandle", in: bar)) : bar
        let before = bar.frame

        let start = CGPoint(x: usingHandle ? target.bounds.midX : 3, y: target.bounds.midY)
        #expect(bar.hitTest(target.convert(start, to: overlay)) === target)
        let startWindow = target.convert(start, to: nil)
        // Window coordinates grow upward; moving the pointer down the screen is
        // a negative y offset there and a positive offset in the overlay.
        let midWindow = CGPoint(x: startWindow.x + 40, y: startWindow.y - 20)
        let endWindow = CGPoint(x: startWindow.x + 80, y: startWindow.y - 40)

        target.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: target))
        target.mouseDragged(
            with: mouseEvent(.leftMouseDragged, at: target.convert(midWindow, from: nil), in: target))
        target.mouseDragged(
            with: mouseEvent(.leftMouseDragged, at: target.convert(endWindow, from: nil), in: target))
        target.mouseUp(
            with: mouseEvent(.leftMouseUp, at: target.convert(endWindow, from: nil), in: target))

        #expect(bar.frame.origin == CGPoint(x: before.origin.x + 80, y: before.origin.y + 40))
        target.mouseDragged(with: mouseEvent(.leftMouseDragged, at: .zero, in: target))
        #expect(bar.isUserPositioned)
        #expect(bar.frame.origin == CGPoint(x: before.origin.x + 80, y: before.origin.y + 40))
        window.contentView = nil
    }

    @Test(arguments: [(UInt16(36), "\r"), (37, "l"), (53, "\u{1b}")])
    func overlayKeyCharactersMatchThePhysicalKey(code: UInt16, characters: String) {
        let event = keyEvent(code)
        #expect(event.keyCode == code)
        #expect(event.characters == characters)
        #expect(event.charactersIgnoringModifiers == characters)
    }

    @Test func modifiedLAndUndoDoNotTriggerOverlayActions() {
        let (window, overlay) = makeOverlay()
        defer { window.contentView = nil }
        drag(overlay)
        var captures = 0
        overlay.onScrollCapture = { _ in captures += 1 }
        for flag: NSEvent.ModifierFlags in [.option, .control, .command, .shift, .function] {
            overlay.keyDown(with: TestSupport.keyEvent(37, characters: "l", modifiers: flag))
        }
        #expect(captures == 0)
        overlay.keyDown(with: TestSupport.keyEvent(37, characters: "L", modifiers: .capsLock))
        #expect(captures == 1)
        overlay.quickBarModel.select(.rectangle)
        drag(overlay, from: CGPoint(x: 150, y: 150), to: CGPoint(x: 250, y: 250))
        for flag: NSEvent.ModifierFlags in [.option, .control, .function] {
            let event = TestSupport.keyEvent(6, characters: "z", modifiers: flag.union(.command))
            #expect(!overlay.performKeyEquivalent(with: event))
        }
        #expect(overlay.annotations.count == 1)
    }

    @Test func returnKeyCopiesTheSelectionWithoutOpeningTheEditor() {
        let (window, overlay) = makeOverlay()
        var copied: (CGRect, [any AnnotationObject])?
        var confirmed: CGRect?
        overlay.onQuickCopy = { copied = ($0, $1) }
        overlay.onEdit = { rect, _ in confirmed = rect }

        drag(overlay)

        overlay.keyDown(with: keyEvent(36))

        #expect(copied?.0 == CGRect(x: 100, y: 100, width: 300, height: 200))
        #expect(confirmed == nil, "Return copies; the editor stays an explicit action")
        window.contentView = nil
    }

    /// While a drawing drag is in flight the draft is not in `annotations` yet.
    /// Return/Esc/L/⌘Z must wait for mouse-up instead of acting on stale state.
    @Test func overlayShortcutsAreIgnoredWhileDrawingAnAnnotation() {
        let (window, overlay) = makeOverlay()
        var copied: (CGRect, [any AnnotationObject])?
        var confirmed: CGRect?
        var cancelled = false
        var scrolled: CGRect?
        overlay.onQuickCopy = { copied = ($0, $1) }
        overlay.onEdit = { rect, _ in confirmed = rect }
        overlay.onCancel = { cancelled = true }
        overlay.onScrollCapture = { scrolled = $0 }

        drag(overlay)

        overlay.quickBarModel.select(.rectangle)
        for (start, end) in [
            (CGPoint(x: 150, y: 150), CGPoint(x: 250, y: 250)),
            (CGPoint(x: 260, y: 200), CGPoint(x: 320, y: 280)),
        ] {
            drag(overlay, from: start, to: end)
        }
        #expect(overlay.annotations.count == 2)

        // Mid-drag: nothing below may observe or mutate the overlay.
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 200, y: 200), in: overlay))
        #expect(
            !overlay.performKeyEquivalent(
                with: TestSupport.keyEvent(8, characters: "c", modifiers: [.command, .option])))
        overlay.mouseDragged(
            with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 330, y: 300), in: overlay))
        overlay.keyDown(with: keyEvent(36))  // Return
        overlay.keyDown(with: keyEvent(53))  // Esc
        overlay.keyDown(with: keyEvent(37))  // L
        #expect(overlay.performKeyEquivalent(with: commandZ(shift: false)))

        #expect(copied == nil)
        #expect(confirmed == nil)
        #expect(!cancelled)
        #expect(scrolled == nil)
        #expect(overlay.annotations.count == 2)

        // The drag itself still finishes normally on mouse-up.
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 330, y: 300), in: overlay))
        #expect(overlay.annotations.count == 3)
        window.contentView = nil
    }

    // MARK: - Theme

    @Test func appThemeMapsToAppKitAppearances() {
        #expect(AppTheme.system.appearance == nil)
        #expect(AppTheme.light.appearance?.name == .aqua)
        #expect(AppTheme.dark.appearance?.name == .darkAqua)
    }

    @Test func palettesKeepControlsReadableInBothThemes() {
        for palette in [ScreenshotPalette.light, ScreenshotPalette.dark] {
            #expect(contrastRatio(palette.icon, palette.barBackground) >= 4.5)
            #expect(contrastRatio(palette.infoText, palette.infoBackground) >= 4.5)
        }
    }

    @Test func quickBarRendersInBothAppearances() throws {
        _ = NSApplication.shared
        let cases: [(NSAppearance?, Bool)] = [
            (NSAppearance(named: .aqua), false),
            (NSAppearance(named: .darkAqua), true),
        ]
        for (appearance, isDark) in cases {
            let bar = CaptureQuickBarView(model: CaptureQuickBarModel())
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 120),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = appearance
            window.contentView = bar
            bar.layoutSubtreeIfNeeded()
            bar.frame = CGRect(origin: .zero, size: bar.fittingSize)
            bar.layoutSubtreeIfNeeded()

            let rep = try #require(bar.bitmapImageRepForCachingDisplay(in: bar.bounds))
            bar.cacheDisplay(in: bar.bounds, to: rep)
            #expect(rep.pixelsWide > 0)

            // The bar paints its own theme background; sampling the leading
            // padding proves the palette reached the view.
            let scale = CGFloat(rep.pixelsWide) / bar.bounds.width
            let pixel = try #require(rep.colorAt(x: Int(5 * scale), y: rep.pixelsHigh / 2))
            let luminance = relativeLuminance(pixel)
            if isDark {
                #expect(luminance < 0.3, "dark theme must paint a dark bar")
            } else {
                #expect(luminance > 0.6, "light theme must paint a light bar")
            }
            window.contentView = nil
        }
    }

    // MARK: - Interaction helpers

    private func drag(
        _ overlay: CaptureOverlayView,
        from start: CGPoint = CGPoint(x: 100, y: 100),
        to end: CGPoint = CGPoint(x: 400, y: 300)
    ) {
        overlay.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: overlay))
        overlay.mouseDragged(with: mouseEvent(.leftMouseDragged, at: end, in: overlay))
        overlay.mouseUp(with: mouseEvent(.leftMouseUp, at: end, in: overlay))
    }

    private func makeOverlay(
        width: CGFloat = 1200,
        controlInsets: NSEdgeInsets = NSEdgeInsetsZero,
        regionProvider: any WindowRegionProviding = RegionProviderStub(result: .noElement)
    ) -> (NSWindow, CaptureOverlayView) {
        _ = NSApplication.shared
        // The view height tracks the primary display so the CG flip matches production.
        let frame = CGRect(x: 0, y: 0, width: width, height: WindowDetector.primaryMaxY)
        let overlay = CaptureOverlayView(
            screenFrame: frame, scale: 2, controlInsets: controlInsets, regionProvider: regionProvider)
        let window = KeyRecordingWindow(
            contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = overlay
        overlay.layoutSubtreeIfNeeded()
        return (window, overlay)
    }

    /// A full-display snapshot whose top half is red and bottom half blue, so
    /// rendering tests can catch a vertically flipped draw.
    private func makeTopRedBottomBlueImage(width: Int, height: Int) -> CGImage {
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                if y < height / 2 {
                    bytes[offset] = 255
                    bytes[offset + 3] = 255
                } else {
                    bytes[offset + 2] = 255
                    bytes[offset + 3] = 255
                }
            }
        }
        guard
            let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else { fatalError("Unable to create snapshot test image") }
        return image
    }

    /// Alternating red/blue columns, so pixelation is distinguishable from the
    /// placeholder grid at a glance.
    private func makeVerticalStripedImage(width: Int, height: Int, stripe: Int) -> CGImage {
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        for y in 0..<height {
            for x in 0..<width {
                let offset = y * bytesPerRow + x * 4
                if (x / stripe) % 2 == 0 {
                    bytes[offset] = 255
                } else {
                    bytes[offset + 2] = 255
                }
                bytes[offset + 3] = 255
            }
        }
        guard
            let provider = CGDataProvider(data: Data(bytes) as CFData),
            let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else { fatalError("Unable to create striped test image") }
        return image
    }

    /// Synthesises a mouse event at a point in the overlay's flipped view space.
    private func mouseEvent(
        _ type: NSEvent.EventType,
        at point: CGPoint,
        in view: NSView,
        clickCount: Int = 1,
        modifierFlags: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        TestSupport.mouseEvent(
            type, location: view.convert(point, to: nil), window: view.window,
            modifiers: modifierFlags, clickCount: clickCount)
    }

    /// Synthesises a modifier-flag change, which carries no pointer location.
    private func flagsEvent(
        modifierFlags: NSEvent.ModifierFlags, in view: NSView
    ) -> NSEvent {
        TestSupport.keyEvent(58, modifiers: modifierFlags, window: view.window, type: .flagsChanged)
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

    private func findView(_ identifier: String, in view: NSView) -> NSView? {
        if view.accessibilityIdentifier() == identifier { return view }
        for subview in view.subviews {
            if let found = findView(identifier, in: subview) { return found }
        }
        return nil
    }

    /// ⌘Z / ⇧⌘Z as AppKit delivers them to `performKeyEquivalent`.
    private func commandZ(shift: Bool) -> NSEvent {
        TestSupport.keyEvent(6, characters: "z", modifiers: shift ? [.command, .shift] : [.command])
    }

    private func keyEvent(_ keyCode: UInt16) -> NSEvent {
        TestSupport.keyEvent(keyCode)
    }

    private func contrastRatio(_ foreground: NSColor, _ background: NSColor) -> Double {
        let first = relativeLuminance(foreground)
        let second = relativeLuminance(background)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    private func relativeLuminance(_ color: NSColor) -> Double {
        guard let srgb = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ value: CGFloat) -> Double {
            let channel = Double(value)
            return channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(srgb.redComponent)
            + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
    }
}

/// Test double for the accessibility lookup; tests must never touch the real
/// AX tree, which depends on the machine's accessibility grant.
private final class RegionProviderStub: WindowRegionProviding, @unchecked Sendable {
    var result: WindowRegionResult
    private(set) var calls = 0

    init(result: WindowRegionResult) {
        self.result = result
    }

    func region(at point: CGPoint, in window: DetectedWindow) -> WindowRegionResult {
        calls += 1
        return result
    }
}

/// Records which thread the accessibility lookup ran on.
private final class ThreadRecordingRegionProvider: WindowRegionProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var called = false
    private var onMain = false
    private let result: WindowRegionResult

    init(result: WindowRegionResult) {
        self.result = result
    }

    var wasCalled: Bool { lock.withLock { called } }
    var calledOnMainThread: Bool { lock.withLock { onMain } }

    func region(at point: CGPoint, in window: DetectedWindow) -> WindowRegionResult {
        lock.withLock {
            called = true
            onMain = Thread.isMainThread
        }
        return result
    }
}

/// Records every queried position; lookups run on a detached task, so the
/// array needs its own lock.
private final class PointRecordingRegionProvider: WindowRegionProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [CGPoint] = []
    private let result: WindowRegionResult

    init(result: WindowRegionResult) {
        self.result = result
    }

    var points: [CGPoint] { lock.withLock { recorded } }

    func region(at point: CGPoint, in window: DetectedWindow) -> WindowRegionResult {
        lock.withLock { recorded.append(point) }
        return result
    }
}

/// Records the AppKit call that gives a window keyboard focus; `isKeyWindow`
/// is unreliable in an inactive test host.
private final class KeyRecordingWindow: NSWindow {
    private(set) var didMakeKey = false

    override func makeKey() {
        didMakeKey = true
        // Record focus intent without asking the window server for key status.
    }
}
