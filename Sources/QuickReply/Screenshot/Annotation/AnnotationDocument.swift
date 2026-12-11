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

    /// Bounds memory: each step deep-copies every object, including freehand
    /// point arrays, so an unbounded history grows without limit.
    static let historyLimit = 50
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []

    var undoDepth: Int { undoStack.count }
    var redoDepth: Int { redoStack.count }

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

    /// Toolbar edits apply to the selected annotation, not only to future ones.
    /// Records one undo step when there is a selection; otherwise a no-op.
    public func updateSelectedStyle(_ update: (inout StrokeStyle) -> Void) {
        guard let object = selectedObject else { return }
        var style = object.style
        update(&style)
        // Programmatic refreshes and unchanged control values must not consume
        // one of the 50 undo steps.
        guard style != object.style else { return }
        pushUndo()
        object.style = style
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
        Self.append(currentSnapshot(), to: &undoStack)
        redoStack.removeAll()
    }

    private static func append(_ snapshot: Snapshot, to stack: inout [Snapshot]) {
        stack.append(snapshot)
        if stack.count > historyLimit {
            stack.removeFirst(stack.count - historyLimit)
        }
    }

    public func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        Self.append(currentSnapshot(), to: &redoStack)
        apply(snapshot)
    }

    public func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        Self.append(currentSnapshot(), to: &undoStack)
        apply(snapshot)
    }
}
