import AppKit
import QuickReplyCore
import SwiftUI

struct PeekView: View {
    @ObservedObject var viewModel: PeekViewModel
    @FocusState private var searchFocused: Bool
    @State private var hoveredIndex: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let panelSize = CGSize(width: 400, height: 440)

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            filterBar
            Divider().opacity(0.6)
            resultList
            Divider().opacity(0.6)
            footer
        }
        .frame(width: panelSize.width, height: panelSize.height)
        .background {
            ZStack {
                if reduceTransparency {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Rectangle().fill(.ultraThinMaterial)
                    // Faint accent wash echoes the app icon without tinting the text.
                    RadialGradient(
                        colors: [Color.accentColor.opacity(0.10), .clear],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: 260
                    )
                    LinearGradient(
                        colors: [Color.white.opacity(0.05), Color.clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
        )
        .onAppear { focusSearch() }
        .onReceive(NotificationCenter.default.publisher(for: .peekDidShow)) { _ in
            hoveredIndex = nil
            focusSearch()
        }
        .onChange(of: viewModel.filter) { _, _ in focusSearch() }
    }

    private func focusSearch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            searchFocused = true
        }
    }

    // MARK: - Search & filters

    private var searchBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
            TextField("搜索短语、拼音或首字母", text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($searchFocused)
                .accessibilityLabel("搜索短语")
            if !viewModel.searchText.isEmpty {
                Button {
                    viewModel.searchText = ""
                    focusSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清空搜索")
                .accessibilityLabel("清空搜索")
            } else if viewModel.filter == .clipboard && !viewModel.history.items.isEmpty {
                Button {
                    viewModel.clearClipboardHistory()
                    focusSearch()
                } label: {
                    Image(systemName: "trash")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清空剪贴板历史")
                .accessibilityLabel("清空剪贴板历史")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var filterBar: some View {
        // Groups come before the built-in filters, and the flow layout wraps
        // instead of scrolling so no group hides past the panel edge.
        ChipFlowLayout(spacing: 6) {
            ForEach(viewModel.filterChips) { item in
                chip(item)
                    .draggable(item.key)
                    .dropDestination(for: String.self) { keys, _ in
                        guard let key = keys.first else { return false }
                        return viewModel.moveFilterChip(key, to: item.key)
                    }
                    .contextMenu {
                        Button("向左移动") { viewModel.moveFilterChip(item.key, by: -1) }
                            .disabled(!viewModel.canMoveFilterChip(item.key, by: -1))
                        Button("向右移动") { viewModel.moveFilterChip(item.key, by: 1) }
                            .disabled(!viewModel.canMoveFilterChip(item.key, by: 1))
                    }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func chip(_ item: PeekFilterChip) -> some View {
        let selected = viewModel.filter == item.filter
        return Button {
            viewModel.filter = item.filter
        } label: {
            HStack(spacing: 4) {
                Image(systemName: item.icon)
                    .font(.caption2.weight(.semibold))
                Text(item.title)
                    .font(.subheadline.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule().fill(
                    selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.055)
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    selected ? Color.accentColor.opacity(0.35) : Color.clear,
                    lineWidth: 0.5
                )
            )
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .help("拖动可调整筛选顺序；右键可向左/向右移动")
    }

    // MARK: - Results

    private var resultList: some View {
        let entries = viewModel.entries
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    if entries.isEmpty {
                        emptyState
                    } else {
                        // Entries are positional; never use clipboard text as a
                        // SwiftUI identity or it is hashed on every render.
                        ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                            row(entry, selected: index == viewModel.selectionIndex, index: index)
                                .id(index)
                                .onTapGesture { viewModel.activate(index) }
                                .onHover { hovering in
                                    if hovering {
                                        hoveredIndex = index
                                    } else if hoveredIndex == index {
                                        hoveredIndex = nil
                                    }
                                }
                                .contextMenu { contextMenu(for: entry) }
                        }
                    }
                }
                .padding(8)
            }
            .scrollIndicators(.hidden)
            .onChange(of: viewModel.selectionIndex) { _, newValue in
                let current = viewModel.entries
                if current.indices.contains(newValue) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                }
            }
            .onChange(of: viewModel.searchText) { _, _ in
                if !viewModel.entries.isEmpty {
                    proxy.scrollTo(0, anchor: .top)
                }
            }
            .onChange(of: viewModel.filter) { _, _ in
                if !viewModel.entries.isEmpty {
                    proxy.scrollTo(0, anchor: .top)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: emptyIcon)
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
            Text(emptyTitle)
                .font(.body.weight(.medium))
            Text(emptyHint)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("新建短语「\(viewModel.searchText)」") {
                    viewModel.createPhraseFromSearch()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 2)
            } else if viewModel.filter != .clipboard {
                Button("打开短语管理") { viewModel.onOpenManager?() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 56)
        .padding(.horizontal, 24)
    }

    private var emptyIcon: String {
        if !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "magnifyingglass"
        }
        switch viewModel.filter {
        case .clipboard: return "doc.on.clipboard"
        case .favorites: return "star"
        case .recent: return "clock"
        case .ungrouped: return "tray"
        case .group: return "folder"
        case .all: return "text.bubble"
        }
    }

    private var emptyTitle: String {
        if !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "没有匹配结果"
        }
        switch viewModel.filter {
        case .clipboard: return "剪贴板历史为空"
        case .favorites: return "还没有收藏"
        case .recent: return "还没有使用记录"
        case .ungrouped: return "没有未分组短语"
        case .group(let group): return "「\(group)」为空"
        case .all: return "还没有短语"
        }
    }

    private var emptyHint: String {
        if !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "换个关键词，或检查当前筛选分组"
        }
        switch viewModel.filter {
        case .clipboard: return "复制一段文字后会自动出现在这里"
        case .favorites: return "在管理中点亮星标，常用短语就会排在最前"
        case .recent: return "填入过的短语会出现在这里"
        case .ungrouped: return "在管理中清空分组即可归到这里"
        case .group: return "在管理中为短语设置这个分组"
        case .all: return "在短语管理中添加常用回复"
        }
    }

    // MARK: - Rows

    private func row(_ entry: PeekEntry, selected: Bool, index: Int) -> some View {
        let hovered = hoveredIndex == index
        return HStack(alignment: .center, spacing: 9) {
            switch entry {
            case .phrase(let phrase):
                phraseContent(phrase, selected: selected)
            case .clipboard(let text):
                clipboardContent(text, selected: selected)
            }
            // Reserved space keeps rows from shifting when the badge fades in.
            KeyCap("⌘\(index + 1)")
                .frame(width: 26, alignment: .trailing)
                .opacity(index < 9 && (selected || hovered) ? 1 : 0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    selected
                        ? Color.accentColor.opacity(0.16)
                        : hovered ? Color.primary.opacity(0.045) : Color.clear
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Color.accentColor.opacity(0.30) : Color.clear, lineWidth: 0.5)
        )
        .overlay(alignment: .leading) {
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 2.5)
                .padding(.vertical, 9)
                .opacity(selected ? 1 : 0)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { viewModel.activate(index) }
        .help(helpText(for: entry))
    }

    private func phraseContent(_ phrase: Phrase, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text.highlighted(
                    TextPreview.singleLine(phrase.displayTitle), query: viewModel.searchText
                )
                .font(.body.weight(.medium))
                .lineLimit(1)
                if phrase.imageData != nil {
                    Image(systemName: "photo")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("图片短语")
                } else if phrase.rtfData != nil {
                    Image(systemName: "textformat")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .accessibilityLabel("保留格式")
                }
                if let group = PhraseStore.normalizedGroup(phrase.group) {
                    Text(group)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if phrase.pressEnterAfter {
                    Image(systemName: "return")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .help("填入后自动回车；按 ⌘↵ 可跳过")
                        .accessibilityLabel("填入后自动回车")
                }
                if phrase.isFavorite {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(.yellow)
                        .accessibilityLabel("已收藏")
                }
            }
            if showsContentLine(phrase) {
                Text.highlighted(
                    TextPreview.singleLine(phrase.displayContent),
                    query: viewModel.searchText
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(selected ? 2 : 1)
            }
        }
    }

    private func clipboardContent(_ text: String, selected: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "doc.on.clipboard")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text.highlighted(
                PeekViewModel.clipboardPreview(text),
                query: viewModel.searchText
            )
            .font(.callout)
            .lineLimit(selected ? 2 : 1)
            Spacer(minLength: 0)
        }
    }

    private func showsContentLine(_ phrase: Phrase) -> Bool {
        !phrase.displayContent.isEmpty && phrase.displayContent != phrase.displayTitle
    }

    private func helpText(for entry: PeekEntry) -> String {
        switch entry {
        case .phrase(let phrase):
            let text = phrase.displayContent.isEmpty ? phrase.displayTitle : phrase.displayContent
            return TextPreview.singleLine(text)
        case .clipboard(let text): return PeekViewModel.clipboardPreview(text)
        }
    }

    @ViewBuilder
    private func contextMenu(for entry: PeekEntry) -> some View {
        switch entry {
        case .phrase(let phrase):
            Button {
                viewModel.toggleFavorite(entry)
                focusSearch()
            } label: {
                Label(phrase.isFavorite ? "取消收藏" : "收藏", systemImage: phrase.isFavorite ? "star.fill" : "star")
            }
            Button {
                viewModel.onEditPhrase?(phrase.id)
            } label: {
                Label("在管理中编辑…", systemImage: "square.and.pencil")
            }
        case .clipboard(let text):
            Button {
                viewModel.saveClipboardAsPhrase(text)
            } label: {
                Label("保存为短语…", systemImage: "plus.square.on.square")
            }
            Button {
                viewModel.removeClipboardItem(text)
                focusSearch()
            } label: {
                Label("删除此条", systemImage: "trash")
            }
            Divider()
            Button(role: .destructive) {
                viewModel.clearClipboardHistory()
                focusSearch()
            } label: {
                Label("清空剪贴板历史", systemImage: "trash")
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            hint("↑↓", "选择")
            hint("↵", "填入")
            hint("⌘↵", "不回车")
            hint("⌘1-9", "快捷")
            hint("esc", escapeHintLabel)
            Spacer()
            Text("\(viewModel.entries.count) 条")
                .font(.caption2.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private var escapeHintLabel: String {
        switch viewModel.escapeAction {
        case .clearSearch: return "清空搜索"
        case .clearFilter: return "清除筛选"
        case .close: return "关闭"
        }
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            KeyCap(key)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

/// Lays subviews out left-to-right and wraps to a new row when the width runs
/// out, so every filter chip stays visible without horizontal scrolling.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = Self.rows(for: sizes, width: proposal.width ?? .infinity, spacing: spacing)
        let heights = rows.map { row in row.map { sizes[$0].height }.max() ?? 0 }
        let widths = rows.map { row in
            row.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(max(row.count - 1, 0))
        }
        let height = heights.reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? (widths.max() ?? 0), height: height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rows = Self.rows(for: sizes, width: bounds.width, spacing: spacing)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for index in row {
                subviews[index].place(
                    at: CGPoint(x: x, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(sizes[index]))
                x += sizes[index].width + spacing
            }
            y += (row.map { sizes[$0].height }.max() ?? 0) + spacing
        }
    }

    /// Row assignment is pure so the wrap points are testable without a window.
    static func rows(for sizes: [CGSize], width: CGFloat, spacing: CGFloat) -> [[Int]] {
        var rows: [[Int]] = []
        var row: [Int] = []
        var rowWidth: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            if !row.isEmpty, rowWidth + spacing + size.width > width {
                rows.append(row)
                row = []
                rowWidth = 0
            }
            rowWidth += (row.isEmpty ? 0 : spacing) + size.width
            row.append(index)
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
}
