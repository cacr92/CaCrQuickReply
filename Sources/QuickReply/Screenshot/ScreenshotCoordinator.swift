import AppKit
import CoreGraphics

/// Orchestrates the screenshot flows: region selection, capture, long-image
/// stitching and the annotation editor. Owned by `Coordinator`.
@MainActor
final class ScreenshotCoordinator {
    /// Called when screen-recording permission is missing, so the app layer can
    /// show its own guide and open System Settings.
    var onPermissionDenied: (() -> Void)?

    private var overlay: CaptureOverlayController?
    private var editor: AnnotationEditorController?
    private var hud: ScrollCaptureHUDController?

    func captureArea() {
        guard ensurePermission() else { return }
        presentSelection { [weak self] selection in
            guard let self, let selection else { return }
            Task { @MainActor in
                do {
                    let image = try await ScreenshotService.capture(selection)
                    self.showEditor(image: image)
                } catch {
                    self.presentCaptureError(error)
                }
            }
        }
    }

    func captureScrolling() {
        guard ensurePermission() else { return }
        presentSelection { [weak self] selection in
            guard let self, let selection else { return }
            self.startScrolling(selection: selection)
        }
    }

    private func presentSelection(
        completion: @escaping (ScreenshotSelection?) -> Void
    ) {
        let overlay = CaptureOverlayController()
        self.overlay = overlay
        overlay.start { [weak self] selection in
            self?.overlay = nil
            completion(selection)
        }
    }

    private func startScrolling(selection: ScreenshotSelection) {
        let hud = ScrollCaptureHUDController()
        self.hud = hud
        hud.start(selection: selection) { [weak self] image, cancelled in
            guard let self else { return }
            self.hud = nil
            guard !cancelled else { return }
            guard let image else {
                self.presentAlert(
                    title: "长截图失败",
                    message: "未能拼接出有效长图，请确认截取区域内的页面可以滚动后重试。"
                )
                return
            }
            self.showEditor(image: image)
        }
    }

    private func showEditor(image: CGImage) {
        let editor = AnnotationEditorController(image: image)
        self.editor = editor
        editor.onClose = { [weak self] in self?.editor = nil }
        editor.show()
    }

    private func ensurePermission() -> Bool {
        if ScreenshotService.hasScreenRecordingPermission() { return true }
        _ = ScreenshotService.requestScreenRecordingPermission()
        onPermissionDenied?()
        return false
    }

    private func presentCaptureError(_ error: Error) {
        let message: String
        switch error {
        case ScreenCaptureError.permissionDenied:
            message = "未获得“屏幕录制”权限。请在系统设置 → 隐私与安全性 → 屏幕录制中允许 QuickReply，然后重新启动应用。"
        case ScreenCaptureError.noDisplay:
            message = "没有找到可截图的显示器。"
        case ScreenCaptureError.failed(let reason):
            message = "系统截图失败：\(reason)"
        case ScreenshotError.encodingFailed:
            message = "截图编码失败，请重试。"
        default:
            message = error.localizedDescription
        }
        presentAlert(title: "截图失败", message: message)
    }

    private func presentAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        NSApp.activate()
        alert.runModal()
    }
}
