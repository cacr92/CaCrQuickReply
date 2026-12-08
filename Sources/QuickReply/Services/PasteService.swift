import AppKit
import CoreGraphics
import QuickReplyCore

/// Fills text into whatever input has focus by temporarily replacing the
/// clipboard with the text and simulating ⌘V, then restoring the clipboard.
final class PasteService {
    var onPasteBlocked: (() -> Void)?
    var onWillWritePasteboard: (() -> Void)?

    var hasPostEventAccess: Bool { CGPreflightPostEventAccess() }

    func fill(_ text: String, pressEnter: Bool, restoreClipboard: Bool, restoreDelay: TimeInterval) {
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            onPasteBlocked?()
            return
        }
        onWillWritePasteboard?()

        let pasteboard = NSPasteboard.general
        let backup = restoreClipboard ? PasteboardBackup.capture(from: pasteboard) : nil

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        postKey(9, flags: .maskCommand)  // ⌘V

        var totalDelay = max(restoreDelay, 0.15)
        if pressEnter {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
                self?.postKey(36, flags: [])  // Return
            }
            totalDelay += 0.06
        }
        if let backup {
            DispatchQueue.main.asyncAfter(deadline: .now() + totalDelay) {
                backup.restore(to: pasteboard)
            }
        }
    }

    private func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true)
        down?.flags = flags
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
