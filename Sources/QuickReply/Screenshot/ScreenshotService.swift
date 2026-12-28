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

    var pixelSize: CGSize {
        CGSize(
            width: (rect.width * scale).rounded(),
            height: (rect.height * scale).rounded()
        )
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
    static func cropSnapshot(_ snapshot: CGImage, to rect: CGRect, scale: CGFloat) -> CGImage? {
        let imageBounds = CGRect(x: 0, y: 0, width: snapshot.width, height: snapshot.height)
        let crop = CGRect(
            x: (rect.minX * scale).rounded(),
            y: (rect.minY * scale).rounded(),
            width: (rect.width * scale).rounded(),
            height: (rect.height * scale).rounded()
        ).intersection(imageBounds)
        guard crop.width >= 1, crop.height >= 1 else { return nil }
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

    static func capture(
        _ selection: ScreenshotSelection,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> CGImage {
        // ScreenCaptureKit would raise the system screen-recording consent
        // dialog on every unattended UI-test run. A synthetic frame keeps the
        // whole overlay → copy/edit flow testable without TCC.
        if UITestMode.isActive() { return try syntheticImage(size: selection.pixelSize) }
        let capture = try await ScreenCaptureService.prepareSnapshots()
        return try await capture(selection, excludingWindowIDs)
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
        limit: Int = PasteboardBackup.maxBytes,
        restore: ((PasteboardBackup, NSPasteboard) -> Bool)? = nil,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) throws {
        let version = pasteboard.changeCount
        guard let data = pngData(from: image) else { throw ScreenshotError.encodingFailed }
        try copyPNGDataToPasteboard(
            data, pasteboard: pasteboard, expectedChangeCount: version, limit: limit, restore: restore, write: write)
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
    static func copyPNGDataToPasteboard(
        _ data: Data,
        pasteboard: NSPasteboard = UITestMode.pasteboard,
        expectedChangeCount: Int? = nil,
        limit: Int = PasteboardBackup.maxBytes,
        capture: (NSPasteboard, Int) -> PasteboardBackup? = {
            PasteboardBackup.capture(from: $0, limit: $1)
        },
        restore: ((PasteboardBackup, NSPasteboard) -> Bool)? = nil,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) throws {
        if let expectedChangeCount, pasteboard.changeCount != expectedChangeCount {
            throw ScreenshotError.clipboardChanged
        }
        let item = NSPasteboardItem()
        guard item.setData(data, forType: .png) else { throw ScreenshotError.encodingFailed }
        _ = try replaceItem(
            item, on: pasteboard, expectedChangeCount: expectedChangeCount, limit: limit,
            capture: capture, restore: restore, write: write)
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
        _ item: NSPasteboardItem, on pasteboard: NSPasteboard, expectedChangeCount: Int?,
        limit: Int = PasteboardBackup.maxBytes,
        capture: (NSPasteboard, Int) -> PasteboardBackup? = { PasteboardBackup.capture(from: $0, limit: $1) },
        restore: ((PasteboardBackup, NSPasteboard) -> Bool)? = nil,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) throws -> Int {
        // Without a complete snapshot, clearing first could lose the original
        // clipboard if the write fails, so refuse instead.
        guard let backup = capture(pasteboard, limit) else {
            throw ScreenshotError.clipboardUnavailable
        }
        switch PasteboardTransaction.replace(
            pasteboard, with: [item], backup: backup, expectedChangeCount: expectedChangeCount, write: write,
            restore: restore)
        {
        case .written(let count):
            return count
        case .clipboardChanged:
            throw ScreenshotError.clipboardChanged
        case .writeFailedRolledBack:
            throw ScreenshotError.clipboardWriteFailed
        case .writeFailedAndLostBackup:
            throw ScreenshotError.clipboardRestoreFailed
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
    case clipboardUnavailable
    case clipboardRestoreFailed
    case timedOut
    case noRecognizedText
    case missingFrozenImage

    var errorDescription: String? {
        switch self {
        case .encodingFailed: return "无法编码截图。"
        case .clipboardChanged: return "剪贴板刚刚被其他应用修改，本次未复制截图，请重试。"
        case .clipboardWriteFailed: return "截图未能写入剪贴板（原剪贴板内容已恢复），请重试。"
        case .clipboardRestoreFailed:
            return "截图未能写入剪贴板，原剪贴板内容也未能恢复，已被清空；请重新复制需要的内容后重试。"
        case .clipboardUnavailable:
            return
                "当前剪贴板包含暂时无法读取的表示，或总大小超过 \(PasteboardBackup.maxBytes / 1_000_000) MB，无法安全备份。为避免复制失败时丢失原内容，本次未复制截图；请清空剪贴板或重新复制后重试。"
        case .timedOut: return "截图超时，请重试。"
        case .noRecognizedText: return "选区内没有识别到清晰的文字，请重新框选。"
        case .missingFrozenImage: return "未能获得框选时的画面，请重新截图。"
        }
    }
}
