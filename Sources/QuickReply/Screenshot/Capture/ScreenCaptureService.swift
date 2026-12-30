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

actor WindowDiscovery {
    enum Purpose: Hashable, Sendable { case capture, suggestions }
    private var active: [Purpose: Int] = [:]

    func perform<Value>(_ purpose: Purpose, operation: @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        // Allow one replacement for a stuck capture, with hover discovery on a separate budget.
        let limit = purpose == .capture ? 2 : 1
        guard active[purpose, default: 0] < limit else {
            throw ScreenCaptureError.failed("系统窗口查询繁忙，请稍后重试。")
        }
        active[purpose, default: 0] += 1
        // A caller's deadline can expire while ScreenCaptureKit still owns the outstanding request.
        defer { active[purpose, default: 0] -= 1 }
        let value = try await operation()
        try Task.checkCancellation()
        return value
    }
}

enum ScreenCaptureService {
    typealias SnapshotProvider = @Sendable (ScreenshotSelection, Set<CGWindowID>) async throws -> CGImage
    private static let discovery = WindowDiscovery()

    static func discover(_ purpose: WindowDiscovery.Purpose, visibleOnly: Bool) async throws -> SCShareableContent {
        try await discovery.perform(purpose) {
            try await SCShareableContent.excludingDesktopWindows(
                purpose == .suggestions, onScreenWindowsOnly: visibleOnly)
        }
    }

    static func contentForCapture<Content>(
        visibleOnly: Bool, requiredIDs: () async -> Set<CGWindowID>,
        discover: (Bool) async throws -> Content, containsWindow: (Content, CGWindowID) -> Bool,
        missing: Error
    ) async throws -> Content {
        // WindowServer can assign IDs before a single ScreenCaptureKit list contains all panels.
        for onlyVisible in [visibleOnly, false] {
            try Task.checkCancellation()
            let content = try await discover(onlyVisible)
            try Task.checkCancellation()
            let required = await requiredIDs()
            try Task.checkCancellation()
            if required.allSatisfy({ containsWindow(content, $0) }) { return content }
        }
        throw missing
    }

    static func prepareSnapshots(requiredIDs: () async -> Set<CGWindowID>) async throws -> SnapshotProvider {
        let content: SCShareableContent
        do {
            content = try await contentForCapture(
                visibleOnly: false, requiredIDs: requiredIDs,
                discover: { try await discover(.capture, visibleOnly: $0) },
                containsWindow: { list, id in list.windows.contains { $0.windowID == id } },
                missing: ScreenCaptureError.failed("未能排除截图选区浮层，请重试。"))
        } catch {
            throw classify(error)
        }
        return { selection, ids in
            try await captureDisplay(
                size: selection.screenFrame.size, displayID: selection.displayID,
                excludingWindowIDs: ids, content: content)
        }
    }

    private static func captureDisplay(
        size: CGSize,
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
            let config = fullDisplayConfiguration(displaySize: size, scale: CGFloat(filter.pointPixelScale))

            return try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            throw classify(error)
        }
    }

    /// The frozen selection and later scroll frames must use the same native pixels.
    /// Leaving sourceRect unset avoids resampling before the shared crop.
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
