import AppKit
import CoreGraphics

/// Quick-annotation actions offered right under the selection. Pure state so
/// the bar's behaviour is testable without building views.
@MainActor
final class CaptureQuickBarModel {
    enum Tool: String, CaseIterable {
        case rectangle
        case arrow
        case text
        case pixelate
        case highlighter
        case undo
        case redo
        case copy
        case edit
        case close

        var symbolName: String {
            switch self {
            case .rectangle: "rectangle"
            case .arrow: "arrow.up.right"
            case .text: "textformat"
            case .pixelate: "square.grid.3x3.fill"
            case .highlighter: "highlighter"
            case .undo: "arrow.uturn.backward"
            case .redo: "arrow.uturn.forward"
            case .copy: "doc.on.doc"
            case .edit: "pencil.tip.crop.circle"
            case .close: "xmark"
            }
        }

        var title: String {
            switch self {
            case .rectangle: "矩形"
            case .arrow: "箭头"
            case .text: "文字"
            case .pixelate: "马赛克"
            case .highlighter: "高亮"
            case .undo: "撤销"
            case .redo: "重做"
            case .copy: "复制"
            case .edit: "标注"
            case .close: "取消"
            }
        }

        var isDrawingTool: Bool {
            switch self {
            case .rectangle, .arrow, .text, .pixelate, .highlighter: true
            case .undo, .redo, .copy, .edit, .close: false
            }
        }

        /// Tool used while dragging inside the selection.
        var annotationTool: AnnotationTool? {
            switch self {
            case .rectangle: .rectangle
            case .arrow: .arrow
            case .text: .text
            case .pixelate: .pixelate
            case .highlighter: .highlighter
            case .undo, .redo, .copy, .edit, .close: nil
            }
        }
    }

    private(set) var activeTool: Tool?
    var style = StrokeStyle(color: .red, lineWidth: 3)
    /// Persists the last chosen color so the next capture starts with it.
    var onStyleChanged: ((StrokeStyle) -> Void)?
    /// Mirrors of the document's history availability, pushed by the owner.
    var canUndo = false
    var canRedo = false

    /// Returns the annotation tool to activate, or nil when the button is an action.
    @discardableResult
    func select(_ tool: Tool) -> AnnotationTool? {
        guard tool.isDrawingTool else { return nil }
        activeTool = activeTool == tool ? nil : tool
        return activeTool?.annotationTool
    }

    func selectColor(_ color: AnnotationColor) {
        guard style.color != color else { return }
        style.color = color
        onStyleChanged?(style)
    }

    /// Builds the object a drag inside the selection produces.
    func makeObject(from start: CGPoint, to end: CGPoint) -> (any AnnotationObject)? {
        guard let tool = activeTool?.annotationTool else { return nil }
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        switch tool {
        case .rectangle:
            return RectangleObject(rect: rect, style: style)
        case .arrow:
            return ArrowObject(start: start, end: end, style: style)
        case .pixelate:
            return PixelateObject(rect: rect, blockSize: 12)
        case .highlighter:
            var highlight = style
            highlight.color = .yellow
            highlight.opacity = 0.35
            highlight.filled = true
            highlight.lineWidth = 12
            return RectangleObject(rect: rect, style: highlight)
        case .text, .select, .line, .ellipse, .freehand, .spotlight:
            return nil
        }
    }
}
