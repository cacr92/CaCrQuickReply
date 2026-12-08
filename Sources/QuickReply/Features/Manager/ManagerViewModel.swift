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
    @Published var searchText = "" { didSet { visibleCache = nil } }
    @Published var filter: ManagerFilter = .all { didSet { visibleCache = nil } }
    @Published var selectedId: UUID?
    @Published var editing: Phrase? {
        // Edits persist immediately, so closing the window can never lose a draft.
        didSet { persistDraftIfNeeded() }
    }
    @Published var statusMessage = ""

    let store: PhraseStore
    private let settings: SettingsStore
    private var cancellables = Set<AnyCancellable>()
    // The view reads `visiblePhrases` several times per render (list, empty
    // state, count); cache the filtered/sorted result until something changes.
    private var visibleCache: [Phrase]?

    init(store: PhraseStore, settings: SettingsStore) {
        self.store = store
        self.settings = settings
        // Keep the list in sync with store mutations (drag reorder, delete, …).
        store.objectWillChange
            .sink { [weak self] _ in
                self?.visibleCache = nil
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
            .store(in: &cancellables)
    }

    var groups: [String] { store.groups }

    var visiblePhrases: [Phrase] {
        if let visibleCache { return visibleCache }
        let phrases = makeVisiblePhrases()
        visibleCache = phrases
        return phrases
    }

    private func makeVisiblePhrases() -> [Phrase] {
        var result: [Phrase]
        switch filter {
        case .all:
            result = store.sortedPhrases()
        case .favorites:
            result = store.sortedPhrases().filter(\.isFavorite)
        case .group(let group):
            result = store.sortedPhrases().filter { ($0.group ?? "") == group }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return result }
        return
            result
            .compactMap { phrase -> (Phrase, Int)? in
                guard let score = FuzzySearch.score(query: query, phrase: phrase) else { return nil }
                return (phrase, score)
            }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                return a.0.sortOrder < b.0.sortOrder
            }
            .map(\.0)
    }

    func count(for filter: ManagerFilter) -> Int {
        switch filter {
        case .all:
            return store.phrases.count
        case .favorites:
            return store.phrases.filter(\.isFavorite).count
        case .group(let group):
            return store.phrases.filter { ($0.group ?? "") == group }.count
        }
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
        if let first = visiblePhrases.first {
            selectedId = first.id
            editing = first
        }
    }

    func select(id: UUID) {
        commitDraft()
        guard let phrase = store.phrase(id: id) else { return }
        filter = .all
        searchText = ""
        selectedId = phrase.id
        editing = phrase
        statusMessage = ""
    }

    func commitDraft() {
        persistDraftIfNeeded()
    }

    /// Explicit save for the toolbar button; edits already persist on change,
    /// so this only rewrites the file and confirms.
    func save() {
        commitDraft()
        store.save()
        statusMessage = "已保存"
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

    /// Copies a phrase (with its group and Enter setting) and selects the copy.
    @discardableResult
    func duplicate(id: UUID) -> UUID? {
        commitDraft()
        guard var copy = store.phrase(id: id) else { return nil }
        let baseTitle = copy.displayTitle
        copy.id = UUID()
        copy.title = "\(baseTitle) 副本"
        copy.createdAt = Date()
        copy.lastUsedAt = nil
        copy.useCount = 0
        copy.isFavorite = false
        copy.sortOrder = 0
        store.add(copy)
        selectedId = copy.id
        editing = store.phrase(id: copy.id)
        statusMessage = "已创建副本"
        return copy.id
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        let visible = visiblePhrases.map(\.id)
        store.move(fromOffsets: fromOffsets, toOffset: toOffset, within: visible)
    }

    private var currentGroupName: String? {
        if case .group(let group) = filter { return group }
        return nil
    }

    private func persistDraftIfNeeded() {
        guard let draft = editing, let stored = store.phrase(id: draft.id) else { return }
        // Only the editable fields belong to the draft; writing the whole phrase
        // would restore a stale sortOrder/isFavorite after a drag reorder or a
        // toolbar toggle.
        var merged = stored
        merged.title = draft.title
        merged.content = draft.content
        merged.group = draft.group
        merged.pressEnterAfter = draft.pressEnterAfter
        guard merged != stored else { return }
        store.update(merged)
    }

    // MARK: - Import / Export (callers own the file dialogs)

    @discardableResult
    func importFile(at url: URL) -> Bool {
        do {
            let data = try Data(contentsOf: url)
            switch url.pathExtension.lowercased() {
            case "json":
                let added = try store.importJSON(data)
                statusMessage = "已导入 \(added) 条短语"
            case "xlsx":
                let result = try ExcelImporter.parse(data: data)
                let summary = store.importUnique(result.phrases)
                statusMessage = importStatus(added: summary.added, skipped: summary.skipped)
            case "xls":
                statusMessage = "暂不支持旧版 .xls，请在 Excel 中另存为 .xlsx"
                return false
            default:
                let added = store.importLines(String(decoding: data, as: UTF8.self))
                statusMessage = "已导入 \(added) 条短语"
            }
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

    private func importStatus(added: Int, skipped: Int) -> String {
        if added == 0 && skipped > 0 { return "没有新增短语（\(skipped) 条已存在）" }
        if skipped > 0 { return "已导入 \(added) 条短语，跳过 \(skipped) 条重复" }
        return "已导入 \(added) 条短语"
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
}
