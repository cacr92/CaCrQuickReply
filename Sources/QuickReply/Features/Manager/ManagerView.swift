import AppKit
import KeyboardShortcuts
import QuickReplyCore
import SwiftUI
import UniformTypeIdentifiers

struct ManagerView: View {
    static let minimumContentSize = CGSize(width: 900, height: 580)

    @ObservedObject var viewModel: ManagerViewModel
    @FocusState private var contentFocused: Bool
    @State private var selectedRow: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prefersOpaqueSurfaces) private var opaque

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .zIndex(1)
            phraseColumn
            Divider()
            editor
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .background(.primary.opacity(0.025))
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: Self.minimumContentSize.width, minHeight: Self.minimumContentSize.height)
        .background(Color(nsColor: .controlBackgroundColor))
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
                ReplyMark(size: 28)
                Text("短语库")
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 17)
            .frame(height: 44)

            List {
                Section {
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
                    Section {
                        ForEach(viewModel.groups, id: \.self) { group in
                            sidebarRow(groupTitle(group), icon: "folder", filter: .group(group))
                                .accessibilityIdentifier("sidebarGroup_\(group)")
                                .contextMenu {
                                    groupMenu(group)
                                }
                        }
                    } header: {
                        Text("分组").foregroundStyle(.primary.opacity(0.76))
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .padding(.bottom, 10)
        .frame(width: 180)
        .background {
            // Keep the glass backdrop from changing the list's foreground appearance.
            Color.clear.modifier(ReplySurface(cornerRadius: 20, opaque: opaque))
            ReplyLight().clipShape(.rect(cornerRadius: 20))
        }
        .padding(.vertical, 10)
        .padding(.leading, 10)
    }

    private func sidebarRow(_ title: String, icon: String, filter: ManagerFilter) -> some View {
        let selected = viewModel.filter == filter
        return Button {
            viewModel.switchFilter(filter)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .symbolVariant(selected ? .fill : .none)
                    .frame(width: 18)
                    .foregroundStyle(filter == .favorites ? Color.orange : Color.accentColor)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.body.weight(selected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(viewModel.count(for: filter))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.75))
                    .fixedSize()
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 34)
            .background(selected ? Color.accentColor.opacity(0.17) : .clear, in: .rect(cornerRadius: 11))
            .overlay {
                if selected && opaque {
                    RoundedRectangle(cornerRadius: 11).strokeBorder(.primary)
                }
            }
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: selected)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .listRowInsets(EdgeInsets(top: 1, leading: 5, bottom: 1, trailing: 5))
    }

    @ViewBuilder
    private func groupMenu(_ group: String) -> some View {
        Button("重命名分组…") { promptGroupName(renaming: group) }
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
            phraseList
            if viewModel.isBatchMode {
                batchBar
            }
            if viewModel.canUndoDelete {
                undoBar
            }
        }
        .frame(minWidth: 300, idealWidth: 320, maxWidth: 328)
    }

    private func dataWarningBanner(_ warning: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(warning)
                .font(.callout)
                .lineLimit(3)
                .help(warning)
            Spacer(minLength: 0)
            Button("知道了") { viewModel.dismissDataWarning() }
                .controlSize(.small)
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.10))
    }

    private var undoBar: some View {
        HStack(spacing: 8) {
            Text("已删除「\(viewModel.undoDeleteTitle)」")
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Button("撤销") { viewModel.undoDelete() }
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var batchBar: some View {
        let selected = viewModel.visibleBatchSelection
        return HStack(spacing: 6) {
            Text("已选 \(selected.count) 条")
                .font(.callout.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
            Button("全选") { viewModel.selectAllVisible() }
                .controlSize(.small)
            Spacer(minLength: 0)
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
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .overlay(alignment: .top) { Divider() }
        .background(.bar)
    }

    private var searchHeader: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text(filterTitle)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(filterTitle)
                    .accessibilityAddTraits(.isHeader)
                Text("\(viewModel.visiblePhrases.count)")
                    .font(.system(.subheadline, design: .rounded, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.76))
                    .padding(.horizontal, 6)
                    .frame(minWidth: 21, minHeight: 21)
                    .background(.primary.opacity(0.065), in: .capsule)
                    .fixedSize()
                Spacer(minLength: 0)
                Button {
                    viewModel.isBatchMode.toggle()
                } label: {
                    Image(systemName: viewModel.isBatchMode ? "checklist.checked" : "checklist")
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(viewModel.isBatchMode ? Color.accentColor : Color.secondary)
                .help(viewModel.isBatchMode ? "退出批量选择" : "批量选择")
                .accessibilityLabel(viewModel.isBatchMode ? "退出批量选择" : "批量选择")
                .accessibilityIdentifier("batchModeButton")

                Menu {
                    Button("从文件导入…") { chooseImportFile() }
                        .disabled(viewModel.isImporting)
                    Button("从剪贴板新建（保留格式）…") {
                        Task {
                            guard !viewModel.isCreatingFromClipboard else { return }
                            // Keep the view model's specific rejection message.
                            let created = await viewModel.createPhraseFromPasteboard(confirmPrivate: {
                                AppAlert.run(
                                    message: "将带隐私标记的内容保存为短语？",
                                    informative: "来源应用标记了私密、临时或自动生成的内容。保存后，文字和附件会写入本机短语库，也可能出现在备份和导出文件中。",
                                    buttons: ["仍然保存", "取消"], destructive: true
                                ) == .alertFirstButtonReturn
                            })
                            if created == nil, !viewModel.statusIsError, viewModel.statusMessage.isEmpty {
                                viewModel.showStatus("剪贴板里没有可保存的内容")
                            }
                        }
                    }
                    .disabled(viewModel.isCreatingFromClipboard)
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("导入文件，或从剪贴板新建")
                .accessibilityLabel("导入短语")
                .accessibilityIdentifier("importMenu")

                Menu {
                    Button("分享全部短语…") { chooseExportFile(phrases: nil, mode: .share) }
                        .disabled(viewModel.isExporting)
                    Button("分享当前筛选（\(viewModel.visiblePhrases.count) 条）…") {
                        chooseExportFile(phrases: viewModel.visiblePhrases, mode: .share)
                    }
                    .disabled(viewModel.visiblePhrases.isEmpty || viewModel.isExporting)
                    Divider()
                    Button("完整备份…") { chooseExportFile(phrases: nil, mode: .backup) }
                        .disabled(viewModel.isExporting)
                    Button("清除变量记忆…", role: .destructive) {
                        if AppAlert.run(
                            message: "清除所有短语的变量记忆？",
                            informative: "将删除本机短语库中上次填写的变量值。模板、默认值和不记忆的设置会保留。之前生成的备份和导出文件不会改变。",
                            buttons: ["清除", "取消"], destructive: true
                        ) == .alertFirstButtonReturn {
                            viewModel.clearVariableHistory()
                        }
                    }
                    .disabled(!viewModel.hasVariableHistory || viewModel.store.isReadOnly)
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 26, height: 28)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("分享短语、完整备份或清除变量记忆")
                .accessibilityLabel("分享与备份")
                .accessibilityIdentifier("exportMenu")
                Button {
                    viewModel.newPhrase()
                } label: {
                    Label("新建", systemImage: "plus")
                        .font(.body.weight(.medium))
                        .frame(minHeight: 22)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .fixedSize()
                .keyboardShortcut("n", modifiers: .command)
                .help("新增短语（⌘N）")
                .accessibilityLabel("新增短语")
            }
            HStack(spacing: 9) {
                HStack(spacing: 6) {
                    PhraseSearchControls(text: $viewModel.searchText, iconFont: .callout, clearFont: .caption) {
                        TextField("搜索短语、别名或拼音", text: $0)
                            .font(.callout)
                            .help("用空格分隔关键词，可同时匹配标题、别名、分组和正文")
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(.primary.opacity(0.06), in: .capsule)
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
        .padding(.horizontal, 14)
        .padding(.top, 15)
        .padding(.bottom, 5)
    }

    private var filterTitle: String {
        switch viewModel.filter {
        case .all: return "全部短语"
        case .favorites: return "收藏"
        case .ungrouped: return "未分组"
        case .group(let group): return groupTitle(group)
        }
    }

    private var phraseList: some View {
        // AppKit can write the binding while List is updating. Publish model changes only after that update.
        List(selection: $selectedRow) {
            ForEach(viewModel.visiblePhrases) { phrase in
                phraseRow(phrase)
                    .listRowSeparator(.hidden)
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
        .scrollContentBackground(.hidden)
        .onChange(of: selectedRow) { _, id in
            if id != viewModel.selectedId { viewModel.userSelectionChanged(to: id) }
        }
        .onChange(of: viewModel.selectedId, initial: true) { oldID, id in
            selectedRow = id
            if oldID != id { viewModel.selectionChanged(to: id) }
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
        let labels = PhraseRowLabels(
            phrase: phrase, query: viewModel.searchText, layout: .manager, match: viewModel.searchMatch(for: phrase.id))
        return HStack(spacing: 8) {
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
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    viewModel.batchSelection.contains(phrase.id) ? "取消选择" : "选择此短语"
                )
                .accessibilityIdentifier("selectPhraseCheckbox")
            }
            labels.symbol
            labels.details(among: viewModel.groups, lines: 1, showUseCount: viewModel.sort == .mostUsed)
        }
        .padding(.vertical, 8)
        .help(labels.match == nil ? TextPreview.singleLine(phrase.displayTitle) : labels.preview)
    }

    private var emptyListState: some View {
        VStack(spacing: 8) {
            EmptyStateIcon(systemName: viewModel.emptyListIcon)
            Text(viewModel.emptyListTitle)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
            Text(viewModel.emptyListHint)
                .font(.callout)
                .foregroundStyle(.primary.opacity(0.75))
                .multilineTextAlignment(.center)
            if viewModel.canCreateFromEmptyState {
                Button("新建短语") { viewModel.newPhrase() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Editor

    @ViewBuilder
    private var editor: some View {
        if let phrase = viewModel.editing {
            VStack(alignment: .leading, spacing: 0) {
                editorHeader(phrase)
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top, spacing: 12) {
                            field("标题") {
                                TextField("给短语起个名字（可留空）", text: viewModel.titleBinding)
                                    .textFieldStyle(.roundedBorder)
                                    .controlSize(.large)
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
                                    Button("新增分组…") { promptGroupName() }
                                } label: {
                                    Text(groupTitle(phrase.group))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .controlSize(.large)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityIdentifier("groupMenuButton")
                                .accessibilityLabel("分组")
                                .help("选择分组，当前为\(groupTitle(phrase.group))")
                            }
                            .frame(width: 124, alignment: .leading)
                        }
                        HStack(spacing: 10) {
                            Text("搜索别名")
                                .font(.callout.weight(.medium))
                            TextField("如 tk，退款查询（逗号分隔）", text: viewModel.aliasesBinding)
                                .textFieldStyle(.roundedBorder)
                                .accessibilityLabel("搜索别名")
                                .accessibilityIdentifier("phraseAliases")
                                .help("输入常用简称或多音字读法，别名不会写入回复")
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("内容")
                                    .font(.callout.weight(.medium))
                                if !phrase.hasAttachments {
                                    Menu("表单") {
                                        ForEach(FormInsertion.allCases) { item in
                                            Button(item.rawValue) { viewModel.appendField(item) }
                                        }
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                    .controlSize(.small)
                                    .accessibilityIdentifier("appendForm")
                                    .help("在正文末尾追加示例字段，可直接修改名称、选项和条件。保留开头的 {#表单} 标记。")
                                }
                                Spacer()
                                Text("\(phrase.content.count) 字")
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.primary.opacity(0.75))
                            }
                            if phrase.hasAttachments {
                                Label {
                                    Text(phrase.imageData != nil ? "修改正文会移除图片" : "修改正文会清除原有格式")
                                } icon: {
                                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                }
                                .font(.callout.weight(.medium))
                            }
                            contentEditor(phrase)
                        }
                        deliveryOptions(phrase)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                }
                Divider()
                editorFooter
            }
        } else {
            emptyEditorState
        }
    }

    private func deliveryOptions(_ phrase: Phrase) -> some View {
        VStack(spacing: 11) {
            Toggle(isOn: viewModel.pressEnterBinding) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("填入后自动按回车")
                        .font(.body.weight(.medium))
                    Text("在聊天应用中可能会直接发送消息")
                        .font(.callout)
                        .foregroundStyle(.primary.opacity(0.7))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityIdentifier("pressEnterToggle")
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("全局快捷键")
                        .font(.body.weight(.medium))
                    Text("无需打开浮层即可填入此短语")
                        .font(.callout)
                        .foregroundStyle(.primary.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                KeyboardShortcuts.Recorder(for: .phrase(phrase.id))
                    .shortcutValidation { shortcut in
                        phraseShortcutValidation(shortcut, for: phrase.id)
                    }
                    .fixedSize()
                    .accessibilityLabel("填入此短语的全局快捷键")
                    .accessibilityIdentifier("phraseShortcutRecorder")
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.primary.opacity(opaque ? 0.45 : 0.1), lineWidth: 1)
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
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            HStack(spacing: 8) {
                Button {
                    viewModel.toggleFavorite(phrase.id)
                } label: {
                    Image(systemName: phrase.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(phrase.isFavorite ? Color.orange : Color.secondary)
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
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background {
                Color.clear.modifier(ReplySurface(cornerRadius: 17, opaque: opaque))
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.callout.weight(.medium))
            content()
        }
    }

    private func groupTitle(_ group: String?) -> String {
        PhraseStore.groupTitle(group, among: viewModel.groups)
    }

    private func contentEditor(_ phrase: Phrase) -> some View {
        VStack(spacing: 0) {
            TextEditor(text: viewModel.contentBinding)
                .font(.body)
                .accessibilityLabel("短语内容")
                .scrollContentBackground(.hidden)
                .padding(9)
                .lineSpacing(3)
                .focused($contentFocused)
                .overlay(alignment: .topLeading) {
                    if phrase.content.isEmpty && !phrase.hasAttachments {
                        Text("在这里输入短语内容…")
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            Divider()
            Group {
                if phrase.hasAttachments {
                    Text("保留图片或格式时，变量会按原文填入。")
                } else {
                    TemplateExamples()
                }
            }
            .font(.caption)
            .foregroundStyle(.primary.opacity(0.78))
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.035))
        }
        .containerRelativeFrame(.vertical) { height, _ in max(165, height - 282) }
        .background(
            Color(nsColor: .textBackgroundColor),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .clipShape(.rect(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    contentFocused ? Color.accentColor : Color.primary.opacity(opaque ? 0.45 : 0.16),
                    lineWidth: contentFocused ? 1.5 : 1
                )
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: contentFocused)
    }

    private var editorFooter: some View {
        HStack(spacing: 10) {
            if viewModel.statusMessage.isEmpty {
                Label("自动保存", systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.74))
            } else {
                ManagerFeedback(message: viewModel.statusMessage, isError: viewModel.statusIsError)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            if viewModel.statusMessage.isEmpty, let useCount = viewModel.editing?.useCount, useCount > 0 {
                Label("已填入 \(useCount) 次", systemImage: "arrowshape.turn.up.left")
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.74))
            }
            Button("保存") {
                viewModel.save()
            }
            .modifier(ReplyPrimaryAction())
            .fixedSize()
            .keyboardShortcut("s", modifiers: .command)
            .help("保存当前短语（⌘S）")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var emptyEditorState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("未选择短语").font(.headline)
            HStack(spacing: 5) {
                if !viewModel.visiblePhrases.isEmpty { Text("从列表中选择短语，或") }
                Text("按")
                KeyCap("⌘N")
                Text("新建短语")
            }
            .font(.callout)
            .foregroundStyle(.primary.opacity(0.75))
            .accessibilityElement(children: .combine)
            if !viewModel.statusMessage.isEmpty {
                ManagerFeedback(message: viewModel.statusMessage, isError: viewModel.statusIsError)
                    .lineLimit(4)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(
                        viewModel.statusIsError ? Color.orange.opacity(0.12) : .primary.opacity(0.05),
                        in: .rect(cornerRadius: 9)
                    )
                    .accessibilityIdentifier("emptyEditorStatus")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Dialogs (UI belongs in the view; the view model stays testable)

    private func confirmDelete(id: UUID) {
        guard let phrase = viewModel.store.phrase(id: id) else { return }
        let title = ManagerViewModel.deletionTitle(for: phrase)
        guard
            AppAlert.run(
                message: "删除短语「\(title)」？", informative: "可在列表底部撤销本次删除。",
                buttons: ["删除", "取消"], destructive: true) == .alertFirstButtonReturn
        else { return }
        viewModel.delete(id: id)
    }

    private func promptGroupName(renaming group: String? = nil) {
        let creating = group == nil
        let alert = AppAlert.make(
            message: creating ? "新增分组" : "重命名分组",
            informative: creating ? "当前短语将移入这个分组。" : "留空会移除该分组，组内的短语将移至“未分组”。",
            buttons: [creating ? "创建" : "重命名", "取消"])
        let field = NSTextField(string: group ?? "")
        field.setAccessibilityLabel("分组名称")
        if creating { field.placeholderString = "例如：售后" }
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let group {
            viewModel.renameGroup(group, to: name)
        } else if !name.isEmpty {
            viewModel.groupBinding.wrappedValue = name
        }
    }

    private func confirmDeleteGroup(_ group: String) {
        guard
            AppAlert.run(
                message: "删除分组「\(TextPreview.singleLine(groupTitle(group), limit: 40))」？",
                informative: "\(viewModel.count(for: .group(group))) 条短语将移至“未分组”。",
                buttons: ["删除分组", "取消"], destructive: true) == .alertFirstButtonReturn
        else { return }
        viewModel.deleteGroup(group)
    }

    private func confirmBatchDelete() {
        let ids = viewModel.visibleBatchSelection
        let count = ids.count
        guard count > 0 else { return }
        guard
            AppAlert.run(
                message: "删除所选的 \(count) 条短语？", informative: "批量删除后无法撤销。",
                buttons: ["删除", "取消"], destructive: true) == .alertFirstButtonReturn
        else { return }
        viewModel.batchDelete(confirmedIDs: ids)
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.title = "导入短语"
        panel.message = "选择 JSON、纯文本或 Excel（.xlsx）文件。"
        panel.prompt = "导入"
        panel.allowedContentTypes = [
            .json,
            .plainText,
            UTType(filenameExtension: "xlsx") ?? .data,
        ]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in await viewModel.importFile(at: url) }
    }

    private func chooseExportFile(phrases: [Phrase]?, mode: PhraseStore.ExportMode) {
        let snapshot = phrases ?? viewModel.store.sortedPhrases()
        let panel = NSSavePanel()
        panel.title = mode == .share ? "分享短语" : "完整备份"
        panel.message = ManagerViewModel.exportSummary(snapshot, mode: mode)
        panel.prompt = "导出"
        panel.allowedContentTypes = [.json]
        let name = mode == .backup ? "完整备份" : (phrases == nil ? "分享短语" : "筛选短语")
        panel.nameFieldStringValue = "\(AppInfo.displayName) \(name).json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in await viewModel.exportFile(to: url, phrases: snapshot, mode: mode) }
    }
}

private struct ManagerFeedback: View {
    let message: String
    let isError: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(isError ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            Text(message)
                .help(message)
        }
        .font(.callout)
    }
}

private struct TemplateExamples: View {
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow(alignment: .firstTextBaseline) {
                Text("自动替换")
                    .fontWeight(.medium)
                Text("{date} {time:HH:mm} {datetime} {clipboard}")
                    .monospaced()
            }
            GridRow(alignment: .firstTextBaseline) {
                Text("填入时询问")
                    .fontWeight(.medium)
                Text("{姓名}  {称呼=朋友}")
                    .monospaced()
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
