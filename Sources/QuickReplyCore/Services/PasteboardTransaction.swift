import AppKit

/// Replaces the clipboard contents while keeping a snapshot, so a failed write
/// can put the user's clipboard back. Used for screenshot copy.
public enum PasteboardTransaction {
    public enum Outcome: Equatable {
        /// The new items were written; `changeCount` identifies our write.
        case written(changeCount: Int)
        /// Another app wrote the clipboard after the snapshot was taken; the
        /// newer content is kept even during rollback.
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
        restore: ((PasteboardBackup, NSPasteboard) -> Bool)? = nil
    ) -> Outcome {
        // Clearing with a stale snapshot would destroy whatever the user or
        // another app copied in the meantime, so leave the board untouched.
        if let expected = expectedChangeCount ?? backup.changeCount,
            pasteboard.changeCount != expected
        {
            return .clipboardChanged
        }
        let ownedVersion = pasteboard.clearContents()
        guard write(pasteboard, items) else {
            guard pasteboard.changeCount == ownedVersion else { return .clipboardChanged }
            if let restore {
                return restore(backup, pasteboard) ? .writeFailedRolledBack : .writeFailedAndLostBackup
            }
            switch backup.restore(to: pasteboard, expected: ownedVersion) {
            case .restored: return .writeFailedRolledBack
            case .changed: return .clipboardChanged
            case .failed: return .writeFailedAndLostBackup
            }
        }
        // Clipboard history may suppress only the version actually owned by this transaction.
        guard pasteboard.changeCount == ownedVersion else { return .clipboardChanged }
        return .written(changeCount: ownedVersion)
    }
}
