import Foundation

public struct Phrase: Identifiable, Codable, Equatable, Hashable, Sendable {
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
    /// Values typed into the custom-variable form last time, keyed by variable name.
    public var lastVariables: [String: String]?
    /// Optional formatted payloads captured from the pasteboard. Plain `content`
    /// stays the editable fallback.
    public var rtfData: Data?
    public var imageData: Data?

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
        useCount: Int = 0,
        lastVariables: [String: String]? = nil,
        rtfData: Data? = nil,
        imageData: Data? = nil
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
        self.lastVariables = lastVariables
        self.rtfData = rtfData
        self.imageData = imageData
    }

    /// Title for display; falls back to the first line of content.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if content.isEmpty {
            if imageData != nil { return "（图片短语）" }
            if rtfData != nil { return "（富文本短语）" }
            return "（空短语）"
        }
        // Bound before replacing newlines so a huge paste is not copied whole.
        let prefix =
            String(content.prefix(20))
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return prefix.isEmpty ? "（空短语）" : prefix
    }

    public var hasAttachments: Bool { rtfData != nil || imageData != nil }

    /// Text to show in list rows; image-only phrases get a readable placeholder.
    public var displayContent: String {
        if content.isEmpty {
            if imageData != nil { return "（图片）" }
            if rtfData != nil { return "（富文本）" }
        }
        return content
    }
}
