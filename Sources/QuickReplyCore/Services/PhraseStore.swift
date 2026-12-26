import Combine
import Dispatch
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
    @Published public private(set) var phrases: [Phrase] = [] {
        didSet { cachedGroupSnapshot = nil }
    }
    private(set) var cachedGroupSnapshot: PhraseGroupSnapshot?
    /// Set when the data file could not be decoded and a `.corrupt` copy was kept.
    /// Published because asynchronous loading can finish after observers exist.
    @Published public private(set) var recoveryNotice: String?
    /// Set when the latest write failed; phrases stay in memory but are not
    /// durable, so the UI must not claim a successful save.
    @Published public private(set) var saveError: String?
    /// Set when an unreadable data file could not be moved aside. Writes stay
    /// blocked so a failed backup never overwrites the only copy.
    public private(set) var isReadOnly = false

    public let fileURL: URL
    /// Last day a backup was attempted; draft edits still save often, so avoid a
    /// directory scan per edit.
    private var lastBackupDay: Date?
    /// Prevents a second backup being queued while the first is still copying.
    private var backupInFlight = false
    /// Coalesces high-frequency draft writes; other mutations save immediately.
    private var pendingSave: DispatchWorkItem?
    /// Serializes scheduled writes with synchronous saves and keeps large
    /// attachment encoding off the main thread.
    private let writeQueue = DispatchQueue(
        label: "com.cacr92.quickreply.phrase-store-writes", qos: .utility)
    /// Invalidates completions from older scheduled snapshots.
    private(set) var writeGeneration = 0
    public static let draftSaveDelay: TimeInterval = 0.3

    /// True once the initial snapshot has been applied (immediately for the
    /// default synchronous init).
    public var isLoaded: Bool { loadLock.withLock { loadedStorage } }
    /// Guards `loadedStorage` and `loadWaiters`: loading completes on the main
    /// thread while `waitForLoad()` may be awaited from any task.
    private let loadLock = NSLock()
    private var loadedStorage = false
    private var loadWaiters: [CheckedContinuation<Void, Never>] = []

    /// `loadsAsynchronously` keeps startup decoding off the main thread; the
    /// app uses it, while tests and core callers keep the synchronous contract.
    public init(fileURL: URL? = nil, loadsAsynchronously: Bool = false) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        if loadsAsynchronously {
            loadInBackground()
        } else {
            load()
        }
    }

    /// Awaits the initial snapshot when it is loaded asynchronously.
    public func waitForLoad() async {
        await withCheckedContinuation { continuation in
            // Check and enqueue under the same lock; otherwise a completion
            // between them drains an empty list and this waiter hangs forever.
            let alreadyLoaded = loadLock.withLock {
                guard !loadedStorage else { return true }
                loadWaiters.append(continuation)
                return false
            }
            if alreadyLoaded { continuation.resume() }
        }
    }

    deinit {
        pendingSave?.cancel()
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
            let base =
                fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(
                    "Library/Application Support", isDirectory: true)
            dir = base.appendingPathComponent("com.cacr92.quickreply", isDirectory: true)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("phrases.json")
    }

    // MARK: - Queries

    /// Groups are derived from the phrases that use them, so every surface
    /// (sidebar, editor menu, peek chips, status menu) shows the same list and
    /// an empty group disappears once its last phrase is moved away.
    public var groups: [String] { groupSnapshot.groups }

    public var groupSnapshot: PhraseGroupSnapshot {
        if let cachedGroupSnapshot { return cachedGroupSnapshot }
        let snapshot = PhraseGroupSnapshot(phrases: phrases)
        cachedGroupSnapshot = snapshot
        return snapshot
    }

    /// Manual order; tie-breaks keep the list stable when imported data reuses
    /// a sortOrder.
    public static func isOrderedBefore(_ a: Phrase, _ b: Phrase) -> Bool {
        if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
        return a.createdAt < b.createdAt
    }

    public static func manualOrdered(_ phrases: [Phrase]) -> [Phrase] {
        phrases.sorted(by: isOrderedBefore)
    }

    public func sortedPhrases() -> [Phrase] {
        Self.manualOrdered(phrases)
    }

    public func phrase(id: UUID) -> Phrase? {
        phrases.first { $0.id == id }
    }

    // MARK: - CRUD

    public static let readOnlyMessage = "数据文件处于只读保护状态，未写入。"

    private func permitWrite() -> Bool {
        guard isReadOnly else { return true }
        saveError = Self.readOnlyMessage
        return false
    }

    private static func reserveID(_ phrase: inout Phrase, in used: inout Set<UUID>) {
        while !used.insert(phrase.id).inserted { phrase.id = UUID() }
    }

    public func add(_ phrase: Phrase) {
        guard permitWrite() else { return }
        var phrase = phrase
        while self.phrase(id: phrase.id) != nil { phrase.id = UUID() }
        phrase.group = Self.normalizedGroup(phrase.group)
        if phrase.sortOrder == 0 {
            phrase.sortOrder = nextSortOrder()
        }
        phrases.append(phrase)
        save()
    }

    /// Imported data may carry values up to `Int.max`; renumber once before any
    /// `+ 1` so growing the list can never trap on integer overflow.
    private func nextSortOrder() -> Int {
        normalizeSortOrdersIfNeeded(reserving: 1)
        return (phrases.map(\.sortOrder).max() ?? 0) + 1
    }

    /// `headroom` is the number of orders about to be appended; a single
    /// import can need many, so checking only for exact `Int.max` is late.
    private func normalizeSortOrdersIfNeeded(reserving headroom: Int = 1) {
        guard (phrases.map(\.sortOrder).max() ?? 0) > Int.max - headroom else { return }
        let ordered = sortedPhrases().map(\.id)
        var indexByID: [UUID: Int] = [:]
        for (index, phrase) in phrases.enumerated() { indexByID[phrase.id] = index }
        for (order, id) in ordered.enumerated() {
            if let index = indexByID[id] { phrases[index].sortOrder = order }
        }
    }

    /// Returns the draft even if storage is protected. Callers displaying it
    /// must check isReadOnly before selecting a new record.
    @discardableResult
    public func addNew(
        title: String = "",
        content: String = "",
        group: String? = nil,
        pressEnterAfter: Bool = false
    ) -> Phrase {
        var phrase = Phrase(
            title: title,
            content: content,
            group: Self.normalizedGroup(group),
            pressEnterAfter: pressEnterAfter
        )
        guard permitWrite() else { return phrase }
        phrase.sortOrder = nextSortOrder()
        phrases.append(phrase)
        save()
        return phrase
    }

    public func update(_ phrase: Phrase, persist: Bool = true) {
        guard permitWrite() else { return }
        guard let index = phrases.firstIndex(where: { $0.id == phrase.id }) else { return }
        var phrase = phrase
        phrase.group = Self.normalizedGroup(phrase.group)
        phrases[index] = phrase
        if persist {
            save()
        } else {
            scheduleSave()
        }
    }

    /// Defers a draft write so typing does not re-encode the whole store per
    /// keystroke; callers flush on commit, window close or app termination.
    public func scheduleSave(after delay: TimeInterval = PhraseStore.draftSaveDelay) {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingSave = nil
            self.writeScheduledSnapshot()
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Flushes the pending debounce. Only termination/close need to wait for
    /// the background write; interactive commits must not block the main thread
    /// on encoding a large store.
    public func flushPendingSave(waitForCompletion: Bool = true) {
        if pendingSave != nil {
            pendingSave?.cancel()
            pendingSave = nil
            writeScheduledSnapshot()
        }
        if waitForCompletion {
            // Queue today's backup before the barrier: otherwise the write
            // completion posts back to main and termination may exit first.
            createDailyBackupIfNeeded()
            writeQueue.sync {}
        }
    }

    /// Encodes and writes a snapshot on the serial queue. Kept off the main
    /// thread because image/RTF attachments make the JSON large.
    private func writeScheduledSnapshot() {
        guard permitWrite() else { return }
        writeGeneration += 1
        let generation = writeGeneration
        let snapshot = phrases
        let url = fileURL
        writeQueue.async { [weak self] in
            let failure = Self.write(snapshot, to: url)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.writeGeneration == generation else { return }
                self.applyWriteResult(failure)
            }
        }
    }

    private func applyWriteResult(_ failure: String?) {
        guard let failure else {
            saveError = nil
            createDailyBackupIfNeeded()
            return
        }
        saveError = "保存失败：\(failure)"
        NSLog("PhraseStore save failed: \(failure)")
    }

    private static func write(_ snapshot: [Phrase], to url: URL) -> String? {
        do {
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func delete(id: UUID) {
        guard permitWrite() else { return }
        phrases.removeAll { $0.id == id }
        save()
    }

    public func delete(ids: Set<UUID>) {
        guard permitWrite() else { return }
        guard !ids.isEmpty else { return }
        phrases.removeAll { ids.contains($0.id) }
        save()
    }

    /// Re-inserts a deleted phrase (used by undo); the original order is kept.
    public func restore(_ phrase: Phrase, at index: Int? = nil) {
        guard permitWrite() else { return }
        guard !phrases.contains(where: { $0.id == phrase.id }) else { return }
        let position = min(max(index ?? phrases.count, 0), phrases.count)
        phrases.insert(phrase, at: position)
        save()
    }

    public func setFavorite(ids: Set<UUID>, isFavorite: Bool) {
        guard permitWrite() else { return }
        guard !ids.isEmpty else { return }
        var updated = phrases
        var changed = false
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].isFavorite = isFavorite
            changed = true
        }
        guard changed else { return }
        phrases = updated
        save()
    }

    public func setGroup(ids: Set<UUID>, group: String?) {
        guard permitWrite() else { return }
        guard !ids.isEmpty else { return }
        let target = Self.normalizedGroup(group)
        var updated = phrases
        var changed = false
        for index in updated.indices where ids.contains(updated[index].id) {
            updated[index].group = target
            changed = true
        }
        guard changed else { return }
        phrases = updated
        save()
    }

    /// Renames a group in place; an empty target removes the group.
    public func renameGroup(_ old: String, to new: String) {
        guard permitWrite() else { return }
        let target = Self.normalizedGroup(new)
        var updated = phrases
        var changed = false
        let source = Self.normalizedGroup(old)
        for index in updated.indices where Self.normalizedGroup(updated[index].group) == source {
            updated[index].group = target
            changed = true
        }
        guard changed else { return }
        phrases = updated
        save()
    }

    /// Removes a group without deleting its phrases (they become ungrouped).
    public func deleteGroup(_ group: String) {
        renameGroup(group, to: "")
    }

    public func mergeGroups(_ groups: [String], into target: String) {
        guard permitWrite() else { return }
        guard let destination = Self.normalizedGroup(target), !destination.isEmpty else { return }
        let sources = Set(groups.compactMap(Self.normalizedGroup))
        var updated = phrases
        var changed = false
        for index in updated.indices {
            guard let current = Self.normalizedGroup(updated[index].group), sources.contains(current) else {
                continue
            }
            updated[index].group = destination
            changed = true
        }
        guard changed else { return }
        phrases = updated
        save()
    }

    public static func normalizedGroup(_ group: String?) -> String? {
        let trimmed = group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Titles of the built-in filters shown next to real groups in the sidebar,
    /// peek chips and status menu; a group with one of these names is ambiguous.
    public static let reservedGroupNames: Set<String> = ["全部", "未分组", "收藏", "最近", "剪贴板"]

    public static func isReservedGroupName(_ group: String?) -> Bool {
        guard let group = normalizedGroup(group) else { return false }
        return reservedGroupNames.contains(group)
    }

    /// Disambiguate imported groups only for display; raw names remain filter and export keys.
    public static func groupTitle(_ group: String?, among groups: @autoclosure () -> [String]) -> String {
        guard let group = normalizedGroup(group) else { return "未分组" }
        guard reservedGroupNames.contains(group) else { return group }
        let taken = Set(groups())
        var title = "\(group)（分组）"
        var index = 2
        while taken.contains(title) {
            title = "\(group)（分组 \(index)）"
            index += 1
        }
        return title
    }

    public static func isUngrouped(_ group: String?) -> Bool {
        normalizedGroup(group) == nil
    }

    /// Remembers the values typed into a phrase's custom-variable form.
    public func setLastVariables(id: UUID, values: [String: String]) {
        guard permitWrite() else { return }
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = values.filter { !$0.value.isEmpty }
        phrases[index].lastVariables = cleaned.isEmpty ? nil : cleaned
        save()
    }

    public func toggleFavorite(id: UUID) {
        guard permitWrite() else { return }
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[index].isFavorite.toggle()
        save()
    }

    public func touch(id: UUID) {
        guard permitWrite() else { return }
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        phrases[index].lastUsedAt = Date()
        // Imported JSON may carry an extreme count; never trap on Int overflow.
        if phrases[index].useCount < Int.max { phrases[index].useCount += 1 }
        // Usage metadata is not worth blocking the paste path on a full-store
        // encode; it lands with the next debounce flush (or on termination).
        scheduleSave()
    }

    // MARK: - Ordering

    /// Reorders the visible subset and rewrites the global order around it.
    /// onMove semantics: `toOffset` is the index in the original array.
    public func move(fromOffsets: IndexSet, toOffset: Int, within visibleIds: [UUID]) {
        guard permitWrite() else { return }
        guard !visibleIds.isEmpty else { return }

        let reordered = Self.reordering(visibleIds, fromOffsets: fromOffsets, toOffset: toOffset)

        var global = sortedPhrases().map(\.id)
        let visibleSet = Set(visibleIds)
        var iterator = reordered.makeIterator()
        for index in global.indices where visibleSet.contains(global[index]) {
            if let next = iterator.next() { global[index] = next }
        }
        var indexByID: [UUID: Int] = [:]
        for (index, phrase) in phrases.enumerated() { indexByID[phrase.id] = index }
        var updated = phrases
        for (order, id) in global.enumerated() {
            if let index = indexByID[id] { updated[index].sortOrder = order }
        }
        phrases = updated
        save()
    }

    static func reordering<T>(_ array: [T], fromOffsets: IndexSet, toOffset: Int) -> [T] {
        // A drag session can outlive the visible list (a favorite toggle or a
        // search change shortens it); stale indices must be ignored, not trap.
        let offsets = fromOffsets.sorted().filter { array.indices.contains($0) }
        guard !offsets.isEmpty else { return array }
        var result = array
        let moving = offsets.map { result[$0] }
        for index in offsets.sorted(by: >) {
            result.remove(at: index)
        }
        let adjusted = toOffset - offsets.filter { $0 < toOffset }.count
        result.insert(contentsOf: moving, at: max(0, min(adjusted, result.count)))
        return result
    }

    // MARK: - Import / Export

    public func exportJSON() throws -> Data {
        try Self.encodeJSON(sortedPhrases())
    }

    /// Exports an explicit subset (e.g. the current filter) without reordering.
    public func exportJSON(_ phrases: [Phrase]) throws -> Data {
        try Self.encodeJSON(phrases, preservingArrayOrder: true)
    }

    /// Decoding is static so importers can parse large backups off the main thread.
    public static func decodeJSON(_ data: Data) throws -> [Phrase] {
        try decoder.decode([Phrase].self, from: data)
    }

    public static func encodeJSON(_ phrases: [Phrase], preservingArrayOrder: Bool = false) throws -> Data {
        guard preservingArrayOrder else { return try encoder.encode(phrases) }
        // A filtered export can be in search or usage order, unlike a library snapshot.
        var ordered = phrases
        for index in ordered.indices { ordered[index].sortOrder = index + 1 }
        return try encoder.encode(ordered)
    }

    @discardableResult
    public func importJSON(_ data: Data) throws -> Int {
        try importParsed(Self.decodeJSON(data))
    }

    /// Applies already-decoded phrases, keeping the JSON import dedupe rules.
    @discardableResult
    public func importParsed(_ imported: [Phrase]) -> Int {
        guard permitWrite() else { return 0 }
        var existing = Set(phrases.map(\.id))
        normalizeSortOrdersIfNeeded(reserving: imported.count)
        var maxOrder = phrases.map(\.sortOrder).max() ?? 0
        // Daily backups copy the library as written, whose array stays in insertion order after a drag.
        var additions = imported.filter { existing.insert($0.id).inserted }
        additions.sort(by: Self.isOrderedBefore)
        for index in additions.indices {
            maxOrder += 1
            additions[index].sortOrder = maxOrder
            additions[index].group = Self.normalizedGroup(additions[index].group)
        }
        // One @Published emission; subscribers would otherwise rescan the
        // growing list once per imported row.
        if !additions.isEmpty {
            phrases.append(contentsOf: additions)
            save()
        }
        return additions.count
    }

    /// One phrase per non-empty line, deduplicated by the same identity rules
    /// as every other import so importing the same text twice adds nothing.
    @discardableResult
    public func importLines(_ text: String) -> ImportSummary {
        guard permitWrite() else { return ImportSummary(added: 0, skipped: 0) }
        return importLines(PreparedLines(text))
    }

    public struct PreparedLines: Sendable {
        let phrases: [Phrase]
        let repetitions: Int

        public init(_ text: String) {
            // Avoid a second full array of lines and allocate only one UUID per distinct phrase.
            let scanner = Scanner(string: text)
            scanner.charactersToBeSkipped = .newlines
            var seen = Set<String>()
            var rows: [Phrase] = []
            var duplicates = 0
            while let line = scanner.scanUpToCharacters(from: .newlines) {
                let content = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else { continue }
                if seen.insert(content).inserted {
                    rows.append(Phrase(content: content))
                } else {
                    duplicates += 1
                }
            }
            phrases = rows
            repetitions = duplicates
        }
    }

    @discardableResult
    public func importLines(_ lines: PreparedLines) -> ImportSummary {
        guard permitWrite() else { return ImportSummary(added: 0, skipped: 0) }
        let result = importUnique(lines.phrases)
        return ImportSummary(added: result.added, skipped: result.skipped + lines.repetitions)
    }

    /// Appends phrases that are not already present (title + content + group),
    /// so importing the same Excel export twice doesn't create duplicates.
    @discardableResult
    public func importUnique(_ newPhrases: [Phrase]) -> ImportSummary {
        guard permitWrite() else { return ImportSummary(added: 0, skipped: 0) }
        var keys = Set(phrases.map(Self.identityKey))
        var used = Set(phrases.map(\.id))
        normalizeSortOrdersIfNeeded(reserving: newPhrases.count)
        var maxOrder = phrases.map(\.sortOrder).max() ?? 0
        var additions: [Phrase] = []
        var skipped = 0
        for var phrase in newPhrases {
            let key = Self.identityKey(phrase)
            guard !keys.contains(key) else {
                skipped += 1
                continue
            }
            keys.insert(key)
            Self.reserveID(&phrase, in: &used)
            maxOrder += 1
            phrase.sortOrder = maxOrder
            phrase.group = Self.normalizedGroup(phrase.group)
            additions.append(phrase)
        }
        if !additions.isEmpty {
            phrases.append(contentsOf: additions)
            save()
        }
        return ImportSummary(added: additions.count, skipped: skipped)
    }

    /// A struct keeps the fields apart; joining them with a delimiter lets
    /// content that contains the delimiter produce a colliding key.
    private struct IdentityKey: Hashable {
        let title: String
        let content: String
        let group: String
    }

    private static func identityKey(_ phrase: Phrase) -> IdentityKey {
        IdentityKey(
            title: phrase.title.trimmingCharacters(in: .whitespacesAndNewlines),
            content: phrase.content,
            group: Self.normalizedGroup(phrase.group) ?? ""
        )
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

    private enum LoadOutcome {
        case missing
        case phrases([Phrase])
        case corrupt
        // Unreadable is not the same as corrupt: the file may be recoverable,
        // so it must never be moved aside and reseeded over.
        case readFailed(String)
    }

    private static func readSnapshot(at url: URL) -> LoadOutcome {
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .readFailed(error.localizedDescription)
        }
        do {
            return .phrases(try decoder.decode([Phrase].self, from: data))
        } catch {
            return .corrupt
        }
    }

    private func loadInBackground() {
        let url = fileURL
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome = Self.readSnapshot(at: url)
            await MainActor.run { [weak self] in
                self?.apply(outcome)
            }
        }
    }

    private func load() {
        apply(Self.readSnapshot(at: fileURL))
    }

    private func apply(_ outcome: LoadOutcome) {
        defer { finishLoading() }
        switch outcome {
        case .missing:
            seed()
        case .phrases(let loaded):
            // Older files may still carry untrimmed group names; normalize on
            // load so drafts and the stored copy never disagree forever.
            var used = Set<UUID>()
            var repaired = 0
            phrases = loaded.map { original in
                var phrase = original
                Self.reserveID(&phrase, in: &used)
                if phrase.id != original.id { repaired += 1 }
                phrase.group = Self.normalizedGroup(phrase.group)
                return phrase
            }
            if repaired > 0 {
                recoveryNotice = "已为 \(repaired) 条标识重复的短语重新分配标识，原有内容已保留。"
                save()
            }
        case .corrupt:
            recoverCorruptFile()
        case .readFailed(let message):
            isReadOnly = true
            // Report once through the recovery channel: setting `saveError`
            // too would raise a second "保存失败" alert for a read failure.
            recoveryNotice =
                "数据文件无法读取（\(message)），为保护数据已停止写入，请检查文件权限或占用情况后重启应用。"
        }
    }

    private func finishLoading() {
        let waiters = loadLock.withLock {
            loadedStorage = true
            let waiters = loadWaiters
            loadWaiters.removeAll()
            return waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    private func recoverCorruptFile() {
        let fm = FileManager.default
        // Keep every incident's unreadable file. A fixed name would force us to
        // delete the previous backup before knowing the move can succeed.
        let backup = Self.corruptBackupURL(for: fileURL)
        do {
            try fm.moveItem(at: fileURL, to: backup)
            recoveryNotice =
                "数据文件无法读取，原文件已备份为 \(backup.lastPathComponent)，并重建了示例数据。"
        } catch {
            // Never seed over the source when its only backup failed. This is
            // one incident, so report it through the recovery notice only;
            // setting `saveError` too would raise a second alert for the same
            // cause. Blocked writes still surface `saveError` when attempted.
            isReadOnly = true
            recoveryNotice =
                "数据文件无法读取，且无法备份原文件（\(error.localizedDescription)）；为保护数据已停止写入，请先手动备份 \(fileURL.path)。"
            return
        }
        seed()
    }

    /// A unique name per incident so a failed move never destroys an earlier
    /// backup and a successful one never overwrites it.
    static func corruptBackupURL(for url: URL, now: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let directory = url.deletingLastPathComponent()
        let base = "\(url.lastPathComponent).corrupt-\(formatter.string(from: now))"
        var candidate = directory.appendingPathComponent(base)
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(base)-\(suffix)")
            suffix += 1
        }
        return candidate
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

    /// Production enables this so UI-triggered saves encode large attachment
    /// payloads on the write queue instead of blocking the main thread. Core
    /// callers keep the synchronous contract, which also makes failures
    /// immediately visible.
    public var savesInBackground = false

    /// Returns false when the write was refused or failed synchronously. With
    /// `savesInBackground` a true result only means the snapshot was queued;
    /// failures surface later through `saveError`.
    @discardableResult
    public func save() -> Bool {
        guard permitWrite() else { return false }
        // A synchronous save supersedes any scheduled snapshot; serialize with
        // in-flight writes so a stale snapshot cannot land after this one.
        pendingSave?.cancel()
        pendingSave = nil
        if savesInBackground, Thread.isMainThread {
            // The completion reports failures through `saveError` on main.
            writeScheduledSnapshot()
            return true
        }
        writeGeneration += 1
        let snapshot = phrases
        let failure = writeQueue.sync { Self.write(snapshot, to: fileURL) }
        if let failure {
            saveError = "保存失败：\(failure)"
            NSLog("PhraseStore save failed: \(failure)")
            return false
        }
        saveError = nil
        createDailyBackupIfNeeded()
        return true
    }

    /// Awaits every queued write and the main-queue completion it posts, so
    /// callers observe the final `saveError` / backup state.
    public func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            writeQueue.async {
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    /// A write posts its result to main, which can enqueue a backup. Drain
    /// both phases, including edits made while the first snapshot was writing.
    @MainActor public func saveBeforeTermination() async -> Bool {
        await waitForLoad()
        guard !isReadOnly else { return true }
        if saveError != nil && pendingSave == nil { writeScheduledSnapshot() }
        while true {
            flushPendingSave(waitForCompletion: false)
            let generation = writeGeneration
            await waitForPendingWrites()
            if backupInFlight { await waitForPendingWrites() }
            if generation == writeGeneration && pendingSave == nil { return saveError == nil }
        }
    }

    private func createDailyBackupIfNeeded() {
        let day = Calendar.current.startOfDay(for: Date())
        guard !isReadOnly, lastBackupDay != day, !backupInFlight else { return }
        backupInFlight = true
        let url = fileURL
        // Many attachment-heavy libraries make the JSON large; copying it on the
        // main thread would stall the UI once per day.
        writeQueue.async { [weak self] in
            let created = Self.createDailyBackup(at: url, now: Date(), keep: 7)
            DispatchQueue.main.async {
                guard let self else { return }
                self.backupInFlight = false
                // Only remember the day once the snapshot really exists; a
                // transient failure must not suppress backups until tomorrow.
                if created { self.lastBackupDay = day }
            }
        }
    }

    /// Keeps one snapshot per day, retaining the newest `keep` files.
    /// Returns false when the snapshot could not be written.
    @discardableResult
    public func createDailyBackup(now: Date = Date(), keep: Int = 7) -> Bool {
        !isReadOnly && Self.createDailyBackup(at: fileURL, now: now, keep: keep)
    }

    static func createDailyBackup(
        at url: URL,
        now: Date,
        keep: Int,
        copyItem: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) -> Bool {
        let fm = FileManager.default
        func type(of item: URL) -> FileAttributeType? {
            try? fm.attributesOfItem(atPath: item.path)[.type] as? FileAttributeType
        }
        guard type(of: url) == .typeRegular else { return false }
        let directory = url.deletingLastPathComponent().appendingPathComponent("Backups", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return false
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        guard type(of: directory) == .typeDirectory else { return false }
        let destination = directory.appendingPathComponent("phrases-\(formatter.string(from: now)).json")
        if let existing = type(of: destination) {
            guard existing == .typeRegular else { return false }
        } else {
            // Copy to a temp name so a failed copy cannot leave a partial file
            // that the existence check would treat as a complete backup.
            let temp = directory.appendingPathComponent(".\(UUID()).tmp")
            do {
                try copyItem(url, temp)
                try fm.moveItem(at: temp, to: destination)
            } catch {
                try? fm.removeItem(at: temp)
                return false
            }
        }

        // keep <= 0 would delete the snapshot just written; treat it as "keep all".
        guard keep > 0 else { return true }

        let files =
            (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
            .filter { file in
                let name = file.lastPathComponent
                guard name.count == 23, name.hasPrefix("phrases-"), name.hasSuffix(".json"),
                    let date = formatter.date(from: String(name.dropFirst(8).dropLast(5))),
                    name == "phrases-\(formatter.string(from: date)).json"
                else { return false }
                return type(of: file) == .typeRegular
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        for stale in files.dropLast(max(0, keep)) {
            try? fm.removeItem(at: stale)
        }
        return true
    }
}
