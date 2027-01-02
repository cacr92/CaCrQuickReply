import AppKit
import SwiftUI

/// A child view keeps both screenshot surfaces in their own window and responder chain.
@MainActor
struct PrivacyReview: View {
    enum Decision {
        case cancel
        case manual(AnnotationColor)
        case apply([PixelateObject])
    }

    let source: FrozenRegion?
    let selection: CGRect
    let size: CGSize
    let objects: [any AnnotationObject]
    let mode: ScreenshotText.Mode
    let preset: AnnotationColor
    let finish: (Decision) -> Void

    @State private var scan: ScreenshotPrivacy?
    @State private var message = "正在本机查找敏感信息…"
    @State private var color = AnnotationColor.black
    @State private var keyword = ""
    @State private var excluded: Set<Int> = []

    init(
        source: FrozenRegion?, selection: CGRect = .zero, size: CGSize, objects: [any AnnotationObject],
        mode: ScreenshotText.Mode, preset: AnnotationColor, finish: @escaping (Decision) -> Void
    ) {
        self.source = source
        self.selection = selection
        self.size = size
        self.objects = objects.map { $0.copy() }
        self.mode = mode
        self.preset = preset
        self.finish = finish
    }

    func install(in parent: NSView) -> NSView {
        let host = NSHostingView(rootView: self)
        host.sizingOptions = []
        host.frame = parent.bounds
        host.autoresizingMask = [.width, .height]
        host.setAccessibilityIdentifier("privacyReview")
        parent.addSubview(host)
        return host
    }

    var body: some View {
        let hits = scan?.candidates(matching: keyword) ?? []
        let selected = hits.filter { !excluded.contains($0.id) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("隐私遮挡", systemImage: AnnotationTool.redact.symbolName).font(.headline)
                Spacer()
                Button("全选") { excluded.removeAll() }
                    .disabled(hits.count == selected.count)
                    .accessibilityIdentifier("privacyAll")
            }
            Text("按识别行遮挡，可能有遗漏。导出前请核对图片。")
                .font(.callout).foregroundStyle(.secondary)
            TextField("额外查找的文字（可选）", text: $keyword)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .accessibilityIdentifier("privacyKeyword")
            Group {
                if let scan, !hits.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(hits) { hit in
                                candidate(hit, in: scan.image)
                            }
                        }.padding(6)
                    }
                } else {
                    Text(message).multilineTextAlignment(.center)
                        .foregroundStyle(.secondary).padding(8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
            swatches
            HStack {
                Button("取消") { finish(.cancel) }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("privacyCancel")
                Spacer()
                Button("手动框选") { finish(.manual(color)) }
                    .accessibilityIdentifier("privacyManual")
                Button("遮挡所选（\(selected.count)）") {
                    guard let scan, !selected.isEmpty else { return }
                    finish(.apply(scan.masks(for: selected, color: color, size: size)))
                }
                .buttonStyle(.borderedProminent)
                .disabled(selected.isEmpty)
                .accessibilityIdentifier("privacyApply")
            }
        }
        .padding(16)
        .frame(width: 364, height: 322)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(nsColor: .windowBackgroundColor))
                .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        }
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(.separator))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.2))
        .task { await load() }
    }

    private var swatches: some View {
        let colors = AnnotationColor.allCases
        return HStack(spacing: 7) {
            Text("实色").font(.callout)
            ForEach(colors.contains(preset) ? colors : colors + [preset], id: \.self) { choice in
                Button {
                    color = choice
                } label: {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(nsColor: choice.nsColor))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.primary.opacity(0.2)))
                        .overlay {
                            if choice == color {
                                Image(systemName: "checkmark").font(.caption.bold())
                                    .foregroundStyle(choice == .white || choice == .yellow ? .black : .white)
                            }
                        }
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .help(choice.displayName)
                .accessibilityLabel(choice.displayName)
                .accessibilityValue(choice == color ? "已选择" : "")
                .accessibilityIdentifier("privacyColor-" + choice.rawValue)
            }
        }
    }

    private func candidate(_ hit: ScreenshotPrivacy.Candidate, in image: CGImage) -> some View {
        let included = Binding(
            get: { !excluded.contains(hit.id) },
            set: { include in
                if include { excluded.remove(hit.id) } else { excluded.insert(hit.id) }
            })
        return HStack(spacing: 8) {
            Toggle(hit.label, isOn: included).toggleStyle(.checkbox)
                .accessibilityIdentifier("privacyHit-\(hit.id)")
            Spacer()
            if let crop = image.cropping(to: hit.rect) {
                Image(decorative: crop, scale: 1)
                    .resizable().scaledToFit().frame(maxWidth: 145, maxHeight: 29)
            }
            Text("\(Int(hit.rect.minY)) px").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .help("距图片顶部的位置")
        }.frame(height: 30)
    }

    private func load() async {
        guard let source else {
            message = "快照尚未就绪，可手动框选或稍后再试。"
            return
        }
        do {
            let result = try await ScreenshotPrivacy.review(
                source: source, selection: selection, size: size, objects: objects, mode: mode)
            try Task.checkCancellation()
            scan = result
            message = "未找到匹配行，可输入文字或手动框选。"
        } catch {
            guard !Task.isCancelled else { return }
            message =
                error as? ScreenshotError == .noRecognizedText
                ? "没有识别出文字，可手动框选。" : "本次识别未完成，可手动框选。"
        }
    }
}
