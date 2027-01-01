import SwiftUI

struct PermissionDetailsView: View {
    let details: PermissionDiagnostics
    let canPost: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("按键投递", canPost ? "已允许" : "尚未确认")
            row("目标应用", details.targetDescription)
            row("原输入框", details.report?.focus.rawValue ?? "尚未检查")
            row("上次填入", details.report?.outcome.rawValue ?? "暂无记录")
            Divider()
            row("屏幕录制", details.screenRecording ? "预检通过" : "预检未通过")
            row("双击修饰键", details.monitorDescription)
            Text("目标和焦点来自上次填入。无法确认焦点时仍可尝试粘贴，是否接受由目标应用决定。双击修饰键需要全局按键监听。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).fixedSize()
            Spacer(minLength: 0)
            Text(value)
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }
}
