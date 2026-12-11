import AppKit
import Testing

@testable import QuickReply

/// The editor toolbar must restyle the annotation the user has selected, not
/// only the ones drawn afterwards, and mirror that style back into the controls.
@MainActor
struct AnnotationEditorTests {
    @Test func toolbarChangesRestyleTheSelection() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document
        // Continuous controls would push one undo step per drag tick.
        #expect(editor.colorWell?.isContinuous == false)
        #expect(editor.lineWidthSlider?.isContinuous == false)
        let object = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(object)

        editor.applyColor(.blue)
        editor.applyLineWidth(9)
        #expect(object.style.color == .blue)
        #expect(object.style.lineWidth == 9)
        editor.refreshStyleControls()
        #expect(editor.lineWidthSlider?.doubleValue == 9)

        // Selecting a different object pushes its own style into the controls.
        let other = RectangleObject(
            rect: CGRect(x: 40, y: 10, width: 20, height: 20),
            style: StrokeStyle(color: .green, lineWidth: 6)
        )
        document.addObject(other)
        editor.refreshStyleControls()
        #expect(editor.lineWidthSlider?.doubleValue == 6)
        #expect(editor.canvas.currentStyle.color == .green)

        // Toolbar edits stay undoable like drawing does.
        document.undo()
        #expect(document.objects.count == 1)
        #expect((document.objects.first as? RectangleObject)?.style.lineWidth == 9)
    }

    @Test func toolbarChangesWithoutSelectionOnlyAffectTheNextObject() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let document = editor.canvas.document
        document.addObject(RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)))
        document.clearSelection()
        let depth = document.undoDepth

        editor.applyColor(.green)
        editor.applyLineWidth(8)
        #expect(editor.canvas.currentStyle.color == .green)
        #expect(editor.canvas.currentStyle.lineWidth == 8)
        #expect(document.undoDepth == depth, "no selection means no annotation to restyle")
    }
}
