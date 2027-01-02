import AppKit
import UniformTypeIdentifiers

/// Esc must reach the input method while it is composing; otherwise it cancels
/// the whole annotation instead of closing the candidate window.
@MainActor
enum AnnotationEditorKeyRouting {
    static func shouldCancelTextEditing(
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags,
        hasMarkedText: Bool
    ) -> Bool {
        keyCode == 53 && flags.isEmpty && !hasMarkedText
    }
}

/// Keeps the toolbar's key equivalents out of the way while inline text is
/// being edited: Esc must cancel the edit rather than close the whole editor.
@MainActor
private final class AnnotationEditorWindow: NSWindow {
    weak var canvas: AnnotationCanvasView?

    init(
        canvas: AnnotationCanvasView,
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        self.canvas = canvas
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let canvas, canvas.isEditingText else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let hasMarkedText = (firstResponder as? NSTextView)?.hasMarkedText() ?? false
        // Never let a composing Esc fall through to the toolbar's close button;
        // the input method must see it to dismiss its candidate window.
        if event.keyCode == 53, flags.isEmpty, hasMarkedText { return false }
        if AnnotationEditorKeyRouting.shouldCancelTextEditing(
            keyCode: event.keyCode,
            flags: flags,
            hasMarkedText: hasMarkedText
        ) {
            canvas.cancelTextEditing()
            return true
        }
        if let key = ScreenshotKey.commandKey(event) {
            switch key {
            case "c":
                // Let the field editor / Edit menu copy the selected text.
                return false
            case "s":
                // Saving would commit the edit and close over the user's typing.
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class AnnotationColorWell: NSColorWell {
    private var previousContinuous: Bool?

    override func activate(_ exclusive: Bool) {
        super.activate(exclusive)
        guard isActive, previousContinuous == nil else { return }
        // Let the panel finish each gesture before the well forwards it as one undoable edit.
        previousContinuous = NSColorPanel.shared.isContinuous
        NSColorPanel.shared.isContinuous = false
    }

    override func deactivate() {
        if let previousContinuous {
            NSColorPanel.shared.isContinuous = previousContinuous
            self.previousContinuous = nil
        }
        super.deactivate()
    }
}

/// Hosts the annotation canvas in a normal window with a compact toolbar.
/// Copying renders the annotated image and writes it to the pasteboard.
@MainActor
final class AnnotationEditorController: NSObject, NSWindowDelegate {
    private static let tools: [(tool: AnnotationTool, symbol: String, name: String)] = {
        let order: [AnnotationTool] = [
            .select, .rectangle, .ellipse, .arrow, .line, .freehand, .text, .pixelate,
            .spotlight, .highlighter,
        ]
        return order.map { ($0, $0.symbolName, $0.displayName) }
    }()

    private static let editorStyleMask: NSWindow.StyleMask = [
        .titled, .closable, .miniaturizable, .resizable,
    ]

    let window: NSWindow
    let canvas: AnnotationCanvasView
    var onClose: (() -> Void)?
    /// Persists the user's last color/width for the next capture.
    var onStyleChange: ((StrokeStyle) -> Void)?
    /// Seams for the clipboard failure path; tests replace them to avoid a
    /// modal alert while still asserting the editor stays open.
    var copyAction: ((Data) -> Result<Void, Error>)?
    /// Renders and PNG-encodes a snapshot; runs off the main thread so a large
    /// image (pixelate, 5K canvas) cannot freeze the editor.
    var exportAction: @Sendable (CGImage, [any AnnotationObject]) async -> Data?
    private(set) var exportTask: Task<Void, Never>?
    private var isExporting = false
    private var isWriting = false
    var onCopyFailure: (() -> Void)?
    /// Test seams for the focus hand-back path.
    var frontmostApplication: () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }
    var activateApplication: (NSRunningApplication?) -> Void = { $0?.activate() }
    /// Seams for the activation-policy switch, so tests do not add a Dock icon.
    var activationPolicy: () -> NSApplication.ActivationPolicy = {
        NSApplication.shared.activationPolicy()
    }
    var setActivationPolicy: (NSApplication.ActivationPolicy) -> Bool = {
        NSApplication.shared.setActivationPolicy($0)
    }
    /// Policy to restore on close; nil when the app was already `.regular`.
    private var restoredActivationPolicy: NSApplication.ActivationPolicy?
    /// The app that was frontmost before the editor activated; restored on close.
    var previousApplication: NSRunningApplication?
    private weak var editingToolbar: NSStackView?
    private weak var toolPicker: NSSegmentedControl?
    private weak var privacyButton: NSButton?
    private var privacyReview: NSView?
    var privacyMode: ScreenshotText.Mode = .automatic
    private var undoButton: NSButton?
    private var redoButton: NSButton?
    private(set) var colorWell: NSColorWell?
    private(set) var lineWidthSlider: NSSlider?
    private var propertiesButton: NSButton?
    private(set) var patternPopUp: NSPopUpButton?
    private(set) var arrowHeadPopUp: NSPopUpButton?
    private(set) var textSizeSlider: NSSlider?
    private(set) var cornerRadiusSlider: NSSlider?
    private(set) var pixelateBlockSlider: NSSlider?
    private(set) var spotlightDimSlider: NSSlider?
    private(set) var spotlightRadiusSlider: NSSlider?
    private var seamPopover: NSPopover?
    private var reviewIndex = 0
    private lazy var propertiesPopover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        let controller = NSViewController()
        controller.view = makePropertiesView()
        popover.contentViewController = controller
        return popover
    }()

    init(
        image: CGImage,
        style: StrokeStyle = StrokeStyle(),
        scale: CGFloat? = nil,
        screen: NSScreen? = nil,
        unverifiedJoins: [Int] = [],
        onStyleChange: ((StrokeStyle) -> Void)? = nil
    ) {
        canvas = AnnotationCanvasView(sourceImage: image, style: style)
        canvas.unverifiedJoins = unverifiedJoins.filter { $0 > 0 && $0 < image.height }
        self.onStyleChange = onStyleChange

        let effectiveScale =
            scale ?? screen?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor ?? 2
        exportAction = { image, objects in
            guard
                let rendered = AnnotationRenderer.render(
                    sourceImage: image, objects: objects, expandsCanvas: true)
            else { return nil }
            return ScreenshotService.pngData(from: rendered, scale: effectiveScale)
        }
        let contentSize = Self.editorContentSize(
            imageWidth: image.width, imageHeight: image.height, scale: effectiveScale)
        window = AnnotationEditorWindow(
            canvas: canvas,
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: Self.editorStyleMask,
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "\(AppInfo.displayName) · 截图标注"
        window.isReleasedWhenClosed = false
        if let visible = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
            // A full-screen capture can exceed the current display; never let
            // the window open larger than the screen or partly offscreen.
            window.minSize = Self.editorMinSize(visibleFrame: visible)
            let titleBarHeight = NSWindow.frameRect(
                forContentRect: .zero, styleMask: Self.editorStyleMask
            ).height
            window.setFrame(
                Self.initialEditorFrame(
                    contentSize: contentSize,
                    visibleFrame: visible,
                    titleBarHeight: titleBarHeight),
                display: false)
        } else {
            window.minSize = NSSize(width: 800, height: 400)
            window.center()
        }
        window.delegate = self

        canvas.onCopy = { [weak self] in self?.copyToPasteboard() }
        canvas.onSave = { [weak self] in self?.save() }
        canvas.onDocumentChanged = { [weak self] in
            self?.refreshUndoButtons()
            self?.refreshStyleControls()
        }

        let container = NSView()
        let toolbar = makeToolbar()
        container.addSubview(toolbar)
        container.addSubview(canvas)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        canvas.translatesAutoresizingMaskIntoConstraints = false
        var top = toolbar.bottomAnchor
        if let first = canvas.unverifiedJoins.first {
            let review = textButton(reviewTitle(for: first), action: #selector(reviewSeam))
            review.setAccessibilityIdentifier("reviewScrollSeam")
            review.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
            review.imagePosition = .imageLeading
            review.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(review)
            NSLayoutConstraint.activate([
                review.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                review.topAnchor.constraint(equalTo: top, constant: 2),
            ])
            top = review.bottomAnchor
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: container.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44),
            canvas.topAnchor.constraint(equalTo: top),
            canvas.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        window.contentView = container
        // Build the popover up front so its controls exist from the first refresh.
        _ = propertiesPopover
    }

    /// The image is captured in pixels, so its on-screen size depends on the
    /// display it came from rather than the current main screen.
    static func editorContentSize(imageWidth: Int, imageHeight: Int, scale: CGFloat) -> NSSize {
        let scale = scale > 0 ? scale : 2
        let pointSize = NSSize(
            width: CGFloat(imageWidth) / scale,
            height: CGFloat(imageHeight) / scale
        )
        return NSSize(
            width: min(max(pointSize.width, 800), 1280),
            height: min(max(pointSize.height + 44, 400), 900)
        )
    }

    /// Sizes the window to the visible area and centers it there, so a large
    /// capture on a small display cannot open partly offscreen.
    static func initialEditorFrame(
        contentSize: NSSize,
        visibleFrame: NSRect,
        titleBarHeight: CGFloat
    ) -> NSRect {
        let width = min(contentSize.width, visibleFrame.width)
        let height = min(contentSize.height + titleBarHeight, visibleFrame.height)
        let originX = visibleFrame.midX - width / 2
        let originY = visibleFrame.midY - height / 2
        return NSRect(
            x: min(max(originX, visibleFrame.minX), visibleFrame.maxX - width),
            y: min(max(originY, visibleFrame.minY), visibleFrame.maxY - height),
            width: width,
            height: height
        )
    }

    /// The minimum window size must also fit the display; 800 × 400 would
    /// otherwise force a window wider than a small screen.
    static func editorMinSize(visibleFrame: NSRect) -> NSSize {
        NSSize(width: min(800, visibleFrame.width), height: min(400, visibleFrame.height))
    }

    func show() {
        previousApplication = frontmostApplication()
        enterEditorActivationPolicy()
        // `NSApp.activate()` no longer activates a background accessory app on
        // macOS 14+: the window stays non-key, so its toolbar ignores the first
        // click and Esc cannot close it. Bare activation is not enough here;
        // `activateAllWindows` also raises other app windows, which is the
        // price of a usable editor and only happens after a capture.
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        window.makeKeyAndOrderFront(nil)
        window.makeKey()
        window.makeFirstResponder(canvas)
    }

    func close() {
        // `NSWindow.close()` skips `windowShouldClose`, so repeat the guard
        // here; otherwise programmatic closes still drop the pending work.
        guard !isExporting, !isWriting else { return }
        window.close()
    }

    /// A menu-bar `.accessory` app has no Dock or ⌘Tab entry, so an editor
    /// hidden behind another app was hard to find; be `.regular` while open.
    func enterEditorActivationPolicy() {
        let policy = activationPolicy()
        guard policy != .regular else { return }
        restoredActivationPolicy = policy
        _ = setActivationPolicy(.regular)
    }

    func restoreEditorActivationPolicy() {
        guard let policy = restoredActivationPolicy else { return }
        restoredActivationPolicy = nil
        _ = setActivationPolicy(policy)
    }

    func copyToPasteboard() {
        let copy = copyAction ?? ScreenshotService.preparePNGCopy()
        guard
            startExport({ [weak self] data in
                guard let self else { return }
                guard let data else {
                    self.presentRenderError()
                    return
                }
                switch copy(data) {
                case .success:
                    self.close()
                case .failure(let error):
                    if let onCopyFailure = self.onCopyFailure {
                        onCopyFailure()
                    } else {
                        self.presentCopyError(error)
                    }
                }
            })
        else { return }
    }

    func save() {
        guard
            startExport({ [weak self] data in
                guard let self else { return }
                guard let data else {
                    self.presentRenderError()
                    return
                }
                let panel = NSSavePanel()
                panel.allowedContentTypes = [.png]
                panel.nameFieldStringValue = "\(AppInfo.displayName)-截图-\(Self.timestamp()).png"
                if let directory = UITestMode.savePanelDirectory() {
                    panel.directoryURL = directory
                }
                panel.beginSheetModal(for: self.window) { [weak self] response in
                    guard let self, response == .OK, let url = panel.url else { return }
                    self.writePNG(data, to: url)
                }
            })
        else { return }
    }

    private func setEditingLocked(_ locked: Bool) {
        canvas.isLocked = locked
        for case let control as NSControl in editingToolbar?.arrangedSubviews ?? [] {
            control.isEnabled = !locked
        }
        if locked {
            colorWell?.deactivate()
            if propertiesPopover.isShown { propertiesPopover.performClose(nil) }
        } else {
            refreshUndoButtons()
            refreshStyleControls()
        }
    }

    /// Writes the encoded PNG off the main thread; the editor refuses to close
    /// until the write finishes so the result cannot be lost with the window.
    @discardableResult
    func writePNG(_ data: Data, to url: URL) -> Task<Void, Never> {
        // A 6K PNG write can take long enough to hitch the editor; keep the
        // canvas frozen until it finishes.
        setEditingLocked(true)
        isWriting = true
        let task = Task { @MainActor [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try data.write(to: url, options: .atomic)
                }.value
                self?.isWriting = false
                self?.setEditingLocked(false)
                self?.close()
            } catch {
                self?.isWriting = false
                self?.setEditingLocked(false)
                self?.presentSaveError(error)
            }
        }
        return task
    }

    /// Freezes the document, renders and PNG-encodes off the main thread, then
    /// calls back on the main thread. Returns false when an export is in flight.
    @discardableResult
    private func startExport(_ completion: @escaping (Data?) -> Void) -> Bool {
        guard !isExporting, !isWriting, privacyReview == nil, !canvas.isInteractionInProgress else { return false }
        canvas.commitTextEditing()
        isExporting = true
        // The snapshot is frozen now; block edits (and toolbar clicks) so the
        // user cannot change the document while it is being encoded.
        setEditingLocked(true)
        window.ignoresMouseEvents = true
        let source = canvas.sourceImage
        let objects = canvas.document.objects.map { $0.copy() }
        let action = exportAction
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            let data = await action(source, objects)
            await MainActor.run { [weak self] in
                self?.isExporting = false
                self?.setEditingLocked(false)
                self?.window.ignoresMouseEvents = false
                completion(data)
            }
        }
        return true
    }

    private enum CloseDecision {
        case immediate(Bool)
        case confirm(NSAlert)
    }

    private var closeDecision: CloseDecision {
        guard !isExporting, !isWriting, !canvas.isInteractionInProgress, window.attachedSheet == nil else {
            return .immediate(false)
        }
        let draft = canvas.textEditorField?.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !canvas.document.objects.isEmpty || draft?.isEmpty == false else { return .immediate(true) }
        guard window.isVisible else { return .immediate(false) }
        return .confirm(
            AppAlert.make(
                message: "放弃截图标注？",
                informative: "关闭后，尚未保存或复制的标注将丢失。",
                buttons: ["放弃修改", "继续编辑"], destructive: true))
    }

    private func confirmedDiscard(_ response: NSApplication.ModalResponse) -> Bool {
        if response == .alertFirstButtonReturn { return true }
        window.makeFirstResponder((canvas.textEditorField as NSView?) ?? canvas)
        return false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        switch closeDecision {
        case .immediate(let allowed): return allowed
        case .confirm(let alert):
            alert.beginSheetModal(for: sender) { [weak self] response in
                guard let self, self.confirmedDiscard(response) else { return }
                self.close()
            }
            return false
        }
    }

    func allowsTermination() async -> Bool {
        switch closeDecision {
        case .immediate(let allowed): return allowed
        case .confirm(let alert):
            return confirmedDiscard(await alert.beginSheetModal(for: window))
        }
    }

    func windowWillClose(_ notification: Notification) {
        privacyReview?.removeFromSuperview()
        privacyReview = nil
        seamPopover?.close()
        seamPopover = nil
        colorWell?.deactivate()
        window.contentView = nil
        restoreEditorActivationPolicy()
        // `onClose` releases the owner's reference to this editor (and may
        // release the editor itself), so copy out what is needed and make the
        // callback the last thing that touches self.
        let application = previousApplication
        previousApplication = nil
        let activate = activateApplication
        let frontmost = frontmostApplication
        onClose?()
        ScreenshotFocus.restore(application, frontmost: frontmost, activate: activate)
    }

    // MARK: - Toolbar

    private func makeToolbar() -> NSView {
        let toolbar = NSStackView()
        editingToolbar = toolbar
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 6
        toolbar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        let images = Self.tools.map { tool in
            NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.name)
                ?? NSImage(size: NSSize(width: 16, height: 16))
        }
        let tools = NSSegmentedControl(
            images: images,
            trackingMode: .selectOne,
            target: self,
            action: #selector(toolChanged(_:))
        )
        tools.segmentStyle = .texturedRounded
        tools.selectedSegment = 0
        tools.setAccessibilityLabel("标注工具")
        tools.setAccessibilityIdentifier("annotationToolPicker")
        for (index, tool) in Self.tools.enumerated() {
            tools.setToolTip(tool.name, forSegment: index)
            tools.setWidth(26, forSegment: index)
        }
        toolbar.addArrangedSubview(tools)
        toolPicker = tools
        let privacy = iconButton(
            AnnotationTool.redact.symbolName, name: AnnotationTool.redact.displayName, action: #selector(showPrivacy))
        privacy.setAccessibilityIdentifier("redact")
        toolbar.addArrangedSubview(privacy)
        privacyButton = privacy

        toolbar.addArrangedSubview(PaletteSeparatorView(height: 20))

        let colorWell = AnnotationColorWell()
        colorWell.color = NSColor(cgColor: canvas.currentStyle.color.cgColor) ?? .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        // A noncontinuous well can swallow the panel's final action on macOS.
        colorWell.isContinuous = true
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 36).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 24).isActive = true
        colorWell.toolTip = "标注颜色"
        colorWell.setAccessibilityLabel("标注颜色")
        colorWell.setAccessibilityIdentifier("annotationColorWell")
        toolbar.addArrangedSubview(colorWell)
        self.colorWell = colorWell

        let lineWidth = NSSlider(
            value: canvas.currentStyle.lineWidth,
            minValue: 1,
            maxValue: 12,
            target: self,
            action: #selector(lineWidthChanged(_:))
        )
        lineWidth.isContinuous = false
        lineWidth.translatesAutoresizingMaskIntoConstraints = false
        lineWidth.widthAnchor.constraint(equalToConstant: 90).isActive = true
        lineWidth.toolTip = "线宽"
        lineWidth.setAccessibilityLabel("线宽")
        lineWidth.setAccessibilityIdentifier("annotationLineWidth")
        toolbar.addArrangedSubview(lineWidth)
        lineWidthSlider = lineWidth

        let properties = iconButton(
            "slider.horizontal.3", name: "标注属性", action: #selector(propertiesTapped(_:)))
        properties.setAccessibilityIdentifier("annotationProperties")
        propertiesButton = properties
        toolbar.addArrangedSubview(properties)

        toolbar.addArrangedSubview(PaletteSeparatorView(height: 20))

        let undo = iconButton(
            "arrow.uturn.backward", name: "撤销", action: #selector(undoTapped))
        undo.isEnabled = false
        undoButton = undo
        toolbar.addArrangedSubview(undo)
        let redo = iconButton(
            "arrow.uturn.forward", name: "重做", action: #selector(redoTapped))
        redo.isEnabled = false
        redoButton = redo
        toolbar.addArrangedSubview(redo)

        toolbar.addArrangedSubview(NSView())

        toolbar.addArrangedSubview(
            textButton("复制", action: #selector(copyTapped), keyEquivalent: "c")
        )
        toolbar.addArrangedSubview(
            textButton("保存", action: #selector(saveTapped), keyEquivalent: "s")
        )
        toolbar.addArrangedSubview(
            textButton("关闭", action: #selector(closeTapped), keyEquivalent: "\u{1b}")
        )
        return toolbar
    }

    /// Controls that only apply to some object types live in a popover so the
    /// toolbar stays within the minimum window width.
    private func makePropertiesView() -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        stack.widthAnchor.constraint(equalToConstant: 240).isActive = true

        let title = NSTextField(labelWithString: "标注属性")
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        stack.addArrangedSubview(title)
        let hint = NSTextField(labelWithString: "选择工具或标注后，可调整对应属性。")
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor
        stack.setCustomSpacing(3, after: title)
        stack.addArrangedSubview(hint)

        let pattern = NSPopUpButton()
        pattern.addItems(withTitles: ["实线", "虚线", "点线"])
        pattern.target = self
        pattern.action = #selector(patternChanged(_:))
        pattern.setAccessibilityIdentifier("annotationPattern")
        patternPopUp = pattern
        stack.addArrangedSubview(row("线型", pattern))

        let arrowHead = NSPopUpButton()
        arrowHead.addItems(withTitles: ["标准", "实心", "双向", "锥形"])
        arrowHead.target = self
        arrowHead.action = #selector(arrowHeadChanged(_:))
        arrowHead.setAccessibilityIdentifier("annotationArrowHead")
        arrowHeadPopUp = arrowHead
        stack.addArrangedSubview(row("箭头", arrowHead))

        let textSize = makeSlider(
            28, 12, 72, action: #selector(textSizeChanged(_:)), identifier: "annotationTextSize")
        textSizeSlider = textSize
        stack.addArrangedSubview(row("字号", textSize))

        let corner = makeSlider(
            0, 0, 40, action: #selector(cornerRadiusChanged(_:)), identifier: "annotationCorner")
        cornerRadiusSlider = corner
        stack.addArrangedSubview(row("圆角", corner))

        let block = makeSlider(
            12, 4, 40, action: #selector(pixelateBlockChanged(_:)), identifier: "annotationBlock")
        pixelateBlockSlider = block
        stack.addArrangedSubview(row("马赛克", block))

        let dim = makeSlider(
            0.55, 0.2, 0.9, action: #selector(spotlightDimChanged(_:)), identifier: "annotationDim")
        spotlightDimSlider = dim
        stack.addArrangedSubview(row("聚光强度", dim))

        let radius = makeSlider(
            8, 0, 30, action: #selector(spotlightRadiusChanged(_:)), identifier: "annotationRadius")
        spotlightRadiusSlider = radius
        stack.addArrangedSubview(row("聚光圆角", radius))

        return stack
    }

    private func row(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 56).isActive = true
        control.setAccessibilityLabel(title)
        control.translatesAutoresizingMaskIntoConstraints = false
        control.widthAnchor.constraint(equalToConstant: 136).isActive = true
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func makeSlider(
        _ value: Double, _ minValue: Double, _ maxValue: Double, action: Selector,
        identifier: String
    ) -> NSSlider {
        let slider = NSSlider(
            value: value, minValue: minValue, maxValue: maxValue, target: self, action: action)
        // One undo step per gesture, consistent with the toolbar controls.
        slider.isContinuous = false
        slider.setAccessibilityIdentifier(identifier)
        return slider
    }

    private func iconButton(_ symbol: String, name: String, action: Selector) -> NSButton {
        let image =
            NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            ?? NSImage(size: NSSize(width: 16, height: 16))
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .rounded
        button.toolTip = name
        button.setAccessibilityLabel(name)
        return button
    }

    private func textButton(
        _ title: String,
        action: Selector,
        keyEquivalent: String = ""
    ) -> NSButton {
        let button = NSButton(title: title, target: self, action: action)
        button.bezelStyle = .rounded
        button.keyEquivalent = keyEquivalent
        if !keyEquivalent.isEmpty {
            // NSButton defaults to no modifier, so bare c/s would steal typing.
            button.keyEquivalentModifierMask = keyEquivalent == "\u{1b}" ? [] : [.command]
        }
        return button
    }

    @objc private func toolChanged(_ sender: NSSegmentedControl) {
        guard !canvas.isLocked else { return }
        let index = sender.selectedSegment
        guard Self.tools.indices.contains(index) else { return }
        canvas.tool = Self.tools[index].tool
        refreshStyleControls()
    }

    @objc private func showPrivacy() {
        guard !canvas.isLocked, !canvas.isInteractionInProgress, privacyReview == nil,
            let content = window.contentView
        else { return }
        canvas.commitTextEditing()
        if canvas.tool == .redact {
            canvas.tool = .select
            toolPicker?.selectedSegment = 0
            refreshStyleControls()
            return
        }
        seamPopover?.close()
        setEditingLocked(true)
        let review = PrivacyReview(
            source: .ready(canvas.sourceImage), size: canvas.imageSize,
            objects: canvas.document.objects, mode: privacyMode, preset: canvas.drawingStyle.color
        ) { [weak self] decision in self?.finishPrivacy(decision) }
        privacyReview = review.install(in: content)
    }

    func finishPrivacy(_ decision: PrivacyReview.Decision) {
        guard let review = privacyReview else { return }
        privacyReview = nil
        review.removeFromSuperview()
        switch decision {
        case .cancel: break
        case .manual(let color):
            canvas.redactionColor = color
            canvas.tool = .redact
            toolPicker?.selectedSegment = -1
        case .apply(let masks):
            canvas.document.addObjects(masks)
            canvas.document.clearSelection()
            canvas.needsDisplay = true
        }
        setEditingLocked(false)
        window.makeFirstResponder(canvas)
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        applyColor(AnnotationColor(nsColor: sender.color))
    }

    @objc private func lineWidthChanged(_ sender: NSSlider) {
        applyLineWidth(CGFloat(sender.doubleValue))
    }

    private func reviewTitle(for row: Int) -> String {
        let total = canvas.unverifiedJoins.count
        let counter = total > 1 ? "（\(reviewIndex + 1)/\(total)）" : ""
        return "检查接缝\(counter) · \(row) px"
    }

    @objc private func reviewSeam(_ sender: NSButton) {
        let joins = canvas.unverifiedJoins
        guard !canvas.isLocked, joins.indices.contains(reviewIndex),
            let detail = seamDetail(at: joins[reviewIndex])
        else { return }
        let controller = NSViewController()
        controller.view = detail
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        seamPopover = popover
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
        reviewIndex = (reviewIndex + 1) % joins.count
        sender.title = reviewTitle(for: joins[reviewIndex])
    }

    @objc private func dismissSeam() {
        seamPopover?.performClose(nil)
    }

    func seamDetail(at row: Int) -> NSView? {
        let image = canvas.sourceImage
        guard row > 0, row < image.height else { return nil }
        let radius = min(120, row, image.height - row)
        guard
            let crop = image.cropping(
                to: CGRect(x: 0, y: row - radius, width: image.width, height: radius * 2))
        else { return nil }
        // The detail omits ordinary annotations but never bypasses a privacy cover.
        let covers = canvas.document.objects.compactMap { object -> (any AnnotationObject)? in
            guard let mask = object as? PixelateObject else { return nil }
            let copy = mask.copy()
            copy.move(by: CGSize(width: 0, height: CGFloat(radius - row)))
            return copy
        }
        guard let strip = ScreenshotCoordinator.flatten(crop, covers) else { return nil }
        let size = NSSize(width: strip.width, height: strip.height)
        let view = NSImageView(frame: NSRect(origin: .zero, size: size))
        view.image = NSImage(cgImage: strip, size: size)
        view.imageScaling = .scaleNone
        view.setAccessibilityLabel(covers.isEmpty ? "接缝上下的原图" : "已遮挡的接缝细节")
        let scroll = NSScrollView()
        scroll.hasHorizontalScroller = strip.width > 420
        scroll.autohidesScrollers = true
        scroll.documentView = view
        scroll.widthAnchor.constraint(equalToConstant: min(420, size.width)).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: size.height).isActive = true
        let preview = NSStackView(views: [
            NSTextField(labelWithString: "▸"), scroll, NSTextField(labelWithString: "◂"),
        ])
        preview.alignment = .centerY
        let title = NSTextField(labelWithString: "接缝位置 · \(row) px")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let hint = NSTextField(labelWithString: strip.width > 420 ? "两侧箭头指向接缝，可左右滚动查看原图" : "两侧箭头指向原图接缝")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        let content = NSStackView(views: [
            title, hint, preview, textButton("返回长图", action: #selector(dismissSeam)),
        ])
        content.orientation = .vertical
        content.alignment = .centerX
        content.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        content.setFrameSize(content.fittingSize)
        content.layoutSubtreeIfNeeded()
        return content
    }

    @objc private func propertiesTapped(_ sender: NSButton) {
        guard !canvas.isLocked else { return }
        refreshStyleControls()
        propertiesPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    @objc private func patternChanged(_ sender: NSPopUpButton) {
        guard patternIsApplicable, StrokePattern.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        applyPattern(StrokePattern.allCases[sender.indexOfSelectedItem])
    }

    @objc private func arrowHeadChanged(_ sender: NSPopUpButton) {
        guard ArrowHeadStyle.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        applyArrowHead(ArrowHeadStyle.allCases[sender.indexOfSelectedItem])
    }

    @objc private func textSizeChanged(_ sender: NSSlider) {
        applyTextSize(CGFloat(sender.doubleValue))
    }

    @objc private func cornerRadiusChanged(_ sender: NSSlider) {
        applyCornerRadius(CGFloat(sender.doubleValue))
    }

    @objc private func pixelateBlockChanged(_ sender: NSSlider) {
        applyPixelateBlock(CGFloat(sender.doubleValue))
    }

    @objc private func spotlightDimChanged(_ sender: NSSlider) {
        applySpotlightDim(CGFloat(sender.doubleValue))
    }

    @objc private func spotlightRadiusChanged(_ sender: NSSlider) {
        applySpotlightCornerRadius(CGFloat(sender.doubleValue))
    }

    /// Shared tail of the stroke style edits: update the defaults for new
    /// objects, the selected annotation, and the toolbar observers at once.
    private func applyStrokeStyle(_ mutate: (inout StrokeStyle) -> Void) {
        guard !canvas.isLocked else { return }
        mutate(&canvas.drawingStyle)
        if canvas.styleSelection != nil { canvas.document.updateSelectedStyle(mutate) }
        onStyleChange?(canvas.drawingStyle)
        canvas.needsDisplay = true
        refreshUndoButtons()
    }

    /// Shared tail of the type-specific numeric edits. An unchanged value
    /// skips the update so it does not consume an undo step.
    private func applySelectedObjectValue<T: AnnotationObject>(
        _ type: T.Type, _ keyPath: ReferenceWritableKeyPath<T, CGFloat>, to value: CGFloat
    ) {
        guard
            !canvas.isLocked,
            let object = canvas.styleSelection as? T,
            object[keyPath: keyPath] != value
        else { return }
        canvas.document.updateSelectedObject { ($0 as? T)?[keyPath: keyPath] = value }
        canvas.needsDisplay = true
        refreshUndoButtons()
    }

    /// Internal so tests can exercise the toolbar without a color panel.
    func applyColor(_ color: AnnotationColor) {
        guard colorIsApplicable else { return }
        applyStrokeStyle { $0.color = color }
    }

    func applyLineWidth(_ width: CGFloat) {
        guard lineWidthIsApplicable else { return }
        applyStrokeStyle { $0.lineWidth = width }
    }

    func applyPattern(_ pattern: StrokePattern) {
        guard patternIsApplicable || (canvas.tool == .select && canvas.styleSelection == nil) else { return }
        applyStrokeStyle { $0.pattern = pattern }
    }

    func applyArrowHead(_ style: ArrowHeadStyle) {
        guard !canvas.isLocked else { return }
        applyStrokeStyle { $0.arrowHead = style }
        patternPopUp?.isEnabled = patternIsApplicable
    }

    /// `size` is in screen points; new text and the selected label both use it.
    func applyTextSize(_ size: CGFloat) {
        guard !canvas.isLocked else { return }
        canvas.textPointSize = size
        if canvas.styleSelection != nil { canvas.document.updateSelectedTextSize(size / canvasPointScale) }
        canvas.needsDisplay = true
        refreshUndoButtons()
    }

    func applyCornerRadius(_ radius: CGFloat) {
        applySelectedObjectValue(RectangleObject.self, \.cornerRadius, to: radius)
    }

    func applyPixelateBlock(_ size: CGFloat) {
        guard (canvas.styleSelection as? PixelateObject)?.solidColor == nil else { return }
        applySelectedObjectValue(PixelateObject.self, \.blockSize, to: size)
    }

    func applySpotlightDim(_ value: CGFloat) {
        applySelectedObjectValue(SpotlightObject.self, \.dimOpacity, to: value)
    }

    func applySpotlightCornerRadius(_ radius: CGFloat) {
        applySelectedObjectValue(SpotlightObject.self, \.cornerRadius, to: radius)
    }

    /// Mirrors the selected object's style into the toolbar; with no selection
    /// the controls keep the defaults used for the next object.
    func refreshStyleControls() {
        let selected = canvas.styleSelection
        let mask = selected as? PixelateObject
        privacyButton?.contentTintColor = canvas.tool == .redact ? .controlAccentColor : nil
        privacyButton?.setAccessibilityValue(canvas.tool == .redact ? "已选择" : nil)
        let style = canvas.currentStyle
        if !colorIsApplicable { colorWell?.deactivate() }
        colorWell?.isEnabled = !canvas.isLocked && colorIsApplicable
        lineWidthSlider?.isEnabled = !canvas.isLocked && lineWidthIsApplicable
        colorWell?.color = style.color.nsColor
        lineWidthSlider?.doubleValue = style.lineWidth
        patternPopUp?.selectItem(
            at: StrokePattern.allCases.firstIndex(of: style.pattern) ?? 0)
        arrowHeadPopUp?.selectItem(
            at: ArrowHeadStyle.allCases.firstIndex(of: style.arrowHead) ?? 0)
        textSizeSlider?.doubleValue = Double(
            (selected as? TextObject).map { $0.fontSize * canvasPointScale }
                ?? canvas.textPointSize)
        cornerRadiusSlider?.doubleValue = Double(
            (selected as? RectangleObject)?.cornerRadius ?? 0)
        pixelateBlockSlider?.doubleValue = Double(
            (selected as? PixelateObject)?.blockSize ?? 12)
        spotlightDimSlider?.doubleValue = Double(
            (selected as? SpotlightObject)?.dimOpacity ?? SpotlightObject.defaultDimOpacity)
        spotlightRadiusSlider?.doubleValue = Double(
            (selected as? SpotlightObject)?.cornerRadius ?? SpotlightObject.defaultCornerRadius)

        patternPopUp?.isEnabled = patternIsApplicable
        arrowHeadPopUp?.isEnabled = canvas.tool == .arrow || selected is ArrowObject
        textSizeSlider?.isEnabled = canvas.tool == .text || selected is TextObject
        cornerRadiusSlider?.isEnabled = selected is RectangleObject
        pixelateBlockSlider?.isEnabled = mask != nil && mask?.solidColor == nil
        spotlightDimSlider?.isEnabled = selected is SpotlightObject
        spotlightRadiusSlider?.isEnabled = selected is SpotlightObject
    }

    /// Points per image pixel; 1:1 before the canvas has been laid out.
    private var canvasPointScale: CGFloat {
        let scale = canvas.displayScale
        return scale > 0 ? scale : 1
    }

    private var colorIsApplicable: Bool {
        guard let selected = canvas.styleSelection else { return canvas.tool.usesPresetColor }
        return !(selected is PixelateObject || selected is SpotlightObject)
    }

    private var lineWidthIsApplicable: Bool {
        guard let selected = canvas.styleSelection else { return canvas.tool.usesPresetStroke }
        if selected is RectangleObject || selected is EllipseObject { return !selected.style.filled }
        return selected is ArrowObject || selected is LineObject || selected is FreehandObject
    }

    private var patternIsApplicable: Bool {
        if let selected = canvas.styleSelection {
            return lineWidthIsApplicable && (selected as? ArrowObject)?.style.arrowHead != .tapered
        }
        return canvas.tool != .select && lineWidthIsApplicable
            && (canvas.tool != .arrow || canvas.currentStyle.arrowHead != .tapered)
    }

    @objc private func undoTapped() { canvas.performHistoryAction(.undo) }

    @objc private func redoTapped() { canvas.performHistoryAction(.redo) }

    private func refreshUndoButtons() {
        undoButton?.isEnabled = canvas.document.canUndo
        redoButton?.isEnabled = canvas.document.canRedo
    }

    @objc private func copyTapped() { copyToPasteboard() }
    @objc private func saveTapped() { save() }
    @objc private func closeTapped() {
        // Esc while the properties popover is open should dismiss the popover,
        // not throw away the whole annotated image.
        if propertiesPopover.isShown {
            propertiesPopover.performClose(nil)
            return
        }
        // performClose routes toolbar clicks and Esc through the same delegate as the title bar.
        window.performClose(nil)
    }

    private func presentSaveError(_ error: Error) {
        AppAlert.run(message: "无法保存截图", informative: error.localizedDescription, buttons: ["好"])
    }

    /// Keep clipboard changes distinguishable from encoding and write failures.
    static func copyFailureMessage(for error: Error) -> String {
        error.localizedDescription
    }

    private func presentCopyError(_ error: Error) {
        AppAlert.run(
            message: "复制失败", informative: Self.copyFailureMessage(for: error), buttons: ["好"])
    }

    private func presentRenderError() {
        AppAlert.run(
            message: "无法生成标注图片", informative: "请减少标注数量或重新截图，然后重试。",
            buttons: ["好"])
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}
