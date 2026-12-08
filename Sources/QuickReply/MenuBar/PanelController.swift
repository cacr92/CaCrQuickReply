import AppKit
import SwiftUI

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentSize: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
    }
}

final class PanelController {
    let panel: FloatingPanel

    var onUp: (() -> Void)?
    var onDown: (() -> Void)?
    var onEnter: (() -> Void)?
    var onEscape: (() -> Void)?

    private var lastHiddenAt = Date.distantPast
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(contentSize: NSSize, rootView: some View) {
        panel = FloatingPanel(contentSize: contentSize)

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(origin: .zero, size: contentSize)
        panel.contentView = hostingView

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            self?.hide()
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            // Don't steal keys while an input method is composing (e.g. Chinese IME).
            if let editor = self.panel.firstResponder as? NSTextView, editor.hasMarkedText() {
                return event
            }
            switch event.keyCode {
            case 53:
                self.onEscape?()
                return nil  // Esc
            case 125:
                self.onDown?()
                return nil  // ↓
            case 126:
                self.onUp?()
                return nil  // ↑
            case 36, 76:
                self.onEnter?()
                return nil  // Return / keypad Enter
            default: return event
            }
        }
    }

    var isVisible: Bool { panel.isVisible }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    /// Guards against immediately reopening after a click on the status item
    /// resigned the panel's key status.
    var canReopenNow: Bool { Date().timeIntervalSince(lastHiddenAt) > 0.25 }

    func show(relativeTo button: NSStatusBarButton?) {
        if let button, let buttonWindow = button.window {
            let rectInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = buttonWindow.screen ?? NSScreen.main
            var x = rectInScreen.midX - panel.frame.width / 2
            var y = rectInScreen.minY - 6 - panel.frame.height
            if let visibleFrame = screen?.visibleFrame {
                x = min(max(x, visibleFrame.minX + 8), visibleFrame.maxX - panel.frame.width - 8)
                y = max(y, visibleFrame.minY + 8)
            }
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .peekDidShow, object: nil)
    }

    func hide() {
        guard panel.isVisible else { return }
        lastHiddenAt = Date()
        panel.orderOut(nil)
    }
}

extension Notification.Name {
    static let peekDidShow = Notification.Name("QuickReplyPeekDidShow")
}
