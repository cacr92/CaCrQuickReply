import AppKit
import Combine

/// Floating HUD shown while the user scrolls. The controller keeps stitching
/// frames in the background and hands back the merged image on 完成.
@MainActor
final class ScrollCaptureHUDController {
    private(set) var panel: NSPanel?
    private(set) var regionPanel: NSPanel?
    private var scrollController: ScrollCaptureController?
    /// Third parameter is true when the user cancelled, so the caller can tell
    /// a deliberate cancel from a failed capture; the fourth reports that the
    /// height/pixel cap stopped the capture early. Internal so tests can
    /// exercise cancel/finish without starting ScreenCaptureKit.
    var onComplete: ((CGImage?, ScrollCaptureFailure?, Bool, Bool) -> Void)?
    private var progressLabel: NSTextField?
    private(set) var unverifiedJoins: [Int] = []
    private var reachedLimit = false
    private var finished = false
    private var displayChanged = false
    private var screenObserver: AnyCancellable?
    var screenNotifications = NotificationCenter.default
    var currentLayout: () -> CaptureOverlayController.Layout = { CaptureOverlayController.screenLayout() }

    func displayIsValid(_ selection: ScreenshotSelection, allowTransientEmpty: Bool = false) -> Bool {
        guard !displayChanged else { return false }
        let layout = currentLayout()
        if allowTransientEmpty && layout.isEmpty { return true }
        return layout[selection.displayID]
            == .init(
                frame: selection.screenFrame, scale: selection.scale, rotation: selection.rotation)
    }

    func monitorDisplay(_ selection: ScreenshotSelection) {
        displayChanged = false
        // Remember even a brief disconnect between two otherwise identical frames.
        screenObserver = screenNotifications.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                guard let self, !self.displayIsValid(selection, allowTransientEmpty: true) else { return }
                self.displayChanged = true
            }
    }

    func start(
        selection: ScreenshotSelection,
        initialFrame: CGImage?,
        onComplete: @escaping (CGImage?, ScrollCaptureFailure?, Bool, Bool) -> Void
    ) {
        self.onComplete = onComplete
        finished = false
        reachedLimit = false
        unverifiedJoins = []

        buildPanel(selection: selection)
        // Never makeKey: the target window must keep receiving scroll events.
        regionPanel?.orderFrontRegardless()
        panel?.orderFrontRegardless()
        guard let panel, let hudID = CGWindowID(exactly: panel.windowNumber), hudID != 0,
            let regionPanel, let regionID = CGWindowID(exactly: regionPanel.windowNumber), regionID != 0
        else {
            finish(nil, .failed("未能识别长截图控制窗或选区边框，请重试。"), reachedLimit: false)
            return
        }
        let config = ScrollCaptureConfig(
            captureRect: selection.rect,
            displaySize: selection.screenFrame.size,
            displayID: selection.displayID,
            hudWindowID: hudID,
            regionWindowID: regionID
        )
        let controller = ScrollCaptureController(config: config)
        monitorDisplay(selection)
        controller.displayIsValid = { [weak self] in
            await self?.displayIsValid(selection) ?? false
        }
        // UI tests must never touch ScreenCaptureKit (TCC, real scrolling).
        if let provider = UITestMode.scrollCaptureFrameProvider() {
            controller.captureFrameOverride = provider
            if ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_SCROLL_CAPTURE"] == "seam" {
                controller.verticalOffsetOverride = { _, _, _ in nil }
            }
        }
        scrollController = controller

        controller.start(
            initialFrame: initialFrame,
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
        screenObserver?.cancel()
        // Both panels are owned only by this controller and released with it.
        scrollController?.stop()
    }

    private func finish(
        _ image: CGImage?,
        _ failure: ScrollCaptureFailure?,
        reachedLimit: Bool
    ) {
        guard !finished else { return }
        finished = true
        unverifiedJoins = scrollController?.unverifiedJoins ?? []
        scrollController = nil
        closePanel()
        // Same as `cancel`: the caller drops its reference from this callback.
        let callback = onComplete
        onComplete = nil
        callback?(image, failure, false, reachedLimit)
    }

    func update(_ progress: ScrollCaptureProgress) {
        guard !finished, scrollController?.isFinishing != true else { return }
        #if QUICKREPLY_UI_TEST
            if ProcessInfo.processInfo.environment["QUICKREPLY_UITEST_SCROLL_CAPTURE"] == "displayChanged" {
                currentLayout = { [:] }
            }
        #endif
        doneButton?.isEnabled = true
        if progress.reachedLimit {
            reachedLimit = true
            progressLabel?.stringValue = "长图已达尺寸上限，后续内容未截取"
        } else if progress.alignment == .searching {
            progressLabel?.stringValue = "未能对齐，请稍向上滚动，再放慢速度"
        } else if progress.alignment == .unverified {
            let position = progress.lastUnverifiedJoin.map { "\($0) px 处的" } ?? ""
            progressLabel?.stringValue = "已截取 \(progress.currentHeight) px · 请检查\(position)接缝"
        } else {
            progressLabel?.stringValue =
                "已截取 \(progress.currentHeight) px · \(progress.frameCount) 帧"
        }
    }

    private(set) var doneButton: NSButton?

    func buildPanel(selection: ScreenshotSelection) {
        // The selection is display-local and flipped. Both panels use global AppKit points.
        let screen = selection.screenFrame
        let selected = CGRect(
            x: screen.minX + selection.rect.minX, y: screen.maxY - selection.rect.maxY,
            width: selection.rect.width, height: selection.rect.height)
        let outline = selected.insetBy(dx: -4, dy: -4).intersection(screen)
        let region = NSPanel(
            contentRect: outline, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        region.isReleasedWhenClosed = false
        region.animationBehavior = .none
        region.isOpaque = false
        region.backgroundColor = .clear
        region.hasShadow = false
        region.hidesOnDeactivate = false
        region.ignoresMouseEvents = true
        region.isMovable = false
        region.level = .floating
        region.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        region.setAccessibilityIdentifier("scrollCaptureRegion")
        region.setAccessibilityTitle("长截图选区")
        region.contentView = ScrollCaptureOutlineView(frame: NSRect(origin: .zero, size: outline.size))
        region.setFrame(outline, display: false)
        regionPanel = region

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
        content.spacing = 8
        content.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)

        let title = NSTextField(labelWithString: "在目标窗口中缓慢向下滚动")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        content.addArrangedSubview(title)

        let hint = NSTextField(labelWithString: "只截取框内的内容。点击“完成”后可检查并标注长图。")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        content.addArrangedSubview(hint)

        let progress = NSTextField(labelWithString: "准备中…")
        progress.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        progress.textColor = .labelColor
        progress.setAccessibilityIdentifier("scrollCaptureProgress")
        progressLabel = progress
        let statusIcon = NSImageView()
        statusIcon.image = NSImage(systemSymbolName: "arrow.up.and.down", accessibilityDescription: nil)
        statusIcon.contentTintColor = .controlAccentColor
        statusIcon.setAccessibilityElement(false)
        let status = NSStackView(views: [statusIcon, progress])
        status.alignment = .centerY
        status.spacing = 6
        content.addArrangedSubview(status)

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
        panel.setFrameOrigin(
            Self.controlsOrigin(size: panel.frame.size, around: outline, visible: selection.screenVisibleFrame))
        // Showing happens in `start()`: unit tests build the panel offscreen and
        // must not flash a real window over the user's screen.
        self.panel = panel
    }

    private static func controlsOrigin(size: CGSize, around area: CGRect, visible: CGRect) -> CGPoint {
        let gap: CGFloat = 12
        let candidates = [
            CGPoint(x: area.maxX + gap, y: area.maxY - size.height),
            CGPoint(x: area.minX - gap - size.width, y: area.maxY - size.height),
            CGPoint(x: area.midX - size.width / 2, y: area.minY - gap - size.height),
            CGPoint(x: area.midX - size.width / 2, y: area.maxY + gap),
        ]
        // For near-fullscreen selections keep the controls reachable and cover as little as possible.
        var best = visible.origin
        var leastOverlap = CGFloat.infinity
        for point in candidates {
            let origin = CGPoint(
                x: max(visible.minX, min(point.x, visible.maxX - size.width)),
                y: max(visible.minY, min(point.y, visible.maxY - size.height)))
            let overlap = CGRect(origin: origin, size: size).intersection(area)
            if overlap.isEmpty { return origin }
            if overlap.width * overlap.height < leastOverlap {
                leastOverlap = overlap.width * overlap.height
                best = origin
            }
        }
        return best
    }

    private func closePanel() {
        screenObserver = nil
        regionPanel?.orderOut(nil)
        regionPanel = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    @objc private func doneTapped() {
        if !reachedLimit { progressLabel?.stringValue = "正在生成长图…" }
        doneButton?.isEnabled = false
        scrollController?.finish()
    }

    @objc private func cancelTapped() {
        cancel()
    }
}

/// A contrasting outer and inner rim keeps the capture boundary visible over arbitrary live content.
private final class ScrollCaptureOutlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.65).cgColor)
        context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5), width: 1)
        context.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context.stroke(bounds.insetBy(dx: 2, dy: 2), width: 2)
        context.setStrokeColor(NSColor.white.cgColor)
        context.stroke(bounds.insetBy(dx: 3.5, dy: 3.5), width: 1)
    }
}
