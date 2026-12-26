import Foundation

/// Rows and tooltips share a display limit independent of search and paste.
public enum TextPreview {
    public static func singleLine(_ text: String, limit: Int = 220, truncationMarker: String = "…") -> String {
        let prefix = text.prefix(max(0, limit))
        let singleLine =
            String(prefix)
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return prefix.endIndex == text.endIndex ? singleLine : singleLine + truncationMarker
    }
}
