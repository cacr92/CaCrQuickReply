import AppKit
import Combine
import Foundation
import ImageIO
import KeyboardShortcuts
import QuickReplyCore
import SwiftUI

enum ManagerFilter: Hashable {
    case all
    case favorites
    case ungrouped
    case group(String)
}

enum ManagerSort: String, CaseIterable, Identifiable {
    case manual
    case recent
    case mostUsed
    case title

    var id: String { rawValue }

    var label: String {
        switch self {
        case .manual: return "手动排序"
        case .recent: return "最近使用"
        case .mostUsed: return "使用次数"
        case .title: return "标题"
        }
    }
}

enum FormInsertion: String, CaseIterable, Identifiable {
    case order = "订单进度示例"
    case text = "单行文本"
    case multiline = "多行文本"
    case choice = "下拉选项"
    case toggle = "复选框"
    case date = "日期"
    case time = "时间"
    case number = "数值"
    case optional = "可选段落"
    case equal = "条件段落（等于）"
    case different = "条件段落（不等于）"

    var id: String { rawValue }

    var source: String {
        switch self {
        case .order:
            return "订单状态：" + Self.choice.source + "。"
                + "{#如果:状态=未发货}预计{#日期:发货日期}发货。{#多行:延迟原因}{#结束}"
                + "{#如果:状态=已发货}物流：{快递公司}，单号：{单号}。{#结束}"
                + "{#如果:状态=已退款}退款金额：{#数值:金额} 元，预计{#时间:到账时间}到账。{#结束}"
        case .text: return "{#单行:称呼=朋友}"
        case .multiline: return "{#多行:说明}"
        case .choice: return "{#选择:状态|未发货|已发货|已退款}"
        case .toggle: return "{#勾选:加急}"
        case .date: return "{#日期:日期}"
        case .time: return "{#时间:时间}"
        case .number: return "{#数值:金额}"
        case .optional: return "{#可选:提醒}请留意通知。{#结束}"
        case .equal: return "{#如果:状态=已发货}单号：{单号}。{#结束}"
        case .different: return "{#如果:状态!=已发货}进度：{进度}。{#结束}"
        }
    }
}

final class ManagerViewModel: ObservableObject {
    @Published var searchText = "" {
        didSet {
            visibleCache = nil
            // Bulk actions must never reach rows the new search hides.
            batchSelection.removeAll()
        }
    }
    @Published var filter: ManagerFilter = .all {
        didSet {
            visibleCache = nil
            // Bulk actions must never reach rows the new filter hides.
            batchSelection.removeAll()
        }
    }
    @Published var sort: ManagerSort = .manual { didSet { visibleCache = nil } }
    @Published var selectedId: UUID?
    @Published var editing: Phrase? {
        // Edits persist immediately, so closing the window can never lose a draft.
        didSet { persistDraftIfNeeded() }
    }
    private enum SaveFeedback { case saving, saved, failed }
    private var saveFeedback: SaveFeedback?
    @Published private(set) var statusMessage = ""
    /// Drives the footer color; sniffing the message for "失败" left read-only
    /// save errors and other failures styled as plain info.
    @Published private(set) var statusIsError = false
    @Published var dataWarning: String?
    /// File parsing can hold hundreds of MB; only one import may run at a time.
    @Published private(set) var isImporting = false
    @Published private(set) var isExporting = false
    @Published private(set) var isCreatingFromClipboard = false
    private var recoveryNotice: String?
    @Published var isBatchMode = false {
        didSet {
            if !isBatchMode { batchSelection.removeAll() }
        }
    }
    @Published var batchSelection: Set<UUID> = []

    let store: PhraseStore
    private let settings: SettingsStore
    private var cancellables = Set<AnyCancellable>()
    /// Store-change refreshes are scheduled here so tests can drive them with
    /// virtual time instead of waiting on the main queue.
    var scheduler: AppScheduler = .main
    // The view reads `visiblePhrases` several times per render (list, empty
    // state, count); cache the filtered/sorted result until something changes.
    private var visibleCache: (phrases: [Phrase], matches: [UUID: FuzzySearch.Match])?
    private struct DeletedPhrase {
        var phrase: Phrase
        let index: Int
        let previous: UUID?
        let next: UUID?
        let shortcut: KeyboardShortcuts.Shortcut?
    }
    private var deleted: DeletedPhrase?

    var deletedPhraseID: UUID? { deleted?.phrase.id }

    func shortcutConflict(
        for shortcut: KeyboardShortcuts.Shortcut, excluding name: KeyboardShortcuts.Name
    ) -> String? {
        if let deleted, deleted.shortcut == shortcut, name != .phrase(deleted.phrase.id) {
            return "另一条短语"
        }
        return HotKeys.shortcutConflict(
            for: shortcut, excluding: name, phraseIDs: store.phrases.map(\.id), getShortcut: getShortcut)
    }

    var getShortcut: (KeyboardShortcuts.Name) -> KeyboardShortcuts.Shortcut? = { name in
        MainActor.assumeIsolated { KeyboardShortcuts.getShortcut(for: name) }
    }
    var setShortcut: (KeyboardShortcuts.Shortcut?, KeyboardShortcuts.Name) -> Void = {
        shortcut, name in
        MainActor.assumeIsolated { KeyboardShortcuts.setShortcut(shortcut, for: name) }
    }

    init(store: PhraseStore, settings: SettingsStore) {
        self.store = store
        self.settings = settings
        recoveryNotice = store.recoveryNotice
        dataWarning = recoveryNotice
        // Keep the list in sync with store mutations (drag reorder, delete, …).
        store.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                self.visibleCache = nil
                self.scheduler.schedule { [weak self] in
                    guard let self else { return }
                    self.resetFilterIfGroupDisappeared()
                    self.refreshEditingFromStore()
                    if !self.batchSelection.isEmpty {
                        let visible = self.visibleBatchSelection
                        if visible != self.batchSelection { self.batchSelection = visible }
                    }
                    self.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
        store.$saveError
            .sink { [weak self] error in
                guard let self else { return }
                // A successful save clears the transient error; the data
                // recovery notice stays until the user dismisses it.
                self.dataWarning = error ?? self.recoveryNotice
                self.updateSaveFeedback(error)
            }
            .store(in: &cancellables)
        // Async loading may finish after this view model is constructed, so the
        // notice cannot be captured once in `init`.
        store.$recoveryNotice
            .sink { [weak self] notice in
                guard let self else { return }
                self.recoveryNotice = notice
                self.dataWarning = self.store.saveError ?? notice
            }
            .store(in: &cancellables)
    }

    var groups: [String] { store.groups }

    var ungroupedCount: Int { count(for: .ungrouped) }

    /// Whitespace is not a query: search and list stay unfiltered, so empty-state
    /// copy and the create button must follow this, not raw `searchText`.
    var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canReorder: Bool {
        // Search results are relevance-ordered; dragging them would write that
        // order into the global sortOrder. Manual drags only apply when the
        // visible list is actually in sortOrder.
        sort == .manual && !isSearching
    }

    var canCreateFromEmptyState: Bool { filter == .all && !isSearching }

    var canUndoDelete: Bool { deleted != nil }
    var undoDeleteTitle: String { deleted.map { Self.deletionTitle(for: $0.phrase) } ?? "" }

    static func deletionTitle(for phrase: Phrase) -> String {
        TextPreview.singleLine(phrase.displayTitle, limit: 40)
    }

    var visiblePhrases: [Phrase] {
        if let visibleCache { return visibleCache.phrases }
        var matches: [UUID: FuzzySearch.Match] = [:]
        let phrases = makeVisiblePhrases(matches: &matches)
        visibleCache = (phrases, matches)
        return phrases
    }

    func searchMatch(for id: UUID) -> FuzzySearch.Match? {
        _ = visiblePhrases
        return visibleCache?.matches[id]
    }

    private func makeVisiblePhrases(matches: inout [UUID: FuzzySearch.Match]) -> [Phrase] {
        let scope: PhraseScope =
            switch filter {
            case .all: .all
            case .favorites: .favorites
            case .ungrouped: .ungrouped
            case .group(let group): .group(group)
            }
        var result = scope.filter(store.sortedPhrases())

        if let query = FuzzySearch.prepare(searchText) {
            return
                PhraseSearch.ranked(result, query: query)
                .sorted { a, b in
                    if a.score != b.score { return a.score > b.score }
                    if a.phrase.isFavorite != b.phrase.isFavorite { return a.phrase.isFavorite }
                    if a.phrase.useCount != b.phrase.useCount {
                        return a.phrase.useCount > b.phrase.useCount
                    }
                    return a.phrase.sortOrder < b.phrase.sortOrder
                }
                .map {
                    matches[$0.phrase.id] = $0.match
                    return $0.phrase
                }
        }

        switch sort {
        case .manual:
            break
        case .recent:
            result.sort { a, b in
                let aUsed = a.lastUsedAt ?? .distantPast
                let bUsed = b.lastUsedAt ?? .distantPast
                if aUsed != bUsed { return aUsed > bUsed }
                return a.sortOrder < b.sortOrder
            }
        case .mostUsed:
            result.sort { a, b in
                if a.useCount != b.useCount { return a.useCount > b.useCount }
                return (a.lastUsedAt ?? .distantPast) > (b.lastUsedAt ?? .distantPast)
            }
        case .title:
            result.sort {
                $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending
            }
        }
        return result
    }

    func count(for filter: ManagerFilter) -> Int {
        switch filter {
        case .all: return store.phrases.count
        case .favorites: return store.groupSnapshot.favoriteCount
        case .ungrouped: return store.groupSnapshot.ungroupedCount
        case .group(let name):
            guard let group = PhraseStore.normalizedGroup(name) else { return 0 }
            return store.groupSnapshot.countsByGroup[group] ?? 0
        }
    }

    /// Empty-list copy must name the active filter; a filtered-out library is
    /// not an empty library.
    var emptyListIcon: String {
        if isSearching { return "magnifyingglass" }
        switch filter {
        case .all: return "tray"
        case .favorites: return "star"
        case .ungrouped: return "tray"
        case .group: return "folder"
        }
    }

    var emptyListTitle: String {
        if isSearching { return "没有匹配结果" }
        switch filter {
        case .all: return "还没有短语"
        case .favorites: return "还没有收藏"
        case .ungrouped: return "没有未分组短语"
        case .group(let group): return "「\(PhraseStore.groupTitle(group, among: groups))」为空"
        }
    }

    var emptyListHint: String {
        if isSearching { return "换个关键词，或切换左侧筛选条件" }
        switch filter {
        case .all: return "新建一条常用回复，之后可在这里管理"
        case .favorites: return "在“全部”中选择短语，点击星标即可收藏"
        case .ungrouped: return "在编辑器中将分组改为“未分组”"
        case .group: return "在“全部”中选择短语，将它移入此分组"
        }
    }

    // MARK: - Selection & editing

    func selectionChanged(to id: UUID?) {
        commitDraft()
        editing = id.flatMap { store.phrase(id: $0) }
    }

    /// User-driven row selection is the only thing that dismisses transient
    /// feedback; delete/undo/copy also change `selectedId`, and must keep it.
    func userSelectionChanged(to id: UUID?) {
        if id != selectedId {
            clearTransientStatus()
        }
        selectedId = id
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
        clearTransientStatus()
    }

    /// A failure explains why the data is not safe yet; switching rows must not
    /// wipe it before the user reads it.
    private func clearTransientStatus() {
        if !statusIsError { showStatus("") }
    }

    /// View-originated feedback (e.g. a rejected shortcut) goes through here so
    /// the footer color always matches how the message was raised.
    func showStatus(_ message: String, isError: Bool = false) {
        saveFeedback = nil
        statusMessage = message
        statusIsError = isError
    }

    func commitDraft() {
        persistDraftIfNeeded()
        // Selection changes fire often; queueing the write keeps them off the
        // main thread. Window close and termination still wait for completion.
        store.flushPendingSave(waitForCompletion: false)
    }

    /// An immediate store save cancels the debounced draft write and includes its changes.
    func save() {
        persistDraftIfNeeded()
        if store.savesInBackground { showStatus("正在保存…") }
        saveFeedback = .saving
        store.save()
    }

    // The store publishes even synchronous results and discards superseded writes.
    private func updateSaveFeedback(_ error: String?) {
        if let error {
            guard saveFeedback != nil || statusMessage.isEmpty else { return }
            showStatus(error, isError: true)
            saveFeedback = .failed
        } else if saveFeedback == .saving {
            showStatus("已保存")
            saveFeedback = .saved
        } else if saveFeedback == .failed {
            showStatus("")
        }
    }

    private func canWriteLibrary() -> Bool {
        guard store.isReadOnly else { return true }
        showStatus(PhraseStore.readOnlyMessage, isError: true)
        return false
    }

    func newPhrase() {
        createPhrase(content: "")
    }

    /// Select through the same path for blank drafts, clipboard history, searches and Services.
    @discardableResult
    func createPhrase(content: String, title: String = "") -> UUID? {
        guard canWriteLibrary() else { return nil }
        persistDraftIfNeeded()
        let phrase = store.addNew(
            title: title,
            content: content,
            group: currentGroupName,
            pressEnterAfter: settings.pressEnterByDefault
        )
        select(id: phrase.id)
        showStatus("")
        return phrase.id
    }

    private static func plainText(fromRTF data: Data?) -> String {
        guard let data,
            let attributed = NSAttributedString(rtf: data, documentAttributes: nil)
        else { return "" }
        return attributed.string
    }

    /// Keeps pasted images bounded so one clipboard item cannot bloat the store.
    static let maxImageAttachmentBytes = 32 * 1024 * 1024

    /// Uncompressed TIFF is skipped above this before decoding; 6K screenshots
    /// (~78 MB) still decode and shrink to PNG.
    static let maxClipboardImageBytes = 192 * 1024 * 1024

    static func acceptedImageAttachment(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty, data.count <= maxImageAttachmentBytes else { return nil }
        return data
    }

    /// TIFF is uncompressed (a 5K screenshot is ~56 MB); PNG keeps it usable.
    /// Runs off-main: decoding and re-encoding allocate the full bitmap.
    nonisolated static func pngAttachment(fromImageData data: Data, maxPixels: Int = ImagePixelBudget.defaultLimit)
        async -> Data?
    {
        await Task.detached(priority: .userInitiated) {
            guard
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int,
                let height = properties[kCGImagePropertyPixelHeight] as? Int,
                ImagePixelBudget.allows(width: width, height: height, limit: maxPixels),
                let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            let output = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(
                    output, "public.png" as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(destination, cgImage, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return output as Data
        }.value
    }

    /// Rich text is saved with the whole library on every write; cap it so one
    /// paste cannot make every later save slow.
    static let maxRTFAttachmentBytes = 8 * 1024 * 1024

    static func acceptedRTFAttachment(_ data: Data?) -> Data? {
        guard let data, !data.isEmpty, data.count <= maxRTFAttachmentBytes else { return nil }
        return data
    }

    /// Creates a phrase that keeps the clipboard's rich-text or image payload.
    @MainActor
    @discardableResult
    func createPhraseFromPasteboard(
        _ pasteboard: NSPasteboard = UITestMode.pasteboard,
        readString: (NSPasteboard) -> String? = { $0.string(forType: .string) },
        encodeImage: @MainActor (Data) async -> Data? = { await ManagerViewModel.pngAttachment(fromImageData: $0) },
        confirmPrivate: @MainActor () -> Bool = { false },
        permitsRead: (NSPasteboard) -> Bool = ClipboardPrivacy.allowsManualRead
    ) async -> UUID? {
        guard !isCreatingFromClipboard, canWriteLibrary() else { return nil }
        isCreatingFromClipboard = true
        defer { isCreatingFromClipboard = false }
        persistDraftIfNeeded()
        // Drop an earlier error so the view's empty-clipboard fallback stays reachable.
        showStatus("")
        let group = currentGroupName
        let pressEnter = settings.pressEnterByDefault
        let version = pasteboard.changeCount
        guard permitsRead(pasteboard) else {
            showStatus("当前剪贴板访问设置不允许读取，未创建短语", isError: true)
            return nil
        }
        let marked = ClipboardPrivacy.isMarked(pasteboard.types ?? [])
        if marked && !confirmPrivate() {
            showStatus("已取消保存私密内容")
            return nil
        }
        // The alert and image conversion can both yield to another clipboard owner.
        func stillAllowed() -> Bool {
            guard pasteboard.changeCount == version, permitsRead(pasteboard),
                marked || !ClipboardPrivacy.isMarked(pasteboard.types ?? []),
                pasteboard.changeCount == version
            else {
                showStatus("读取期间剪贴板已变化，请重试", isError: true)
                return false
            }
            return true
        }
        guard stillAllowed() else { return nil }
        let text = readString(pasteboard) ?? ""
        guard stillAllowed() else { return nil }
        let rawRTF = pasteboard.data(forType: .rtf)
        let rtf = Self.acceptedRTFAttachment(rawRTF)
        let rtfRejected = rawRTF?.isEmpty == false && rtf == nil
        var image: Data?
        var imageFailure: String?
        // Read a fallback representation only when needed and from the same pasteboard version.
        for type in [NSPasteboard.PasteboardType.tiff, .png] {
            guard stillAllowed() else { return nil }
            let raw = pasteboard.data(forType: type)
            guard stillAllowed() else { return nil }
            guard let raw, !raw.isEmpty else { continue }
            guard raw.count <= Self.maxClipboardImageBytes else {
                imageFailure = "剪贴板图片超过 \(Self.maxClipboardImageBytes / 1024 / 1024) MB 解码上限"
                continue
            }
            guard let encoded = await encodeImage(raw), !encoded.isEmpty else {
                imageFailure = "无法转换剪贴板图片"
                continue
            }
            guard let accepted = Self.acceptedImageAttachment(encoded) else {
                imageFailure = "转换后的图片超过 \(Self.maxImageAttachmentBytes / 1024 / 1024) MB 附件上限"
                continue
            }
            image = accepted
            imageFailure = nil
            break
        }
        guard stillAllowed() else { return nil }
        // Some apps publish RTF without a plain-string companion; keep a
        // readable fallback so the phrase is not blank in lists and plain apps.
        let plainText = text.isEmpty ? Self.plainText(fromRTF: rtf) : text
        guard !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || rtf != nil || image != nil
        else {
            if let imageFailure {
                showStatus(imageFailure + "，未创建短语", isError: true)
            } else if rtfRejected {
                showStatus(
                    "剪贴板富文本超过 \(Self.maxRTFAttachmentBytes / 1024 / 1024) MB，未创建短语",
                    isError: true)
            }
            return nil
        }

        let phrase = Phrase(
            title: "",
            content: plainText,
            group: group.flatMap { store.groups.contains($0) ? $0 : nil },
            pressEnterAfter: pressEnter,
            rtfData: rtf,
            imageData: image
        )
        // One append + one save; a second update could leave a half-written draft.
        store.add(phrase)
        // Keep the new row visible even when a favorites/recent/search filter is active.
        select(id: phrase.id)
        if let imageFailure {
            showStatus(imageFailure + "，已保留文字内容")
        } else if rtfRejected {
            let kept = image == nil ? "已保留纯文本" : (plainText.isEmpty ? "已保留图片" : "已保留图片和文字")
            showStatus("剪贴板富文本超过 \(Self.maxRTFAttachmentBytes / 1024 / 1024) MB，\(kept)")
        } else if image != nil {
            showStatus("已从剪贴板新建图片短语")
        } else if rtf != nil {
            showStatus("已从剪贴板新建格式短语")
        } else {
            showStatus("已从剪贴板新建短语")
        }
        return phrase.id
    }

    func delete(id: UUID) {
        persistDraftIfNeeded()
        let ordered = store.sortedPhrases()
        guard let index = store.phrases.firstIndex(where: { $0.id == id }),
            let rank = ordered.firstIndex(where: { $0.id == id })
        else { return }
        // Only this in-memory undo record owns the binding while the row is absent.
        let name = KeyboardShortcuts.Name.phrase(id)
        deleted = DeletedPhrase(
            phrase: ordered[rank], index: index, previous: ordered.prefix(rank).last?.id,
            next: ordered.dropFirst(rank + 1).first?.id, shortcut: getShortcut(name))
        setShortcut(nil, name)
        store.delete(id: id)
        // A stale id would keep counting toward batch actions after the row is gone.
        batchSelection.remove(id)
        if selectedId == id {
            editing = nil
            selectedId = nil
        }
        showStatus("已删除「\(undoDeleteTitle)」")
    }

    private func restoreShortcut(_ saved: KeyboardShortcuts.Shortcut?, for id: UUID) -> Bool {
        let name = KeyboardShortcuts.Name.phrase(id)
        guard let shortcut = saved ?? getShortcut(name) else { return false }
        if shortcutConflict(for: shortcut, excluding: name) != nil {
            setShortcut(nil, name)
            return true
        }
        if saved != nil { setShortcut(shortcut, name) }
        return false
    }

    func undoDelete() {
        guard let deleted else { return }
        let id = deleted.phrase.id
        guard store.phrase(id: id) == nil else {
            self.deleted = nil
            return
        }
        let taken = restoreShortcut(deleted.shortcut, for: id)
        store.restore(deleted.phrase, at: deleted.index, after: deleted.previous, before: deleted.next)
        self.deleted = nil
        // A favorite/group/search filter may hide the restored row; `select`
        // clears them so the editor and the list agree.
        select(id: deleted.phrase.id)
        showStatus(taken ? "已撤销删除；原快捷键已被其他短语或全局热键占用，已清除" : "已撤销删除")
    }

    func delete(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        persistDraftIfNeeded()
        // Batch delete discards undo, so none of these shortcuts can come back.
        for id in ids {
            setShortcut(nil, .phrase(id))
        }
        deleted = nil
        store.delete(ids: ids)
        if let selectedId, ids.contains(selectedId) {
            editing = nil
            self.selectedId = nil
        }
        showStatus("已删除 \(ids.count) 条短语")
    }

    func setFavorite(ids: Set<UUID>, isFavorite: Bool) {
        guard !ids.isEmpty else { return }
        store.setFavorite(ids: ids, isFavorite: isFavorite)
        if let id = editing?.id { editing = store.phrase(id: id) }
        showStatus(isFavorite ? "已收藏 \(ids.count) 条" : "已取消收藏 \(ids.count) 条")
    }

    func toggleBatchSelection(_ id: UUID) {
        if batchSelection.contains(id) {
            batchSelection.remove(id)
        } else {
            batchSelection.insert(id)
        }
    }

    func selectAllVisible() {
        batchSelection = Set(visiblePhrases.map(\.id))
    }

    func clearBatchSelection() {
        batchSelection.removeAll()
    }

    // A store edit can hide a row before the scheduled list refresh runs.
    var visibleBatchSelection: Set<UUID> {
        guard !batchSelection.isEmpty else { return [] }
        return batchSelection.intersection(visiblePhrases.lazy.map(\.id))
    }

    func batchSetFavorite(_ isFavorite: Bool) {
        setFavorite(ids: visibleBatchSelection, isFavorite: isFavorite)
    }

    func batchMove(toGroup group: String?) {
        move(ids: visibleBatchSelection, toGroup: group)
        clearBatchSelection()
    }

    func batchDelete(confirmedIDs: Set<UUID>? = nil) {
        let ids = visibleBatchSelection
        guard !ids.isEmpty else { return }
        // The modal alert can pump events that change the selection.
        if let confirmedIDs, confirmedIDs != ids {
            showStatus("所选短语已变化，请重新确认删除", isError: true)
            return
        }
        delete(ids: ids)
        clearBatchSelection()
        isBatchMode = false
    }

    func move(ids: Set<UUID>, toGroup group: String?) {
        guard !ids.isEmpty else { return }
        store.setGroup(ids: ids, group: group)
        if let id = editing?.id { editing = store.phrase(id: id) }
        showStatus(group.map { "已移动到「\(PhraseStore.groupTitle($0, among: groups))」" } ?? "已移到未分组")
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
        guard canWriteLibrary() else { return nil }
        persistDraftIfNeeded()
        guard var copy = store.phrase(id: id) else { return nil }
        let baseTitle = copy.displayTitle
        copy.id = UUID()
        copy.title = "\(baseTitle) 副本"
        copy.createdAt = Date()
        copy.lastUsedAt = nil
        copy.useCount = 0
        copy.isFavorite = false
        copy.sortOrder = 0
        copy.lastVariables = nil
        store.add(copy)
        // A favorite/group/search filter may hide the copy; `select` clears
        // them so the editor and the list agree.
        select(id: copy.id)
        showStatus("已创建副本")
        return copy.id
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        guard canReorder else { return }
        let visible = visiblePhrases.map(\.id)
        store.move(fromOffsets: fromOffsets, toOffset: toOffset, within: visible)
    }

    // MARK: - Groups

    func renameGroup(_ group: String, to newName: String) {
        let target = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if PhraseStore.isReservedGroupName(target) {
            showStatus("「\(target)」是内置筛选名称，请换一个名称", isError: true)
            return
        }
        let oldTitle = PhraseStore.groupTitle(group, among: groups)
        store.renameGroup(group, to: target)
        if case .group(let current) = filter, current == group {
            filter = target.isEmpty ? .ungrouped : .group(target)
        }
        if let id = editing?.id { editing = store.phrase(id: id) }
        showStatus(target.isEmpty ? "已移除分组「\(oldTitle)」" : "已重命名为「\(PhraseStore.groupTitle(target, among: groups))」")
    }

    func deleteGroup(_ group: String) {
        let title = PhraseStore.groupTitle(group, among: groups)
        store.deleteGroup(group)
        if case .group(let current) = filter, current == group {
            filter = .ungrouped
        }
        // The draft still holds the old group; without this refresh the next
        // keystroke would write it back and resurrect the deleted group.
        if let id = editing?.id { editing = store.phrase(id: id) }
        showStatus("已移除分组「\(title)」，短语已移到未分组")
    }

    func mergeGroups(_ groups: [String], into target: String) {
        if PhraseStore.isReservedGroupName(target), !self.groups.contains(target) {
            showStatus("「\(target)」是内置筛选名称，请换一个名称", isError: true)
            return
        }
        store.mergeGroups(groups, into: target)
        if case .group(let current) = filter, groups.contains(current) {
            filter = .group(target)
        }
        if let id = editing?.id { editing = store.phrase(id: id) }
        showStatus("已合并到「\(PhraseStore.groupTitle(target, among: self.groups))」")
    }

    func dismissDataWarning() {
        dataWarning = nil
        recoveryNotice = nil
    }

    private var currentGroupName: String? {
        // The store may drop the group before the async refresh resets the
        // filter; creating into it here would silently bring the group back.
        guard case .group(let group) = filter, groups.contains(group) else { return nil }
        return group
    }

    /// A group filter whose group was emptied or renamed away would leave the
    /// sidebar without a selected row; fall back to the full library.
    private func resetFilterIfGroupDisappeared() {
        switch filter {
        case .ungrouped where ungroupedCount == 0:
            filter = .all
        case .group(let group) where !groups.contains(group):
            filter = .all
        default:
            break
        }
    }

    /// Favorites and usage counts change from other surfaces (Peek's star,
    /// status-bar fills) while the editor is open. Edits persist on every
    /// keystroke, so the stored copy wins for the fields the editor only shows.
    private func refreshEditingFromStore() {
        guard let draft = editing, let stored = store.phrase(id: draft.id) else { return }
        guard
            draft.isFavorite != stored.isFavorite
                || draft.useCount != stored.useCount
                || draft.lastUsedAt != stored.lastUsedAt
        else { return }
        var refreshed = draft
        refreshed.isFavorite = stored.isFavorite
        refreshed.useCount = stored.useCount
        refreshed.lastUsedAt = stored.lastUsedAt
        editing = refreshed
    }

    private func persistDraftIfNeeded() {
        guard let draft = editing, let stored = store.phrase(id: draft.id) else { return }
        // Only the editable fields belong to the draft; writing the whole phrase
        // would restore a stale sortOrder/isFavorite after a drag reorder or a
        // toolbar toggle. Comparing just these fields avoids walking attachment Data.
        let contentChanged = draft.content != stored.content
        guard
            draft.title != stored.title
                || draft.searchAliases != stored.searchAliases
                || contentChanged
                || draft.group != stored.group
                || draft.pressEnterAfter != stored.pressEnterAfter
        else { return }

        if saveFeedback == .saving || saveFeedback == .saved { showStatus("") }
        var merged = stored
        merged.title = draft.title
        merged.searchAliases = draft.searchAliases
        merged.content = draft.content
        merged.group = PhraseStore.normalizedGroup(draft.group)
        merged.pressEnterAfter = draft.pressEnterAfter
        // Text edits drop the stored rich-text/image payload so they never drift.
        if contentChanged {
            merged.rtfData = nil
            merged.imageData = nil
        }
        store.update(merged, persist: false)
        // Keep the draft in sync with the cleared attachments and normalized
        // group. Reassign only when the draft still carries something `merged`
        // dropped; assigning on every pass would re-enter this method.
        let needsDraftSync =
            (contentChanged && (draft.rtfData != nil || draft.imageData != nil))
            || draft.group != merged.group
        if needsDraftSync {
            editing = merged
        }
    }

    // MARK: - Import / Export (callers own the file dialogs)

    /// JSON backups may embed images, so they are not bound by the Excel cap.
    static let maxJSONImportBytes = 512 * 1024 * 1024

    func beginImport() -> Bool {
        guard !isImporting else { return false }
        isImporting = true
        return true
    }

    func endImport() {
        isImporting = false
    }

    func beginExport() -> Bool {
        guard !isExporting else { return false }
        isExporting = true
        return true
    }

    func endExport() {
        isExporting = false
    }

    static func importLimit(forExtension ext: String) -> Int {
        ext == "xlsx" ? ExcelImporter.maxFileSize : maxJSONImportBytes
    }

    private enum ParsedImport: Sendable {
        case json([Phrase])
        case excel(ExcelImportResult)
        /// nil means the encoding was not recognised.
        case text(PhraseStore.PreparedLines?)
    }

    @MainActor
    @discardableResult
    func importFile(at url: URL) async -> Bool {
        guard canWriteLibrary(), beginImport() else { return false }
        defer { endImport() }
        let ext = url.pathExtension.lowercased()
        guard ext != "xls" else {
            showStatus("暂不支持旧版 .xls，请在 Excel 中另存为 .xlsx", isError: true)
            return false
        }
        do {
            // Check the size before reading; ExcelImporter's own cap runs too late.
            let limit = Self.importLimit(forExtension: ext)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
            if let size, size > limit {
                showStatus("文件超过 \(limit / 1024 / 1024) MB，请拆分后重试", isError: true)
                return false
            }
            // Backups can be hundreds of MB; parse them off the main thread.
            let parsed = try await Task.detached(priority: .userInitiated) {
                () throws -> ParsedImport in
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                switch ext {
                case "json":
                    return .json(try PhraseStore.decodeJSON(data))
                case "xlsx":
                    return .excel(try ExcelImporter.parse(data: data))
                default:
                    return .text(ManagerViewModel.decodeText(data).map(PhraseStore.PreparedLines.init))
                }
            }.value
            switch parsed {
            case .json(let phrases):
                let oldIDs = Set(store.phrases.map(\.id))
                let added = store.importParsed(phrases)
                var conflicts = 0
                for phrase in store.phrases where !oldIDs.contains(phrase.id) {
                    var saved: KeyboardShortcuts.Shortcut?
                    if let deleted, deleted.phrase.id == phrase.id {
                        let previous = deleted.phrase
                        if previous.content == phrase.content && previous.rtfData == phrase.rtfData
                            && previous.imageData == phrase.imageData
                            && previous.pressEnterAfter == phrase.pressEnterAfter
                        {
                            saved = deleted.shortcut
                        }
                        self.deleted = nil
                    }
                    if restoreShortcut(saved, for: phrase.id) { conflicts += 1 }
                }
                let note = conflicts == 0 ? "" : "，已清除 \(conflicts) 个冲突快捷键"
                showStatus("已导入 \(added) 条短语" + note)
            case .excel(let result):
                let summary = store.importUnique(result.phrases)
                let note = result.skippedRows > 0 ? "，另跳过 \(result.skippedRows) 行非短语数据" : ""
                showStatus(importStatus(added: summary.added, skipped: summary.skipped) + note)
            case .text(nil):
                showStatus("无法识别文本编码，请将文件另存为 UTF-8 后重试", isError: true)
                return false
            case .text(let lines?):
                let summary = store.importLines(lines)
                showStatus(importStatus(added: summary.added, skipped: summary.skipped))
            }
            return true
        } catch {
            showStatus("导入失败：\(error.localizedDescription)", isError: true)
            return false
        }
    }

    var hasVariableHistory: Bool {
        deleted?.phrase.lastVariables != nil || store.phrases.contains { $0.lastVariables != nil }
    }

    func clearVariableHistory() {
        guard canWriteLibrary() else { return }
        deleted?.phrase.lastVariables = nil
        let saved = store.clearVariableHistory()
        editing?.lastVariables = nil
        if saved { showStatus("已清除变量记忆，已有备份未更改") }
    }

    static func exportSummary(_ phrases: [Phrase], mode: PhraseStore.ExportMode) -> String {
        var count = 0
        var bytes: Int64 = 0
        for phrase in phrases {
            for case let data? in [phrase.imageData, phrase.rtfData] {
                count += 1
                bytes += Int64(data.count)
            }
        }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let detail = count == 0 ? "无附件" : "\(count) 个附件，原始大小 \(size)"
        let warning =
            mode == .share
            ? "不含变量记忆、使用记录和收藏，已关闭自动回车。请检查正文、默认值和附件。"
            : "包含历史填写内容和使用记录，请妥善保管。"
        return "\(phrases.count) 条短语，\(detail)。\(warning)"
    }

    /// Only an explicitly selected backup may carry personal data.
    @MainActor
    @discardableResult
    func exportFile(
        to url: URL, phrases: [Phrase]? = nil, mode: PhraseStore.ExportMode = .share,
        maxBytes: Int = ManagerViewModel.maxJSONImportBytes
    ) async
        -> Bool
    {
        guard beginExport() else { return false }
        defer { endExport() }
        let subset = phrases ?? store.sortedPhrases()
        let isSubset = phrases != nil
        let library = store.fileURL
        do {
            let limit = min(maxBytes, Self.maxJSONImportBytes)
            let failure = try await Task.detached(priority: .userInitiated) { () throws -> String? in
                let unsafeTarget = "不能覆盖当前短语库，请选择其他文件。"
                // The save panel also allows aliases and different spellings of the live file.
                guard
                    url.standardizedFileURL.resolvingSymlinksInPath().path
                        != library.standardizedFileURL.resolvingSymlinksInPath().path
                else { return unsafeTarget }
                if let target = try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
                    let source = try? library.resourceValues(forKeys: [.fileResourceIdentifierKey])
                        .fileResourceIdentifier,
                    target.isEqual(source)
                {
                    return unsafeTarget
                }
                let tooLarge = "文件将超过 JSON 导入上限，请按分组或筛选结果拆分导出。"
                // Base64 needs at least four bytes per three bytes of attachments.
                var remaining = limit / 4 * 3
                for phrase in subset {
                    for payload in [phrase.rtfData, phrase.imageData] {
                        guard let payload else { continue }
                        guard payload.count <= remaining else { return tooLarge }
                        remaining -= payload.count
                    }
                }
                let data = try PhraseStore.encodeJSON(
                    subset, preservingArrayOrder: isSubset && mode == .share, mode: mode)
                guard data.count <= limit else { return tooLarge }
                try data.write(to: url, options: .atomic)
                return nil
            }.value
            if let failure {
                showStatus("导出失败：" + failure, isError: true)
                return false
            }
            showStatus("已导出 \(subset.count) 条到 \(url.lastPathComponent)")
            return true
        } catch {
            showStatus("导出失败：\(error.localizedDescription)", isError: true)
            return false
        }
    }

    /// UTF-8 first; a UTF-16 BOM is the only other encoding we can detect
    /// reliably. Anything else is rejected instead of silently mojibaked.
    static func decodeText(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        guard hasUTF16BOM else { return nil }
        return String(data: data, encoding: .utf16)
    }

    private func importStatus(added: Int, skipped: Int) -> String {
        if added == 0 && skipped > 0 { return "没有新增短语（\(skipped) 条已存在）" }
        if skipped > 0 { return "已导入 \(added) 条短语，跳过 \(skipped) 条重复" }
        return "已导入 \(added) 条短语"
    }

    // MARK: - Draft bindings

    func appendField(_ item: FormInsertion) {
        guard let phrase = editing, !phrase.hasAttachments, canWriteLibrary() else { return }
        let prefix = TemplateEngine.Form.prefix
        var content = phrase.content.hasPrefix(prefix) ? phrase.content : prefix + phrase.content
        if item == .equal || item == .different,
            let form = try? TemplateEngine.Form(content), !form.defines("状态")
        {
            content += FormInsertion.choice.source
        }
        contentBinding.wrappedValue = content + item.source
    }

    var titleBinding: Binding<String> {
        Binding(get: { self.editing?.title ?? "" }, set: { self.editing?.title = $0 })
    }

    var aliasesBinding: Binding<String> {
        Binding(
            get: { self.editing?.searchAliases ?? "" },
            set: { self.editing?.searchAliases = $0.isEmpty ? nil : $0 })
    }

    var contentBinding: Binding<String> {
        Binding(get: { self.editing?.content ?? "" }, set: { self.editing?.content = $0 })
    }

    var groupBinding: Binding<String> {
        Binding(
            get: { self.editing?.group ?? "" },
            set: { newValue in
                let group = PhraseStore.normalizedGroup(newValue)
                if let group, PhraseStore.isReservedGroupName(group), !self.groups.contains(group) {
                    self.showStatus("「\(group)」是内置筛选名称，请换一个名称", isError: true)
                    return
                }
                self.editing?.group = group
            }
        )
    }

    var pressEnterBinding: Binding<Bool> {
        Binding(get: { self.editing?.pressEnterAfter ?? false }, set: { self.editing?.pressEnterAfter = $0 })
    }
}
