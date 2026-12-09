import AppKit

/// The floating bar shown under the selection: quick annotation tools, a
/// one-click copy button, and a way into the full editor.
@MainActor
final class CaptureQuickBarView: NSView {
    var onCopy: (() -> Void)?
    var onClose: (() -> Void)?
    var onEdit: (() -> Void)?
    var onUndo: (() -> Void)?
    var onToolSelected: ((CaptureQuickBarModel.Tool) -> Void)?

    private let model: CaptureQuickBarModel
    private var toolButtons: [CaptureQuickBarModel.Tool: NSButton] = [:]
    /// Preset swatches instead of NSColorWell: its shared panel sits at the
    /// normal level and would open behind the screen-saver-level overlay.
    private var colorButtons: [AnnotationColor: NSButton] = [:]

    init(model: CaptureQuickBarModel) {
        self.model = model
        super.init(frame: .zero)
        build()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    private func build() {
        setAccessibilityIdentifier("captureQuickBar")
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        layer?.cornerRadius = 10
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        for tool in CaptureQuickBarModel.Tool.allCases {
            let button = iconButton(tool)
            stack.addArrangedSubview(button)
            toolButtons[tool] = button
            if tool == .highlighter {
                // Colours apply to every drawing tool, so they follow the tools.
                for color in AnnotationColor.allCases {
                    let swatch = colorButton(color)
                    stack.addArrangedSubview(swatch)
                    colorButtons[color] = swatch
                }
                stack.addArrangedSubview(separator())
            }
            if tool == .edit {
                stack.addArrangedSubview(separator())
            }
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        refresh()
    }

    private func iconButton(_ tool: CaptureQuickBarModel.Tool) -> NSButton {
        let image =
            NSImage(systemSymbolName: tool.symbolName, accessibilityDescription: tool.title)
            ?? NSImage(size: NSSize(width: 16, height: 16))
        let button = NSButton(image: image, target: self, action: #selector(tapped(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(tool.rawValue)
        button.bezelStyle = .texturedRounded
        button.toolTip = tool.title
        button.setAccessibilityLabel(tool.title)
        return button
    }

    private func colorButton(_ color: AnnotationColor) -> NSButton {
        let button = NSButton(title: "", target: self, action: #selector(colorTapped(_:)))
        button.identifier = NSUserInterfaceItemIdentifier("color:\(color.rawValue)")
        // Unbordered so the swatch layer colour is what the user sees.
        button.isBordered = false
        button.toolTip = color.displayName
        button.setAccessibilityLabel(color.displayName)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 20).isActive = true
        button.wantsLayer = true
        button.layer?.backgroundColor = color.nsColor.cgColor
        button.layer?.cornerRadius = 4
        button.layer?.borderWidth = 1
        button.layer?.borderColor = NSColor.separatorColor.cgColor
        return button
    }

    private func separator() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.separatorColor.cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: 1).isActive = true
        view.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return view
    }

    /// Re-reads model state into the buttons; the owner calls this after edits.
    func refresh() {
        for (tool, button) in toolButtons {
            button.state = model.activeTool == tool ? .on : .off
            if tool == .undo {
                button.isEnabled = model.canUndo
            }
        }
        for (color, button) in colorButtons {
            button.layer?.borderWidth = model.style.color == color ? 2 : 1
            button.layer?.borderColor =
                model.style.color == color ? NSColor.controlAccentColor.cgColor : NSColor.separatorColor.cgColor
        }
    }

    @objc private func tapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            let tool = CaptureQuickBarModel.Tool(rawValue: raw)
        else { return }
        switch tool {
        case .copy:
            onCopy?()
        case .close:
            onClose?()
        case .edit:
            onEdit?()
        case .undo:
            onUndo?()
        default:
            onToolSelected?(tool)
            refresh()
        }
    }

    @objc private func colorTapped(_ sender: NSButton) {
        guard let raw = sender.identifier?.rawValue,
            let color = AnnotationColor(rawValue: String(raw.dropFirst("color:".count)))
        else { return }
        model.style.color = color
        refresh()
    }
}
