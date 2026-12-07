import SwiftUI

/// Ufolio's floating glass: the address bar, the Command Palette, previews, suggestions, notices
/// and pills. On macOS 26 it's Apple's own Liquid Glass, which bends and lights whatever is
/// behind it, draws its own edge and shadow, and costs next to nothing (the system draws it).
/// Before macOS 26 it's the frosted material with a hairline edge Ufolio has always used.
///
/// Window backgrounds stay as they are (`VisualEffect`): Apple keeps Liquid Glass for controls
/// that float above the content, not for the content itself.
extension View {
    /// - Parameters:
    ///   - shape: the glass's outline.
    ///   - edge: the hairline's strength before macOS 26 (Liquid Glass draws its own edge).
    ///   - material: the frosting before macOS 26.
    ///   - interactive: on macOS 26, the glass reacts to the pointer and to presses (for things you click).
    func ufolioGlass<S: InsettableShape>(in shape: S, edge: Double = 0.1, material: Material = .regularMaterial,
                                         interactive: Bool = false, lift: Double = 0) -> some View {
        modifier(UfolioGlass(shape: shape, edge: edge, material: material, interactive: interactive, lift: lift))
    }

    /// Applies `transform` only before macOS 26: for things Liquid Glass already does itself, such as
    /// a drop shadow (and the opaque plate some panels keep behind them to draw one cheaply, which
    /// would show through the glass).
    @ViewBuilder
    func beforeLiquidGlass<V: View>(_ transform: (Self) -> V) -> some View {
        if LiquidGlass.isOn { self } else { transform(self) }
    }
}

enum LiquidGlass {
    /// True on macOS 26 and later.
    static var isOn: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

private struct UfolioGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    let edge: Double
    let material: Material
    let interactive: Bool
    /// How much lighter than plain glass (0 = plain): a white wash over it, so it doesn't read dark.
    let lift: Double

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            let glass = lift > 0 ? Glass.regular.tint(Color.white.opacity(lift)) : .regular
            content.glassEffect(interactive ? glass.interactive() : glass, in: shape)
        } else {
            content
                .background(shape.fill(Color.white.opacity(lift)))
                .background(material, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(edge)).allowsHitTesting(false))
        }
    }
}

extension View {
    /// Liquid Glass on macOS 26; nothing at all before, for things that had no frosting of their own
    /// (such as the address bar, which sits straight on the toolbar).
    @ViewBuilder
    func liquidGlassOnly<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            self
        }
    }
}
