import AppKit

/// Inline annotation text entry shared by the capture overlay and the editor:
/// Return commits, Shift+Return inserts a line break, Esc cancels. It grows
/// vertically so multi-line labels stay visible while typing.
@MainActor
final class AnnotationInlineTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var minHeight: CGFloat = 0
    var maxHeight: CGFloat = .greatestFiniteMagnitude

    static func make(frame: CGRect, font: NSFont, textColor: NSColor, padding: CGFloat) -> AnnotationInlineTextView {
        let view = AnnotationInlineTextView(frame: frame)
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: padding, height: padding)
        view.textContainer?.lineFragmentPadding = 0
        view.font = font
        view.updateColor(textColor)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(
            width: max(1, frame.width - 2 * padding), height: .greatestFiniteMagnitude)
        view.minHeight = frame.height
        view.maxHeight = frame.height
        return view
    }

    func updateColor(_ color: NSColor) {
        textColor = color
        insertionPointColor = color
    }

    func updateFont(_ font: NSFont, frame: CGRect, within bounds: CGRect) {
        self.font = font
        minHeight = frame.height
        maxHeight = max(1, bounds.maxY - frame.minY)
        self.frame = frame
        resizeToFit()
    }

    override func keyDown(with event: NSEvent) {
        // While an input method is composing, Return confirms the candidate and
        // Esc cancels the composition; consuming them would commit or discard
        // the whole annotation instead.
        guard !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 36, 76:  // Return / keypad Enter
            if event.modifierFlags.contains(.shift) {
                insertText("\n", replacementRange: selectedRange())
            } else {
                onCommit?()
            }
        case 53:  // Esc
            onCancel?()
        default:
            super.keyDown(with: event)
        }
    }

    override func didChangeText() {
        super.didChangeText()
        resizeToFit()
    }

    private func resizeToFit() {
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        var frame = self.frame
        frame.size.height = min(max(minHeight, ceil(used.height) + 2 * textContainerInset.height + 2), maxHeight)
        self.frame = frame
    }
}
