import AppKit
import CoreGraphics
import Testing

@testable import QuickReply

@MainActor
struct AnnotationDocumentTests {
    private func makeDocument() -> AnnotationDocument {
        AnnotationDocument(imageSize: CGSize(width: 200, height: 100))
    }

    private func makeRectangle(
        _ rect: CGRect = CGRect(x: 10, y: 10, width: 20, height: 20)
    ) -> RectangleObject {
        RectangleObject(rect: rect)
    }

    @Test func changingFontSizeReflowsBoxedTextAndUndoesAsOneEdit() throws {
        let document = makeDocument()
        let original = CGSize(width: 180, height: 88)
        let label = TextObject(text: "第一行\nReply", origin: CGPoint(x: 12, y: 14), boxSize: original, fontSize: 28)
        document.addObject(label)
        let depth = document.undoDepth
        document.updateSelectedTextSize(72)
        let expanded = try #require(label.boxSize)
        #expect(expanded.width == original.width)
        #expect(expanded.height > original.height)
        let font = NSFont.systemFont(ofSize: 72, weight: .medium)
        let measured = (label.text as NSString).boundingRect(
            with: CGSize(width: original.width - 8, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font])
        #expect(expanded.height >= ceil(measured.height) + 8)
        #expect(label.origin == CGPoint(x: 12, y: 14))
        document.updateSelectedTextSize(72)
        #expect(document.undoDepth == depth + 1)
        document.undo()
        let restored = try #require(document.objects.first as? TextObject)
        #expect(restored.fontSize == 28)
        #expect(restored.boxSize == original)
        document.redo()
        #expect((document.objects.first as? TextObject)?.boxSize == expanded)
    }

    @Test func addObjectSelectsItAndPushesUndo() {
        let document = makeDocument()
        let object = makeRectangle()

        document.addObject(object)

        #expect(document.objects.count == 1)
        #expect(document.selectedObjectID == object.id)
        #expect(document.selectedObject === object)
        #expect(document.canUndo)
        #expect(!document.canRedo)
    }

    @Test func styleUpdateRestylesSelectionAndUndoesOnce() {
        let document = makeDocument()
        let object = makeRectangle()
        document.addObject(object)
        document.clearSelection()

        // No selection: the toolbar must not rewrite the document or history.
        let depth = document.undoDepth
        document.updateSelectedStyle { $0.lineWidth = 9 }
        #expect(object.style.lineWidth == 3)
        #expect(document.undoDepth == depth)

        document.selectObject(id: object.id)
        document.updateSelectedStyle {
            $0.color = .blue
            $0.lineWidth = 9
        }
        #expect(object.style.color == .blue)
        #expect(object.style.lineWidth == 9)
        #expect(document.undoDepth == depth + 1)

        // Re-applying the same value must not consume another undo step.
        document.updateSelectedStyle { $0.lineWidth = 9 }
        #expect(document.undoDepth == depth + 1)

        document.undo()
        let restored = document.objects.first as? RectangleObject
        #expect(restored?.style.color == .red)
        #expect(restored?.style.lineWidth == 3)
        #expect(document.canRedo)

        document.redo()
        #expect((document.objects.first as? RectangleObject)?.style.color == .blue)
    }

    @Test func undoHistoryIsBounded() {
        let document = AnnotationDocument(imageSize: CGSize(width: 200, height: 200))
        for index in 0..<(AnnotationDocument.historyLimit + 10) {
            document.addObject(
                RectangleObject(rect: CGRect(x: index, y: 0, width: 5, height: 5)))
        }
        #expect(document.undoDepth == AnnotationDocument.historyLimit)

        while document.canUndo { document.undo() }
        #expect(document.undoDepth == 0)
        #expect(document.objects.count == 10)
        #expect(document.redoDepth == AnnotationDocument.historyLimit)
    }

    @Test func undoRestoresPreviousObjectsAndRedoReapplies() {
        let document = makeDocument()
        document.addObject(makeRectangle())
        document.addObject(makeRectangle(CGRect(x: 50, y: 50, width: 20, height: 20)))
        #expect(document.objects.count == 2)

        document.undo()
        #expect(document.objects.count == 1)
        #expect(document.selectedObjectID == nil)
        #expect(document.canRedo)

        document.redo()
        #expect(document.objects.count == 2)
        #expect(!document.canRedo)
    }

    @Test func resizeObjectChangesGeometryAndUndoesWithTheGesture() {
        let document = makeDocument()
        let object = makeRectangle()
        let original = object.rect
        document.addObject(object)

        document.beginDrag()
        document.resizeObject(id: object.id, to: CGRect(x: 0, y: 0, width: 40, height: 40))
        #expect(object.rect == CGRect(x: 0, y: 0, width: 40, height: 40))

        document.undo()
        #expect((document.objects.first as? RectangleObject)?.rect == original)
    }

    @Test func layerOrderChangesAreUndoable() {
        let document = makeDocument()
        let first = makeRectangle(CGRect(x: 0, y: 0, width: 10, height: 10))
        let second = makeRectangle(CGRect(x: 20, y: 0, width: 10, height: 10))
        let third = makeRectangle(CGRect(x: 40, y: 0, width: 10, height: 10))
        // Undo restores deep copies, so compare draw order by geometry, not ID.
        func order() -> [CGFloat] {
            document.objects.compactMap { ($0 as? RectangleObject)?.rect.origin.x }
        }
        func select(at index: Int) {
            guard let object = document.objects[index] as? RectangleObject else { return }
            document.selectObject(id: object.id)
        }
        document.addObject(first)
        document.addObject(second)
        document.addObject(third)
        select(at: 0)

        #expect(document.bringSelectedForward())
        #expect(order() == [20, 0, 40])
        document.undo()
        #expect(order() == [0, 20, 40])

        select(at: 0)
        #expect(document.bringSelectedToFront())
        #expect(order() == [20, 40, 0])
        document.undo()
        #expect(order() == [0, 20, 40])

        select(at: 0)
        #expect(!document.sendSelectedBackward())
        select(at: 2)
        #expect(document.sendSelectedToBack())
        #expect(order() == [40, 0, 20])
    }

    @Test func undoOnEmptyDocumentIsNoOp() {
        let document = makeDocument()
        document.undo()
        document.redo()
        #expect(document.objects.isEmpty)
        #expect(!document.canUndo)
        #expect(!document.canRedo)
    }

    @Test func removeObjectClearsSelection() {
        let document = makeDocument()
        let object = makeRectangle()
        document.addObject(object)

        document.removeObject(id: object.id)

        #expect(document.objects.isEmpty)
        #expect(document.selectedObjectID == nil)
        #expect(document.canUndo)
    }

    @Test func removeSelectedWithoutSelectionIsNoOp() {
        let document = makeDocument()
        document.addObject(makeRectangle())
        document.clearSelection()

        document.removeSelected()

        #expect(document.objects.count == 1)
    }

    @Test func duplicateSelectedOffsetsAndSelectsCopy() throws {
        let document = makeDocument()
        let object = makeRectangle(CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(object)

        #expect(document.duplicateSelected(by: CGSize(width: 10, height: 5)))

        #expect(document.objects.count == 2)
        let duplicate = try #require(document.selectedObject)
        #expect(duplicate.id != object.id)
        #expect(duplicate.bounds == CGRect(x: 18.5, y: 13.5, width: 23, height: 23))
    }

    @Test func duplicateWithoutSelectionFails() {
        let document = makeDocument()
        #expect(!document.duplicateSelected(by: CGSize(width: 10, height: 10)))
    }

    @Test func objectAtPrefersTopmostObject() throws {
        let document = makeDocument()
        let first = makeRectangle(CGRect(x: 0, y: 0, width: 50, height: 50))
        let second = makeRectangle(CGRect(x: 0, y: 0, width: 50, height: 50))
        document.addObject(first)
        document.addObject(second)

        let hit = try #require(document.objectAt(point: CGPoint(x: 0, y: 0), threshold: 4))
        #expect(hit.id == second.id)
    }

    @Test func moveObjectMovesBounds() throws {
        let document = makeDocument()
        let object = makeRectangle(CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(object)

        document.moveObject(id: object.id, by: CGSize(width: 15, height: -5))

        #expect(object.bounds == CGRect(x: 23.5, y: 3.5, width: 23, height: 23))
    }

    @Test func beginDragMakesMoveUndoable() {
        let document = makeDocument()
        let object = makeRectangle(CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(object)

        document.beginDrag()
        document.moveObject(id: object.id, by: CGSize(width: 30, height: 30))
        #expect(document.objects.first?.bounds.origin == CGPoint(x: 38.5, y: 38.5))

        document.undo()
        #expect(document.objects.first?.bounds.origin == CGPoint(x: 8.5, y: 8.5))
    }

    @Test func updateImageSizePreservingObjectsShiftsObjects() {
        let document = makeDocument()
        let object = makeRectangle(CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(object)

        document.updateImageSizePreservingObjects(
            size: CGSize(width: 300, height: 200),
            objectOffset: CGSize(width: 5, height: 5)
        )

        #expect(document.imageSize == CGSize(width: 300, height: 200))
        #expect(document.objects.first?.bounds.origin == CGPoint(x: 13.5, y: 13.5))
    }

}

@MainActor
struct AnnotationObjectTests {
    @Test func rectangleHitTestMatchesBorderOnly() {
        let rectangle = RectangleObject(
            rect: CGRect(x: 10, y: 10, width: 100, height: 50),
            style: StrokeStyle(lineWidth: 3)
        )
        #expect(rectangle.hitTest(point: CGPoint(x: 10, y: 10), threshold: 4))
        #expect(!rectangle.hitTest(point: CGPoint(x: 60, y: 35), threshold: 4))
    }

    @Test func filledRectangleHitTestCoversInterior() {
        let rectangle = RectangleObject(
            rect: CGRect(x: 10, y: 10, width: 100, height: 50),
            style: StrokeStyle(filled: true)
        )
        #expect(rectangle.hitTest(point: CGPoint(x: 60, y: 35), threshold: 4))
        #expect(!rectangle.hitTest(point: CGPoint(x: 200, y: 200), threshold: 4))
    }

    @Test(arguments: [true, false])
    func shapeHitsRespectCurvatureAndPixelTolerance(filled: Bool) {
        let style = StrokeStyle(lineWidth: 2, filled: filled)
        let ellipse = EllipseObject(rect: CGRect(x: 0, y: 0, width: 400, height: 10), style: style)
        #expect(!ellipse.hitTest(point: CGPoint(x: 500, y: 5), threshold: 8))
        #expect(ellipse.hitTest(point: CGPoint(x: 402, y: 5), threshold: 4))
        let rectangle = RectangleObject(rect: CGRect(x: 0, y: 0, width: 100, height: 100), style: style)
        rectangle.cornerRadius = 40
        #expect(!rectangle.hitTest(point: CGPoint(x: 1, y: 1), threshold: 4))
        #expect(rectangle.hitTest(point: CGPoint(x: 12, y: 12), threshold: 4))
        #expect(rectangle.hitTest(point: CGPoint(x: 50, y: 50), threshold: 0) == filled)
    }

    @Test func ellipseHitTestMatchesRing() {
        let ellipse = EllipseObject(
            rect: CGRect(x: 0, y: 0, width: 100, height: 50),
            style: StrokeStyle(lineWidth: 3)
        )
        #expect(ellipse.hitTest(point: CGPoint(x: 0, y: 25), threshold: 4))
        #expect(!ellipse.hitTest(point: CGPoint(x: 50, y: 25), threshold: 4))
    }

    @Test func lineAndArrowHitTestNearSegment() {
        let line = LineObject(
            start: CGPoint(x: 0, y: 0), end: CGPoint(x: 100, y: 0),
            style: StrokeStyle(lineWidth: 2))
        #expect(line.hitTest(point: CGPoint(x: 50, y: 2), threshold: 4))
        #expect(!line.hitTest(point: CGPoint(x: 50, y: 30), threshold: 4))

        let arrow = ArrowObject(
            start: CGPoint(x: 0, y: 0), end: CGPoint(x: 100, y: 0),
            style: StrokeStyle(lineWidth: 2))
        #expect(arrow.hitTest(point: CGPoint(x: 50, y: 2), threshold: 4))
        #expect(!arrow.hitTest(point: CGPoint(x: 50, y: 30), threshold: 4))
    }

    @Test func freehandUsesDragPathUntilCommitted() {
        let freehand = FreehandObject(style: StrokeStyle(lineWidth: 4))
        #expect(!freehand.isDrawing)
        freehand.addPoint(CGPoint(x: 10, y: 10))
        freehand.addPoint(CGPoint(x: 30, y: 20))
        #expect(freehand.isDrawing)
        #expect(freehand.bounds.contains(CGPoint(x: 30, y: 20)))

        freehand.finishDrawing()
        #expect(!freehand.isDrawing)
        #expect(freehand.bounds.contains(CGPoint(x: 10, y: 10)))
        #expect(freehand.bounds.contains(CGPoint(x: 30, y: 20)))
    }

    /// The object is seeded with the mouse-down point; the live draft must
    /// draw the segment from there to the first drag sample.
    @Test func freehandDraftStartsAtTheDragOrigin() throws {
        let start = CGPoint(x: 0, y: 0)
        let freehand = FreehandObject(points: [start, start], style: StrokeStyle(lineWidth: 2))
        freehand.addPoint(CGPoint(x: 40, y: 0))
        let draft = try #require(freehand.draftPath)
        let stroked = draft.copy(
            strokingWithWidth: 2, lineCap: .round, lineJoin: .round, miterLimit: 0)
        #expect(stroked.contains(CGPoint(x: 20, y: 0)))
        #expect(freehand.bounds.contains(start))
    }

    @Test func movingACompletedStrokeUpdatesBoundsAndHitTesting() {
        let start = CGPoint(x: 10, y: 15)
        let stroke = FreehandObject(points: [start], style: StrokeStyle(lineWidth: 2))
        stroke.addPoint(CGPoint(x: 40, y: 25))
        stroke.addPoint(CGPoint(x: 70, y: 15))
        #expect(stroke.isDrawing)
        #expect(stroke.bounds.contains(start))
        stroke.finishDrawing()
        #expect(stroke.draftPath == nil)
        let bounds = stroke.bounds
        #expect(stroke.hitTest(point: start, threshold: 1))
        stroke.move(by: CGSize(width: 100, height: 30))
        #expect(!stroke.isDrawing)
        #expect(stroke.bounds == bounds.offsetBy(dx: 100, dy: 30))
        #expect(!stroke.hitTest(point: start, threshold: 1))
        #expect(stroke.hitTest(point: CGPoint(x: 110, y: 45), threshold: 1))
    }

    @Test func freehandAccumulatesPoints() {
        let freehand = FreehandObject(
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)],
            style: StrokeStyle(lineWidth: 2))
        freehand.addPoint(CGPoint(x: 20, y: 5))
        #expect(freehand.bounds.contains(CGPoint(x: 20, y: 5)))
        #expect(freehand.hitTest(point: CGPoint(x: 5, y: 5), threshold: 4))
    }

    @Test func textHitTestUsesBox() {
        let text = TextObject(
            text: "Hi",
            origin: CGPoint(x: 10, y: 10),
            boxSize: CGSize(width: 100, height: 30),
            fontSize: 20
        )
        #expect(text.hitTest(point: CGPoint(x: 50, y: 20), threshold: 4))
        #expect(!text.hitTest(point: CGPoint(x: 200, y: 200), threshold: 4))
    }

    @Test func spotlightAndPixelateCoverRect() {
        let rect = CGRect(x: 10, y: 10, width: 50, height: 50)
        let spotlight = SpotlightObject(rect: rect)
        #expect(spotlight.hitTest(point: CGPoint(x: 30, y: 30), threshold: 4))

        let pixelate = PixelateObject(rect: rect)
        #expect(pixelate.hitTest(point: CGPoint(x: 30, y: 30), threshold: 4))
        #expect(!pixelate.hitTest(point: CGPoint(x: 200, y: 200), threshold: 4))
    }

    @Test func moveShiftsEveryObject() {
        let objects: [any AnnotationObject] = [
            RectangleObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)),
            EllipseObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)),
            ArrowObject(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 30, y: 30)),
            LineObject(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 30, y: 30)),
            FreehandObject(points: [CGPoint(x: 10, y: 10), CGPoint(x: 30, y: 30)]),
            PixelateObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)),
            SpotlightObject(rect: CGRect(x: 10, y: 10, width: 20, height: 20)),
            TextObject(
                text: "Hi", origin: CGPoint(x: 10, y: 10),
                boxSize: CGSize(width: 20, height: 20), fontSize: 12),
        ]
        for object in objects {
            let before = object.bounds
            object.move(by: CGSize(width: 7, height: 5))
            #expect(object.bounds.origin.x == before.origin.x + 7)
            #expect(object.bounds.origin.y == before.origin.y + 5)
        }
    }

    @Test func copyIsIndependentAndKeepsBounds() {
        let rectangle = RectangleObject(
            rect: CGRect(x: 10, y: 10, width: 20, height: 20),
            style: StrokeStyle(color: .green, lineWidth: 5)
        )
        let copy = rectangle.copy()

        #expect(copy.id != rectangle.id)
        #expect(copy.bounds == rectangle.bounds)
        #expect(copy.style.lineWidth == 5)
        #expect(copy.style.color == .green)

        copy.move(by: CGSize(width: 100, height: 100))
        #expect(rectangle.bounds.origin == CGPoint(x: 7.5, y: 7.5))
    }
}
