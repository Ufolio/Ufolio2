import SwiftUI
import AppKit

// The playful side of Ufolio. Everything animated here respects Reduce Motion, and the
// animations can be switched off together in Settings › Appearance › Effects.

/// Whether the playful animations should run.
enum Effects {
    static var on: Bool { Prefs.bool(Prefs.funEffects) && !Prefs.bool(Prefs.reduceMotion) }
}

// MARK: - The Area 51 theme

/// One complete alien look: a radioactive-green accent, green-tinted glass, a green aurora on
/// the start page and a green saucer tile, each tuned for light and dark mode.
enum AlienTheme {
    static func isActive(_ theme: String) -> Bool { theme == "area51" || UFODay.isToday }
    static var isActive: Bool { isActive(Prefs.string(Prefs.theme)) }

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }

    /// Deep enough to read on white in light mode, glowing in dark mode.
    static let accent = dynamic(light: NSColor(srgbRed: 0.10, green: 0.56, blue: 0.24, alpha: 1),
                                dark: NSColor(srgbRed: 0.42, green: 0.93, blue: 0.47, alpha: 1))
    /// Laid over the frosted glass of the window, sidebar and tab column.
    static let glass = dynamic(light: NSColor(srgbRed: 0.30, green: 0.85, blue: 0.40, alpha: 0.07),
                               dark: NSColor(srgbRed: 0.25, green: 0.95, blue: 0.40, alpha: 0.06))
    /// The saucer tile (the logo on the start page and in Settings).
    static let tile: [Color] = [Color(red: 0.30, green: 0.78, blue: 0.40), Color(red: 0.08, green: 0.36, blue: 0.20),
                                Color(red: 0.02, green: 0.12, blue: 0.08)]

    /// A soft green-and-teal aurora for the start page.
    static var aurora: some View {
        ZStack {
            RadialGradient(colors: [Color(red: 0.30, green: 0.95, blue: 0.45).opacity(0.22), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 700)
            RadialGradient(colors: [Color(red: 0.10, green: 0.75, blue: 0.70).opacity(0.16), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 800)
        }
        .allowsHitTesting(false)
    }
}

/// 2 July: World UFO Day. Ufolio dresses up in its Area 51 colours.
enum UFODay {
    static var isToday: Bool {
        let c = Calendar.current.dateComponents([.month, .day], from: Date())
        return c.month == 7 && c.day == 2
    }
}

// MARK: - A small saucer

struct MiniSaucer: View {
    var size: CGFloat = 18
    var partyHat = false

    var body: some View {
        ZStack(alignment: .top) {
            SaucerArt(beam: 0).frame(width: size, height: size)
            if partyHat {
                PartyHat().fill(LinearGradient(colors: [Color(red: 1, green: 0.4, blue: 0.6), Color(red: 1, green: 0.8, blue: 0.3)],
                                               startPoint: .top, endPoint: .bottom))
                    .frame(width: size * 0.32, height: size * 0.42)
                    .offset(y: -size * 0.24)
            }
        }

    }
}

private struct PartyHat: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Today's date as yyyy-MM-dd in your own time zone. (The ISO 8601 formatter uses UTC, so "today"
/// used to change at 1 am in a UK summer, or in the evening in America.)
enum LocalDay {
    static var today: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// How many different days Stealth Mode has been used: only a count and the last day are kept,
/// never which days.
enum StealthDays {
    static var count: Int { UserDefaults.standard.integer(forKey: "stealthDayCount") }
    static func recordToday() {
        let today = LocalDay.today
        guard UserDefaults.standard.string(forKey: "stealthLastDay") != today else { return }
        UserDefaults.standard.set(today, forKey: "stealthLastDay")
        UserDefaults.standard.set(count + 1, forKey: "stealthDayCount")
    }
}

// MARK: - Features tried

/// Which features you've tried.
enum FeatureUsage: String, CaseIterable {
    case palette, split, reader, stealth, zapper, sidebar, orbits, find, sideTabs, hushlist, linkPreview, compact

    static func mark(_ feature: FeatureUsage) {
        let key = "used." + feature.rawValue
        if !UserDefaults.standard.bool(forKey: key) { UserDefaults.standard.set(true, forKey: key) }
    }
    var used: Bool {
        switch self {
        case .sideTabs: return Prefs.string(Prefs.tabLayout) == TabLayout.side.rawValue || UserDefaults.standard.bool(forKey: "used.sideTabs")
        case .hushlist: return ContentBlocker.shared.usesHaGeZi
        default: return UserDefaults.standard.bool(forKey: "used." + rawValue)
        }
    }
}

// MARK: - "take me to your leader"

/// The address bar easter egg: a saucer beams down a greeting for a moment.
struct LeaderEasterEgg: View {
    let onDone: () -> Void
    @State private var phase = 0   // 0 offstage left, 1 hovering, 2 gone right

    var body: some View {
        GeometryReader { geo in
            ZStack {
                VStack(spacing: 0) {
                    SaucerArt(beam: phase == 1 ? 1 : 0).frame(width: 110, height: 110)
                    if phase == 1 {
                        Text("Greetings, Earthling. Our leader is… you. 👽")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .padding(.horizontal, 18).padding(.vertical, 10)
                            .ufolioGlass(in: Capsule(), edge: 0)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .position(x: phase == 0 ? -120 : phase == 1 ? geo.size.width / 2 : geo.size.width + 160,
                          y: geo.size.height * 0.35)
            }
        }
        .allowsHitTesting(false)
        .task {
            // Shown still for a moment (no flying in and out: animated pictures cost the Mac work).
            phase = 1
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            onDone()
        }
    }
}
