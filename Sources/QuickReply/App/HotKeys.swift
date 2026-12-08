import Foundation
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Global shortcut that toggles the peek panel.
    static let togglePeek = Self("togglePeek")
}

enum HotKeys {
    /// ⌥⌘Space is also Finder's "Search This Mac", so the default is ⌃⌥Space.
    static let defaultShortcut = KeyboardShortcuts.Shortcut(.space, modifiers: [.control, .option])
    private static let legacyDefaultShortcut = KeyboardShortcuts.Shortcut(.space, modifiers: [.option, .command])

    /// Installs the default shortcut on first launch and moves the old
    /// Finder-conflicting default once. A user's custom shortcut is never overridden.
    static func installDefaultIfNeeded(
        defaults: UserDefaults = .standard,
        getShortcut: () -> KeyboardShortcuts.Shortcut? = { KeyboardShortcuts.getShortcut(for: .togglePeek) },
        setShortcut: (KeyboardShortcuts.Shortcut?) -> Void = { KeyboardShortcuts.setShortcut($0, for: .togglePeek) }
    ) {
        let flagKey = "didInstallDefaultHotKey"
        if !defaults.bool(forKey: flagKey) {
            defaults.set(true, forKey: flagKey)
            if getShortcut() == nil {
                setShortcut(defaultShortcut)
            }
            return
        }

        let migrationKey = "didMigrateHotKeyFromFinderConflict"
        guard !defaults.bool(forKey: migrationKey) else { return }
        defaults.set(true, forKey: migrationKey)
        if getShortcut() == legacyDefaultShortcut {
            setShortcut(defaultShortcut)
        }
    }
}
