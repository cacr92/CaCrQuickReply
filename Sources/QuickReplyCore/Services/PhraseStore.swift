import Combine
import Foundation

public struct ImportSummary: Equatable {
    public let added: Int
    public let skipped: Int

    public init(added: Int, skipped: Int) {
        self.added = added
        self.skipped = skipped
    }
}

public final class PhraseStore: ObservableObject {
    @Published public private(set) var phrases: [Phrase] = []

    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        load()
    }

    public static func defaultFileURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        let fm = FileManager.default
        // XCUITest runs a separate build; this keeps its data out of the real folder.
        let dir: URL
        if let override = environment["QUICKREPLY_SUPPORT_DIR"], !override.isEmpty {
            dir = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = base.appendingPathComponent("com.cacr92.quickreply", isDirectory: true)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("phrases.json")
    }

    // MARK: - Queries

    public var groups: [String] {
        Array(
            Set(
                phrases.compactMap { phrase -> String? in
                    let group = phrase.group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    return group.isEmpty ? nil : group
                })
        ).sorted()
    }

    public func sortedPhrases() -> [Phrase] {
        phrases.sorted { a, b in
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.createdAt < b.createdAt
        }
    }

    public func phrase(id: UUID) -> Phrase? {
        phrases.first { $0.id == id }
    }

    // MARK: - CRUD

    public func add(_ phrase: Phrase) {
        var phrase = phrase
        if phrase.sortOrder == 0 {
            phrase.sortOrder = (phrases.map(\.sortOrder).max() ?? 0) + 1
        }
        phrases.append(phrase)
        save()
    }

    @discardableResult
    public func addNew(
        title: String = "",
        content: String = "",
        group: String? = nil,
        pressEnterAfter: Bool = false
    ) -> Phrase {
        var phrase = Phrase(title: title, content: content, group: group, pressEnterAfter: pressEnterAfter)
        phrase.sortOrder = (phrases.map(\.sortOrder).max() ?? 0) + 1
        phrases.append(phrase)
        save()
        return phrase
    }

    public func update(_ phrase: Phrase) {
        guard let index = phrases.firstIndex(where: { $0.id == phrase.id }) else { return }
        phrases[index] = phrase
        save()
    }

    public func delete(id: UUID) {
        phrases.removeAll { $0.id == id }
        save()
    }

    public func toggleFavorite(id: UUID) {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[index].isFavorite.toggle()
        save()
    }

    public func touch(id: UUID) {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[index].lastUsedAt = Date()
        phrases[index].useCount += 1
        save()
    }

    // MARK: - Ordering

    /// Reorders the visible subset and rewrites the global order around it.
    /// onMove semantics: `toOffset` is the index in the original array.
    public func move(fromOffsets: IndexSet, toOffset: Int, within visibleIds: [UUID]) {
        guard !visibleIds.isEmpty else { return }

        let reordered = Self.reordering(visibleIds, fromOffsets: fromOffsets, toOffset: toOffset)

        var global = sortedPhrases().map(\.id)
        let visibleSet = Set(visibleIds)
        var iterator = reordered.makeIterator()
        for index in global.indices where visibleSet.contains(global[index]) {
            if let next = iterator.next() { global[index] = next }
        }
        for (order, id) in global.enumerated() {
            if let index = phrases.firstIndex(where: { $0.id == id }) {
                phrases[index].sortOrder = order
            }
        }
        save()
    }

    static func reordering<T>(_ array: [T], fromOffsets: IndexSet, toOffset: Int) -> [T] {
        var result = array
        let moving = fromOffsets.sorted().map { result[$0] }
        for index in fromOffsets.sorted(by: >) {
            result.remove(at: index)
        }
        let adjusted = toOffset - fromOffsets.filter { $0 < toOffset }.count
        result.insert(contentsOf: moving, at: max(0, min(adjusted, result.count)))
        return result
    }

    // MARK: - Import / Export

    public func exportJSON() throws -> Data {
        try Self.encoder.encode(sortedPhrases())
    }

    @discardableResult
    public func importJSON(_ data: Data) throws -> Int {
        let imported = try Self.decoder.decode([Phrase].self, from: data)
        var existing = Set(phrases.map(\.id))
        var maxOrder = phrases.map(\.sortOrder).max() ?? 0
        var added = 0
        for var phrase in imported where !existing.contains(phrase.id) {
            maxOrder += 1
            phrase.sortOrder = maxOrder
            phrases.append(phrase)
            existing.insert(phrase.id)
            added += 1
        }
        if added > 0 { save() }
        return added
    }

    @discardableResult
    public func importLines(_ text: String) -> Int {
        var maxOrder = phrases.map(\.sortOrder).max() ?? 0
        var added = 0
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            maxOrder += 1
            var phrase = Phrase(content: trimmed)
            phrase.sortOrder = maxOrder
            phrases.append(phrase)
            added += 1
        }
        if added > 0 { save() }
        return added
    }

    /// Appends phrases that are not already present (title + content + group),
    /// so importing the same Excel export twice doesn't create duplicates.
    @discardableResult
    public func importUnique(_ newPhrases: [Phrase]) -> ImportSummary {
        var keys = Set(phrases.map(Self.identityKey))
        var maxOrder = phrases.map(\.sortOrder).max() ?? 0
        var added = 0
        var skipped = 0
        for var phrase in newPhrases {
            let key = Self.identityKey(phrase)
            guard !keys.contains(key) else {
                skipped += 1
                continue
            }
            keys.insert(key)
            maxOrder += 1
            phrase.sortOrder = maxOrder
            phrases.append(phrase)
            added += 1
        }
        if added > 0 { save() }
        return ImportSummary(added: added, skipped: skipped)
    }

    private static func identityKey(_ phrase: Phrase) -> String {
        let title = phrase.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let group = (phrase.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(title)\u{1F}\(phrase.content)\u{1F}\(group)"
    }

    // MARK: - Persistence

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: fileURL.path) else {
            seed()
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            phrases = try Self.decoder.decode([Phrase].self, from: data)
        } catch {
            // Keep the unreadable file for manual recovery, then start fresh.
            let backup = fileURL.appendingPathExtension("corrupt")
            try? fm.removeItem(at: backup)
            try? fm.moveItem(at: fileURL, to: backup)
            seed()
        }
    }

    private func seed() {
        let now = Date()
        phrases = [
            Phrase(
                title: "问候开场", content: "您好，请问有什么可以帮您？", group: "常用", isFavorite: true, sortOrder: 1, createdAt: now),
            Phrase(title: "稍后回复", content: "收到，我稍后回复您。", group: "常用", sortOrder: 2, createdAt: now),
            Phrase(title: "带日期", content: "{date} 您好，您的需求已记录。", group: "常用", sortOrder: 3, createdAt: now),
        ]
        save()
    }

    public func save() {
        do {
            let data = try Self.encoder.encode(phrases)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("PhraseStore save failed: \(error)")
        }
    }
}
