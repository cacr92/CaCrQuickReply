import Foundation
import Testing

@testable import QuickReply

struct AutomationTests {
    @Test func parsesFillURL() {
        let id = UUID()
        let url = URL(string: "quickreply://fill?id=\(id.uuidString)")!
        #expect(QuickReplyURL.parse(url) == .fill(id))
    }

    @Test func parsesSearchURLIncludingEmptyQuery() {
        #expect(
            QuickReplyURL.parse(URL(string: "quickreply://search?q=nihao")!) == .search("nihao"))
        #expect(QuickReplyURL.parse(URL(string: "quickreply://search")!) == .search(""))
    }

    @Test func rejectsUnknownSchemeHostAndBadUUID() {
        #expect(
            QuickReplyURL.parse(URL(string: "https://example.com/fill?id=\(UUID().uuidString)")!) == nil)
        #expect(QuickReplyURL.parse(URL(string: "quickreply://unknown")!) == nil)
        #expect(QuickReplyURL.parse(URL(string: "quickreply://fill?id=not-a-uuid")!) == nil)
    }

    @Test func acceptsPathStyleAction() {
        let id = UUID()
        let url = URL(string: "quickreply:///fill?id=\(id.uuidString)")!
        #expect(QuickReplyURL.parse(url) == .fill(id))
    }
}
