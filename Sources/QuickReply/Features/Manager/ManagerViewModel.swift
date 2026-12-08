import Combine
import Foundation
import QuickReplyCore
import SwiftUI

enum ManagerFilter: Hashable {
    case all
    case favorites
    case group(String)
}

final class ManagerViewModel: ObservableObject {
    @Published var searchText = ""
    @Published var filter: ManagerFilter = .all
    @Published var selectedId: UUID?
    @Published var editing: Phrase?
    @Published var statusMessage = ""

    let store: PhraseStore
    private let settings: SettingsStore
    private var cancellables = Set<AnyCancellable>()

    init(store: PhraseStore, settings: SettingsStore) {
        self.store = store
        self.settings = settings
        // Keep the list in sync with store mutations (drag reorder, delete, …).
        store.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
    }

    var groups: [String] { store.groups }

    var visiblePhrases: [Phrase] {
        var result: [Phrase]
        switch filter {
        case .all:
            result = store.sortedPhrases()
        case .favorites:
            result = store.sortedPhrases().filter(\.isFavorite)
        case .group(let group):
            result = store.sortedPhrases().filter { ($0.group ?? "") == group }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            result = result.filter { phrase in
                phrase.title.lowercased().contains(query)
                    || phrase.content.lowercased().contains(query)
                    || (phrase.group ?? "").lowercased().contains(query)
            }
        }
        return result
    }

    // MARK: - Selection & editing

    func selectionChanged(to id: UUID?) {
        commitDraft()
        editing = id.flatMap { store.phrase(id: $0) }
        statusMessage = ""
    }

    func switchFilter(_ newFilter: ManagerFilter) {
        commitDraft()
        filter = newFilter
        selectedId = nil
        editing = nil
    }

    func commitDraft() {
        guard let editing else { return }
        store.update(editing)
    }

    func newPhrase() {
        commitDraft()
        let phrase = store.addNew(
            group: currentGroupName,
            pressEnterAfter: settings.pressEnterByDefault
        )
        selectedId = phrase.id
        editing = phrase
        statusMessage = ""
    }

    func delete(id: UUID) {
        store.delete(id: id)
        if selectedId == id {
            editing = nil
            selectedId = nil
        }
        statusMessage = "已删除"
    }

    func toggleFavorite(_ id: UUID) {
        store.toggleFavorite(id: id)
        if editing?.id == id {
            editing = store.phrase(id: id)
        }
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        let visible = visiblePhrases.map(\.id)
        store.move(fromOffsets: fromOffsets, toOffset: toOffset, within: visible)
    }

    private var currentGroupName: String? {
        if case .group(let group) = filter { return group }
        return nil
    }

    // MARK: - Import / Export (callers own the file dialogs)

    @discardableResult
    func importFile(at url: URL) -> Bool {
        do {
            let data = try Data(contentsOf: url)
            let added: Int
            if url.pathExtension.lowercased() == "json" {
                added = try store.importJSON(data)
            } else {
                added = store.importLines(String(decoding: data, as: UTF8.self))
            }
            statusMessage = "已导入 \(added) 条短语"
            return true
        } catch {
            statusMessage = "导入失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func exportFile(to url: URL) -> Bool {
        do {
            let data = try store.exportJSON()
            try data.write(to: url, options: .atomic)
            statusMessage = "已导出到 \(url.lastPathComponent)"
            return true
        } catch {
            statusMessage = "导出失败：\(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Draft bindings

    var titleBinding: Binding<String> {
        Binding(get: { self.editing?.title ?? "" }, set: { self.editing?.title = $0 })
    }

    var contentBinding: Binding<String> {
        Binding(get: { self.editing?.content ?? "" }, set: { self.editing?.content = $0 })
    }

    var groupBinding: Binding<String> {
        Binding(
            get: { self.editing?.group ?? "" },
            set: { self.editing?.group = $0.isEmpty ? nil : $0 }
        )
    }

    var pressEnterBinding: Binding<Bool> {
        Binding(get: { self.editing?.pressEnterAfter ?? false }, set: { self.editing?.pressEnterAfter = $0 })
    }

    var favoriteBinding: Binding<Bool> {
        Binding(get: { self.editing?.isFavorite ?? false }, set: { self.editing?.isFavorite = $0 })
    }
}
