import AppKit
import Testing

@testable import QuickReply

@MainActor
struct ScreenshotPrivacyTests {
    @Test func editorReviewIncludesAnnotationsOutsideTheOriginalImage() async throws {
        let size = CGSize(width: 540, height: 210)
        let source = TestSupport.makeImage(width: 540, height: 210, color: .white)
        let objects: [any AnnotationObject] = [
            RectangleObject(
                rect: CGRect(x: -720, y: 0, width: 720, height: 180),
                style: StrokeStyle(color: .white, filled: true)),
            TextObject(
                text: "192.168.5.10", origin: CGPoint(x: -680, y: 25),
                fontSize: 78, style: StrokeStyle(color: .black)),
            TextObject(
                text: "Reply 5827", origin: CGPoint(x: 32, y: 65), fontSize: 70,
                style: StrokeStyle(color: .black)),
        ]
        let review = try await ScreenshotPrivacy.review(
            source: .ready(source), selection: .zero, size: size, objects: objects, mode: .automatic)
        let matches = review.candidates(matching: "")
        let masks = review.masks(for: matches, color: .white, size: size)
        try #require(masks.count == 1)
        #expect(masks[0].rect.maxX < 0)
        let editor = AnnotationEditorController(image: source)
        defer { editor.close() }
        let bytes = try #require(await editor.exportAction(source, objects + masks))
        let output = try #require(NSBitmapImageRep(data: bytes)?.cgImage)
        #expect(try await ScreenshotText.recognize(output) == "Reply 5827")
        let clipped = try await ScreenshotPrivacy.review(
            source: .ready(source), selection: CGRect(origin: .zero, size: size), size: size,
            objects: objects, mode: .automatic)
        #expect(clipped.image.width == 540 && clipped.image.height == 210)
        #expect(clipped.candidates(matching: "").isEmpty)
    }

    @Test func reviewTimesOutAndNeverUsesALaterSnapshot() async throws {
        let timeout = TestSupport.captureTimeout(after: 45)
        let (gate, release) = AsyncStream<Void>.makeStream()
        let size = CGSize(width: 320, height: 120)
        let frame = TestSupport.makeImage(width: 320, height: 120)
        let snapshot = Task<CGImage, Error> {
            for await _ in gate {}
            return frame
        }
        defer { release.finish() }
        let attempt = Task {
            try await ScreenshotPrivacy.review(
                source: .pending(snapshot, displaySize: size),
                selection: CGRect(origin: .zero, size: size), size: size, objects: [], mode: .quick,
                deadline: timeout.schedule)
        }
        await timeout.advance()
        await #expect(throws: ScreenshotError.timedOut) { _ = try await attempt.value }
        #expect(!snapshot.isCancelled, "The overlay still owns the frozen frame")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ScreenshotPrivacy.review(
                source: .ready(frame), selection: .zero, size: size,
                objects: [], mode: .detailed)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        let broken = PixelateObject(rect: CGRect(origin: .zero, size: size), blockSize: 12) { _, _ in nil }
        await #expect(throws: ScreenshotError.encodingFailed) {
            _ = try await ScreenshotPrivacy.scan(frame, objects: [broken], size: size)
        }
    }

    @Test(arguments: [
        ("+86 138 1234 5678", "手机号"), ("联系电话１３８１２３４５６７８。", "手机号"),
        ("+1 (202) 555-0147", "手机号"), ("邮箱：a.b+qr@example.net", "邮箱"),
        ("证件 11010519491231002X", "身份证"), ("110105 19491231 002x", "身份证"),
        ("4111-1111-1111-1111", "银行卡"), ("6222 0200 0000 0000 123", "银行卡"),
        ("http://192.168.2.32:80", "IP 地址"), ("[2001:db8::10]", "IP 地址"),
        ("::1", "IP 地址"), ("验证码 536798", "敏感信息"),
        ("订单 A12.75", ""), ("1.10.1", ""), ("999.16.0.6", ""), ("a@b", ""), ("", ""),
    ])
    func classifiesLocally(_ value: String, expected: String) {
        #expect((ScreenshotPrivacy.kind(in: value) ?? "") == expected)
    }

    @Test func customKeywordIsLiteralAndMatchesEachRegionOnlyOnce() throws {
        let source = TestSupport.makeImage(width: 120, height: 100)
        let data = ScreenshotPrivacy(
            image: source,
            lines: [
                .init(text: "用户@Example.NET", confidence: 1, rect: CGRect(x: 1, y: 1, width: 118, height: 12)),
                .init(text: "A.*Ｂ", confidence: 1, rect: CGRect(x: 16, y: 28, width: 65, height: 17)),
                .init(text: "AzzB", confidence: 1, rect: CGRect(x: 31, y: 47, width: 26, height: 15)),
                .init(text: "A.*B", confidence: 1, rect: CGRect(x: 50, y: 89, width: 70, height: 11)),
                .init(text: "A.*B", confidence: 1, rect: CGRect(x: 0, y: 190, width: 30, height: 4)),
            ])
        #expect(data.candidates(matching: "  ").count == 1)
        #expect(data.candidates(matching: "EXAMPLE").count == 1)
        let matches = data.candidates(matching: " a.*b ")
        #expect(matches.map(\.label) == ["邮箱", "指定文字", "指定文字"])
        #expect(matches[0].rect.minX == 0 && matches[0].rect.minY == 0)
        #expect(matches[2].rect.maxY == 100 && matches[2].rect.maxX == 120)
        let drawing = CGSize(width: 240, height: 150)
        let masks = data.masks(for: [matches[0], matches[2]], color: .white, size: drawing)
        #expect(masks.count == 2)
        #expect(masks[1].rect == matches[2].rect.applying(CGAffineTransform(scaleX: 2, y: 1.5)))
        #expect(masks[0].solidColor == .white && masks[1].solidColor == .white)
        #expect(masks[0].batch != nil && masks[0].batch == masks[1].batch)
        #expect(data.masks(for: matches, color: .black, size: .zero).isEmpty)
    }

    @Test func batchUndoRedoesIndependentCopiesAndPreservesHistoryOnEmptyApply() throws {
        let doc = AnnotationDocument(imageSize: CGSize(width: 320, height: 120))
        doc.addObject(RectangleObject(rect: CGRect(x: 4, y: 5, width: 12, height: 15)))
        let rect = CGRect(x: 30, y: 14, width: 170, height: 36)
        let mask = PixelateObject(rect: rect, solidColor: .black)
        doc.addObjects([mask, PixelateObject(rect: rect.offsetBy(dx: 0, dy: 40), solidColor: .white)])
        #expect(doc.objects.count == 3 && doc.undoDepth == 2)
        doc.undo()
        #expect(doc.objects.count == 1 && doc.canRedo)
        doc.addObjects([])
        mask.rect = .zero
        doc.redo()
        let restored = try #require(doc.objects[1] as? PixelateObject)
        #expect(restored.rect == rect && restored.solidColor == .black)
        #expect((doc.objects.last as? PixelateObject)?.solidColor == .white)
    }

    @Test func fractionalMaskCoversEveryTouchedPixelEvenBelowAMosaic() throws {
        let image = TestSupport.makeImage(width: 94, height: 73, color: .red)
        let rect = CGRect(x: 13.9, y: 10.7, width: 16.4, height: 13.5)
        let mask = PixelateObject(rect: rect, solidColor: .black)
        mask.style.opacity = 0.1
        let mosaic = PixelateObject(rect: CGRect(x: 4, y: 6, width: 34, height: 29))
        let drawing = CGSize(width: 47, height: 48)
        let expected = rect.applying(CGAffineTransform(scaleX: 2, y: 73.0 / 48)).integral
        let data = try #require(
            ScreenshotCoordinator.quickCopyPNGData(
                image, objects: [mask.copy(), mosaic], annotationSize: drawing))
        let png = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetCount(png) == 1)
        let rep = try #require(NSBitmapImageRep(data: data))
        var mismatch = 0
        for y in Int(expected.minY)..<Int(expected.maxY) {
            for x in Int(expected.minX)..<Int(expected.maxX) {
                var sample = [Int](repeating: 0, count: rep.samplesPerPixel)
                rep.getPixel(&sample, atX: x, y: y)
                if sample != [0, 0, 0, 255] { mismatch += 1 }
            }
        }
        #expect(mismatch == 0)
        #expect((rep.colorAt(x: 1, y: 1)?.redComponent ?? 0) > 0.9)
    }

    @Test func mosaicsNeverSampleHiddenSourceAndInvalidateCachedPixels() throws {
        let image = TestSupport.makeImage(width: 64, height: 48, color: .red)
        let rect = CGRect(x: 18, y: 7, width: 21, height: 32)
        let solid = PixelateObject(rect: rect, solidColor: .white)
        let mosaic = PixelateObject(rect: CGRect(x: 6, y: 3, width: 55, height: 42), blockSize: 20)
        let plain = try #require(AnnotationRenderer.render(sourceImage: image, objects: [mosaic]))
        let protected = try #require(AnnotationRenderer.render(sourceImage: image, objects: [mosaic, solid]))
        let prefilled = try #require(AnnotationRenderer.render(sourceImage: image, objects: [solid]))
        let expected = try #require(AnnotationRenderer.render(sourceImage: prefilled, objects: [mosaic.copy(), solid]))
        #expect(ScrollCaptureController.framesLookIdentical(protected, expected))
        let cleared = try #require(AnnotationRenderer.render(sourceImage: image, objects: [mosaic]))
        #expect(ScrollCaptureController.framesLookIdentical(plain, cleared))
    }

    @Test func realVisionOnlyReadsTheRemainingLabelFromFlattenedPNG() async throws {
        let background = TestSupport.makeImage(width: 850, height: 300, color: .white)
        let text = ["192.168.5.10", "Reply 5827"].enumerated().map { index, value in
            TextObject(
                text: value, origin: CGPoint(x: 40, y: 30 + 136 * index), fontSize: 74,
                style: StrokeStyle(color: .black))
        }
        let source = try #require(AnnotationRenderer.render(sourceImage: background, objects: text))
        let drawing = CGSize(width: 850, height: 300)
        let result = try await ScreenshotPrivacy.scan(source, objects: [], size: drawing)
        let matches = result.candidates(matching: "")
        try #require(matches.map(\.label) == ["IP 地址"])
        let masks = result.masks(for: matches, color: .white, size: drawing)
        let editor = AnnotationEditorController(image: source)
        defer { editor.close() }
        let bytes = try #require(await editor.exportAction(source, masks))
        #expect(bytes.range(of: Data("192.168.5.10".utf8)) == nil)
        let png = try #require(CGImageSourceCreateWithData(bytes as CFData, nil))
        #expect(CGImageSourceGetCount(png) == 1)
        let flat = try #require(CGImageSourceCreateImageAtIndex(png, 0, nil))
        #expect(try await ScreenshotText.recognize(flat) == "Reply 5827")
        let extracted = try await ScreenshotText.extract(
            .ready(source), rect: CGRect(origin: .zero, size: drawing), objects: masks,
            recognize: { try await ScreenshotText.recognize($0) })
        #expect(extracted == "Reply 5827")
        let checked = try await ScreenshotPrivacy.scan(source, objects: masks, size: drawing)
        #expect(checked.candidates(matching: "").isEmpty)
        #expect(checked.candidates(matching: "Reply").count == 1)
        #expect(!editor.window.isVisible && !editor.window.isKeyWindow)
    }
}
