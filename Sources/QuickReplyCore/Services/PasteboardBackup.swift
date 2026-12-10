import AppKit

/// A full snapshot of a pasteboard, used to temporarily replace its contents
/// (e.g. to paste a phrase) and restore the user's clipboard afterwards.
public struct PasteboardBackup {
    public struct Item {
        public var values: [NSPasteboard.PasteboardType: Data]

        public init(values: [NSPasteboard.PasteboardType: Data] = [:]) {
            self.values = values
        }
    }

    public var items: [Item]

    public var isEmpty: Bool { items.isEmpty }

    public init(items: [Item] = []) {
        self.items = items
    }

    public static func capture(from pasteboard: NSPasteboard) -> PasteboardBackup {
        let items = (pasteboard.pasteboardItems ?? []).map { item in
            var values: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    values[type] = data
                }
            }
            return Item(values: values)
        }
        return PasteboardBackup(items: items)
    }

    /// Returns false when the snapshot could not be rebuilt or written.
    @discardableResult
    public func restore(to pasteboard: NSPasteboard) -> Bool {
        guard !items.isEmpty else {
            pasteboard.clearContents()
            return true
        }
        let restored = items.compactMap { item -> NSPasteboardItem? in
            let pasteboardItem = NSPasteboardItem()
            for (type, data) in item.values {
                guard pasteboardItem.setData(data, forType: type) else { return nil }
            }
            return pasteboardItem
        }
        // Build first: a failed rebuild must not destroy the current clipboard.
        guard restored.count == items.count else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects(restored)
    }
}
