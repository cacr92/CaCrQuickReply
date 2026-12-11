import AppKit

/// Replaces the clipboard contents while keeping a snapshot, so a failed write
/// can put the user's clipboard back. Shared by phrase fill and screenshot copy.
public enum PasteboardTransaction {
    public enum Outcome: Equatable {
        /// The new items were written; `changeCount` identifies our write.
        case written(changeCount: Int)
        /// The write failed and the original clipboard was restored.
        case writeFailedRolledBack
        /// The write failed and the original clipboard could not be restored.
        case writeFailedAndLostBackup
    }

    @discardableResult
    public static func replace(
        _ pasteboard: NSPasteboard,
        with items: [NSPasteboardItem],
        backup: PasteboardBackup,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) },
        restore: (PasteboardBackup, NSPasteboard) -> Bool = { $0.restore(to: $1) }
    ) -> Outcome {
        pasteboard.clearContents()
        guard write(pasteboard, items) else {
            return restore(backup, pasteboard) ? .writeFailedRolledBack : .writeFailedAndLostBackup
        }
        return .written(changeCount: pasteboard.changeCount)
    }
}
