import Foundation

/// Rows and tooltips share a display limit independent of search and paste.
public enum TextPreview {
    // CoreText on macOS 26 can stall when truncating mixed text with inline attachment placeholders.
    public static func layoutLabel(_ text: String) -> String {
        guard text.unicodeScalars.contains("\u{FFFC}") else { return text }
        let cleaned = String(text.unicodeScalars.filter { $0 != "\u{FFFC}" })
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "附件" : cleaned
    }

    public static func singleLine(_ text: String, limit: Int = 220, truncationMarker: String = "…") -> String {
        let prefix = text.prefix(max(0, limit))
        let singleLine =
            String(prefix)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return layoutLabel(singleLine) + (prefix.endIndex == text.endIndex ? "" : truncationMarker)
    }
}
