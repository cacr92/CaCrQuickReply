import AppKit
import SwiftUI

struct OnboardingView: View {
    let hotKeyDescription: String
    let onFinish: () -> Void

    @State private var accessibilityGranted: Bool

    init(
        hotKeyDescription: String,
        accessibilityGranted: Bool = AccessibilityPermission.hasAccess(),
        onFinish: @escaping () -> Void
    ) {
        self.hotKeyDescription = hotKeyDescription
        self.onFinish = onFinish
        _accessibilityGranted = State(initialValue: accessibilityGranted)
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                ReplyMark(size: 56)
                Text("欢迎使用 \(AppInfo.displayName)")
                    .font(.title.weight(.semibold))
                Text("从菜单栏选取常用短语，直接填入当前输入框。")
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.7))
            }
            .padding(.bottom, 6)

            VStack(alignment: .leading, spacing: 18) {
                step(
                    icon: "magnifyingglass", color: .blue,
                    title: hotKeyDescription,
                    detail: "点击菜单栏图标打开搜索，输入关键词后按回车填入。"
                ) {
                    EmptyView()
                }
                step(
                    icon: "hand.raised.fill", color: .indigo,
                    title: "辅助功能权限",
                    detail: accessibilityGranted
                        ? "可以直接把短语填入其他应用。"
                        : "填入需要模拟 ⌘V。请在系统设置中允许 \(AppInfo.displayName) 使用辅助功能。"
                ) {
                    HStack(spacing: 8) {
                        if !accessibilityGranted {
                            Button("打开系统设置") {
                                AccessibilityPermission.openSettings()
                            }
                            .controlSize(.small)
                            Button("重新检测") {
                                accessibilityGranted = AccessibilityPermission.ensure(
                                    hasAccess: { AccessibilityPermission.hasAccess() },
                                    requestAccess: { AccessibilityPermission.requestIfNeeded() }
                                )
                            }
                            .controlSize(.small)
                        } else {
                            Label("已授权", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    }
                }
                step(
                    icon: "folder.fill", color: .teal,
                    title: "管理短语与模板",
                    detail: "右键点击菜单栏图标，管理分组、导入 Excel 或编辑 {date} 等模板。"
                ) {
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            Button("开始使用") { onFinish() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 38)
        .padding(.vertical, 22)
        .frame(width: 520, height: 440)
        .background { ReplyLight() }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func step<Accessory: View>(
        icon: String,
        color: Color,
        title: String,
        detail: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ReplySymbol(name: icon, color: color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                accessory()
            }
        }
    }
}
