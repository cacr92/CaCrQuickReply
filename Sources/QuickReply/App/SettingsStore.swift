import Foundation
import Combine
import Carbon

final class SettingsStore: ObservableObject {
    @Published private(set) var hotKeyCode: UInt32
    @Published private(set) var hotKeyModifiers: UInt32
    @Published var hotKeyDisplay: String
    @Published var pressEnterByDefault: Bool { didSet { persist() } }
    @Published var restoreClipboard: Bool { didSet { persist() } }
    @Published var restoreDelay: Double { didSet { persist() } }

    private(set) var lastValidCode: UInt32
    private(set) var lastValidModifiers: UInt32
    private(set) var lastValidDisplay: String

    var onHotKeyChanged: ((UInt32, UInt32, String) -> Void)?

    private let defaults = UserDefaults.standard

    init() {
        let savedCode = UInt32(defaults.object(forKey: "hotKeyCode") as? Int ?? 49) // kVK_Space
        let savedModifiers = UInt32(defaults.object(forKey: "hotKeyModifiers") as? Int ?? Int(cmdKey | optionKey))
        let savedDisplay = defaults.string(forKey: "hotKeyDisplay") ?? "⌥⌘Space"

        hotKeyCode = savedCode
        hotKeyModifiers = savedModifiers
        hotKeyDisplay = savedDisplay
        pressEnterByDefault = defaults.bool(forKey: "pressEnterByDefault")
        restoreClipboard = defaults.object(forKey: "restoreClipboard") as? Bool ?? true
        restoreDelay = defaults.object(forKey: "restoreDelay") as? Double ?? 0.25

        lastValidCode = savedCode
        lastValidModifiers = savedModifiers
        lastValidDisplay = savedDisplay
    }

    func setHotKey(code: UInt32, modifiers: UInt32, display: String) {
        hotKeyCode = code
        hotKeyModifiers = modifiers
        hotKeyDisplay = display
        onHotKeyChanged?(code, modifiers, display)
    }

    /// Called by the coordinator after the new combination registered successfully.
    func markHotKeyValid() {
        lastValidCode = hotKeyCode
        lastValidModifiers = hotKeyModifiers
        lastValidDisplay = hotKeyDisplay
        persist()
    }

    /// Called by the coordinator when the new combination could not be registered.
    func revertHotKey() {
        hotKeyCode = lastValidCode
        hotKeyModifiers = lastValidModifiers
        hotKeyDisplay = lastValidDisplay
    }

    private func persist() {
        defaults.set(Int(hotKeyCode), forKey: "hotKeyCode")
        defaults.set(Int(hotKeyModifiers), forKey: "hotKeyModifiers")
        defaults.set(hotKeyDisplay, forKey: "hotKeyDisplay")
        defaults.set(pressEnterByDefault, forKey: "pressEnterByDefault")
        defaults.set(restoreClipboard, forKey: "restoreClipboard")
        defaults.set(restoreDelay, forKey: "restoreDelay")
    }
}
