import Combine
import QuickReplyCore
import SwiftUI

struct PeekView: View {
    @ObservedObject var viewModel: PeekViewModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider()
            filterBar
            Divider()
            resultList
            Divider()
            footer
        }
        .frame(width: 400, height: 440)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .onAppear { focusSearch() }
        .onReceive(NotificationCenter.default.publisher(for: .peekDidShow)) { _ in
            focusSearch()
        }
    }

    private func focusSearch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            searchFocused = true
        }
    }

    private var searchField: some View {
        TextField("搜索短语（支持拼音 / 首字母）", text: $viewModel.searchText)
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .focused($searchFocused)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                chip("全部", .all)
                chip("收藏", .favorites)
                chip("最近", .recent)
                chip("剪贴板", .clipboard)
                ForEach(viewModel.groups, id: \.self) { group in
                    chip(group, .group(group))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func chip(_ title: String, _ filter: PeekFilter) -> some View {
        Button {
            viewModel.filter = filter
        } label: {
            Text(title)
                .font(.system(size: 11))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(
                        viewModel.filter == filter
                            ? Color.accentColor.opacity(0.22)
                            : Color.primary.opacity(0.06)
                    )
                )
                .foregroundStyle(viewModel.filter == filter ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var resultList: some View {
        let entries = viewModel.entries
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if entries.isEmpty {
                        Text(emptyText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 44)
                    } else {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            row(entry, selected: index == viewModel.selectionIndex)
                                .id(entry.id)
                                .onTapGesture {
                                    viewModel.selectionIndex = index
                                    viewModel.confirmSelection()
                                }
                        }
                    }
                }
                .padding(6)
            }
            .onChange(of: viewModel.selectionIndex) { _, newValue in
                let current = viewModel.entries
                if current.indices.contains(newValue) {
                    proxy.scrollTo(current[newValue].id, anchor: .center)
                }
            }
        }
    }

    private var emptyText: String {
        if viewModel.filter == .clipboard { return "剪贴板历史为空" }
        if !viewModel.searchText.isEmpty { return "没有匹配的短语" }
        return "还没有短语，右键菜单栏图标 → 管理短语"
    }

    private func row(_ entry: PeekEntry, selected: Bool) -> some View {
        HStack(spacing: 8) {
            switch entry {
            case .phrase(let phrase):
                VStack(alignment: .leading, spacing: 2) {
                    Text(phrase.displayTitle)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if !phrase.content.isEmpty && phrase.content != phrase.displayTitle {
                        Text(phrase.content.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if phrase.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.yellow)
                }
            case .clipboard(let text):
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(text.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 12))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .contentShape(Rectangle())
    }

    private var footer: some View {
        HStack {
            Text("↑↓ 选择 · ↵ 填入 · esc 关闭")
            Spacer()
            Text("\(viewModel.entries.count) 条")
        }
        .font(.system(size: 10))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
