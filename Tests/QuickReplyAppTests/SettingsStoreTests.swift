import Foundation
import Testing

@testable import QuickReply

struct SettingsStoreTests {
    @Test func readsDefaults() {
        let store = SettingsStore(defaults: TestSupport.makeDefaults())
        #expect(store.restoreClipboard == true)
        #expect(store.pressEnterByDefault == false)
        #expect(abs(store.restoreDelay - 0.25) < 0.0001)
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

    @Test func restoreDelayIsClampedToTheSliderRange() {
        let suite = "com.cacr92.quickreply.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(0.05, forKey: "restoreDelay")
        let low = SettingsStore(defaults: defaults)
        #expect(abs(low.restoreDelay - 0.15) < 0.0001)

        defaults.set(1.5, forKey: "restoreDelay")
        let high = SettingsStore(defaults: defaults)
        #expect(abs(high.restoreDelay - 0.6) < 0.0001)
    }

    @Test func persistsChanges() {
        let suite = "com.cacr92.quickreply.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        store.restoreClipboard = false
        store.pressEnterByDefault = true
        store.restoreDelay = 0.4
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
        #expect(reloaded.restoreClipboard == false)
        #expect(reloaded.pressEnterByDefault == true)
        #expect(abs(reloaded.restoreDelay - 0.4) < 0.0001)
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
