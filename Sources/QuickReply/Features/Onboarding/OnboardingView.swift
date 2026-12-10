import AppKit
import SwiftUI

struct OnboardingView: View {
    let hotKeyDescription: String
    let onFinish: () -> Void

    @State private var accessibilityGranted = CGPreflightPostEventAccess()

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 64, height: 64)
                    .background(
                        Color.accentColor.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                Text("欢迎使用 \(AppInfo.displayName)")
                    .font(.title2.weight(.semibold))
                Text("常用短语常驻菜单栏，选中即填入当前输入框。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)

            VStack(alignment: .leading, spacing: 14) {
                step(
                    number: 1,
                    title: "随时唤起",
                    detail: "\(hotKeyDescription)，输入关键词后按 ↵ 填入。也可以在菜单栏图标上左键打开。"
                ) {
                    EmptyView()
                }
                step(
                    number: 2,
                    title: "授权辅助功能",
                    detail: accessibilityGranted
                        ? "已授权，可以直接把短语填入其他应用。"
                        : "填入通过模拟 ⌘V 实现，需要在系统设置中勾选 \(AppInfo.displayName)。"
                ) {
                    HStack(spacing: 8) {
                        if !accessibilityGranted {
                            Button("打开系统设置") { openAccessibilitySettings() }
                                .controlSize(.small)
                            Button("重新检测") {
                                accessibilityGranted = AccessibilityPermission.ensure(
                                    hasAccess: { CGPreflightPostEventAccess() },
                                    requestAccess: {
                                        guard !UITestMode.isActive() else { return false }
                                        return CGRequestPostEventAccess()
                                    }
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
                    number: 3,
                    title: "管理短语与模板",
                    detail: "右键菜单栏图标进入管理，支持分组、收藏、Excel 导入与 {date}、{变量} 等模板。"
                ) {
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)

            Button("开始使用") { onFinish() }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 520, height: 440)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func step<Accessory: View>(
        number: Int,
        title: String,
        detail: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22, height: 22)
                .background(
                    Color.accentColor.opacity(0.14),
                    in: Circle()
                )
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                accessory()
            }
        }
    }

    private func openAccessibilitySettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
