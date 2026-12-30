import AppKit

/// The floating bar shown under the selection (or on it when the screen bottom
/// is too close): quick annotation tools, a one-click copy button, and a way
/// into the full editor. The user can drag the bar away so it never blocks part
/// of the region they are adjusting.
@MainActor
final class CaptureQuickBarView: NSView {
    var onExtractText: (() -> Void)?
    var onCopy: (() -> Void)?
    var onClose: (() -> Void)?
    var onEdit: (() -> Void)?
    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onToolSelected: ((CaptureQuickBarModel.Tool) -> Void)?

    /// True once the user dragged the bar, so selection changes stop moving it.
    private(set) var isUserPositioned = false
    var dragBounds: CGRect?

    private let model: CaptureQuickBarModel
    private var toolButtons: [CaptureQuickBarModel.Tool: NSButton] = [:]
    /// Symbol images are expensive to bake; the bar refreshes on every drag
    /// frame, so icons are cached per tool and appearance.
    private var normalIcons: [CaptureQuickBarModel.Tool: NSImage] = [:]
    private var selectedIcons: [CaptureQuickBarModel.Tool: NSImage] = [:]
    /// Preset swatches instead of NSColorWell: its shared panel sits at the
    /// normal level and would open behind the screen-saver-level overlay.
    private var colorButtons: [AnnotationColor: NSButton] = [:]
    private static let colorCheckmark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .bold))
    private var widthButtons: [CGFloat: NSButton] = [:]
    private var widthIcons: [CGFloat: (normal: NSImage, selected: NSImage)] = [:]
    private var separatorViews: [NSView] = []
    private var dragHandle: CaptureQuickBarDragHandle?
    private var dragStartPoint: CGPoint?
    private var dragOrigin: CGPoint = .zero

    init(model: CaptureQuickBarModel, availableWidth: CGFloat = .infinity) {
        self.model = model
        super.init(frame: .zero)
        build(availableWidth: availableWidth)
        // The hidden bar joins a frame-based overlay before the first selection.
        setFrameSize(fittingSize)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let palette = ScreenshotPalette.resolve(for: effectiveAppearance)
        let outline = NSBezierPath(
            roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), xRadius: 10, yRadius: 10)
        palette.barBackground.setFill()
        outline.fill()
        palette.barBorder.setStroke()
        outline.lineWidth = 1.5
        outline.stroke()
    }

    private func build(availableWidth: CGFloat) {
        setAccessibilityIdentifier("captureQuickBar")

        func row() -> NSStackView {
            let stack = NSStackView()
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 4
            return stack
        }
        let commands = row()
        var presets: [NSView] = []

        let handle = CaptureQuickBarDragHandle()
        handle.bar = self
        handle.setAccessibilityIdentifier("quickBarDragHandle")
        handle.setAccessibilityElement(true)
        handle.setAccessibilityRole(.handle)
        handle.setAccessibilityLabel("拖动工具条")
        handle.toolTip = "拖动工具条"
        handle.translatesAutoresizingMaskIntoConstraints = false
        handle.widthAnchor.constraint(equalToConstant: 14).isActive = true
        handle.heightAnchor.constraint(equalToConstant: 20).isActive = true
        commands.addArrangedSubview(handle)
        dragHandle = handle
        commands.addArrangedSubview(separator())

        for tool in CaptureQuickBarModel.Tool.allCases {
            let button = iconButton(tool)
            commands.addArrangedSubview(button)
            toolButtons[tool] = button
            if tool == .highlighter {
                for color in AnnotationColor.allCases {
                    let swatch = colorButton(color)
                    presets.append(swatch)
                    colorButtons[color] = swatch
                }
                for preset in CaptureQuickBarModel.lineWidthPresets {
                    let button = lineWidthButton(preset)
                    presets.append(button)
                    widthButtons[preset.width] = button
                }
                for preset in presets { commands.addArrangedSubview(preset) }
                commands.addArrangedSubview(separator())
            }
            if tool == .edit {
                commands.addArrangedSubview(separator())
            }
        }

        let sidePadding: CGFloat = 8
        let stack: NSStackView
        // A display change ends selection, so measure once before installing the bar.
        if commands.fittingSize.width + 2 * sidePadding > availableWidth {
            let styles = row()
            for preset in presets {
                commands.removeArrangedSubview(preset)
                preset.removeFromSuperview()
                styles.addArrangedSubview(preset)
            }
            stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 6
            stack.addArrangedSubview(commands)
            stack.addArrangedSubview(styles)
        } else {
            stack = commands
        }
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: sidePadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -sidePadding),
        ])
        applyTheme()
    }

    private func iconButton(_ tool: CaptureQuickBarModel.Tool) -> NSButton {
        let button = NSButton(
            image: iconImage(tool, color: ScreenshotPalette.light.icon),
            target: self,
            action: #selector(tapped(_:))
        )
        button.identifier = NSUserInterfaceItemIdentifier(tool.rawValue)
        button.bezelStyle = .texturedRounded
        button.toolTip = tool.title
        button.setAccessibilityLabel(tool.title)
        return button
    }

    /// Bakes the palette colour into the symbol: AppKit otherwise draws the
    /// template image in the accent colour, which vanishes on the dark bar.
    private func iconImage(_ tool: CaptureQuickBarModel.Tool, color: NSColor) -> NSImage {
        let base =
            NSImage(systemSymbolName: tool.symbolName, accessibilityDescription: tool.title)
            ?? NSImage(size: NSSize(width: 16, height: 16))
        let configuration = NSImage.SymbolConfiguration(paletteColors: [color])
        return base.withSymbolConfiguration(configuration) ?? base
    }

    private func colorButton(_ color: AnnotationColor) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(colorTapped(_:)))
        button.identifier = NSUserInterfaceItemIdentifier("color:\(color.rawValue)")
        // Unbordered so the swatch layer colour is what the user sees.
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = color == .black || color == .purple ? .white : .black
        button.toolTip = color.displayName
        button.setAccessibilityLabel(color.displayName)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true
        button.wantsLayer = true
        button.layer?.backgroundColor = color.nsColor.cgColor
        button.layer?.cornerRadius = 4
        button.layer?.borderWidth = 1.5
        return button
    }

    private func lineWidthButton(_ preset: CaptureQuickBarModel.LineWidthPreset) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(lineWidthTapped(_:)))
        button.identifier = NSUserInterfaceItemIdentifier("lineWidth:\(Int(preset.width))")
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.toolTip = "\(preset.title)（\(Int(preset.width)) px）"
        button.setAccessibilityLabel("线宽：\(preset.title)")
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true
        return button
    }

    /// Draws a stroke at the real preset weight so users pick by sight.
    private func widthIcon(_ width: CGFloat, color: NSColor) -> NSImage {
        let size = NSSize(width: 16, height: 12)
        return NSImage(size: size, flipped: false) { _ in
            color.setFill()
            let thickness = min(max(width, 1), size.height)
            let bar = NSRect(
                x: 0, y: (size.height - thickness) / 2, width: size.width, height: thickness)
            NSBezierPath(roundedRect: bar, xRadius: thickness / 2, yRadius: thickness / 2).fill()
            return true
        }
    }

    private func separator() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 1).isActive = true
        view.heightAnchor.constraint(equalToConstant: 18).isActive = true
        separatorViews.append(view)
        return view
    }

    // MARK: - Appearance

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyTheme()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTheme()
    }

    /// Resolves the explicit palette against the host appearance so the bar
    /// keeps the same contrast in light and dark themes.
    private func applyTheme() {
        let palette = ScreenshotPalette.resolve(for: effectiveAppearance)
        for view in separatorViews {
            view.layer?.backgroundColor = palette.separator.cgColor
        }
        normalIcons.removeAll()
        selectedIcons.removeAll()
        widthIcons.removeAll()
        dragHandle?.color = palette.icon.withAlphaComponent(0.55)
        refresh()
        needsDisplay = true
    }

    /// Re-reads model state into the buttons; the owner calls this after edits.
    func refresh() {
        let palette = ScreenshotPalette.resolve(for: effectiveAppearance)
        for (tool, button) in toolButtons {
            let selected = model.activeTool == tool
            // A momentary push button ignores `state` when drawing, so the
            // active tool is marked by tinting its icon with the accent colour.
            button.image = icon(tool, selected: selected, palette: palette)
            button.state = selected ? .on : .off
            // VoiceOver and UI tests read the selection through this value.
            button.setAccessibilityValue(selected ? "已选择" : nil)
            if tool == .undo {
                button.isEnabled = model.canUndo
            }
            if tool == .redo {
                button.isEnabled = model.canRedo
            }
        }
        for (color, button) in colorButtons {
            button.isEnabled = model.canSelectColor
            // AppKit does not dim the custom swatch layer when it disables the button.
            button.alphaValue = button.isEnabled ? 1 : 0.4
            let selected = button.isEnabled && model.style.color == color
            button.image = selected ? Self.colorCheckmark : nil
            button.layer?.borderColor = palette.swatchBorder.cgColor
            button.setAccessibilityValue(selected ? "已选择" : nil)
        }
        for (width, button) in widthButtons {
            let icons: (normal: NSImage, selected: NSImage)
            if let cached = widthIcons[width] {
                icons = cached
            } else {
                icons = (
                    normal: widthIcon(width, color: palette.icon),
                    selected: widthIcon(width, color: .controlAccentColor)
                )
                widthIcons[width] = icons
            }
            button.isEnabled = model.canSelectLineWidth
            let selected = button.isEnabled && model.style.lineWidth == width
            button.image = selected ? icons.selected : icons.normal
            button.state = selected ? .on : .off
            button.setAccessibilityValue(selected ? "已选择" : nil)
        }
    }

    private func icon(
        _ tool: CaptureQuickBarModel.Tool, selected: Bool, palette: ScreenshotPalette
    ) -> NSImage {
        if selected {
            if let cached = selectedIcons[tool] { return cached }
            let image = iconImage(tool, color: .controlAccentColor)
            selectedIcons[tool] = image
            return image
        }
        if let cached = normalIcons[tool] { return cached }
        let image = iconImage(tool, color: palette.icon)
        normalIcons[tool] = image
        return image
    }

    /// Test seam: how many baked images the bar currently holds.
    var cachedIconCount: Int {
        normalIcons.count + selectedIcons.count + widthIcons.count * 2
    }

    // MARK: - Dragging

    /// The selection owns the bar's position until the user moves it.
    func resetPositioning() {
        isUserPositioned = false
        dragStartPoint = nil
    }

    func beginDrag(at point: CGPoint) {
        dragStartPoint = point
        dragOrigin = frame.origin
    }

    func updateDrag(to point: CGPoint) {
        guard let dragStartPoint, let superview else { return }
        let moved = CaptureQuickBarPlacement.moved(
            frame: CGRect(origin: dragOrigin, size: frame.size),
            by: CGVector(dx: point.x - dragStartPoint.x, dy: point.y - dragStartPoint.y),
            in: dragBounds ?? superview.bounds
        )
        guard moved.origin != frame.origin else { return }
        frame.origin = moved.origin
        isUserPositioned = true
    }

    func endDrag() {
        dragStartPoint = nil
    }

    /// Drag math uses the superview's space: the bar itself moves while
    /// dragging, so local coordinates would subtract the distance already
    /// applied and the bar would lag behind the pointer.
    private func dragPoint(for event: NSEvent) -> CGPoint {
        superview?.convert(event.locationInWindow, from: nil)
            ?? convert(event.locationInWindow, from: nil)
    }

    // Dragging the bar's padding moves it; buttons keep their own clicks.
    override func mouseDown(with event: NSEvent) {
        beginDrag(at: dragPoint(for: event))
    }

    override func mouseDragged(with event: NSEvent) {
        updateDrag(to: dragPoint(for: event))
    }

    override func mouseUp(with event: NSEvent) {
        endDrag()
    }

    @objc private func tapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            let tool = CaptureQuickBarModel.Tool(rawValue: raw)
        else { return }
        switch tool {
        case .extractText:
            onExtractText?()
        case .copy:
            onCopy?()
        case .close:
            onClose?()
        case .edit:
            onEdit?()
        case .undo:
            onUndo?()
        case .redo:
            onRedo?()
        default:
            onToolSelected?(tool)
            refresh()
        }
    }

    @objc private func colorTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            let color = AnnotationColor(rawValue: String(raw.dropFirst("color:".count)))
        else { return }
        model.selectColor(color)
        refresh()
    }

    @objc private func lineWidthTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            let width = Double(raw.dropFirst("lineWidth:".count))
        else { return }
        model.selectLineWidth(CGFloat(width))
        refresh()
    }
}

/// The grip at the leading edge of the bar. It handles the drag itself so the
/// mouse events never reach the capture overlay underneath.
final class CaptureQuickBarDragHandle: NSView {
    weak var bar: CaptureQuickBarView?
    var color: NSColor = .secondaryLabelColor {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        for index in 0..<3 {
            let y = bounds.midY - 6 + CGFloat(index) * 5
            NSBezierPath(
                roundedRect: CGRect(x: bounds.midX - 6, y: y, width: 12, height: 2),
                xRadius: 1,
                yRadius: 1
            ).fill()
        }
    }

    private func barDragPoint(for event: NSEvent) -> CGPoint? {
        guard let bar else { return nil }
        return bar.superview?.convert(event.locationInWindow, from: nil)
            ?? bar.convert(event.locationInWindow, from: nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard let point = barDragPoint(for: event) else { return }
        bar?.beginDrag(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let point = barDragPoint(for: event) else { return }
        bar?.updateDrag(to: point)
    }

    override func mouseUp(with event: NSEvent) {
        bar?.endDrag()
    }
}
