import SwiftUI

/// Accent-tinted tile above empty-state copy, shared by the peek overlay and
/// the manager's phrase list.
struct EmptyStateIcon: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 24, weight: .regular))
            .foregroundStyle(Color.accentColor)
            .frame(width: 56, height: 56)
            .background(
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.18), Color.accentColor.opacity(0.05)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.15), lineWidth: 0.5)
            )
            .padding(.bottom, 2)
            .accessibilityHidden(true)
    }
}
