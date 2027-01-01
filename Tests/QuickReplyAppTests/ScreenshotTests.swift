import AppKit
import QuickReplyCore
import ScreenCaptureKit
import Testing

@testable import QuickReply

/// Screenshot flow: geometry, tool mapping, clipboard/save output and offscreen
/// rendering. System capture is replaced by synthetic images at every test layer.
@MainActor
struct ScreenshotTests {
    private let pasteboards = TestPasteboards()

    @Test func timedOutEnumerationKeepsItsSlotUntilTheSystemReturns() async throws {
        let discovery = WindowDiscovery()
        let timeout = TestSupport.captureTimeout(after: 15)
        let (started, start) = AsyncStream<Void>.makeStream()
        let (stalled, release) = AsyncStream<Void>.makeStream()
        let (finished, finish) = AsyncStream<Void>.makeStream()
        // Simulate a system callback which does not observe the caller's cancellation.
        let system = Task { for await _ in stalled {} }
        defer { release.finish() }
        let request = Task {
            try await ScreenshotCoordinator.captureWithTimeout(15, scheduleTimeout: timeout.schedule) {
                defer { finish.finish() }
                return try await discovery.perform(.capture) {
                    start.finish()
                    await system.value
                    return 1
                }
            }
        }
        for await _ in started {}
        await timeout.advance()
        await #expect(throws: ScreenshotError.timedOut) { _ = try await request.value }
        let result = try await discovery.perform(.capture) {
            do {
                _ = try await discovery.perform(.capture) {
                    Issue.record("A third system lookup must not start")
                    return 0
                }
            } catch ScreenCaptureError.failed(let reason) {
                #expect(reason.contains("繁忙"))
            }
            return 2
        }
        #expect(result == 2)
        release.finish()
        for await _ in finished {}
        let recovered = try await discovery.perform(.capture) {
            try await discovery.perform(.capture) { 3 }
        }
        #expect(recovered == 3)
    }

    @Test func stalledSuggestionsCannotConsumeCaptureCapacity() async throws {
        let discovery = WindowDiscovery()
        let value = try await discovery.perform(.suggestions) {
            let duplicate = try? await discovery.perform(.suggestions) { 9 }
            #expect(duplicate == nil)
            return try await discovery.perform(.capture) {
                try await discovery.perform(.capture) { 12 }
            }
        }
        #expect(value == 12)
        do {
            try await discovery.perform(.suggestions) { throw ScreenCaptureError.permissionDenied }
            Issue.record("Permission failure should be preserved")
        } catch ScreenCaptureError.permissionDenied {}
        let next = try await discovery.perform(.suggestions) { 42 }
        #expect(next == 42)
    }

    @Test func cancelledEnumerationNeitherStartsNorAcceptsALateResult() async throws {
        let discovery = WindowDiscovery()
        for beforeStart in [false, true] {
            let request = Task {
                if beforeStart { withUnsafeCurrentTask { $0?.cancel() } }
                return try await discovery.perform(.suggestions) {
                    #expect(!beforeStart)
                    withUnsafeCurrentTask { $0?.cancel() }
                    return 1
                }
            }
            await #expect(throws: CancellationError.self) { _ = try await request.value }
        }
        let next = try await discovery.perform(.suggestions) { 2 }
        #expect(next == 2)
    }

    @Test(arguments: ["complete", "late", "missing", "closed", "closedDuringRetry", "denied"])
    func freezeRequiresAllLiveOverlaysInOneEnumeration(_ scenario: String) async throws {
        var queries: [Bool] = []
        do {
            let ids: Set<CGWindowID> = try await ScreenCaptureService.contentForCapture(
                visibleOnly: false,
                requiredIDs: {
                    if scenario == "closed" || (scenario == "closedDuringRetry" && queries.count == 2) { return [] }
                    return [10, 20]
                },
                discover: { visibleOnly in
                    queries.append(visibleOnly)
                    if scenario == "denied" { throw ScreenCaptureError.permissionDenied }
                    if scenario == "complete" || (scenario == "late" && queries.count == 2) { return [10, 20] }
                    return queries.count == 1 ? [10] : [20]
                },
                containsWindow: { @Sendable ids, id in ids.contains(id) }, missing: ScreenCaptureError.failed("浮层"))
            #expect(scenario != "missing" && scenario != "denied")
            if scenario == "complete" || scenario == "late" { #expect(ids == [10, 20]) }
        } catch ScreenCaptureError.failed(let reason) {
            #expect(scenario == "missing" && reason == "浮层")
        } catch ScreenCaptureError.permissionDenied {
            #expect(scenario == "denied")
        }
        #expect(queries == (["late", "missing", "closedDuringRetry"].contains(scenario) ? [false, false] : [false]))
    }

    @Test func captureWithTimeoutReturnsTheImage() async throws {
        let image = TestSupport.makeRowIndexedImage(height: 1)
        let result = try await ScreenshotCoordinator.captureWithTimeout(
            1,
            scheduleTimeout: { _, _ in },
            operation: { image }
        )
        #expect(result.width == image.width)
    }

    @Test func capturePixelSizeUsesTheDisplayScaleAndNeverCollapses() {
        let size = ScreenCaptureService.pixelSize(
            for: CGRect(x: 0, y: 0, width: 100.4, height: 50), scale: 2)
        #expect(size.width == 201)
        #expect(size.height == 100)

        let empty = ScreenCaptureService.pixelSize(for: .zero, scale: 2)
        #expect(empty.width == 1)
        #expect(empty.height == 1)
    }

    @Test(arguments: 0..<16) func captureWithTimeoutFailsWithoutRealWaiting(_ iteration: Int) async {
        let timeout = TestSupport.captureTimeout(after: 60)
        let (frames, continuation) = AsyncStream<CGImage?>.makeStream()
        let task = Task { () -> Result<CGImage, Error> in
            do {
                let image = try await ScreenshotCoordinator.captureWithTimeout(
                    60,
                    scheduleTimeout: timeout.schedule,
                    operation: {
                        for await _ in frames {}
                        return TestSupport.makeRowIndexedImage(height: 1)
                    }
                )
                return .success(image)
            } catch {
                return .failure(error)
            }
        }
        await timeout.advance()

        let result = await task.value
        continuation.finish()
        switch result {
        case .failure(let error): #expect((error as? ScreenshotError) == .timedOut)
        case .success: Issue.record("expected the bounded wait to time out")
        }
    }

    @Test(arguments: [false, true])
    func captureTimeoutCancelsWithoutRealWaiting(operationThrows: Bool) async {
        let fallback = TestSupport.makeRowIndexedImage(height: 1)
        let timeout = TestSupport.captureTimeout(after: 60)
        let cancelled = LockedFlag()
        let (frames, continuation) = AsyncStream<CGImage?>.makeStream()
        let task = Task { () -> Result<CGImage, Error> in
            do {
                let image = try await ScreenshotCoordinator.captureWithTimeout(
                    60,
                    scheduleTimeout: timeout.schedule,
                    operation: {
                        try await withTaskCancellationHandler {
                            for await _ in frames {}
                            if operationThrows { try Task.checkCancellation() }
                            return fallback
                        } onCancel: {
                            cancelled.set()
                        }
                    }
                )
                return .success(image)
            } catch {
                return .failure(error)
            }
        }
        await timeout.advance()

        let result = await task.value
        continuation.finish()
        // The cancellation handler may run after the raced task resumes;
        // waiting for the flag is deterministic where a yield is not.
        await cancelled.waitUntilSet()
        guard case .failure(let error) = result else {
            Issue.record("a timed-out capture must not return an image")
            return
        }
        #expect((error as? ScreenshotError) == .timedOut)
        #expect(cancelled.value)
    }

    // MARK: - Geometry

    @Test func imageRectFitsAndCentersWithoutUpscaling() {
        let rect = ScreenshotGeometry.imageRect(
            imageSize: CGSize(width: 200, height: 100),
            in: CGRect(x: 0, y: 0, width: 400, height: 300)
        )
        #expect(rect == CGRect(x: 100, y: 100, width: 200, height: 100))
    }

    @Test func imageRectShrinksLargeImage() {
        let rect = ScreenshotGeometry.imageRect(
            imageSize: CGSize(width: 1000, height: 500),
            in: CGRect(x: 0, y: 0, width: 400, height: 400)
        )
        #expect(rect.width == 400)
        #expect(rect.height == 200)
        #expect(rect.minX == 0)
        #expect(rect.minY == 100)
    }

    @Test func imageAndViewPointsRoundTrip() {
        let imageSize = CGSize(width: 800, height: 600)
        let imageRect = CGRect(x: 20, y: 30, width: 400, height: 300)
        let imagePoint = CGPoint(x: 123, y: 456)
        let viewRect = ScreenshotGeometry.viewRect(
            fromImage: CGRect(origin: imagePoint, size: CGSize(width: 10, height: 10)),
            imageRect: imageRect,
            imageSize: imageSize
        )
        let back = ScreenshotGeometry.imagePoint(
            fromView: CGPoint(x: viewRect.minX, y: viewRect.minY),
            imageRect: imageRect,
            imageSize: imageSize
        )
        #expect(abs(back.x - imagePoint.x) < 0.001)
        #expect(abs(back.y - imagePoint.y) < 0.001)
    }

    @Test func pixelSizeUsesBackingScale() {
        let selection = ScreenshotSelection(
            rect: CGRect(x: 0, y: 0, width: 100, height: 50),
            displayID: CGMainDisplayID(),
            scale: 2,
            screenFrame: .zero,
            screenVisibleFrame: .zero
        )
        #expect(selection.pixelSize == CGSize(width: 200, height: 100))
    }

    @Test func cropSnapshotUsesSelectionScaleAndTopLeftOrigin() throws {
        let snapshot = TestSupport.makeRowIndexedImage(width: 40, height: 60)
        let crop = try #require(
            ScreenshotGeometry.cropSnapshot(
                snapshot,
                to: CGRect(x: 5, y: 10, width: 15, height: 12),
                displaySize: CGSize(width: 20, height: 30)
            )
        )
        #expect(crop.width == 30)
        #expect(crop.height == 24)
        let top = try #require(TestSupport.color(of: crop, x: 0, y: 0))
        let bottom = try #require(TestSupport.color(of: crop, x: 29, y: 23))
        #expect(abs(top.redComponent - 20 / 255) < 0.02)
        #expect(abs(bottom.redComponent - 43 / 255) < 0.02)

        #expect(
            ScreenshotGeometry.cropSnapshot(snapshot, to: .zero, displaySize: CGSize(width: 20, height: 30)) == nil,
            "an empty selection must not produce an image")
        #expect(
            ScreenshotGeometry.cropSnapshot(
                snapshot, to: CGRect(x: 80, y: 80, width: 10, height: 10), displaySize: CGSize(width: 20, height: 30))
                == nil,
            "a crop outside the display snapshot is discarded")
    }

    @Test(arguments: [false, true])
    func bothFrozenPathsUseActualHeightAndWidth(_ pending: Bool) async throws {
        let screen = CGRect(x: -100, y: 50, width: 100, height: 100)
        let rect = CGRect(x: 4, y: 20, width: 32, height: 30)
        let pixels = TestSupport.makeRowIndexedImage(width: 150, height: 120)
        let overlay = CaptureOverlayController(prepareSnapshots: { { _, _ in pixels } })
        let view = CaptureOverlayView(screenFrame: screen, scale: 2)
        if pending {
            let selection = ScreenshotSelection(
                rect: CGRect(origin: .zero, size: screen.size), displayID: 2, scale: 2,
                screenFrame: screen, screenVisibleFrame: screen)
            overlay.scheduleDeadline = TestSupport.captureTimeout(after: 15).schedule
            overlay.beginSnapshots([(view, selection)], excluding: [])
        } else {
            view.setFrozenSnapshot(pixels)
        }
        let region = try #require(overlay.takeSnapshot(from: view, rect: rect))
        let image = try await region.image(in: rect)
        #expect(image.width == 48 && image.height == 36)
        let top = try #require(TestSupport.color(of: image, x: 0, y: 0))
        #expect(abs(top.redComponent - 24 / 255) < 0.01)
        let bottom = try #require(TestSupport.color(of: image, x: 47, y: 35))
        #expect(abs(bottom.redComponent - 59 / 255) < 0.01)
    }

    @Test func focusRestorationRequiresOurAppToStillOwnTheForeground() {
        func restores(_ previous: pid_t?, _ frontmost: pid_t?, terminated: Bool = false) -> Bool {
            ScreenshotFocus.shouldRestore(
                previous: previous, terminated: terminated, frontmost: frontmost, own: 10)
        }
        #expect(restores(20, 10))
        #expect(!restores(20, 30))
        #expect(!restores(20, 20))
        #expect(!restores(20, nil))
        #expect(!restores(20, 10, terminated: true))
        #expect(!restores(nil, 10))
        #expect(!restores(-1, 10))
        #expect(!restores(10, 10))
    }

    @Test func modalAlertRechecksFocusAfterTheModalLoop() {
        _ = NSApplication.shared
        let previous = NSRunningApplication.current
        var activations = 0
        var didRun = false
        var checkedAfterDismissal = false

        ModalAlertPresenter.present(
            NSAlert(),
            frontmost: {
                checkedAfterDismissal = didRun
                return didRun ? nil : previous
            },
            activate: { _ in activations += 1 },
            run: { _ in
                didRun = true
                return .alertSecondButtonReturn
            }
        )

        #expect(didRun)
        #expect(checkedAfterDismissal)
        #expect(activations == 0)
    }

    // MARK: - Flow reentrancy

    @Test(arguments: [ScreenCaptureError.permissionDenied, .noDisplay])
    func failedDiscoveryKeepsItsCauseAndAllowsANewFrozenFrame(_ cause: ScreenCaptureError) async throws {
        let screen = CGRect(x: 0, y: 0, width: 40, height: 20)
        let selection = ScreenshotSelection(
            rect: screen, displayID: 1, scale: 2,
            screenFrame: screen, screenVisibleFrame: screen)
        let view = CaptureOverlayView(screenFrame: screen, scale: 2)
        let overlay = CaptureOverlayController(prepareSnapshots: { throw cause })
        overlay.scheduleDeadline = TestSupport.captureTimeout(after: 15).schedule
        overlay.beginSnapshots([(view, selection)], excluding: [])
        let region = try #require(overlay.takeSnapshot(from: view, rect: screen))
        overlay.cancel()
        let coordinator = ScreenshotCoordinator(settings: TestSupport.makeSettings())
        let failure: Error? = await withCheckedContinuation { continuation in
            coordinator.capture(selection, frozen: region, onFailure: { continuation.resume(returning: $0) }) {
                _ in continuation.resume(returning: nil)
            }
        }
        #expect((failure as? ScreenCaptureError)?.errorDescription == cause.errorDescription)
        #expect(!coordinator.isCaptureUIActive)
        let retry = TestSupport.makeRowIndexedImage(width: 80, height: 40)
        var received: CGImage?
        coordinator.capture(selection, frozen: .ready(retry)) { received = $0 }
        #expect(received === retry)
        #expect(!coordinator.isCaptureUIActive)
    }

    @Test(arguments: [nil, ScreenshotError.encodingFailed, .timedOut])
    func immediateConfirmationWaitsForTheOriginalSnapshot(failure: ScreenshotError?) async {
        let screen = CGRect(x: 0, y: 0, width: 40, height: 20)
        let view = CaptureOverlayView(screenFrame: screen, scale: 2)
        let overlay = CaptureOverlayController(prepareSnapshots: {
            { _, _ in
                if let failure { throw failure }
                return TestSupport.makeRowIndexedImage(width: 80, height: 40)
            }
        })
        var selection = ScreenshotSelection(
            rect: screen, displayID: 1, scale: 2, screenFrame: screen, screenVisibleFrame: screen)
        overlay.scheduleDeadline = TestSupport.captureTimeout(after: 15).schedule
        overlay.beginSnapshots([(view, selection)], excluding: [])
        selection = ScreenshotSelection(
            rect: CGRect(x: 4, y: 2, width: 10, height: 5),
            displayID: 1, scale: 2, screenFrame: screen, screenVisibleFrame: screen)
        let region = overlay.takeSnapshot(from: view, rect: selection.rect)
        overlay.cancel()
        let coordinator = ScreenshotCoordinator(settings: TestSupport.makeSettings())
        let result: Result<CGImage, Error> = await withCheckedContinuation { continuation in
            coordinator.capture(selection, frozen: region, onFailure: { continuation.resume(returning: .failure($0)) })
            {
                continuation.resume(returning: .success($0))
            }
            #expect(coordinator.isCaptureUIActive)
        }
        switch result {
        case .success(let image):
            #expect(failure == nil)
            #expect(image.width == 20 && image.height == 10)
        case .failure(let error):
            #expect(failure != nil && error as? ScreenshotError == failure)
        }
        #expect(!coordinator.isCaptureUIActive)
    }

    @Test func absentOrUncroppableFreezeNeverReachesExport() async {
        let image = TestSupport.makeRowIndexedImage(width: 10, height: 10)
        let coordinator = ScreenshotCoordinator(settings: TestSupport.makeSettings())
        let selection = ScreenshotSelection(
            rect: CGRect(x: 40, y: 20, width: 10, height: 10), displayID: 1,
            scale: 1, screenFrame: .zero, screenVisibleFrame: .zero)
        for region: FrozenRegion? in [nil, .pending(Task { image }, displaySize: CGSize(width: 10, height: 10))] {
            let error: Error? = await withCheckedContinuation { continuation in
                coordinator.capture(selection, frozen: region, onFailure: { continuation.resume(returning: $0) }) {
                    _ in continuation.resume(returning: nil)
                }
            }
            #expect(error as? ScreenshotError == .missingFrozenImage)
            #expect(!coordinator.isCaptureUIActive)
        }
    }

    @Test(arguments: [false, true])
    func displayEnumerationIsSharedOnlyWithinOneFreeze(_ fails: Bool) async throws {
        actor Counter {
            var count = 0
            func record() { count += 1 }
        }
        let enumerations = Counter()
        let captures = Counter()
        let overlay = CaptureOverlayController(prepareSnapshots: {
            await enumerations.record()
            if fails { throw ScreenCaptureError.permissionDenied }
            return { selection, ids in
                await captures.record()
                #expect(ids == [91, 92, 93])
                if selection.displayID == 2 { throw ScreenCaptureError.noDisplay }
                return TestSupport.makeRowIndexedImage(width: Int(selection.pixelSize.width), height: 20)
            }
        })
        let screen = CGRect(x: 0, y: 0, width: 40, height: 20)
        for round in 1...2 {
            let targets = (1...3).map { index in
                (
                    CaptureOverlayView(screenFrame: screen, scale: CGFloat(index)),
                    ScreenshotSelection(
                        rect: screen, displayID: UInt32(index), scale: CGFloat(index),
                        screenFrame: screen, screenVisibleFrame: screen)
                )
            }
            overlay.scheduleDeadline = TestSupport.captureTimeout(after: 15).schedule
            overlay.beginSnapshots(targets, excluding: [91, 92, 93])
            let tasks = targets.compactMap { view, _ -> Task<CGImage, Error>? in
                guard case .pending(let task, _) = overlay.takeSnapshot(from: view, rect: screen) else { return nil }
                return task
            }
            #expect(tasks.count == 3)
            for (index, task) in tasks.enumerated() {
                do {
                    let image = try await task.value
                    #expect(!fails && index != 1)
                    #expect(image.width == (index + 1) * 40)
                } catch ScreenCaptureError.permissionDenied {
                    #expect(fails)
                } catch ScreenCaptureError.noDisplay {
                    #expect(!fails && index == 1)
                }
            }
            #expect(await enumerations.count == round)
            #expect(await captures.count == (fails ? 0 : 3 * round))
        }
        overlay.cancel()
    }

    @Test func confirmingOneDisplayDuringDiscoveryDiscardsItsSibling() async throws {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let (events, started) = AsyncStream<Void>.makeStream()
        let overlay = CaptureOverlayController(prepareSnapshots: {
            started.finish()
            for await _ in gate {}
            return { selection, _ in
                #expect(selection.displayID == 2)
                return TestSupport.makeRowIndexedImage(width: 40, height: 20)
            }
        })
        let screen = CGRect(x: 0, y: 0, width: 40, height: 20)
        let targets = [1, 2].map { id in
            (
                CaptureOverlayView(screenFrame: screen, scale: 1),
                ScreenshotSelection(
                    rect: screen, displayID: UInt32(id), scale: 1,
                    screenFrame: screen, screenVisibleFrame: screen)
            )
        }
        overlay.scheduleDeadline = TestSupport.captureTimeout(after: 15).schedule
        overlay.beginSnapshots(targets, excluding: [])
        for await _ in events {}
        guard case .pending(let task, _) = overlay.takeSnapshot(from: targets[1].0, rect: screen) else {
            release.finish()
            Issue.record("The selected screen must survive dismissal")
            return
        }
        overlay.cancel()
        release.finish()
        let selected = try await task.value
        #expect(selected.width == 40)
        #expect(targets[0].0.frozenSnapshot == nil)
    }

    @Test func dismissingTheOverlayDiscardsOtherDisplaySnapshots() {
        let screen = CGRect(x: 0, y: 0, width: 20, height: 20)
        let view = CaptureOverlayView(screenFrame: screen, scale: 1)
        let overlay = CaptureOverlayController(prepareSnapshots: {
            { _, _ in
                Issue.record("Cancelled before capture started")
                throw ScreenshotError.encodingFailed
            }
        })
        let selection = ScreenshotSelection(
            rect: screen, displayID: 1, scale: 1, screenFrame: screen, screenVisibleFrame: screen)
        overlay.scheduleDeadline = TestSupport.captureTimeout(after: 15).schedule
        overlay.beginSnapshots([(view, selection)], excluding: [])
        overlay.cancel()
        #expect(overlay.takeSnapshot(from: view, rect: screen) == nil)
    }

    @Test func frozenSelectionSkipsASecondCapture() async {
        let coordinator = ScreenshotCoordinator(settings: TestSupport.makeSettings())
        let frozen = TestSupport.makeRowIndexedImage(width: 20, height: 10)
        let selection = ScreenshotSelection(
            rect: CGRect(x: 0, y: 0, width: 10, height: 5),
            displayID: CGMainDisplayID(),
            scale: 2,
            screenFrame: .zero,
            screenVisibleFrame: .zero
        )
        var received: CGImage?
        coordinator.capture(selection, frozen: .ready(frozen)) { received = $0 }

        #expect(received?.width == 20 && received?.height == 10)
    }

    @Test func secondCaptureIsBlockedWhileAFlowIsActive() {
        #expect(!ScreenshotCoordinator.isBusy(overlay: false, editor: false, hud: false, capturing: false))
        #expect(ScreenshotCoordinator.isBusy(overlay: true, editor: false, hud: false, capturing: false))
        #expect(ScreenshotCoordinator.isBusy(overlay: false, editor: true, hud: false, capturing: false))
        #expect(ScreenshotCoordinator.isBusy(overlay: false, editor: false, hud: true, capturing: false))
        #expect(ScreenshotCoordinator.isBusy(overlay: false, editor: false, hud: false, capturing: true))
        #expect(
            ScreenshotCoordinator.isBusy(
                overlay: false, editor: false, hud: false, capturing: false, postProcessing: true))
    }

    // MARK: - Output

    @Test func smallEditorCropReleasesTheDisplayBackingAndPreservesNativeRows() throws {
        let screen = CGRect(x: -1024, y: 50, width: 1024, height: 512)
        let rect = CGRect(x: 14, y: 20, width: 32, height: 16)
        let selection = ScreenshotSelection(
            rect: rect, displayID: 2, scale: 2, screenFrame: screen, screenVisibleFrame: screen)
        weak var backing: NSData?
        let output = try autoreleasepool {
            let source = TestSupport.makeRowIndexedImage(width: 2048, height: 1024)
            let bytes = try #require(source.dataProvider?.data) as NSData
            backing = bytes
            let provider = try #require(CGDataProvider(data: bytes))
            let display = try #require(
                CGImage(
                    width: source.width, height: source.height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: source.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: source.bitmapInfo,
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
            let crop = try #require(ScreenshotGeometry.cropSnapshot(display, to: rect, displaySize: screen.size))
            let result = try #require(ScreenshotCoordinator.editorImage(crop, objects: [], selection: selection))
            #expect(result !== crop)
            #expect(result.colorSpace == display.colorSpace)
            #expect(result.bytesPerRow < display.bytesPerRow)
            return result
        }
        #expect(backing == nil)
        #expect(output.width == 64 && output.height == 32)
        #expect(selection.outputScale(for: output) == 2)
        for row in [0, 12, 31] {
            let color = try #require(TestSupport.color(of: output, x: 63, y: row))
            #expect(abs(color.redComponent - CGFloat(row + 40) / 255) < 0.01)
            #expect(color.alphaComponent == 1)
        }
    }

    @Test func onlyPlainSmallEditorCropsNeedADetachedBitmap() throws {
        let screen = CGRect(x: 0, y: 0, width: 400, height: 200)
        let selection = ScreenshotSelection(
            rect: CGRect(x: 0, y: 0, width: 100, height: 80), displayID: 1,
            scale: 1, screenFrame: screen, screenVisibleFrame: screen)
        let image = TestSupport.makeRowIndexedImage(width: 100, height: 80)
        var attempts = 0
        func failedCopy(_ source: CGImage) -> CGImage? {
            attempts += 1
            return nil
        }
        #expect(
            ScreenshotCoordinator.editorImage(image, objects: [], selection: selection, snapshot: failedCopy) === image)
        #expect(attempts == 1)
        let full = ScreenshotSelection(
            rect: screen, displayID: 1, scale: 1, screenFrame: screen, screenVisibleFrame: screen)
        #expect(ScreenshotCoordinator.editorImage(image, objects: [], selection: full, snapshot: failedCopy) === image)
        let grayContext = try #require(
            CGContext(
                data: nil, width: 100, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        let gray = try #require(grayContext.makeImage())
        #expect(
            ScreenshotCoordinator.editorImage(gray, objects: [], selection: selection, snapshot: failedCopy) === gray)
        let mask = PixelateObject(
            rect: CGRect(x: 12, y: 10, width: 48, height: 46), blockSize: 12, pixelationBuilder: { _, _ in nil })
        #expect(
            ScreenshotCoordinator.editorImage(image, objects: [mask], selection: selection, snapshot: failedCopy) == nil
        )
        #expect(attempts == 1)
    }

    @Test func flattenClipsQuickBarAnnotationsToTheSelection() throws {
        let image = TestSupport.makeImage(width: 200, height: 100)
        let rectangle = RectangleObject(
            rect: CGRect(x: -20, y: -20, width: 50, height: 50),
            style: StrokeStyle(lineWidth: 2)
        )

        let flattened = try #require(ScreenshotCoordinator.flatten(image, [rectangle]))

        #expect(flattened.width == 200)
        #expect(flattened.height == 100)
    }

    @Test func mismatchedFrozenPixelsKeepTheMaskAcrossCopyEditAndRecognition() async throws {
        let screen = CGRect(x: -800, y: 20, width: 800, height: 300)
        let rect = CGRect(x: 100, y: 10, width: 200, height: 100)
        let selection = ScreenshotSelection(
            rect: rect, displayID: 2, scale: 2,
            screenFrame: screen, screenVisibleFrame: screen)
        let pixels = TestSupport.makeImage(width: 200, height: 120, color: .white)
        let mask = PixelateObject(rect: CGRect(x: 300, y: 140, width: 80, height: 50), blockSize: 12) {
            @Sendable crop, _ in
            #expect(crop.width == 40 && crop.height == 30)
            return TestSupport.makeImage(width: 1, height: 1, color: .black)
        }
        let box = RectangleObject(
            rect: CGRect(x: 40, y: 40, width: 80, height: 40),
            style: StrokeStyle(color: .black, filled: true))
        let objects: [any AnnotationObject] = [box, mask]
        let canvas = selection.annotationSize
        let edit = try #require(ScreenshotCoordinator.flatten(pixels, objects, annotationSize: canvas))
        #expect(edit.width == 200 && edit.height == 120)
        for (x, y) in [(21, 25), (151, 85), (189, 113)] {
            let color = try #require(TestSupport.color(of: edit, x: x, y: y))
            #expect(color.redComponent < 0.1)
        }
        let outside = try #require(TestSupport.color(of: edit, x: 149, y: 85))
        #expect(outside.redComponent > 0.9)
        #expect(selection.outputScale(for: pixels) == 1)
        let data = try #require(
            ScreenshotCoordinator.quickCopyPNGData(
                pixels, objects: objects, scale: selection.outputScale(for: pixels), annotationSize: canvas))
        #expect(ScreenshotService.pngData(from: edit) == data)
        _ = try await ScreenshotText.extract(.ready(pixels), rect: rect, objects: objects, annotationSize: canvas) {
            #expect(ScreenshotService.pngData(from: $0) == data)
            return "已遮挡"
        }
        #expect(mask.rect.origin == CGPoint(x: 300, y: 140))
        #expect(ScreenshotCoordinator.flatten(pixels, objects, annotationSize: .zero) == nil)
    }

    @Test func flattenAbortsWhenRedactionCannotBeRendered() {
        let image = TestSupport.makeImage(width: 200, height: 100)
        let pixelate = PixelateObject(
            rect: CGRect(x: 10, y: 10, width: 20, height: 20),
            blockSize: 10,
            pixelationBuilder: { _, _ in nil }
        )

        #expect(ScreenshotCoordinator.flatten(image, [pixelate]) == nil)
    }

    @Test(arguments: [CGFloat(1), CGFloat(2)])
    func editorPNGPreservesCaptureScale(scale: CGFloat) async throws {
        _ = NSApplication.shared
        let image = TestSupport.makeImage(width: 400, height: 200)
        let editor = AnnotationEditorController(image: image, scale: scale)
        defer { editor.close() }
        let encoded = await editor.exportAction(image, [])
        let data = try #require(encoded)
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide == 400)
        #expect(rep.pixelsHigh == 200)
        #expect(abs(rep.size.width - 400 / scale) < 0.5)
        #expect(abs(rep.size.height - 200 / scale) < 0.5)
        let outside = RectangleObject(rect: CGRect(x: -60, y: 230, width: 100, height: 40))
        let expanded = await editor.exportAction(image, [outside])
        let expandedData = try #require(expanded)
        let expandedRep = try #require(NSBitmapImageRep(data: expandedData))
        #expect(expandedRep.pixelsWide > 400)
        #expect(expandedRep.pixelsHigh > 200)
        #expect(abs(expandedRep.size.width - CGFloat(expandedRep.pixelsWide) / scale) < 0.5)
        #expect(abs(expandedRep.size.height - CGFloat(expandedRep.pixelsHigh) / scale) < 0.5)
    }

    @Test func quickCopyPreservesRetinaPointSizeWithAnnotations() throws {
        let image = TestSupport.makeImage(width: 400, height: 200)
        let object = RectangleObject(rect: CGRect(x: 10, y: 20, width: 100, height: 70))
        let data = try #require(ScreenshotCoordinator.quickCopyPNGData(image, objects: [object], scale: 2))
        let rep = try #require(NSBitmapImageRep(data: data))
        #expect(rep.pixelsWide == 400 && rep.pixelsHigh == 200)
        #expect(abs(rep.size.width - 200) < 0.5 && abs(rep.size.height - 100) < 0.5)
    }

    @Test func quickCopyEncodesAnnotatedPNG() throws {
        let image = TestSupport.makeImage(width: 120, height: 80)
        let rectangle = RectangleObject(rect: CGRect(x: 10, y: 10, width: 40, height: 30))

        let data = try #require(
            ScreenshotCoordinator.quickCopyPNGData(image, objects: [rectangle]))

        let decoded = try #require(NSBitmapImageRep(data: data))
        #expect(decoded.pixelsWide == image.width)
        #expect(decoded.pixelsHigh == image.height)
    }

    @Test func copyToPasteboardWritesPNG() throws {
        let pasteboard = pasteboards.make()
        let image = TestSupport.makeImage()
        let copy = ScreenshotService.preparePNGCopy(to: pasteboard)
        let data = try #require(ScreenshotService.pngData(from: image))
        try copy(data).get()
        #expect(pasteboard.data(forType: .png) == data)
    }

    @Test func screenshotReplacesTinyClipboardWithUnavailableFormat() throws {
        let board = pasteboards.make()
        let missing = NSPasteboard.PasteboardType("com.cacr92.test.unavailable")
        board.declareTypes([.string, missing], owner: nil)
        try #require(board.setString("a", forType: .string))
        let previous = try #require(board.pasteboardItems?.first)
        try #require(previous.data(forType: .string)?.count == 1)
        try #require(previous.types.contains(missing) && previous.data(forType: missing) == nil)

        let data = try #require(ScreenshotService.pngData(from: TestSupport.makeImage()))
        try ScreenshotService.preparePNGCopy(to: board)(data).get()

        #expect(board.data(forType: .png) == data)
        #expect(board.string(forType: .string) == nil)
        #expect(board.types?.contains(missing) == false)
    }

    @Test func copyFailureLeavesClipboardClearedAndReportsWriteError() throws {
        let board = pasteboards.make()
        board.clearContents()
        board.setString("旧内容", forType: .string)
        let version = board.changeCount

        let copy = ScreenshotService.preparePNGCopy(to: board) { board, _ in
            #expect(board.changeCount != version)
            #expect(board.types?.isEmpty ?? true)
            return false
        }
        let data = try #require(ScreenshotService.pngData(from: TestSupport.makeImage()))
        #expect(throws: ScreenshotError.clipboardWriteFailed) { try copy(data).get() }
        #expect(board.types?.isEmpty ?? true)
    }

    @Test func screenshotCopyPreservesChangesDuringEncoding() throws {
        let board = pasteboards.make()

        board.setString("开始复制", forType: .string)
        let copy = ScreenshotService.preparePNGCopy(to: board)
        board.clearContents()
        board.setString("编码期间的新内容", forType: .string)
        let data = try #require(ScreenshotService.pngData(from: TestSupport.makeImage()))
        #expect(throws: ScreenshotError.clipboardChanged) { try copy(data).get() }
        #expect(board.string(forType: .string) == "编码期间的新内容")
        try ScreenshotService.preparePNGCopy(to: board)(data).get()
        #expect(board.data(forType: .png) == data)
    }

    @Test(arguments: [true, false])
    func screenshotPreservesAnExternalCopyDuringWrite(success: Bool) throws {
        let board = pasteboards.make()
        let copy = ScreenshotService.preparePNGCopy(to: board) { board, items in
            if success { #expect(board.writeObjects(items)) }
            board.clearContents()
            board.setString("外部新内容", forType: .string)
            return success
        }
        let data = try #require(ScreenshotService.pngData(from: TestSupport.makeImage()))
        #expect(throws: ScreenshotError.clipboardChanged) { try copy(data).get() }
        #expect(board.string(forType: .string) == "外部新内容")
    }

    @Test func saveWritesPNGFile() async throws {
        let directory = try TestSupport.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("shot.png")
        let editor = makeExportEditor()
        var closes = 0
        editor.onClose = { closes += 1 }
        let encoded = await editor.exportAction(editor.canvas.sourceImage, editor.canvas.document.objects)
        let data = try #require(encoded)
        let write = editor.writePNG(data, to: url)
        #expect(editor.canvas.isLocked && closes == 0)
        await write.value
        #expect(closes == 1 && !editor.canvas.isLocked)
        let saved = try Data(contentsOf: url)
        #expect(saved == data)
        try checkExportedAnnotation(saved)
    }

    @Test func captureErrorsCarryLocalizedMessages() {
        #expect(ScreenCaptureError.noDisplay.errorDescription == "没有找到可截图的显示器。")
        #expect(ScreenCaptureError.permissionDenied.errorDescription == "未获得“屏幕录制”权限。")
        #expect(ScreenCaptureError.failed("boom").errorDescription == "系统截图失败：boom")
        #expect(ScreenshotError.encodingFailed.localizedDescription.contains("缩小选区"))
        #expect(ScreenshotError.clipboardChanged.localizedDescription.contains("保留新内容"))
        #expect(ScreenshotError.clipboardWriteFailed.errorDescription == "截图未能写入剪贴板，请重试。")
    }

    @Test func captureErrorsClassifyBySystemCodeNotPreflight() {
        let declined = NSError(
            domain: SCStreamErrorDomain,
            code: SCStreamError.Code.userDeclined.rawValue
        )
        let classified = ScreenCaptureService.classify(declined)
        #expect((classified as? ScreenCaptureError)?.errorDescription == "未获得“屏幕录制”权限。")

        // A stale preflight must not turn an ordinary failure into a permission error.
        let other = NSError(domain: "com.example.capture", code: -1)
        let ordinary = ScreenCaptureService.classify(other)
        #expect(
            (ordinary as? ScreenCaptureError)?.errorDescription?.hasPrefix("系统截图失败：") == true)

        let preserved = ScreenCaptureService.classify(ScreenCaptureError.noDisplay)
        #expect((preserved as? ScreenCaptureError)?.errorDescription == "没有找到可截图的显示器。")
    }

    // MARK: - Permission

    @Test(arguments: [true, false], [true, false])
    func onlyAcceptedCaptureClearsClipboard(isBusy: Bool, granted: Bool) throws {
        let board = pasteboards.make()
        board.clearContents()
        try #require(board.setString("原内容", forType: .string))
        let version = board.changeCount
        var checked = false
        let startVersion = ScreenshotCoordinator.beginCapture(on: board, isBusy: isBusy) {
            checked = true
            #expect(board.changeCount == version)
            return granted
        }
        #expect(checked == !isBusy)
        #expect((startVersion != nil) == (!isBusy && granted))
        if let startVersion {
            #expect(startVersion == board.changeCount)
            #expect(board.changeCount != version)
            #expect(board.types?.isEmpty ?? true)
            board.clearContents()
            try #require(board.setString("刚复制", forType: .string))
            #expect(throws: ScreenshotError.clipboardChanged) {
                try ScreenshotService.copyRecognizedText("识别结果", to: board, expectedChangeCount: startVersion)
            }
            #expect(board.string(forType: .string) == "刚复制")
        } else {
            #expect(board.changeCount == version)
            #expect(board.string(forType: .string) == "原内容")
        }
    }

    @Test func permissionSettingsURLsDeepLinkToTheRightPanes() {
        #expect(
            ScreenshotPermission.settingsURL?.absoluteString.contains("Privacy_ScreenCapture")
                == true)
        #expect(
            AccessibilityPermission.settingsURL?.absoluteString.contains("Privacy_Accessibility")
                == true)
    }

    @Test func permissionGateRequestsOnlyWhenPreflightFails() {
        var requested = false
        let granted = ScreenshotPermission.ensure(
            hasAccess: { true },
            requestAccess: {
                requested = true
                return false
            }
        )
        #expect(granted)
        #expect(!requested, "a positive preflight must not ask the system again")
    }

    @Test func permissionGateHonoursAGrantAfterANegativePreflight() {
        // Preflight is known to report false while the grant is already in
        // place; the request's true answer must let the capture proceed.
        var requested = false
        let granted = ScreenshotPermission.ensure(
            hasAccess: { false },
            requestAccess: {
                requested = true
                return true
            }
        )
        #expect(granted)
        #expect(requested)
    }

    @Test func permissionGateReportsDenial() {
        #expect(
            !ScreenshotPermission.ensure(
                hasAccess: { false },
                requestAccess: { false }
            ))
    }

    // MARK: - Canvas

    @Test func switchingToolsInvalidatesTheCanvas() {
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage())
        // AppKit only tracks dirty state once the view belongs to a window.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.needsDisplay = false
        canvas.tool = .rectangle
        #expect(canvas.needsDisplay)
        canvas.needsDisplay = false
        canvas.tool = .select
        #expect(canvas.needsDisplay)
        window.contentView = nil
    }

    @Test func canvasMapsEveryToolToItsObject() {
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage())
        let start = CGPoint(x: 10, y: 20)
        let end = CGPoint(x: 60, y: 70)

        canvas.tool = .rectangle
        let rectangle = canvas.makeObject(from: start, to: end)
        #expect(rectangle is RectangleObject)
        #expect((rectangle as? RectangleObject)?.rect == CGRect(x: 10, y: 20, width: 50, height: 50))

        canvas.tool = .ellipse
        #expect(canvas.makeObject(from: start, to: end) is EllipseObject)

        canvas.tool = .arrow
        #expect(canvas.makeObject(from: start, to: end) is ArrowObject)

        canvas.tool = .line
        #expect(canvas.makeObject(from: start, to: end) is LineObject)

        canvas.tool = .freehand
        #expect(canvas.makeObject(from: start, to: end) is FreehandObject)

        canvas.tool = .pixelate
        #expect(canvas.makeObject(from: start, to: end) is PixelateObject)

        canvas.tool = .spotlight
        #expect(canvas.makeObject(from: start, to: end) is SpotlightObject)

        canvas.tool = .highlighter
        let highlight = canvas.makeObject(from: start, to: end) as? RectangleObject
        #expect(highlight?.style.filled == true)
        #expect(highlight?.style.opacity == 0.35)

        canvas.tool = .select
        #expect(canvas.makeObject(from: start, to: end) == nil)

        canvas.tool = .text
        #expect(canvas.makeObject(from: start, to: end) == nil)
    }

    @Test func canvasTextToolEditsInlineAndCommitsAtTheClickPoint() throws {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 200, height: 120))
        canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        canvas.layoutSubtreeIfNeeded()
        canvas.tool = .text

        canvas.beginTextEditing(at: CGPoint(x: 20, y: 30))
        let field = try #require(canvas.textEditorField)
        #expect(canvas.isEditingText)
        #expect(field.font?.pointSize == 28)
        #expect(field.textColor == canvas.currentStyle.color.nsColor)

        canvas.setTextEditingValue("所见即所得")
        // Return commits, exactly as typing does.
        field.keyDown(with: keyEvent(nil, characters: "\r", keyCode: 36))

        #expect(!canvas.isEditingText)
        #expect(canvas.textEditorField == nil)
        let text = try #require(canvas.document.objects.first as? TextObject)
        #expect(text.text == "所见即所得")
        #expect(text.origin == CGPoint(x: 20, y: 30))
        #expect(text.fontSize == 28)
    }

    @Test func canvasCommitsMultilineTextWithABoundedBox() throws {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 200, height: 120))
        canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        canvas.layoutSubtreeIfNeeded()
        canvas.tool = .text
        canvas.beginTextEditing(at: CGPoint(x: 20, y: 30))
        let field = try #require(canvas.textEditorField)

        canvas.setTextEditingValue("第一行")
        field.setSelectedRange(NSRange(location: (field.string as NSString).length, length: 0))
        // Shift+Return inserts a line break and keeps editing.
        field.keyDown(with: keyEvent(nil, characters: "\r", keyCode: 36, modifiers: [.shift]))
        field.insertText("第二行", replacementRange: field.selectedRange())
        #expect(canvas.isEditingText)
        #expect(field.string.contains("\n"))

        field.keyDown(with: keyEvent(nil, characters: "\r", keyCode: 36))
        let text = try #require(canvas.document.objects.first as? TextObject)
        #expect(text.text == "第一行\n第二行")
        let box = try #require(text.boxSize)
        #expect(box.height > text.fontSize)
    }

    @Test func inlineTextEditingSupportsUndo() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.tool = .text
        canvas.beginTextEditing(at: CGPoint(x: 20, y: 30))
        let field = try #require(canvas.textEditorField)
        #expect(field.allowsUndo)

        field.insertText("abc", replacementRange: NSRange(location: 0, length: 0))
        #expect(field.string == "abc")
        let undoManager = try #require(field.undoManager)
        #expect(undoManager.canUndo)

        undoManager.undo()
        #expect(field.string.isEmpty)
        window.contentView = nil
    }

    @Test func nudgeKeyRepeatRecordsOnlyOneUndoStep() throws {
        let (canvas, window) = makeCanvasWindow()
        let rectangle = RectangleObject(rect: CGRect(x: 20, y: 20, width: 40, height: 30))
        canvas.document.addObject(rectangle)
        let depth = canvas.document.undoDepth
        let start = rectangle.rect

        canvas.keyDown(with: keyEvent(window, characters: "\u{F701}", keyCode: 125))
        for _ in 0..<4 {
            canvas.keyDown(
                with: keyEvent(window, characters: "\u{F701}", keyCode: 125, isARepeat: true))
        }

        #expect(rectangle.rect.minY == start.minY + 5)
        #expect(canvas.document.undoDepth == depth + 1)
        canvas.document.undo()
        let restored = try #require(canvas.document.objects.first as? RectangleObject)
        #expect(restored.rect == start)
        window.contentView = nil
    }

    /// The click that finishes a label must not immediately start the next one.
    @Test func canvasClickFinishingTextDoesNotOpenAnotherEditor() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.tool = .text
        canvas.beginTextEditing(at: CGPoint(x: 20, y: 30))
        canvas.setTextEditingValue("标注")

        click(canvas, window, imagePoint: CGPoint(x: 120, y: 80))

        #expect(!canvas.isEditingText)
        #expect(canvas.textEditorField == nil)
        #expect(canvas.document.objects.count == 1)
        let text = try #require(canvas.document.objects.first as? TextObject)
        #expect(text.text == "标注")
        window.contentView = nil
    }

    @Test func canvasEscapeCancelsInlineText() throws {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 200, height: 120))
        canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        canvas.layoutSubtreeIfNeeded()
        canvas.tool = .text

        canvas.beginTextEditing(at: CGPoint(x: 20, y: 30))
        let field = try #require(canvas.textEditorField)
        canvas.setTextEditingValue("discard")
        field.keyDown(with: keyEvent(nil, characters: "\u{1b}", keyCode: 53))

        #expect(!canvas.isEditingText)
        #expect(canvas.document.objects.isEmpty)
    }

    /// Return belongs to the input method while a candidate is being composed;
    /// stealing it drops the candidate and commits the annotation early.
    @Test func returnDuringImeCompositionDoesNotCommitTheAnnotation() throws {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 200, height: 120))
        canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        canvas.layoutSubtreeIfNeeded()
        canvas.tool = .text
        canvas.beginTextEditing(at: CGPoint(x: 20, y: 30))
        let field = try #require(canvas.textEditorField)
        field.setMarkedText(
            "候选",
            selectedRange: NSRange(location: 2, length: 0),
            replacementRange: NSRange(location: 0, length: 0))
        #expect(field.hasMarkedText())

        field.keyDown(with: keyEvent(nil, characters: "\r", keyCode: 36))

        #expect(canvas.isEditingText, "Return while composing must stay with the input method")
        #expect(canvas.document.objects.isEmpty)
    }

    @Test func canvasRendersOffscreen() throws {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 200, height: 120))
        canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        canvas.layoutSubtreeIfNeeded()
        canvas.document.addObject(
            RectangleObject(rect: CGRect(x: 20, y: 20, width: 80, height: 40)))

        let representation = try #require(
            canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: representation)
        #expect(representation.pixelsWide > 0)
        #expect(canvas.imageRect.width == 200)
        #expect(canvas.imageRect.height == 120)
    }

    @Test func editorRendersAnnotationsAtImageSize() async throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 100, height: 80))
        editor.canvas.document.addObject(
            RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)))

        defer { editor.close() }
        let encoded = await editor.exportAction(editor.canvas.sourceImage, editor.canvas.document.objects)
        let data = try #require(encoded)
        let rendered = try #require(NSBitmapImageRep(data: data))
        #expect(rendered.pixelsWide == 100)
        #expect(rendered.pixelsHigh == 80)
    }

    /// The canvas must dim outside spotlights while drawing the document —
    /// `SpotlightObject.render` is intentionally empty, so skipping
    /// `renderDim` would make the preview silently differ from the export.
    @Test func spotlightTransitionsForceAFullCanvasRepaint() {
        #expect(!AnnotationCanvasView.needsFullRepaint(wasSpotlightDimActive: false, isActive: false))
        #expect(AnnotationCanvasView.needsFullRepaint(wasSpotlightDimActive: true, isActive: false))
        #expect(AnnotationCanvasView.needsFullRepaint(wasSpotlightDimActive: false, isActive: true))
        #expect(!AnnotationCanvasView.needsFullRepaint(wasSpotlightDimActive: true, isActive: true))
    }

    @Test func canvasSpotlightDimsOutsideItsRect() throws {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 200, height: 120))
        canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        canvas.layoutSubtreeIfNeeded()
        // Centered hole: the sample points stay valid regardless of the
        // bitmap's y orientation.
        canvas.document.addObject(
            SpotlightObject(rect: CGRect(x: 60, y: 40, width: 80, height: 40)))

        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)

        // imageRect is 200×120 centered at (100, 90); sample the hole center
        // and a far corner of the image.
        let scale = CGFloat(rep.pixelsWide) / canvas.bounds.width
        let inside = try #require(
            rep.colorAt(x: Int(200 * scale), y: Int(150 * scale))?.usingColorSpace(.deviceRGB))
        let outside = try #require(
            rep.colorAt(x: Int(110 * scale), y: Int(100 * scale))?.usingColorSpace(.deviceRGB))
        #expect(inside.blueComponent > 0.9)
        #expect(outside.blueComponent < 0.6)
    }

    @Test func copyFailureKeepsEditorOpen() async {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 100, height: 80))
        var closed = false
        var reportedFailure = false
        editor.onClose = { closed = true }
        editor.copyAction = { _ in .failure(ScreenshotError.clipboardWriteFailed) }
        editor.onCopyFailure = { reportedFailure = true }

        editor.copyToPasteboard()
        await editor.exportTask?.value

        #expect(reportedFailure)
        #expect(!closed, "a failed clipboard write must not close the editor")
        #expect(
            AnnotationEditorController.copyFailureMessage(for: ScreenshotError.clipboardWriteFailed)
                .contains("未能写入剪贴板"),
            "the alert must keep the actionable reason, not a generic retry hint")
        editor.close()
    }

    /// A 5K canvas with pixelate effects can take long enough to freeze the
    /// editor, so rendering and PNG encoding must happen off the main thread.
    @Test func exportRendersAndEncodesOffTheMainThread() async {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 100, height: 80))
        let probe = ExportThreadProbe()
        editor.exportAction = { image, _ in
            probe.recordExportThread()
            return ScreenshotService.pngData(from: image)
        }
        editor.copyAction = { _ in
            probe.copiedOnMain = Thread.isMainThread
            return .failure(ScreenshotError.clipboardWriteFailed)
        }
        editor.onCopyFailure = {}

        editor.copyToPasteboard()
        await editor.exportTask?.value

        #expect(probe.exportedOnMain == false, "render + PNG encode must leave the main thread")
        #expect(probe.copiedOnMain, "the pasteboard write stays on the main thread")
        editor.close()
    }

    /// Window-level key equivalents must not steal Esc/⌘C/⌘S from the inline
    /// text field; the previous tests invoked the delegate directly and missed it.
    @Test func editorKeepsInlineTextWhenKeyboardShortcutsArePressed() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 200, height: 120))
        editor.window.contentView?.layoutSubtreeIfNeeded()
        editor.canvas.tool = .text

        editor.canvas.beginTextEditing(at: CGPoint(x: 10, y: 10))
        editor.canvas.setTextEditingValue("discard me")
        #expect(editor.canvas.isEditingText)

        let escape = keyEvent(editor.window, characters: "\u{1b}", keyCode: 53)
        #expect(editor.window.performKeyEquivalent(with: escape))
        #expect(!editor.canvas.isEditingText)
        #expect(editor.canvas.document.objects.isEmpty)
        #expect(editor.window.contentView != nil, "Esc must cancel text, not close the editor")

        editor.canvas.beginTextEditing(at: CGPoint(x: 10, y: 10))
        editor.canvas.setTextEditingValue("keep me")

        let copy = keyEvent(editor.window, characters: "c", keyCode: 8, modifiers: [.command])
        #expect(!editor.window.performKeyEquivalent(with: copy))
        #expect(editor.canvas.isEditingText)
        #expect(editor.window.contentView != nil)

        let save = keyEvent(editor.window, characters: "s", keyCode: 1, modifiers: [.command])
        #expect(editor.window.performKeyEquivalent(with: save))
        #expect(editor.canvas.isEditingText)
        #expect(editor.window.contentView != nil)

        editor.canvas.cancelTextEditing()
        editor.close()
    }

    @Test func editorSkipsRedundantActivationOnClose() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 100, height: 80))
        let previous = NSRunningApplication.current
        var restored: NSRunningApplication?
        editor.previousApplication = previous
        editor.frontmostApplication = { previous }
        editor.activateApplication = { restored = $0 }

        editor.windowWillClose(
            Notification(name: NSWindow.willCloseNotification, object: editor.window))

        #expect(restored == nil)
        #expect(editor.previousApplication == nil)
    }

    @Test func editorCopyAndSaveRequireCommandModifier() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 100, height: 80))
        let toolbar = try #require(editor.window.contentView?.subviews.first)

        let copy = try #require(button(titled: "复制", in: toolbar))
        let save = try #require(button(titled: "保存", in: toolbar))
        #expect(copy.keyEquivalent == "c")
        #expect(copy.keyEquivalentModifierMask == [.command])
        #expect(save.keyEquivalent == "s")
        #expect(save.keyEquivalentModifierMask == [.command])
        editor.close()
    }

    @Test func bothToolbarsKeepSeparatorSizesAndRefreshColors() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let toolbar = try #require(editor.window.contentView?.subviews.first as? NSStackView)
        let bar = CaptureQuickBarView(model: CaptureQuickBarModel())
        let commands = try #require(bar.subviews.first as? NSStackView)

        for (stack, count, height) in [(toolbar, 2, CGFloat(20)), (commands, 3, CGFloat(18))] {
            let separators = stack.arrangedSubviews.compactMap { $0 as? PaletteSeparatorView }
            try #require(separators.count == count)
            for name in [NSAppearance.Name.aqua, .darkAqua, .aqua] {
                let appearance = try #require(NSAppearance(named: name))
                stack.appearance = appearance
                for view in separators {
                    #expect(view.fittingSize == NSSize(width: 1, height: height))
                    view.updateLayer()
                    #expect(view.layer?.backgroundColor == ScreenshotPalette.resolve(for: appearance).separator.cgColor)
                }
            }
        }
        #expect(!editor.window.isVisible)
    }

    /// The toolbar must fit the minimum window width without clipping.
    @Test func editorToolbarFitsMinimumWindowWidth() throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 100, height: 80))
        let container = try #require(editor.window.contentView)
        container.layoutSubtreeIfNeeded()
        let toolbar = try #require(container.subviews.first)
        #expect(toolbar.fittingSize.width <= 800)
        editor.close()
    }

    // MARK: - Canvas interaction

    /// Resize handles and the dashed box only work in the select tool; showing
    /// them while drawing makes each new shape look selected and invites drags
    /// that draw instead of resizing.
    @Test func selectionAffordancesRenderOnlyWithSelectTool() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.document.addObject(
            RectangleObject(rect: CGRect(x: 20, y: 20, width: 40, height: 40)))
        canvas.tool = .rectangle
        let drawingTool = try canvasPNG(canvas)
        canvas.tool = .select
        let selectTool = try canvasPNG(canvas)

        #expect(drawingTool != selectTool, "the select tool must add the selection affordances")
        window.contentView = nil
    }

    @Test(arguments: [true, false])
    func clearingACompletedSelectionRepaintsItsGrips(letterbox: Bool) {
        let (canvas, window) = makeCanvasWindow()
        defer { window.contentView = nil }
        canvas.document.addObject(
            RectangleObject(
                rect: CGRect(x: 20, y: 20, width: 40, height: 40), style: StrokeStyle(filled: true)))
        canvas.document.clearSelection()
        canvas.tool = .select
        click(canvas, window, imagePoint: CGPoint(x: 40, y: 40))
        #expect(canvas.document.selectedObject != nil)
        let handles = CGRect(origin: viewPoint(CGPoint(x: 20, y: 20)), size: CGSize(width: 40, height: 40))
            .insetBy(dx: -4, dy: -4)
        let invalidation = ScreenshotGeometry.repaintRect(
            previous: canvas.lastPaintedRect, next: .zero, padding: 12, bounds: canvas.bounds)
        #expect(invalidation.contains(handles))
        canvas.needsDisplay = false
        clickViewPoint(canvas, window, letterbox ? CGPoint(x: 50, y: 150) : viewPoint(CGPoint(x: 180, y: 100)))
        #expect(canvas.document.selectedObject == nil)
        #expect(canvas.needsDisplay)
    }

    @Test func canvasSelectsAndClearsObjectOnClick() throws {
        let (canvas, window) = makeCanvasWindow()
        let object = RectangleObject(
            rect: CGRect(x: 20, y: 20, width: 40, height: 40),
            style: StrokeStyle(lineWidth: 4)
        )
        canvas.document.addObject(object)
        canvas.tool = .select

        click(canvas, window, imagePoint: CGPoint(x: 20, y: 20))
        #expect(canvas.document.selectedObjectID == object.id)

        click(canvas, window, imagePoint: CGPoint(x: 180, y: 100))
        #expect(canvas.document.selectedObjectID == nil)
    }

    @Test(arguments: [false, true])
    func overlappingClicksTestEachShapeAtMostOnce(cycle: Bool) {
        final class CountedBox: RectBasedAnnotation, @unchecked Sendable {
            let id = ObjectID()
            var style = StrokeStyle(filled: true)
            var rect = CGRect(x: 20, y: 20, width: 80, height: 60)
            var bounds: CGRect { rect }
            var checks = 0

            func hitTest(point: CGPoint, threshold: CGFloat) -> Bool {
                checks += 1
                return rect.contains(point)
            }

            func render(in context: CGContext) {}
            func copy() -> any AnnotationObject { CountedBox() }
        }

        let (canvas, window) = makeCanvasWindow()
        let boxes = (0..<20).map { _ in CountedBox() }
        for box in boxes { canvas.document.addObject(box) }
        canvas.tool = .select
        if !cycle { canvas.document.clearSelection() }
        clickViewPoint(canvas, window, viewPoint(CGPoint(x: 60, y: 50)), modifiers: cycle ? [.option] : [])
        #expect(canvas.document.selectedObjectID == boxes[cycle ? 18 : 19].id)
        let checks = boxes.reduce(0) { $0 + $1.checks }
        #expect(checks == (cycle ? 20 : 1), "hit tests: \(checks)")
        #expect(boxes.allSatisfy { $0.checks <= 1 })
    }

    @Test func optionClickCyclesThroughOverlappingObjects() throws {
        let (canvas, window) = makeCanvasWindow()
        let bottom = RectangleObject(
            rect: CGRect(x: 20, y: 20, width: 80, height: 60),
            style: StrokeStyle(filled: true)
        )
        let top = RectangleObject(
            rect: CGRect(x: 30, y: 30, width: 80, height: 60),
            style: StrokeStyle(filled: true)
        )
        canvas.document.addObject(bottom)
        canvas.document.addObject(top)
        canvas.tool = .select
        #expect(canvas.document.selectedObjectID == top.id)

        clickViewPoint(
            canvas, window, viewPoint(CGPoint(x: 60, y: 50)), modifiers: [.option])
        #expect(canvas.document.selectedObjectID == bottom.id)

        clickViewPoint(
            canvas, window, viewPoint(CGPoint(x: 60, y: 50)), modifiers: [.option])
        #expect(canvas.document.selectedObjectID == top.id)
    }

    @Test(arguments: [UInt16(123), 124, 125, 126])
    func nudgedAnnotationsCanBePickedAndDraggedBackFromAllMargins(key: UInt16) throws {
        let (canvas, window) = makeCanvasWindow()
        defer { window.contentView = nil }
        let origin = CGPoint(x: key == 124 ? 185 : 5, y: key == 125 ? 105 : 5)
        let rect = CGRect(origin: origin, size: CGSize(width: 10, height: 10))
        let box = RectangleObject(rect: rect, style: StrokeStyle(filled: true))
        let doc = canvas.document
        doc.addObject(box)
        for _ in 0..<4 {
            canvas.keyDown(with: keyEvent(window, characters: "", keyCode: key, modifiers: .shift))
        }
        let outside = box.rect
        let center = CGPoint(x: outside.midX, y: outside.midY)
        try #require(!canvas.imageRect.contains(viewPoint(center)))
        let expanded = try #require(
            AnnotationRenderer.render(sourceImage: canvas.sourceImage, objects: doc.objects, expandsCanvas: true))
        #expect(expanded.width > 200 || expanded.height > 120)
        click(canvas, window, imagePoint: CGPoint(x: 120, y: 60))
        #expect(doc.selectedObject == nil)
        let depth = doc.undoDepth
        click(canvas, window, imagePoint: center)
        #expect(doc.selectedObjectID == box.id)
        #expect(doc.undoDepth == depth)
        let halfway = CGPoint(x: (center.x + rect.midX) / 2, y: (center.y + rect.midY) / 2)
        drag(canvas, window, from: center, to: halfway)
        #expect(box.rect.midX == halfway.x && box.rect.midY == halfway.y)
        drag(canvas, window, from: halfway, to: CGPoint(x: rect.midX, y: rect.midY))
        #expect(box.rect == rect)
        #expect(doc.undoDepth == depth + 2)
        let recovered = try #require(
            AnnotationRenderer.render(sourceImage: canvas.sourceImage, objects: doc.objects, expandsCanvas: true))
        #expect(recovered.width == 200 && recovered.height == 120)
        doc.undo()
        doc.undo()
        #expect((doc.objects.first as? RectangleObject)?.rect == outside)
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func marginPickingCyclesOnlyActualHitsAndCannotCreateNewAnnotations() {
        let (canvas, window) = makeCanvasWindow()
        defer { window.contentView = nil }
        let rect = CGRect(x: -30, y: 30, width: 24, height: 24)
        let a = RectangleObject(rect: rect, style: StrokeStyle(filled: true))
        let b = RectangleObject(rect: rect, style: StrokeStyle(filled: true))
        canvas.document.addObject(a)
        canvas.document.addObject(b)
        let center = viewPoint(CGPoint(x: -18, y: 42))
        clickViewPoint(canvas, window, center, modifiers: .option)
        #expect(canvas.document.selectedObjectID == a.id)
        clickViewPoint(canvas, window, center, modifiers: .option)
        #expect(canvas.document.selectedObjectID == b.id)
        canvas.document.clearSelection()
        click(canvas, window, imagePoint: CGPoint(x: -2, y: 42))
        #expect(canvas.document.selectedObjectID == nil)
        canvas.tool = .rectangle
        drag(canvas, window, from: CGPoint(x: -18, y: 42), to: CGPoint(x: 80, y: 60))
        canvas.tool = .text
        clickViewPoint(canvas, window, center)
        #expect(!canvas.isEditingText && canvas.document.objects.count == 2)
    }

    @Test func canvasLetterboxClickIsBackgroundNotImageEdge() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.document.addObject(RectangleObject(rect: CGRect(x: 20, y: 20, width: 40, height: 40)))

        canvas.tool = .select
        click(canvas, window, imagePoint: CGPoint(x: 20, y: 20))
        #expect(canvas.document.selectedObjectID != nil)

        // (50, 150) is inside the 400×300 canvas but left of the centered image.
        clickViewPoint(canvas, window, CGPoint(x: 50, y: 150))
        #expect(canvas.document.selectedObjectID == nil)

        canvas.tool = .rectangle
        clickViewPoint(canvas, window, CGPoint(x: 50, y: 150))
        #expect(canvas.document.objects.count == 1)
    }

    /// A click with no drag must not leave a dot: shape bounds include the
    /// stroke, but the minimum-size check must look at the path itself.
    @Test func canvasClickWithoutDragAddsNoShape() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.tool = .rectangle
        click(canvas, window, imagePoint: CGPoint(x: 60, y: 60))
        #expect(canvas.document.objects.isEmpty)

        canvas.tool = .ellipse
        click(canvas, window, imagePoint: CGPoint(x: 90, y: 70))
        #expect(canvas.document.objects.isEmpty)
    }

    @Test(arguments: [AnnotationTool.pixelate, .spotlight])
    func canvasRejectsZeroAreaMasks(_ tool: AnnotationTool) {
        let (canvas, window) = makeCanvasWindow()
        defer { window.contentView = nil }
        canvas.tool = tool
        drag(canvas, window, from: CGPoint(x: 20, y: 20), to: CGPoint(x: 80, y: 20))
        #expect(canvas.document.objects.isEmpty)
    }

    @Test func canvasDragsSelectedObject() throws {
        let (canvas, window) = makeCanvasWindow()
        defer { window.contentView = nil }
        let object = RectangleObject(
            rect: CGRect(x: 20, y: 20, width: 40, height: 40),
            style: StrokeStyle(lineWidth: 4, filled: true)
        )
        canvas.document.addObject(object)
        canvas.tool = .select

        // The corner grips resize the selection. A center drag must preserve its size.
        drag(canvas, window, from: CGPoint(x: 40, y: 40), to: CGPoint(x: 70, y: 60))
        #expect(object.rect == CGRect(x: 50, y: 40, width: 40, height: 40))
    }

    @Test func canvasDeleteRemovesSelectedObject() throws {
        let (canvas, window) = makeCanvasWindow()
        let object = RectangleObject(rect: CGRect(x: 20, y: 20, width: 40, height: 40))
        canvas.document.addObject(object)
        canvas.tool = .select
        click(canvas, window, imagePoint: CGPoint(x: 20, y: 20))

        canvas.keyDown(with: keyEvent(window, characters: "\u{7f}", keyCode: 51))

        #expect(canvas.document.objects.isEmpty)
    }

    @Test(arguments: [true, false])
    func editorHistoryNotifiesOnceAndRefreshesControls(keyboard: Bool) throws {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage(width: 100, height: 80))
        defer { editor.close() }
        let canvas = editor.canvas
        let toolbar = try #require(editor.window.contentView?.subviews.first)
        let undo = try #require(button(titled: "撤销", in: toolbar))
        let redo = try #require(button(titled: "重做", in: toolbar))
        canvas.document.addObject(RectangleObject(rect: CGRect(x: 2, y: 3, width: 20, height: 20)))
        let refresh = try #require(canvas.onDocumentChanged)
        refresh()
        var changes = 0
        canvas.onDocumentChanged = {
            refresh()
            changes += 1
        }

        func perform(_ button: NSButton) throws {
            if keyboard {
                let modifiers: NSEvent.ModifierFlags = button === undo ? .command : [.command, .shift]
                let event = keyEvent(editor.window, characters: "z", keyCode: 6, modifiers: modifiers)
                #expect(canvas.performKeyEquivalent(with: event))
            } else {
                let action = try #require(button.action)
                #expect(button.sendAction(action, to: button.target))
            }
        }

        #expect(undo.isEnabled && !redo.isEnabled)
        canvas.isLocked = true
        try perform(undo)
        #expect(changes == 0)
        #expect(canvas.document.objects.count == 1)
        canvas.isLocked = false
        try perform(undo)
        #expect(changes == 1)
        #expect(canvas.document.objects.isEmpty)
        #expect(!undo.isEnabled && redo.isEnabled)
        try perform(redo)
        #expect(changes == 2)
        #expect(canvas.document.objects.count == 1)
        #expect(undo.isEnabled && !redo.isEnabled)
        #expect(!editor.window.isVisible)
    }

    @Test func canvasUndoRedoShortcutsRestoreObjects() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.document.addObject(RectangleObject(rect: CGRect(x: 20, y: 20, width: 40, height: 40)))

        #expect(
            canvas.performKeyEquivalent(
                with: keyEvent(window, characters: "z", keyCode: 6, modifiers: .command)))
        #expect(canvas.document.objects.isEmpty)

        #expect(
            canvas.performKeyEquivalent(
                with: keyEvent(
                    window, characters: "z", keyCode: 6,
                    modifiers: [.command, .shift])))
        #expect(canvas.document.objects.count == 1)
    }

    @Test func canvasFiresDocumentChangedAfterCreation() throws {
        let (canvas, window) = makeCanvasWindow()
        var changes = 0
        canvas.onDocumentChanged = { changes += 1 }
        canvas.tool = .rectangle

        drag(
            canvas, window,
            from: CGPoint(x: 20, y: 20),
            to: CGPoint(x: 60, y: 60)
        )

        #expect(changes == 1)
        #expect(canvas.document.objects.count == 1)
    }

    @Test func clickingAnObjectDoesNotPushAnUndoStep() {
        let (canvas, window) = makeCanvasWindow()
        canvas.document.addObject(
            RectangleObject(rect: CGRect(x: 20, y: 20, width: 40, height: 40)))
        canvas.tool = .select

        click(canvas, window, imagePoint: CGPoint(x: 20, y: 20))
        canvas.document.undo()

        #expect(canvas.document.objects.isEmpty, "a click must not swallow the add's undo step")
    }

    @Test func draggingAnObjectPushesOneUndoStepAndRefreshesToolbar() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.document.addObject(
            RectangleObject(rect: CGRect(x: 20, y: 20, width: 40, height: 40)))
        canvas.tool = .select
        var changes = 0
        canvas.onDocumentChanged = { changes += 1 }

        // Start on the border but between grips: corners now resize.
        drag(canvas, window, from: CGPoint(x: 30, y: 20), to: CGPoint(x: 50, y: 40))

        let moved = try #require(canvas.document.objects.first)
        #expect(moved.bounds.origin == CGPoint(x: 38.5, y: 38.5))
        #expect(changes == 2, "selecting and the first drag movement each refresh the toolbar")
        canvas.document.undo()
        #expect(canvas.document.objects.first?.bounds.origin == CGPoint(x: 18.5, y: 18.5))
    }

    @Test func scaledDownCanvasKeepsAnEightPointHitTarget() throws {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 1000, height: 100))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        canvas.document.addObject(
            RectangleObject(
                rect: CGRect(x: 100, y: 20, width: 600, height: 60),
                style: StrokeStyle(lineWidth: 2)))
        canvas.tool = .select

        // The image is shown at 0.4×; 15 image px above the bottom edge is
        // still within an 8-point screen hit target.
        let imageRect = canvas.imageRect
        let scale = imageRect.width / 1000
        let point = CGPoint(x: imageRect.minX + 300 * scale, y: imageRect.minY + 35 * scale)
        canvas.mouseDown(
            with: mouseEvent(window, .leftMouseDown, canvas.convert(point, to: nil)))

        #expect(canvas.document.selectedObjectID != nil)
        #expect(AnnotationCanvasView.hitThreshold(displayScale: 0.4) == 20)
        window.contentView = nil
    }

    @Test func canvasIgnoresTinyDraftObjects() throws {
        let (canvas, window) = makeCanvasWindow()
        canvas.tool = .rectangle

        click(canvas, window, imagePoint: CGPoint(x: 20, y: 20))

        #expect(canvas.document.objects.isEmpty)
    }

    // MARK: - End to end

    /// User path: annotate a captured image, export it, and verify the PNG on
    /// a private pasteboard (never the real clipboard).
    @Test(arguments: [false, true])
    func annotatedImageReachesPasteboardAsPNG(interrupted: Bool) async throws {
        let editor = makeExportEditor()
        let pasteboard = pasteboards.make()
        try #require(pasteboard.setString("原有内容", forType: .string))
        let version = pasteboard.changeCount
        var closes = 0
        var failures = 0
        editor.onClose = { closes += 1 }
        editor.onCopyFailure = { failures += 1 }
        editor.copyAction = ScreenshotService.preparePNGCopy(to: pasteboard)
        editor.copyToPasteboard()
        let task = try #require(editor.exportTask)
        #expect(editor.canvas.isLocked && closes == 0)
        #expect(pasteboard.changeCount == version)
        if interrupted {
            pasteboard.clearContents()
            try #require(pasteboard.setString("编码期间的新内容", forType: .string))
        }
        let pendingVersion = pasteboard.changeCount
        await task.value
        #expect(!editor.canvas.isLocked && !editor.window.ignoresMouseEvents)
        if interrupted {
            #expect(failures == 1 && closes == 0)
            #expect(pasteboard.changeCount == pendingVersion)
            #expect(pasteboard.string(forType: .string) == "编码期间的新内容")
            #expect(pasteboard.data(forType: .png) == nil)
            editor.close()
        } else {
            #expect(failures == 0 && closes == 1)
            #expect(pasteboard.changeCount != version)
            #expect(pasteboard.string(forType: .string) == nil)
            try checkExportedAnnotation(try #require(pasteboard.data(forType: .png)))
        }
    }

    private func makeExportEditor() -> AnnotationEditorController {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(
            image: TestSupport.makeImage(width: 200, height: 120, color: .white), scale: 2)
        editor.canvas.document.addObject(
            RectangleObject(
                rect: CGRect(x: -35, y: 55, width: 10, height: 10),
                style: StrokeStyle(color: .red, filled: true)))
        return editor
    }

    private func checkExportedAnnotation(_ data: Data) throws {
        let rep = try #require(NSBitmapImageRep(data: data))
        // The rectangle extends 35 pixels past the source, plus 12 pixels of export margin.
        try #require(rep.pixelsWide == 247 && rep.pixelsHigh == 120)
        #expect(abs(rep.size.width - 123.5) < 0.5)
        #expect(abs(rep.size.height - 60) < 0.5)
        let image = try #require(rep.cgImage)
        let fill = try #require(TestSupport.color(of: image, x: 17, y: 60))
        let margin = try #require(TestSupport.color(of: image, x: 11, y: 60))
        let source = try #require(TestSupport.color(of: image, x: 47, y: 60))
        let color = try #require(NSColor(cgColor: AnnotationColor.red.cgColor))
        let swatch = TestSupport.makeImage(width: 1, height: 1, color: color)
        // Compare colors after the same PNG color-space conversion.
        let sample = try #require(ScreenshotService.pngData(from: swatch))
        let decoded = try #require(NSBitmapImageRep(data: sample)?.cgImage)
        let red = try #require(TestSupport.color(of: decoded, x: 0, y: 0))
        #expect(abs(fill.redComponent - red.redComponent) < 0.03)
        #expect(abs(fill.greenComponent - red.greenComponent) < 0.03)
        #expect(abs(fill.blueComponent - red.blueComponent) < 0.03)
        #expect(fill.alphaComponent == 1)
        #expect(margin.alphaComponent == 0)
        #expect(source.greenComponent > 0.9 && source.alphaComponent == 1)
    }

    // MARK: - Helpers

    /// 200×120 image centered in a 400×300 canvas: image point (x, y) maps to
    /// view point (x + 100, y + 90).
    private func button(titled title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title || button.toolTip == title {
            return button
        }
        for subview in view.subviews {
            if let found = button(titled: title, in: subview) { return found }
        }
        return nil
    }

    private func makeCanvasWindow() -> (AnnotationCanvasView, NSWindow) {
        _ = NSApplication.shared
        let canvas = AnnotationCanvasView(
            sourceImage: TestSupport.makeImage(width: 200, height: 120))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        canvas.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = canvas
        canvas.layoutSubtreeIfNeeded()
        return (canvas, window)
    }

    private func canvasPNG(_ canvas: AnnotationCanvasView) throws -> Data {
        let rep = try #require(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.cacheDisplay(in: canvas.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    private func viewPoint(_ imagePoint: CGPoint) -> CGPoint {
        CGPoint(x: imagePoint.x + 100, y: imagePoint.y + 90)
    }

    private func click(
        _ canvas: AnnotationCanvasView,
        _ window: NSWindow,
        imagePoint: CGPoint
    ) {
        let location = canvas.convert(viewPoint(imagePoint), to: nil)
        canvas.mouseDown(with: mouseEvent(window, .leftMouseDown, location))
        canvas.mouseUp(with: mouseEvent(window, .leftMouseUp, location))
    }

    private func clickViewPoint(
        _ canvas: AnnotationCanvasView,
        _ window: NSWindow,
        _ viewPoint: CGPoint,
        modifiers: NSEvent.ModifierFlags = []
    ) {
        let location = canvas.convert(viewPoint, to: nil)
        canvas.mouseDown(with: mouseEvent(window, .leftMouseDown, location, modifiers: modifiers))
        canvas.mouseUp(with: mouseEvent(window, .leftMouseUp, location, modifiers: modifiers))
    }

    private func drag(
        _ canvas: AnnotationCanvasView,
        _ window: NSWindow,
        from start: CGPoint,
        to end: CGPoint
    ) {
        let startLocation = canvas.convert(viewPoint(start), to: nil)
        let endLocation = canvas.convert(viewPoint(end), to: nil)
        canvas.mouseDown(with: mouseEvent(window, .leftMouseDown, startLocation))
        canvas.mouseDragged(with: mouseEvent(window, .leftMouseDragged, endLocation))
        canvas.mouseUp(with: mouseEvent(window, .leftMouseUp, endLocation))
    }

    private func mouseEvent(
        _ window: NSWindow,
        _ type: NSEvent.EventType,
        _ location: CGPoint,
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        TestSupport.mouseEvent(type, location: location, window: window, modifiers: modifiers, timestamp: 0)
    }

    private func keyEvent(
        _ window: NSWindow?,
        characters: String,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false
    ) -> NSEvent {
        TestSupport.keyEvent(
            keyCode, characters: characters, modifiers: modifiers,
            window: window, isARepeat: isARepeat, timestamp: 0)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func set() {
        lock.lock()
        stored = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func waitUntilSet() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if stored {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }
}

/// Records the threads used by the editor's export halves.
private final class ExportThreadProbe: @unchecked Sendable {
    private(set) var exportedOnMain = true
    var copiedOnMain = false

    func recordExportThread() { exportedOnMain = Thread.isMainThread }
}
