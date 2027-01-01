import Foundation
import QuickReplyCore
import Testing

struct ApplicationRuleTests {
    @Test func recommendationsOnlyPromoteExplicitMatches() throws {
        let other = Phrase(content: "其他")
        let group = Phrase(content: "分组", group: " 客服 ")
        let first = Phrase(content: "常用", group: "签名")
        var rule = ApplicationRule()
        #expect(rule.priority(of: other) == 0)
        rule.preferredGroup = "客服"
        rule.preferredPhraseID = first.id
        #expect(rule.priority(of: first) > rule.priority(of: group))
        #expect(rule.priority(of: group) > rule.priority(of: other))
        #expect(try JSONDecoder().decode(ApplicationRule.self, from: JSONEncoder().encode(rule)) == rule)
    }

    @Test(arguments: ApplicationRule.ReturnPolicy.allCases)
    func policiesNeverEnableSending(_ policy: ApplicationRule.ReturnPolicy) {
        var rule = ApplicationRule()
        rule.returnPolicy = policy
        #expect(!rule.allowsReturn(requested: false, hasFocus: true))
        #expect(rule.allowsReturn(requested: true, hasFocus: false) == (policy == .inherit))
        #expect(rule.allowsReturn(requested: true, hasFocus: true) == (policy != .never))
    }
}
