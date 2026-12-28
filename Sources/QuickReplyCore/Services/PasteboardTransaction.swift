import AppKit

/// Replace without reading the previous owner's potentially large or unavailable representations.
public enum PasteboardTransaction {
    public enum Outcome: Equatable {
        case written(changeCount: Int)
        case clipboardChanged
        case writeFailed
    }

    public static func replace(
        _ pasteboard: NSPasteboard,
        with items: [NSPasteboardItem],
        expectedChangeCount: Int? = nil,
        write: (NSPasteboard, [NSPasteboardItem]) -> Bool = { $0.writeObjects($1) }
    ) -> Outcome {
        // A delayed copy must not overwrite a newer one made during encoding or recognition.
        if let expectedChangeCount, pasteboard.changeCount != expectedChangeCount {
            return .clipboardChanged
        }
        let version = pasteboard.clearContents()
        guard pasteboard.changeCount == version else { return .clipboardChanged }
        let written = write(pasteboard, items)
        // Never paste, suppress in history or retry over another owner's clipboard.
        guard pasteboard.changeCount == version else { return .clipboardChanged }
        return written ? .written(changeCount: version) : .writeFailed
    }
}
