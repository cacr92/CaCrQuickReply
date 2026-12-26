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

            Section("外观") {
                Picker("应用主题：", selection: $settings.appTheme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.label).tag(theme)
                    }
                }
                .accessibilityIdentifier("appThemePicker")
                Text("调整主窗口、搜索浮层、设置页与截图界面的明暗外观。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("全局快捷键") {
                Picker("唤起方式：", selection: $settings.hotKeyTrigger) {
                    Text("快捷键").tag(HotKeyTrigger.shortcut)
                    Text("双击修饰键").tag(HotKeyTrigger.doubleTapModifier)
                }
                if settings.hotKeyTrigger == .shortcut {
                    KeyboardShortcuts.Recorder("快捷键：", name: .togglePeek)
                        .shortcutValidation { shortcut in
                            validationResult(for: shortcut, name: .togglePeek)
                        }
                    Text("在任何应用中都能唤出搜索浮层；清空即可禁用快捷键。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Picker("双击修饰键：", selection: $settings.doubleTapModifier) {
                        ForEach(DoubleTapDetector.Modifier.allCases, id: \.self) { modifier in
                            Text("\(modifier.symbol) \(modifier.displayName)").tag(modifier)
                        }
                    }
                    Text("在任何应用中快速连按两次所选修饰键即可唤出浮层；监听全局按键需要辅助功能权限。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                KeyboardShortcuts.Recorder("截图快捷键：", name: .screenshot)
                    .shortcutValidation { shortcut in
                        validationResult(for: shortcut, name: .screenshot)
                    }
                    .accessibilityIdentifier("screenshotShortcutRecorder")
                Text("按此快捷键在任意应用中框选截图；清空即可禁用。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("浮层") {
                Picker("打开位置：", selection: $settings.panelPosition) {
                    ForEach(PanelPosition.allCases) { position in
                        Text(position.label).tag(position)
                    }
                }
                Text("“鼠标指针附近”适合多显示器。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("自动化") {
                Toggle("允许通过 URL 填入短语", isOn: $settings.allowURLFill)
                    .accessibilityIdentifier("allowURLFillToggle")
                Text("关闭时只允许 URL 打开搜索浮层；开启后任何能打开本应用 URL 的程序都可向当前输入框填入指定短语。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("填入行为") {
                Toggle("默认填入后按回车（一键发送）", isOn: $settings.pressEnterByDefault)
                    .accessibilityIdentifier("pressEnterDefaultToggle")
                Text("填入时会清除原剪贴板内容并写入该短语，不再备份或还原旧剪贴板。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("启动") {
                Toggle("登录时自动启动", isOn: Binding(get: { login.enabled }, set: setLaunchAtLogin))
                    .accessibilityIdentifier("launchAtLoginToggle")
                if let error = login.error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section("权限") {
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
                Text("填入功能通过模拟 ⌘V 实现，需要辅助功能权限。授权后回到这里点“检查权限”即可生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("数据") {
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
                Text("短语保存在本地 phrases.json（每日自动备份 7 份）；剪贴板历史仅存于内存，退出应用后清空。密码管理器标记的隐藏内容不会被记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("关于") {
                LabeledContent("版本", value: AppInfo.version)
                LabeledContent("项目主页") {
                    Link(
                        "github.com/cacr92/CaCrQuickReply",
                        destination: URL(string: "https://github.com/cacr92/CaCrQuickReply")!)
                }
                Text("\(AppInfo.displayName) — 快捷短语，一点即填")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(AppInfo.displayName)
                        .font(.title2.weight(.semibold))
                    Text("常用短语，一点即填")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("v\(AppInfo.version)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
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
