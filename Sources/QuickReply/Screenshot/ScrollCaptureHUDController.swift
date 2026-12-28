import AppKit

/// Floating HUD shown while the user scrolls. The controller keeps stitching
/// frames in the background and hands back the merged image on 完成.
@MainActor
final class ScrollCaptureHUDController {
    private(set) var panel: NSPanel?
    private var scrollController: ScrollCaptureController?
    /// Third parameter is true when the user cancelled, so the caller can tell
    /// a deliberate cancel from a failed capture; the fourth reports that the
    /// height/pixel cap stopped the capture early. Internal so tests can
    /// exercise cancel/finish without starting ScreenCaptureKit.
    var onComplete: ((CGImage?, ScrollCaptureFailure?, Bool, Bool) -> Void)?
    private var progressLabel: NSTextField?
    private(set) var hasUnverifiedJoin = false
    private var reachedLimit = false
    private var finished = false

    func start(
        selection: ScreenshotSelection,
        onComplete: @escaping (CGImage?, ScrollCaptureFailure?, Bool, Bool) -> Void
    ) {
        self.onComplete = onComplete
        finished = false
        reachedLimit = false
        hasUnverifiedJoin = false

        buildPanel(selection: selection)
        // Never makeKey: the target window must keep receiving scroll events.
        panel?.orderFrontRegardless()
        guard let panel, let hudID = CGWindowID(exactly: panel.windowNumber), hudID != 0 else {
            finish(nil, .failed("未能识别长截图控制窗，请重试。"), reachedLimit: false)
            return
        }
        let config = ScrollCaptureConfig(
            captureRect: selection.rect, displayID: selection.displayID, hudWindowID: hudID
        )
        let controller = ScrollCaptureController(config: config)
        // UI tests must never touch ScreenCaptureKit (TCC, real scrolling).
        if let provider = UITestMode.scrollCaptureFrameProvider() {
            controller.captureFrameOverride = provider
            if ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_SCROLL_CAPTURE"] == "seam" {
                controller.verticalOffsetOverride = { _, _, _ in nil }
            }
        }
        scrollController = controller

        controller.start(
            onProgress: { [weak self] progress in
                Task { @MainActor in self?.update(progress) }
            },
            onComplete: { [weak self] image, failure, reachedLimit in
                Task { @MainActor in self?.finish(image, failure, reachedLimit: reachedLimit) }
            }
        )
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        scrollController?.stop()
        scrollController = nil
        closePanel()
        // The completion may release the owner's last reference to this HUD;
        // clear it first and invoke it last.
        let callback = onComplete
        onComplete = nil
        callback?(nil, nil, true, false)
    }

    deinit {
        // Stop the background capture loop; the panel is released with self.
        scrollController?.stop()
    }

    private func finish(
        _ image: CGImage?,
        _ failure: ScrollCaptureFailure?,
        reachedLimit: Bool
    ) {
        guard !finished else { return }
        finished = true
        hasUnverifiedJoin = scrollController?.hasUnverifiedJoin == true
        scrollController = nil
        closePanel()
        // Same as `cancel`: the caller drops its reference from this callback.
        let callback = onComplete
        onComplete = nil
        callback?(image, failure, false, reachedLimit)
    }

    func update(_ progress: ScrollCaptureProgress) {
        guard !finished, scrollController?.isFinishing != true else { return }
        doneButton?.isEnabled = true
        if progress.reachedLimit {
            reachedLimit = true
            progressLabel?.stringValue = "已达到高度/像素上限，结果可能不完整"
        } else if progress.alignment == .searching {
            progressLabel?.stringValue = "暂时无法对齐，请放慢滚动并回到上一段"
        } else if progress.alignment == .unverified {
            progressLabel?.stringValue = "已截取 \(progress.currentHeight) px · 请检查接缝"
        } else {
            progressLabel?.stringValue =
                "已截取 \(progress.currentHeight) px · \(progress.frameCount) 帧"
        }
    }

    private(set) var doneButton: NSButton?

    func buildPanel(selection: ScreenshotSelection) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 148),
            styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "长截图"
        panel.level = .floating
        panel.isFloatingPanel = true
        // The user keeps scrolling in the target app while the HUD is up; a key
        // HUD would take those keystrokes and stop the page from scrolling.
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false

        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 6
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)

        let title = NSTextField(labelWithString: "滚动页面，\(AppInfo.displayName) 会自动拼接长图")
        title.font = .systemFont(ofSize: 13, weight: .medium)
        content.addArrangedSubview(title)

        let hint = NSTextField(labelWithString: "在目标窗口中向下滚动，完成后点击“完成”。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        content.addArrangedSubview(hint)

        let progress = NSTextField(labelWithString: "准备中…")
        progress.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        progress.textColor = .secondaryLabelColor
        progress.setAccessibilityIdentifier("scrollCaptureProgress")
        progressLabel = progress
        content.addArrangedSubview(progress)

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.addArrangedSubview(NSView())
        buttons.addArrangedSubview(
            NSButton(title: "取消", target: self, action: #selector(cancelTapped))
        )
        let done = NSButton(title: "完成", target: self, action: #selector(doneTapped))
        // Finishing before the first frame would return an empty capture.
        done.isEnabled = false
        doneButton = done
        buttons.addArrangedSubview(done)
        buttons.translatesAutoresizingMaskIntoConstraints = false
        buttons.widthAnchor.constraint(equalToConstant: 348).isActive = true
        content.addArrangedSubview(buttons)

        panel.contentView = content
        let visible = selection.screenVisibleFrame
        panel.setFrameOrigin(
            NSPoint(
                x: visible.midX - panel.frame.width / 2,
                y: visible.maxY - panel.frame.height - 24
            )
        )
        // Showing happens in `start()`: unit tests build the panel offscreen and
        // must not flash a real window over the user's screen.
        self.panel = panel
    }

    private func closePanel() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    @objc private func doneTapped() {
        progressLabel?.stringValue =
            reachedLimit ? "已达到高度/像素上限，结果可能不完整" : "正在生成…"
        doneButton?.isEnabled = false
        scrollController?.finish()
    }

    @objc private func cancelTapped() {
        cancel()
    }
}
