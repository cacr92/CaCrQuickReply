import AppKit

/// Replaces the clipboard contents while keeping a snapshot, so a failed write
/// can put the user's clipboard back. Shared by phrase fill and screenshot copy.
public enum PasteboardTransaction {
    public enum Outcome: Equatable {
        /// The new items were written; `changeCount` identifies our write.
        case written(changeCount: Int)
        /// Another app wrote the clipboard after the snapshot was taken; the
        /// newer content is kept and nothing was cleared.
        case clipboardChanged
        /// The write failed and the original clipboard was restored.
        case writeFailedRolledBack
        /// The write failed and the original clipboard could not be restored.
        case writeFailedAndLostBackup
    }

    /// `expectedChangeCount` defaults to the version recorded by the snapshot;
    /// callers that reuse an older backup for the same board pass the count
    /// they already validated.
    @discardableResult
    public static func replace(
        _ pasteboard: NSPasteboard,
        with items: [NSPasteboardItem],
        backup: PasteboardBackup,
        expectedChangeCount: Int? = nil,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) },
        restore: (PasteboardBackup, NSPasteboard) -> Bool = { $0.restore(to: $1) }
    ) -> Outcome {
        // Clearing with a stale snapshot would destroy whatever the user or
        // another app copied in the meantime, so leave the board untouched.
        if let expected = expectedChangeCount ?? backup.changeCount,
            pasteboard.changeCount != expected
        {
            return .clipboardChanged
        }
        pasteboard.clearContents()
        guard write(pasteboard, items) else {
            return restore(backup, pasteboard) ? .writeFailedRolledBack : .writeFailedAndLostBackup
        }
        return .written(changeCount: pasteboard.changeCount)
    }
}
