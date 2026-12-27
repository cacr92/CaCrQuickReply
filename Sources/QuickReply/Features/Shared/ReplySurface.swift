import SwiftUI

extension EnvironmentValues {
    var prefersOpaqueSurfaces: Bool {
        accessibilityReduceTransparency || colorSchemeContrast == .increased
    }
}

/// A single material under each floating control group keeps text and controls on the same plane.
struct ReplySurface: ViewModifier {
    let cornerRadius: CGFloat
    let opaque: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26, *) {
            content
                .background(opaque ? Color(nsColor: .controlBackgroundColor) : .clear, in: shape)
                .glassEffect(opaque ? .identity : .regular, in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(opaque ? 0.4 : 0), lineWidth: 1) }
        } else {
            content
                .background(
                    opaque ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.regularMaterial),
                    in: shape
                )
                .overlay { shape.strokeBorder(.primary.opacity(opaque ? 0.4 : 0.16), lineWidth: 1) }
        }
    }
}

struct ReplyPrimaryAction: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
    }
}

/// The conversation and lightning bolt echo the menu bar app's icon at small sizes.
struct ReplyMark: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "text.bubble.fill")
            .resizable()
            .scaledToFit()
            .foregroundStyle(.white, .blue.gradient)
            .frame(width: size, height: size)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "bolt.fill")
                    .font(.system(size: size * 0.52, weight: .bold))
                    .foregroundStyle(.yellow.gradient)
                    .shadow(color: .orange.opacity(0.5), radius: 1, y: 1)
                    .offset(x: size * 0.05)
            }
            .accessibilityHidden(true)
    }
}

struct ReplyLight: View {
    @Environment(\.prefersOpaqueSurfaces) private var opaque

    var body: some View {
        if !opaque {
            ZStack {
                EllipticalGradient(colors: [.cyan.opacity(0.24), .clear], center: .topLeading, endRadiusFraction: 0.86)
                EllipticalGradient(
                    colors: [.indigo.opacity(0.18), .clear], center: .bottomTrailing, endRadiusFraction: 0.92)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
