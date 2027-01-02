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
    var rulePhrases: () -> [Phrase] = { [] }
    var permissionDetails: () -> PermissionDiagnostics = { PermissionDiagnostics() }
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
    @State private var details: PermissionDiagnostics?

    var body: some View {
        Form {
            appHeader

            Section {
                Picker(selection: $settings.appTheme) {
                    ForEach(AppTheme.allCases) { theme in
                        Text(theme.label).tag(theme)
                    }
                } label: {
                    SettingsLabel("应用主题", detail: "应用于所有窗口、浮层和截图工具")
                }
                .accessibilityIdentifier("appThemePicker")

                Picker(selection: $settings.panelPosition) {
                    ForEach(PanelPosition.allCases) { position in
                        Text(position.label).tag(position)
                    }
                } label: {
                    SettingsLabel("浮层位置", detail: "使用多台显示器时，可选择跟随鼠标")
                }
            } header: {
                SettingsHeading("外观与浮层", icon: "circle.lefthalf.filled")
            }

            Section {
                Picker("打开搜索浮层", selection: $settings.hotKeyTrigger) {
                    Text("快捷键").tag(HotKeyTrigger.shortcut)
                    Text("双击修饰键").tag(HotKeyTrigger.doubleTapModifier)
                }
                if settings.hotKeyTrigger == .shortcut {
                    KeyboardShortcuts.Recorder(for: .togglePeek) {
                        SettingsLabel("搜索快捷键", detail: "清除后仍可点击菜单栏图标打开")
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
                        SettingsLabel("双击修饰键", detail: "快速连按两次，需要辅助功能权限")
                    }
                }

                KeyboardShortcuts.Recorder(for: .screenshot) {
                    SettingsLabel("截图快捷键", detail: "拖动框选区域，按回车复制截图")
                }
                .shortcutValidation { shortcut in
                    validationResult(for: shortcut, name: .screenshot)
                }
                .accessibilityIdentifier("screenshotShortcutRecorder")
            } header: {
                HStack {
                    SettingsHeading("全局快捷键", icon: "keyboard")
                    Spacer()
                    Picker("截图取字", selection: $settings.screenshotTextMode) {
                        Text("自动").tag(ScreenshotText.Mode.automatic)
                        Text("快速识别").tag(ScreenshotText.Mode.quick)
                        Text("精细识别").tag(ScreenshotText.Mode.detailed)
                    }
                    .fixedSize()
                    .controlSize(.small)
                    .accessibilityIdentifier("screenshotTextMode")
                    .help("自动会在大图或小字较多时分块补读。快速识别优先使用整图结果，精细识别会检查更小的区域。两种取字操作都在本机完成。")
                }
            }

            Section {
                Toggle(isOn: $settings.pressEnterByDefault) {
                    SettingsLabel("新短语默认在填入后按回车", detail: "在聊天应用中可能会直接发送消息")
                }
                .accessibilityIdentifier("pressEnterDefaultToggle")
                Toggle(isOn: $settings.allowURLFill) {
                    SettingsLabel(
                        "允许通过 URL 填入短语",
                        detail: "开启后，其他应用或网页可通过链接向当前输入框填入短语")
                }
                .accessibilityIdentifier("allowURLFillToggle")
            } header: {
                HStack {
                    SettingsHeading("填入行为", icon: "arrow.turn.down.left")
                    Spacer()
                    Button("应用与填入规则…") { settings.showingApplicationRules = true }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("applicationRulesButton")
                }
            } footer: {
                Text("填入会替换剪贴板内容，原内容不会自动恢复。")
            }

            Section {
                Toggle("暂停记录剪贴板历史", isOn: $settings.clipboardHistoryPaused)
                    .accessibilityIdentifier("clipboardHistoryPausedToggle")
                Button("清空剪贴板历史", role: .destructive) {
                    confirmClearClipboardHistory()
                }
            } header: {
                HStack {
                    SettingsHeading("剪贴板历史", icon: "doc.on.clipboard")
                    Spacer()
                    ClipboardPrivacyMenu(settings: settings)
                }
            } footer: {
                Text("历史仅存于内存，退出时清空。私密标记始终生效。敏感内容筛选可能误判或漏判，快速切换应用时来源可能不准确。")
            }

            Section {
                Toggle("登录时自动启动", isOn: Binding(get: { login.enabled }, set: setLaunchAtLogin))
                    .accessibilityIdentifier("launchAtLoginToggle")
                if let error = login.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("打开数据文件夹", action: onOpenDataFolder)
            } header: {
                SettingsHeading("启动与本地数据", icon: "externaldrive")
            } footer: {
                Text("短语保存在本机的 phrases.json 文件中。每天最多备份一次，保留最近 7 份。")
            }

            Section {
                LabeledContent("版本", value: AppInfo.version)
                LabeledContent("项目主页") {
                    Link(
                        "github.com/cacr92/CaCrQuickReply",
                        destination: URL(string: "https://github.com/cacr92/CaCrQuickReply")!)
                }
            } header: {
                SettingsHeading("关于", icon: "info.circle")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 620)
        .sheet(isPresented: $settings.showingApplicationRules) {
            ApplicationRulesView(
                settings: settings, phrases: rulePhrases(),
                applications: ApplicationRulesView.applications(for: settings, includeRunning: !UITestMode.isActive()))
        }
        .onAppear {
            refreshPermission(requestIfNeeded: false)
            login.refresh(loginStatus())
        }
        // Settings can change without closing this window.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermission(requestIfNeeded: false)
            login.refresh(loginStatus())
        }
        .onChange(of: settings.hotKeyTrigger) {
            if details != nil { details = permissionDetails() }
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
            login.error = "无法更改登录启动设置。\(error.localizedDescription)"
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
        if details != nil { details = permissionDetails() }
    }

    static func didGrantAccess(wasGranted: Bool, isGranted: Bool) -> Bool {
        isGranted && !wasGranted
    }

    private var appHeader: some View {
        Section {
            HStack(spacing: 10) {
                ReplyMark(size: 38)
                VStack(alignment: .leading, spacing: 4) {
                    Text(AppInfo.displayName)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Button {
                        details = details == nil ? permissionDetails() : nil
                    } label: {
                        HStack(spacing: 5) {
                            Image(
                                systemName: permissionGranted ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
                            )
                            .foregroundStyle(permissionGranted ? Color.green : Color.orange)
                            Text(permissionGranted ? "已允许发送粘贴按键" : "按键权限待确认")
                            Image(systemName: details == nil ? "chevron.down" : "chevron.up")
                                .font(.caption.weight(.semibold))
                        }
                        .contentShape(Rectangle())
                    }
                    .font(.callout)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("permissionDetailsButton")
                    .accessibilityValue(details == nil ? "已折叠" : "已展开")
                    .help(details == nil ? "展开权限诊断和最近一次填入结果" : "收起权限诊断")
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Button("打开系统设置") { AccessibilityPermission.openSettings() }
                        .help("打开“隐私与安全性”中的“辅助功能”")
                    Button("检查权限") { refreshPermission() }
                        .accessibilityIdentifier("accessibilityPermissionButton")
                        .help("检查发送粘贴按键的权限，必要时向系统请求")
                }
                .controlSize(.small)
                .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                ReplyLight()
                    .clipShape(.rect(cornerRadius: 12))
                    .padding(-10)
            }
            if let details {
                PermissionDetailsView(details: details, canPost: permissionGranted)
            }
        }
    }

    private func confirmClearClipboardHistory() {
        if AppAlert.run(
            message: "清空剪贴板历史？", informative: "此操作无法撤销。当前剪贴板内容和已保存的短语会保留。",
            buttons: ["清空", "取消"], destructive: true) == .alertFirstButtonReturn
        {
            onClearClipboardHistory()
        }
    }
}

private struct SettingsHeading: View {
    let title: LocalizedStringKey
    let icon: String

    init(_ title: LocalizedStringKey, icon: String) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)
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
