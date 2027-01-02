import CoreGraphics
import Foundation
import Network

/// Only the local review owns recognized text. A committed cover carries geometry and color.
struct ScreenshotPrivacy: Sendable {
    struct Candidate: Identifiable, Sendable {
        let id: Int
        let label: String
        let rect: CGRect
    }

    private struct Row: Sendable {
        let text: String
        let kind: String?
        let rect: CGRect
    }

    let image: CGImage
    private let expandedCanvas: CGRect?
    private let rows: [Row]

    init(image: CGImage, lines: [ScreenshotText.Line], expandedCanvas: CGRect? = nil) {
        self.image = image
        self.expandedCanvas = expandedCanvas
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        rows = lines.compactMap { line in
            guard !line.rect.intersection(bounds).isEmpty else { return nil }
            // Vision's word geometry can be approximate. Show the exact padded row to be covered.
            let padding = max(2, ceil(line.rect.height * 0.12))
            let rect = line.rect.insetBy(dx: -padding, dy: -padding).integral.intersection(bounds)
            return Row(text: line.text, kind: Self.kind(in: line.text), rect: rect)
        }
    }

    static func scan(
        _ source: CGImage, objects: [any AnnotationObject], size: CGSize,
        mode: ScreenshotText.Mode = .automatic, expandsCanvas: Bool = false
    ) async throws -> ScreenshotPrivacy {
        try Task.checkCancellation()
        let canvas = expandsCanvas ? AnnotationRenderer.canvasRect(imageSize: size, objects: objects) : nil
        let image: CGImage
        if objects.isEmpty {
            image = source
        } else {
            guard
                let output = AnnotationRenderer.render(
                    sourceImage: source, objects: objects, expandsCanvas: expandsCanvas, annotationSize: size)
            else { throw ScreenshotError.encodingFailed }
            image = output
        }
        let lines = try await ScreenshotText.recognizedLines(image, mode: mode)
        try Task.checkCancellation()
        return ScreenshotPrivacy(image: image, lines: lines, expandedCanvas: canvas)
    }

    static func review(
        source: FrozenRegion, selection: CGRect, size: CGSize, objects: [any AnnotationObject],
        mode: ScreenshotText.Mode,
        deadline: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void =
            ScreenshotCoordinator.scheduleDeadline
    ) async throws -> ScreenshotPrivacy {
        try Task.checkCancellation()
        let work = Task {
            let image = try await source.image(in: selection)
            // Only the editor exports an expanded canvas. A selection always clips to its frozen crop.
            return try await scan(image, objects: objects, size: size, mode: mode, expandsCanvas: selection.isEmpty)
        }
        defer { work.cancel() }
        return try await withTaskCancellationHandler {
            try await ScreenshotCoordinator.captureWithTimeout(45, scheduleTimeout: deadline) {
                try await work.value
            }
        } onCancel: {
            work.cancel()
        }
    }

    // Favor review over strict validity: OCR may misread a check digit.
    private static let patterns: [(String, NSRegularExpression?)] = [
        ("邮箱", try? NSRegularExpression(pattern: #"[\p{L}0-9._%+-]{1,128}\s?@\s?[\p{L}0-9.-]{1,190}\.[a-zA-Z]{2,24}"#)),
        ("身份证", try? NSRegularExpression(pattern: #"(?<!\d)[1-9]\d{5}[- ]?(?:19|20)\d{6}[- ]?\d{3}[\dxX](?!\d)"#)),
        (
            "手机号",
            try? NSRegularExpression(
                pattern:
                    #"(?<!\d)(?:(?:\+?86[- ]?)?1[3-9]\d[- ]?\d{4}[- ]?\d{4}|\+\d{1,3}[ -]?(?:\(\d{1,4}\)[ -]?)?(?:\d[ -]?){6,13}\d)(?!\d)"#
            )
        ),
        ("银行卡", try? NSRegularExpression(pattern: #"(?<!\d)(?:[0-9][ -]?){12,18}\d(?!\d)"#)),
    ]
    private static let address = try? NSRegularExpression(
        pattern: #"(?<![.\d])(?:\d{1,3}\.){3}\d{1,3}(?![.\d])|[A-Fa-f\d:]{0,39}:[A-Fa-f\d:]{0,39}:[A-Fa-f\d:]{0,39}"#)

    static func kind(in line: String) -> String? {
        let text = line.folding(options: .widthInsensitive, locale: nil)
        let range = NSRange(text.startIndex..., in: text)
        for (name, pattern) in patterns where pattern?.firstMatch(in: text, range: range) != nil {
            return name
        }
        for match in address?.matches(in: text, range: range) ?? [] {
            guard let part = Range(match.range, in: text) else { continue }
            let value = String(text[part])
            if IPv4Address(value) != nil || IPv6Address(value) != nil { return "IP 地址" }
        }
        return ClipboardPrivacy.looksSensitive(text) ? "敏感信息" : nil
    }

    func candidates(matching keyword: String) -> [Candidate] {
        let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        return rows.enumerated().compactMap { index, row in
            guard
                row.kind != nil
                    || (!word.isEmpty
                        && row.text.range(of: word, options: [.caseInsensitive, .widthInsensitive]) != nil)
            else { return nil }
            return Candidate(id: index, label: row.kind ?? "指定文字", rect: row.rect)
        }
    }

    func masks(for selected: [Candidate], color: AnnotationColor, size: CGSize) -> [PixelateObject] {
        guard size.width > 0, size.height > 0 else { return [] }
        let canvas = expandedCanvas ?? CGRect(origin: .zero, size: size)
        let scale = CGAffineTransform(translationX: canvas.minX, y: canvas.minY)
            .scaledBy(x: canvas.width / CGFloat(image.width), y: canvas.height / CGFloat(image.height))
        let batch = ObjectID()
        return selected.map { PixelateObject(rect: $0.rect.applying(scale), solidColor: color, batch: batch) }
    }
}
