import SwiftUI

/// Small keyboard-key badge used in hint footers.
struct KeyCap: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(.caption, design: .rounded, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 4)
            .frame(minWidth: 19, minHeight: 19)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 5))
            .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.14), lineWidth: 0.5) }
            .fixedSize()
    }
}
