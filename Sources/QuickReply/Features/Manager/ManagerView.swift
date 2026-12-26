import AppKit
import KeyboardShortcuts
import QuickReplyCore
import SwiftUI
import UniformTypeIdentifiers

struct ManagerView: View {
    @ObservedObject var viewModel: ManagerViewModel
    @FocusState private var contentFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            phraseColumn
            Divider()
            editor
        }
        .frame(minWidth: 900, minHeight: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if viewModel.selectedId == nil, let first = viewModel.visiblePhrases.first {
                viewModel.selectedId = first.id
                viewModel.selectionChanged(to: first.id)
            }
        }
        .onDisappear { viewModel.commitDraft() }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "text.bubble.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 30, height: 30)
                    .background(
                        Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(AppInfo.displayName)
                        .font(.headline)
                    Text("快捷短语")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)

            List {
                Section("短语") {
                    sidebarRow("全部", icon: "square.grid.2x2", filter: .all)
                        .accessibilityIdentifier("sidebarFilter_all")
                    sidebarRow("收藏", icon: "star", filter: .favorites)
                        .accessibilityIdentifier("sidebarFilter_favorites")
                    if viewModel.ungroupedCount > 0 {
                        sidebarRow("未分组", icon: "tray", filter: .ungrouped)
                            .accessibilityIdentifier("sidebarFilter_ungrouped")
                    }
                }
                if !viewModel.groups.isEmpty {
                    Section("分组") {
                        ForEach(viewModel.groups, id: \.self) { group in
                            sidebarRow(groupTitle(group), icon: "folder", filter: .group(group))
                                .accessibilityIdentifier("sidebarGroup_\(group)")
                                .contextMenu {
                                    groupMenu(group)
                                }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .frame(width: 190)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func sidebarRow(_ title: String, icon: String, filter: ManagerFilter) -> some View {
        let selected = viewModel.filter == filter
        return Button {
            viewModel.switchFilter(filter)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.caption.weight(.medium))
                    .frame(width: 14)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.callout.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(viewModel.count(for: filter))")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(
                selected ? Color.accentColor.opacity(0.15) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 5, bottom: 1, trailing: 5))
    }

    @ViewBuilder
    private func groupMenu(_ group: String) -> some View {
        Button("重命名分组…") { promptRenameGroup(group) }
        Button("删除分组（保留短语）", role: .destructive) { confirmDeleteGroup(group) }
        if viewModel.groups.count > 1 {
            Menu("合并到") {
                ForEach(viewModel.groups.filter { $0 != group }, id: \.self) { target in
                    Button(groupTitle(target)) { viewModel.mergeGroups([group], into: target) }
                }
            }
        }
    }

    // MARK: - Phrase list

    private var phraseColumn: some View {
        VStack(spacing: 0) {
            if let warning = viewModel.dataWarning {
                dataWarningBanner(warning)
            }
            searchHeader
            Divider()
            phraseList
            if viewModel.isBatchMode {
                batchBar
            }
            if viewModel.canUndoDelete {
                undoBar
            }
        }
        .frame(minWidth: 300)
    }

    private func dataWarningBanner(_ warning: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(warning)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            Button("知道了") { viewModel.dismissDataWarning() }
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.10))
    }

    private var undoBar: some View {
        HStack(spacing: 8) {
            Text("已删除「\(viewModel.undoDeleteTitle)」")
                .font(.caption)
                .lineLimit(1)
            Spacer()
            Button("撤销") { viewModel.undoDelete() }
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var batchBar: some View {
        let selected = viewModel.visibleBatchSelection
        return HStack(spacing: 8) {
            Text("已选 \(selected.count) 条")
                .font(.caption)
                .monospacedDigit()
            Button("全选") { viewModel.selectAllVisible() }
                .controlSize(.small)
            Spacer()
            Button {
                viewModel.batchSetFavorite(true)
            } label: {
                Image(systemName: "star")
            }
            .controlSize(.small)
            .help("收藏所选")
            .accessibilityLabel("收藏所选")
            .disabled(selected.isEmpty)

            Menu {
                Button("未分组") { viewModel.batchMove(toGroup: nil) }
                ForEach(viewModel.groups, id: \.self) { group in
                    Button(groupTitle(group)) { viewModel.batchMove(toGroup: group) }
                }
            } label: {
                Image(systemName: "folder")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("移动到分组")
            .accessibilityLabel("移动到分组")
            .disabled(selected.isEmpty)

            Button(role: .destructive) {
                confirmBatchDelete()
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .help("删除所选")
            .accessibilityLabel("删除所选")
            .disabled(selected.isEmpty)

            Button("完成") { viewModel.isBatchMode = false }
                .controlSize(.small)
                .accessibilityLabel("退出批量选择")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var searchHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    TextField("搜索标题、内容或拼音", text: $viewModel.searchText)
                        .textFieldStyle(.plain)
                        .font(.callout)
                        .accessibilityLabel("搜索短语")
                    if !viewModel.searchText.isEmpty {
                        Button {
                            viewModel.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("清空搜索")
                        .accessibilityLabel("清空搜索")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    Color.primary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )

                Button {
                    viewModel.newPhrase()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut("n", modifiers: .command)
                .help("新增短语（⌘N）")
                .accessibilityLabel("新增短语")

                Button {
                    viewModel.isBatchMode.toggle()
                } label: {
                    Image(systemName: viewModel.isBatchMode ? "checklist.checked" : "checklist")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(viewModel.isBatchMode ? Color.accentColor : Color.secondary)
                .help("批量选择")
                .accessibilityLabel("批量选择")
                .accessibilityIdentifier("batchModeButton")

                Menu {
                    Button("从文件导入…") { chooseImportFile() }
                        .disabled(viewModel.isImporting)
                    Button("从剪贴板新建（保留格式）…") {
                        Task {
                            guard !viewModel.isCreatingFromClipboard else { return }
                            // Keep the view model's specific rejection message.
                            if await viewModel.createPhraseFromPasteboard() == nil,
                                !viewModel.statusIsError
                            {
                                viewModel.showStatus("剪贴板里没有可保存的内容")
                            }
                        }
                    }
                    .disabled(viewModel.isCreatingFromClipboard)
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("导入文件，或从剪贴板新建")
                .accessibilityLabel("导入短语")
                .accessibilityIdentifier("importMenu")

                Menu {
                    Button("导出全部…") { chooseExportFile(phrases: nil) }
                        .disabled(viewModel.isExporting)
                    Button("导出当前筛选（\(viewModel.visiblePhrases.count) 条）…") {
                        chooseExportFile(phrases: viewModel.visiblePhrases)
                    }
                    .disabled(viewModel.visiblePhrases.isEmpty || viewModel.isExporting)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("导出 JSON")
                .accessibilityLabel("导出 JSON")
                .accessibilityIdentifier("exportMenu")
            }
            HStack(spacing: 5) {
                Text(filterTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text("\(viewModel.visiblePhrases.count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Menu {
                    Picker("排序", selection: $viewModel.sort) {
                        ForEach(ManagerSort.allCases) { sort in
                            Text(sort.label).tag(sort)
                        }
                    }
                } label: {
                    Label(viewModel.sort.label, systemImage: "arrow.up.arrow.down")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("排序方式")
                .accessibilityIdentifier("managerSortMenu")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var filterTitle: String {
        switch viewModel.filter {
        case .all: return "全部短语"
        case .favorites: return "收藏"
        case .ungrouped: return "未分组"
        case .group(let group): return groupTitle(group)
        }
    }

    private var listSelection: Binding<UUID?> {
        Binding(
            get: { viewModel.selectedId },
            set: { viewModel.userSelectionChanged(to: $0) }
        )
    }

    private var phraseList: some View {
        List(selection: listSelection) {
            ForEach(viewModel.visiblePhrases) { phrase in
                phraseRow(phrase)
                    .moveDisabled(!viewModel.canReorder)
                    .tag(phrase.id)
                    .contextMenu {
                        Button(phrase.isFavorite ? "取消收藏" : "收藏") {
                            viewModel.toggleFavorite(phrase.id)
                        }
                        Button("创建副本") {
                            viewModel.duplicate(id: phrase.id)
                        }
                        Divider()
                        Button("删除", role: .destructive) {
                            confirmDelete(id: phrase.id)
                        }
                    }
            }
            .onMove { from, to in
                viewModel.move(fromOffsets: from, toOffset: to)
            }
        }
        .listStyle(.inset)
        .onChange(of: viewModel.selectedId) { _, newValue in
            viewModel.selectionChanged(to: newValue)
        }
        .onDeleteCommand {
            if let id = viewModel.selectedId {
                confirmDelete(id: id)
            }
        }
        .overlay {
            if viewModel.visiblePhrases.isEmpty {
                emptyListState
            }
        }
    }

    private func phraseRow(_ phrase: Phrase) -> some View {
        HStack(spacing: 8) {
            if viewModel.isBatchMode {
                Button {
                    viewModel.toggleBatchSelection(phrase.id)
                } label: {
                    Image(
                        systemName: viewModel.batchSelection.contains(phrase.id)
                            ? "checkmark.circle.fill" : "circle"
                    )
                    .font(.callout)
                    .foregroundStyle(
                        viewModel.batchSelection.contains(phrase.id)
                            ? Color.accentColor : Color.secondary
                    )
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    viewModel.batchSelection.contains(phrase.id) ? "取消选择" : "选择此短语"
                )
                .accessibilityIdentifier("selectPhraseCheckbox")
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text.highlighted(
                        TextPreview.singleLine(phrase.displayTitle), query: viewModel.searchText
                    )
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    if phrase.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("已收藏")
                    }
                }
                if !phrase.displayContent.isEmpty && phrase.displayContent != phrase.displayTitle {
                    Text.highlighted(
                        TextPreview.singleLine(phrase.displayContent),
                        query: viewModel.searchText
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if phrase.imageData != nil {
                Image(systemName: "photo")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("图片短语")
                    .accessibilityLabel("图片短语")
            } else if phrase.rtfData != nil {
                Image(systemName: "textformat")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("保留格式")
                    .accessibilityLabel("保留格式")
            }
            if phrase.pressEnterAfter {
                Image(systemName: "return")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("填入后自动回车")
                    .accessibilityLabel("填入后自动回车")
            }
            if viewModel.sort == .mostUsed && phrase.useCount > 0 {
                Text("\(phrase.useCount) 次")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if let group = PhraseStore.normalizedGroup(phrase.group) {
                Text(groupTitle(group))
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.07)))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private var emptyListState: some View {
        VStack(spacing: 8) {
            Image(systemName: viewModel.emptyListIcon)
                .font(.title2.weight(.light))
                .foregroundStyle(.tertiary)
            Text(viewModel.emptyListTitle)
                .font(.body.weight(.medium))
            Text(viewModel.emptyListHint)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if viewModel.canCreateFromEmptyState {
                Button("新建短语") { viewModel.newPhrase() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92))
    }

    // MARK: - Editor

    @ViewBuilder
    private var editor: some View {
        if let phrase = viewModel.editing {
            VStack(alignment: .leading, spacing: 0) {
                editorHeader(phrase)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        field("标题") {
                            TextField("给短语起个名字（可留空）", text: viewModel.titleBinding)
                                .textFieldStyle(.roundedBorder)
                        }
                        field("分组") {
                            Menu {
                                Button {
                                    viewModel.groupBinding.wrappedValue = ""
                                } label: {
                                    if PhraseStore.isUngrouped(phrase.group) {
                                        Label("未分组", systemImage: "checkmark")
                                    } else {
                                        Text("未分组")
                                    }
                                }
                                Divider()
                                ForEach(viewModel.groups, id: \.self) { group in
                                    Button {
                                        viewModel.groupBinding.wrappedValue = group
                                    } label: {
                                        if PhraseStore.normalizedGroup(phrase.group) == group {
                                            Label(groupTitle(group), systemImage: "checkmark")
                                        } else {
                                            Text(groupTitle(group))
                                        }
                                    }
                                }
                                Divider()
                                Button("新增分组…") { promptNewGroup() }
                            } label: {
                                HStack(spacing: 6) {
                                    Text(groupTitle(phrase.group))
                                        .foregroundStyle(
                                            (phrase.group ?? "").isEmpty ? .secondary : .primary
                                        )
                                        .lineLimit(1)
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(Color(nsColor: .separatorColor))
                                )
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("groupMenuButton")
                            .accessibilityLabel("分组")
                            .help("选择分组")
                        }
                        field("内容") {
                            VStack(alignment: .leading, spacing: 6) {
                                if phrase.hasAttachments {
                                    Label(
                                        phrase.imageData != nil
                                            ? "含图片，编辑内容会移除图片；保留格式的短语不展开模板变量"
                                            : "保留剪贴板格式，编辑内容会移除格式；保留格式的短语不展开模板变量",
                                        systemImage: phrase.imageData != nil ? "photo" : "textformat"
                                    )
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                }
                                contentEditor(phrase)
                                HStack {
                                    Text(
                                        "支持 {date} {time:HH:mm} {datetime} {clipboard}、{变量} 与 {变量=默认值}"
                                    )
                                    Spacer()
                                    Text("\(phrase.content.count) 字")
                                        .monospacedDigit()
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                        Toggle("填入后自动按回车（一键发送）", isOn: viewModel.pressEnterBinding)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .accessibilityIdentifier("pressEnterToggle")
                        field("全局快捷键") {
                            HStack(spacing: 8) {
                                KeyboardShortcuts.Recorder("填入此短语：", name: .phrase(phrase.id))
                                    .shortcutValidation { shortcut in
                                        phraseShortcutValidation(shortcut, for: phrase.id)
                                    }
                                    .accessibilityIdentifier("phraseShortcutRecorder")
                                Text("无需打开浮层，直接填入当前输入框")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(16)
                }
                Divider()
                editorFooter
            }
            .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
        } else {
            emptyEditorState
        }
    }

    /// Rejects a combo owned by another action before it is stored; the
    /// recorder shows the reason and keeps the previous shortcut.
    private func phraseShortcutValidation(
        _ shortcut: KeyboardShortcuts.Shortcut,
        for id: UUID
    ) -> KeyboardShortcuts.ValidationResult {
        HotKeys.validationResult(conflict: viewModel.shortcutConflict(for: shortcut, excluding: .phrase(id)))
    }

    private func editorHeader(_ phrase: Phrase) -> some View {
        HStack(spacing: 8) {
            Text("编辑短语")
                .font(.headline)
            Spacer()
            Button {
                viewModel.toggleFavorite(phrase.id)
            } label: {
                Image(systemName: phrase.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(phrase.isFavorite ? Color.yellow : Color.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help(phrase.isFavorite ? "取消收藏" : "收藏")
            .accessibilityLabel(phrase.isFavorite ? "取消收藏" : "收藏")

            Button {
                viewModel.duplicate(id: phrase.id)
            } label: {
                Image(systemName: "doc.on.doc")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("d", modifiers: .command)
            .help("创建副本（⌘D）")
            .accessibilityLabel("创建副本")

            Button {
                confirmDelete(id: phrase.id)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("删除短语")
            .accessibilityLabel("删除短语")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func groupTitle(_ group: String?) -> String {
        PhraseStore.groupTitle(group, among: viewModel.groups)
    }

    private func contentEditor(_ phrase: Phrase) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: viewModel.contentBinding)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .focused($contentFocused)
            if phrase.content.isEmpty && phrase.imageData == nil && phrase.rtfData == nil {
                Text("在这里输入短语内容…")
                    .font(.body)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 14)
                    .allowsHitTesting(false)
            }
        }
        .frame(minHeight: 220)
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    contentFocused ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.12),
                    lineWidth: contentFocused ? 1 : 0.5
                )
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: contentFocused)
    }

    private var editorFooter: some View {
        HStack(spacing: 10) {
            Label("自动保存", systemImage: "checkmark.circle")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(viewModel.statusMessage)
                .font(.caption2)
                .foregroundStyle(statusColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if let useCount = viewModel.editing?.useCount, useCount > 0 {
                Label("已填入 \(useCount) 次", systemImage: "arrowshape.turn.up.left")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Button("保存") {
                viewModel.save()
            }
            .controlSize(.small)
            .keyboardShortcut("s", modifiers: .command)
            .help("保存当前短语（⌘S）")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        viewModel.statusIsError ? .red : .secondary
    }

    private var emptyEditorState: some View {
        VStack(spacing: 10) {
            EmptyStateIcon(systemName: "square.and.pencil")
            Text("未选择短语")
                .font(.body.weight(.medium))
            Text("从中间选择一条，或按 ⌘N 新建")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            if !viewModel.statusMessage.isEmpty {
                Text(viewModel.statusMessage)
                    .font(.callout)
                    .foregroundStyle(statusColor)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("emptyEditorStatus")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Dialogs (UI belongs in the view; the view model stays testable)

    private func confirmDelete(id: UUID) {
        guard
            AppAlert.run(
                message: "删除这条短语？", informative: "删除后可在底部提示条中撤销。",
                buttons: ["删除", "取消"]) == .alertFirstButtonReturn
        else { return }
        viewModel.delete(id: id)
    }

    private func promptNewGroup() {
        let alert = AppAlert.make(
            message: "新增分组", informative: "输入分组名称，创建后会用于当前短语。",
            buttons: ["创建", "取消"])
        let field = NSTextField(string: "")
        field.placeholderString = "例如：售后"
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        viewModel.groupBinding.wrappedValue = name
    }

    private func promptRenameGroup(_ group: String) {
        let alert = AppAlert.make(
            message: "重命名分组", informative: "留空并确认会移除分组，短语移到未分组。",
            buttons: ["重命名", "取消"])
        let field = NSTextField(string: group)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        viewModel.renameGroup(group, to: field.stringValue)
    }

    private func confirmDeleteGroup(_ group: String) {
        guard
            AppAlert.run(
                message: "删除分组「\(group)」？", informative: "分组内的短语会移到未分组，不会被删除。",
                buttons: ["删除分组", "取消"]) == .alertFirstButtonReturn
        else { return }
        viewModel.deleteGroup(group)
    }

    private func confirmBatchDelete() {
        let ids = viewModel.visibleBatchSelection
        let count = ids.count
        guard count > 0 else { return }
        guard
            AppAlert.run(
                message: "删除所选的 \(count) 条短语？", informative: "批量删除无法撤销。",
                buttons: ["删除", "取消"]) == .alertFirstButtonReturn
        else { return }
        viewModel.batchDelete(confirmedIDs: ids)
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            .json,
            .plainText,
            UTType(filenameExtension: "xlsx") ?? .data,
        ]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in await viewModel.importFile(at: url) }
    }

    private func chooseExportFile(phrases: [Phrase]?) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue =
            phrases == nil ? "\(AppInfo.displayName) 短语.json" : "\(AppInfo.displayName) 筛选短语.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in await viewModel.exportFile(to: url, phrases: phrases) }
    }
}
