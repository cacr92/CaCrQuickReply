// Compressed byte size does not bound the bitmap allocated by ImageIO or Core Graphics.
public enum ImagePixelBudget {
    public static let defaultLimit = 48_000_000

    static func allows(width: Int, height: Int, limit: Int) -> Bool {
        width > 0 && height > 0 && width <= limit / height
    }
}
