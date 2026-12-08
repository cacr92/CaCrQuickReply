import AppKit
import QuickReplyCore
import SwiftUI
import UniformTypeIdentifiers

struct ManagerView: View {
    @ObservedObject var viewModel: ManagerViewModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            phraseColumn
            Divider()
            editor
        }
        .frame(minWidth: 900, minHeight: 580)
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
                    Text("QuickReply")
                        .font(.system(size: 13, weight: .semibold))
                    Text("快捷短语")
                        .font(.system(size: 10))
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
                    sidebarRow("收藏", icon: "star", filter: .favorites)
                }
                if !viewModel.groups.isEmpty {
                    Section("分组") {
                        ForEach(viewModel.groups, id: \.self) { group in
                            sidebarRow(group, icon: "folder", filter: .group(group))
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
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 14)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(viewModel.count(for: filter))")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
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

    // MARK: - Phrase list

    private var phraseColumn: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider()
            phraseList
        }
        .frame(minWidth: 300)
    }

    private var searchHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("搜索标题、内容或拼音", text: $viewModel.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                    if !viewModel.searchText.isEmpty {
                        Button {
                            viewModel.searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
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
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .keyboardShortcut("n", modifiers: .command)
                .help("新增短语（⌘N）")

                Button {
                    chooseImportFile()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .buttonStyle(.borderless)
                .help("导入（JSON / Excel / 纯文本）")

                Button {
                    chooseExportFile()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .buttonStyle(.borderless)
                .help("导出 JSON")
            }
            HStack(spacing: 5) {
                Text(filterTitle)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("\(viewModel.visiblePhrases.count)")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var filterTitle: String {
        switch viewModel.filter {
        case .all: return "全部短语"
        case .favorites: return "收藏"
        case .group(let group): return group
        }
    }

    private var phraseList: some View {
        List(selection: $viewModel.selectedId) {
            ForEach(viewModel.visiblePhrases) { phrase in
                phraseRow(phrase)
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
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(phrase.displayTitle)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if phrase.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.yellow)
                    }
                }
                if !phrase.content.isEmpty && phrase.content != phrase.displayTitle {
                    Text(phrase.content.replacingOccurrences(of: "\n", with: " "))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let group = phrase.group, !group.isEmpty {
                Text(group)
                    .font(.system(size: 9))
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
            Image(systemName: viewModel.searchText.isEmpty ? "tray" : "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text(viewModel.searchText.isEmpty ? "还没有短语" : "没有匹配结果")
                .font(.system(size: 12, weight: .medium))
            if viewModel.searchText.isEmpty {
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
                            TextField("例如：工作、客服（可留空）", text: viewModel.groupBinding)
                                .textFieldStyle(.roundedBorder)
                        }
                        field("内容") {
                            VStack(alignment: .leading, spacing: 6) {
                                contentEditor(phrase)
                                HStack {
                                    Text("支持 {date} {time} {datetime} {clipboard} 与自定义 {变量}")
                                    Spacer()
                                    Text("\(phrase.content.count) 字")
                                        .monospacedDigit()
                                }
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            }
                        }
                        Toggle("填入后自动按回车（一键发送）", isOn: viewModel.pressEnterBinding)
                            .toggleStyle(.switch)
                            .controlSize(.small)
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

    private func editorHeader(_ phrase: Phrase) -> some View {
        HStack(spacing: 8) {
            Text("编辑短语")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            Button {
                viewModel.toggleFavorite(phrase.id)
            } label: {
                Image(systemName: phrase.isFavorite ? "star.fill" : "star")
                    .foregroundStyle(phrase.isFavorite ? Color.yellow : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help(phrase.isFavorite ? "取消收藏" : "收藏")

            Button {
                viewModel.duplicate(id: phrase.id)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("d", modifiers: .command)
            .help("创建副本（⌘D）")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func contentEditor(_ phrase: Phrase) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: viewModel.contentBinding)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(6)
            if phrase.content.isEmpty {
                Text("在这里输入短语内容…")
                    .font(.system(size: 13))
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
                .strokeBorder(Color.primary.opacity(0.12))
        )
    }

    private var editorFooter: some View {
        HStack(spacing: 10) {
            Button("保存") {
                viewModel.commitDraft()
                viewModel.statusMessage = "已保存"
            }
            .keyboardShortcut("s", modifiers: .command)
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button("删除", role: .destructive) {
                if let id = viewModel.selectedId {
                    confirmDelete(id: id)
                }
            }
            .buttonStyle(.borderless)
            .controlSize(.small)

            Spacer()

            Label("自动保存", systemImage: "checkmark.circle")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)

            Text(viewModel.statusMessage)
                .font(.system(size: 10))
                .foregroundStyle(statusColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var statusColor: Color {
        if viewModel.statusMessage.contains("失败") {
            return .red
        }
        return .secondary
    }

    private var emptyEditorState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text("未选择短语")
                .font(.system(size: 13, weight: .medium))
            Text("从中间选择一条，或按 ⌘N 新建")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Dialogs (UI belongs in the view; the view model stays testable)

    private func confirmDelete(id: UUID) {
        let alert = NSAlert()
        alert.messageText = "删除这条短语？"
        alert.informativeText = "删除后无法恢复。"
        alert.addButton(withTitle: "删除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        viewModel.delete(id: id)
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
        viewModel.importFile(at: url)
    }

    private func chooseExportFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "QuickReply 短语.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        viewModel.exportFile(to: url)
    }
}
