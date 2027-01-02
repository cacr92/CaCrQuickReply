import AppKit
import SwiftUI
import Testing

@testable import QuickReply

/// Locks the panel's key map and the non-activating window configuration the
/// fill flow depends on.
@MainActor
struct PanelControllerTests {
    private func action(
        _ keyCode: UInt16,
        _ flags: NSEvent.ModifierFlags = [],
        characters: String? = nil
    ) -> PanelKeyAction {
        PanelController.action(
            forKeyCode: keyCode, flags: flags, characters: characters, isComposing: false)
    }

    @Test nonisolated func keyAndPositionCalculationsDoNotRequireTheMainActor() {
        let action = PanelController.action(
            forKeyCode: 36, flags: [], characters: nil, isComposing: false)
        let origin = PanelController.origin(
            panelSize: NSSize(width: 100, height: 50), buttonRect: nil,
            pointer: NSPoint(x: 120, y: 100), visibleFrame: nil)
        #expect(action == .enter)
        #expect(origin == NSPoint(x: 70, y: 40))
    }

    @Test func mapsNavigationAndActionKeys() {
        #expect(action(40, .command, characters: "k") == .actions)
        #expect(action(42, [.command, .capsLock], characters: "K") == .actions)
        #expect(action(40, [.control, .option, .command], characters: "k") == .passThrough)
        #expect(action(40, [.command, .shift], characters: "K") == .passThrough)
        #expect(action(40, .command, characters: "x") == .passThrough)
        #expect(
            PanelController.action(forKeyCode: 40, flags: .command, characters: "k", isComposing: true) == .passThrough)
        #expect(action(126) == .up)
        #expect(action(125) == .down)
        #expect(action(36) == .enter)  // Return
        #expect(action(76) == .enter)  // keypad Enter
        #expect(action(53) == .escape)
        #expect(action(36, .command) == .commandEnter)
        #expect(action(76, .command) == .commandEnter)
    }

    @Test func modifiedNavigationAndActionKeysReachTheTextField() {
        // ⌘↑/⌘↓ and ⌥↑/⌥↓ move the caret; ⇧ extends the selection.
        #expect(action(126, .command) == .passThrough)
        #expect(action(126, .option) == .passThrough)
        #expect(action(125, .shift) == .passThrough)
        #expect(action(125, .command) == .passThrough)
        // ⌥Esc closes an input-method candidate window; ⌘Esc is the system's.
        #expect(action(53, .option) == .passThrough)
        #expect(action(53, .command) == .passThrough)
        // Shift/Option+Return must reach the field, not start a fill.
        #expect(action(36, .shift) == .passThrough)
        #expect(action(36, .option) == .passThrough)
        #expect(action(76, .control) == .passThrough)
        #expect(action(36, [.command, .shift]) == .passThrough)
    }

    @Test func mapsQuickFillNumberRow() {
        let keyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]  // 1…9
        for (index, keyCode) in keyCodes.enumerated() {
            let digit = String(index + 1)
            #expect(action(keyCode, .command, characters: digit) == .quickFill(index))
        }
    }

    @Test func quickFillFollowsTheTypedDigitAcrossLayouts() {
        // AZERTY needs Shift to type "1"; Shift is part of charactersIgnoringModifiers.
        #expect(action(18, [.command, .shift], characters: "1") == .quickFill(0))
        // US Shift+1 is "!", so it must not become a quick-fill shortcut.
        #expect(action(18, [.command, .shift], characters: "!") == .passThrough)
    }

    @Test func passesUnhandledAndModifiedKeysThrough() {
        #expect(action(0, characters: "a") == .passThrough)
        #expect(action(18, characters: "1") == .passThrough)  // plain "1"
        #expect(action(18, .option, characters: "1") == .passThrough)
    }

    @Test func inputMethodCompositionKeepsKeys() {
        #expect(
            PanelController.action(
                forKeyCode: 36, flags: [], characters: nil, isComposing: true) == .passThrough)
        #expect(
            PanelController.action(
                forKeyCode: 53, flags: [], characters: nil, isComposing: true) == .passThrough)
        #expect(
            PanelController.action(
                forKeyCode: 18, flags: .command, characters: "1", isComposing: true)
                == .passThrough)
    }

    @Test func floatingPanelNeverActivatesTheApp() {
        _ = NSApplication.shared
        let panel = FloatingPanel(contentSize: NSSize(width: 400, height: 440))

        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.canBecomeKey)
        #expect(panel.canBecomeMain == false)
        #expect(panel.isFloatingPanel)
        #expect(panel.level == .statusBar)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.hidesOnDeactivate == false)
        #expect(panel.isReleasedWhenClosed == false)
        #expect(panel.isOpaque == false)
    }

    @Test func reopenGuardIsOpenAtStartup() {
        _ = NSApplication.shared
        let controller = PanelController(
            contentSize: NSSize(width: 10, height: 10), rootView: EmptyView(),
            presentation: TestSupport.offscreenPresentation())
        #expect(controller.canReopenNow)
    }

    @Test func resignHidesOnlyItsOwnPanelBeforeNotificationReturns() throws {
        _ = NSApplication.shared
        let presentation = TestSupport.offscreenPresentation()
        let controller = PanelController(
            contentSize: NSSize(width: 100, height: 50), rootView: EmptyView(), presentation: presentation)
        let panel = controller.panel
        presentation.show(panel)
        let other = FloatingPanel(contentSize: panel.frame.size)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: other)
        try #require(controller.isVisible)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: panel)
        #expect(!controller.isVisible)
        #expect(!panel.isVisible && !panel.isKeyWindow)
        #expect(!other.isVisible && !other.isKeyWindow)
    }

    @Test func growingNearTheBottomEdgeKeepsAllResultsOnScreen() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main?.visibleFrame)
        let panel = FloatingPanel(contentSize: NSSize(width: 400, height: 212))
        panel.setFrameOrigin(NSPoint(x: screen.midX - 200, y: screen.minY + 25))
        let original = panel.frame
        panel.fitContent(.zero)
        #expect(panel.frame == original)
        panel.fitContent(PeekView.panelSize)
        #expect(panel.frame.minY == screen.minY + 8)
        #expect(panel.frame.minX == original.minX)
        #expect(panel.frame.size == PeekView.panelSize)
        #expect(!panel.isVisible && !panel.isKeyWindow)
    }

    @Test func originAnchorsUnderStatusItemAndClampsToScreen() throws {
        let size = NSSize(width: 400, height: 440)
        let visible = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let button = NSRect(x: 950, y: 776, width: 24, height: 24)

        let origin = try #require(
            PanelController.origin(panelSize: size, buttonRect: button, pointer: nil, visibleFrame: visible)
        )
        #expect(origin.x == 592)  // clamped to 1000 - 400 - 8
        #expect(origin.y == 330)  // 776 - 6 - 440
    }

    @Test func originNearPointerFlipsAboveWhenBottomSpaceIsTight() throws {
        let size = NSSize(width: 400, height: 440)
        let visible = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let pointer = NSPoint(x: 500, y: 100)

        let origin = try #require(
            PanelController.origin(panelSize: size, buttonRect: nil, pointer: pointer, visibleFrame: visible)
        )
        #expect(origin.x == 300)
        #expect(origin.y == 110)  // no room below, so above the pointer
    }

    @Test func sidePreviewKeepsItsAnchorAndNeverCrossesDisplays() {
        let screen = CGRect(x: -1280, y: -300, width: 1280, height: 840)
        for (x, side) in [(-1272.0, PeekPreviewPlacement.right), (-808, .right), (-408, .left), (-456, .left)] {
            let frame = CGRect(x: x, y: -100, width: 400, height: 320)
            #expect(PanelController.previewPlacement(frame: frame, in: screen) == side)
        }
        let small = CGRect(x: 0, y: 0, width: 806, height: 500)
        let frame = CGRect(x: 8, y: 8, width: 400, height: 320)
        #expect(PanelController.previewPlacement(frame: frame, in: small) == .inline)
        #expect(PanelController.previewPlacement(frame: frame, in: nil) == .inline)
        let panel = FloatingPanel(contentSize: frame.size)
        let initial = panel.frame
        panel.expandsLeft = true
        panel.fitContent(CGSize(width: 800, height: 320))
        #expect(panel.frame.maxX == initial.maxX)
        panel.fitContent(initial.size)
        #expect(panel.frame.minX == initial.minX)
        #expect(!panel.isVisible && !panel.isKeyWindow)
    }

    @Test func originWithoutAnchorReturnsNil() {
        #expect(
            PanelController.origin(
                panelSize: NSSize(width: 10, height: 10),
                buttonRect: nil,
                pointer: nil,
                visibleFrame: nil
            ) == nil)
    }
}
