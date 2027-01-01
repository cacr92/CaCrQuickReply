import Foundation

public struct ApplicationRule: Codable, Equatable, Sendable {
    public enum ReturnPolicy: String, Codable, CaseIterable, Sendable {
        case inherit
        case never
        case verifiedFocus
    }

    public var preferredGroup: String?
    public var preferredPhraseID: UUID?
    public var returnPolicy: ReturnPolicy = .inherit
    public var blockShortcuts = false
    public var excludeFromHistory = false

    public init() {}

    public func priority(of phrase: Phrase) -> Int {
        if phrase.id == preferredPhraseID { return 2 }
        if let preferredGroup, PhraseStore.normalizedGroup(phrase.group) == preferredGroup { return 1 }
        return 0
    }

    public func allowsReturn(requested: Bool, hasFocus: Bool) -> Bool {
        guard requested else { return false }
        switch returnPolicy {
        case .inherit: return true
        case .never: return false
        case .verifiedFocus: return hasFocus
        }
    }
}
