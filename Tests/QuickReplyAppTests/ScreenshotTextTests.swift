import AppKit
import QuickReplyCore
import Testing

@testable import QuickReply

@MainActor
struct ScreenshotTextTests {
    private let pasteboards = TestPasteboards()

    @Test func preservesMixedLinesAndSkipsLowConfidenceOrEmptyObservations() {
        #expect(
            ScreenshotText.cleaned([
                ("  订单 AB-42  ", 0.98), ("不可靠", 0.1), ("   ", 1),
                ("支持  Reply ２７", 0.9), ("5827", 0.8),
            ]) == "订单 AB-42\n支持  Reply ２７\n5827")
        #expect(ScreenshotText.cleaned([("", 1), ("?", 0), ("?", .nan)]).isEmpty)
        #expect(ScreenshotText.languages(supported: ["en-US", "zh-Hans", "fr-FR"]) == ["zh-Hans", "en-US"])
        #expect(ScreenshotText.languages(supported: ["en-US"]) == ["en-US"])
        #expect(ScreenshotText.languages(supported: []) == [])
    }

    @Test func aRecognizedWideHeadingStillAllowsFinePrintAtTheFarEdge() async throws {
        let image = TestSupport.makeImage(width: 1600, height: 3200)
        var calls = 0
        func line(_ text: String, _ y: Int, _ width: Int = 120, _ height: Int = 16, _ confidence: Float = 0.9)
            -> ScreenshotText.Line
        {
            .init(text: text, confidence: confidence, rect: CGRect(x: 32, y: y, width: width, height: height))
        }
        let value = try await ScreenshotText.recognize(image) { tile in
            calls += 1
            if tile === image { return [line("  订单明细 2027  ", 40, 1500, 80, 0.98)] }
            #expect(tile.width == 1600 && tile.height == 1664)
            if calls == 2 {
                return [line("订单明细", 41, 720, 79), line("订单", 320), line("合计", 1600)]
            }
            return [line("订单", 340), line("合计", 64), line("页尾", 1648)]
        }
        #expect(calls == 3)
        #expect(value == "订单明细 2027\n订单\n合计\n订单\n页尾")
    }

    @Test func cancelledSupplementDoesNotReturnTheTitleOrALateFragment() async {
        let image = TestSupport.makeImage(width: 2400, height: 200)
        let task = Task {
            try await ScreenshotText.recognize(image) { part in
                if part !== image { withUnsafeCurrentTask { $0?.cancel() } }
                return [.init(text: "已识别", confidence: 1, rect: CGRect(x: 15, y: 20, width: 120, height: 54))]
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test(arguments: [
        (ScreenshotText.Mode.quick, 3200, 12, 0), (.automatic, 3200, 12, 3),
        (.automatic, 1800, 12, 2), (.automatic, 1800, 44, 0),
        (.automatic, 3200, 46, 2), (.detailed, 3200, 46, 3), (.detailed, 1200, 12, 0),
    ])
    func automaticReadingAdaptsToLineHeight(
        _ mode: ScreenshotText.Mode, width: Int, height: Int, expected: Int
    ) async throws {
        let image = TestSupport.makeImage(width: width, height: 280)
        var parts: [Int] = []
        let result = try await ScreenshotText.recognize(image, mode: mode) { part in
            if part === image {
                return [.init(text: " 标题 ", confidence: 0.99, rect: CGRect(x: 20, y: 12, width: 240, height: height))]
            }
            parts.append(part.width)
            return []
        }
        #expect(result == "标题")
        #expect(parts.count == expected)
        #expect(parts.allSatisfy { $0 <= (mode == .detailed || height == 12 ? 1200 : 2000) })
    }

    @Test func automaticReadingSkipsAnAlreadyCoveredTileButReadsTheNextOne() async throws {
        let image = TestSupport.makeImage(width: 2800, height: 240)
        var calls = 0
        let value = try await ScreenshotText.recognize(image) { part in
            calls += 1
            if part === image {
                return [.init(text: "完整列", confidence: 1, rect: CGRect(x: 0, y: 0, width: 1464, height: 180))]
            }
            return [.init(text: "末列", confidence: 1, rect: CGRect(x: 320, y: 12, width: 180, height: 32))]
        }
        #expect(calls == 2)
        #expect(value == "末列\n完整列")
    }

    @Test func identicalAndConflictingObservationsUsePositionAndConfidence() async throws {
        let image = TestSupport.makeImage(width: 440, height: 3200)
        let value = try await ScreenshotText.recognize(image) { part in
            if part === image {
                return [.init(text: "A 89", confidence: 0.64, rect: CGRect(x: 20, y: 40, width: 200, height: 48))]
            }
            return [.init(text: "A 88", confidence: 0.99, rect: CGRect(x: 22, y: 41, width: 198, height: 47))]
        }
        #expect(value == "A 88\nA 88")
    }

    @Test func aWholeResultSurvivesTheSupplementalReadBudget() async throws {
        let image = TestSupport.makeImage(width: 120000, height: 32)
        var calls = 0
        let value = try await ScreenshotText.recognize(image) { _ in
            calls += 1
            return [.init(text: "已识别", confidence: 0.98, rect: CGRect(x: 40, y: 2, width: 120, height: 24))]
        }
        #expect(value == "已识别" && calls == 1)
    }

    @Test(arguments: [ScreenshotText.Mode.quick, .automatic, .detailed])
    func failedOptionalReadPreservesTheHeadingButAnExplicitRequestReportsErrors(_ mode: ScreenshotText.Mode)
        async throws
    {
        let image = TestSupport.makeImage(width: 2560, height: 240)
        var count = 0
        let task = Task {
            try await ScreenshotText.recognize(image, mode: mode) { part in
                count += 1
                guard part === image else { throw ScreenshotError.encodingFailed }
                return [.init(text: "标题", confidence: 1, rect: CGRect(x: 50, y: 2, width: 240, height: 80))]
            }
        }
        if mode == .detailed {
            await #expect(throws: ScreenshotError.encodingFailed) { _ = try await task.value }
            #expect(count == 2)
        } else {
            #expect(try await task.value == "标题")
            #expect(count == (mode == .quick ? 1 : 3))
        }
    }

    @Test func emptyLargeImageRetriesInReadingOrderWithoutRepeatingOverlappingText() async throws {
        let image = TestSupport.makeImage(width: 2200, height: 2200)
        var calls = 0
        func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ confidence: Float = 1) -> ScreenshotText.Line {
            .init(text: text, confidence: confidence, rect: CGRect(x: x, y: y, width: 64, height: 20))
        }
        let result = try await ScreenshotText.recognize(image) { tile in
            calls += 1
            if calls == 1 { return [line("低", 10, 10, 0.49), line("   ", 20, 50)] }
            #expect(tile.width == 1164 && tile.height == 1164)
            switch calls {
            case 2: return [line(" 订单  ", 1060, 100), line("订单", 1060, 200), line("切断", 1100, 400)]
            case 3: return [line("订单", 25, 101), line("Reply", 500, 99), line("订单", 800, 100)]
            case 4: return [line("尾行", 20, 50)]
            default: return [line("?", 70, 80, 0.1)]
            }
        }
        #expect(calls == 5)
        #expect(result == "订单\nReply\n订单\n订单\n尾行")
    }

    @Test(arguments: ["small", "success", "empty", "cancel", "error"])
    func recognitionRetryIsBoundedAndHonorsCancellation(_ scenario: String) async throws {
        let image = TestSupport.makeImage(width: 160, height: scenario == "small" ? 2000 : 2001)
        let line = ScreenshotText.Line(text: "原始结果", confidence: 0.5, rect: CGRect(x: 0, y: 1, width: 100, height: 31))
        var calls = 0
        let task = Task {
            try await ScreenshotText.recognize(image) { tile in
                calls += 1
                if scenario == "success" { return [line] }
                if calls > 1 {
                    #expect(tile.width == 160 && tile.height <= 1065)
                    if scenario == "error" { throw ScreenshotError.encodingFailed }
                    if scenario == "cancel" {
                        withUnsafeCurrentTask { $0?.cancel() }
                        return [line]
                    }
                }
                return []
            }
        }
        switch scenario {
        case "success": #expect(try await task.value == "原始结果")
        case "error": await #expect(throws: ScreenshotError.encodingFailed) { _ = try await task.value }
        case "cancel": await #expect(throws: CancellationError.self) { _ = try await task.value }
        default: await #expect(throws: ScreenshotError.noRecognizedText) { _ = try await task.value }
        }
        #expect(calls == (scenario == "empty" ? 3 : (["cancel", "error"].contains(scenario) ? 2 : 1)))
    }

    @Test(arguments: [false, true])
    func extraLongRecognitionBoundsEveryTileAndKeepsTheFarEdge(_ vertical: Bool) async throws {
        let length = 6121
        let image = TestSupport.makeImage(width: vertical ? 60 : length, height: vertical ? length : 60)
        var sizes: [Int] = []
        let output = try await ScreenshotText.recognize(image) { part in
            if part === image { return [] }
            sizes.append(max(part.width, part.height))
            let x = vertical ? 2 : (sizes.count == 4 ? part.width - 30 : 2)
            let y = !vertical ? 2 : (sizes.count == 4 ? part.height - 20 : 2)
            return [.init(text: "行\(sizes.count)", confidence: 1, rect: CGRect(x: x, y: y, width: 30, height: 20))]
        }
        #expect(sizes.count == 4 && sizes.allSatisfy { $0 <= 2000 })
        #expect(sizes.reduce(0, +) == length + 3 * 128)
        #expect(output == "行1\n行2\n行3\n行4")
    }

    @Test(arguments: [false, true])
    func clippedNeighboursGetOneBoundedSeamRead(_ vertical: Bool) async throws {
        let image = TestSupport.makeImage(width: vertical ? 180 : 2200, height: vertical ? 2200 : 180)
        var calls = 0
        func line(_ text: String, _ start: Int, _ length: Int) -> ScreenshotText.Line {
            let rect =
                vertical
                ? CGRect(x: 20, y: start, width: 20, height: length)
                : CGRect(x: start, y: 20, width: length, height: 20)
            return .init(text: text, confidence: 1, rect: rect)
        }
        let output = try await ScreenshotText.recognize(image) { part in
            calls += 1
            switch calls {
            case 1: return []
            case 2: return [line("开头", 10, 60), line("左半", 800, 364)]
            case 3: return [line("右半", 0, 364)]
            default:
                #expect(max(part.width, part.height) <= 2000)
                return [line("完整 Reply", 700, 600), line("旁行", 100, 80)]
            }
        }
        #expect(calls == 4)
        #expect(output == "开头\n完整 Reply")
    }

    @Test(arguments: ["tooLong", "seams", "cancel"])
    func retriesRespectTileAndSeamBudgets(_ scenario: String) async {
        let image = TestSupport.makeImage(width: scenario == "tooLong" ? 120000 : 21000, height: 32)
        var calls = 0
        let task = Task {
            try await ScreenshotText.recognize(image) { part in
                calls += 1
                if calls == 1 { return [] }
                if scenario == "cancel" && calls == 14 { withUnsafeCurrentTask { $0?.cancel() } }
                return [.init(text: "残缺", confidence: 1, rect: CGRect(x: 0, y: 2, width: part.width, height: 20))]
            }
        }
        if scenario == "cancel" {
            await #expect(throws: CancellationError.self) { _ = try await task.value }
            #expect(calls == 14)
        } else {
            await #expect(throws: ScreenshotError.noRecognizedText) { _ = try await task.value }
            #expect(calls == (scenario == "tooLong" ? 1 : 1 + 12 + 8))
        }
    }

    @Test func extractsOnlyFlattenedPixelsAndNeverRecapturesMissingFrames() async throws {
        let source = TestSupport.makeRowIndexedImage(width: 140, height: 80)
        let mask = PixelateObject(rect: CGRect(x: 12, y: 10, width: 48, height: 46))
        let masked = try #require(ScreenshotCoordinator.flatten(source, [mask]))
        let expected = try #require(ScreenshotService.pngData(from: masked))
        #expect(expected != ScreenshotService.pngData(from: source))
        let text = try await ScreenshotText.extract(.ready(source), rect: .zero, objects: [mask]) { image in
            #expect(ScreenshotService.pngData(from: image) == expected)
            return "订单"
        }
        #expect(text == "订单")
        let missing = Task<CGImage, Error> { throw ScreenshotError.missingFrozenImage }
        for region: FrozenRegion? in [
            nil,
            .pending(missing, displaySize: CGSize(width: 70, height: 40)),
        ] {
            await #expect(throws: ScreenshotError.missingFrozenImage) {
                _ = try await ScreenshotText.extract(
                    region, rect: CGRect(x: 0, y: 0, width: 10, height: 10), objects: []
                ) { _ in
                    Issue.record("Unavailable frozen pixels must not reach recognition")
                    return ""
                }
            }
        }
        let pending = FrozenRegion.pending(Task { source }, displaySize: CGSize(width: 70, height: 40))
        _ = try await ScreenshotText.extract(pending, rect: CGRect(x: 3, y: 5, width: 20, height: 10), objects: []) {
            image in
            #expect(image.width == 40 && image.height == 20)
            return "裁剪"
        }
    }

    @Test(arguments: ["success", "reply", "escape", "rightClick", "layout"])
    func extractingTextHonorsCancellationAndClickTimeVersion(_ scenario: String) async throws {
        _ = NSApplication.shared
        let controller = CaptureOverlayController()
        let (entered, signal) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        controller.scheduleDeadline = TestSupport.captureTimeout(after: 45).schedule
        controller.recognize = { _ in
            signal.finish()
            for await _ in gate {}
            return "5827"
        }
        var version = 3
        controller.clipboardVersion = { version }
        var completions = 0
        var result: CaptureOverlayResult?
        controller.start(presentOnScreen: false) { output in
            result = output
            completions += 1
        }
        let view = try #require(controller.views.first)
        let side = Int(view.bounds.width)
        view.setFrozenSnapshot(TestSupport.makeRowIndexedImage(width: side, height: 100))
        let action: CaptureTextAction = scenario == "reply" ? .reply : .copy
        view.onExtractText?(CGRect(x: 5, y: 5, width: 60, height: 48), [], action)
        let task = try #require(controller.extractionTask)
        for await _ in entered {}
        #expect(!view.isQuickBarVisible)
        version += 1
        view.keyDown(with: TestSupport.keyEvent(36))
        #expect(completions == 0)
        switch scenario {
        case "escape": view.keyDown(with: TestSupport.keyEvent(53))
        case "rightClick":
            view.rightMouseDown(with: TestSupport.mouseEvent(.rightMouseDown, location: .zero, window: view.window))
        case "layout": controller.currentLayout = { [:] }
        default: break
        }
        release.finish()
        await task.value
        #expect(completions == 1)
        #expect(!controller.hasPendingCompletion && controller.extractionTask == nil)
        if scenario == "success" || scenario == "reply" {
            guard case .extractedText(let value, let clickVersion, let delivered) = result else {
                Issue.record("No text result")
                return
            }
            #expect(try value.get() == "5827")
            #expect(delivered == action)
            #expect(clickVersion == 3)
        } else {
            #expect(result == nil)
        }
    }

    @Test func frozenSourceDeadlineRejectsALateFrame() async throws {
        _ = NSApplication.shared
        let timeout = TestSupport.captureTimeout(after: 15)
        let (gate, release) = AsyncStream<Void>.makeStream()
        let controller = CaptureOverlayController(prepareSnapshots: {
            { _, _ in
                for await _ in gate {}
                return TestSupport.makeRowIndexedImage(width: 40, height: 20)
            }
        })
        controller.scheduleDeadline = timeout.schedule
        let bounds = CGRect(x: 0, y: 0, width: 40, height: 20)
        let view = CaptureOverlayView(screenFrame: bounds, scale: 1)
        let selection = ScreenshotSelection(
            rect: bounds, displayID: 1, scale: 1,
            screenFrame: bounds, screenVisibleFrame: bounds)
        controller.beginSnapshots([(view, selection)], excluding: [])
        let snapshot = try #require(controller.takeSnapshot(from: view, rect: bounds))
        await timeout.advance()
        await #expect(throws: ScreenshotError.timedOut) { _ = try await snapshot.image(in: bounds) }
        release.finish()
        #expect(view.frozenSnapshot == nil)
    }

    @Test func pendingRecognitionFrameIsCancelledWithTheOverlay() throws {
        _ = NSApplication.shared
        let controller = CaptureOverlayController(prepareSnapshots: {
            { _, _ in
                Issue.record("A dismissed selection cannot start image capture")
                throw CancellationError()
            }
        })
        controller.clipboardVersion = { 1 }
        controller.start(presentOnScreen: false) { result in #expect(result == nil) }
        let view = try #require(controller.views.first)
        let rect = CGRect(x: 1, y: 1, width: 32, height: 24)
        let selection = ScreenshotSelection(
            rect: rect, displayID: 1, scale: 1,
            screenFrame: view.bounds, screenVisibleFrame: view.bounds)
        controller.beginSnapshots([(view, selection)], excluding: [])
        guard case .pending(let task, _) = controller.takeSnapshot(from: view, rect: rect, keepUntilClose: true) else {
            Issue.record("Expected a pending image")
            return
        }
        view.onExtractText?(rect, [], .copy)
        controller.cancel()
        #expect(task.isCancelled)
    }

    @Test func extractionTimeoutDoesNotReturnALateCandidateOrExposeErrors() async {
        let timeout = TestSupport.captureTimeout(after: 45)
        let (gate, release) = AsyncStream<Void>.makeStream()
        let attempt = Task {
            try await ScreenshotCoordinator.captureWithTimeout(45, scheduleTimeout: timeout.schedule) {
                for await _ in gate {}
                return "迟到内容"
            }
        }
        await timeout.advance()
        await #expect(throws: ScreenshotError.timedOut) { _ = try await attempt.value }
        release.finish()
        #expect(ScreenshotCoordinator.textFailureMessage(ScreenshotError.timedOut).contains("超时"))
        #expect(ScreenshotCoordinator.textFailureMessage(ScreenshotError.clipboardChanged).contains("保留"))
        let error = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "机密内容"])
        #expect(!ScreenshotCoordinator.textFailureMessage(error).contains("机密内容"))
    }

    @Test func textCopyIgnoresAnUnavailableRepresentation() throws {
        let board = pasteboards.make()
        let missing = NSPasteboard.PasteboardType("com.cacr92.test.unavailable")
        board.declareTypes([.png, missing], owner: nil)
        try #require(board.setData(Data([1]), forType: .png))
        let version = board.changeCount

        let copied = try ScreenshotService.copyRecognizedText("取字", to: board, expectedChangeCount: version)
        #expect(copied != version)
        #expect(copied == board.changeCount)
        #expect(board.string(forType: .string) == "取字")
        #expect(board.types?.contains(missing) == false)
        #expect(ScreenshotCoordinator.textFailureMessage(ScreenshotError.clipboardWriteFailed) == "文字未能写入剪贴板，请重试。")
    }

    @Test func textCopyProtectsNewerWritesAndSkipsItsOwnHistoryEntry() throws {
        let board = pasteboards.make()
        let history = ClipboardHistory(pasteboard: board)
        board.clearContents()
        board.setString("原始", forType: .string)
        let version = board.changeCount
        #expect(throws: ScreenshotError.noRecognizedText) {
            try ScreenshotService.copyRecognizedText(" \n", to: board, expectedChangeCount: version)
        }
        #expect(board.string(forType: .string) == "原始")
        board.clearContents()
        board.setString("新的复制", forType: .string)
        #expect(throws: ScreenshotError.clipboardChanged) {
            try ScreenshotService.copyRecognizedText("旧识别", to: board, expectedChangeCount: version)
        }
        #expect(board.string(forType: .string) == "新的复制")
        let own = try ScreenshotService.copyRecognizedText(
            "订单\n5827", to: board, expectedChangeCount: board.changeCount)
        history.ignore(changeCount: own)
        history.refresh()
        #expect(history.items.isEmpty)
        #expect(board.string(forType: .string) == "订单\n5827")
        #expect(board.data(forType: .png) == nil)
        board.clearContents()
        board.setString("下一次", forType: .string)
        history.refresh()
        #expect(history.items == ["下一次"])
    }
}

// Keep the two real OCR requests from initializing Vision's recognition model concurrently.
@Suite(.serialized)
@MainActor
struct ScreenshotVisionTests {
    // At 72 pt Vision on macOS 27.3.1 returns the correct text with only 0.3 confidence.
    private func visionSample(at origin: CGPoint) -> TextObject {
        TextObject(text: "订单 Reply 5827", origin: origin, fontSize: 74, style: StrokeStyle(color: .black))
    }

    @Test func realVisionCompletesAnOrderAfterTheWholePassFoundOnlyItsHeading() async throws {
        let base = TestSupport.makeImage(width: 2560, height: 420, color: .white)
        let label = TextObject(
            text: "Reply 5827", origin: CGPoint(x: 1650, y: 250), fontSize: 28, style: StrokeStyle(color: .black))
        let cover = PixelateObject(rect: CGRect(x: 1300, y: 80, width: 40, height: 110), blockSize: 16) {
            @Sendable _, _ in TestSupport.makeImage(width: 1, height: 1, color: .black)
        }
        let image = try #require(ScreenshotCoordinator.flatten(base, [label]))
        let text = try await ScreenshotText.extract(.ready(image), rect: .zero, objects: [cover]) { masked in
            try await ScreenshotText.recognize(masked) { part in
                if part === masked {
                    return [.init(text: "订单", confidence: 1, rect: CGRect(x: 200, y: 20, width: 200, height: 64))]
                }
                try #require(part.width == 1344)
                let left = try #require(TestSupport.color(of: part, x: 100, y: 100))
                let right = try #require(TestSupport.color(of: part, x: 1316, y: 100))
                #expect(min(left.redComponent, right.redComponent) < 0.1)
                return try await ScreenshotText.readLines(part)
            }
        }
        #expect(text == "订单\nReply 5827")
    }

    @Test func realVisionKeepsTheHeadingAndSmallBodyOnTheSamePage() async throws {
        let base = TestSupport.makeImage(width: 3200, height: 720, color: .white)
        let title = TextObject(
            text: "Order 2027", origin: CGPoint(x: 60, y: 45), fontSize: 96, style: StrokeStyle(color: .black))
        let small = TextObject(
            text: "Reply 5827", origin: CGPoint(x: 2300, y: 540), fontSize: 26, style: StrokeStyle(color: .black))
        let source = try #require(ScreenshotCoordinator.flatten(base, [title, small]))
        var reads: [Int] = []
        let result = try await ScreenshotText.recognize(source) { part in
            reads.append(part.width)
            let lines = try await ScreenshotText.readLines(part)
            if part === source {
                #expect(lines.contains { $0.text.contains("2027") && $0.confidence >= 0.5 })
            }
            return lines
        }
        #expect(reads.count > 1 && reads.dropFirst().allSatisfy { $0 <= 2000 })
        #expect(result.components(separatedBy: "\n") == ["Order 2027", "Reply 5827"])
    }

    @Test func realVisionReadsOnlyTheMaskedTilesAfterAnEmptyWholePass() async throws {
        let base = TestSupport.makeImage(width: 2401, height: 220, color: .white)
        let label = visionSample(at: CGPoint(x: 1360, y: 46))
        let cover = PixelateObject(rect: CGRect(x: 40, y: 40, width: 200, height: 120), blockSize: 12) {
            @Sendable _, _ in
            TestSupport.makeImage(width: 1, height: 1, color: .black)
        }
        let image = try #require(ScreenshotCoordinator.flatten(base, [label]))
        let text = try await ScreenshotText.extract(.ready(image), rect: .zero, objects: [cover]) { masked in
            try await ScreenshotText.recognize(masked) { part in
                if part.width == 2401 { return [] }
                let pixel = try #require(TestSupport.color(of: part, x: 100, y: 100))
                if part.width == 1264 {
                    #expect(pixel.redComponent < 0.1)
                    return []
                }
                #expect(part.width == 1265)
                return try await ScreenshotText.readLines(part)
            }
        }
        #expect(text.contains("5827") && text.contains("订单"))
        #expect(text.localizedCaseInsensitiveContains("reply"))
    }

    @Test func recognizesTextOnSyntheticPixelsUsingVision() async throws {
        let blank = TestSupport.makeImage(width: 960, height: 196, color: .white)
        let label = visionSample(at: CGPoint(x: 32, y: 44))
        let image = try #require(ScreenshotCoordinator.flatten(blank, [label]))
        let text = try await ScreenshotText.recognize(image)
        #expect(text.contains("5827"))
        #expect(text.localizedCaseInsensitiveContains("reply"))
        #expect(text.contains("订单"))
        await #expect(throws: ScreenshotError.noRecognizedText) {
            _ = try await ScreenshotText.recognize(blank)
        }
    }
}
