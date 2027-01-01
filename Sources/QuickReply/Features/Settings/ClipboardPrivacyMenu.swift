import SwiftUI

struct ClipboardPrivacyMenu: View {
    @ObservedObject var settings: SettingsStore
    var inPanel = false
    var openSettings: (() -> Void)?

    var body: some View {
        let active = settings.clipboardHistoryPaused || settings.ignoreNextCopy
        let groups = settings.clipboardCommands
        Menu {
            if active {
                Text(settings.clipboardStatus)
                Divider()
            }
            ForEach(groups.indices, id: \.self) { index in
                if index > 0 { Divider() }
                ForEach(groups[index]) { command in
                    if let checked = settings.clipboardCheckmark(command) {
                        Toggle(
                            command.rawValue,
                            isOn: Binding(
                                get: { settings.clipboardCheckmark(command) ?? false },
                                set: { value in
                                    if value != checked { settings.performClipboardCommand(command) }
                                }))
                    } else {
                        Button(command.rawValue) {
                            if command == .applications { openSettings?() }
                            settings.performClipboardCommand(command)
                        }
                    }
                }
            }
        } label: {
            if inPanel {
                Image(systemName: settings.ignoreNextCopy ? "hand.raised.fill" : "hand.raised")
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            } else {
                Text(settings.clipboardStatus).lineLimit(1)
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(inPanel ? .hidden : .visible)
        .fixedSize()
        .accessibilityLabel("剪贴板隐私")
        .accessibilityIdentifier("clipboardPrivacyButton")
        .help(settings.clipboardStatus + "。可临时暂停、忽略一次或调整记录范围。")
    }
}
