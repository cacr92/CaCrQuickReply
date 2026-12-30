import CoreGraphics
import CoreVideo
import ScreenCaptureKit

enum ScreenCaptureError: LocalizedError {
    case noDisplay
    case permissionDenied
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "没有找到可截图的显示器。"
        case .permissionDenied: return "未获得“屏幕录制”权限。"
        case .failed(let reason): return "系统截图失败：\(reason)"
        }
    }
}

enum ScreenCaptureService {
    typealias SnapshotProvider = @Sendable (ScreenshotSelection, Set<CGWindowID>) async throws -> CGImage

    static func prepareSnapshots() async throws -> SnapshotProvider {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw classify(error)
        }
        return { selection, ids in
            try await captureArea(
                rect: selection.rect, displayID: selection.displayID, excludingWindowIDs: ids, content: content)
        }
    }

    /// Captures `rect` in the display's local top-left point space — exactly
    /// the space `SCStreamConfiguration.sourceRect` expects.
    private static func captureArea(
        rect: CGRect,
        displayID: CGDirectDisplayID,
        excludingWindowIDs: Set<CGWindowID>,
        content: SCShareableContent
    ) async throws -> CGImage {
        do {
            guard let display = content.displays.first(where: { $0.displayID == displayID })
            else {
                throw ScreenCaptureError.noDisplay
            }

            // The freeze snapshot is taken while the capture overlay is on
            // screen, so exclude our overlay panels or the dim layer lands in it.
            let excluded = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
            let filter = SCContentFilter(display: display, excludingWindows: excluded)
            let config = configuration(rect: rect, filter: filter)

            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            throw classify(error)
        }
    }

    /// Shared by the one-shot area capture and the scrolling capture frames.
    static func configuration(rect: CGRect, filter: SCContentFilter) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.captureResolution = .best
        config.showsCursor = false
        config.sourceRect = rect
        let size = pixelSize(for: rect, scale: CGFloat(filter.pointPixelScale))
        config.width = size.width
        config.height = size.height
        return config
    }

    /// Full-display capture for scrolling frames, cropped afterwards by the
    /// caller. Leaving `sourceRect` unset and requesting native backing pixels
    /// avoids the resampling of partial `sourceRect` captures.
    static func fullDisplayConfiguration(displaySize: CGSize, scale: CGFloat) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.captureResolution = .best
        config.scalesToFit = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        let size = pixelSize(for: CGRect(origin: .zero, size: displaySize), scale: scale)
        config.width = size.width
        config.height = size.height
        return config
    }

    /// Use the display's real point-to-pixel scale: hardcoding 2x blurs
    /// non-Retina displays and under-samples @3x ones.
    static func pixelSize(for rect: CGRect, scale: CGFloat) -> (width: Int, height: Int) {
        (
            max(1, Int((rect.width * scale).rounded())),
            max(1, Int((rect.height * scale).rounded()))
        )
    }

    /// Permission is reported by ScreenCaptureKit itself (`-3801`). A preflight
    /// check here would mislabel ordinary failures whenever it lags behind.
    static func classify(_ error: Error) -> Error {
        if let captureError = error as? ScreenCaptureError {
            return captureError
        }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain,
            nsError.code == SCStreamError.Code.userDeclined.rawValue
        {
            return ScreenCaptureError.permissionDenied
        }
        return ScreenCaptureError.failed(nsError.localizedDescription)
    }
}
