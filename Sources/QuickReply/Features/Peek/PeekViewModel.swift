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

/// One chip in the peek panel's filter bar. `key` is the stable identity used
/// for the user-defined chip order, so it must not depend on display text.
struct PeekFilterChip: Identifiable, Equatable {
    let key: String
    let title: String
    let icon: String
    let filter: PeekFilter

    var id: String { key }
}

enum PeekEntry {
    case phrase(Phrase)
    case clipboard(String)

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
    let settings: SettingsStore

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

    init(store: PhraseStore, history: ClipboardHistory, settings: SettingsStore) {
        self.store = store
        self.history = history
        self.settings = settings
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
        settings.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
    }

    var groups: [String] { store.groups }

    var ungroupedCount: Int {
        store.phrases.filter { PhraseStore.isUngrouped($0.group) }.count
    }

    /// Chips in display order: the user's saved order first, then anything new
    /// (freshly created groups) in the default order. With no saved order the
    /// default puts the user's groups ahead of the built-in filters.
    var filterChips: [PeekFilterChip] {
        var chips = [
            PeekFilterChip(key: "all", title: "全部", icon: "square.grid.2x2", filter: .all)
        ]
        chips += groups.map {
            PeekFilterChip(key: "group:\($0)", title: $0, icon: "folder", filter: .group($0))
        }
        if ungroupedCount > 0 {
            chips.append(
                PeekFilterChip(key: "ungrouped", title: "未分组", icon: "tray", filter: .ungrouped))
        }
        chips += [
            PeekFilterChip(key: "favorites", title: "收藏", icon: "star", filter: .favorites),
            PeekFilterChip(key: "recent", title: "最近", icon: "clock", filter: .recent),
            PeekFilterChip(
                key: "clipboard", title: "剪贴板", icon: "doc.on.clipboard", filter: .clipboard),
        ]

        let saved = settings.peekFilterOrder
        guard !saved.isEmpty else { return chips }
        var rank: [String: Int] = [:]
        for (index, key) in saved.enumerated() where rank[key] == nil { rank[key] = index }
        return chips.enumerated()
            .sorted { a, b in
                let rankA = rank[a.element.key] ?? Int.max
                let rankB = rank[b.element.key] ?? Int.max
                return rankA == rankB ? a.offset < b.offset : rankA < rankB
            }
            .map(\.element)
    }

    /// Moves `key` into the target chip's slot: dragging forward lands after
    /// the target and dragging backward lands before it, so every position
    /// (including both ends) is reachable.
    @discardableResult
    func moveFilterChip(_ key: String, to targetKey: String) -> Bool {
        var keys = filterChips.map(\.key)
        guard key != targetKey,
            let from = keys.firstIndex(of: key),
            let to = keys.firstIndex(of: targetKey)
        else { return false }
        keys.remove(at: from)
        keys.insert(key, at: to)
        settings.peekFilterOrder = keys
        return true
    }

    @discardableResult
    func moveFilterChip(_ key: String, by offset: Int) -> Bool {
        var keys = filterChips.map(\.key)
        guard let index = keys.firstIndex(of: key) else { return false }
        let target = index + offset
        guard keys.indices.contains(target) else { return false }
        keys.swapAt(index, target)
        settings.peekFilterOrder = keys
        return true
    }

    func canMoveFilterChip(_ key: String, by offset: Int) -> Bool {
        let keys = filterChips.map(\.key)
        guard let index = keys.firstIndex(of: key) else { return false }
        return keys.indices.contains(index + offset)
    }

    var entries: [PeekEntry] {
        if let cache = entriesCache, cache.searchText == searchText, cache.filter == filter {
            return cache.entries
        }
        let entries = makeEntries()
        entriesCache = (searchText, filter, entries)
        return entries
    }

    /// Clipboard entries can be arbitrarily large, so both the row/tooltip and
    /// the search scan are bounded; see `FuzzySearch.maximumSearchLength`.
    static func clipboardPreview(_ text: String, limit: Int = 220) -> String {
        TextPreview.singleLine(text, limit: limit)
    }

    private func makeEntries() -> [PeekEntry] {
        if filter == .clipboard {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            return history.items
                // Non-localized range avoids locale-aware comparison; the
                // prefix keeps a 50 x 1 MB history from stalling each keystroke.
                .filter {
                    query.isEmpty
                        || $0.prefix(FuzzySearch.maximumSearchLength)
                            .range(of: query, options: .caseInsensitive) != nil
                }
                .map { .clipboard($0) }
        }

        var candidates: [Phrase]
        switch filter {
        case .favorites:
            candidates = store.phrases.filter(\.isFavorite)
        case .recent:
            candidates = store.phrases.filter { $0.lastUsedAt != nil }
        case .ungrouped:
            candidates = store.phrases.filter { PhraseStore.isUngrouped($0.group) }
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
            return PhraseStore.isOrderedBefore(a, b)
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
        // In the favorites filter the row disappears; leaving the index past
        // the end would make Return silently do nothing.
        clampSelection()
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
