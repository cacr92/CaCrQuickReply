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

    /// A clipboard larger than this is not snapshotted; callers skip restore
    /// instead of doubling memory for an image/file copy.
    public static let maxBytes = 16_000_000

    public init(items: [Item] = []) {
        self.items = items
    }

    /// Returns nil when the clipboard exceeds `limit`; a partial snapshot is
    /// never restored, because it would silently lose the omitted types.
    public static func capture(
        from pasteboard: NSPasteboard,
        limit: Int = PasteboardBackup.maxBytes
    ) -> PasteboardBackup? {
        var items: [Item] = []
        var total = 0
        for item in pasteboard.pasteboardItems ?? [] {
            var values: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { continue }
                total += data.count
                guard total <= limit else { return nil }
                values[type] = data
            }
            items.append(Item(values: values))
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
