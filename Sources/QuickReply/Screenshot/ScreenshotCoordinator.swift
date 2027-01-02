import AppKit
import CoreGraphics

/// Orchestrates the screenshot flows: region selection, capture, long-image
/// stitching and the annotation editor. Owned by `Coordinator`.
@MainActor
final class ScreenshotCoordinator {
    /// Called when screen-recording permission is missing, so the app layer can
    /// show its own guide and open System Settings.
    var onPermissionDenied: (() -> Void)?
    var onTextCopied: ((Int) -> Void)?

    private var overlay: CaptureOverlayController?
    private var editor: AnnotationEditorController?
    private var hud: ScrollCaptureHUDController?
    private var isCapturing = false
    /// Quick-copy encoding and editor flattening run after the capture task
    /// returns; they must still block a second flow or two results race.
    private var pendingPostProcessing = 0
    private let settings: SettingsStore

    init(settings: SettingsStore = SettingsStore()) {
        self.settings = settings
    }

    /// A second menu/hotkey press must not replace the active overlay, editor
    /// or scrolling session and leak the one already on screen.
    private var isBusy: Bool {
        Self.isBusy(
            overlay: overlay != nil,
            editor: editor != nil,
            hud: hud != nil,
            capturing: isCapturing,
            postProcessing: pendingPostProcessing > 0
        )
    }

    /// A selection overlay or editor already owns the screen and the keyboard;
    /// opening Peek on top would steal key status and consume Esc/Return.
    var isCaptureUIActive: Bool { isBusy }

    func allowsTermination() async -> Bool {
        guard let editor else { return true }
        return await editor.allowsTermination()
    }

    static func isBusy(
        overlay: Bool, editor: Bool, hud: Bool, capturing: Bool, postProcessing: Bool = false
    ) -> Bool {
        overlay || editor || hud || capturing || postProcessing
    }

    func captureArea(onReply: @escaping (String, Int) -> Void) {
        presentSelection { [weak self] result, startVersion in
            guard let self, let result else { return }
            switch result {
            case .extractedText(let result, let version, let action):
                do {
                    let text = try result.get()
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw ScreenshotError.noRecognizedText
                    }
                    switch action {
                    case .copy:
                        let count = try ScreenshotService.copyRecognizedText(
                            text, to: UITestMode.pasteboard, expectedChangeCount: version)
                        self.onTextCopied?(count)
                    case .reply:
                        // The reply is not a copy command. Protect newer data even while the user was selecting.
                        onReply(text, startVersion)
                    }
                } catch {
                    self.presentAlert(
                        title: action == .copy ? "未能复制文字" : "未能提取文字", message: Self.textFailureMessage(error))
                }
            case .quickCopy(let selection, let objects, let frozen):
                let copy = ScreenshotService.preparePNGCopy()
                self.capture(selection, frozen: frozen) { [weak self] image in
                    self?.renderOffMain(
                        image, objects,
                        transform: {
                            Self.quickCopyPNGData(
                                $0, objects: $1, scale: selection.outputScale(for: $0),
                                annotationSize: selection.annotationSize)
                        }
                    ) { data in
                        try copy(data).get()
                    }
                }
            case .edit(let selection, let objects, let frozen):
                self.capture(selection, frozen: frozen) { [weak self] image in
                    guard let self else { return }
                    self.renderOffMain(
                        image, objects, transform: { Self.editorImage($0, objects: $1, selection: selection) }
                    ) { [weak self] flattened in
                        self?.showEditor(
                            image: flattened, selection: selection, scale: selection.outputScale(for: flattened))
                    }
                }
            case .scrollCapture(let selection, let initialFrame):
                self.startScrolling(selection: selection, initialFrame: initialFrame)
            }
        }
    }

    func captureScrolling() {
        presentSelection(purpose: .scrollCapture) { [weak self] result, _ in
            guard let self, let result else { return }
            // A scrolling capture ignores quick-bar annotations; the region is what matters.
            switch result {
            case .extractedText: return
            case .scrollCapture(let selection, let initialFrame):
                self.startScrolling(selection: selection, initialFrame: initialFrame)
            case .quickCopy(let selection, _, _), .edit(let selection, _, _):
                self.startScrolling(selection: selection, initialFrame: nil)
            }
        }
    }

    static func textFailureMessage(_ error: Error) -> String {
        guard let failure = error as? ScreenshotError else { return "本机文字识别失败，请重新框选清晰的文字。" }
        switch failure {
        case .clipboardChanged: return "识别期间剪贴板已变化，已保留新内容。"
        case .timedOut: return "文字识别超时，请缩小选区重试。"
        case .clipboardWriteFailed: return "文字未能写入剪贴板，请重试。"
        case .encodingFailed: return "无法处理当前选区，请重新框选。"
        case .missingFrozenImage, .noRecognizedText: return failure.localizedDescription
        }
    }

    static func beginCapture(on pasteboard: NSPasteboard, isBusy: Bool, ensurePermission: () -> Bool) -> Int? {
        guard !isBusy, ensurePermission() else { return nil }
        // Starting either capture discards the previous clipboard even if the user cancels or only saves a file.
        return pasteboard.clearContents()
    }

    private func presentSelection(
        purpose: CaptureOverlayPurpose = .screenshot,
        completion: @escaping (CaptureOverlayResult?, Int) -> Void
    ) {
        guard
            let startVersion = Self.beginCapture(
                on: UITestMode.pasteboard, isBusy: isBusy, ensurePermission: ensurePermission)
        else { return }
        let overlay = CaptureOverlayController(style: settings.annotationStyle) { [weak self] style in
            self?.settings.updateAnnotationStyle(style)
        }
        overlay.privacyMode = settings.screenshotTextMode
        overlay.recognize = { [mode = settings.screenshotTextMode] image in
            try await ScreenshotText.recognize(image, mode: mode)
        }
        #if QUICKREPLY_UI_TEST
            if UITestMode.isActive(),
                ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_DISPLAY_DISCONNECTED"] == "1"
            {
                overlay.currentLayout = { [:] }
            }
            if UITestMode.isActive(), ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_OCR"] == "cancel" {
                overlay.recognize = { _ in
                    let (gate, release) = AsyncStream<Void>.makeStream()
                    defer { release.finish() }
                    for await _ in gate {}
                    throw CancellationError()
                }
            }
        #endif
        self.overlay = overlay
        overlay.start(purpose: purpose) { [weak self] result in
            self?.overlay = nil
            completion(result, startVersion)
        }
    }

    func capture(
        _ selection: ScreenshotSelection,
        frozen: FrozenRegion?,
        onFailure: ((Error) -> Void)? = nil,
        then handle: @escaping (CGImage) -> Void
    ) {
        // Reuse the overlay's frozen frame so what was selected is exactly what
        // gets copied or edited, even if the underlying window changed since.
        if case .ready(let image) = frozen {
            handle(image)
            return
        }
        isCapturing = true
        Task { @MainActor in
            defer { isCapturing = false }
            do {
                #if QUICKREPLY_UI_TEST
                    if UITestMode.isActive(), frozen == nil,
                        ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_MISSING_FREEZE"] != "1"
                    {
                        handle(try ScreenshotService.syntheticImage(size: selection.pixelSize))
                        return
                    }
                #endif
                guard let frozen else { throw ScreenshotError.missingFrozenImage }
                handle(try await frozen.image(in: selection.rect))
            } catch is CancellationError {
                return
            } catch {
                if let onFailure { onFailure(error) } else { presentCaptureError(error) }
            }
        }
    }

    nonisolated static let scheduleDeadline: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = {
        delay, action in
        DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: action)
    }

    /// ScreenCaptureKit can hang without returning; a bounded wait keeps the
    /// UI responsive and releases `isCapturing`. The aborted task is left to
    /// finish on its own because the system API offers no cancellation.
    nonisolated static func captureWithTimeout<Value: Sendable>(
        _ seconds: TimeInterval,
        scheduleTimeout: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void = scheduleDeadline,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            // The operation and the timeout race; the flag keeps resume single
            // without capturing a shared mutable var in @Sendable closures.
            let once = OneShotFlag()
            let finish: @Sendable (Result<Value, Error>) -> Void = { result in
                guard once.claim() else { return }
                continuation.resume(with: result)
            }
            let operationTask = Task {
                do { finish(.success(try await operation())) } catch { finish(.failure(error)) }
            }
            scheduleTimeout(seconds) {
                // The system API may ignore cancellation, but propagate it so
                // cooperative work stops and retries do not stack up.
                // Cancelling an AsyncStream may immediately return a final frame.
                guard once.claim() else { return }
                operationTask.cancel()
                continuation.resume(throwing: ScreenshotError.timedOut)
            }
        }
    }

    /// A 5K/6K flatten plus PNG encode can stall the main thread; snapshot the
    /// annotations, render off-main, and hand the result back on main.
    private func renderOffMain<T: Sendable>(
        _ image: CGImage,
        _ objects: [any AnnotationObject],
        transform: @escaping @Sendable (CGImage, [any AnnotationObject]) -> T?,
        then handle: @escaping @MainActor (T) throws -> Void
    ) {
        let snapshot = objects.map { $0.copy() }
        pendingPostProcessing += 1
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) {
                transform(image, snapshot)
            }.value
            guard let self else { return }
            defer { self.pendingPostProcessing -= 1 }
            do {
                guard let result else { throw ScreenshotError.encodingFailed }
                try handle(result)
            } catch {
                self.presentCaptureError(error)
            }
        }
    }

    nonisolated static func editorImage(
        _ image: CGImage, objects: [any AnnotationObject], selection: ScreenshotSelection,
        snapshot: (CGImage) -> CGImage? = ScrollStitcher.snapshot
    ) -> CGImage? {
        if !objects.isEmpty { return flatten(image, objects, annotationSize: selection.annotationSize) }
        // A crop shares the full frozen bitmap. Copy only when the editor would retain at least four times its area.
        guard
            selection.rect.width * selection.rect.height <= selection.screenFrame.width * selection.screenFrame.height
                / 4,
            image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.colorSpace?.model == .rgb,
            ImagePixelBudget.allows(width: image.width, height: image.height, limit: ImagePixelBudget.defaultLimit / 4)
        else { return image }
        return snapshot(image) ?? image
    }

    /// Burns the quick-bar annotations into the captured pixels. The output
    /// stays the exact selection size; annotations that stick out are clipped
    /// instead of growing transparent margins.
    nonisolated static func flatten(
        _ image: CGImage,
        _ objects: [any AnnotationObject], annotationSize: CGSize? = nil
    ) -> CGImage? {
        guard !objects.isEmpty else { return image }
        return AnnotationRenderer.render(sourceImage: image, objects: objects, annotationSize: annotationSize)
    }

    /// Flatten and encode the quick-copy PNG; called from a detached task so
    /// the main thread never waits for a large image.
    nonisolated static func quickCopyPNGData(
        _ image: CGImage, objects: [any AnnotationObject], scale: CGFloat = 1, annotationSize: CGSize? = nil
    ) -> Data? {
        guard let flattened = flatten(image, objects, annotationSize: annotationSize) else { return nil }
        return ScreenshotService.pngData(from: flattened, scale: scale)
    }

    private func startScrolling(selection: ScreenshotSelection, initialFrame: CGImage?) {
        let hud = ScrollCaptureHUDController()
        self.hud = hud
        hud.start(selection: selection, initialFrame: initialFrame) {
            [weak self] image, failure, cancelled, reachedLimit in
            guard let self else { return }
            let joins = self.hud?.unverifiedJoins ?? []
            self.hud = nil
            guard !cancelled else { return }
            guard let image else {
                self.presentAlert(
                    title: "长截图失败",
                    message: failure?.message
                        ?? "未能拼接出有效长图，请确认截取区域内的页面可以滚动后重试。"
                )
                return
            }
            self.showEditor(
                image: image, selection: selection, scale: selection.outputScale(for: image), unverifiedJoins: joins)
            let warning =
                joins.first.map { first in
                    let positions = joins.count > 1 ? "\(first) px 等 \(joins.count) 处" : "\(first) px 处"
                    return "距顶部 \(positions) 未能确认重叠范围。请在标注窗口点击“检查接缝”，查看是否重复或遗漏。"
                } ?? ""
            if let failure {
                self.presentAlert(title: "长截图未完整", message: failure.message + warning)
            } else if reachedLimit {
                self.presentAlert(
                    title: "长图已达上限",
                    message: "已达到高度或像素上限，后续滚动内容未被截取，结果可能不完整。" + warning
                )
            } else if !joins.isEmpty {
                self.presentAlert(title: "请检查长图接缝", message: warning)
            }
        }
    }

    private func showEditor(
        image: CGImage, selection: ScreenshotSelection, scale: CGFloat? = nil, unverifiedJoins: [Int] = []
    ) {
        let screen = NSScreen.screens.first { $0.displayID == selection.displayID }
        let editor = AnnotationEditorController(
            image: image,
            style: settings.annotationStyle,
            scale: scale ?? selection.scale,
            screen: screen,
            unverifiedJoins: unverifiedJoins,
            onStyleChange: { [weak self] style in
                self?.settings.updateAnnotationStyle(style)
            }
        )
        self.editor = editor
        editor.privacyMode = settings.screenshotTextMode
        editor.onClose = { [weak self] in self?.editor = nil }
        editor.show()
    }

    private func ensurePermission() -> Bool {
        // Resolve the test grant first so even a simulated denial never consults TCC.
        let granted =
            UITestMode.screenRecordingAccessOverride()
            ?? ScreenshotPermission.ensure(
                hasAccess: { ScreenshotService.hasScreenRecordingPermission() },
                requestAccess: { ScreenshotService.requestScreenRecordingPermission() }
            )
        if !granted {
            onPermissionDenied?()
        }
        return granted
    }

    private func presentCaptureError(_ error: Error) {
        let message: String
        switch error {
        case ScreenCaptureError.permissionDenied:
            message = "未获得“屏幕录制”权限。请在系统设置 → 隐私与安全性 → 屏幕录制中允许 \(AppInfo.displayName)，然后重新启动应用。"
        default:
            message = error.localizedDescription
        }
        presentAlert(title: "截图失败", message: message)
    }

    private func presentAlert(title: String, message: String) {
        let alert = AppAlert.make(message: title, informative: message, buttons: ["好"])
        if UITestMode.isActive(),
            ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_SCROLL_CAPTURE"] != nil
                || ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_OCR"] != nil
                || ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_MISSING_FREEZE"] != nil
        {
            // Keep the synthetic failure dialog clear of centered system notifications.
            RunLoop.main.perform(inModes: [.modalPanel]) { [weak window = alert.window] in
                MainActor.assumeIsolated {
                    guard let window, let screen = window.screen else { return }
                    window.setFrameTopLeftPoint(
                        CGPoint(x: screen.visibleFrame.minX + 24, y: screen.visibleFrame.maxY - 24))
                }
            }
        }
        ModalAlertPresenter.present(alert)
    }
}

@MainActor
enum ScreenshotFocus {
    static func shouldRestore(previous: pid_t?, terminated: Bool, frontmost: pid_t?, own: pid_t) -> Bool {
        guard let previous, previous > 0, !terminated, previous != own else { return false }
        return frontmost == own
    }

    static func restore(
        _ previous: NSRunningApplication?, frontmost: () -> NSRunningApplication?,
        activate: (NSRunningApplication?) -> Void
    ) {
        guard let previous,
            shouldRestore(
                previous: previous.processIdentifier, terminated: previous.isTerminated,
                frontmost: frontmost()?.processIdentifier, own: NSRunningApplication.current.processIdentifier)
        else { return }
        activate(previous)
    }
}

/// A modal loop can outlive the user's decision to switch to another app.
@MainActor
enum ModalAlertPresenter {
    static func present(
        _ alert: NSAlert,
        frontmost: () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
        activate: (NSRunningApplication?) -> Void = { $0?.activate() },
        run: (NSAlert) -> NSApplication.ModalResponse = { alert in
            // Default arguments are evaluated outside the main actor; present() runs on it.
            MainActor.assumeIsolated {
                // Bare `NSApp.activate()` does not activate a background
                // accessory app on macOS 14+; the alert would open unfocused.
                NSRunningApplication.current.activate(options: [.activateAllWindows])
                return alert.runModal()
            }
        }
    ) {
        let previousApp = frontmost()
        _ = run(alert)
        ScreenshotFocus.restore(previousApp, frontmost: frontmost, activate: activate)
    }
}

/// Locked one-shot flag shared by the racing capture completion paths.
private final class OneShotFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}
