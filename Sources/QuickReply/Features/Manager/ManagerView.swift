import AppKit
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
                    Text("QuickReply")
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
                    chooseImportFile()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("导入（JSON / Excel / 纯文本）")
                .accessibilityLabel("导入短语")

                Button {
                    chooseExportFile()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("导出 JSON")
                .accessibilityLabel("导出 JSON")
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
                    Text.highlighted(phrase.displayTitle, query: viewModel.searchText)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if phrase.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.caption2)
                            .foregroundStyle(.yellow)
                    }
                }
                if !phrase.content.isEmpty && phrase.content != phrase.displayTitle {
                    Text.highlighted(
                        phrase.content.replacingOccurrences(of: "\n", with: " "),
                        query: viewModel.searchText
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if phrase.pressEnterAfter {
                Image(systemName: "return")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .help("填入后自动回车")
            }
            if let group = phrase.group, !group.isEmpty {
                Text(group)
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
            Image(systemName: viewModel.searchText.isEmpty ? "tray" : "magnifyingglass")
                .font(.title2.weight(.light))
                .foregroundStyle(.tertiary)
            Text(viewModel.searchText.isEmpty ? "还没有短语" : "没有匹配结果")
                .font(.body.weight(.medium))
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
                            HStack(spacing: 6) {
                                TextField("例如：工作、客服（可留空）", text: viewModel.groupBinding)
                                    .textFieldStyle(.roundedBorder)
                                if !viewModel.groups.isEmpty {
                                    Menu {
                                        ForEach(viewModel.groups, id: \.self) { group in
                                            Button(group) {
                                                viewModel.groupBinding.wrappedValue = group
                                            }
                                        }
                                    } label: {
                                        Image(systemName: "chevron.down")
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 20, height: 20)
                                            .contentShape(Rectangle())
                                    }
                                    .menuStyle(.borderlessButton)
                                    .menuIndicator(.hidden)
                                    .fixedSize()
                                    .help("选择已有分组")
                                    .accessibilityLabel("选择已有分组")
                                }
                            }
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
                                .font(.caption2)
                                .foregroundStyle(.secondary)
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

    private func contentEditor(_ phrase: Phrase) -> some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: viewModel.contentBinding)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(6)
                .focused($contentFocused)
            if phrase.content.isEmpty {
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
        if viewModel.statusMessage.contains("失败") {
            return .red
        }
        return .secondary
    }

    private var emptyEditorState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 24, weight: .regular))
                .foregroundStyle(Color.accentColor)
                .frame(width: 56, height: 56)
                .background(
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.18), Color.accentColor.opacity(0.05)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.15), lineWidth: 0.5)
                )
                .padding(.bottom, 2)
            Text("未选择短语")
                .font(.body.weight(.medium))
            Text("从中间选择一条，或按 ⌘N 新建")
                .font(.subheadline)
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
