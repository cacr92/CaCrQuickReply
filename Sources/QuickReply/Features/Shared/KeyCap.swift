import SwiftUI

/// Small keyboard-key badge used in hint footers.
struct KeyCap: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
    }
}
