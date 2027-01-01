import Foundation

public struct Phrase: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    /// Keep separators as typed so live edits never rewrite the input or move its caret.
    public var searchAliases: String?
    public var content: String
    public var group: String?
    public var isFavorite: Bool
    public var pressEnterAfter: Bool
    public var sortOrder: Int
    public var createdAt: Date
    public var lastUsedAt: Date? {
        didSet { lastUsedAtFraction = Self.fraction(of: lastUsedAt) }
    }
    // Keep the whole-second ISO 8601 field readable by older releases.
    private var lastUsedAtFraction: TimeInterval?

    private static func fraction(of date: Date?) -> TimeInterval? {
        guard let value = date?.timeIntervalSinceReferenceDate else { return nil }
        let part = value - value.rounded(.down)
        return part > 0 && part < 1 ? part : nil
    }

    public var useCount: Int
    /// Values typed into the custom-variable form last time, keyed by variable name.
    public var lastVariables: [String: String]?
    /// Local field names excluded from future form history, even when the user remembers a submission.
    public var neverRememberVariables: [String]?
    /// Optional formatted payloads captured from the pasteboard. Plain `content`
    /// stays the editable fallback.
    public var rtfData: Data? {
        didSet { if rtfData?.isEmpty == true { rtfData = nil } }
    }
    public var imageData: Data? {
        didSet { if imageData?.isEmpty == true { imageData = nil } }
    }

    public init(
        id: UUID = UUID(),
        title: String = "",
        searchAliases: String? = nil,
        content: String = "",
        group: String? = nil,
        isFavorite: Bool = false,
        pressEnterAfter: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil,
        useCount: Int = 0,
        lastVariables: [String: String]? = nil,
        neverRememberVariables: [String]? = nil,
        rtfData: Data? = nil,
        imageData: Data? = nil
    ) {
        self.id = id
        self.title = title
        self.searchAliases = searchAliases
        self.content = content
        self.group = group
        self.isFavorite = isFavorite
        self.pressEnterAfter = pressEnterAfter
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.lastUsedAtFraction = Self.fraction(of: lastUsedAt)
        self.useCount = useCount
        self.neverRememberVariables = neverRememberVariables
        if let neverRememberVariables, let lastVariables {
            let excluded = Set(neverRememberVariables)
            let allowed = lastVariables.filter { !excluded.contains($0.key) }
            self.lastVariables = allowed.isEmpty ? nil : allowed
        } else {
            self.lastVariables = lastVariables
        }
        self.rtfData = rtfData?.isEmpty == false ? rtfData : nil
        self.imageData = imageData?.isEmpty == false ? imageData : nil
    }

    // Decoding stored fields directly bypasses property observers on legacy empty payloads.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        var lastUse = try values.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        if let date = lastUse, Self.fraction(of: date) == nil,
            let fraction = try? values.decode(TimeInterval.self, forKey: .lastUsedAtFraction),
            fraction > 0, fraction < 1
        {
            let precise = date.addingTimeInterval(fraction)
            if precise < date.addingTimeInterval(1) { lastUse = precise }
        }
        try self.init(
            id: values.decode(UUID.self, forKey: .id),
            title: values.decode(String.self, forKey: .title),
            searchAliases: values.decodeIfPresent(String.self, forKey: .searchAliases),
            content: values.decode(String.self, forKey: .content),
            group: values.decodeIfPresent(String.self, forKey: .group),
            isFavorite: values.decode(Bool.self, forKey: .isFavorite),
            pressEnterAfter: values.decode(Bool.self, forKey: .pressEnterAfter),
            sortOrder: values.decode(Int.self, forKey: .sortOrder),
            createdAt: values.decode(Date.self, forKey: .createdAt),
            lastUsedAt: lastUse,
            useCount: values.decode(Int.self, forKey: .useCount),
            lastVariables: values.decodeIfPresent([String: String].self, forKey: .lastVariables),
            neverRememberVariables: values.decodeIfPresent([String].self, forKey: .neverRememberVariables),
            rtfData: values.decodeIfPresent(Data.self, forKey: .rtfData),
            imageData: values.decodeIfPresent(Data.self, forKey: .imageData)
        )
    }

    public var sharingCopy: Phrase {
        var copy = self
        copy.lastVariables = nil
        copy.neverRememberVariables = nil
        copy.lastUsedAt = nil
        copy.useCount = 0
        copy.isFavorite = false
        copy.pressEnterAfter = false
        return copy
    }

    /// An untitled phrase uses a short preview without an ellipsis.
    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if content.isEmpty {
            if imageData != nil { return "（图片短语）" }
            if rtfData != nil { return "（富文本短语）" }
            return "（空短语）"
        }
        return TextPreview.singleLine(content, limit: 20, truncationMarker: "")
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
