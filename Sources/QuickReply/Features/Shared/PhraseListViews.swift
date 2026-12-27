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

/// Each list arranges the same labels differently and retains its own selection and gestures.
struct PhraseRowLabels {
    enum Layout { case manager, peek }

    let phrase: Phrase
    let query: String
    let layout: Layout

    var title: some View {
        Text.highlighted(TextPreview.singleLine(phrase.displayTitle), query: query)
            .font(layout == .peek ? .headline : .body.weight(.medium))
            .lineLimit(1)
    }

    @ViewBuilder func summary(lines: Int) -> some View {
        let content = phrase.displayContent
        if !content.isEmpty && content != phrase.displayTitle {
            Text.highlighted(TextPreview.singleLine(content), query: query)
                .font(layout == .peek ? .callout : .subheadline)
                .foregroundStyle(.primary.opacity(0.75))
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

    @ViewBuilder var favoriteBadge: some View {
        if phrase.hasAttachments && phrase.isFavorite {
            Image(systemName: "star.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityLabel("已收藏")
        }
    }

    @ViewBuilder var autoReturn: some View {
        if phrase.pressEnterAfter {
            Image(systemName: "return")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .help(layout == .peek ? "填入后自动回车；按 ⌘↵ 可跳过" : "填入后自动回车")
                .accessibilityLabel("填入后自动回车")
        }
    }

    @ViewBuilder func group(among groups: @autoclosure () -> [String]) -> some View {
        if let group = PhraseStore.normalizedGroup(phrase.group) {
            Text(PhraseStore.groupTitle(group, among: groups()))
                .font(.caption.weight(.medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.065), in: .capsule)
                .foregroundStyle(.primary.opacity(0.74))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 72, alignment: .trailing)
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
