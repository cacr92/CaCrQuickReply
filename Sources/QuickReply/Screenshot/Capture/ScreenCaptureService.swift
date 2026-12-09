import CoreGraphics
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
    /// Captures `rect` in the display's local top-left point space — exactly
    /// the space `SCStreamConfiguration.sourceRect` expects.
    static func captureArea(
        rect: CGRect,
        displayID: CGDirectDisplayID
    ) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(
            false, onScreenWindowsOnly: false
        )
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.noDisplay
        }

        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.captureResolution = .best
        config.showsCursor = false
        config.sourceRect = rect
        // Use the display's real point-to-pixel scale; hardcoding 2x blurs
        // non-Retina displays and under-samples @3x ones.
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int((rect.width * scale).rounded()))
        config.height = max(1, Int((rect.height * scale).rounded()))

        do {
            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            if !CGPreflightScreenCaptureAccess() {
                throw ScreenCaptureError.permissionDenied
            }
            throw ScreenCaptureError.failed(error.localizedDescription)
        }
    }
}
