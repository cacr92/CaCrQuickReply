import Foundation
import SwiftUI
import AppKit
import Combine
import CoreGraphics
import Carbon
import ServiceManagement

final class HotKeyRecorder: ObservableObject {
    @Published var isRecording = false

    private var monitor: Any?
    private var onRecord: ((UInt32, UInt32, String) -> Void)?

    func start(onRecord: @escaping (UInt32, UInt32, String) -> Void) {
        guard !isRecording else { return }
        self.onRecord = onRecord
        isRecording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isRecording else { return event }
            if event.keyCode == 53 { // Esc cancels recording
                self.stop()
                return nil
            }
            let carbon = Self.carbonModifiers(from: event.modifierFlags)
            guard carbon != 0 else {
                NSSound.beep()
                return nil
            }
            let display = Self.displayString(for: event)
            self.onRecord?(UInt32(event.keyCode), carbon, display)
            self.stop()
            return nil
        }
    }

    func stop() {
        isRecording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    private static func displayString(for event: NSEvent) -> String {
        var parts = ""
        if event.modifierFlags.contains(.control) { parts += "⌃" }
        if event.modifierFlags.contains(.option) { parts += "⌥" }
        if event.modifierFlags.contains(.shift) { parts += "⇧" }
        if event.modifierFlags.contains(.command) { parts += "⌘" }
        let key = event.charactersIgnoringModifiers?.uppercased() ?? "?"
        return parts + (key == " " ? "Space" : key)
    }
}

struct SettingsView: View {
    @ObservedObject var settings: SettingsStore
    @StateObject private var recorder = HotKeyRecorder()
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var permissionGranted = CGPreflightPostEventAccess()

    var body: some View {
        Form {
            Section("全局快捷键") {
                HStack {
                    Text(recorder.isRecording ? "请按下新的组合键…" : settings.hotKeyDisplay)
                        .font(.system(.body, design: .monospaced))
                    Spacer()
                    Button(recorder.isRecording ? "取消" : "录制") {
                        if recorder.isRecording {
                            recorder.stop()
                        } else {
                            recorder.start { code, modifiers, display in
                                settings.setHotKey(code: code, modifiers: modifiers, display: display)
                            }
                        }
                    }
                }
                Text("用于在任意应用中唤起搜索浮层。")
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
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Text("“填入”功能需要辅助功能权限。修改授权后回到这里点“重新检测”。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("关于") {
                LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0")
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
