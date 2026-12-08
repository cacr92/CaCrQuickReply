import AppKit
import Testing

@testable import QuickReply

@MainActor
struct ClipboardHistoryTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("com.cacr92.quickreply.tests.\(UUID().uuidString)"))
    }

    @Test func recordsNewStringsNewestFirst() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString("A", forType: .string)
        history.refresh()
        #expect(history.items == ["A"])

        pasteboard.clearContents()
        pasteboard.setString("B", forType: .string)
        history.refresh()
        #expect(history.items == ["B", "A"])
    }

    @Test func dedupesExistingEntries() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)
        for text in ["A", "B"] {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            history.refresh()
        }

        pasteboard.clearContents()
        pasteboard.setString("A", forType: .string)
        history.refresh()
        #expect(history.items == ["A", "B"])
    }

    @Test func suppressionIgnoresChanges() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)
        history.suppress(for: 60)

        pasteboard.clearContents()
        pasteboard.setString("被抑制", forType: .string)
        history.refresh()

        #expect(history.items.isEmpty)
    }

    @Test func ignoresEmptyStrings() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        pasteboard.clearContents()
        history.refresh()

        #expect(history.items.isEmpty)
    }

    @Test func capsHistoryAtFiftyItems() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)

        for index in 0..<55 {
            pasteboard.clearContents()
            pasteboard.setString("item-\(index)", forType: .string)
            history.refresh()
        }

        #expect(history.items.count == 50)
        #expect(history.items.first == "item-54")
        #expect(history.items.last == "item-5")
    }

    @Test func removeAndClear() {
        let pasteboard = makePasteboard()
        let history = ClipboardHistory(pasteboard: pasteboard)
        for text in ["A", "B"] {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            history.refresh()
        }

        history.remove("A")
        #expect(history.items == ["B"])

        history.clear()
        #expect(history.items.isEmpty)
    }
}
