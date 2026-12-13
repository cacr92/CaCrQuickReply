import AppKit
import Foundation
import KeyboardShortcuts
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct HotKeysTests {
    @Test func installsDefaultOnFirstLaunch() {
        let defaults = TestSupport.makeDefaults()
        var shortcut: KeyboardShortcuts.Shortcut?
        HotKeys.installDefaultIfNeeded(defaults: defaults, getShortcut: { shortcut }, setShortcut: { shortcut = $0 })
        #expect(shortcut == HotKeys.defaultShortcut)
    }

    @Test func keepsExistingShortcutOnFirstLaunch() {
        let defaults = TestSupport.makeDefaults()
        let custom = KeyboardShortcuts.Shortcut(.k, modifiers: [.option, .command])
        var shortcut: KeyboardShortcuts.Shortcut? = custom
        HotKeys.installDefaultIfNeeded(defaults: defaults, getShortcut: { shortcut }, setShortcut: { shortcut = $0 })
        #expect(shortcut == custom)
    }

    @Test func triggerDescriptionShowsDoubleTapModifier() {
        let settings = TestSupport.makeSettings()
        settings.hotKeyTrigger = .doubleTapModifier
        settings.doubleTapModifier = .option
        #expect(HotKeys.triggerDescription(settings: settings) == "搜索浮层（双击 ⌥）")
    }

    @Test func migratesLegacyFinderConflictOnce() {
        let defaults = TestSupport.makeDefaults()
        defaults.set(true, forKey: "didInstallDefaultHotKey")
        var shortcut: KeyboardShortcuts.Shortcut? = KeyboardShortcuts.Shortcut(.space, modifiers: [.option, .command])

        HotKeys.installDefaultIfNeeded(defaults: defaults, getShortcut: { shortcut }, setShortcut: { shortcut = $0 })
        #expect(shortcut == HotKeys.defaultShortcut)

        // A later custom choice must survive future launches.
        let custom = KeyboardShortcuts.Shortcut(.k, modifiers: [.option, .command])
        shortcut = custom
        HotKeys.installDefaultIfNeeded(defaults: defaults, getShortcut: { shortcut }, setShortcut: { shortcut = $0 })
        #expect(shortcut == custom)
    }

    @Test func firstLaunchDoesNotMigrateAUserChoiceLater() {
        let defaults = TestSupport.makeDefaults()
        var shortcut: KeyboardShortcuts.Shortcut?
        HotKeys.installDefaultIfNeeded(
            defaults: defaults, getShortcut: { shortcut }, setShortcut: { shortcut = $0 })
        #expect(shortcut == HotKeys.defaultShortcut)

        // The user deliberately picks the old Finder-conflicting combination
        // after first launch; a later launch must not rewrite it.
        let legacy = KeyboardShortcuts.Shortcut(.space, modifiers: [.option, .command])
        shortcut = legacy
        HotKeys.installDefaultIfNeeded(
            defaults: defaults, getShortcut: { shortcut }, setShortcut: { shortcut = $0 })
        #expect(shortcut == legacy)
    }

    @Test func installsDefaultScreenshotShortcutOnce() {
        let defaults = TestSupport.makeDefaults()
        var shortcut: KeyboardShortcuts.Shortcut?
        HotKeys.installScreenshotDefaultIfNeeded(
            defaults: defaults,
            getShortcut: { shortcut },
            setShortcut: { shortcut = $0 }
        )
        #expect(shortcut == HotKeys.defaultScreenshotShortcut)

        // A user-cleared shortcut must not be re-installed on later launches.
        shortcut = nil
        HotKeys.installScreenshotDefaultIfNeeded(
            defaults: defaults,
            getShortcut: { shortcut },
            setShortcut: { shortcut = $0 }
        )
        #expect(shortcut == nil)
    }

    @Test func keepsCustomScreenshotShortcut() {
        let defaults = TestSupport.makeDefaults()
        let custom = KeyboardShortcuts.Shortcut(.j, modifiers: [.option, .command])
        var shortcut: KeyboardShortcuts.Shortcut? = custom
        HotKeys.installScreenshotDefaultIfNeeded(
            defaults: defaults,
            getShortcut: { shortcut },
            setShortcut: { shortcut = $0 }
        )
        #expect(shortcut == custom)
    }

    @Test func rejectsShortcutAlreadyUsedByAnotherAction() {
        let first = UUID()
        let second = UUID()
        let taken = KeyboardShortcuts.Shortcut(.k, modifiers: [.command, .option])
        var stored: [String: KeyboardShortcuts.Shortcut] = [
            KeyboardShortcuts.Name.togglePeek.rawValue: taken,
            KeyboardShortcuts.Name.phrase(second).rawValue: taken,
        ]
        let getShortcut: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = {
            stored[$0.rawValue]
        }

        #expect(
            HotKeys.shortcutConflict(
                for: taken, excluding: .phrase(first), phraseIDs: [first, second],
                getShortcut: getShortcut) == "唤起搜索浮层")
        #expect(
            HotKeys.shortcutConflict(
                for: taken, excluding: .screenshot, phraseIDs: [first, second],
                getShortcut: getShortcut) == "唤起搜索浮层")
        // The recorded name itself is never reported as its own conflict.
        stored = [KeyboardShortcuts.Name.phrase(first).rawValue: taken]
        #expect(
            HotKeys.shortcutConflict(
                for: taken, excluding: .phrase(first), phraseIDs: [first, second],
                getShortcut: getShortcut) == nil)
        stored = [KeyboardShortcuts.Name.phrase(second).rawValue: taken]
        #expect(
            HotKeys.shortcutConflict(
                for: taken, excluding: .phrase(first), phraseIDs: [first, second],
                getShortcut: getShortcut) == "另一条短语")
    }

    /// Validation must reject before the recorder stores the new value; a
    /// post-save "fix" would already have overwritten the previous shortcut.
    @Test func conflictValidationDisallowsBeforeStoring() {
        #expect(SettingsView.validationResult(conflict: nil) == .allow)
        #expect(
            SettingsView.validationResult(conflict: "唤起搜索浮层")
                == .disallow(reason: "该组合键已被唤起搜索浮层使用，请换一个。"))
        #expect(ManagerView.phraseShortcutValidation(conflict: nil) == .allow)
        #expect(
            ManagerView.phraseShortcutValidation(conflict: "另一条短语")
                == .disallow(reason: "该组合键已被另一条短语使用，请换一个。"))
    }

    /// Undo re-registers the deleted phrase; its stored shortcut must be
    /// enabled again instead of staying disabled until the next launch.
    @Test func reRegisteringPhraseShortcutEnablesIt() throws {
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(),
            settings: TestSupport.makeSettings(),
            history: TestSupport.makeHistory(),
            paste: PasteService()
        )
        var enabled: [String] = []
        coordinator.enablePhraseShortcut = { enabled.append($0.rawValue) }

        let phrase = Phrase(title: "撤销", content: "a")
        coordinator.reconcilePhraseShortcuts([phrase])
        coordinator.reconcilePhraseShortcuts([])
        coordinator.reconcilePhraseShortcuts([phrase])

        let name = KeyboardShortcuts.Name.phrase(phrase.id).rawValue
        #expect(enabled == [name, name])
    }

    @Test func reconcilesDeletedPhraseShortcuts() {
        let kept = Phrase(title: "保留", content: "a")
        let deleted = Phrase(title: "删除", content: "b")
        let stale = Coordinator.removedShortcutIDs(
            registered: [kept.id, deleted.id],
            phrases: [kept]
        )
        #expect(stale == [deleted.id])
    }

    @Test func capsLockAndFunctionChangesCancelPendingTaps() {
        #expect(
            !DoubleTapModifierMonitor.flagsRequireReset(
                capsLock: true, functionKey: false,
                previousCapsLock: true, previousFunctionKey: false))
        #expect(
            DoubleTapModifierMonitor.flagsRequireReset(
                capsLock: true, functionKey: false,
                previousCapsLock: false, previousFunctionKey: false))
        #expect(
            DoubleTapModifierMonitor.flagsRequireReset(
                capsLock: false, functionKey: true,
                previousCapsLock: false, previousFunctionKey: false))
    }

    @Test func startingTwiceKeepsOneMonitorPair() {
        _ = NSApplication.shared
        let monitor = DoubleTapModifierMonitor()
        monitor.start()
        #expect(monitor.installedEventMonitorCount == 2)
        monitor.start()
        #expect(
            monitor.installedEventMonitorCount == 2,
            "a repeated start must replace monitors instead of stacking a second pair")
        monitor.stop()
        #expect(monitor.installedEventMonitorCount == 0)
        // Grant/revoke cycles may call stop twice; it must stay a no-op.
        monitor.stop()
        #expect(monitor.installedEventMonitorCount == 0)
    }

    @Test func doubleTapStartsOnlyWithAccessibilityOrUITestMode() {
        var requested = false
        #expect(
            !Coordinator.shouldStartDoubleTap(
                uiTestMode: false,
                hasAccess: { false },
                requestAccess: {
                    requested = true
                    return false
                }
            ))
        #expect(requested)
        #expect(
            Coordinator.shouldStartDoubleTap(
                uiTestMode: false,
                hasAccess: { true },
                requestAccess: { false }
            ))
        #expect(
            Coordinator.shouldStartDoubleTap(
                uiTestMode: true,
                hasAccess: { false },
                requestAccess: { false }
            ))
    }
}
