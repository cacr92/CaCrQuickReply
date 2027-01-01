import AppKit
import Combine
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

    /// AppKit normally grows a borderless window from the bottom, moving the search field under the pointer.
    func fitContent(_ size: NSSize) {
        guard size.width > 0, size.height > 0, size != frame.size else { return }
        var origin = NSPoint(x: frame.minX, y: frame.maxY - size.height)
        if let visible = screen?.visibleFrame {
            origin.y = max(origin.y, visible.minY + 8)
        }
        setFrame(NSRect(origin: origin, size: size), display: false)
    }
}

enum PanelKeyAction: Equatable {
    case up
    case down
    case enter
    case commandEnter
    case quickFill(Int)
    case escape
    case passThrough
}

// Keep activation and ordering together so offscreen flows never change keyboard focus.
@MainActor
struct WindowPresentation {
    var show: @MainActor (NSWindow) -> Void
    var hide: @MainActor (NSWindow) -> Void
    var isVisible: @MainActor (NSWindow) -> Bool
    var managerAutosaveName: String?

    static let system = WindowPresentation(
        show: { window in
            if !window.styleMask.contains(.nonactivatingPanel) {
                NSRunningApplication.current.activate(options: [.activateAllWindows])
            }
            window.makeKeyAndOrderFront(nil)
        },
        hide: { $0.orderOut(nil) },
        isVisible: { $0.isVisible },
        managerAutosaveName: UITestMode.isActive() ? nil : "ManagerWindow")
}

@MainActor
final class PanelController {
    private let presentation: WindowPresentation
    let panel: FloatingPanel

    var onUp: (() -> Void)?
    var onDown: (() -> Void)?
    var onEnter: (() -> Void)?
    var onCommandEnter: (() -> Void)?
    var onQuickFill: ((Int) -> Void)?
    var onEscape: (() -> Void)?

    private var lastHiddenAt = Date.distantPast
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(
        contentSize: NSSize, rootView: some View, presentation: WindowPresentation,
        layoutScheduler: AppScheduler = .main
    ) {
        self.presentation = presentation
        panel = FloatingPanel(contentSize: contentSize)

        let hostingView = NSHostingView(
            rootView: rootView.onGeometryChange(for: CGSize.self) {
                $0.size
            } action: { [weak self] size in
                guard let self, self.isVisible, self.panel.frame.size != size else { return }
                // Resizing inside SwiftUI layout reenters AppKit. Apply only the latest measurement after layout.
                layoutScheduler.schedule { [weak self] in
                    guard let self, self.isVisible, let content = self.panel.contentView else { return }
                    self.panel.fitContent(content.fittingSize)
                }
            })
        hostingView.sizingOptions = [.intrinsicContentSize]
        hostingView.frame = NSRect(origin: .zero, size: contentSize)
        panel.contentView = hostingView

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            // Delivery is on OperationQueue.main. Hide before another status click can reopen the panel.
            MainActor.assumeIsolated { self?.hide() }
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
    }

    func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard isVisible else { return event }
        // Preserve marked text while the input method is composing.
        let isComposing = (panel.firstResponder as? NSTextView)?.hasMarkedText() ?? false
        switch Self.action(
            forKeyCode: event.keyCode,
            flags: event.modifierFlags,
            characters: event.charactersIgnoringModifiers,
            isComposing: isComposing
        ) {
        case .up: onUp?()
        case .down: onDown?()
        case .enter: onEnter?()
        case .commandEnter: onCommandEnter?()
        case .quickFill(let index): onQuickFill?(index)
        case .escape: onEscape?()
        case .passThrough: return event
        }
        return nil
    }

    /// Pure key mapping so the panel's shortcuts are testable without events.
    nonisolated static func action(
        forKeyCode keyCode: UInt16,
        flags: NSEvent.ModifierFlags,
        characters: String?,
        isComposing: Bool
    ) -> PanelKeyAction {
        guard !isComposing else { return .passThrough }

        let flags = flags.intersection([.command, .option, .control, .shift])
        // Some layouts need Shift to type a digit; Shift is part of the character.
        if flags == .command || flags == [.command, .shift] {
            if flags == .command, keyCode == 36 || keyCode == 76 { return .commandEnter }
            if let character = characters?.first,
                let digit = character.wholeNumberValue,
                (1...9).contains(digit)
            {
                return .quickFill(digit - 1)
            }
        }

        // Modified arrows/Esc/Enter belong to text editing (⌘↑ to the start of
        // the query, ⇧↓ to select, ⌥Esc to close a completion) and must reach
        // the search field instead of moving the panel selection.
        guard flags.isEmpty else { return .passThrough }
        switch keyCode {
        case 53: return .escape
        case 125: return .down
        case 126: return .up
        case 36, 76: return .enter  // Return / keypad Enter
        default: return .passThrough
        }
    }

    var isVisible: Bool { presentation.isVisible(panel) }

    isolated deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
    }

    /// Guards against immediately reopening after a click on the status item
    /// resigned the panel's key status.
    var canReopenNow: Bool { Date().timeIntervalSince(lastHiddenAt) > 0.25 }

    func show(relativeTo button: NSStatusBarButton?, at pointer: NSPoint? = nil) {
        let buttonWindow = button?.window
        let buttonRect = button.flatMap { button in
            buttonWindow.map { window in
                window.convertToScreen(button.convert(button.bounds, to: nil))
            }
        }
        let screen =
            pointer.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
            ?? buttonWindow?.screen
            ?? NSScreen.main
        if let content = panel.contentView { panel.fitContent(content.fittingSize) }
        if let origin = Self.origin(
            panelSize: panel.frame.size,
            buttonRect: buttonRect,
            pointer: pointer,
            visibleFrame: screen?.visibleFrame
        ) {
            panel.setFrameOrigin(origin)
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = reduceMotion ? 1 : 0
        presentation.show(panel)
        if !reduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
        NotificationCenter.default.post(name: .peekDidShow, object: nil)
    }

    /// Anchors under the status item, or near the pointer, then clamps on screen.
    nonisolated static func origin(
        panelSize: NSSize,
        buttonRect: NSRect?,
        pointer: NSPoint?,
        visibleFrame: NSRect?
    ) -> NSPoint? {
        var x: CGFloat
        var y: CGFloat
        if let pointer {
            x = pointer.x - panelSize.width / 2
            y = pointer.y - panelSize.height - 10
        } else if let buttonRect {
            x = buttonRect.midX - panelSize.width / 2
            y = buttonRect.minY - 6 - panelSize.height
        } else {
            return nil
        }
        if let visibleFrame {
            if let pointer, y < visibleFrame.minY + 8 {
                // Not enough room below the pointer; flip above it.
                y = pointer.y + 10
            }
            x = min(max(x, visibleFrame.minX + 8), visibleFrame.maxX - panelSize.width - 8)
            y = min(max(y, visibleFrame.minY + 8), visibleFrame.maxY - panelSize.height - 8)
        }
        return NSPoint(x: x, y: y)
    }

    func hide() {
        guard isVisible else { return }
        lastHiddenAt = Date()
        presentation.hide(panel)
        panel.alphaValue = 1
    }
}

extension Notification.Name {
    static let peekDidShow = Notification.Name("QuickReplyPeekDidShow")
}
