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
}
