import AppKit
import SwiftUI
import Testing

@testable import QuickReply

/// Locks the panel's key map and the non-activating window configuration the
/// fill flow depends on.
@MainActor
struct PanelControllerTests {
    private func action(_ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = []) -> PanelKeyAction {
        PanelController.action(forKeyCode: keyCode, flags: flags, isComposing: false)
    }

    @Test func mapsNavigationAndActionKeys() {
        #expect(action(126) == .up)
        #expect(action(125) == .down)
        #expect(action(36) == .enter)  // Return
        #expect(action(76) == .enter)  // keypad Enter
        #expect(action(53) == .escape)
        #expect(action(36, .command) == .commandEnter)
        #expect(action(76, .command) == .commandEnter)
    }

    @Test func mapsQuickFillNumberRow() {
        let keyCodes: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]  // 1…9
        for (index, keyCode) in keyCodes.enumerated() {
            #expect(action(keyCode, .command) == .quickFill(index))
        }
    }

    @Test func passesUnhandledAndModifiedKeysThrough() {
        #expect(action(0) == .passThrough)  // "a"
        #expect(action(18) == .passThrough)  // plain "1"
        #expect(action(18, [.command, .shift]) == .passThrough)
        #expect(action(18, .option) == .passThrough)
    }

    @Test func inputMethodCompositionKeepsKeys() {
        #expect(PanelController.action(forKeyCode: 36, flags: [], isComposing: true) == .passThrough)
        #expect(PanelController.action(forKeyCode: 53, flags: [], isComposing: true) == .passThrough)
        #expect(PanelController.action(forKeyCode: 18, flags: .command, isComposing: true) == .passThrough)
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
        let controller = PanelController(contentSize: NSSize(width: 10, height: 10), rootView: EmptyView())
        #expect(controller.canReopenNow)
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
