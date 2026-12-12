import Foundation
import KeyboardShortcuts
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct HotKeysTests {
    private func makeDefaults() -> UserDefaults {
        UserDefaults(suiteName: "com.cacr92.quickreply.tests.\(UUID().uuidString)")!
    }

    @Test func installsDefaultOnFirstLaunch() {
        let defaults = makeDefaults()
        var shortcut: KeyboardShortcuts.Shortcut?
        HotKeys.installDefaultIfNeeded(defaults: defaults, getShortcut: { shortcut }, setShortcut: { shortcut = $0 })
        #expect(shortcut == HotKeys.defaultShortcut)
    }

    @Test func keepsExistingShortcutOnFirstLaunch() {
        let defaults = makeDefaults()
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
        let defaults = makeDefaults()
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

    @Test func installsDefaultScreenshotShortcutOnce() {
        let defaults = makeDefaults()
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
        let defaults = makeDefaults()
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
