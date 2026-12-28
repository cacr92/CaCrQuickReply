import AppKit
import CoreGraphics
import Foundation
import KeyboardShortcuts
import QuickReplyCore
import ServiceManagement
import SwiftUI

struct LoginItemState {
    var enabled = false
    var error: String?

    mutating func refresh(_ status: SMAppService.Status?) {
        guard let status else { return }
        enabled = status == .enabled
        error =
            status == .requiresApproval
            ? "需在“系统设置 → 通用 → 登录项”中允许 \(AppInfo.displayName) 登录时启动。" : nil
    }
}

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    var onOpenDataFolder: () -> Void = {}
    var onClearClipboardHistory: () -> Void = {}
    /// Lets the coordinator re-apply a trigger that was waiting for access.
    var onAccessibilityGranted: () -> Void = {}
    /// Names the action already using a recorded combo; nil means no conflict.
    var shortcutConflict: (KeyboardShortcuts.Shortcut, KeyboardShortcuts.Name) -> String? = {
        _, _ in nil
    }

    var loginStatus: () -> SMAppService.Status? = {
        UITestMode.isActive() ? nil : SMAppService.mainApp.status
    }

    @State private var login = LoginItemState()
    @State private var permissionGranted = AccessibilityPermission.hasAccess()

    var body: some View {
        Form {
            appHeader

            Section {
                Picker(selection: $settings.appTheme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.label).tag(theme)
                    }
                } label: {
                    SettingsLabel("应用主题", detail: "适用于全部窗口、浮层和截图界面")
                }
                .accessibilityIdentifier("appThemePicker")

                Picker(selection: $settings.panelPosition) {
                    ForEach(PanelPosition.allCases) { position in
                        Text(position.label).tag(position)
                    }
                } label: {
                    SettingsLabel("打开位置", detail: "多屏使用时，可让浮层跟随鼠标")
                }
            } header: {
                Label("外观与浮层", systemImage: "circle.lefthalf.filled")
            }

            Section {
                Picker("唤起方式", selection: $settings.hotKeyTrigger) {
                    Text("快捷键").tag(HotKeyTrigger.shortcut)
                    Text("双击修饰键").tag(HotKeyTrigger.doubleTapModifier)
                }
                if settings.hotKeyTrigger == .shortcut {
                    KeyboardShortcuts.Recorder(for: .togglePeek) {
                        SettingsLabel("搜索浮层", detail: "从任意应用呼出，清空快捷键可停用")
                    }
                    .shortcutValidation { shortcut in
                        validationResult(for: shortcut, name: .togglePeek)
                    }
                } else {
                    Picker(selection: $settings.doubleTapModifier) {
                        ForEach(DoubleTapDetector.Modifier.allCases, id: \.self) { modifier in
                            Text("\(modifier.symbol) \(modifier.displayName)").tag(modifier)
                        }
                    } label: {
                        SettingsLabel("双击修饰键", detail: "快速连按两次唤出浮层，需要辅助功能权限")
                    }
                }

                KeyboardShortcuts.Recorder(for: .screenshot) {
                    SettingsLabel("区域截图", detail: "按下后拖动框选，清空快捷键可停用")
                }
                .shortcutValidation { shortcut in
                    validationResult(for: shortcut, name: .screenshot)
                }
                .accessibilityIdentifier("screenshotShortcutRecorder")
            } header: {
                Label("全局快捷键", systemImage: "keyboard")
            }

            Section {
                Toggle(isOn: $settings.pressEnterByDefault) {
                    SettingsLabel("新建短语默认在填入后按回车", detail: "在聊天应用中可能会直接发送消息")
                }
                .accessibilityIdentifier("pressEnterDefaultToggle")
                Toggle(isOn: $settings.allowURLFill) {
                    SettingsLabel(
                        "允许通过 URL 填入短语",
                        detail: "关闭时仅打开浮层，开启后任何应用都可向当前输入框填入短语")
                }
                .accessibilityIdentifier("allowURLFillToggle")
            } header: {
                Label("填入行为", systemImage: "arrow.turn.down.left")
            } footer: {
                Text("填入时会替换剪贴板内容，原内容不会自动恢复。")
            }

            Section {
                Toggle("登录时自动启动", isOn: Binding(get: { login.enabled }, set: setLaunchAtLogin))
                    .accessibilityIdentifier("launchAtLoginToggle")
                if let error = login.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Label("启动", systemImage: "power")
            }

            Section {
                HStack(spacing: 8) {
                    Image(systemName: permissionGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(permissionGranted ? Color.green : Color.orange)
                    Text(permissionGranted ? "辅助功能权限：已授权" : "辅助功能权限：未授权")
                    Spacer()
                    Button("检查权限") { refreshPermission() }
                        .accessibilityIdentifier("accessibilityPermissionButton")
                    Button("打开系统设置") {
                        AccessibilityPermission.openSettings()
                    }
                }
                Text("填入时需要辅助功能权限来模拟 ⌘V。授权后请点“检查权限”。")
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.7))
            } header: {
                Label("权限", systemImage: "hand.raised")
            }

            Section {
                Toggle("暂停记录剪贴板历史", isOn: $settings.clipboardHistoryPaused)
                    .accessibilityIdentifier("clipboardHistoryPausedToggle")
                HStack {
                    Button("打开数据文件夹") {
                        onOpenDataFolder()
                    }
                    Spacer()
                    Button("清空剪贴板历史", role: .destructive) {
                        confirmClearClipboardHistory()
                    }
                }
                Text("短语保存在本地 phrases.json，每天备份，保留最近 7 份。剪贴板历史仅保存在内存中，退出时清空。密码管理器标记的隐藏内容不会被记录。")
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.7))
            } header: {
                Label("数据", systemImage: "externaldrive")
            }

            Section {
                LabeledContent("版本", value: AppInfo.version)
                LabeledContent("项目主页") {
                    Link(
                        "github.com/cacr92/CaCrQuickReply",
                        destination: URL(string: "https://github.com/cacr92/CaCrQuickReply")!)
                }
                Text("\(AppInfo.displayName) — 快捷短语，一点即填")
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.7))
            } header: {
                Label("关于", systemImage: "info.circle")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 620)
        .onAppear {
            refreshPermission(requestIfNeeded: false)
            login.refresh(loginStatus())
        }
        // Settings can change without closing this window.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermission(requestIfNeeded: false)
            login.refresh(loginStatus())
        }
    }

    // A refresh must never re-register an item disabled in System Settings.
    private func setLaunchAtLogin(_ enabled: Bool) {
        guard !UITestMode.isActive() else {
            login.enabled = enabled
            return
        }
        login.refresh(loginStatus())
        guard enabled != login.enabled else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            login.refresh(loginStatus())
        } catch {
            login.refresh(loginStatus())
            login.error = "设置失败：\(error.localizedDescription)"
        }
    }

    /// Rejects a combo already owned by another action before it is stored;
    /// the recorder shows the reason and keeps the previous shortcut.
    private func validationResult(
        for shortcut: KeyboardShortcuts.Shortcut,
        name: KeyboardShortcuts.Name
    ) -> KeyboardShortcuts.ValidationResult {
        HotKeys.validationResult(conflict: shortcutConflict(shortcut, name))
    }

    /// A negative preflight may be stale; the user-triggered buttons ask the
    /// system, whose answer is authoritative. Background refreshes stay quiet.
    private func refreshPermission(requestIfNeeded: Bool = true) {
        let granted = AccessibilityPermission.ensure(
            hasAccess: { AccessibilityPermission.hasAccess() },
            requestAccess: {
                requestIfNeeded ? AccessibilityPermission.requestIfNeeded() : false
            }
        )
        let wasGranted = permissionGranted
        permissionGranted = granted
        if Self.didGrantAccess(wasGranted: wasGranted, isGranted: granted) {
            onAccessibilityGranted()
        }
    }

    static func didGrantAccess(wasGranted: Bool, isGranted: Bool) -> Bool {
        isGranted && !wasGranted
    }

    private var appHeader: some View {
        Section {
            HStack(spacing: 12) {
                ReplyMark(size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppInfo.displayName)
                        .font(.title2.weight(.semibold))
                    HStack(spacing: 5) {
                        Image(systemName: permissionGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(permissionGranted ? Color.green : Color.orange)
                            .accessibilityHidden(true)
                        Text(permissionGranted ? "辅助功能已授权，可直接填入短语" : "填入短语需要辅助功能权限")
                            .foregroundStyle(.primary.opacity(0.78))
                    }
                    .font(.callout)
                }
                Spacer()
                Text("v\(AppInfo.version)")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .padding(.horizontal, 9)
                    .frame(minHeight: 23)
                    .background(.primary.opacity(0.065), in: .capsule)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                ReplyLight()
                    .clipShape(.rect(cornerRadius: 12))
                    .padding(-10)
            }
        }
    }

    private func confirmClearClipboardHistory() {
        if AppAlert.run(
            message: "清空剪贴板历史？", informative: "已记录的剪贴板内容将从浮层中移除，无法恢复。",
            buttons: ["清空", "取消"]) == .alertFirstButtonReturn
        {
            onClearClipboardHistory()
        }
    }
}

private struct SettingsLabel: View {
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    init(_ title: LocalizedStringKey, detail: LocalizedStringKey) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.primary.opacity(0.74))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
