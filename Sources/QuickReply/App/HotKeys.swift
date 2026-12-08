import Foundation
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Global shortcut that toggles the peek panel.
    static let togglePeek = Self("togglePeek")
}

enum HotKeys {
    /// Installs the default ⌥⌘Space shortcut on first launch only.
    /// Afterwards the user's choice (including "no shortcut") is respected.
    static func installDefaultIfNeeded(defaults: UserDefaults = .standard) {
        let flagKey = "didInstallDefaultHotKey"
        guard !defaults.bool(forKey: flagKey) else { return }
        defaults.set(true, forKey: flagKey)
        if KeyboardShortcuts.getShortcut(for: .togglePeek) == nil {
            KeyboardShortcuts.setShortcut(.init(.space, modifiers: [.option, .command]), for: .togglePeek)
        }
    }
}
