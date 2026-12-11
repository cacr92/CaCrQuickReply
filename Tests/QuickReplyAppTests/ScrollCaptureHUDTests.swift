import AppKit
import Testing

@testable import QuickReply

/// The HUD floats over the target window while the user scrolls, so it must
/// never become key or swallow Return: key status would take the scroll keys
/// away from the page being captured.
@MainActor
struct ScrollCaptureHUDTests {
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
}

extension NSView {
    fileprivate func subviewsRecursively() -> [NSView] {
        subviews + subviews.flatMap { $0.subviewsRecursively() }
    }
}
