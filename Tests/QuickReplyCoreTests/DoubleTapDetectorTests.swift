import Testing

@testable import QuickReplyCore

struct DoubleTapDetectorTests {
    @Test func firesOnTwoQuickPresses() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == .control)
    }

    @Test func ignoresSlowSecondPress() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.5) == nil)
    }

    @Test func holdingTheModifierDoesNotRetrigger() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == nil)
    }

    @Test func ignoresModifierCombinations() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [.control, .shift], at: 0.05) == nil)
        // Releasing Shift back to a held Control must not count as a fresh press.
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.15) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == nil)
    }

    @Test func otherKeyPressCancelsPendingTap() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        detector.invalidatePendingTap()  // ⌃C
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)  // ⌃V starts over
    }

    @Test func aThirdTapStartsAFreshPair() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == .control)
        #expect(detector.handle(modifiersDown: [], at: 0.15) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == nil)
    }

    @Test func differentModifierDoesNotFire() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.05) == nil)
        #expect(detector.handle(modifiersDown: [.option], at: 0.1) == nil)
    }

    @Test func resetCancelsThePendingTapAndHeldState() {
        var detector = DoubleTapDetector(interval: 0.4)
        #expect(detector.handle(modifiersDown: [.control], at: 0) == nil)
        detector.reset()
        // The old press is gone and the modifier is no longer considered held;
        // this first press only starts a new pair.
        #expect(detector.handle(modifiersDown: [.control], at: 0.1) == nil)
        #expect(detector.handle(modifiersDown: [], at: 0.15) == nil)
        #expect(detector.handle(modifiersDown: [.control], at: 0.2) == .control)
    }
}
