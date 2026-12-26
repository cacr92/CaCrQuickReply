import Foundation

/// Bounded, single-line text for list rows and tooltips. Search and paste keep
/// using the full value; only the rendering path is capped.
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
