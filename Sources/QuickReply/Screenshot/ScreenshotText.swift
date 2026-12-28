import CoreGraphics
import Foundation
@preconcurrency import Vision

enum ScreenshotText {
    typealias Recognizer = @Sendable (CGImage) async throws -> String

    static func languages(supported: [String]) -> [String] {
        ["zh-Hans", "en-US"].filter(supported.contains)
    }

    private static func validText(_ text: String, confidence: Float) -> String? {
        guard confidence >= 0.5 else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.isEmpty ? nil : line
    }

    static func cleaned(_ lines: [(String, Float)]) -> String {
        lines.compactMap { validText($0.0, confidence: $0.1) }.joined(separator: "\n")
    }

    struct Line: Sendable {
        let text: String
        let confidence: Float
        let rect: CGRect
    }

    static func recognize(_ image: CGImage) async throws -> String {
        try await recognize(image, read: readLines)
    }

    static func recognize(_ image: CGImage, read: (CGImage) async throws -> [Line]) async throws -> String {
        try Task.checkCancellation()
        let result = cleaned(try await read(image).map { ($0.text, $0.confidence) })
        try Task.checkCancellation()
        if !result.isEmpty { return result }
        let limit = 2000
        guard max(image.width, image.height) > limit else { throw ScreenshotError.noRecognizedText }

        // Keep both passes within the caller's single deadline and use only the already redacted image.
        func spans(_ length: Int) -> [Range<Int>] {
            guard length > limit else { return [0..<length] }
            let middle = length / 2
            return [0..<(middle + 64), (middle - 64)..<length]
        }
        var lines: [Line] = []
        for y in spans(image.height) {
            for x in spans(image.width) {
                try Task.checkCancellation()
                let tile = CGRect(x: x.lowerBound, y: y.lowerBound, width: x.count, height: y.count)
                guard let pixels = image.cropping(to: tile) else { throw ScreenshotError.encodingFailed }
                let candidates = try await read(pixels)
                try Task.checkCancellation()
                for line in candidates {
                    guard let text = validText(line.text, confidence: line.confidence), !line.rect.isEmpty else {
                        continue
                    }
                    let box = line.rect.offsetBy(dx: tile.minX, dy: tile.minY)
                    // Don't copy partial words cut at internal edges. Outer image edges are valid.
                    guard x.lowerBound == 0 || box.minX > tile.minX + 1,
                        y.lowerBound == 0 || box.minY > tile.minY + 1,
                        x.upperBound == image.width || box.maxX < tile.maxX - 1,
                        y.upperBound == image.height || box.maxY < tile.maxY - 1
                    else { continue }
                    lines.append(Line(text: text, confidence: line.confidence, rect: box))
                }
            }
        }
        guard !lines.isEmpty else { throw ScreenshotError.noRecognizedText }
        let text = readingOrder(lines)
        try Task.checkCancellation()
        return text
    }

    private static func readingOrder(_ lines: [Line]) -> String {
        var ordered: [String] = []
        var row: [Line] = []
        for line in lines.sorted(by: { $0.rect.midY < $1.rect.midY }) {
            if let first = row.first,
                line.rect.midY - first.rect.midY > min(first.rect.height, line.rect.height) / 2
            {
                ordered += row.sorted { $0.rect.minX < $1.rect.minX }.map(\.text)
                row.removeAll(keepingCapacity: true)
            }
            if let match = row.firstIndex(where: {
                $0.text == line.text
                    && $0.rect.intersection(line.rect).width > min($0.rect.width, line.rect.width) / 2
            }) {
                if row[match].confidence < line.confidence { row[match] = line }
            } else {
                row.append(line)
            }
        }
        ordered += row.sorted { $0.rect.minX < $1.rect.minX }.map(\.text)
        return ordered.joined(separator: "\n")
    }

    static func readLines(_ image: CGImage) async throws -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        let available = languages(supported: try request.supportedRecognitionLanguages())
        if !available.isEmpty { request.recognitionLanguages = available }
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        } onCancel: {
            request.cancel()
        }
        try Task.checkCancellation()
        return (request.results ?? []).compactMap { observation in
            guard let best = observation.topCandidates(1).first else { return nil }
            let box = VNImageRectForNormalizedRect(observation.boundingBox, image.width, image.height)
            let rect = CGRect(x: box.minX, y: CGFloat(image.height) - box.maxY, width: box.width, height: box.height)
            return Line(text: best.string, confidence: best.confidence, rect: rect)
        }
    }

    static func extract(
        _ region: FrozenRegion?, rect: CGRect, objects: [any AnnotationObject],
        annotationSize: CGSize? = nil, recognize: @escaping Recognizer
    ) async throws -> String {
        // Never substitute a later live capture: it may contain different private content.
        guard let source = try await region?.image(in: rect) else { throw ScreenshotError.missingFrozenImage }
        try Task.checkCancellation()
        guard let rendered = ScreenshotCoordinator.flatten(source, objects, annotationSize: annotationSize) else {
            throw ScreenshotError.encodingFailed
        }
        try Task.checkCancellation()
        return try await recognize(rendered)
    }
}
