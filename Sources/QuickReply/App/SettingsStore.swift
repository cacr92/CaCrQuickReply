import Combine
import Foundation
import QuickReplyCore

final class SettingsStore: ObservableObject {
    @Published var pressEnterByDefault: Bool { didSet { persist() } }
    @Published var restoreClipboard: Bool { didSet { persist() } }
    @Published var restoreDelay: Double { didSet { persist() } }
    @Published var hotKeyTrigger: HotKeyTrigger { didSet { persist() } }
    @Published var doubleTapModifier: DoubleTapDetector.Modifier { didSet { persist() } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pressEnterByDefault = defaults.bool(forKey: "pressEnterByDefault")
        restoreClipboard = defaults.object(forKey: "restoreClipboard") as? Bool ?? true
        restoreDelay = defaults.object(forKey: "restoreDelay") as? Double ?? 0.25
        hotKeyTrigger = defaults.string(forKey: "hotKeyTrigger").flatMap(HotKeyTrigger.init(rawValue:)) ?? .shortcut
        doubleTapModifier =
            defaults.string(forKey: "doubleTapModifier").flatMap(DoubleTapDetector.Modifier.init(rawValue:)) ?? .control
    }

    private func persist() {
        defaults.set(pressEnterByDefault, forKey: "pressEnterByDefault")
        defaults.set(restoreClipboard, forKey: "restoreClipboard")
        defaults.set(restoreDelay, forKey: "restoreDelay")
        defaults.set(hotKeyTrigger.rawValue, forKey: "hotKeyTrigger")
        defaults.set(doubleTapModifier.rawValue, forKey: "doubleTapModifier")
    }
}
