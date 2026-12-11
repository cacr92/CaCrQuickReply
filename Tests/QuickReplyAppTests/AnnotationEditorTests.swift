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

    @Test func canvasResizeGripDragsTheSelectedObject() {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 64, height: 48),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let canvas = AnnotationCanvasView(sourceImage: TestSupport.makeImage())
        window.contentView = canvas
        canvas.frame = NSRect(x: 0, y: 0, width: 64, height: 48)

        let object = RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20))
        canvas.document.addObject(object)
        #expect(canvas.resizeHandle(atViewPoint: CGPoint(x: 20, y: 10)) == .top)
        #expect(canvas.resizeHandle(atViewPoint: CGPoint(x: 55, y: 40)) == nil)

        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: CGPoint(x: 20, y: 10), in: canvas))
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: CGPoint(x: 20, y: 2), in: canvas))
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: CGPoint(x: 20, y: 2), in: canvas))

        #expect(object.rect == CGRect(x: 10, y: 2, width: 20, height: 28))
        #expect(canvas.document.undoDepth == 2, "add + one resize gesture")
        window.contentView = nil
    }

    @Test func canvasNudgesAndReordersTheSelectedObject() {
        _ = NSApplication.shared
        let editor = AnnotationEditorController(image: TestSupport.makeImage())
        defer { editor.close() }
        let canvas = editor.canvas
        let first = RectangleObject(rect: CGRect(x: 0, y: 0, width: 10, height: 10))
        let second = RectangleObject(rect: CGRect(x: 20, y: 0, width: 10, height: 10))
        canvas.document.addObject(first)
        canvas.document.addObject(second)

        canvas.keyDown(with: keyEvent(124))  // right arrow
        #expect(second.rect.origin.x == 21)
        canvas.keyDown(with: keyEvent(126))  // up arrow
        #expect(second.rect.origin.y == -1)

        #expect(canvas.performKeyEquivalent(with: keyEvent(33, characters: "[", modifiers: [.command])))
        #expect(canvas.document.objects.first === second)
        // Undo restores copies; the restored order is what matters.
        canvas.document.undo()
        #expect((canvas.document.objects.first as? RectangleObject)?.rect.origin.x == first.rect.origin.x)
    }

    private func mouseEvent(
        _ type: NSEvent.EventType, at point: CGPoint, in view: NSView
    ) -> NSEvent {
        NSEvent.mouseEvent(
            with: type,
            location: view.convert(point, to: nil),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: view.window?.windowNumber ?? 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }

    private func keyEvent(
        _ keyCode: UInt16,
        characters: String = "",
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        )!
    }
}
