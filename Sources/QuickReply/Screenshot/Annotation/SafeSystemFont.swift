// Adapted from Capso (MIT) — https://github.com/lzhgus/Capso
import AppKit
import CoreText

extension NSFont {
    /// AppKit's font factories are audited `nonnull` but can still return nil at
    /// runtime; a nil bridged into an attributes dictionary aborts inside
    /// CoreText, so resolve through progressively more basic fonts instead.
    static func safeSystemFont(ofSize size: CGFloat, weight: NSFont.Weight) -> NSFont {
        if let font = validated(NSFont.systemFont(ofSize: size, weight: weight)) {
            return font
        }
        if let font = validated(NSFont.systemFont(ofSize: size)) {
            return font
        }
        // CTFontCreateWithName substitutes a usable font when the name is
        // unavailable, so it never yields NULL.
        return unsafeBitCast(CTFontCreateWithName("Helvetica" as CFString, size, nil), to: NSFont.self)
    }

    /// The nullability audit on the AppKit factories is not enforced at
    /// runtime; reinterpreting the bits is what makes a null observable.
    private static func validated(_ font: NSFont?) -> NSFont? {
        guard let font else { return nil }
        return unsafeBitCast(font, to: NSFont?.self)
    }
}
