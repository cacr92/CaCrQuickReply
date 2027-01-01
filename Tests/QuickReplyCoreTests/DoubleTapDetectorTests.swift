import Testing

@testable import QuickReplyCore

struct DoubleTapDetectorTests {
    @Test func firesOnTwoQuickPresses() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.15) == .control)
    }

    @Test(arguments: ["key", "combination", "held", "reset", "backwards"])
    func interruptionDuringSecondPressDiscardsThePair(_ reason: String) {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.command], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.command], at: 0.1) == nil)
        switch reason {
        case "key": detector.invalidatePendingTap()
        case "combination":
            #expect(detector.handle(modifiersDown: [.command, .shift], at: 0.12) == nil)
            #expect(detector.handle(modifiersDown: [.command], at: 0.13) == nil)
        case "reset": detector.reset()
        default: break
        }
        let release = reason == "held" ? 0.6 : (reason == "backwards" ? 0.08 : 0.15)
        #expect(detector.handle(modifiersDown: [], at: release) == nil)
        #expect(detector.handle(modifiersDown: [.command], at: release + 0.02) == nil)
        #expect(detector.handle(modifiersDown: [], at: release + 0.04) == nil)
    }

    // A press alone never fires. Verify both the suppressed release and the next valid pair.
    private func expectReleaseThenValidTap(
        _ detector: inout DoubleTapDetector, _ modifier: DoubleTapDetector.Modifier, releaseAt time: Double
    ) {
        #expect(detector.handle(modifiersDown: [], at: time) == nil)
        #expect(detector.handle(modifiersDown: [modifier], at: time + 0.05) == nil)
        #expect(detector.handle(modifiersDown: [], at: time + 0.1) == modifier)
    }

    @Test func ignoresSlowSecondPress() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.5) == nil)
        expectReleaseThenValidTap(&detector, .control, releaseAt: 0.55)
    }

    @Test func holdingTheModifierDoesNotRetrigger() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == nil)
        expectReleaseThenValidTap(&detector, .control, releaseAt: 0.25)
    }

    @Test func ignoresModifierCombinations() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [.control, .shift], at: 0.05) == nil)
        // Releasing Shift back to a held Control must not count as a fresh press.
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.15) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == nil)
        expectReleaseThenValidTap(&detector, .control, releaseAt: 0.25)
    }

    @Test func otherKeyPressCancelsPendingTap() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        detector.invalidatePendingTap()  // ⌃C
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)  // Start a fresh pair.
        expectReleaseThenValidTap(&detector, .control, releaseAt: 0.15)
    }

    @Test func aThirdTapStartsAFreshPair() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.15) == .control)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == nil)
        expectReleaseThenValidTap(&detector, .control, releaseAt: 0.25)
    }

    @Test func differentModifierDoesNotFire() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.option], at: 0.1) == nil)
        expectReleaseThenValidTap(&detector, .option, releaseAt: 0.15)
    }

    @Test func resetCancelsThePendingTapAndHeldState() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        detector.reset()
        // The old press is gone and the modifier is no longer considered held;
        // this first press only starts a new pair.
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.15) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.25) == .control)
    }
}
