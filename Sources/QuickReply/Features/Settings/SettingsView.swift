import AppKit
import CoreGraphics
import Foundation
import KeyboardShortcuts
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var permissionGranted = CGPreflightPostEventAccess()

    var body: some View {
        Form {
            Section("全局快捷键") {
                KeyboardShortcuts.Recorder("唤起搜索浮层：", name: .togglePeek)
                Text("在任何应用中都能唤出搜索浮层；清空即可禁用快捷键。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("填入行为") {
                Toggle("默认填入后按回车（一键发送）", isOn: $settings.pressEnterByDefault)
                Toggle("填入后还原剪贴板", isOn: $settings.restoreClipboard)
                if settings.restoreClipboard {
                    HStack {
                        Text("还原延迟")
                        Slider(value: $settings.restoreDelay, in: 0.1...0.6)
                        Text(String(format: "%.2fs", settings.restoreDelay))
                            .monospacedDigit()
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }

            Section("启动") {
                Toggle("登录时启动", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
            }

            Section("权限") {
                HStack {
                    Text(permissionGranted ? "辅助功能权限：已授权" : "辅助功能权限：未授权")
                        .foregroundStyle(permissionGranted ? Color.green : Color.orange)
                    Spacer()
                    Button("重新检测") {
                        permissionGranted = CGPreflightPostEventAccess()
                    }
                    Button("打开系统设置") {
                        if let url = URL(
                            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                        {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Text("“填入”功能需要辅助功能权限。修改授权后回到这里点“重新检测”。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("关于") {
                LabeledContent(
                    "版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
                Text("QuickReply — 快捷短语，一点即填")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 560)
        .onAppear {
            permissionGranted = CGPreflightPostEventAccess()
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}
