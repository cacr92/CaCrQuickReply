import CombineSchedulers
import Foundation
import QuickReplyCore
import Testing

@testable import QuickReply

struct SettingsStoreTests {
    @Test(arguments: [ScreenshotText.Mode.automatic, .quick, .detailed])
    func screenshotTextModeSurvivesRelaunchAndFallsBackForUnknownValues(_ mode: ScreenshotText.Mode) {
        let defaults = TestSupport.makeDefaults()
        let settings = SettingsStore(defaults: defaults)
        #expect(settings.screenshotTextMode == .automatic)
        settings.screenshotTextMode = .quick
        settings.screenshotTextMode = mode
        #expect(SettingsStore(defaults: defaults).screenshotTextMode == mode)
        defaults.set("unknown", forKey: "screenshotTextMode")
        #expect(SettingsStore(defaults: defaults).screenshotTextMode == .automatic)
    }

    @Test(arguments: [ClipboardCommand.fiveMinutes, .fifteenMinutes, .oneHour])
    func clipboardPauseResumesOnceAndSurvivesRelaunch(_ command: ClipboardCommand) {
        let defaults = TestSupport.makeDefaults()
        let queue = DispatchQueue.test
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let seconds = command == .fiveMinutes ? 300 : (command == .fifteenMinutes ? 900 : 3600)
        do {
            let settings = SettingsStore(defaults: defaults, scheduler: queue.eraseToAnyScheduler(), now: { clock })
            #expect(!settings.clipboardPlainTextOnly && settings.skipSensitiveCopies)
            settings.performClipboardCommand(.ignore)
            settings.performClipboardCommand(.plainText)
            settings.performClipboardCommand(.sensitive)
            settings.performClipboardCommand(command)
            #expect(settings.clipboardHistoryPaused)
            #expect(settings.clipboardPauseUntil == clock.addingTimeInterval(Double(seconds)))
            #expect(settings.clipboardStatus.contains("暂停至"))
            #expect(settings.clipboardCommands.flatMap { $0 }.contains(.resume))
        }
        clock.addTimeInterval(20)
        let restored = SettingsStore(defaults: defaults, scheduler: queue.eraseToAnyScheduler(), now: { clock })
        #expect(restored.clipboardHistoryPaused && restored.clipboardPlainTextOnly && !restored.skipSensitiveCopies)
        #expect(!restored.ignoreNextCopy)
        queue.advance(by: .seconds(seconds - 21))
        #expect(restored.clipboardHistoryPaused)
        queue.advance(by: .seconds(1))
        #expect(!restored.clipboardHistoryPaused && restored.clipboardPauseUntil == nil)
        #expect(defaults.object(forKey: "clipboardPauseUntil") == nil)
        #expect(!SettingsStore(defaults: defaults).clipboardHistoryPaused)
    }

    @Test func clipboardPauseCanBeReplacedCancelledOrExpiredDuringSleep() {
        let defaults = TestSupport.makeDefaults()
        let queue = DispatchQueue.test
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let settings = SettingsStore(defaults: defaults, scheduler: queue.eraseToAnyScheduler(), now: { clock })
        settings.performClipboardCommand(.fiveMinutes)
        settings.performClipboardCommand(.oneHour)
        queue.advance(by: .seconds(301))
        #expect(settings.clipboardHistoryPaused)
        settings.performClipboardCommand(.resume)
        settings.clipboardHistoryPaused = true
        queue.advance(by: .seconds(7200))
        #expect(settings.clipboardHistoryPaused && settings.clipboardPauseUntil == nil)
        settings.performClipboardCommand(.fiveMinutes)
        clock.addTimeInterval(301)
        settings.refreshClipboardDeadline()
        #expect(!settings.clipboardHistoryPaused && settings.clipboardPauseUntil == nil)
        settings.performClipboardCommand(.fifteenMinutes)
        clock.addTimeInterval(900)
        let restored = SettingsStore(defaults: defaults, scheduler: queue.eraseToAnyScheduler(), now: { clock })
        #expect(!restored.clipboardHistoryPaused && restored.clipboardPauseUntil == nil)
    }

    @Test func applicationRulesAreScopedAndRestoredIndividually() {
        let defaults = TestSupport.makeDefaults()
        let settings = SettingsStore(defaults: defaults)
        var rule = ApplicationRule()
        rule.returnPolicy = .never
        rule.blockShortcuts = true
        rule.excludeFromHistory = true
        settings.setRule(rule, for: "com.example.mail")
        settings.setRule(rule, for: "")
        let restored = SettingsStore(defaults: defaults)
        #expect(restored.applicationRules == ["com.example.mail": rule])
        restored.setRule(rule, for: "com.example.chat")
        restored.setRule(ApplicationRule(), for: "com.example.mail")
        #expect(SettingsStore(defaults: defaults).applicationRules == ["com.example.chat": rule])
        defaults.set(Data([1, 2]), forKey: "applicationRules")
        #expect(SettingsStore(defaults: defaults).applicationRules.isEmpty)
    }

    @Test func styleWritesOnlyChangedKeysAndPreservesExternalUpdates() throws {
        let suite = "SettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        defaults.set(true, forKey: "clipboardHistoryPaused")
        settings.updateAnnotationStyle(StrokeStyle(color: .blue))
        #expect(defaults.bool(forKey: "clipboardHistoryPaused"))
        #expect(defaults.string(forKey: "annotationColor") == AnnotationColor.blue.rawValue)
        #expect(defaults.object(forKey: "annotationPattern") == nil)
        #expect(defaults.object(forKey: "panelPosition") == nil)
        defaults.removeObject(forKey: "annotationColor")
        settings.updateAnnotationStyle(settings.annotationStyle)
        #expect(defaults.object(forKey: "annotationColor") == nil)
        settings.appTheme = .dark
        #expect(defaults.bool(forKey: "clipboardHistoryPaused"))
    }

    @Test func readsDefaults() {
        let store = SettingsStore(defaults: TestSupport.makeDefaults())
        #expect(store.pressEnterByDefault == false)
        #expect(store.hotKeyTrigger == .shortcut)
        #expect(store.doubleTapModifier == .control)
        #expect(store.clipboardHistoryPaused == false)
        #expect(store.panelPosition == .statusBar)
        #expect(store.appTheme == .system)
        #expect(store.allowURLFill == false)
        #expect(store.peekFilterOrder == [])
        #expect(store.annotationColor == .red)
        #expect(store.annotationLineWidth == 3)
        #expect(store.annotationPattern == .solid)
        #expect(store.annotationArrowHead == .standard)
    }

    @Test func updateAnnotationStyleClampsLineWidthAndPersists() {
        let defaults = TestSupport.makeDefaults()
        let store = SettingsStore(defaults: defaults)

        store.updateAnnotationStyle(
            StrokeStyle(color: .blue, lineWidth: 20, pattern: .dashed, arrowHead: .filled))
        #expect(store.annotationColor == .blue)
        #expect(abs(store.annotationLineWidth - 12) < 0.0001)
        #expect(store.annotationPattern == .dashed)
        #expect(store.annotationArrowHead == .filled)

        store.updateAnnotationStyle(
            StrokeStyle(color: .green, lineWidth: 0, pattern: .dotted, arrowHead: .double))
        #expect(store.annotationColor == .green)
        #expect(abs(store.annotationLineWidth - 1) < 0.0001)
        #expect(store.annotationPattern == .dotted)
        #expect(store.annotationArrowHead == .double)

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.annotationStyle == store.annotationStyle)
    }

    @Test func persistsChanges() {
        let suite = "com.cacr92.quickreply.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        store.pressEnterByDefault = true
        store.hotKeyTrigger = .doubleTapModifier
        store.doubleTapModifier = .option
        store.clipboardHistoryPaused = true
        store.panelPosition = .mouse
        store.appTheme = .dark
        store.allowURLFill = true
        store.peekFilterOrder = ["clipboard", "all", "group:工作"]
        store.annotationColor = .blue
        store.annotationLineWidth = 7
        store.annotationPattern = .dashed
        store.annotationArrowHead = .double

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.pressEnterByDefault == true)
        #expect(reloaded.hotKeyTrigger == .doubleTapModifier)
        #expect(reloaded.doubleTapModifier == .option)
        #expect(reloaded.clipboardHistoryPaused == true)
        #expect(reloaded.panelPosition == .mouse)
        #expect(reloaded.appTheme == .dark)
        #expect(reloaded.allowURLFill == true)
        #expect(reloaded.peekFilterOrder == ["clipboard", "all", "group:工作"])
        #expect(reloaded.annotationColor == .blue)
        #expect(reloaded.annotationLineWidth == 7)
        #expect(reloaded.annotationPattern == .dashed)
        #expect(reloaded.annotationArrowHead == .double)
    }

    @Test func invalidStoredValuesFallBackToDefaults() {
        let suite = "com.cacr92.quickreply.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("nonsense", forKey: "hotKeyTrigger")
        defaults.set("nonsense", forKey: "doubleTapModifier")
        defaults.set("nonsense", forKey: "appTheme")
        defaults.set("not-a-color", forKey: "annotationColor")
        defaults.set(99.0, forKey: "annotationLineWidth")

        let store = SettingsStore(defaults: defaults)
        #expect(store.hotKeyTrigger == .shortcut)
        #expect(store.doubleTapModifier == .control)
        #expect(store.appTheme == .system)
        #expect(store.annotationColor == .red)
        #expect(store.annotationLineWidth == 12)
    }
}
