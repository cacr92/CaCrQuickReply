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
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                ReplyMark(size: 48)
                VStack(alignment: .leading, spacing: 5) {
                    Text("欢迎使用 \(AppInfo.displayName)")
                        .font(.title.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Text("无需切换应用，就能把常用回复填入当前输入框。")
                        .foregroundStyle(.primary.opacity(0.78))
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 12) {
                step(
                    icon: "magnifyingglass", color: .blue,
                    title: hotKeyDescription,
                    detail: "点击菜单栏图标，输入关键词或拼音搜索短语。"
                ) {
                    HStack(spacing: 6) {
                        KeyCap("↑↓")
                        Text("选择短语")
                        KeyCap("↵").padding(.leading, 8)
                        Text("填入")
                        KeyCap("Esc").padding(.leading, 8)
                        Text("返回或关闭")
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("用上下方向键选择短语，回车填入，按 Esc 返回或关闭")
                }
                Divider().padding(.leading, 42)
                step(
                    icon: "folder.fill", color: .teal,
                    title: "管理短语与模板",
                    detail: "右键点击菜单栏图标，选择“管理短语”来分组、导入 Excel 或编辑模板。"
                ) { EmptyView() }
                Divider().padding(.leading, 42)
                step(
                    icon: "hand.raised.fill", color: .indigo,
                    title: accessibilityGranted ? "已允许发送粘贴按键" : "允许发送粘贴按键",
                    detail: accessibilityGranted
                        ? "能否读取输入焦点取决于目标应用。展开设置页顶部的按键状态，可查看权限诊断。"
                        : "在系统设置中允许 \(AppInfo.displayName) 发送粘贴按键。目标应用的焦点访问权限可单独检查。"
                ) {
                    if !accessibilityGranted {
                        HStack(spacing: 8) {
                            Button("打开系统设置") {
                                AccessibilityPermission.openSettings()
                            }
                            Button("检查权限") {
                                accessibilityGranted = AccessibilityPermission.ensure(
                                    hasAccess: { AccessibilityPermission.hasAccess() },
                                    requestAccess: { AccessibilityPermission.requestIfNeeded() }
                                )
                            }
                        }
                        .controlSize(.small)
                        .padding(.top, 3)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.09)) }

            Button("开始使用") { onFinish() }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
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
                    .accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.primary.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
                accessory()
            }
        }
    }
}
