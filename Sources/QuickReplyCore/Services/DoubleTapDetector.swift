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
    private var lastPress: (modifier: Modifier, time: TimeInterval)?

    public init(interval: TimeInterval = 0.4) {
        self.interval = interval
    }

    /// Feeds the modifiers held after a `flagsChanged` event and returns the
    /// modifier when it went down twice within `interval` while held alone.
    public mutating func handle(modifiersDown: Set<Modifier>, at time: TimeInterval) -> Modifier? {
        let pressed = modifiersDown.subtracting(held)
        held = modifiersDown

        guard modifiersDown.count == 1, let modifier = modifiersDown.first, pressed.contains(modifier) else {
            // A combination is never a tap and cancels a pending one.
            if modifiersDown.count > 1 {
                lastPress = nil
            }
            return nil
        }

        if let lastPress, lastPress.modifier == modifier, time >= lastPress.time, time - lastPress.time <= interval {
            self.lastPress = nil
            return modifier
        }
        lastPress = (modifier, time)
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
