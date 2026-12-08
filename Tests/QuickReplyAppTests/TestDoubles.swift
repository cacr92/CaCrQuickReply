import CoreGraphics

/// Records simulated key presses so the fill sequence can be asserted without
/// posting real events. Time itself is driven by CombineSchedulers' TestScheduler.
final class KeyEventSpy {
    private(set) var events: [(key: CGKeyCode, flags: CGEventFlags)] = []

    var keys: [CGKeyCode] { events.map(\.key) }

    func record(_ key: CGKeyCode, _ flags: CGEventFlags) {
        events.append((key, flags))
    }
}
