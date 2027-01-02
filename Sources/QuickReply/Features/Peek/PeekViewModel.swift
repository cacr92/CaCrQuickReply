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

    /// Selection survives reordering when it follows this identity instead of
    /// a row index.
    enum SelectionKey: Equatable {
        case phrase(UUID)
        case clipboard(String)
    }

    var selectionKey: SelectionKey {
        switch self {
        case .phrase(let phrase): return .phrase(phrase.id)
        case .clipboard(let text): return .clipboard(text)
        }
    }

    var originalText: String {
        switch self {
        case .phrase(let phrase): phrase.content
        case .clipboard(let text): text
        }
    }

    var actionTitle: String {
        switch self {
        case .phrase(let phrase): phrase.displayTitle
        case .clipboard(let text): TextPreview.singleLine(text, limit: 40)
        }
    }
}

enum PeekPreviewPlacement { case left, right, inline }

enum PeekAction: String {
    case fill, onlyFill, copy, plainText, preview, favorite, edit, save, delete

    func label(for entry: PeekEntry, rule: ApplicationRule) -> (title: String, icon: String) {
        switch self {
        case .fill:
            if entry.phraseValue?.pressEnterAfter == true, rule.returnPolicy != .never {
                return (rule.returnPolicy == .verifiedFocus ? "填入，确认焦点后回车" : "填入并回车", "return")
            }
            return ("填入", "return")
        case .onlyFill: return ("仅填入", "text.cursor")
        case .copy: return ("仅复制", "doc.on.doc")
        case .plainText: return ("以纯文本填入", "textformat")
        case .preview: return ("查看完整内容", "eye")
        case .favorite: return entry.phraseValue?.isFavorite == true ? ("取消收藏", "star.fill") : ("收藏", "star")
        case .edit: return ("在管理中编辑…", "square.and.pencil")
        case .save: return ("保存为短语…", "plus.square.on.square")
        case .delete: return ("删除此条", "trash")
        }
    }
}

final class PeekViewModel: ObservableObject {
    @Published var searchText = "" {
        didSet { if !isResetting { clearSelection() } }
    }
    @Published var filter: PeekFilter = .all {
        didSet { if !isResetting { clearSelection() } }
    }
    @Published var selectionIndex = 0 {
        didSet { pendingSelection = nil }
    }
    /// Pointer hover lives here so a search or filter change can clear it; a
    /// stale index would highlight an unrelated row.
    @Published var hoveredIndex: Int?

    var isPresented: () -> Bool = { true }
    private var isResetting = false
    private(set) var applicationRule = ApplicationRule()
    private var needsRefreshOnReset = false
    private var pendingSelection: (key: PeekEntry.SelectionKey?, index: Int)?

    enum EscapeAction: Equatable {
        case back
        case clearSearch
        case clearFilter
        case close
    }

    /// Each overlay owns one level of the Escape stack.
    var escapeAction: EscapeAction {
        if actionEntry != nil { return .back }
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .clearSearch
        }
        if filter != .all { return .clearFilter }
        return .close
    }

    let store: PhraseStore
    let history: ClipboardHistory
    let settings: SettingsStore

    /// Supplies the entry to fill and an optional override for "press Enter after"
    /// (`nil` keeps the phrase's own setting).
    var onFill: ((PeekEntry, Bool?) -> Void)?
    var onPlainFill: ((Phrase) -> Void)?
    var onCopy: ((PeekEntry) -> Bool)?
    var previewPlacement: () -> PeekPreviewPlacement = { .inline }
    var onOpenManager: (() -> Void)?
    var onClipboardRules: (() -> Void)?
    var onEditPhrase: ((UUID) -> Void)?
    /// Saves clipboard text (or a fresh search term) as a new phrase and opens
    /// the manager for editing.
    var onCreatePhrase: ((String) -> Void)?

    private var cancellables = Set<AnyCancellable>()
    // The view reads `entries` several times per render; recomputing the
    // filtered, sorted list for each access is the hot path while typing.
    private var entriesCache:
        (
            searchText: String, filter: PeekFilter, entries: [PeekEntry], matches: [UUID: FuzzySearch.Match]
        )?

    init(
        store: PhraseStore, history: ClipboardHistory, settings: SettingsStore,
        scheduler: AppScheduler = .main
    ) {
        self.store = store
        self.history = history
        self.settings = settings
        store.objectWillChange.map { false }
            .merge(with: history.objectWillChange.map { true })
            .sink { [weak self] historyChanged in
                guard let self else { return }
                guard self.canRefreshNow() else {
                    self.entriesCache = nil
                    self.pendingSelection = nil
                    return
                }
                guard historyChanged == (self.filter == .clipboard) else {
                    if let cache = self.entriesCache, historyChanged == (cache.filter == .clipboard) {
                        self.entriesCache = nil
                    }
                    // Store changes can still add or remove group chips on the clipboard tab.
                    if !historyChanged { self.objectWillChange.send() }
                    return
                }
                // A burst of changes has a single pre-mutation selection. A later user choice supersedes it.
                if self.pendingSelection == nil {
                    let index = self.selectionIndex
                    let key = self.entries.indices.contains(index) ? self.entries[index].selectionKey : nil
                    self.pendingSelection = (key, index)
                    scheduler.schedule { [weak self] in self?.restorePendingSelection() }
                }
                self.entriesCache = nil
            }
            .store(in: &cancellables)
        settings.objectWillChange
            .sink { [weak self] _ in
                guard self?.canRefreshNow() == true else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.canRefreshNow() else { return }
                    self.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
    }

    var groups: [String] { store.groups }

    var ungroupedCount: Int {
        store.groupSnapshot.ungroupedCount
    }

    /// Chips in display order: the user's saved order first, then anything new
    /// (freshly created groups) in the default order. With no saved order the
    /// default puts the user's groups ahead of the built-in filters.
    var filterChips: [PeekFilterChip] {
        var chips = [
            PeekFilterChip(key: "all", title: "全部", icon: "square.grid.2x2", filter: .all)
        ]
        let groupNames = groups
        chips += groupNames.map {
            PeekFilterChip(
                key: "group:\($0)", title: PhraseStore.groupTitle($0, among: groupNames), icon: "folder",
                filter: .group($0))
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
        var matches: [UUID: FuzzySearch.Match] = [:]
        let entries = makeEntries(matches: &matches)
        entriesCache = (searchText, filter, entries, matches)
        return entries
    }

    func searchMatch(for id: UUID) -> FuzzySearch.Match? {
        _ = entries
        return entriesCache?.matches[id]
    }

    var selectionPressesReturn: Bool {
        let visible = entries
        guard applicationRule.returnPolicy != .never, visible.indices.contains(selectionIndex) else { return false }
        return visible[selectionIndex].phraseValue?.pressEnterAfter == true
    }

    /// Clipboard entries can be arbitrarily large, so both the row/tooltip and
    /// the search scan are bounded; see `FuzzySearch.maximumSearchLength`.
    static func clipboardPreview(_ text: String, limit: Int = 220) -> String {
        TextPreview.singleLine(text, limit: limit)
    }

    func replyCandidates(rule: ApplicationRule) -> [Phrase] {
        var candidates = store.phrases.filter { !$0.hasAttachments && !$0.content.isEmpty }
        Self.sortPhrases(&candidates, rule: rule)
        return candidates
    }

    private static func sortPhrases(_ candidates: inout [Phrase], rule: ApplicationRule?) {
        candidates.sort { a, b in
            if let rule {
                let first = rule.priority(of: a)
                let second = rule.priority(of: b)
                if first != second { return first > second }
            }
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            let aUsed = a.lastUsedAt ?? .distantPast
            let bUsed = b.lastUsedAt ?? .distantPast
            if aUsed != bUsed { return aUsed > bUsed }
            if a.useCount != b.useCount { return a.useCount > b.useCount }
            return PhraseStore.isOrderedBefore(a, b)
        }
    }

    private func makeEntries(matches: inout [UUID: FuzzySearch.Match]) -> [PeekEntry] {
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

        var candidates = phraseScope.filter(store.phrases)
        let hasPreference =
            filter == .all
            && (applicationRule.preferredPhraseID != nil || applicationRule.preferredGroup != nil)

        // Default ordering: favorites first, then recently used, then most used.
        Self.sortPhrases(&candidates, rule: hasPreference ? applicationRule : nil)

        if let query = FuzzySearch.prepare(searchText) {
            candidates =
                PhraseSearch.ranked(candidates, query: query)
                .sorted { a, b in
                    if a.score != b.score { return a.score > b.score }
                    if hasPreference {
                        let first = applicationRule.priority(of: a.phrase)
                        let second = applicationRule.priority(of: b.phrase)
                        if first != second { return first > second }
                    }
                    if a.phrase.isFavorite != b.phrase.isFavorite { return a.phrase.isFavorite }
                    return (a.phrase.lastUsedAt ?? .distantPast)
                        > (b.phrase.lastUsedAt ?? .distantPast)
                }
                .map {
                    matches[$0.phrase.id] = $0.match
                    return $0.phrase
                }
        }

        if case .recent = filter {
            candidates.sort { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
        }
        return candidates.map { .phrase($0) }
    }

    private var phraseScope: PhraseScope {
        switch filter {
        case .all, .clipboard: return .all
        case .favorites: return .favorites
        case .recent: return .recent
        case .ungrouped: return .ungrouped
        case .group(let group): return .group(group)
        }
    }

    // MARK: - Actions

    @Published private(set) var actionEntry: PeekEntry?
    @Published private(set) var preview: PeekPreviewPlacement?
    @Published private(set) var copyFailed = false
    @Published var actionQuery = "" {
        didSet { actionIndex = 0 }
    }
    @Published private var actionIndex = 0

    func actions(for entry: PeekEntry) -> [PeekAction] {
        var items: [PeekAction] = [.fill]
        if let phrase = entry.phraseValue, phrase.pressEnterAfter, applicationRule.returnPolicy != .never {
            items.append(.onlyFill)
        }
        items.append(.copy)
        if let phrase = entry.phraseValue, phrase.hasAttachments, !phrase.content.isEmpty {
            items.append(.plainText)
        }
        items.append(.preview)
        switch entry {
        case .phrase:
            if !store.isReadOnly { items.append(.favorite) }
            items.append(.edit)
        case .clipboard:
            if !store.isReadOnly { items.append(.save) }
            items.append(.delete)
        }
        return items
    }

    var availableActions: [PeekAction] {
        guard let entry = actionEntry else { return [] }
        let query = actionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let options = actions(for: entry)
        guard !query.isEmpty else { return options }
        return options.filter {
            $0.label(for: entry, rule: applicationRule).title.localizedStandardContains(query)
        }
    }

    var selectedAction: PeekAction? {
        let items = availableActions
        return items.indices.contains(actionIndex) ? items[actionIndex] : nil
    }

    func toggleActions() {
        if actionEntry != nil { return goBack() }
        restorePendingSelection()
        guard isPresented(), entries.indices.contains(selectionIndex) else { return }
        actionEntry = entries[selectionIndex]
        hoveredIndex = nil
    }

    func goBack() {
        if preview != nil { preview = nil } else { closeActions() }
    }

    func closeActions() {
        guard actionEntry != nil else { return }
        preview = nil
        actionEntry = nil
        actionQuery = ""
        copyFailed = false
    }

    func perform(_ action: PeekAction, for entry: PeekEntry) {
        guard isPresented() else { return }
        restorePendingSelection()
        // Context menus and keyboard actions can outlive an asynchronous history or store update.
        guard let index = entries.firstIndex(where: { $0.selectionKey == entry.selectionKey }),
            actionEntry == nil || actionEntry?.selectionKey == entry.selectionKey
        else { return }
        let current = entries[index]
        // The same UUID may now contain another message or a different automatic Return setting.
        guard current.phraseValue == entry.phraseValue,
            action == .onlyFill || actions(for: current).contains(action)
        else { return }
        if action == .preview {
            guard preview == nil else { return goBack() }
            selectionIndex = index
            actionEntry = current
            actionIndex = availableActions.firstIndex(of: .preview) ?? 0
            preview = previewPlacement()
            return
        }
        if action == .copy, onCopy?(current) != true {
            actionEntry = current
            copyFailed = true
            return
        }
        closeActions()
        switch (action, current) {
        case (.fill, _): onFill?(current, nil)
        case (.onlyFill, _): onFill?(current, false)
        case (.plainText, .phrase(let phrase)): onPlainFill?(phrase)
        case (.favorite, _): toggleFavorite(current)
        case (.edit, .phrase(let phrase)): onEditPhrase?(phrase.id)
        case (.save, .clipboard(let text)): saveClipboardAsPhrase(text)
        case (.delete, .clipboard(let text)): removeClipboardItem(text)
        default: break
        }
    }

    func moveSelection(_ delta: Int) {
        if actionEntry != nil {
            guard preview != .inline else { return }
            actionIndex = max(0, min(actionIndex + delta, availableActions.count - 1))
            return
        }
        restorePendingSelection()
        let count = entries.count
        guard count > 0 else { return }
        selectionIndex = min(max(selectionIndex + delta, 0), count - 1)
    }

    func confirmSelection(pressEnterOverride: Bool? = nil) {
        if let entry = actionEntry {
            if pressEnterOverride == false {
                perform(.onlyFill, for: entry)
            } else if let selectedAction {
                perform(selectedAction, for: entry)
            }
            return
        }
        restorePendingSelection()
        let entries = entries
        guard entries.indices.contains(selectionIndex) else { return }
        onFill?(entries[selectionIndex], pressEnterOverride)
    }

    /// Fills the entry at `index` directly (⌘1–⌘9).
    func activate(_ index: Int) {
        guard actionEntry == nil else { return }
        let entries = entries
        guard entries.indices.contains(index) else { return }
        selectionIndex = index
        onFill?(entries[index], nil)
    }

    // A click can arrive after the model changed but before SwiftUI replaced the row.
    func activate(_ entry: PeekEntry) {
        let key = entry.selectionKey
        guard let index = entries.firstIndex(where: { $0.selectionKey == key }) else { return }
        activate(index)
    }

    func toggleFavorite(_ entry: PeekEntry) {
        guard case .phrase(let phrase) = entry else { return }
        store.toggleFavorite(id: phrase.id)
        restorePendingSelection()
    }

    func removeClipboardItem(_ text: String) {
        history.remove(text)
        restorePendingSelection()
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

    func reset(rule: ApplicationRule = ApplicationRule()) {
        if applicationRule != rule {
            applicationRule = rule
            entriesCache = nil
            needsRefreshOnReset = true
        }
        // The panel reuses its hosting view. Hidden changes still need one update on reopening.
        let refresh = needsRefreshOnReset || pendingSelection != nil
        needsRefreshOnReset = false
        if refresh && searchText.isEmpty && filter == .all && selectionIndex == 0 && hoveredIndex == nil {
            objectWillChange.send()
        }
        isResetting = true
        if !searchText.isEmpty { searchText = "" }
        if filter != .all { filter = .all }
        isResetting = false
        clearSelection()
    }

    private func clearSelection() {
        closeActions()
        if selectionIndex != 0 {
            selectionIndex = 0
        } else {
            pendingSelection = nil
        }
        if hoveredIndex != nil { hoveredIndex = nil }
    }

    private func canRefreshNow() -> Bool {
        guard isPresented() else {
            needsRefreshOnReset = true
            return false
        }
        return true
    }

    private func restorePendingSelection() {
        guard let pendingSelection else { return }
        guard canRefreshNow() else {
            self.pendingSelection = nil
            return
        }
        let items = entries
        if let key = pendingSelection.key, let index = items.firstIndex(where: { $0.selectionKey == key }) {
            selectionIndex = index
            if let actionEntry, actionEntry.phraseValue != items[index].phraseValue { closeActions() }
        } else {
            closeActions()
            selectionIndex = max(0, min(pendingSelection.index, items.count - 1))
        }
        if hoveredIndex != nil { hoveredIndex = nil }
    }
}
