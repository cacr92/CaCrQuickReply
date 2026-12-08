import Combine
import Foundation
import QuickReplyCore
import SwiftUI

enum PeekFilter: Hashable {
    case all
    case favorites
    case recent
    case clipboard
    case group(String)
}

enum PeekEntry: Identifiable {
    case phrase(Phrase)
    case clipboard(String)

    var id: String {
        switch self {
        case .phrase(let phrase): return "p-\(phrase.id.uuidString)"
        case .clipboard(let text): return "c-\(text.hashValue)"
        }
    }
}

final class PeekViewModel: ObservableObject {
    @Published var searchText = "" { didSet { selectionIndex = 0 } }
    @Published var filter: PeekFilter = .all { didSet { selectionIndex = 0 } }
    @Published var selectionIndex = 0

    let store: PhraseStore
    let history: ClipboardHistory
    var onFill: ((PeekEntry) -> Void)?
    private var cancellables = Set<AnyCancellable>()

    init(store: PhraseStore, history: ClipboardHistory) {
        self.store = store
        self.history = history
        // Keep the open panel in sync with store mutations.
        store.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
    }

    var groups: [String] { store.groups }

    var entries: [PeekEntry] {
        if filter == .clipboard {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return history.items
                .filter { query.isEmpty || $0.lowercased().contains(query) }
                .map { .clipboard($0) }
        }

        var candidates: [Phrase]
        switch filter {
        case .favorites:
            candidates = store.sortedPhrases().filter(\.isFavorite)
        case .recent:
            candidates = store.sortedPhrases().filter { $0.lastUsedAt != nil }
        case .group(let group):
            candidates = store.sortedPhrases().filter { ($0.group ?? "") == group }
        default:
            candidates = store.sortedPhrases()
        }

        // Default ordering: favorites first, then recently used.
        candidates.sort { a, b in
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            let aUsed = a.lastUsedAt ?? .distantPast
            let bUsed = b.lastUsedAt ?? .distantPast
            if aUsed != bUsed { return aUsed > bUsed }
            if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
            return a.createdAt < b.createdAt
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            candidates =
                candidates
                .compactMap { phrase -> (Phrase, Int)? in
                    guard let score = FuzzySearch.score(query: query, phrase: phrase) else { return nil }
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

    func confirmSelection() {
        let entries = entries
        guard entries.indices.contains(selectionIndex) else { return }
        onFill?(entries[selectionIndex])
    }

    func reset() {
        searchText = ""
        filter = .all
        selectionIndex = 0
    }
}
