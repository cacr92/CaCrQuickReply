import AppKit
import Foundation
import KeyboardShortcuts
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct HotKeysTests {
    private let pasteboards = TestPasteboards()

    @Test func phraseShortcutNamesAreSafeForObservation() {
        #expect(!KeyboardShortcuts.Name.phrase(UUID()).rawValue.contains("."))
    }

    @Test func migrationPreservesUserBindingsBeforeInstallingDefaults() {
        let defaults = TestSupport.makeDefaults()
        defaults.set(true, forKey: "didInstallDefaultHotKey")
        let a = UUID()
        let b = UUID()
        let c = UUID()
        let legacy = KeyboardShortcuts.Name("phrase.\(a.uuidString)")
        let finder = KeyboardShortcuts.Shortcut(.space, modifiers: [.option, .command])
        var keys: [KeyboardShortcuts.Name: KeyboardShortcuts.Shortcut] = [
            .togglePeek: finder, legacy: HotKeys.defaultShortcut,
            .phrase(b): HotKeys.defaultScreenshotShortcut, .phrase(c): HotKeys.defaultScreenshotShortcut,
        ]
        HotKeys.prepareForLaunch(
            defaults: defaults, phraseIDs: [a, b, c], storedNames: Set(keys.keys),
            get: { keys[$0] }, set: { keys[$1] = $0 })
        #expect(keys[.togglePeek] == finder)
        #expect(keys[.screenshot] == nil)
        #expect(keys[legacy] == nil)
        #expect(keys[.phrase(a)] == HotKeys.defaultShortcut)
        #expect(keys[.phrase(b)] == HotKeys.defaultScreenshotShortcut)
        #expect(keys[.phrase(c)] == nil)
    }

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
                getShortcut: getShortcut) == "打开搜索浮层")
        #expect(
            HotKeys.shortcutConflict(
                for: taken, excluding: .screenshot, phraseIDs: [first, second],
                getShortcut: getShortcut) == "打开搜索浮层")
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
        #expect(HotKeys.validationResult(conflict: nil) == .allow)
        #expect(
            HotKeys.validationResult(conflict: "打开搜索浮层")
                == .disallow(reason: "此快捷键已用于“打开搜索浮层”，请选择其他组合键。"))
        #expect(
            HotKeys.validationResult(conflict: "另一条短语")
                == .disallow(reason: "此快捷键已用于“另一条短语”，请选择其他组合键。"))
    }

    /// Undo re-registers the deleted phrase; its stored shortcut must be
    /// enabled again instead of staying disabled until the next launch.
    @Test func reRegisteringPhraseShortcutEnablesIt() throws {
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(),
            settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation()
        )
        var enabled: [String] = []
        var installed: [Bool] = []
        var active = Set<KeyboardShortcuts.Name>()
        coordinator.enablePhraseShortcut = { enabled.append($0.rawValue) }
        coordinator.registerShortcut = { name, _ in
            installed.append(true)
            active.insert(name)
        }
        coordinator.removeShortcut = {
            installed.append(false)
            active.remove($0)
        }

        let phrase = Phrase(title: "撤销", content: "a")
        coordinator.reconcilePhraseShortcuts([phrase])
        #expect(active == [.phrase(phrase.id)])
        coordinator.reconcilePhraseShortcuts([])
        #expect(active.isEmpty)
        coordinator.reconcilePhraseShortcuts([phrase])
        #expect(active == [.phrase(phrase.id)])

        let name = KeyboardShortcuts.Name.phrase(phrase.id).rawValue
        #expect(enabled == [name, name])
        #expect(installed == [true, false, true])
    }

    @Test func registeredActionsUseTheChosenTriggerWithoutInstallingGlobalHotkeys() throws {
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(), settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(), paste: pasteboards.makePasteService(),
            presentation: TestSupport.offscreenPresentation())
        var actions: [KeyboardShortcuts.Name: () -> Void] = [:]
        var captures = 0
        coordinator.registerShortcut = { actions[$0] = $1 }
        coordinator.wireShortcutHandlers { captures += 1 }

        let toggle = try #require(actions[.togglePeek])
        let screenshot = try #require(actions[.screenshot])
        coordinator.settings.hotKeyTrigger = .doubleTapModifier
        toggle()
        #expect(!coordinator.panel.isVisible)
        coordinator.settings.hotKeyTrigger = .shortcut
        toggle()
        #expect(coordinator.panel.isVisible)
        #expect(!coordinator.panel.panel.isVisible && !coordinator.panel.panel.isKeyWindow)
        toggle()
        #expect(!coordinator.panel.isVisible)
        screenshot()
        #expect(captures == 1)
        #expect(!coordinator.doubleTapMonitor.isRunning)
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

    @Test(arguments: [NSEvent.ModifierFlags.capsLock, .function, [.capsLock, .function], []])
    func firstDoubleTapUsesFlagsAtEveryStart(_ initial: NSEvent.ModifierFlags) {
        let monitor = DoubleTapModifierMonitor(interval: 0.4)
        var flags = initial
        monitor.readModifierFlags = { flags }
        var handle: ((NSEvent) -> Void)?
        monitor.installGlobal = { handler in
            handle = handler
            return TestSupport.installLocalKeyMonitor(handler)
        }
        var fired: [DoubleTapDetector.Modifier] = []
        monitor.onDoubleTap = { fired.append($0) }
        defer { monitor.stop() }
        func tap(_ time: TimeInterval) {
            handle?(TestSupport.keyEvent(59, modifiers: flags.union(.control), type: .flagsChanged, timestamp: time))
            handle?(TestSupport.keyEvent(59, modifiers: flags, type: .flagsChanged, timestamp: time + 0.05))
        }
        monitor.start()
        tap(2)
        tap(2.1)
        #expect(fired == [.control])
        monitor.stop()
        flags.formSymmetricDifference(.capsLock)
        monitor.start()
        tap(3)
        tap(3.1)
        #expect(fired == [.control, .control])
        tap(4)
        flags.formSymmetricDifference(.capsLock)
        handle?(TestSupport.keyEvent(57, modifiers: flags, type: .flagsChanged, timestamp: 4.08))
        tap(4.1)
        #expect(fired == [.control, .control])
        tap(4.2)
        #expect(fired == [.control, .control, .control])
    }

    @Test func modifierShortcutWaitsForReleaseAndResetsAcrossRestart() {
        let monitor = DoubleTapModifierMonitor(interval: 0.4)
        monitor.readModifierFlags = { [] }
        var handle: ((NSEvent) -> Void)?
        monitor.installGlobal = { handler in
            handle = handler
            return TestSupport.installLocalKeyMonitor(handler)
        }
        var fired = 0
        monitor.onDoubleTap = { _ in fired += 1 }
        monitor.start()
        defer { monitor.stop() }
        func press(_ time: TimeInterval, down: Bool) {
            handle?(TestSupport.keyEvent(55, modifiers: down ? [.command] : [], type: .flagsChanged, timestamp: time))
        }
        press(0, down: true)
        press(0.05, down: false)
        press(0.1, down: true)
        handle?(TestSupport.keyEvent(8, characters: "c", modifiers: [.command], timestamp: 0.12))
        press(0.15, down: false)
        #expect(fired == 0)
        press(0.2, down: true)
        press(0.25, down: false)
        monitor.stop()
        monitor.start()
        press(0.3, down: true)
        press(0.35, down: false)
        press(0.4, down: true)
        #expect(fired == 0)
        press(0.45, down: false)
        #expect(fired == 1)
    }

    @Test func startingTwiceKeepsOneMonitorPair() {
        _ = NSApplication.shared
        let monitor = DoubleTapModifierMonitor()
        monitor.readModifierFlags = { [] }
        monitor.installGlobal = TestSupport.installLocalKeyMonitor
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

    @Test func doubleTapNeverInstallsGlobalListenersDuringUITests() {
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
            !Coordinator.shouldStartDoubleTap(
                uiTestMode: true,
                hasAccess: {
                    Issue.record("Unexpected preflight")
                    return true
                },
                requestAccess: {
                    Issue.record("Unexpected request")
                    return true
                }
            ))
    }

    @Test func doubleTapResumesOnlyWhenStoppedAndAllowed() {
        #expect(
            !Coordinator.shouldResumeDoubleTap(
                trigger: .shortcut, isRunning: false, uiTestMode: true, ensureAccess: { false }))
        #expect(
            !Coordinator.shouldResumeDoubleTap(
                trigger: .doubleTapModifier, isRunning: true, uiTestMode: true,
                ensureAccess: { false }))
        #expect(
            !Coordinator.shouldResumeDoubleTap(
                trigger: .doubleTapModifier, isRunning: false, uiTestMode: true,
                ensureAccess: {
                    Issue.record("Unexpected access check")
                    return true
                }))

        var checked = false
        #expect(
            !Coordinator.shouldResumeDoubleTap(
                trigger: .doubleTapModifier, isRunning: false, uiTestMode: false,
                ensureAccess: {
                    checked = true
                    return false
                }))
        #expect(checked, "a fresh grant must be checked instead of trusting preflight")
        #expect(
            Coordinator.shouldResumeDoubleTap(
                trigger: .doubleTapModifier, isRunning: false, uiTestMode: false,
                ensureAccess: { true }))
    }

    /// The settings guide sends the user to System Settings; when the grant
    /// lands, becoming active again must start the monitor without a toggle.
    @Test func activationResumesTheDoubleTapMonitorAfterTheGrant() throws {
        _ = NSApplication.shared
        let coordinator = Coordinator(
            store: try TestSupport.makeStore(),
            settings: TestSupport.makeSettings(),
            history: pasteboards.makeHistory(),
            paste: pasteboards.makePasteService(), presentation: TestSupport.offscreenPresentation()
        )
        coordinator.doubleTapMonitor.installGlobal = TestSupport.installLocalKeyMonitor
        coordinator.doubleTapMonitor.readModifierFlags = { [] }
        defer { coordinator.doubleTapMonitor.stop() }
        coordinator.settings.hotKeyTrigger = .doubleTapModifier
        coordinator.ensureDoubleTapAccess = { false }

        coordinator.resumeDoubleTapMonitorIfNeeded()
        #expect(!coordinator.doubleTapMonitor.isRunning, "no grant yet leaves it stopped")

        coordinator.ensureDoubleTapAccess = { true }
        coordinator.resumeDoubleTapMonitorIfNeeded()
        #expect(coordinator.doubleTapMonitor.isRunning)

        coordinator.resumeDoubleTapMonitorIfNeeded()
        #expect(
            coordinator.doubleTapMonitor.installedEventMonitorCount == 2,
            "resuming an already running monitor must not stack another pair")
    }
}
