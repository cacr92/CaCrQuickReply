import CoreGraphics
import Foundation
@preconcurrency import Vision

enum ScreenshotText {
    typealias Recognizer = @Sendable (CGImage) async throws -> String

    static func languages(supported: [String]) -> [String] {
        ["zh-Hans", "en-US"].filter(supported.contains)
    }

    static func cleaned(_ lines: [(String, Float)]) -> String {
        lines.compactMap { text, confidence in
            guard confidence >= 0.5 else { return nil }
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return line.isEmpty ? nil : line
        }.joined(separator: "\n")
    }

    static func recognize(_ image: CGImage) async throws -> String {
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
        let result = cleaned(
            (request.results ?? []).compactMap { observation in
                guard let best = observation.topCandidates(1).first else { return nil }
                return (best.string, best.confidence)
            })
        guard !result.isEmpty else { throw ScreenshotError.noRecognizedText }
        return result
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
