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

        // Split the non-overlapping part evenly so the last tile is never a narrow sliver.
        let overlap = 128
        let maxTiles = 64
        func spans(_ length: Int) -> [Range<Int>] {
            guard length > limit else { return [0..<length] }
            let body = length - overlap
            let count = 1 + (body - 1) / (limit - overlap)
            guard count <= maxTiles else { return [] }
            return (0..<count).map { index in
                (body * index / count)..<(body * (index + 1) / count + overlap)
            }
        }
        let columns = spans(image.width)
        let rows = spans(image.height)
        guard !columns.isEmpty, !rows.isEmpty, columns.count * rows.count <= maxTiles else {
            throw ScreenshotError.noRecognizedText
        }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        var lines: [Line] = []
        var rightCuts: [CGRect] = []
        var bottomCuts: [CGRect] = []
        var seams: [(tile: CGRect, points: [CGPoint])] = []

        // Re-read matching cuts from opposite sides together. Never join partial strings.
        func scheduleSeam(_ box: CGRect, matching cuts: [CGRect]) {
            guard let cut = cuts.first(where: { $0.intersects(box) }) else { return }
            let shared = box.intersection(cut)
            let point = CGPoint(x: shared.midX, y: shared.midY)
            if let index = seams.firstIndex(where: { $0.tile.contains(box.union(cut)) }) {
                seams[index].points.append(point)
                return
            }
            guard seams.count < 8 else { return }
            func origin(_ center: CGFloat, _ length: CGFloat) -> CGFloat {
                max(0, min(floor(center) - CGFloat(limit / 2), length - CGFloat(limit)))
            }
            let tile = CGRect(
                x: origin(point.x, bounds.width), y: origin(point.y, bounds.height),
                width: min(CGFloat(limit), bounds.width), height: min(CGFloat(limit), bounds.height))
            seams.append((tile, [point]))
        }

        // Every read shares the original deadline and the same flattened, redacted pixels.
        func scan(_ tile: CGRect, matching points: [CGPoint]? = nil) async throws {
            try Task.checkCancellation()
            guard let pixels = image.cropping(to: tile) else { throw ScreenshotError.encodingFailed }
            let candidates = try await read(pixels)
            try Task.checkCancellation()
            for line in candidates {
                guard let text = validText(line.text, confidence: line.confidence) else { continue }
                let box = line.rect.offsetBy(dx: tile.minX, dy: tile.minY).intersection(tile)
                guard !box.isEmpty else { continue }
                let left = tile.minX > 0 && box.minX <= tile.minX + 1
                let top = tile.minY > 0 && box.minY <= tile.minY + 1
                let right = tile.maxX < bounds.maxX && box.maxX >= tile.maxX - 1
                let bottom = tile.maxY < bounds.maxY && box.maxY >= tile.maxY - 1
                if left || top || right || bottom {
                    guard points == nil else { continue }
                    if left { scheduleSeam(box, matching: rightCuts) }
                    if top { scheduleSeam(box, matching: bottomCuts) }
                    if right { rightCuts.append(box) }
                    if bottom { bottomCuts.append(box) }
                    continue
                }
                if let points, !points.contains(where: { box.contains($0) }) { continue }
                lines.append(Line(text: text, confidence: line.confidence, rect: box))
            }
        }
        for y in rows {
            for x in columns {
                try await scan(CGRect(x: x.lowerBound, y: y.lowerBound, width: x.count, height: y.count))
            }
        }
        let pending = seams
        for seam in pending { try await scan(seam.tile, matching: seam.points) }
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
