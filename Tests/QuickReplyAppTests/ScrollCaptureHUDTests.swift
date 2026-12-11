import AppKit
import Testing

@testable import QuickReply

/// The HUD floats over the target window while the user scrolls, so it must
/// never become key or swallow Return: key status would take the scroll keys
/// away from the page being captured.
@MainActor
struct ScrollCaptureHUDTests {
    @Test func hudShowsWithoutTakingKeyboardFocus() {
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
        #expect(panel?.isVisible == true)
        #expect(panel?.isKeyWindow == false)
        #expect(panel?.becomesKeyOnlyIfNeeded == true)
        #expect(hud.doneButton?.keyEquivalent.isEmpty == true)
    }
}
