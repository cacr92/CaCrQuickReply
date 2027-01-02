import AppKit
import Testing

@testable import QuickReply

/// The HUD floats over the target window while the user scrolls, so it must
/// never become key or swallow Return: key status would take the scroll keys
/// away from the page being captured.
@MainActor
struct ScrollCaptureHUDTests {
    @Test(arguments: ["removed", "moved", "scale", "rotation", "other", "empty"])
    func onlyTargetGeometryChangesInvalidateScrolling(_ change: String) {
        let hud = ScrollCaptureHUDController()
        let screen = CGRect(x: -1280, y: 120, width: 1280, height: 800)
        let selection = ScreenshotSelection(
            rect: .zero, displayID: 1, scale: 2, screenFrame: screen, screenVisibleFrame: screen)
        let center = NotificationCenter()
        hud.screenNotifications = center
        let original = CaptureOverlayController.DisplayGeometry(frame: screen, scale: 2)
        var layout: CaptureOverlayController.Layout = [1: original, 2: original]
        hud.currentLayout = { layout }
        hud.monitorDisplay(selection)
        #expect(hud.displayIsValid(selection))
        switch change {
        case "moved": layout[1]?.frame.origin.x += 1
        case "scale": layout[1]?.scale = 1
        case "rotation": layout[1]?.rotation = 180
        case "removed": layout[1] = nil
        case "other": layout[2] = nil
        default: layout = [:]
        }
        center.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        layout[1] = original
        #expect(hud.displayIsValid(selection) == (change == "other" || change == "empty"))
        hud.cancel()
        hud.monitorDisplay(selection)
        layout.removeAll()
        #expect(!hud.displayIsValid(selection))
        hud.cancel()
    }

    @Test(arguments: [
        CGRect(x: 280, y: 40, width: 470, height: 350),
        CGRect(x: 720, y: 40, width: 550, height: 600),
        CGRect(x: 10, y: 40, width: 1260, height: 360),
        CGRect(x: 10, y: 300, width: 1260, height: 500),
    ])
    func controlsAvoidTheScrollingRegionOnAnotherDisplay(_ area: CGRect) throws {
        _ = NSApplication.shared
        let screen = CGRect(x: -1280, y: 120, width: 1280, height: 800)
        let visible = CGRect(x: -1280, y: 165, width: 1280, height: 720)
        let hud = ScrollCaptureHUDController()
        hud.buildPanel(
            selection: ScreenshotSelection(
                rect: area, displayID: 1, scale: 2, screenFrame: screen, screenVisibleFrame: visible))
        defer { hud.cancel() }
        let controls = try #require(hud.panel)
        let selected = CGRect(x: -1280 + area.minX, y: 920 - area.maxY, width: area.width, height: area.height)
        let region = try #require(hud.regionPanel)
        #expect(region.frame == selected.insetBy(dx: -4, dy: -4).intersection(screen))
        #expect(region.styleMask.contains(.nonactivatingPanel))
        #expect(!region.canBecomeKey && !region.canBecomeMain)
        #expect(region.ignoresMouseEvents && !region.isMovable)
        #expect(!region.hidesOnDeactivate && !region.hasShadow)
        #expect(!region.isVisible && !region.isKeyWindow)
        #expect(visible.contains(controls.frame))
        #expect(!controls.frame.intersects(selected))
        #expect(!controls.isVisible && !controls.isKeyWindow)
    }

    @Test(arguments: [AppTheme.light, .dark], [true, false])
    func outlineLeavesThePageClearAtMinimumAndFullScreenSizes(theme: AppTheme, minimum: Bool) throws {
        _ = NSApplication.shared
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        let rect = minimum ? CGRect(origin: .zero, size: CaptureSelectionGeometry.minimumSize) : screen
        let hud = ScrollCaptureHUDController()
        hud.buildPanel(
            selection: ScreenshotSelection(
                rect: rect, displayID: 1, scale: 1, screenFrame: screen, screenVisibleFrame: screen))
        defer { hud.cancel() }
        let controls = try #require(hud.panel)
        #expect(screen.contains(controls.frame))
        let region = try #require(hud.regionPanel)
        region.appearance = theme.appearance
        #expect(screen.contains(region.frame))
        let view = try #require(region.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let x = bitmap.pixelsWide / 2
        let y = bitmap.pixelsHigh / 2
        #expect(try #require(bitmap.colorAt(x: x, y: y)).alphaComponent == 0)
        for point in [(x, 0), (x, bitmap.pixelsHigh - 1), (0, y), (bitmap.pixelsWide - 1, y)] {
            #expect(try #require(bitmap.colorAt(x: point.0, y: point.1)).alphaComponent > 0.5)
        }
        #expect(!region.isVisible && !controls.isVisible)
    }

    @Test func hudBuildsWithoutTakingKeyboardFocus() {
        _ = NSApplication.shared
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let selection = ScreenshotSelection(
            rect: CGRect(x: 100, y: 100, width: 400, height: 300),
            displayID: 0,
            scale: 2,
            screenFrame: screen,
            screenVisibleFrame: screen
        )
        let hud = ScrollCaptureHUDController()
        hud.buildPanel(selection: selection)
        defer { hud.cancel() }

        let panel = hud.panel
        // Building must stay offscreen; real visibility is covered by XCUITest.
        #expect(panel?.isVisible == false)
        #expect(panel?.styleMask.contains(.nonactivatingPanel) == true)
        #expect(panel?.becomesKeyOnlyIfNeeded == true)
        #expect(hud.doneButton?.keyEquivalent.isEmpty == true)
    }

    @Test func hudWarnsAboutUnverifiedSeamsWithoutTakingFocus() throws {
        _ = NSApplication.shared
        let screen = NSRect(x: 0, y: 0, width: 1280, height: 800)
        for theme in [AppTheme.light, .dark] {
            let hud = ScrollCaptureHUDController()
            hud.buildPanel(
                selection: ScreenshotSelection(
                    rect: NSRect(x: 100, y: 100, width: 320, height: 240), displayID: 0,
                    scale: 1, screenFrame: screen, screenVisibleFrame: screen))
            defer { hud.cancel() }
            let panel = try #require(hud.panel)
            panel.appearance = theme.appearance
            let content = try #require(panel.contentView)
            let field = try #require(
                content.subviewsRecursively().first {
                    $0.accessibilityIdentifier() == "scrollCaptureProgress"
                } as? NSTextField)
            hud.update(
                .init(currentHeight: 240, maxHeight: 1000, frameCount: 1, reachedLimit: false, alignment: .searching))
            #expect(field.stringValue.contains("放慢"))
            #expect(field.stringValue.contains("向上"))
            hud.update(
                .init(
                    currentHeight: 480, maxHeight: 1000, frameCount: 2, reachedLimit: false, alignment: .unverified,
                    lastUnverifiedJoin: 240))
            content.layoutSubtreeIfNeeded()
            let frame = try #require(content.superview)
            frame.layoutSubtreeIfNeeded()
            let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: bitmap)
            Attachment.record(
                try #require(bitmap.representation(using: .png, properties: [:])), named: "HUD-\(theme.rawValue).png")
            #expect(field.stringValue.contains("接缝"))
            #expect(field.stringValue.contains("240 px"))
            #expect(field.textColor == .labelColor)
            #expect(field.frame.width >= field.intrinsicContentSize.width)
            #expect(field.font?.pointSize ?? 0 >= 12)
            hud.update(
                .init(
                    currentHeight: 29999, maxHeight: 30000, frameCount: 65, reachedLimit: false,
                    alignment: .unverified, lastUnverifiedJoin: 29876))
            content.layoutSubtreeIfNeeded()
            #expect(field.frame.width >= field.intrinsicContentSize.width)
            #expect(content.bounds.contains(field.convert(field.bounds, to: content)))
            hud.update(
                .init(currentHeight: 480, maxHeight: 480, frameCount: 2, reachedLimit: true, alignment: .unverified))
            #expect(field.stringValue.contains("上限"))
            #expect(!panel.isVisible && !panel.isKeyWindow)
        }
    }

    @Test func hudKeepsDoneDisabledUntilFirstFrame() throws {
        _ = NSApplication.shared
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let selection = ScreenshotSelection(
            rect: CGRect(x: 100, y: 100, width: 400, height: 300),
            displayID: 0,
            scale: 2,
            screenFrame: screen,
            screenVisibleFrame: screen
        )
        let hud = ScrollCaptureHUDController()
        hud.buildPanel(selection: selection)
        defer { hud.cancel() }

        // Finishing with no captured frame would hand back an empty image.
        #expect(hud.doneButton?.isEnabled == false)
        let progress = try #require(
            hud.panel?.contentView?.subviewsRecursively().first {
                $0.accessibilityIdentifier() == "scrollCaptureProgress"
            } as? NSTextField
        )
        #expect(progress.stringValue == "准备中…")
    }
    /// The coordinator drops its HUD reference from the completion, which may
    /// release the HUD; cancel must clear the callback first and touch nothing
    /// afterwards.
    @Test func cancelClearsTheCompletionBeforeInvokingIt() {
        _ = NSApplication.shared
        let hud = ScrollCaptureHUDController()
        var cancelled = false
        var clearedBeforeCallback = false
        hud.onComplete = { image, failure, wasCancelled, reachedLimit in
            cancelled = wasCancelled
            clearedBeforeCallback = (hud.onComplete == nil)
            #expect(image == nil)
            #expect(failure == nil)
            #expect(!reachedLimit)
        }

        hud.cancel()

        #expect(cancelled)
        #expect(
            clearedBeforeCallback,
            "the completion must already be cleared when it runs, so it cannot be followed by a self access")
    }
}

extension NSView {
    fileprivate func subviewsRecursively() -> [NSView] {
        subviews + subviews.flatMap { $0.subviewsRecursively() }
    }
}
