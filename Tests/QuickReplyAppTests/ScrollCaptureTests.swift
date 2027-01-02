import CoreGraphics
import Foundation
import ScreenCaptureKit
import Testing

@testable import QuickReply

private actor ScrollCaptureFrameQueue {
    private var frames: [CGImage]

    init(_ frames: [CGImage]) {
        self.frames = frames
    }

    private var hasFinalFrame: Bool { frames.count == 1 }

    nonisolated func replayUntilDone(on controller: ScrollCaptureController) {
        controller.sleepBeforeFrame = { [weak controller] _ in
            if await self.hasFinalFrame { controller?.finish() }
        }
        controller.captureFrameOverride = { await self.next() }
    }

    func next() -> CGImage? {
        guard !frames.isEmpty else { return nil }
        return frames.removeFirst()
    }
}

private actor CaptureCallCounter {
    private(set) var value = 0

    func tick() -> Int {
        value += 1
        return value
    }
}

/// Pixel compositing for scrolling capture: only new rows are appended, the
/// sticky footer is excluded from the body and added once at the bottom.
struct ScrollStitcherTests {
    private func captureResult(
        _ controller: ScrollCaptureController,
        onProgress: @escaping @Sendable (ScrollCaptureProgress) -> Void = { _ in }
    ) async -> (CGImage?, ScrollCaptureFailure?, Bool) {
        await withCheckedContinuation { continuation in
            controller.start(onProgress: onProgress) { image, failure, limit in
                continuation.resume(returning: (image, failure, limit))
            }
        }
    }

    private func setOffsets(on controller: ScrollCaptureController, frames: [CGImage], positions: [Int]) {
        let positionsByFrame = Dictionary(
            uniqueKeysWithValues: zip(frames.map(ObjectIdentifier.init), positions))
        controller.verticalOffsetOverride = { earlier, later, _ in
            (positionsByFrame[ObjectIdentifier(later)] ?? 0)
                - (positionsByFrame[ObjectIdentifier(earlier)] ?? 0)
        }
    }

    /// Scrolling is always user-driven (no simulated scrolling, no
    /// Accessibility permission), so only the height cap is configurable.
    @Test func defaultConfigUsesHeightCap() {
        let config = ScrollCaptureConfig(
            captureRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            displayID: 1
        )
        #expect(config.maxHeight == 30_000)
        #expect(config.maxPixelCount == 48_000_000)
    }

    @Test func scrollingExcludesBothControlsButKeepsOtherWindowsFromTheSameApp() {
        let config = ScrollCaptureConfig(captureRect: .zero, displayID: 1, hudWindowID: 10, regionWindowID: 20)
        let appID = Bundle.main.bundleIdentifier ?? ""
        #expect(config.excludes(windowID: 10, bundleID: appID))
        #expect(config.excludes(windowID: 10, bundleID: nil))
        #expect(config.excludes(windowID: 20, bundleID: appID))
        #expect(config.excludes(windowID: 20, bundleID: nil))
        #expect(!config.excludes(windowID: 11, bundleID: appID))
        #expect(!config.excludes(windowID: 11, bundleID: nil))
        #expect(config.excludes(windowID: 12, bundleID: "com.apple.dock"))
        #expect(!config.excludes(windowID: 13, bundleID: "other.app"))
    }

    @Test(arguments: [[10, 20], [10], [20]])
    func bothWindowsMustBeExcludedFromTheSameCaptureSession(_ all: [CGWindowID]) async throws {
        let config = ScrollCaptureConfig(captureRect: .zero, displayID: 1, hudWindowID: 10, regionWindowID: 20)
        var queries: [Bool] = []
        do {
            let result = try await config.contentForCapture(
                discover: { visibleOnly in
                    queries.append(visibleOnly)
                    return visibleOnly ? [10] : all
                }, containsWindow: { $0.contains($1) })
            #expect(result == [10, 20])
        } catch let failure as ScrollCaptureFailure {
            #expect(all.count == 1)
            #expect(failure.message.contains("排除"))
        }
        #expect(queries == [true, false])
    }

    @Test(arguments: ["visible", "late", "missing", "noHUD", "denied", "cancel"])
    func scrollingRequiresTheHUDInTheChosenWindowList(_ scenario: String) async throws {
        let config = ScrollCaptureConfig(captureRect: .zero, displayID: 1, hudWindowID: scenario == "noHUD" ? nil : 10)
        var queries: [Bool] = []
        func discover(_ visibleOnly: Bool) async throws -> [CGWindowID] {
            queries.append(visibleOnly)
            if scenario == "denied" { throw ScreenCaptureError.permissionDenied }
            if scenario == "cancel" { throw CancellationError() }
            if scenario == "visible" { return [10, 11] }
            if scenario == "late" && !visibleOnly { return [10, 12] }
            return [11]
        }
        do {
            let ids = try await config.contentForCapture(discover: discover, containsWindow: { $0.contains($1) })
            #expect(scenario != "missing" && scenario != "denied" && scenario != "cancel")
            if scenario == "late" { #expect(ids == [10, 12]) }
            if scenario == "visible" { #expect(ids == [10, 11]) }
        } catch let failure as ScrollCaptureFailure {
            #expect(scenario == "missing")
            #expect(failure.message.contains("控制窗"))
        } catch ScreenCaptureError.permissionDenied {
            #expect(scenario == "denied")
        } catch is CancellationError {
            #expect(scenario == "cancel")
        }
        #expect(queries == (["missing", "late"].contains(scenario) ? [true, false] : [true]))
    }

    @Test func cancelledDiscoveryCannotRetryOrAcceptLateWindowList() async {
        let config = ScrollCaptureConfig(captureRect: .zero, displayID: 1, hudWindowID: 10)
        await #expect(throws: CancellationError.self) {
            _ = try await Task {
                try await config.contentForCapture(
                    discover: { visibleOnly -> [CGWindowID] in
                        #expect(visibleOnly)
                        withUnsafeCurrentTask { $0?.cancel() }
                        return [11]
                    },
                    containsWindow: { $0.contains($1) })
            }.value
        }
    }

    @Test func stopFlipsTheCancellationFlag() {
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                displayID: 1
            ))
        #expect(!controller.isCancelled)
        controller.stop()
        #expect(controller.isCancelled)
    }

    @Test(arguments: [true, false]) func doneDuringFrameDelayCapturesOneFinalFrame(succeeds: Bool) async {
        let calls = CaptureCallCounter()
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        controller.captureFrameOverride = {
            let call = await calls.tick()
            if call == 1 { return TestSupport.makeRowIndexedImage(height: 100) }
            guard succeeds, call == 2 else { return nil }
            return TestSupport.makeRowIndexedImage(height: 100, firstRow: 20)
        }
        controller.sleepBeforeFrame = { [weak controller] _ in
            controller?.finish()
            controller?.finish()
        }
        controller.verticalOffsetOverride = { _, _, _ in 20 }
        let result = await captureResult(controller)
        #expect(await calls.value == 2)
        #expect(result.0?.height == (succeeds ? 120 : 100))
        #expect(result.1 == (succeeds ? nil : .timedOut))
    }

    @Test func cancellingDuringFrameDelaySkipsTheFinalFrame() async {
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        let calls = CaptureCallCounter()
        controller.captureFrameOverride = {
            #expect(await calls.tick() == 1)
            return TestSupport.makeRowIndexedImage(height: 100)
        }
        controller.sleepBeforeFrame = { [weak controller] _ in controller?.stop() }
        await controller.start(
            onProgress: { _ in },
            onComplete: { image, failure, limit in
                #expect(image == nil)
                #expect(failure == nil)
                #expect(!limit)
            }
        ).value
        #expect(controller.isCancelled)
    }

    @Test func unchangedFramesCompareEqualAcrossSampledRows() {
        let first = TestSupport.makeRowIndexedImage(width: 32, height: 64, firstRow: 0)
        let same = TestSupport.makeRowIndexedImage(width: 32, height: 64, firstRow: 0)
        #expect(ScrollCaptureController.framesLookIdentical(first, same))

        let changed = TestSupport.makeRowIndexedImage(width: 32, height: 64, firstRow: 1)
        #expect(!ScrollCaptureController.framesLookIdentical(first, changed))

        let taller = TestSupport.makeRowIndexedImage(width: 32, height: 65, firstRow: 0)
        #expect(!ScrollCaptureController.framesLookIdentical(first, taller))
    }

    @Test func scrollingAWholeListRowCannotHideBetweenSamples() async throws {
        let rows = (0..<640).map { row -> UInt8 in
            let line = row % 40
            return line == 0 || line == 39 ? 255 : UInt8(row / 40)
        }
        let frames = [0, 40].map { TestSupport.makeRowImage(rowValues: Array(rows[$0..<($0 + 600)])) }
        #expect(!ScrollCaptureController.framesLookIdentical(frames[0], frames[1]))
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(captureRect: CGRect(x: 0, y: 0, width: 32, height: 600), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: [0, 40])
        let result = await captureResult(controller)
        let image = try #require(result.0)
        #expect(result.1 == nil)
        try #require(image.height == 640)
        #expect(abs(red(image, row: 620) * 255 - 15) < 0.5)
    }

    @Test func singleRowFramesCompareWithoutSampling() {
        let first = TestSupport.makeRowIndexedImage(width: 8, height: 1, firstRow: 0)
        let same = TestSupport.makeRowIndexedImage(width: 8, height: 1, firstRow: 0)
        #expect(ScrollCaptureController.framesLookIdentical(first, same))

        let changed = TestSupport.makeRowIndexedImage(width: 8, height: 1, firstRow: 3)
        #expect(!ScrollCaptureController.framesLookIdentical(first, changed))
    }

    @Test func firstAndLastRowsAreBothSampled() {
        let values = [UInt8](repeating: 10, count: 64)
        let base = TestSupport.makeRowImage(width: 16, rowValues: values)

        var topChanged = values
        topChanged[0] = 99
        var bottomChanged = values
        bottomChanged[63] = 99

        #expect(
            !ScrollCaptureController.framesLookIdentical(
                base, TestSupport.makeRowImage(width: 16, rowValues: topChanged)))
        #expect(
            !ScrollCaptureController.framesLookIdentical(
                base, TestSupport.makeRowImage(width: 16, rowValues: bottomChanged)))
    }

    @Test(arguments: [false, true])
    func hungFrameCaptureTimesOutInsteadOfBlockingForever(returnsLateFrame: Bool) async {
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                displayID: 1
            ))
        let timeout = TestSupport.captureTimeout(after: 3)
        controller.frameCaptureScheduleTimeout = timeout.schedule
        let (frames, continuation) = AsyncStream<CGImage>.makeStream()
        defer { continuation.finish() }
        controller.sleepBeforeFrame = { _ in }
        controller.captureImageOverride = {
            for await frame in frames { return frame }
            // Cancellation can wake a system capture with a final image instead of an error.
            if returnsLateFrame { return TestSupport.makeRowIndexedImage(height: 100) }
            // Returning nil from captureFrameOverride would itself simulate a timeout.
            throw ScrollCaptureFailure.noDisplay
        }
        let (completions, completionContinuation) =
            AsyncStream<(CGImage?, ScrollCaptureFailure?, Bool)>.makeStream()

        controller.start(
            onProgress: { _ in },
            onComplete: { image, failure, reachedLimit in
                completionContinuation.yield((image, failure, reachedLimit))
                completionContinuation.finish()
            }
        )
        await timeout.advance()

        var completionIterator = completions.makeAsyncIterator()
        let result = await completionIterator.next()
        #expect(result?.0 == nil)
        #expect(result?.1 == .timedOut)
        #expect(result?.2 == false)
    }

    /// The production capture path maps ScreenCaptureKit failures to the same
    /// user-facing causes as before; a lost cause would blame the page instead.
    @Test func captureFailureKeepsItsSpecificCause() async {
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 100, height: 100),
                displayID: 1
            ))
        controller.sleepBeforeFrame = { _ in }
        controller.captureImageOverride = { throw ScrollCaptureFailure.noDisplay }

        let result = await captureResult(controller)

        #expect(result.0 == nil)
        #expect(result.1 == .noDisplay)
        #expect(result.2 == false)
    }

    @Test(arguments: [true, false])
    func recoveredFramesResetPriorCaptureErrors(recovers: Bool) async {
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        let calls = CaptureCallCounter()
        let frame = TestSupport.makeImage(width: 32, height: 100)
        controller.sleepBeforeFrame = { _ in }
        controller.captureImageOverride = {
            let n = await calls.tick()
            if n == 1 || (recovers && n == 3) { return frame }
            if n == 2 { throw ScrollCaptureFailure.noDisplay }
            throw ScreenshotError.timedOut
        }
        let failure = await captureResult(controller).1
        #expect(failure == (recovers ? .timedOut : .noDisplay))
    }

    @Test func captureFailuresKeepTheirCauseForTheUser() {
        #expect(ScrollCaptureFailure(ScreenCaptureError.noDisplay) == .noDisplay)
        #expect(ScrollCaptureFailure(ScreenCaptureError.permissionDenied) == .permissionDenied)
        #expect(ScrollCaptureFailure(ScreenCaptureError.failed("boom")) == .failed("boom"))
        #expect(ScrollCaptureFailure.timedOut.message == "系统截图长时间没有响应，请重试。")
        #expect(ScrollCaptureFailure.scrolledTooFast.message.contains("滚动过快"))
    }

    @Test func lastFrameIsSkippedInsteadOfExceedingTheHeightLimit() {
        #expect(ScrollCaptureController.appendedHeightFits(current: 29_980, offset: 20, limit: 30_000))
        #expect(!ScrollCaptureController.appendedHeightFits(current: 29_990, offset: 20, limit: 30_000))
        #expect(!ScrollCaptureController.appendedHeightFits(current: 30_000, offset: 1, limit: 30_000))
        #expect(!ScrollCaptureController.appendedHeightFits(current: 1, offset: Int.max, limit: 2))
    }

    /// Stopping at the cap must be reported, otherwise the UI hands back a
    /// silently truncated image with no explanation.
    @Test(arguments: [(99, 3200), (100, 3199), (100, 1)])
    func overBudgetFirstFrameIsRejected(maxHeight: Int, pixels: Int) async {
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1,
                maxHeight: maxHeight, maxPixelCount: pixels))
        controller.captureFrameOverride = { TestSupport.makeImage(width: 32, height: 100) }
        let result = await captureResult(controller) { _ in Issue.record("An oversized frame is not captured progress")
        }
        #expect(result.0 == nil)
        #expect(result.1?.message.contains("上限") == true)
    }

    @Test func stoppingAtTheHeightLimitIsReportedToTheCaller() async {
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1,
                maxHeight: 100
            ))
        controller.sleepBeforeFrame = { _ in }
        controller.captureFrameOverride = {
            TestSupport.makeRowIndexedImage(height: 100, firstRow: 0)
        }

        let (progress, updates) = AsyncStream<ScrollCaptureProgress>.makeStream()
        let result = await captureResult(controller) { updates.yield($0) }

        updates.finish()
        var flags: [Bool] = []
        for await sample in progress {
            #expect(sample.currentHeight == 100)
            #expect(sample.maxHeight == 100)
            #expect(sample.frameCount == 1)
            flags.append(sample.reachedLimit)
        }
        #expect(flags == [false, true])
        #expect(result.0 != nil)
        #expect(result.1 == nil)
        #expect(result.2)
    }

    /// A later ScreenCaptureKit failure must not throw away frames that were
    /// already stitched; the partial image is still useful when the UI warns.
    @Test func persistentCaptureFailureKeepsThePartialImage() async throws {
        let frame = TestSupport.makeRowImage(
            width: 32, rowValues: Array(repeating: 42, count: 100))
        let calls = CaptureCallCounter()
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1
            ))
        controller.sleepBeforeFrame = { _ in }
        controller.captureFrameOverride = { await calls.tick() == 1 ? frame : nil }

        let result = await captureResult(controller)

        #expect(result.1 == .timedOut)
        #expect(result.2 == false)
        let merged = try #require(result.0)
        #expect(merged.height == 100)
        #expect(abs(red(merged, row: 50) - 42.0 / 255.0) < 0.01)
    }

    @Test func missingDisplayDoesNotFallBackToAnotherScreen() {
        #expect(ScrollCaptureController.displayID(2, from: [1, 2, 3]) == 2)
        #expect(ScrollCaptureController.displayID(4, from: [1, 2, 3]) == nil)
        #expect(ScrollCaptureController.displayID(2, from: []) == nil)
    }

    @Test func repeatedCaptureFailuresStopTheLoop() {
        var counter = ConsecutiveFailures.capture
        #expect(counter.limit == 10)
        for _ in 1..<counter.limit {
            #expect(counter.recordFailure() == false)
        }
        #expect(counter.recordFailure() == true)
        // The counter restarts after aborting.
        #expect(counter.recordFailure() == false)
        counter.recordSuccess()
        #expect(counter.recordFailure() == false)
    }

    @Test func repeatedAlignmentFailuresAskForRebase() {
        var counter = ConsecutiveFailures.alignment
        #expect(counter.limit == 3)
        #expect(counter.recordFailure() == false)
        #expect(counter.recordFailure() == false)
        #expect(counter.recordFailure() == true)
        // The counter restarts after a rebase.
        #expect(counter.recordFailure() == false)
        counter.recordSuccess()
        #expect(counter.recordFailure() == false)
    }

    @Test func reverseScrollIsNotTreatedAsAStalledBaseline() {
        #expect(
            ScrollCaptureController.alignmentDecision(offset: -20, frameHeight: 100, footer: 0)
                == .reversedScroll(-20))
        #expect(
            ScrollCaptureController.alignmentDecision(offset: 20, frameHeight: 100, footer: 0)
                == .stitch(20))
        // Slow scrolling moves only a row or two; stitching beats rebasing.
        #expect(
            ScrollCaptureController.alignmentDecision(offset: 1, frameHeight: 100, footer: 0)
                == .stitch(1))
        #expect(
            ScrollCaptureController.alignmentDecision(offset: 2, frameHeight: 100, footer: 0)
                == .stitch(2))
        // A changed frame with zero measured scroll is local animation, not a
        // stalled baseline: rebasing would append a duplicate screen.
        #expect(
            ScrollCaptureController.alignmentDecision(offset: 0, frameHeight: 100, footer: 0)
                == .noMovement)
        // Sticky header + footer shrink the scrolling area; an offset that only
        // fits by cropping into the header is a skipped screen, not a stitch.
        #expect(
            ScrollCaptureController.alignmentDecision(
                offset: 70, frameHeight: 100, header: 20, footer: 20) == .scrolledTooFast)
        #expect(
            ScrollCaptureController.alignmentDecision(offset: 100, frameHeight: 100)
                == .scrolledTooFast)
    }

    @Test func localAnimationWithoutScrollingDoesNotAppendDuplicateScreens() async throws {
        let values: [UInt8] = [10, 20, 30, 40, 50]
        let frames = values.map {
            TestSupport.makeRowImage(width: 32, rowValues: Array(repeating: $0, count: 100))
        }
        let frameQueue = ScrollCaptureFrameQueue(frames)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1
            ))
        frameQueue.replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, _, _ in 0 }

        let result = await captureResult(controller)

        #expect(result.1 == nil)
        #expect(result.2 == false)
        let merged = try #require(result.0)
        #expect(merged.height == 100)
        for row in [0, 99] {
            #expect(abs(red(merged, row: row) - 10.0 / 255.0) < 0.01)
        }
    }

    @Test func finishingAfterScrollingBackEndsAtTheLastVisibleRow() async throws {
        let positions = [0, 50, 20]
        let frames = positions.map { TestSupport.makeRowIndexedImage(height: 100, firstRow: $0) }
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: positions)

        let (image, failure, reachedLimit) = await captureResult(controller)

        #expect(failure == nil)
        #expect(!reachedLimit)
        let merged = try #require(image)
        #expect(merged.height == 120)
        #expect(abs(red(merged, row: merged.height - 1) * 255 - 119) < 0.5)
    }

    @Test(arguments: [
        ([0, 50, 0, 55], [100, 150, 100, 155]),
        ([0, 40, 90, 130, 60, 20, 45, 45], [100, 140, 190, 230, 160, 120, 145]),
        ([0, 20, 19, 18, 18], [100, 120, 119, 118]),
        ([0, 30, -20, -5, 10], [100, 130, 100, 110]),
    ])
    func scrollingBackAndForthKeepsContiguousRowsFromTheStart(positions: [Int], heights: [Int]) async throws {
        let frames = positions.map { TestSupport.makeRowIndexedImage(height: 100, firstRow: 20 + $0) }
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: positions)

        let (progress, updates) = AsyncStream<Int>.makeStream()
        let (image, failure, reachedLimit) = await captureResult(controller) { updates.yield($0.currentHeight) }
        updates.finish()

        var reported: [Int] = []
        for await height in progress { reported.append(height) }
        #expect(reported == heights)
        #expect(failure == nil)
        #expect(!reachedLimit)
        let merged = try #require(image)
        let expected = TestSupport.makeRowIndexedImage(height: try #require(heights.last), firstRow: 20)
        let reference = try #require(ScrollStitcher.snapshot(expected))
        #expect(ScrollCaptureController.framesLookIdentical(merged, reference))
    }

    /// A jump larger than the scrolling area skipped screens that were never
    /// captured. Appending the newest frame would silently hide the gap, so the
    /// loop stops and reports the partial result.
    @Test func fastScrollStopsWithPartialImageInsteadOfSkippingScreens() async throws {
        let positions = [0, 50, 200, 300, 400, 450]
        let values: [UInt8] = [10, 20, 30, 40, 50, 60]
        let frames = values.map {
            TestSupport.makeRowImage(width: 32, rowValues: Array(repeating: $0, count: 100))
        }
        let frameQueue = ScrollCaptureFrameQueue(frames)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1
            ))
        controller.sleepBeforeFrame = { _ in }
        controller.captureFrameOverride = { await frameQueue.next() }
        setOffsets(on: controller, frames: frames, positions: positions)

        let result = await captureResult(controller)

        #expect(result.1 == .scrolledTooFast)
        #expect(result.2 == false)
        let merged = try #require(result.0)
        #expect(merged.height == 150)
        let expected: [(row: Int, value: UInt8)] = [
            (0, 10), (99, 10), (100, 20), (149, 20),
        ]
        for (row, value) in expected {
            #expect(abs(red(merged, row: row) - CGFloat(value) / 255) < 0.01)
        }
    }

    @Test(arguments: [0, 36]) func recoversMissingOffsetsAgainstPagePixels(header: Int) async throws {
        let frames = try [0, 13, 34, 67].map { try texturedFrame(offset: $0, height: header, atBottom: false) }
        let controller = ScrollCaptureController(
            config: .init(captureRect: CGRect(x: 0, y: 0, width: 512, height: 600), displayID: 1, maxHeight: 800))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, _, _ in nil }

        let (image, failure, limit) = await captureResult(controller)
        #expect(failure == nil)
        #expect(!limit)
        #expect(!controller.hasUnverifiedJoin)
        let merged = try #require(image)
        try #require(merged.height == 667)
        let top = try #require(merged.cropping(to: CGRect(x: 0, y: 0, width: 512, height: 600)))
        let bottom = try #require(merged.cropping(to: CGRect(x: 0, y: 67 + header, width: 512, height: 600 - header)))
        let expected = try #require(frames[3].cropping(to: CGRect(x: 0, y: header, width: 512, height: 600 - header)))
        #expect(ScrollCaptureController.framesLookIdentical(top, try #require(ScrollStitcher.snapshot(frames[0]))))
        #expect(ScrollCaptureController.framesLookIdentical(bottom, try #require(ScrollStitcher.snapshot(expected))))
    }

    @Test func contradictoryMovementDoesNotInsertRows() async throws {
        let frames = try [0, 40].map { try texturedFrame(offset: $0, height: 0, atBottom: false) }
        let controller = ScrollCaptureController(
            config: .init(captureRect: CGRect(x: 0, y: 0, width: 512, height: 600), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, _, _ in 91 }
        let (image, failure, limit) = await captureResult(controller)
        #expect(failure == .alignmentLost)
        #expect(!limit)
        #expect(image?.height == 600)
    }

    @Test func returningToAnOlderReferenceCanUndoALargeJump() async throws {
        let frames = try [0, 390, 780, 540, 200, 0].map { try texturedFrame(offset: $0, height: 0, atBottom: false) }
        let controller = ScrollCaptureController(
            config: .init(captureRect: CGRect(x: 0, y: 0, width: 512, height: 600), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, b, _ in b === frames[1] || b === frames[2] ? 390 : nil }
        let (image, failure, limit) = await captureResult(controller)
        #expect(failure == nil)
        #expect(!limit)
        #expect(!controller.hasUnverifiedJoin)
        let merged = try #require(image)
        #expect(ScrollCaptureController.framesLookIdentical(merged, try #require(ScrollStitcher.snapshot(frames[0]))))
    }

    @Test func reversingPastAnUncertainJoinClearsTheWarning() async throws {
        let frames = [10, 20, 30, 40, 50].map {
            TestSupport.makeRowImage(width: 32, rowValues: Array(repeating: UInt8($0), count: 100))
        }
        let controller = ScrollCaptureController(
            config: .init(captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, b, _ in b === frames.last ? -100 : nil }
        let (image, failure, limit) = await captureResult(controller)
        #expect(failure == nil)
        #expect(!limit)
        #expect(image?.height == 100)
        #expect(!controller.hasUnverifiedJoin)
    }

    @Test func recheckingRepaintedRowsChoosesAStableCutAndPreservesTheViewport() async throws {
        var earlier = (0..<100).map { UInt8(($0 * 79) % 211) }
        let later = (30..<130).map { UInt8(($0 * 79) % 211) }
        let expected = (0..<130).map { UInt8(($0 * 79) % 211) }
        earlier.replaceSubrange(88..<100, with: repeatElement(255, count: 12))
        let frames = [earlier, later].map { TestSupport.makeRowImage(rowValues: $0) }
        let controller = ScrollCaptureController(
            config: .init(captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: [0, 30])
        let (image, failure, limit) = await captureResult(controller)
        #expect(failure == nil && !limit)
        let merged = try #require(image)
        let reference = try #require(ScrollStitcher.snapshot(TestSupport.makeRowImage(rowValues: expected)))
        #expect(ScrollCaptureController.framesLookIdentical(merged, reference))

        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(frames[0])
        guard case .alignmentFailed = stitcher.stitch(newFrame: frames[1], detectedOffset: 30, replacingTail: 70),
            case .stitched(yOffset: 30) = stitcher.stitch(newFrame: frames[1], detectedOffset: 30, replacingTail: 14),
            case .reversedScroll = stitcher.stitch(newFrame: frames[0], detectedOffset: -50)
        else {
            Issue.record("Unexpected replacement or reverse result")
            return
        }
        #expect(stitcher.totalHeight == 100)
    }

    @Test func onlyRetainedJoinsAreReportedAboveTheFixedFooter() async throws {
        let frames = (1...9).map { index in
            TestSupport.makeRowImage(
                rowValues: Array(repeating: UInt8(index * 16), count: 90) + Array(repeating: 230, count: 10))
        }
        let controller = ScrollCaptureController(
            config: .init(captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, b, _ in
            if b === frames[4] { return 12 }
            return b === frames[8] ? -90 : nil
        }
        let (progress, updates) = AsyncStream<ScrollCaptureProgress>.makeStream()
        let (image, failure, limit) = await captureResult(controller) { updates.yield($0) }
        updates.finish()
        var positions: [Int] = []
        for await sample in progress {
            if let position = sample.lastUnverifiedJoin { positions.append(position) }
        }
        #expect(positions.contains(192))
        #expect(positions.last == 90 && controller.unverifiedJoins == [90])
        #expect(image?.height == 202 && failure == nil && !limit)
        let output = try #require(image)
        #expect(abs(red(output, row: 201) * 255 - 230) < 0.5)
    }

    @Test func ambiguousOrOversizedReferenceSamplesCannotForceRecovery() throws {
        let frame = TestSupport.makeRowImage(rowValues: (0..<160).map { UInt8(($0 % 8) * 30) })
        let repeated = try #require(ScrollOverlap.Sample(frame))
        #expect(repeated.locate(repeated, rows: 0..<160) == nil)
        #expect(repeated.locate(repeated, rows: 0..<180) == nil)
        #expect(ScrollOverlap.Sample(TestSupport.makeRowIndexedImage(width: 10, height: 100)) == nil)
        #expect(ScrollOverlap.Sample(TestSupport.makeRowIndexedImage(height: 30_000)) == nil)
        let tall = try #require(ScrollOverlap.Sample(TestSupport.makeRowIndexedImage(width: 100, height: 3200)))
        #expect(tall.columns * tall.height <= ScrollOverlap.Sample.pixelLimit)
        let sample = try #require(ScrollOverlap.Sample(try texturedFrame(offset: 10, height: 0, atBottom: false)))
        var history = ScrollOverlap()
        history.remember(sample, bottom: 600)
        #expect(history.recover(sample, bottom: 600, rows: 0..<600) == 0)
        history.remember(sample, bottom: 650)
        #expect(history.recover(sample, bottom: 650, rows: 0..<600) == nil)
        for bottom in [700, 750, 800] { history.remember(repeated, bottom: bottom) }
        #expect(history.recover(sample, bottom: 800, rows: 0..<600) == nil)
    }

    /// A rebase is a last-resort recovery for offsets Vision cannot measure.
    /// If failures continue after it, appending another whole screen every
    /// three frames would duplicate content.
    @Test(arguments: [false, true]) func repeatedUnmeasurableOffsetsDoNotAppendWholeScreensAgain(recovers: Bool)
        async throws
    {
        let values: [UInt8] = [10, 20, 30, 40, 50, 60, 70, 80]
        let frames = values.map {
            TestSupport.makeRowImage(width: 32, rowValues: Array(repeating: $0, count: 100))
        }
        let frameQueue = ScrollCaptureFrameQueue(frames)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1
            ))
        frameQueue.replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, later, _ in recovers && later === frames.last ? 20 : nil }

        let (progress, updates) = AsyncStream<ScrollCaptureProgress>.makeStream()
        let result = await captureResult(controller) { updates.yield($0) }
        updates.finish()
        var samples: [ScrollCaptureProgress] = []
        for await sample in progress { samples.append(sample) }
        #expect(samples.first?.alignment == .aligned)
        #expect(samples.dropFirst().first?.alignment == .searching)
        #expect(samples.dropFirst().first?.currentHeight == 100)
        #expect(samples.last?.alignment == .unverified)
        #expect(controller.hasUnverifiedJoin)

        #expect(result.1 == (recovers ? nil : .alignmentLost))
        #expect(result.2 == false)
        let merged = try #require(result.0)
        // Only the first rebase and a later, measurable offset may append rows.
        #expect(merged.height == (recovers ? 220 : 200))
    }

    /// A fixed band detected once is kept for the rest of the capture. Blank
    /// margins and animated toolbar content change the detected height while
    /// scrolling, but aborting here would stop a capture that is still valid.
    @Test func fixedBandChangingAppearanceKeepsCapturing() async throws {
        let (frames, positions) = fixedRegionFrames(footerChanges: true)
        let frameQueue = ScrollCaptureFrameQueue(frames)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1
            ))
        frameQueue.replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: positions)

        let result = await captureResult(controller)

        #expect(result.1 == nil)
        #expect(result.2 == false)
        try checkFixedFooter(result.0, finalValue: 230)
    }

    @Test func changingToolbarDuringScrollKeepsCapturing() async throws {
        let positions = [0, 20, 40]
        let band = Array(repeating: UInt8(255), count: 10)
        let frames = positions.map { start -> CGImage in
            var top = band
            if start == 40 { top[0] = 250 }
            let body = (start..<(start + 90)).map { UInt8($0) }
            return TestSupport.makeRowImage(rowValues: top + body)
        }
        let frameQueue = ScrollCaptureFrameQueue(frames)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1
            ))
        frameQueue.replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: positions)

        let result = await captureResult(controller)

        #expect(result.1 == nil)
        #expect(result.2 == false)
        let merged = try #require(result.0)
        #expect(merged.height == 140)
        for row in 0..<130 {
            #expect(abs(red(merged, row: row + 10) * 255 - CGFloat(row)) < 0.5)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func scrollingWhiteGapsDoNotBecomeFixedBars(atBottom: Bool, useVision: Bool) async throws {
        let context = try #require(
            CGContext(
                data: nil, width: 512, height: 641, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for row in 0..<641 {
            let index = atBottom ? 620 - row : row
            let white = (0..<10).contains(index) || (20..<30).contains(index)
            for x in stride(from: 0, to: 512, by: 16) {
                let tone = ((row * 79 + x * 43) ^ (row * x / 3)) % 211
                let value = white ? 1 : CGFloat(tone) / 255
                context.setFillColor(red: value, green: value, blue: value, alpha: 1)
                context.fill(CGRect(x: x, y: 640 - row, width: 16, height: 1))
            }
        }
        let source = try #require(context.makeImage())
        let positions = [0, 20, 40]
        let frames = try positions.map { y in
            try #require(source.cropping(to: CGRect(x: 0, y: y, width: 512, height: 601)))
        }
        let detected = ScrollFixedRegions.detect(frame1: frames[0], frame2: frames[1])
        #expect((atBottom ? detected.footer : detected.header) == 10)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 512, height: 601), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        if !useVision { setOffsets(on: controller, frames: frames, positions: positions) }
        let result = await captureResult(controller)
        #expect(result.1 == nil)
        let merged = try #require(result.0)
        try #require(merged.height == source.height)
        for y in [0, 20, 40, 590, 610, 620, 630, 640] {
            #expect(abs(red(merged, row: y) - red(source, row: y)) < 0.01)
        }
    }

    private func texturedFrame(offset: Int, height: Int, atBottom: Bool, marker: Int = 0) throws -> CGImage {
        let context = try #require(
            CGContext(
                data: nil, width: 512, height: 600, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 512, height: 600))
        for row in 0..<(600 - height) {
            let index = row + offset
            for x in stride(from: 0, to: 512, by: 16) {
                let tone = ((index * 79 + x * 43) ^ (index * x / 3)) % 211
                context.setFillColor(gray: CGFloat(tone) / 255, alpha: 1)
                context.fill(CGRect(x: x, y: 599 - row - (atBottom ? 0 : height), width: 16, height: 1))
            }
        }
        if marker > 0 {
            context.setFillColor(gray: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: atBottom ? 0 : 598, width: marker, height: 2))
        }
        return try #require(context.makeImage())
    }

    @Test(arguments: [20, 40, 65], [false, true])
    func smallEdgeUpdatePreservesScrollingRows(step: Int, atBottom: Bool) async throws {
        let frames = try [0, step, 2 * step].map { offset in
            try texturedFrame(offset: offset, height: 100, atBottom: atBottom, marker: offset == 0 ? 0 : 16)
        }
        let regions = ScrollFixedRegions.detect(frame1: frames[0], frame2: frames[1])
        #expect(regions == ScrollFixedRegions(header: atBottom ? 0 : 100, footer: atBottom ? 100 : 0))
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 512, height: 600), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        let (image, failure, limit) = await captureResult(controller)
        #expect(failure == nil)
        #expect(!limit)
        let merged = try #require(image)
        try #require(merged.height == 600 + 2 * step)
        let seam = atBottom ? 500 : 600
        for row in seam..<(seam + 2 * step) {
            #expect(abs(red(merged, row: row) - red(frames[2], row: row - 2 * step)) < 0.01)
        }
    }

    @Test(arguments: [false, true])
    func isolatedSamplesCannotEstablishAFixedBar(atBottom: Bool) throws {
        let first = try texturedFrame(offset: 0, height: 2, atBottom: atBottom)
        let second = try texturedFrame(offset: 40, height: 2, atBottom: atBottom, marker: 16)
        #expect(ScrollFixedRegions.detect(frame1: first, frame2: second) == ScrollFixedRegions())
    }

    @Test(arguments: [150, 180], [false, true])
    func tallFixedBarsKeepAllNewRows(height: Int, atBottom: Bool) async throws {
        let frames = try [0, 60].map { offset in
            try texturedFrame(offset: offset, height: height, atBottom: atBottom)
        }
        let regions = ScrollFixedRegions.detect(frame1: frames[0], frame2: frames[1])
        #expect(regions == ScrollFixedRegions(header: atBottom ? 0 : height, footer: atBottom ? height : 0))
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 512, height: 600), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        let (image, failure, limit) = await captureResult(controller)
        #expect(failure == nil)
        #expect(!limit)
        let merged = try #require(image)
        try #require(merged.height == 660)
        let seam = atBottom ? 600 - height : 600
        for y in [seam - 1, seam, seam + 29, seam + 59, 659] {
            #expect(abs(red(merged, row: y) - red(frames[1], row: y - 60)) < 0.01)
        }
    }

    @Test(arguments: [false, true])
    func realBlankBarsRemainFixedWhenBodyMovesByTwentyRows(changes: Bool) async throws {
        let positions = [0, 20, 40]
        let band = Array(repeating: UInt8(255), count: 10)
        let frames = positions.map { start in
            let body = (start..<(start + 80)).map { UInt8($0) }
            let footer = changes && start == 40 ? Array(repeating: UInt8(180), count: 10) : band
            return TestSupport.makeRowImage(rowValues: band + body + footer)
        }
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        ScrollCaptureFrameQueue(frames).replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: positions)
        let result = await captureResult(controller)
        #expect(result.1 == nil)
        let image = try #require(result.0)
        try #require(image.height == 140)
        #expect(abs(red(image, row: image.height - 11) * 255 - CGFloat(image.height - 21)) < 0.5)
        #expect(abs(red(image, row: image.height - 1) * 255 - (changes ? 180 : 255)) < 0.5)
    }

    @Test func stationaryAnimationDoesNotChangeFixedRegions() async {
        var paused = (20..<120).map { UInt8($0) }
        paused[46] = 222
        let frames = [
            TestSupport.makeRowIndexedImage(height: 100),
            TestSupport.makeRowIndexedImage(height: 100, firstRow: 20),
            TestSupport.makeRowImage(rowValues: paused),
            TestSupport.makeRowIndexedImage(height: 100, firstRow: 40),
        ]
        #expect(!ScrollCaptureController.framesLookIdentical(frames[1], frames[2]))
        let frameQueue = ScrollCaptureFrameQueue(frames)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100), displayID: 1))
        frameQueue.replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, next, _ in next === frames[2] ? 0 : 20 }
        let result = await captureResult(controller)
        #expect(result.1 == nil)
        #expect(result.0?.height == 140)
    }

    @Test func stableFixedRegionKeepsCapturing() async throws {
        let (frames, positions) = fixedRegionFrames(footerChanges: false)
        let frameQueue = ScrollCaptureFrameQueue(frames)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(
                captureRect: CGRect(x: 0, y: 0, width: 32, height: 100),
                displayID: 1
            ))
        frameQueue.replayUntilDone(on: controller)
        setOffsets(on: controller, frames: frames, positions: positions)

        let result = await captureResult(controller)

        #expect(result.1 == nil)
        #expect(result.2 == false)
        try checkFixedFooter(result.0, finalValue: 240)
    }

    private func checkFixedFooter(_ image: CGImage?, finalValue: Int) throws {
        let merged = try #require(image)
        try #require(merged.height == 140)
        let rows = (0..<merged.height).map { Int((red(merged, row: $0) * 255).rounded()) }
        #expect(Array(rows.prefix(130)) == Array(0..<130))
        #expect(Array(rows.suffix(10)) == Array(repeating: finalValue, count: 10))
    }

    private func fixedRegionFrames(footerChanges: Bool) -> ([CGImage], [Int]) {
        let positions = [0, 20, 40]
        let frames = positions.map { start in
            let body = (start..<(start + 90)).map { UInt8($0) }
            let footer: UInt8 = footerChanges && start == positions.last ? 230 : 240
            return TestSupport.makeRowImage(rowValues: body + Array(repeating: footer, count: 10))
        }
        return (frames, positions)
    }

    @Test func pixelBudgetCapsWideCaptures() {
        #expect(
            ScrollCaptureController.heightLimit(
                width: 2_880, maxHeight: 30_000, maxPixels: 48_000_000
            ) == 16_666
        )
        // Narrow captures still use the row cap.
        #expect(
            ScrollCaptureController.heightLimit(
                width: 1_000, maxHeight: 30_000, maxPixels: 48_000_000
            ) == 30_000
        )
        // A single frame wider than the budget must not produce a zero limit.
        #expect(
            ScrollCaptureController.heightLimit(
                width: 60_000_000, maxHeight: 30_000, maxPixels: 48_000_000
            ) == 1
        )
    }

    @Test func initialFrameBecomesMergedImage() {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100))
        #expect(stitcher.totalHeight == 100)
        #expect(stitcher.mergedImage?.height == 100)
    }

    @Test func stitchAppendsOnlyNewRows() throws {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100, firstRow: 0))

        // Second frame starts 50 rows further down, so only its bottom 50 rows
        // (global rows 100–149) are new content.
        let result = stitcher.stitch(
            newFrame: TestSupport.makeRowIndexedImage(height: 100, firstRow: 50),
            detectedOffset: 50
        )
        guard case .stitched(let offset) = result else {
            Issue.record("expected .stitched, got \(result)")
            return
        }
        #expect(offset == 50)
        #expect(stitcher.totalHeight == 150)

        let merged = try #require(stitcher.mergedImage)
        #expect(merged.height == 150)
        #expect(abs(red(merged, row: 0) - 0) < 0.01)
        #expect(abs(red(merged, row: 99) - 99.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 100) - 100.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 149) - 149.0 / 255.0) < 0.01)
    }

    @Test func zeroOffsetIsNoChange() {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100))
        let result = stitcher.stitch(
            newFrame: TestSupport.makeRowIndexedImage(height: 100, firstRow: 100),
            detectedOffset: 0
        )
        guard case .noChange = result else {
            Issue.record("expected .noChange, got \(result)")
            return
        }
        #expect(stitcher.totalHeight == 100)
    }

    @Test func negativeOffsetIsReversed() {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100))
        let result = stitcher.stitch(
            newFrame: TestSupport.makeRowIndexedImage(height: 100, firstRow: 90),
            detectedOffset: -10
        )
        guard case .reversedScroll = result else {
            Issue.record("expected .reversedScroll, got \(result)")
            return
        }
        #expect(stitcher.totalHeight == 100)
    }

    @Test func reversingAcrossStripsKeepsTheHeaderAndUsesTheCurrentFooter() throws {
        let stitcher = ScrollStitcher()
        let header = [UInt8](repeating: 200, count: 10)
        func frame(at position: Int, footer: UInt8) -> CGImage {
            let body = (position..<(position + 80)).map { UInt8($0) }
            return TestSupport.makeRowImage(rowValues: header + body + Array(repeating: footer, count: 10))
        }
        stitcher.setInitialFrame(frame(at: 0, footer: 210))
        stitcher.setFixedHeights(header: 10, footer: 10)
        _ = stitcher.stitch(newFrame: frame(at: 30, footer: 210), detectedOffset: 30)
        _ = stitcher.stitch(newFrame: frame(at: 60, footer: 215), detectedOffset: 30)
        let result = stitcher.stitch(newFrame: frame(at: 15, footer: 220), detectedOffset: -45)
        guard case .reversedScroll = result else {
            Issue.record("Expected a reverse scroll, got \(result)")
            return
        }
        #expect(stitcher.totalHeight == 115)
        #expect(stitcher.frameCount == 2)
        let merged = try #require(stitcher.mergedImage)
        try #require(merged.height == 115)
        for (row, value) in [(0, 200), (9, 200), (10, 0), (89, 79), (90, 80), (104, 94), (105, 220), (114, 220)] {
            #expect(abs(red(merged, row: row) * 255 - CGFloat(value)) < 0.5)
        }
    }

    @Test func offsetAtContentHeightFailsAlignment() {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100))
        let result = stitcher.stitch(
            newFrame: TestSupport.makeRowIndexedImage(height: 100, firstRow: 100),
            detectedOffset: 100
        )
        guard case .alignmentFailed = result else {
            Issue.record("expected .alignmentFailed, got \(result)")
            return
        }
        #expect(stitcher.totalHeight == 100)
    }

    @Test func firstStitchWithoutInitialFrameSeedsIt() {
        let stitcher = ScrollStitcher()
        let result = stitcher.stitch(
            newFrame: TestSupport.makeRowIndexedImage(height: 100),
            detectedOffset: 30
        )
        guard case .stitched(let offset) = result else {
            Issue.record("expected .stitched, got \(result)")
            return
        }
        #expect(offset == 0)
        #expect(stitcher.totalHeight == 100)
    }

    @Test func footerIsExcludedFromBodyAndAppendedOnce() throws {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100, firstRow: 0))
        stitcher.setFooterHeight(20)

        // The body is now rows 0–79. A 20-row scroll appends rows 110–129.
        let result = stitcher.stitch(
            newFrame: TestSupport.makeRowIndexedImage(height: 100, firstRow: 50),
            detectedOffset: 20
        )
        guard case .stitched = result else {
            Issue.record("expected .stitched, got \(result)")
            return
        }
        #expect(stitcher.totalHeight == 120)

        // mergedImage = body (rows 0–79 + 110–129) followed by the last
        // frame's footer (rows 130–149), added exactly once.
        let merged = try #require(stitcher.mergedImage)
        #expect(merged.height == 120)
        #expect(abs(red(merged, row: 79) - 79.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 80) - 110.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 99) - 129.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 100) - 130.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 119) - 149.0 / 255.0) < 0.01)
    }

    @Test(arguments: [0, 1, 20])
    func headerLimitsAreIndependentOfTheFooter(footer: Int) throws {
        let frame = TestSupport.makeRowIndexedImage(height: 100)
        let regions = ScrollFixedRegions(header: 20, footer: footer)
        let height = 80 - footer
        #expect(regions.scrollingArea(in: frame)?.height == CGFloat(height))
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(frame)
        stitcher.setFixedHeights(header: 20, footer: footer)
        for offset in [height, 90] {
            #expect(
                ScrollCaptureController.alignmentDecision(
                    offset: offset, frameHeight: 100, header: 20, footer: footer) == .scrolledTooFast)
            if case .alignmentFailed = stitcher.stitch(newFrame: frame, detectedOffset: offset) {
                #expect(stitcher.totalHeight == 100)
            } else {
                Issue.record("Accepted offset \(offset) with only \(height) scrolling rows")
            }
        }
        #expect(stitcher.mergedImage?.height == 100)
        guard case .stitched(let delta) = stitcher.stitch(newFrame: frame, detectedOffset: height - 1) else {
            Issue.record("The last offset with one row of overlap must fit")
            return
        }
        #expect(delta == height - 1)
        let image = try #require(stitcher.mergedImage)
        #expect(image.height == 100 + delta)
        #expect(abs(red(image, row: 100 - footer) - 21.0 / 255.0) < 0.01)
        stitcher.setInitialFrame(frame)
        #expect(stitcher.mergedImage?.height == 100)
        if case .stitched = stitcher.stitch(newFrame: frame, detectedOffset: 90) { return }
        Issue.record("A new capture must forget the previous fixed regions")
    }

    /// A sticky header sits above the scrolling area. A jump so large that
    /// the "new rows" crop would start inside the header must be rejected;
    /// stitching them would put the header into the page body.
    @Test func offsetReachingIntoTheHeaderIsRejected() {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100, firstRow: 0))
        stitcher.setFixedHeights(header: 20, footer: 20)

        // 60 rows scroll (100 - 20 header - 20 footer); 70 would crop from row 10.
        let result = stitcher.stitch(
            newFrame: TestSupport.makeRowIndexedImage(height: 100, firstRow: 60),
            detectedOffset: 70
        )
        guard case .alignmentFailed = result else {
            Issue.record("an offset reaching into the header must not stitch, got \(result)")
            return
        }
        #expect(stitcher.totalHeight == 100)
    }

    @Test(arguments: [1, 35, 69])
    func detectedAndExplicitStripsPreserveEveryRow(_ offset: Int) throws {
        let first = TestSupport.makeRowIndexedImage(height: 100)
        let next = TestSupport.makeRowIndexedImage(height: 100, firstRow: offset)
        let strip = CGRect(x: 0, y: 90 - offset, width: next.width, height: offset)
        for detected in [true, false] {
            let stitcher = ScrollStitcher()
            stitcher.setInitialFrame(first)
            stitcher.setFixedHeights(header: 20, footer: 10)
            let result =
                detected
                ? stitcher.stitch(newFrame: next, detectedOffset: offset)
                : stitcher.appendFrame(next, scrollingArea: strip)
            guard case .stitched(let delta) = result else {
                Issue.record("Expected a strip, got \(result)")
                return
            }
            #expect(delta == offset)
            #expect(stitcher.frameCount == 2)
            #expect(stitcher.totalHeight == 100 + offset)
            let image = try #require(stitcher.mergedImage)
            try #require(image.height == 100 + offset)
            for row in 0..<image.height {
                #expect(abs(red(image, row: row) * 255 - CGFloat(row)) < 0.5)
            }
        }
    }

    @Test func rebasedFrameAppendsItsWholeScrollingArea() throws {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100, firstRow: 0))
        stitcher.setFooterHeight(20)

        let frame = TestSupport.makeRowIndexedImage(height: 100, firstRow: 100)
        let result = stitcher.appendFrame(
            frame,
            scrollingArea: CGRect(x: 0, y: 0, width: frame.width, height: 80)
        )
        guard case .stitched(let offset) = result else {
            Issue.record("expected .stitched, got \(result)")
            return
        }
        #expect(offset == 80)
        #expect(stitcher.totalHeight == 180)

        // Initial body 80 + appended area 80 + footer 20.
        let merged = try #require(stitcher.mergedImage)
        #expect(merged.height == 180)
        #expect(abs(red(merged, row: 79) - 79.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 80) - 100.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 159) - 179.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 160) - 180.0 / 255.0) < 0.01)
    }

    @Test func footerHeightIsAppliedOnlyOnce() throws {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100, firstRow: 0))
        stitcher.setFooterHeight(20)
        #expect(stitcher.totalHeight == 100)

        // A rebase re-detects the fixed regions and calls this again; the body
        // must not lose another footer's worth of rows.
        stitcher.setFooterHeight(20)
        #expect(stitcher.totalHeight == 100)

        let merged = try #require(stitcher.mergedImage)
        #expect(merged.height == 100)
        #expect(abs(red(merged, row: 79) - 79.0 / 255.0) < 0.01)
        #expect(abs(red(merged, row: 80) - 80.0 / 255.0) < 0.01)
    }

    @Test func footerTallerThanBodyIsIgnored() {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100))
        stitcher.setFooterHeight(200)
        #expect(stitcher.mergedImage?.height == 100)
    }

    /// Many sequential stitches must stay contiguous and ordered now that each
    /// frame is stored as its own segment instead of re-compositing the body.
    @Test func manyStitchesKeepRowsInOrder() throws {
        let stitcher = ScrollStitcher()
        stitcher.setInitialFrame(TestSupport.makeRowIndexedImage(height: 100, firstRow: 0))

        for step in 1...5 {
            let result = stitcher.stitch(
                newFrame: TestSupport.makeRowIndexedImage(height: 100, firstRow: step * 30),
                detectedOffset: 30
            )
            guard case .stitched = result else {
                Issue.record("expected .stitched at step \(step), got \(result)")
                return
            }
        }

        #expect(stitcher.totalHeight == 250)
        let merged = try #require(stitcher.mergedImage)
        #expect(merged.height == 250)
        for row in stride(from: 0, to: 250, by: 29) {
            #expect(abs(red(merged, row: row) - CGFloat(row) / 255.0) < 0.01)
        }
    }

    @Test(arguments: [CGSize(width: 63, height: 100), CGSize(width: 64, height: 99)])
    func changedPixelSizeNeverStretchesRowsToFitTheFirstFrame(_ size: CGSize) async throws {
        let first = TestSupport.makeRowIndexedImage(width: 64, height: 100)
        let next = TestSupport.makeRowIndexedImage(width: Int(size.width), height: Int(size.height), firstRow: 20)
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(captureRect: CGRect(x: 0, y: 0, width: 32, height: 50), displayID: 1))
        ScrollCaptureFrameQueue([first, next]).replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, _, _ in 20 }
        let (image, failure, _) = await captureResult(controller)
        #expect(image?.height == 100)
        #expect(image?.width == 64)
        #expect(failure?.message.contains("尺寸") == true)
    }

    @Test(arguments: [1, 2, 3, 4])
    func displayChangeRejectsEvenAnIdenticallySizedFrame(_ changeAt: Int) async {
        let frames = [0, 20].map { TestSupport.makeRowIndexedImage(width: 64, height: 100, firstRow: $0) }
        let controller = ScrollCaptureController(
            config: ScrollCaptureConfig(captureRect: CGRect(x: 0, y: 0, width: 32, height: 50), displayID: 1))
        let checks = CaptureCallCounter()
        controller.displayIsValid = { await checks.tick() < changeAt }
        let queue = ScrollCaptureFrameQueue(frames)
        queue.replayUntilDone(on: controller)
        controller.verticalOffsetOverride = { _, _, _ in 20 }
        let (image, failure, limit) = await captureResult(controller)
        #expect(image?.height == (changeAt > 2 ? 100 : nil))
        #expect(failure?.message.contains("显示器") == true)
        #expect(!limit)
        #expect(await checks.value == changeAt)
        if changeAt == 1 || changeAt == 3 { #expect(await queue.next() != nil) }
    }

    @Test func fullDisplayConfigurationCapturesNativePixelsWithoutSourceRect() {
        let config = ScreenCaptureService.fullDisplayConfiguration(
            displaySize: CGSize(width: 700, height: 450), scale: 2)
        #expect(config.width == 1400)
        #expect(config.height == 900)
        #expect(config.sourceRect == .zero)
        #expect(config.captureResolution == .best)
        #expect(!config.showsCursor)
    }

    @Test func fullDisplayFrameCropsToSelectionPixels() throws {
        let full = TestSupport.makeRowIndexedImage(width: 400, height: 200)
        let cropped = try #require(
            ScrollCaptureController.cropFrame(
                full,
                captureRect: CGRect(x: 20, y: 10, width: 100, height: 50),
                displaySize: CGSize(width: 200, height: 100)))
        #expect(cropped.width == 200)
        #expect(cropped.height == 100)
        #expect(abs(red(cropped, row: 0) * 255 - 20) < 0.5)
        #expect(abs(red(cropped, row: 99) * 255 - 119) < 0.5)
    }

    private func red(_ image: CGImage, row: Int) -> CGFloat {
        TestSupport.color(of: image, x: 0, y: row)?.redComponent ?? -1
    }
}

/// Sticky header/footer detection by comparing pixel rows of consecutive frames.
struct HeaderDetectorTests {
    @Test func detectsIdenticalTopRows() {
        let (first, second) = makeFrames(matchingTop: 10)
        #expect(HeaderDetector.detectHeaderHeight(frame1: first, frame2: second) == 10)
    }

    @Test func detectsIdenticalBottomRows() {
        let (first, second) = makeFrames(matchingBottom: 10)
        #expect(HeaderDetector.detectFooterHeight(frame1: first, frame2: second) == 10)
    }

    @Test func identicalFramesCannotEstablishFixedBoundaries() {
        let frame = TestSupport.makeRowIndexedImage(height: 100)
        #expect(ScrollFixedRegions.detect(frame1: frame, frame2: frame) == ScrollFixedRegions())
    }

    @Test func differentFramesDetectNothing() {
        let (first, second) = makeFrames()
        #expect(HeaderDetector.detectHeaderHeight(frame1: first, frame2: second) == 0)
        #expect(HeaderDetector.detectFooterHeight(frame1: first, frame2: second) == 0)
    }

    @Test func oneMatchingRowIsNoiseNotAFixedRegion() {
        let (first, second) = makeFrames(matchingTop: 1, matchingBottom: 1)
        #expect(HeaderDetector.detectHeaderHeight(frame1: first, frame2: second) == 0)
        #expect(HeaderDetector.detectFooterHeight(frame1: first, frame2: second) == 0)
    }

    @Test func tinyOrNarrowFramesDetectNothing() {
        let tiny = TestSupport.makeRowIndexedImage(height: 3)
        #expect(HeaderDetector.detectHeaderHeight(frame1: tiny, frame2: tiny) == 0)

        let narrow = TestSupport.makeRowIndexedImage(width: 16, height: 100)
        #expect(HeaderDetector.detectHeaderHeight(frame1: narrow, frame2: narrow) == 0)
    }

    @Test func nonRGBFramesDetectNothing() throws {
        let bytes = Data(repeating: 0, count: 64 * 100)
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let gray = try #require(
            CGImage(
                width: 64,
                height: 100,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: 64,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent))

        // Reading RGB bytes from a 1-byte-per-pixel image would run out of bounds.
        #expect(HeaderDetector.detectHeaderHeight(frame1: gray, frame2: gray) == 0)
        #expect(HeaderDetector.detectFooterHeight(frame1: gray, frame2: gray) == 0)
    }

    @Test func toleranceAbsorbsSubPixelDifferences() {
        let base = (0..<100).map { UInt8($0) }
        var withinTolerance = base.map { UInt8((Int($0) + 100) % 256) }
        for row in 0..<10 {
            withinTolerance[row] = UInt8((Int(base[row]) + 2) % 256)
        }
        #expect(
            HeaderDetector.detectHeaderHeight(
                frame1: TestSupport.makeRowImage(rowValues: base),
                frame2: TestSupport.makeRowImage(rowValues: withinTolerance)
            ) == 10)

        var beyondTolerance = base.map { UInt8((Int($0) + 100) % 256) }
        for row in 0..<10 {
            beyondTolerance[row] = UInt8((Int(base[row]) + 3) % 256)
        }
        #expect(
            HeaderDetector.detectHeaderHeight(
                frame1: TestSupport.makeRowImage(rowValues: base),
                frame2: TestSupport.makeRowImage(rowValues: beyondTolerance)
            ) == 0)
    }

    @Test func scrollingAreaExcludesFixedRows() {
        let frame = TestSupport.makeRowIndexedImage(height: 100)
        let regions = ScrollFixedRegions(header: 10, footer: 20)
        #expect(
            regions.scrollingArea(in: frame) == CGRect(x: 0, y: 10, width: 32, height: 70))
        #expect(
            ScrollFixedRegions(header: 60, footer: 50)
                .scrollingArea(in: frame) == nil)
    }

    /// `matchingTop`/`matchingBottom` rows keep the first frame's value; every
    /// other row shifts by 100 so it can never match by accident.
    private func makeFrames(
        matchingTop: Int = 0,
        matchingBottom: Int = 0
    ) -> (CGImage, CGImage) {
        let base = (0..<100).map { UInt8($0) }
        var second = base.map { UInt8((Int($0) + 100) % 256) }
        for row in 0..<matchingTop {
            second[row] = base[row]
        }
        for offset in 0..<matchingBottom {
            second[99 - offset] = base[99 - offset]
        }
        return (
            TestSupport.makeRowImage(rowValues: base),
            TestSupport.makeRowImage(rowValues: second)
        )
    }
}
