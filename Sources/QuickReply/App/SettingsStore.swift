import Foundation
import Combine

final class SettingsStore: ObservableObject {
    @Published var pressEnterByDefault: Bool { didSet { persist() } }
    @Published var restoreClipboard: Bool { didSet { persist() } }
    @Published var restoreDelay: Double { didSet { persist() } }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        pressEnterByDefault = defaults.bool(forKey: "pressEnterByDefault")
        restoreClipboard = defaults.object(forKey: "restoreClipboard") as? Bool ?? true
        restoreDelay = defaults.object(forKey: "restoreDelay") as? Double ?? 0.25
    }

    private func persist() {
        defaults.set(pressEnterByDefault, forKey: "pressEnterByDefault")
        defaults.set(restoreClipboard, forKey: "restoreClipboard")
        defaults.set(restoreDelay, forKey: "restoreDelay")
    }
}
