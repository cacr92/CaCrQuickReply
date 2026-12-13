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
    /// Pasteboard version this snapshot was taken from; `replace` refuses to
    /// clear a board another app has since overwritten. Nil for hand-built
    /// snapshots that were never captured from a live board.
    public var changeCount: Int?

    public var isEmpty: Bool { items.isEmpty }

    /// Plain text of every item, newline-joined exactly like
    /// `NSPasteboard.string(forType:)`, for template variables.
    public var string: String? {
        let texts = items.compactMap { item in
            item.values[.string].flatMap { String(data: $0, encoding: .utf8) }
        }
        return texts.isEmpty ? nil : texts.joined(separator: "\n")
    }

    /// A clipboard larger than this is not snapshotted; callers refuse instead
    /// of risking the original. The cap must stay well above a full-screen
    /// screenshot: macOS exposes images as an uncompressed TIFF, so a 4K
    /// Retina screen alone is ~33 MB. 16 MB rejected the app's everyday case.
    public static let maxBytes = 256_000_000

    public init(items: [Item] = [], changeCount: Int? = nil) {
        self.items = items
        self.changeCount = changeCount
    }

    /// Returns nil when the clipboard exceeds `limit`; a partial snapshot is
    /// never restored, because it would silently lose the omitted types.
    public static func capture(
        from pasteboard: NSPasteboard,
        limit: Int = PasteboardBackup.maxBytes
    ) -> PasteboardBackup? {
        // Read the version before the items so a concurrent write during the
        // copy shows up as a mismatch instead of a half-old snapshot.
        let changeCount = pasteboard.changeCount
        var items: [Item] = []
        var total = 0
        for item in pasteboard.pasteboardItems ?? [] {
            var values: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                // A type the board lists but cannot hand over makes the snapshot
                // incomplete; restoring it would silently drop that data.
                guard let data = item.data(forType: type) else { return nil }
                total += data.count
                guard total <= limit else { return nil }
                values[type] = data
            }
            items.append(Item(values: values))
        }
        return PasteboardBackup(items: items, changeCount: changeCount)
    }

    /// Returns false when the snapshot could not be rebuilt or written.
    /// `write` is injectable so callers can lock down the failure path.
    @discardableResult
    public func restore(
        to pasteboard: NSPasteboard,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) -> Bool {
        guard !items.isEmpty else {
            pasteboard.clearContents()
            return true
        }
        // A failed write leaves the clipboard cleared. Rebuild and try once
        // more; a second failure is reported so the caller can tell the user.
        for _ in 0..<2 {
            // Build first: a failed rebuild must not destroy the current clipboard.
            guard let restored = Self.rebuild(items) else { return false }
            pasteboard.clearContents()
            if write(pasteboard, restored) { return true }
        }
        return false
    }

    private static func rebuild(_ items: [Item]) -> [NSPasteboardItem]? {
        var restored: [NSPasteboardItem] = []
        for item in items {
            let pasteboardItem = NSPasteboardItem()
            for (type, data) in item.values {
                guard pasteboardItem.setData(data, forType: type) else { return nil }
            }
            restored.append(pasteboardItem)
        }
        return restored
    }
}
