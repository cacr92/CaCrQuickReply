import AppKit
import CoreGraphics
import Testing

@testable import QuickReply

/// The quick bar and the editor canvas share these factories; the per-view
/// tests only cover the tools each surface offers, so lock the shared mapping.
@MainActor
struct AnnotationCreationTests {
    private let style = StrokeStyle(color: .red, lineWidth: 3)

    @Test func freehandDraftKeepsDistinctSamplesAndBothEndpoints() throws {
        let start = CGPoint(x: 6, y: 80)
        let end = CGPoint(x: 106, y: 80)
        let stroke = try #require(
            AnnotationObjectFactory.make(tool: .freehand, from: start, to: start, style: style) as? FreehandObject)
        #expect(stroke.points == [start])
        stroke.addPoint(start)
        stroke.addPoint(end)
        stroke.addPoint(end)
        stroke.addPoint(start)
        #expect(stroke.points == [start, end, start])
        let segment = try #require(
            AnnotationObjectFactory.make(tool: .freehand, from: start, to: end, style: style) as? FreehandObject)
        #expect(segment.points == [start, end])
    }

    @Test func factoryMapsEveryDrawingTool() {
        let start = CGPoint.zero
        let end = CGPoint(x: 10, y: 8)
        #expect(AnnotationObjectFactory.make(tool: .rectangle, from: start, to: end, style: style) is RectangleObject)
        #expect(AnnotationObjectFactory.make(tool: .ellipse, from: start, to: end, style: style) is EllipseObject)
        #expect(AnnotationObjectFactory.make(tool: .arrow, from: start, to: end, style: style) is ArrowObject)
        #expect(AnnotationObjectFactory.make(tool: .line, from: start, to: end, style: style) is LineObject)
        #expect(AnnotationObjectFactory.make(tool: .freehand, from: start, to: end, style: style) is FreehandObject)
        #expect(AnnotationObjectFactory.make(tool: .pixelate, from: start, to: end, style: style) is PixelateObject)
        #expect(AnnotationObjectFactory.make(tool: .spotlight, from: start, to: end, style: style) is SpotlightObject)
        #expect(AnnotationObjectFactory.make(tool: .select, from: start, to: end, style: style) == nil)
        #expect(AnnotationObjectFactory.make(tool: .text, from: start, to: end, style: style) == nil)
    }

    @Test func toolMetadataIsSharedByTheEditorAndQuickBar() {
        for tool in AnnotationTool.allCases {
            #expect(!tool.symbolName.isEmpty)
            #expect(!tool.displayName.isEmpty)
        }
        #expect(AnnotationTool.highlighter.displayName == "高亮")
        #expect(
            CaptureQuickBarModel.Tool.rectangle.symbolName == AnnotationTool.rectangle.symbolName)
        #expect(CaptureQuickBarModel.Tool.text.title == AnnotationTool.text.displayName)
    }

    @Test func factoryNormalizesDragRectAndHighlightStyle() throws {
        let rectangle = try #require(
            AnnotationObjectFactory.make(
                tool: .rectangle,
                from: CGPoint(x: 10, y: 8),
                to: .zero,
                style: style
            ) as? RectangleObject)
        #expect(rectangle.rect == CGRect(x: 0, y: 0, width: 10, height: 8))

        let highlight = try #require(
            AnnotationObjectFactory.make(
                tool: .highlighter,
                from: .zero,
                to: CGPoint(x: 10, y: 8),
                style: style
            ) as? RectangleObject)
        #expect(highlight.style.color == .yellow)
        #expect(highlight.style.opacity == 0.35)
        #expect(highlight.style.filled)
        #expect(highlight.style.lineWidth == 12)
    }

    @Test func inlineSessionCommitsOnceAndClearsTheField() throws {
        let host = NSView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let field = AnnotationInlineText.makeField(
            at: CGPoint(x: 10, y: 10),
            within: CGRect(x: 0, y: 0, width: 200, height: 200),
            pointSize: 14,
            textColor: .black,
            onCommit: {},
            onCancel: {}
        )
        host.addSubview(field)
        let session = InlineTextEditingSession()
        session.begin(field: field, origin: CGPoint(x: 3, y: 4))
        session.setText("  文本  ")

        #expect(session.isEditing)
        let finished = try #require(session.finish(in: host))
        #expect(finished.text == "文本")
        #expect(finished.origin == CGPoint(x: 3, y: 4))
        #expect(field.superview == nil)
        #expect(!session.isEditing)
        #expect(session.finish(in: host) == nil)
    }

    @Test func inlineFieldStaysInsideItsBoundsNearEdges() {
        let bounds = CGRect(x: 100, y: 100, width: 200, height: 120)
        let field = AnnotationInlineText.makeField(
            at: CGPoint(x: 295, y: 215),
            within: bounds,
            pointSize: 28,
            textColor: .black,
            onCommit: {},
            onCancel: {}
        )
        #expect(bounds.contains(field.frame))
        #expect(field.frame.width >= 1)
        #expect(field.frame.height >= 1)
        #expect(field.maxHeight >= 1)
    }

    @Test func committedInlineTextScalesToPixelsAndSkipsEmpty() throws {
        #expect(
            AnnotationInlineText.makeTextObject(
                text: "",
                fieldWidth: 100,
                pointSize: 28,
                pixelsPerPoint: 2,
                origin: .zero,
                style: style
            ) == nil)

        let single = try #require(
            AnnotationInlineText.makeTextObject(
                text: "标注",
                fieldWidth: 100,
                pointSize: 28,
                pixelsPerPoint: 2,
                origin: CGPoint(x: 4, y: 6),
                style: style
            ))
        #expect(single.fontSize == 56)
        let singleBox = try #require(single.boxSize)
        #expect(singleBox.width > 8)
        #expect(singleBox.height > 8)

        let multiline = try #require(
            AnnotationInlineText.makeTextObject(
                text: "第一行\n第二行",
                fieldWidth: 100,
                pointSize: 28,
                pixelsPerPoint: 2,
                origin: .zero,
                style: style
            ))
        let multilineBox = try #require(multiline.boxSize)
        #expect(multilineBox.height > singleBox.height)

        // The inline field soft-wraps without inserting "\n"; the committed
        // object must grow vertically instead of clipping the wrapped lines.
        let wrapped = try #require(
            AnnotationInlineText.makeTextObject(
                text: "这是一段很长的文字标注需要自动换行显示",
                fieldWidth: 100,
                pointSize: 28,
                pixelsPerPoint: 2,
                origin: .zero,
                style: style
            ))
        let wrappedBox = try #require(wrapped.boxSize)
        #expect(wrappedBox.height > singleBox.height)
        #expect(wrappedBox.width <= 100 * 2 + 8)
    }
}
