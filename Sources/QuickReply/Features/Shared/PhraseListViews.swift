import QuickReplyCore
import SwiftUI

/// The panel owns keyboard focus and history actions, while the manager owns its search background.
struct PhraseSearchControls<Field: View>: View {
    @Binding var text: String
    let iconFont: Font
    let clearFont: Font
    var searchLabel: LocalizedStringKey = "搜索短语"
    var onClear: () -> Void = {}
    @ViewBuilder var field: (Binding<String>) -> Field

    var body: some View {
        Image(systemName: "magnifyingglass")
            .font(iconFont)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        field($text)
            .textFieldStyle(.plain)
            .accessibilityLabel(searchLabel)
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
    var match: FuzzySearch.Match?

    var title: some View {
        let text = match?.preview(.title, fallback: phrase.displayTitle) ?? TextPreview.singleLine(phrase.displayTitle)
        return Text.highlighted(text, query: query, match: match)
            .font(.headline)
            .lineLimit(1)
    }

    var preview: String {
        let text = phrase.displayContent.isEmpty ? phrase.displayTitle : phrase.displayContent
        return match?.preview(.content, fallback: text) ?? TextPreview.singleLine(text)
    }

    private var matchLabel: String? {
        if let alias = match?.hits.first(where: { $0.field == .alias })?.literal {
            return "别名 " + TextPreview.singleLine(alias.base, limit: 12)
        }
        return match?.hits.contains(where: { $0.field == .pinyin }) == true ? "拼音" : nil
    }

    func details(among groups: [String], lines: Int, showUseCount: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                title
                favoriteBadge
                autoReturn
                if let matchLabel {
                    Text(matchLabel)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(.primary.opacity(0.8))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.primary.opacity(0.08), in: .capsule)
                        .frame(maxWidth: 86)
                }
                Spacer(minLength: 0)
                if showUseCount && phrase.useCount > 0 {
                    Text("\(phrase.useCount) 次")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.primary.opacity(0.78))
                        .lineLimit(1)
                }
                group(among: groups)
            }
            summary(lines: lines)
        }
    }

    @ViewBuilder private func summary(lines: Int) -> some View {
        let content = phrase.displayContent
        if !content.isEmpty && content != phrase.displayTitle {
            Text.highlighted(preview, query: query, match: match)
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
            Text.highlighted(name, query: query, match: match)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary.opacity(0.72))
                .frame(maxWidth: 72, alignment: .trailing)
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
