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
            let glass = lift > 0 ? Glass.regular.tint(Color.white.opacity(lift)) : Glass.regular.tint(GreenGlass.nightTop.opacity(0.14))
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

/// Ufolio's one glass: frosted, lightly tinted Ufolio green (the Setup Guide's look). Black-based
/// in Dark Mode, white-based in Light Mode. Behind the browser window, the tab column, the start
/// page, Settings, History, the Setup Guide and the bars over a page.
struct GreenGlass: View {
    var blending: NSVisualEffectView.BlendingMode = .behindWindow
    /// Always the dark version (popups), whatever the window's appearance.
    var alwaysDark = false
    @Environment(\.colorScheme) private var scheme

    static let nightTop = Color(red: 0.10, green: 0.32, blue: 0.19)
    static let nightBottom = Color(red: 0.05, green: 0.19, blue: 0.12)

    /// Frosted Window off (the default on Intel Macs): the window's own background is solid green.
    /// Blurring the desktop behind the window is redone on every frame of a scroll, and on Intel
    /// graphics that made macOS's window drawing work about a third harder than for Safari.
    /// Popups and bars keep their glass.
    @AppStorage(Prefs.frostedWindow) private var frostedWindow = !Prefs.isIntel

    var body: some View {
        let night = alwaysDark || scheme == .dark
        if blending == .behindWindow, !alwaysDark, !frostedWindow {
            LinearGradient(colors: night ? [Color(red: 0.08, green: 0.21, blue: 0.13), Color(red: 0.05, green: 0.13, blue: 0.09)]
                                         : [Color(red: 0.89, green: 0.95, blue: 0.91), Color(red: 0.83, green: 0.91, blue: 0.86)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        } else {
            frosted(night: night)
        }
    }

    private func frosted(night: Bool) -> some View {
        ZStack {
            VisualEffect(material: night ? .hudWindow : .sidebar, blending: blending,
                         appearance: alwaysDark ? NSAppearance(named: .darkAqua) : nil, alwaysActive: alwaysDark)
            LinearGradient(colors: night ? [Self.nightTop, Self.nightBottom]
                                         : [Color(red: 0.86, green: 0.96, blue: 0.89), Color(red: 0.79, green: 0.92, blue: 0.83)],
                           startPoint: .top, endPoint: .bottom)
                .opacity(alwaysDark ? 0.55 : night ? 0.42 : 0.3)
        }
        .allowsHitTesting(false)
    }
}

/// Every popup's look (toolbar panels, popovers, dialogs, What's New, Sync, AutoFill, tab
/// previews): the green glass, always dark, with a faint sheen across the top.
struct PopupGlassBackground: View {
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    var body: some View {
        ZStack {
            GreenGlass(blending: blending, alwaysDark: true)
            LinearGradient(colors: [.white.opacity(0.05), .clear], startPoint: .top, endPoint: .center)
        }
    }
}

extension View {
    /// A popover's content on popup glass, filling the popover.
    func popupGlass() -> some View {
        environment(\.colorScheme, .dark)
            .background(PopupGlassBackground().ignoresSafeArea())
    }

    /// A floating card on popup glass, with a fine light edge. In-window cards blend with the
    /// page behind them; a card that is its own window (a tab preview) with the desktop.
    func popupGlass<S: InsettableShape>(in shape: S, blending: NSVisualEffectView.BlendingMode = .withinWindow) -> some View {
        environment(\.colorScheme, .dark)
            .background(PopupGlassBackground(blending: blending).clipShape(shape))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.06)],
                                                       startPoint: .top, endPoint: .bottom), lineWidth: 1))
    }

    /// SwiftUI's popover with popup glass, the popover itself dark too (its arrow and edge).
    func glassPopover<C: View>(isPresented: Binding<Bool>, arrowEdge: Edge = .top, @ViewBuilder content: @escaping () -> C) -> some View {
        popover(isPresented: isPresented, arrowEdge: arrowEdge) { content().popupGlass().preferredColorScheme(.dark) }
    }

    func glassPopover<Item: Identifiable, C: View>(item: Binding<Item?>, arrowEdge: Edge = .top, @ViewBuilder content: @escaping (Item) -> C) -> some View {
        popover(item: item, arrowEdge: arrowEdge) { content($0).popupGlass().preferredColorScheme(.dark) }
    }
}
