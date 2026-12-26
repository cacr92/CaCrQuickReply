import CoreGraphics

/// Records simulated key presses so the fill sequence can be asserted without
/// posting real events. Time itself is driven by CombineSchedulers' TestScheduler.
final class KeyEventSpy {
    private(set) var events: [(key: CGKeyCode, flags: CGEventFlags)] = []

    var keys: [CGKeyCode] { events.map(\.key) }

    var failingKey: CGKeyCode?

    @discardableResult
    func record(_ key: CGKeyCode, _ flags: CGEventFlags) -> Bool {
        guard key != failingKey else { return false }
        events.append((key, flags))
        return true
    }
}
