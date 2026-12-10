import CoreGraphics
// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import Foundation
import Observation

@MainActor
@Observable
public final class AnnotationDocument {
    public private(set) var imageSize: CGSize
    public private(set) var objects: [any AnnotationObject] = []
    public private(set) var selectedObjectID: ObjectID?

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    private struct Snapshot {
        let objects: [any AnnotationObject]
        let imageSize: CGSize
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public init(imageSize: CGSize) {
        self.imageSize = imageSize
    }

    public func addObject(_ object: any AnnotationObject) {
        pushUndo()
        objects.append(object)
        selectedObjectID = object.id
    }

    public func removeObject(id: ObjectID) {
        pushUndo()
        objects.removeAll { $0.id == id }
        if selectedObjectID == id { selectedObjectID = nil }
    }

    public func removeSelected() {
        guard let id = selectedObjectID else { return }
        removeObject(id: id)
    }

    @discardableResult
    public func duplicateSelected(by offset: CGSize) -> Bool {
        guard let selectedObject else { return false }
        let duplicate = selectedObject.copy()
        duplicate.move(by: offset)
        addObject(duplicate)
        return true
    }

    public func selectObject(id: ObjectID?) {
        selectedObjectID = id
    }

    public func clearSelection() {
        selectedObjectID = nil
    }

    public var selectedObject: (any AnnotationObject)? {
        guard let id = selectedObjectID else { return nil }
        return objects.first { $0.id == id }
    }

    public func objectAt(point: CGPoint, threshold: CGFloat = 8) -> (any AnnotationObject)? {
        for object in objects.reversed() {
            if object.hitTest(point: point, threshold: threshold) {
                return object
            }
        }
        return nil
    }

    public func moveObject(id: ObjectID, by delta: CGSize) {
        guard let obj = objects.first(where: { $0.id == id }) else { return }
        obj.move(by: delta)
    }

    public func beginDrag() {
        pushUndo()
    }

    /// Updates the backing image size while keeping annotation coordinates meaningful.
    /// Used when the visible canvas grows or shifts around already-created objects.
    public func updateImageSizePreservingObjects(size: CGSize, objectOffset: CGSize = .zero) {
        imageSize = size
        if objectOffset != .zero {
            for object in objects {
                object.move(by: objectOffset)
            }
        }
    }

    private func currentSnapshot() -> Snapshot {
        Snapshot(objects: objects.map { $0.copy() }, imageSize: imageSize)
    }

    private func apply(_ snapshot: Snapshot) {
        objects = snapshot.objects
        imageSize = snapshot.imageSize
        selectedObjectID = nil
    }

    private func pushUndo() {
        undoStack.append(currentSnapshot())
        redoStack.removeAll()
    }

    public func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot())
        apply(snapshot)
    }

    public func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot())
        apply(snapshot)
    }
}
