import Combine
import Foundation
import QuickReplyCore
import SwiftUI

enum PeekFilter: Hashable {
    case all
    case favorites
    case recent
    case clipboard
    case ungrouped
    case group(String)
}

enum PeekEntry: Identifiable {
    case phrase(Phrase)
    case clipboard(String)

    var id: String {
        switch self {
        case .phrase(let phrase): return "p-\(phrase.id.uuidString)"
        // ClipboardHistory dedupes, so the text itself is a stable unique key.
        case .clipboard(let text): return "c-\(text)"
        }
    }

    var phraseValue: Phrase? {
        if case .phrase(let phrase) = self { return phrase }
        return nil
    }
}

final class PeekViewModel: ObservableObject {
    @Published var searchText = "" { didSet { selectionIndex = 0 } }
    @Published var filter: PeekFilter = .all { didSet { selectionIndex = 0 } }
    @Published var selectionIndex = 0

    enum EscapeAction: Equatable {
        case clearSearch
        case clearFilter
        case close
    }

    /// Esc clears the search first, then the filter, and only then closes.
    var escapeAction: EscapeAction {
        if !searchText.isEmpty { return .clearSearch }
        if filter != .all { return .clearFilter }
        return .close
    }

    let store: PhraseStore
    let history: ClipboardHistory

    /// Supplies the entry to fill and an optional override for "press Enter after"
    /// (`nil` keeps the phrase's own setting).
    var onFill: ((PeekEntry, Bool?) -> Void)?
    var onOpenManager: (() -> Void)?
    var onEditPhrase: ((UUID) -> Void)?
    /// Saves clipboard text (or a fresh search term) as a new phrase and opens
    /// the manager for editing.
    var onCreatePhrase: ((String) -> Void)?

    private var cancellables = Set<AnyCancellable>()
    // The view reads `entries` several times per render; recomputing the
    // filtered, sorted list for each access is the hot path while typing.
    private var entriesCache: (searchText: String, filter: PeekFilter, entries: [PeekEntry])?

    init(store: PhraseStore, history: ClipboardHistory) {
        self.store = store
        self.history = history
        // Keep the open panel in sync with store mutations.
        store.objectWillChange
            .sink { [weak self] _ in
                self?.entriesCache = nil
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
        history.objectWillChange
            .sink { [weak self] _ in
                self?.entriesCache = nil
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
    }

    var groups: [String] { store.groups }

    var ungroupedCount: Int {
        store.phrases.filter {
            ($0.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.count
    }

    var entries: [PeekEntry] {
        if let cache = entriesCache, cache.searchText == searchText, cache.filter == filter {
            return cache.entries
        }
        let entries = makeEntries()
        entriesCache = (searchText, filter, entries)
        return entries
    }

    /// Clipboard entries can be arbitrarily large. Search still uses the full
    /// text, but the row and its tooltip only build a bounded preview.
    static func clipboardPreview(_ text: String, limit: Int = 220) -> String {
        let prefix = text.prefix(limit)
        let singleLine = String(prefix).replacingOccurrences(of: "\n", with: " ")
        return prefix.endIndex == text.endIndex ? singleLine : singleLine + "…"
    }

    private func makeEntries() -> [PeekEntry] {
        if filter == .clipboard {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return history.items
                .filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
                .map { .clipboard($0) }
        }

        var candidates: [Phrase]
        switch filter {
        case .favorites:
            candidates = store.phrases.filter(\.isFavorite)
        case .recent:
            candidates = store.phrases.filter { $0.lastUsedAt != nil }
        case .ungrouped:
            candidates = store.phrases.filter {
                ($0.group ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        case .group(let group):
            let target = PhraseStore.normalizedGroup(group)
            candidates = store.phrases.filter { PhraseStore.normalizedGroup($0.group) == target }
        case .all, .clipboard:
            candidates = store.phrases
        }

        // Default ordering: favorites first, then recently used, then most used.
        candidates.sort { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            let aUsed = a.lastUsedAt ?? .distantPast
            let bUsed = b.lastUsedAt ?? .distantPast
            if aUsed != bUsed { return aUsed > bUsed }
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.createdAt < b.createdAt
        }

        if let query = FuzzySearch.prepare(searchText) {
            candidates =
                candidates
                .compactMap { phrase -> (Phrase, Int)? in
                    guard let score = FuzzySearch.score(query, phrase: phrase) else { return nil }
                    return (phrase, score)
                }
                .sorted { a, b in
                    if a.1 != b.1 { return a.1 > b.1 }
                    if a.0.isFavorite != b.0.isFavorite { return a.0.isFavorite }
                    return (a.0.lastUsedAt ?? .distantPast) > (b.0.lastUsedAt ?? .distantPast)
                }
                .map(\.0)
        }

        if case .recent = filter {
            candidates.sort { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        }
        return candidates.map { .phrase($0) }
    }

    func moveSelection(_ delta: Int) {
        let count = entries.count
        guard count > 0 else { return }
        selectionIndex = min(max(selectionIndex + delta, 0), count - 1)
    }

    func confirmSelection(pressEnterOverride: Bool? = nil) {
        let entries = entries
        guard entries.indices.contains(selectionIndex) else { return }
        onFill?(entries[selectionIndex], pressEnterOverride)
    }

    /// Fills the entry at `index` directly (⌘1–⌘9).
    func activate(_ index: Int) {
        let entries = entries
        guard entries.indices.contains(index) else { return }
        selectionIndex = index
        onFill?(entries[index], nil)
    }

    func toggleFavorite(_ entry: PeekEntry) {
        guard case .phrase(let phrase) = entry else { return }
        store.toggleFavorite(id: phrase.id)
    }

    func removeClipboardItem(_ text: String) {
        history.remove(text)
        clampSelection()
    }

    func saveClipboardAsPhrase(_ text: String) {
        onCreatePhrase?(text)
    }

    /// Creates a phrase from the current search term (shown when nothing matches).
    func createPhraseFromSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        onCreatePhrase?(query)
    }

    func clearClipboardHistory() {
        history.clear()
        selectionIndex = 0
    }

    func reset() {
        searchText = ""
        filter = .all
        selectionIndex = 0
    }

    private func clampSelection() {
        let count = entries.count
        selectionIndex = count == 0 ? 0 : min(selectionIndex, count - 1)
    }
}
