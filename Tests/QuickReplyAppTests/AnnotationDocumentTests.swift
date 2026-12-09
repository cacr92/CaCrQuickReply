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
        #expect(duplicate.bounds == CGRect(x: 20, y: 15, width: 20, height: 20))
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

        #expect(object.bounds == CGRect(x: 25, y: 5, width: 20, height: 20))
    }

    @Test func beginDragMakesMoveUndoable() {
        let document = makeDocument()
        let object = makeRectangle(CGRect(x: 10, y: 10, width: 20, height: 20))
        document.addObject(object)

        document.beginDrag()
        document.moveObject(id: object.id, by: CGSize(width: 30, height: 30))
        #expect(document.objects[0].bounds.origin == CGPoint(x: 40, y: 40))

        document.undo()
        #expect(document.objects[0].bounds.origin == CGPoint(x: 10, y: 10))
    }

    @Test func setCropRectIsUndoable() {
        let document = makeDocument()
        document.setCropRect(CGRect(x: 10, y: 10, width: 50, height: 50))
        #expect(document.cropRect == CGRect(x: 10, y: 10, width: 50, height: 50))

        document.undo()
        #expect(document.cropRect == nil)
    }

    @Test func replaceImageResetsCropAndPushesUndo() {
        let document = makeDocument()
        document.setCropRect(CGRect(x: 10, y: 10, width: 50, height: 50))

        document.replaceImage(size: CGSize(width: 80, height: 40))

        #expect(document.imageSize == CGSize(width: 80, height: 40))
        #expect(document.cropRect == nil)
        #expect(document.canUndo)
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
        #expect(document.objects[0].bounds.origin == CGPoint(x: 15, y: 15))
    }

    @Test func hasUnsavedChangesTracksContent() {
        let document = makeDocument()
        #expect(!document.hasUnsavedChanges)

        document.addObject(makeRectangle())
        #expect(document.hasUnsavedChanges)

        document.undo()
        #expect(!document.hasUnsavedChanges)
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

    @Test func freehandAccumulatesPoints() {
        let freehand = FreehandObject(
            points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)],
            style: StrokeStyle(lineWidth: 2))
        freehand.addPoint(CGPoint(x: 20, y: 5))
        #expect(freehand.bounds.contains(CGPoint(x: 20, y: 5)))
        #expect(freehand.hitTest(point: CGPoint(x: 5, y: 5), threshold: 4))
    }

    @Test func counterHitTestCoversCircleAndArrow() {
        let counter = CounterObject(
            center: CGPoint(x: 50, y: 50), number: 1, radius: 20,
            style: StrokeStyle(lineWidth: 2))
        #expect(counter.hitTest(point: CGPoint(x: 50, y: 50), threshold: 4))
        #expect(!counter.hitTest(point: CGPoint(x: 50, y: 90), threshold: 4))
        #expect(!counter.hasArrow)

        let withArrow = CounterObject(
            center: CGPoint(x: 50, y: 50), tip: CGPoint(x: 50, y: 120), number: 2,
            radius: 20, style: StrokeStyle(lineWidth: 2))
        #expect(withArrow.hasArrow)
        #expect(withArrow.hitTest(point: CGPoint(x: 50, y: 100), threshold: 4))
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
            CounterObject(center: CGPoint(x: 20, y: 20), number: 1, radius: 10),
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
        #expect(rectangle.bounds.origin == CGPoint(x: 10, y: 10))
    }
}
