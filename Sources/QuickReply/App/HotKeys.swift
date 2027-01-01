import AppKit
import Foundation
import KeyboardShortcuts
import QuickReplyCore

extension KeyboardShortcuts.Name {
    /// Global shortcut that toggles the peek panel.
    static let togglePeek = Self("togglePeek")

    /// Global shortcut that starts an area screenshot.
    static let screenshot = Self("screenshot")

    /// Per-phrase shortcut, stored by KeyboardShortcuts under a stable name.
    static func phrase(_ id: UUID) -> Self {
        Self("phrase_\(id.uuidString)")
    }
}

/// How the peek panel is summoned. The combo recorder and modifier taps are
/// mutually exclusive so the two never compete for the same keys.
enum HotKeyTrigger: String {
    case shortcut
    case doubleTapModifier
}

extension DoubleTapDetector.Modifier {
    var symbol: String {
        switch self {
        case .control: return "⌃"
        case .option: return "⌥"
        case .shift: return "⇧"
        case .command: return "⌘"
        }
    }

    var displayName: String {
        switch self {
        case .control: return "Control"
        case .option: return "Option"
        case .shift: return "Shift"
        case .command: return "Command"
        }
    }

    fileprivate var eventFlag: NSEvent.ModifierFlags {
        switch self {
        case .control: return .control
        case .option: return .option
        case .shift: return .shift
        case .command: return .command
        }
    }
}

/// Watches modifier flags app-wide. Hand-rolled because KeyboardShortcuts can
/// only register key combinations; no maintained library covers modifier-only taps.
final class DoubleTapModifierMonitor {
    var onDoubleTap: ((DoubleTapDetector.Modifier) -> Void)?

    private var detector = DoubleTapDetector()
    var readModifierFlags: () -> NSEvent.ModifierFlags = { NSEvent.modifierFlags }
    var installGlobal: (@escaping (NSEvent) -> Void) -> Any? = { handler in
        NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown], handler: handler)
    }
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var capsLock = false
    private var functionKey = false

    /// Active event monitors; tests assert `start()` replaces instead of
    /// stacking and `stop()` leaves nothing behind.
    var installedEventMonitorCount: Int {
        (globalMonitor == nil ? 0 : 1) + (localMonitor == nil ? 0 : 1)
    }

    /// False after a start that lacked accessibility, so the coordinator can
    /// retry once the grant lands.
    var isRunning: Bool { globalMonitor != nil }

    init(interval: TimeInterval = NSEvent.doubleClickInterval) {
        detector.interval = interval
    }

    func start() {
        guard globalMonitor == nil else { return }
        detector.reset()
        let flags = readModifierFlags()
        capsLock = flags.contains(.capsLock)
        functionKey = flags.contains(.function)
        // A start without accessibility can leave the local monitor installed;
        // replace it instead of stacking a second one after the grant.
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        // Global covers other apps; local covers our own nonactivating panel.
        globalMonitor = installGlobal { [weak self] event in
            self?.handle(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    func stop() {
        detector.reset()
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    deinit { stop() }

    private func handle(_ event: NSEvent) {
        guard event.type == .flagsChanged else {
            detector.invalidatePendingTap()
            return
        }
        let isCapsLock = event.modifierFlags.contains(.capsLock)
        let isFunction = event.modifierFlags.contains(.function)
        if Self.flagsRequireReset(
            capsLock: isCapsLock,
            functionKey: isFunction,
            previousCapsLock: capsLock,
            previousFunctionKey: functionKey
        ) {
            capsLock = isCapsLock
            functionKey = isFunction
            detector.reset()
            return
        }
        let down = Set(DoubleTapDetector.Modifier.allCases.filter { event.modifierFlags.contains($0.eventFlag) })
        if let modifier = detector.handle(modifiersDown: down, at: event.timestamp) {
            onDoubleTap?(modifier)
        }
    }

    /// Caps Lock and Fn are not tracked as double-tap modifiers, but pressing
    /// either while a tap is pending must cancel it like any other interruption.
    static func flagsRequireReset(
        capsLock: Bool,
        functionKey: Bool,
        previousCapsLock: Bool,
        previousFunctionKey: Bool
    ) -> Bool {
        capsLock != previousCapsLock || functionKey != previousFunctionKey
    }
}

enum HotKeys {
    /// ⌥⌘Space is also Finder's "Search This Mac", so the default is ⌃⌥Space.
    static let defaultShortcut = KeyboardShortcuts.Shortcut(.space, modifiers: [.control, .option])
    private static let legacyDefaultShortcut = KeyboardShortcuts.Shortcut(.space, modifiers: [.option, .command])

    /// ⌃⌥X is free on a stock macOS and mirrors the screenshot mnemonic.
    static let defaultScreenshotShortcut = KeyboardShortcuts.Shortcut(.x, modifiers: [.control, .option])

    /// Installs the default screenshot shortcut once; a user's custom choice is
    /// never overridden. Separate from the peek shortcut so each can be cleared.
    static func installScreenshotDefaultIfNeeded(
        defaults: UserDefaults = .standard,
        getShortcut: () -> KeyboardShortcuts.Shortcut? = {
            MainActor.assumeIsolated { KeyboardShortcuts.getShortcut(for: .screenshot) }
        },
        setShortcut: (KeyboardShortcuts.Shortcut?) -> Void = { shortcut in
            MainActor.assumeIsolated { KeyboardShortcuts.setShortcut(shortcut, for: .screenshot) }
        }
    ) {
        let flagKey = "didInstallDefaultScreenshotHotKey"
        guard !defaults.bool(forKey: flagKey) else { return }
        defaults.set(true, forKey: flagKey)
        if getShortcut() == nil {
            setShortcut(defaultScreenshotShortcut)
        }
    }

    /// Installs the default shortcut on first launch and moves the old
    /// Finder-conflicting default once. A user's custom shortcut is never overridden.
    static func installDefaultIfNeeded(
        defaults: UserDefaults = .standard,
        getShortcut: () -> KeyboardShortcuts.Shortcut? = {
            MainActor.assumeIsolated { KeyboardShortcuts.getShortcut(for: .togglePeek) }
        },
        setShortcut: (KeyboardShortcuts.Shortcut?) -> Void = { shortcut in
            MainActor.assumeIsolated { KeyboardShortcuts.setShortcut(shortcut, for: .togglePeek) }
        }
    ) {
        let flagKey = "didInstallDefaultHotKey"
        if !defaults.bool(forKey: flagKey) {
            defaults.set(true, forKey: flagKey)
            // Fresh installs already got the new default; the legacy migration
            // must not later overwrite a user who deliberately picks it.
            defaults.set(true, forKey: "didMigrateHotKeyFromFinderConflict")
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

    // Migrate via the library's stored names: constructing the dotted legacy
    // name would itself trigger an observation warning in KeyboardShortcuts.
    static func prepareForLaunch(
        defaults: UserDefaults,
        phraseIDs: [UUID],
        storedNames: Set<KeyboardShortcuts.Name>,
        get: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut?,
        set: (KeyboardShortcuts.Shortcut?, KeyboardShortcuts.Name) -> Void
    ) {
        let active = Set(phraseIDs)
        for name in storedNames where name.rawValue.hasPrefix("phrase.") {
            guard let id = UUID(uuidString: String(name.rawValue.dropFirst("phrase.".count))) else { continue }
            if active.contains(id), get(.phrase(id)) == nil, let saved = get(name) {
                set(saved, .phrase(id))
            }
            set(nil, name)
        }

        // Never replace a user's binding to make room for a new default.
        func assignIfFree(_ key: KeyboardShortcuts.Shortcut?, to name: KeyboardShortcuts.Name) {
            guard let key, shortcutConflict(for: key, excluding: name, phraseIDs: phraseIDs, getShortcut: get) == nil
            else { return }
            set(key, name)
        }
        installDefaultIfNeeded(
            defaults: defaults, getShortcut: { get(.togglePeek) },
            setShortcut: { assignIfFree($0, to: .togglePeek) })
        installScreenshotDefaultIfNeeded(
            defaults: defaults, getShortcut: { get(.screenshot) },
            setShortcut: { assignIfFree($0, to: .screenshot) })

        // Older releases could register the same combo for several actions.
        var taken = Set<KeyboardShortcuts.Shortcut>()
        for name in [KeyboardShortcuts.Name.togglePeek, .screenshot] + phraseIDs.map(KeyboardShortcuts.Name.phrase) {
            if let key = get(name), !taken.insert(key).inserted { set(nil, name) }
        }
    }

    static func validationResult(
        conflict owner: String?
    ) -> KeyboardShortcuts.ValidationResult {
        guard let owner else { return .allow }
        return .disallow(reason: "此快捷键已用于“\(owner)”，请选择其他组合键。")
    }

    /// Names the other action already using `shortcut`, or nil when it is free.
    /// KeyboardShortcuts dispatches one key press to every matching name, so a
    /// duplicate would run two fills or two screenshots at once.
    static func shortcutConflict(
        for shortcut: KeyboardShortcuts.Shortcut,
        excluding name: KeyboardShortcuts.Name,
        phraseIDs: [UUID],
        getShortcut: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = { name in
            MainActor.assumeIsolated { KeyboardShortcuts.getShortcut(for: name) }
        }
    ) -> String? {
        if name.rawValue != KeyboardShortcuts.Name.togglePeek.rawValue,
            getShortcut(.togglePeek) == shortcut
        {
            return "打开搜索浮层"
        }
        if name.rawValue != KeyboardShortcuts.Name.screenshot.rawValue,
            getShortcut(.screenshot) == shortcut
        {
            return "区域截图"
        }
        for id in phraseIDs {
            let phraseName = KeyboardShortcuts.Name.phrase(id)
            guard phraseName.rawValue != name.rawValue else { continue }
            if getShortcut(phraseName) == shortcut { return "另一条短语" }
        }
        return nil
    }

    static func triggerHint(settings: SettingsStore, shortcut: @autoclosure () -> String?) -> String? {
        switch settings.hotKeyTrigger {
        case .shortcut: return shortcut()
        case .doubleTapModifier: return "双击 \(settings.doubleTapModifier.symbol)"
        }
    }

    @MainActor
    static func triggerDescription(settings: SettingsStore) -> String {
        let hint = triggerHint(
            settings: settings, shortcut: KeyboardShortcuts.getShortcut(for: .togglePeek)?.description)
        return hint.map { "搜索浮层（\($0)）" } ?? "搜索浮层"
    }
}
