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
                    .foregroundStyle(.tertiary)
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
            .font(layout == .peek ? .body.weight(.medium) : .callout.weight(.medium))
            .lineLimit(1)
    }

    @ViewBuilder func summary(lines: Int) -> some View {
        let content = phrase.displayContent
        if !content.isEmpty && content != phrase.displayTitle {
            Text.highlighted(TextPreview.singleLine(content), query: query)
                .font(layout == .peek ? .subheadline : .caption)
                .foregroundStyle(.secondary)
                .lineLimit(lines)
        }
    }

    @ViewBuilder var favorite: some View {
        if phrase.isFavorite {
            Image(systemName: "star.fill")
                .font(.caption2)
                .foregroundStyle(.yellow)
                .accessibilityLabel("已收藏")
        }
    }

    @ViewBuilder var attachment: some View {
        if phrase.hasAttachments {
            let image = phrase.imageData != nil
            let label = image ? "图片短语" : "保留格式"
            let icon = Image(systemName: image ? "photo" : "textformat")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .accessibilityLabel(label)
            if layout == .manager {
                icon.help(label)
            } else {
                icon
            }
        }
    }

    @ViewBuilder var autoReturn: some View {
        if phrase.pressEnterAfter {
            Image(systemName: "return")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .help(layout == .peek ? "填入后自动回车；按 ⌘↵ 可跳过" : "填入后自动回车")
                .accessibilityLabel("填入后自动回车")
        }
    }

    @ViewBuilder func group(among groups: @autoclosure () -> [String]) -> some View {
        if let group = PhraseStore.normalizedGroup(phrase.group) {
            Text(PhraseStore.groupTitle(group, among: groups()))
                .font(layout == .peek ? .caption2.weight(.medium) : .caption2)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.primary.opacity(layout == .peek ? 0.08 : 0.07)))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
