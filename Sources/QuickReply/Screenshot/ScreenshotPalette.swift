import AppKit

/// Chrome colours for the floating screenshot UI. Explicit, opaque values keep
/// the bar and its controls readable over any screenshot in both appearances;
/// the system's translucent window colour was the low-contrast part.
struct ScreenshotPalette {
    let barBackground: NSColor
    let barBorder: NSColor
    let separator: NSColor
    let icon: NSColor
    let swatchBorder: NSColor
    let infoBackground: NSColor
    let infoText: NSColor

    static func resolve(for appearance: NSAppearance) -> ScreenshotPalette {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    static let light = ScreenshotPalette(
        barBackground: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1),
        barBorder: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3),
        separator: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.2),
        icon: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1),
        swatchBorder: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.38),
        infoBackground: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        infoText: NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    )

    static let dark = ScreenshotPalette(
        barBackground: NSColor(srgbRed: 0.15, green: 0.15, blue: 0.16, alpha: 1),
        barBorder: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.35),
        separator: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.24),
        icon: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1),
        swatchBorder: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.45),
        infoBackground: NSColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1),
        infoText: NSColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1)
    )
}

/// Resolves its color in `updateLayer` so a theme switch does not leave a
/// frozen CGColor behind.
final class PaletteSeparatorView: NSView {
    convenience init(height: CGFloat) {
        self.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 1).isActive = true
        heightAnchor.constraint(equalToConstant: height).isActive = true
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = ScreenshotPalette.resolve(for: effectiveAppearance).separator.cgColor
    }
}
