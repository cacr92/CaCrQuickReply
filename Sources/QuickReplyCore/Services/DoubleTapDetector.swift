import Foundation

/// Detects a quick double press of a single modifier key from `flagsChanged` state.
/// KeyboardShortcuts only registers key combinations, so modifier-only taps are detected by hand here.
public struct DoubleTapDetector {
    public enum Modifier: String, CaseIterable, Sendable {
        case control
        case option
        case shift
        case command
    }

    public var interval: TimeInterval

    private var held: Set<Modifier> = []
    private var lastPress: (modifier: Modifier, time: TimeInterval, isSecond: Bool)?

    public init(interval: TimeInterval = 0.4) {
        self.interval = interval
    }

    /// Wait for the second release so a following keyDown can still cancel a shortcut chord.
    public mutating func handle(modifiersDown: Set<Modifier>, at time: TimeInterval) -> Modifier? {
        let pressed = modifiersDown.subtracting(held)
        held = modifiersDown

        if modifiersDown.isEmpty, let lastPress, lastPress.isSecond {
            self.lastPress = nil
            guard time >= lastPress.time, time - lastPress.time <= interval else { return nil }
            return lastPress.modifier
        }

        guard modifiersDown.count == 1, let modifier = modifiersDown.first, pressed.contains(modifier) else {
            // A combination is never a tap and cancels a pending one.
            if modifiersDown.count > 1 {
                lastPress = nil
            }
            return nil
        }

        let isSecond =
            lastPress.map {
                !$0.isSecond && $0.modifier == modifier && time >= $0.time && time - $0.time <= interval
            } ?? false
        lastPress = (modifier, time, isSecond)
        return nil
    }

    /// Any other key cancels a pending tap, so ⌃C followed by ⌃V is not a double tap.
    public mutating func invalidatePendingTap() {
        lastPress = nil
    }

    /// Caps Lock/Fn changes are not part of the tracked modifiers; clear both
    /// the pending tap and held state so the next event starts fresh.
    public mutating func reset() {
        held = []
        lastPress = nil
    }
}
