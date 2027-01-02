import AppKit
import ImageIO
import QuickReplyCore
import SwiftUI

/// The action list and preview share the original nonactivating panel and its key monitor.
struct PeekActionsView: View {
    @ObservedObject var viewModel: PeekViewModel
    let entry: PeekEntry
    @FocusState.Binding var focused: PeekView.SearchField?
    @State private var hovered: PeekAction?

    var body: some View {
        HStack(spacing: 0) {
            if viewModel.preview == .left { preview }
            if viewModel.preview != .inline { palette }
            if viewModel.preview == .right || viewModel.preview == .inline { preview }
        }
        .frame(height: 392)
    }

    private var back: some View {
        Button {
            viewModel.goBack()
        } label: {
            Image(systemName: "chevron.backward").font(.body.weight(.semibold))
                .frame(width: 28, height: 28)
                .background(.primary.opacity(0.06), in: Circle())
        }
        .buttonStyle(.plain)
        .help("返回（Esc）").accessibilityLabel("返回").accessibilityIdentifier("peekBack")
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                back
                PhraseSearchControls(
                    text: $viewModel.actionQuery, iconFont: .body, clearFont: .body, searchLabel: "搜索操作",
                    onClear: { focused = .actions }
                ) {
                    TextField("搜索操作", text: $0).font(.title3).focused($focused, equals: .actions)
                }
                KeyCap("Esc").accessibilityHidden(true)
            }
            .padding(.horizontal, 16).frame(height: 54)
            Divider().padding(.horizontal, 14)
            Text(entry.actionTitle).font(.callout.weight(.medium)).lineLimit(1)
                .foregroundStyle(.secondary).padding(.horizontal, 20).frame(height: 36)
            VStack(spacing: 2) {
                ForEach(viewModel.availableActions, id: \.self) { action in
                    row(action)
                }
            }.padding(.horizontal, 9)
            if viewModel.availableActions.isEmpty {
                Text("未找到操作").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.top, 68)
            }
            Spacer(minLength: 0)
            Divider().padding(.horizontal, 14)
            HStack(spacing: 6) {
                if viewModel.copyFailed {
                    Label("未能复制，请检查剪贴板后重试", systemImage: "exclamationmark.triangle")
                } else {
                    KeyCap("↑↓")
                    Text("选择操作")
                    Spacer()
                    if entry.phraseValue?.hasAttachments == false && entry.originalText.contains("{") {
                        Text("复制保留模板原文")
                    } else if entry.phraseValue?.hasAttachments == true {
                        Text("复制保留格式与图片")
                    }
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 38)
        }
        .frame(width: PeekView.panelSize.width)
        .accessibilityElement(children: .contain).accessibilityIdentifier("peekActionSurface")
        .defaultFocus($focused, .actions)
    }

    private func row(_ action: PeekAction) -> some View {
        let label = action.label(for: entry, rule: viewModel.applicationRule)
        let selected = viewModel.selectedAction == action
        return Button(role: action == .delete ? .destructive : nil) {
            viewModel.perform(action, for: entry)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: label.icon).frame(width: 20)
                    .foregroundColor(action == .delete ? .red : .accentColor)
                Text(action == .preview && viewModel.preview != nil ? "收起预览" : label.title)
                Spacer()
                if action == .plainText { Text("不回车").font(.caption).foregroundStyle(.secondary) }
                if selected {
                    KeyCap("↵").accessibilityHidden(true)
                } else if action == .onlyFill {
                    KeyCap("⌘↵").accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.16))
                } else if hovered == action {
                    RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.06))
                }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over in
            if over { hovered = action } else if hovered == action { hovered = nil }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("peekAction-" + action.rawValue)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if viewModel.preview == .inline { back }
                Text("完整内容").font(.headline)
                Text(entry.actionTitle).lineLimit(1).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).frame(height: 54)
            Divider().padding(.horizontal, 14)
            PeekPreviewContent(entry: entry)
            Divider().padding(.horizontal, 14)
            HStack {
                KeyCap("Esc")
                Text("返回操作")
                Spacer()
                if entry.phraseValue?.hasAttachments == false && entry.originalText.contains("{") {
                    Text("填入时展开变量")
                }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).frame(height: 38)
        }
        .frame(width: PeekView.panelSize.width)
        .overlay(alignment: viewModel.preview == .left ? .trailing : .leading) {
            if viewModel.preview != .inline {
                Rectangle().fill(.separator).frame(width: 1).padding(.vertical, 14)
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("peekPreviewSurface")
    }
}

struct PeekPreviewContent: View {
    let entry: PeekEntry
    @State private var image: CGImage?
    @State private var richText: AttributedString?
    @State private var ready = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if entry.phraseValue?.hasAttachments == true && !ready {
                    ProgressView().controlSize(.small).accessibilityLabel("正在载入预览")
                } else {
                    if let image {
                        Image(image, scale: 1, label: Text("短语图片"))
                            .resizable().scaledToFit()
                            .accessibilityIdentifier("peekPreviewImage")
                    } else if entry.phraseValue?.imageData != nil {
                        Text("图片无法预览").foregroundStyle(.secondary)
                    }
                    if let richText {
                        Text(richText)
                    } else if entry.phraseValue?.rtfData != nil {
                        Text("富文本无法预览").foregroundStyle(.secondary)
                    }
                    if !entry.originalText.isEmpty && richText.map({ String($0.characters) }) != entry.originalText {
                        if richText != nil { Text("纯文本").font(.caption).foregroundStyle(.secondary) }
                        Text(verbatim: entry.originalText)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            guard let phrase = entry.phraseValue, phrase.hasAttachments else { return }
            let thumbnail = await Self.thumbnail(phrase.imageData)
            guard !Task.isCancelled else { return }
            let rich = await Self.formatted(phrase.rtfData)
            guard !Task.isCancelled else { return }
            image = thumbnail
            richText = rich
            ready = true
        }
    }

    /// The preview never decodes the original full-size bitmap into a list row.
    nonisolated static func thumbnail(_ data: Data?) async -> CGImage? {
        guard let data = ManagerViewModel.acceptedImageAttachment(data),
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            ImagePixelBudget.allows(width: width, height: height, limit: ImagePixelBudget.defaultLimit),
            !Task.isCancelled
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1200,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    nonisolated static func formatted(_ data: Data?) async -> AttributedString? {
        guard let data = ManagerViewModel.acceptedRTFAttachment(data), !Task.isCancelled,
            let text = NSMutableAttributedString(rtf: data, documentAttributes: nil), text.length > 0
        else { return nil }
        // This surface is for inspection only; imported links must not open applications.
        let entire = NSRange(location: 0, length: text.length)
        text.removeAttribute(.link, range: entire)
        text.removeAttribute(.attachment, range: entire)
        return AttributedString(text)
    }
}
