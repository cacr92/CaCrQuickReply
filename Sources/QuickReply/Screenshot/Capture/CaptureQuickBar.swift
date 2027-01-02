import AppKit
import CoreGraphics

enum CaptureTextAction {
    case copy, reply
}

/// Quick-annotation actions offered right under the selection. Pure state so
/// the bar's behaviour is testable without building views.
@MainActor
final class CaptureQuickBarModel {
    enum Tool: String, CaseIterable {
        case rectangle
        case arrow
        case text
        case pixelate
        case redact
        case highlighter
        case undo
        case redo
        case extractText
        case replyWithText
        case copy
        case edit
        case close

        var symbolName: String {
            switch self {
            case .rectangle, .arrow, .text, .pixelate, .redact, .highlighter:
                annotationTool?.symbolName ?? ""
            case .undo: "arrow.uturn.backward"
            case .redo: "arrow.uturn.forward"
            case .extractText: "text.viewfinder"
            case .replyWithText: "arrowshape.turn.up.left"
            case .copy: "doc.on.doc"
            case .edit: "pencil.tip.crop.circle"
            case .close: "xmark"
            }
        }

        var title: String {
            switch self {
            case .rectangle, .arrow, .text, .pixelate, .redact, .highlighter:
                annotationTool?.displayName ?? ""
            case .undo: "撤销"
            case .redo: "重做"
            case .extractText: "提取文字并复制"
            case .replyWithText: "取字并回复"
            case .copy: "复制"
            case .edit: "标注"
            case .close: "取消"
            }
        }

        var isDrawingTool: Bool {
            switch self {
            case .rectangle, .arrow, .text, .pixelate, .redact, .highlighter: true
            case .undo, .redo, .extractText, .replyWithText, .copy, .edit, .close: false
            }
        }

        /// Tool used while dragging inside the selection.
        var annotationTool: AnnotationTool? {
            switch self {
            case .rectangle: .rectangle
            case .arrow: .arrow
            case .text: .text
            case .pixelate: .pixelate
            case .redact: .redact
            case .highlighter: .highlighter
            case .undo, .redo, .extractText, .replyWithText, .copy, .edit, .close: nil
            }
        }
    }

    struct LineWidthPreset: Equatable, Sendable {
        let width: CGFloat
        let title: String
    }

    /// Quick border thickness choices next to the swatches; 1 and 12 are the
    /// editor slider's limits and 3 matches the stored default width.
    static let lineWidthPresets: [LineWidthPreset] = [
        LineWidthPreset(width: 1, title: "细"),
        LineWidthPreset(width: 3, title: "中"),
        LineWidthPreset(width: 6, title: "粗"),
        LineWidthPreset(width: 12, title: "特粗"),
    ]

    private(set) var activeTool: Tool?
    var redactionColor: AnnotationColor = .black
    var style = StrokeStyle(color: .red, lineWidth: 3)
    /// Persists the last chosen color or width so the next capture starts with it.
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

    var canSelectColor: Bool { activeTool?.annotationTool?.usesPresetColor ?? true }
    var canSelectLineWidth: Bool { activeTool?.annotationTool?.usesPresetStroke ?? true }

    func selectColor(_ color: AnnotationColor) {
        guard canSelectColor, style.color != color else { return }
        style.color = color
        onStyleChanged?(style)
    }

    func selectLineWidth(_ width: CGFloat) {
        guard canSelectLineWidth, style.lineWidth != width else { return }
        style.lineWidth = width
        onStyleChanged?(style)
    }

    /// Builds the object a drag inside the selection produces.
    func makeObject(from start: CGPoint, to end: CGPoint) -> (any AnnotationObject)? {
        guard let tool = activeTool?.annotationTool else { return nil }
        return AnnotationObjectFactory.make(
            tool: tool, from: start, to: end, style: style, redactionColor: redactionColor)
    }
}
