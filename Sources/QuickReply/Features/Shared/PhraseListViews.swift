import QuickReplyCore
import SwiftUI

/// The panel owns keyboard focus and history actions, while the manager owns its search background.
struct PhraseSearchControls<Field: View>: View {
    @Binding var text: String
    let iconFont: Font
    let clearFont: Font
    var onClear: () -> Void = {}
    @ViewBuilder var field: (Binding<String>) -> Field

    var body: some View {
        Image(systemName: "magnifyingglass")
            .font(iconFont)
            .foregroundStyle(.secondary)
        field($text)
            .textFieldStyle(.plain)
            .accessibilityLabel("搜索短语")
        if !text.isEmpty {
            Button {
                text = ""
                onClear()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(clearFont)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("清空搜索")
            .accessibilityLabel("清空搜索")
        }
    }
}

/// Keep metadata on the title line so a group name never shortens the preview.
struct PhraseRowLabels {
    enum Layout { case manager, peek }

    let phrase: Phrase
    let query: String
    let layout: Layout

    var title: some View {
        Text.highlighted(TextPreview.singleLine(phrase.displayTitle), query: query)
            .font(.headline)
            .lineLimit(1)
    }

    func details(among groups: [String], lines: Int, showUseCount: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                title
                favoriteBadge
                autoReturn
                if layout == .manager { Spacer(minLength: 0) }
                if showUseCount && phrase.useCount > 0 {
                    Text("\(phrase.useCount) 次")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.primary.opacity(0.78))
                        .lineLimit(1)
                }
                group(among: groups)
                if layout == .peek { Spacer(minLength: 0) }
            }
            summary(lines: lines)
        }
    }

    @ViewBuilder private func summary(lines: Int) -> some View {
        let content = phrase.displayContent
        if !content.isEmpty && content != phrase.displayTitle {
            Text.highlighted(TextPreview.singleLine(content), query: query)
                .font(.callout)
                .foregroundStyle(.primary.opacity(0.78))
                .lineLimit(lines)
        }
    }

    @ViewBuilder var symbol: some View {
        if phrase.imageData != nil {
            ReplySymbol(name: "photo.fill", color: .teal)
                .accessibilityLabel("图片短语")
                .help("图片短语")
        } else if phrase.rtfData != nil {
            ReplySymbol(name: "doc.richtext.fill", color: .indigo)
                .accessibilityLabel("保留格式")
                .help("保留格式")
        } else if phrase.isFavorite {
            ReplySymbol(name: "star.fill", color: .orange)
                .accessibilityLabel("已收藏")
        } else {
            ReplySymbol(name: "text.bubble.fill", color: .blue)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var favoriteBadge: some View {
        if phrase.hasAttachments && phrase.isFavorite {
            Image(systemName: "star.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityLabel("已收藏")
        }
    }

    @ViewBuilder private var autoReturn: some View {
        if phrase.pressEnterAfter {
            Image(systemName: "return")
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
                .help(layout == .peek ? "填入后自动回车；按 ⌘↵ 可跳过" : "填入后自动回车")
                .accessibilityLabel("填入后自动回车")
        }
    }

    @ViewBuilder private func group(among groups: [String]) -> some View {
        if let group = PhraseStore.normalizedGroup(phrase.group) {
            let name = PhraseStore.groupTitle(group, among: groups)
            HStack(spacing: 5) {
                if layout == .peek { Text("·").accessibilityHidden(true) }
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary.opacity(0.75))
            .frame(maxWidth: 72, alignment: layout == .peek ? .leading : .trailing)
            .help(name)
        }
    }
}

struct ReplySymbol: View {
    @Environment(\.backgroundProminence) private var prominence
    let name: String
    let color: Color

    var body: some View {
        let tint = prominence == .increased ? Color.white : color
        Image(systemName: name)
            .font(.body.weight(.semibold))
            .foregroundStyle(tint.gradient)
            .frame(width: 32, height: 32)
            .background(tint.opacity(0.13), in: .rect(cornerRadius: 10))
    }
}
