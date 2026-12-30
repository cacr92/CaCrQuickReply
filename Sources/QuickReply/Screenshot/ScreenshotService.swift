import AppKit
import CoreGraphics
import QuickReplyCore

/// A confirmed region selection in the display's local top-left point space —
/// exactly the space `SCStreamConfiguration.sourceRect` expects.
struct ScreenshotSelection: Equatable {
    let rect: CGRect
    let displayID: CGDirectDisplayID
    let scale: CGFloat
    let screenFrame: CGRect
    let screenVisibleFrame: CGRect
    var rotation: Double = 0

    var annotationSize: CGSize {
        CGSize(width: rect.width * scale, height: rect.height * scale)
    }

    func outputScale(for image: CGImage) -> CGFloat {
        guard rect.width > 0, CGFloat(image.width) != pixelSize.width else { return scale }
        return CGFloat(image.width) / rect.width
    }

    var pixelSize: CGSize {
        CGSize(
            width: (rect.width * scale).rounded(),
            height: (rect.height * scale).rounded()
        )
    }
}

enum ScreenshotKey {
    static func modifiers(_ flags: NSEvent.ModifierFlags) -> NSEvent.ModifierFlags {
        flags.intersection([.command, .option, .control, .shift, .function])
    }

    static func commandKey(_ event: NSEvent) -> String? {
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return nil }
        let flags = modifiers(event.modifierFlags)
        if flags == .command { return key }
        if flags == [.command, .shift], ["z", "[", "]", "{", "}"].contains(key) { return key }
        return nil
    }

    static func nudge(forKeyCode code: UInt16, modifiers: NSEvent.ModifierFlags) -> CGVector? {
        guard modifiers.intersection([.control, .option, .command]).isEmpty else { return nil }
        let step: CGFloat = modifiers.contains(.shift) ? 10 : 1
        switch code {
        case 123: return CGVector(dx: -step, dy: 0)
        case 124: return CGVector(dx: step, dy: 0)
        case 125: return CGVector(dx: 0, dy: step)
        case 126: return CGVector(dx: 0, dy: -step)
        default: return nil
        }
    }
}

/// Pure geometry shared by the capture overlay and the annotation canvas.
enum ScreenshotGeometry {
    /// Fits the image into `bounds` without upscaling, centered.
    static func imageRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
            bounds.width > 0, bounds.height > 0
        else { return .zero }
        let scale = min(
            bounds.width / imageSize.width,
            bounds.height / imageSize.height,
            1
        )
        let size = CGSize(
            width: imageSize.width * scale,
            height: imageSize.height * scale
        )
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    static func imagePoint(
        fromView point: CGPoint,
        imageRect: CGRect,
        imageSize: CGSize
    ) -> CGPoint {
        guard imageRect.width > 0, imageRect.height > 0 else { return .zero }
        return CGPoint(
            x: (point.x - imageRect.minX) * imageSize.width / imageRect.width,
            y: (point.y - imageRect.minY) * imageSize.height / imageRect.height
        )
    }

    static func viewRect(
        fromImage rect: CGRect,
        imageRect: CGRect,
        imageSize: CGSize
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        return CGRect(
            x: imageRect.minX + rect.minX * imageRect.width / imageSize.width,
            y: imageRect.minY + rect.minY * imageRect.height / imageSize.height,
            width: rect.width * imageRect.width / imageSize.width,
            height: rect.height * imageRect.height / imageSize.height
        )
    }

    /// Crops a full-display freeze snapshot (top-left pixel space) down to the
    /// selection rect in the overlay's local point space.
    static func snapshotRect(_ snapshot: CGImage, to rect: CGRect, displaySize: CGSize) -> CGRect? {
        guard displaySize.width > 0, displaySize.height > 0, !rect.isEmpty else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: snapshot.width, height: snapshot.height)
        let x = bounds.width / displaySize.width
        let y = bounds.height / displaySize.height
        let left = (rect.minX * x).rounded()
        let top = (rect.minY * y).rounded()
        let crop = CGRect(
            x: left, y: top,
            width: (rect.maxX * x).rounded() - left,
            height: (rect.maxY * y).rounded() - top
        ).intersection(bounds)
        return crop.isEmpty ? nil : crop
    }

    static func cropSnapshot(_ snapshot: CGImage, to rect: CGRect, displaySize: CGSize) -> CGImage? {
        guard let crop = snapshotRect(snapshot, to: rect, displaySize: displaySize) else { return nil }
        return snapshot.cropping(to: crop)
    }

    /// The union of the region painted last frame and the new one, expanded to
    /// cover strokes/handles and clipped to the view. Interactive views use
    /// this to repaint only what changed instead of their whole bounds.
    static func repaintRect(
        previous: CGRect,
        next: CGRect,
        padding: CGFloat,
        bounds: CGRect
    ) -> CGRect {
        guard !next.isNull, !next.isEmpty else {
            return previous.isEmpty ? .zero : previous.intersection(bounds)
        }
        let padded = next.insetBy(dx: -padding, dy: -padding)
        // A `.zero` previous is empty; unioning it would pull the rect back to
        // the origin and repaint far more than needed.
        return (previous.isEmpty ? padded : padded.union(previous)).intersection(bounds)
    }
}

enum ScreenshotService {
    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestScreenRecordingPermission() -> Bool {
        // Same TCC guard as PasteService: UI tests assert the guide, not a dialog.
        guard !UITestMode.isActive() else { return false }
        return CGRequestScreenCaptureAccess()
    }

    static func syntheticImage(size: CGSize) throws -> CGImage {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { throw ScreenshotError.encodingFailed }
        ctx.setFillColor(CGColor(gray: 0.82, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(gray: 0.55, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: max(1, height / 3)))
        guard let image = ctx.makeImage() else { throw ScreenshotError.encodingFailed }
        return image
    }

    static func copyToPasteboard(
        _ image: CGImage,
        pasteboard: NSPasteboard = UITestMode.pasteboard,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) throws {
        let version = pasteboard.changeCount
        guard let data = pngData(from: image) else { throw ScreenshotError.encodingFailed }
        try copyPNGDataToPasteboard(data, pasteboard: pasteboard, expectedChangeCount: version, write: write)
    }

    // Pin the version at the user's click, before capture and encoding can suspend.
    static func preparePNGCopy(to pasteboard: NSPasteboard = UITestMode.pasteboard) -> (Data) -> Result<Void, Error> {
        let version = pasteboard.changeCount
        return { data in
            Result { try copyPNGDataToPasteboard(data, pasteboard: pasteboard, expectedChangeCount: version) }
        }
    }

    /// Pasteboard half of `copyToPasteboard`, so callers can encode PNG off the
    /// main thread and only touch the pasteboard here.
    private static func copyPNGDataToPasteboard(
        _ data: Data,
        pasteboard: NSPasteboard,
        expectedChangeCount: Int,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) throws {
        guard pasteboard.changeCount == expectedChangeCount else { throw ScreenshotError.clipboardChanged }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { throw ScreenshotError.encodingFailed }
        _ = try replaceItem(item, on: pasteboard, expectedChangeCount: expectedChangeCount, write: write)
    }

    static func copyRecognizedText(
        _ text: String, to pasteboard: NSPasteboard, expectedChangeCount: Int
    ) throws -> Int {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ScreenshotError.noRecognizedText
        }
        guard pasteboard.changeCount == expectedChangeCount else { throw ScreenshotError.clipboardChanged }
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { throw ScreenshotError.encodingFailed }
        return try replaceItem(item, on: pasteboard, expectedChangeCount: expectedChangeCount)
    }

    private static func replaceItem(
        _ item: NSPasteboardItem, on pasteboard: NSPasteboard, expectedChangeCount: Int,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) throws -> Int {
        switch PasteboardTransaction.replace(
            pasteboard, with: [item], expectedChangeCount: expectedChangeCount, write: write)
        {
        case .written(let count):
            return count
        case .clipboardChanged:
            throw ScreenshotError.clipboardChanged
        case .writeFailed:
            throw ScreenshotError.clipboardWriteFailed
        }
    }

    static func save(_ image: CGImage, to url: URL) throws {
        guard let data = pngData(from: image) else {
            throw ScreenshotError.encodingFailed
        }
        try data.write(to: url, options: .atomic)
    }

    nonisolated static func pngData(from image: CGImage, scale: CGFloat = 1) -> Data? {
        let bitmap = NSBitmapImageRep(cgImage: image)
        // Persist the point size as PNG resolution metadata without resampling the pixels.
        if scale.isFinite, scale > 0 {
            bitmap.size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        }
        return bitmap.representation(using: .png, properties: [:])
    }
}

/// The entry gate for screen capture, split out for testability.
/// `CGPreflightScreenCaptureAccess()` can report false while the grant is
/// already in place (common after granting or rebuilding), so the request's
/// answer is authoritative; ignoring it showed the permission guide every time.
enum ScreenshotPermission {
    static var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    static func ensure(
        hasAccess: () -> Bool,
        requestAccess: () -> Bool
    ) -> Bool {
        hasAccess() || requestAccess()
    }
}

enum ScreenshotError: LocalizedError, Equatable {
    case encodingFailed
    case clipboardChanged
    case clipboardWriteFailed
    case timedOut
    case noRecognizedText
    case missingFrozenImage

    var errorDescription: String? {
        switch self {
        case .encodingFailed: return "无法生成图片，请缩小选区后重试。"
        case .clipboardChanged: return "剪贴板内容已更改。已保留新内容，请重新复制截图。"
        case .clipboardWriteFailed: return "截图未能写入剪贴板，请重试。"
        case .timedOut: return "截图超时，请重试。"
        case .noRecognizedText: return "选区内没有识别到清晰的文字，请重新框选。"
        case .missingFrozenImage: return "未能获得框选时的画面，请重新截图。"
        }
    }
}
