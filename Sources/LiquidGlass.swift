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
    /// The window's colour, your choice (popups stay green).
    @AppStorage(Prefs.windowTint) private var tintName = WindowTint.natural.rawValue

    /// The window itself, rather than a popup or a bar.
    private var isWindow: Bool { blending == .behindWindow && !alwaysDark }
    private var tint: WindowTint { isWindow ? WindowTint(rawValue: tintName) ?? .natural : .green }

    var body: some View {
        let night = alwaysDark || scheme == .dark
        if isWindow, tint == .natural {
            // As a Mac's own windows: the system's title-bar glass with no colour of ours, or, solid,
            // the system's window colour.
            if frostedWindow {
                VisualEffect(material: .titlebar, blending: .behindWindow).allowsHitTesting(false)
            } else {
                Color(nsColor: .windowBackgroundColor).allowsHitTesting(false)
            }
        } else if isWindow, !frostedWindow {
            LinearGradient(colors: tint.solid(night: night), startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        } else {
            frosted(night: night)
        }
    }

    private func frosted(night: Bool) -> some View {
        ZStack {
            VisualEffect(material: night ? .hudWindow : .sidebar, blending: blending,
                         appearance: alwaysDark ? NSAppearance(named: .darkAqua) : nil, alwaysActive: alwaysDark)
            LinearGradient(colors: tint.frosted(night: night), startPoint: .top, endPoint: .bottom)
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


/// The colours the window can be, frosted or solid.
enum WindowTint: String, CaseIterable, Identifiable {
    case natural, green, blue, purple, graphite, rose
    var id: String { rawValue }
    var name: String { rawValue == "graphite" ? "Graphite" : rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    private typealias RGB = (Double, Double, Double)
    /// (dark top, dark bottom, light top, light bottom)
    private var palette: (RGB, RGB, RGB, RGB) {
        switch self {
        case .natural: return ((0.20, 0.20, 0.21), (0.16, 0.16, 0.17), (0.93, 0.93, 0.93), (0.90, 0.90, 0.90))   // (drawn by the system)
        case .green: return ((0.10, 0.32, 0.19), (0.05, 0.19, 0.12), (0.86, 0.96, 0.89), (0.79, 0.92, 0.83))
        case .blue: return ((0.10, 0.20, 0.38), (0.05, 0.11, 0.24), (0.86, 0.91, 0.98), (0.79, 0.86, 0.95))
        case .purple: return ((0.24, 0.13, 0.38), (0.14, 0.07, 0.24), (0.92, 0.88, 0.98), (0.86, 0.81, 0.95))
        case .graphite: return ((0.20, 0.21, 0.23), (0.11, 0.12, 0.13), (0.92, 0.92, 0.93), (0.85, 0.86, 0.87))
        case .rose: return ((0.36, 0.12, 0.20), (0.22, 0.06, 0.12), (0.98, 0.89, 0.91), (0.95, 0.82, 0.86))
        }
    }

    private static func color(_ c: RGB, _ scale: Double = 1) -> Color {
        Color(red: min(1, c.0 * scale), green: min(1, c.1 * scale), blue: min(1, c.2 * scale))
    }

    /// Laid over the frosted glass.
    func frosted(night: Bool) -> [Color] {
        let p = palette
        return night ? [Self.color(p.0), Self.color(p.1)] : [Self.color(p.2), Self.color(p.3)]
    }

    /// The solid window: deeper in dark mode, a touch lighter in light mode.
    func solid(night: Bool) -> [Color] {
        let p = palette
        return night ? [Self.color(p.0, 0.7), Self.color(p.1, 0.7)] : [Self.color(p.2, 1.02), Self.color(p.3, 1.03)]
    }

    /// The swatch in Settings.
    var swatch: Color { self == .natural ? Color(nsColor: .windowBackgroundColor) : Self.color(palette.0, 1.6) }
}
