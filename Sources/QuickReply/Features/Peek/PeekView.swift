import AppKit
import QuickReplyCore
import SwiftUI

struct PeekView: View {
    @ObservedObject var viewModel: PeekViewModel
    enum SearchField { case phrases, actions }
    @FocusState private var searchFocused: SearchField?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.prefersOpaqueSurfaces) private var opaque
    @Namespace private var filterSelection

    static let panelSize = CGSize(width: 400, height: 440)

    var body: some View {
        Group {
            if let entry = viewModel.actionEntry {
                PeekActionsView(viewModel: viewModel, entry: entry, focused: $searchFocused)
            } else {
                VStack(spacing: 0) {
                    searchBar
                    filterBar
                    Divider().padding(.horizontal, 14)
                    resultList
                    Divider().padding(.horizontal, 14)
                    footer
                }
                .frame(width: Self.panelSize.width)
                .frame(maxHeight: Self.panelSize.height)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor).opacity(opaque ? 0 : 0.64), in: .rect(cornerRadius: 24))
        .background {
            Color.clear.modifier(ReplySurface(cornerRadius: 24, opaque: opaque))
        }
        .onAppear { focusSearch() }
        .onReceive(NotificationCenter.default.publisher(for: .peekDidShow)) { _ in
            viewModel.hoveredIndex = nil
            focusSearch()
        }
        .onChange(of: viewModel.filter) { _, _ in focusSearch() }
        .onChange(of: viewModel.actionEntry != nil) { _, _ in focusSearch() }
        .onChange(of: viewModel.preview == .inline) { _, _ in focusSearch() }
    }

    private func focusSearch() {
        // Resolve the mounted field after AppKit has selected its first key view.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            guard viewModel.isPresented(), viewModel.preview != .inline else { return }
            searchFocused = viewModel.actionEntry == nil ? .phrases : .actions
        }
    }

    // MARK: - Search & filters

    private var isClipboard: Bool { viewModel.filter == .clipboard }

    private var searchBar: some View {
        HStack(spacing: 9) {
            PhraseSearchControls(
                text: $viewModel.searchText, iconFont: .title2.weight(.medium), clearFont: .title3,
                searchLabel: isClipboard ? "搜索剪贴板历史" : "搜索短语", onClear: focusSearch
            ) {
                TextField(isClipboard ? "搜索剪贴板历史" : "搜索短语、别名或拼音", text: $0)
                    .help(isClipboard ? "搜索剪贴板历史" : "支持拼音首字母，用空格分隔多个关键词")
                    .font(.title2)
                    .focused($searchFocused, equals: .phrases)
            }
            if isClipboard && viewModel.settings.clipboardHistoryPaused && !viewModel.history.items.isEmpty {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("已暂停记录剪贴板历史")
                    .help("已暂停记录剪贴板历史，仍可使用已有内容")
            }
            if isClipboard {
                ClipboardPrivacyMenu(
                    settings: viewModel.settings, inPanel: true, openSettings: viewModel.onClipboardRules)
            }
            Text("\(viewModel.entries.count) 条")
                .font(.system(.subheadline, design: .rounded, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.primary.opacity(0.82))
                .padding(.horizontal, 8)
                .frame(minHeight: 22)
                .background(.primary.opacity(0.065), in: .capsule)
                .fixedSize()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: viewModel.entries.count)
            if viewModel.searchText.isEmpty && isClipboard && !viewModel.history.items.isEmpty {
                Button {
                    viewModel.clearClipboardHistory()
                    focusSearch()
                } label: {
                    Image(systemName: "trash")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清空剪贴板历史")
                .accessibilityLabel("清空剪贴板历史")
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private static let chipHeight: CGFloat = 28
    private static let chipSpacing: CGFloat = 4

    var filterBar: some View {
        // Keep the divider clear of a partially visible fourth row.
        let visibleHeight = 3 * Self.chipHeight + 2 * Self.chipSpacing
        return ViewThatFits(in: .vertical) {
            filterChips
            ScrollView(.vertical) {
                filterChips
            }
            .frame(height: visibleHeight)
            .accessibilityIdentifier("peekFilterScroll")
        }
        .frame(maxHeight: visibleHeight)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 10)
    }

    private var filterChips: some View {
        ChipFlowLayout(spacing: Self.chipSpacing) {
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
        .animation(reduceMotion ? nil : .snappy(duration: 0.23), value: viewModel.filter)
    }

    private func chip(_ item: PeekFilterChip) -> some View {
        let selected = viewModel.filter == item.filter
        return Button {
            viewModel.filter = item.filter
        } label: {
            HStack(spacing: 3) {
                Image(systemName: item.icon)
                    .font(.caption.weight(.medium))
                    .symbolVariant(selected ? .fill : .none)
                    .frame(width: 13)
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: Self.chipHeight)
            .foregroundStyle(.primary)
            .background {
                if selected {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.18))
                        .overlay {
                            Capsule().strokeBorder(
                                opaque ? Color.primary : Color.accentColor.opacity(0.4),
                                lineWidth: opaque ? 1.5 : 1)
                        }
                        .matchedGeometryEffect(id: "selection", in: filterSelection)
                } else {
                    Capsule().fill(.primary.opacity(0.035))
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(item.title)\n拖动或右键点击可调整顺序")
    }

    // MARK: - Results

    private var resultList: some View {
        let entries = viewModel.entries
        return ViewThatFits(in: .vertical) {
            // Only measure short lists eagerly. Larger collections always need the lazy scroll view.
            if entries.count <= 5 {
                VStack(spacing: 3) { results(entries) }
                    .padding(8)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) { results(entries) }
                        .padding(8)
                }
                .frame(idealHeight: Self.panelSize.height)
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
                .onAppear {
                    if entries.indices.contains(viewModel.selectionIndex), viewModel.selectionIndex > 0 {
                        proxy.scrollTo(viewModel.selectionIndex, anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func results(_ entries: [PeekEntry]) -> some View {
        if entries.isEmpty {
            emptyState
        } else {
            // Entries are positional; never use clipboard text as a
            // SwiftUI identity or it is hashed on every render.
            ForEach(entries.indices, id: \.self) { index in
                let entry = entries[index]
                row(entry, selected: index == viewModel.selectionIndex, index: index)
                    .id(index)
                    .onTapGesture { viewModel.activate(entry) }
                    .onHover { hovering in
                        if hovering {
                            viewModel.hoveredIndex = index
                        } else if viewModel.hoveredIndex == index {
                            viewModel.hoveredIndex = nil
                        }
                    }
                    .contextMenu { contextMenu(for: entry) }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            EmptyStateIcon(systemName: emptyIcon)
            Text(emptyTitle)
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(emptyHint)
                .font(.subheadline)
                .foregroundStyle(.primary.opacity(0.75))
                .multilineTextAlignment(.center)
            if viewModel.escapeAction == .clearSearch {
                Button("新建短语「\(TextPreview.singleLine(viewModel.searchText, limit: 40))」") {
                    viewModel.createPhraseFromSearch()
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .padding(.top, 2)
            } else if !isClipboard {
                Button("打开短语管理") { viewModel.onOpenManager?() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 24)
    }

    private var emptyIcon: String {
        if viewModel.escapeAction == .clearSearch {
            return "magnifyingglass"
        }
        switch viewModel.filter {
        case .clipboard: return viewModel.settings.clipboardHistoryPaused ? "pause.circle" : "doc.on.clipboard"
        case .favorites: return "star"
        case .recent: return "clock"
        case .ungrouped: return "tray"
        case .group: return "folder"
        case .all: return "text.bubble"
        }
    }

    private var emptyTitle: String {
        if viewModel.escapeAction == .clearSearch {
            return isClipboard ? "没有匹配的剪贴板记录" : "没有匹配的短语"
        }
        switch viewModel.filter {
        case .clipboard: return viewModel.settings.clipboardHistoryPaused ? "已暂停记录剪贴板历史" : "暂无剪贴板记录"
        case .favorites: return "还没有收藏"
        case .recent: return "还没有使用记录"
        case .ungrouped: return "没有未分组短语"
        case .group(let group): return "「\(PhraseStore.groupTitle(group, among: viewModel.groups))」为空"
        case .all: return "还没有短语"
        }
    }

    private var emptyHint: String {
        if viewModel.escapeAction == .clearSearch {
            return isClipboard ? "试试记录中的其他文字" : "换个关键词，或切换上方筛选条件"
        }
        switch viewModel.filter {
        case .clipboard:
            return viewModel.settings.clipboardHistoryPaused
                ? "点击上方的手掌图标，选择“恢复记录”"
                : (viewModel.settings.ignoreNextCopy
                    ? "将忽略下一次复制" : (viewModel.settings.clipboardPlainTextOnly ? "仅记录纯文本" : "复制的文字和网页链接会显示在这里"))
        case .favorites: return "右键点击短语，选择“收藏”"
        case .recent: return "填入过的短语会出现在这里"
        case .ungrouped: return "在短语管理中将分组改为“未分组”"
        case .group: return "在短语管理中把短语移入此分组"
        case .all: return "在短语管理中添加常用回复"
        }
    }

    // MARK: - Rows

    private func row(_ entry: PeekEntry, selected: Bool, index: Int) -> some View {
        let hovered = viewModel.hoveredIndex == index
        return HStack(alignment: .center, spacing: 9) {
            switch entry {
            case .phrase(let phrase):
                phraseContent(phrase, selected: selected)
            case .clipboard(let text):
                clipboardContent(text, selected: selected)
            }
            if index < 9 {
                KeyCap("⌘\(index + 1)")
                    .opacity(selected || hovered || opaque ? 1 : 0.68)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
            if selected {
                shape.fill(Color.accentColor.opacity(0.15))
                    .overlay {
                        shape.strokeBorder(
                            opaque ? Color.primary : Color.accentColor.opacity(0.26),
                            lineWidth: opaque ? 1.5 : 1)
                    }
            } else if hovered {
                shape.fill(.primary.opacity(0.065))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { viewModel.activate(entry) }
        .help(helpText(for: entry))
    }

    private func labels(for phrase: Phrase) -> PhraseRowLabels {
        PhraseRowLabels(
            phrase: phrase, query: viewModel.searchText, layout: .peek, match: viewModel.searchMatch(for: phrase.id))
    }

    private func phraseContent(_ phrase: Phrase, selected: Bool) -> some View {
        let labels = labels(for: phrase)
        return HStack(spacing: 10) {
            labels.symbol
            labels.details(among: viewModel.groups, lines: selected ? 2 : 1)
        }
    }

    private func clipboardContent(_ text: String, selected: Bool) -> some View {
        HStack(spacing: 9) {
            ReplySymbol(name: "doc.on.clipboard.fill", color: .teal)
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

    private func helpText(for entry: PeekEntry) -> String {
        switch entry {
        case .phrase(let phrase):
            return labels(for: phrase).preview
        case .clipboard(let text): return PeekViewModel.clipboardPreview(text)
        }
    }

    @ViewBuilder
    private func contextMenu(for entry: PeekEntry) -> some View {
        ForEach(viewModel.actions(for: entry), id: \.self) { action in
            let label = action.label(for: entry, rule: viewModel.applicationRule)
            if action == .favorite || action == .save { Divider() }
            Button(role: action == .delete ? .destructive : nil) {
                viewModel.perform(action, for: entry)
                if action == .favorite || action == .delete { focusSearch() }
            } label: {
                Label(label.title, systemImage: label.icon)
            }
        }
        if case .clipboard = entry {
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
        HStack(spacing: 4) {
            if !viewModel.entries.isEmpty {
                ViewThatFits(in: .horizontal) {
                    keyboardHints(includeNavigation: true).fixedSize()
                    keyboardHints(includeNavigation: false).fixedSize()
                }
            }
            Spacer(minLength: 0)
            hint("Esc", escapeHintLabel).fixedSize()
            if !viewModel.entries.isEmpty {
                Spacer(minLength: 0)
                Button {
                    viewModel.toggleActions()
                } label: {
                    HStack(spacing: 5) {
                        Text("操作").font(.callout.weight(.medium))
                        KeyCap("⌘K")
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).fixedSize()
                    .accessibilityLabel("操作").accessibilityIdentifier("peekActions")
                    .help("查看完整内容与更多操作（⌘K）")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
    }

    private func keyboardHints(includeNavigation: Bool) -> some View {
        HStack(spacing: 12) {
            if includeNavigation, viewModel.entries.count > 1 { hint("↑↓", "选择") }
            if viewModel.selectionPressesReturn {
                hint("↵", viewModel.applicationRule.returnPolicy == .verifiedFocus ? "焦点确认后回车" : "填入并回车")
                hint("⌘↵", "仅填入")
            } else {
                hint("↵", "填入")
                let count = min(9, viewModel.entries.count)
                hint(count == 1 ? "⌘1" : "⌘1–\(count)", "直接填入")
            }
        }
    }

    private var escapeHintLabel: String {
        switch viewModel.escapeAction {
        case .back: return "返回"
        case .clearSearch: return "清空搜索"
        case .clearFilter: return "清除筛选"
        case .close: return "关闭"
        }
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 3) {
            KeyCap(key)
            Text(label)
                .font(.caption)
                .foregroundStyle(.primary.opacity(0.75))
                .lineLimit(1)
        }
    }
}

/// Lays subviews out left-to-right and wraps to a new row when the width runs
/// out, so every filter chip stays visible without horizontal scrolling.
struct ChipFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = Self.fittedSizes(
            subviews.map { $0.sizeThatFits(.unspecified) },
            maxWidth: proposal.width ?? .infinity)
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
        let sizes = Self.fittedSizes(
            subviews.map { $0.sizeThatFits(.unspecified) }, maxWidth: bounds.width)
        let rows = Self.rows(for: sizes, width: bounds.width, spacing: spacing)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            let occupied = row.reduce(CGFloat.zero) { $0 + sizes[$1].width } + CGFloat(row.count - 1) * spacing
            let extra = max(0, bounds.width - occupied) / CGFloat(row.count)
            for index in row {
                let fitted = CGSize(width: sizes[index].width + extra, height: sizes[index].height)
                subviews[index].place(
                    at: CGPoint(x: x, y: y), anchor: .topLeading,
                    proposal: ProposedViewSize(fitted))
                x += fitted.width + spacing
            }
            y += (row.map { sizes[$0].height }.max() ?? 0) + spacing
        }
    }

    /// A group name is user text and can be arbitrarily long; without a cap its
    /// chip runs past the panel edge instead of truncating inside it.
    static func fittedSizes(_ sizes: [CGSize], maxWidth: CGFloat) -> [CGSize] {
        sizes.map { CGSize(width: min($0.width, maxWidth), height: $0.height) }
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
        // Balance just the last two lines without reordering a user's draggable filters.
        if var previous = rows.popLast() {
            while previous.count > row.count + 1, let last = previous.last,
                rowWidth + spacing + sizes[last].width <= width
            {
                rowWidth += spacing + sizes[last].width
                row.insert(previous.removeLast(), at: 0)
            }
            rows.append(previous)
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }
}
