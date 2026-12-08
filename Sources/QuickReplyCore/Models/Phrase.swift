import Foundation

public struct Phrase: Identifiable, Codable, Equatable, Hashable {
    public var id: UUID
    public var title: String
    public var content: String
    public var group: String?
    public var isFavorite: Bool
    public var pressEnterAfter: Bool
    public var sortOrder: Int
    public var createdAt: Date
    public var lastUsedAt: Date?
    public var useCount: Int

    public init(
        id: UUID = UUID(),
        title: String = "",
        content: String = "",
        group: String? = nil,
        isFavorite: Bool = false,
        pressEnterAfter: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil,
        useCount: Int = 0
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.group = group
        self.isFavorite = isFavorite
        self.pressEnterAfter = pressEnterAfter
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
    }

    /// Title for display; falls back to the first line of content.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let oneLine = content.replacingOccurrences(of: "\n", with: " ")
        let prefix = String(oneLine.prefix(20))
        return prefix.isEmpty ? "（空短语）" : prefix
    }
}
