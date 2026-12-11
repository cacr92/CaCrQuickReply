import AppKit
import UniformTypeIdentifiers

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
        if event.keyCode == 53, flags.isEmpty {
            canvas.cancelTextEditing()
            return true
        }
        if flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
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

/// Hosts the annotation canvas in a normal window with a compact toolbar.
/// Copying renders the annotated image and writes it to the pasteboard.
@MainActor
final class AnnotationEditorController: NSObject, NSWindowDelegate {
    private static let tools: [(tool: AnnotationTool, symbol: String, name: String)] = [
        (.select, "cursorarrow", "选择"),
        (.rectangle, "rectangle", "矩形"),
        (.ellipse, "circle", "椭圆"),
        (.arrow, "arrow.up.right", "箭头"),
        (.line, "line.diagonal", "直线"),
        (.freehand, "pencil.tip", "画笔"),
        (.text, "textformat", "文字"),
        (.pixelate, "square.grid.3x3.fill", "马赛克"),
        (.spotlight, "flashlight.on.fill", "聚光灯"),
        (.highlighter, "highlighter", "高亮"),
    ]

    let window: NSWindow
    let canvas: AnnotationCanvasView
    var onClose: (() -> Void)?
    /// Seams for the clipboard failure path; tests replace them to avoid a
    /// modal alert while still asserting the editor stays open.
    var copyAction: (CGImage) -> Bool = { (try? ScreenshotService.copyToPasteboard($0)) != nil }
    var onCopyFailure: (() -> Void)?
    /// Test seams for the focus hand-back path.
    var frontmostApplication: () -> NSRunningApplication? = {
        NSWorkspace.shared.frontmostApplication
    }
    var activateApplication: (NSRunningApplication?) -> Void = { $0?.activate() }
    /// The app that was frontmost before the editor activated; restored on close.
    var previousApplication: NSRunningApplication?
    private var undoButton: NSButton?
    private var redoButton: NSButton?
    private(set) var colorWell: NSColorWell?
    private(set) var lineWidthSlider: NSSlider?

    init(image: CGImage) {
        canvas = AnnotationCanvasView(sourceImage: image)

        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let pointSize = NSSize(
            width: CGFloat(image.width) / scale,
            height: CGFloat(image.height) / scale
        )
        let contentSize = NSSize(
            width: min(max(pointSize.width, 800), 1280),
            height: min(max(pointSize.height + 44, 400), 900)
        )
        window = AnnotationEditorWindow(
            canvas: canvas,
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        super.init()

        window.title = "\(AppInfo.displayName) · 截图标注"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 800, height: 400)
        window.center()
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
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: container.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44),
            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        window.contentView = container
    }

    func show() {
        previousApplication = frontmostApplication()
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
        window.close()
    }

    /// Renders the annotated image; internal so tests can verify the export path.
    func render() -> CGImage? {
        AnnotationRenderer.render(
            sourceImage: canvas.sourceImage,
            objects: canvas.document.objects,
            expandsCanvas: true
        )
    }

    func copyToPasteboard() {
        canvas.commitTextEditing()
        guard let rendered = render() else {
            presentRenderError()
            return
        }
        guard copyAction(rendered) else {
            if let onCopyFailure {
                onCopyFailure()
            } else {
                presentCopyError()
            }
            return
        }
        close()
    }

    func save() {
        canvas.commitTextEditing()
        guard let rendered = render() else {
            presentRenderError()
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(AppInfo.displayName)-截图-\(Self.timestamp()).png"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try ScreenshotService.save(rendered, to: url)
                self?.close()
            } catch {
                self?.presentSaveError(error)
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        window.contentView = nil
        onClose?()
        // Closing the editor must hand focus back; otherwise the next ⌘V goes
        // to this windowless menu-bar app instead of the original target.
        activateApplication(previousApplication)
        previousApplication = nil
    }

    // MARK: - Toolbar

    private func makeToolbar() -> NSView {
        let toolbar = NSStackView()
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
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
        tools.setAccessibilityIdentifier("annotationToolPicker")
        for (index, tool) in Self.tools.enumerated() {
            tools.setToolTip(tool.name, forSegment: index)
            tools.setWidth(26, forSegment: index)
        }
        toolbar.addArrangedSubview(tools)

        toolbar.addArrangedSubview(separator())

        let colorWell = NSColorWell()
        colorWell.color = NSColor(cgColor: canvas.currentStyle.color.cgColor) ?? .systemRed
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        // One undo step per gesture; continuous updates would fill the history.
        colorWell.isContinuous = false
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 36).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 24).isActive = true
        colorWell.toolTip = "标注颜色"
        colorWell.setAccessibilityIdentifier("annotationColorWell")
        toolbar.addArrangedSubview(colorWell)
        self.colorWell = colorWell

        let lineWidth = NSSlider(
            value: 3,
            minValue: 1,
            maxValue: 12,
            target: self,
            action: #selector(lineWidthChanged(_:))
        )
        lineWidth.isContinuous = false
        lineWidth.translatesAutoresizingMaskIntoConstraints = false
        lineWidth.widthAnchor.constraint(equalToConstant: 90).isActive = true
        lineWidth.toolTip = "线宽"
        lineWidth.setAccessibilityIdentifier("annotationLineWidth")
        toolbar.addArrangedSubview(lineWidth)
        lineWidthSlider = lineWidth

        toolbar.addArrangedSubview(separator())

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

    private func separator() -> NSView {
        let view = PaletteSeparatorView()
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 1).isActive = true
        view.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return view
    }

    private func iconButton(_ symbol: String, name: String, action: Selector) -> NSButton {
        let image =
            NSImage(systemSymbolName: symbol, accessibilityDescription: name)
            ?? NSImage(size: NSSize(width: 16, height: 16))
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .rounded
        button.toolTip = name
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
        let index = sender.selectedSegment
        guard Self.tools.indices.contains(index) else { return }
        canvas.tool = Self.tools[index].tool
    }

    @objc private func colorChanged(_ sender: NSColorWell) {
        applyColor(AnnotationColor(nsColor: sender.color))
    }

    @objc private func lineWidthChanged(_ sender: NSSlider) {
        applyLineWidth(CGFloat(sender.doubleValue))
    }

    /// Internal so tests can exercise the toolbar without a color panel.
    func applyColor(_ color: AnnotationColor) {
        canvas.currentStyle.color = color
        canvas.document.updateSelectedStyle { $0.color = color }
        canvas.needsDisplay = true
        refreshUndoButtons()
    }

    func applyLineWidth(_ width: CGFloat) {
        canvas.currentStyle.lineWidth = width
        canvas.document.updateSelectedStyle { $0.lineWidth = width }
        canvas.needsDisplay = true
        refreshUndoButtons()
    }

    /// Mirrors the selected object's style into the toolbar; with no selection
    /// the controls keep the style used for the next object.
    func refreshStyleControls() {
        guard let object = canvas.document.selectedObject else { return }
        let style = object.style
        canvas.currentStyle = style
        colorWell?.color = style.color.nsColor
        lineWidthSlider?.doubleValue = style.lineWidth
    }

    @objc private func undoTapped() {
        canvas.document.undo()
        canvas.needsDisplay = true
        refreshUndoButtons()
        refreshStyleControls()
    }

    @objc private func redoTapped() {
        canvas.document.redo()
        canvas.needsDisplay = true
        refreshUndoButtons()
        refreshStyleControls()
    }

    private func refreshUndoButtons() {
        undoButton?.isEnabled = canvas.document.canUndo
        redoButton?.isEnabled = canvas.document.canRedo
    }

    @objc private func copyTapped() { copyToPasteboard() }
    @objc private func saveTapped() { save() }
    @objc private func closeTapped() { close() }

    private func presentSaveError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "保存失败"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func presentCopyError() {
        let alert = NSAlert()
        alert.messageText = "复制失败"
        alert.informativeText = "无法把截图写入剪贴板，请重试或改用保存。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func presentRenderError() {
        let alert = NSAlert()
        alert.messageText = "无法生成图片"
        alert.informativeText = "标注渲染失败，请尝试减少标注数量或重新截图。"
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

/// Resolves its color in `updateLayer` so a theme switch does not leave a
/// frozen CGColor behind.
final class PaletteSeparatorView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = ScreenshotPalette.resolve(for: effectiveAppearance).separator.cgColor
    }
}
