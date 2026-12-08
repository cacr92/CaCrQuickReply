import AppKit
import QuickReplyCore
import SwiftUI

struct ManagerView: View {
    @ObservedObject var viewModel: ManagerViewModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            phraseList
            Divider()
            editor
        }
        .frame(minWidth: 880, minHeight: 560)
        .onAppear {
            if viewModel.selectedId == nil, let first = viewModel.visiblePhrases.first {
                viewModel.selectedId = first.id
                viewModel.selectionChanged(to: first.id)
            }
        }
    }

    private var sidebar: some View {
        List {
            Section("短语") {
                sidebarRow("全部", .all)
                sidebarRow("收藏", .favorites)
            }
            if !viewModel.groups.isEmpty {
                Section("分组") {
                    ForEach(viewModel.groups, id: \.self) { group in
                        sidebarRow(group, .group(group))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .frame(width: 170)
    }

    private func sidebarRow(_ title: String, _ filter: ManagerFilter) -> some View {
        Button {
            viewModel.switchFilter(filter)
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .foregroundStyle(viewModel.filter == filter ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var phraseList: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("搜索", text: $viewModel.searchText)
                    .textFieldStyle(.roundedBorder)
                Button {
                    viewModel.newPhrase()
                } label: {
                    Image(systemName: "plus")
                }
                .help("新增短语")
                Button {
                    chooseImportFile()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .help("导入（JSON / 纯文本，每行一条）")
                Button {
                    chooseExportFile()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                }
                .help("导出 JSON")
            }
            .padding(8)
            Divider()
            List(selection: $viewModel.selectedId) {
                ForEach(viewModel.visiblePhrases) { phrase in
                    HStack {
                        Text(phrase.displayTitle)
                            .lineLimit(1)
                        Spacer()
                        if phrase.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.yellow)
                        }
                    }
                    .tag(phrase.id)
                    .contextMenu {
                        Button(phrase.isFavorite ? "取消收藏" : "收藏") {
                            viewModel.toggleFavorite(phrase.id)
                        }
                        Button("删除", role: .destructive) {
                            confirmDelete(id: phrase.id)
                        }
                    }
                }
                .onMove { from, to in
                    viewModel.move(fromOffsets: from, toOffset: to)
                }
            }
            .onChange(of: viewModel.selectedId) { _, newValue in
                viewModel.selectionChanged(to: newValue)
            }
        }
        .frame(minWidth: 280)
    }

    @ViewBuilder
    private var editor: some View {
        if viewModel.editing != nil {
            VStack(alignment: .leading, spacing: 10) {
                TextField("标题（可留空）", text: viewModel.titleBinding)
                    .textFieldStyle(.roundedBorder)
                TextField("分组（可留空）", text: viewModel.groupBinding)
                    .textFieldStyle(.roundedBorder)
                VStack(alignment: .leading, spacing: 4) {
                    Text("内容（支持 {date} {time} {clipboard} 与自定义 {变量}）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextEditor(text: viewModel.contentBinding)
                        .font(.system(size: 13))
                        .frame(minHeight: 200)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(Color.primary.opacity(0.15))
                        )
                }
                Toggle("收藏", isOn: viewModel.favoriteBinding)
                Toggle("填入后按回车（一键发送）", isOn: viewModel.pressEnterBinding)
                HStack(spacing: 12) {
                    Button("保存") {
                        viewModel.commitDraft()
                        viewModel.statusMessage = "已保存"
                    }
                    .keyboardShortcut("s", modifiers: .command)
                    Button("删除", role: .destructive) {
                        if let id = viewModel.selectedId {
                            confirmDelete(id: id)
                        }
                    }
                    Spacer()
                    Text(viewModel.statusMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .frame(minWidth: 320)
        } else {
            Text("选择或新建一条短语")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
        panel.allowedContentTypes = [.json, .plainText]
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
