import SwiftUI

/// Ufolio's own alien wallpapers for the start page: drawn, not photographs, so they're crisp on
/// any screen and cost almost nothing to ship. Original artwork in the spirit of classic alien
/// stories (H.G. Wells' 1898 tripods are long out of copyright; nothing copies a film's design).
enum AlienWallpaper: String, CaseIterable, Identifiable {
    case notAlone, tripods, mothership, synthwave, sighting
    var id: String { rawValue }

    var title: String {
        switch self {
        case .notAlone: return "We Are Not Alone"
        case .tripods: return "The Tripods"
        case .mothership: return "Mothership"
        case .synthwave: return "Area 51 Nights"
        case .sighting: return "The Sighting"
        }
    }

    static var current: AlienWallpaper { AlienWallpaper(rawValue: Prefs.string(Prefs.startAlien)) ?? .notAlone }

    @ViewBuilder var view: some View {
        switch self {
        case .notAlone: NotAloneArt()
        case .tripods: TripodsArt()
        case .mothership: MothershipArt()
        case .synthwave: SynthwaveArt()
        case .sighting: SightingArt()
        }
    }
}

/// Repeatable "random" numbers, so each wallpaper draws the same way every time.
private struct Seeded {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 11) / Double(1 << 53)
    }
}

/// A field of stars across the given size.
private func drawStars(_ context: GraphicsContext, _ size: CGSize, count: Int, seed: UInt64, maxY: Double = 1, opacity: Double = 1) {
    var r = Seeded(seed)
    for _ in 0..<count {
        let x = r.next() * size.width, y = r.next() * size.height * maxY
        let d = 0.6 + r.next() * 1.8
        context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: d, height: d)),
                     with: .color(.white.opacity((0.25 + r.next() * 0.75) * opacity)))
    }
}

// MARK: - We Are Not Alone

/// Flowing script over deep space, with a small saucer crossing the stars.
private struct NotAloneArt: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                LinearGradient(colors: [Color(red: 0.05, green: 0.03, blue: 0.16), Color(red: 0.01, green: 0.01, blue: 0.05)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(red: 0.45, green: 0.2, blue: 0.75).opacity(0.45), .clear],
                               center: UnitPoint(x: 0.25, y: 0.35), startRadius: 0, endRadius: w * 0.45)
                RadialGradient(colors: [Color(red: 0.1, green: 0.6, blue: 0.7).opacity(0.3), .clear],
                               center: UnitPoint(x: 0.8, y: 0.7), startRadius: 0, endRadius: w * 0.4)
                Canvas { context, size in drawStars(context, size, count: 260, seed: 7) }
                Text("We are not alone")
                    .font(.custom("SnellRoundhand-Black", size: max(36, w * 0.068)))
                    .foregroundStyle(LinearGradient(colors: [Color(red: 0.55, green: 0.95, blue: 0.6), Color(red: 0.4, green: 0.8, blue: 1.0),
                                                            Color(red: 0.75, green: 0.55, blue: 1.0), Color(red: 1.0, green: 0.6, blue: 0.8)],
                                                   startPoint: .leading, endPoint: .trailing))
                    .shadow(color: Color(red: 0.6, green: 0.5, blue: 1).opacity(0.6), radius: w * 0.02)
                    // Low on the page, below the start page's own cards.
                    .position(x: w / 2, y: geo.size.height * 0.86)
                WallpaperSaucer(glow: Color(red: 0.5, green: 1, blue: 0.7))
                    .frame(width: w * 0.06, height: w * 0.03)
                    .position(x: w * 0.78, y: geo.size.height * 0.22)
            }
        }
    }
}

/// A small flying saucer: dome, disc and a row of lights.
private struct WallpaperSaucer: View {
    var glow: Color
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                Ellipse().fill(glow.opacity(0.25)).blur(radius: w * 0.15).scaleEffect(1.6)
                Ellipse().fill(Color(white: 0.75).opacity(0.9)).frame(width: w * 0.42, height: h * 0.8).offset(y: -h * 0.22)
                Ellipse().fill(LinearGradient(colors: [Color(white: 0.85), Color(white: 0.35)], startPoint: .top, endPoint: .bottom))
                    .frame(width: w, height: h * 0.45)
                HStack(spacing: w * 0.08) {
                    ForEach(0..<5, id: \.self) { _ in Circle().fill(glow).frame(width: w * 0.06, height: w * 0.06) }
                }
                .offset(y: h * 0.06)
            }
        }
    }
}

// MARK: - The Tripods

/// A Martian fighting machine on three legs, heat-ray blazing, over Victorian rooftops at a red dusk.
private struct TripodsArt: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(red: 0.25, green: 0.03, blue: 0.05), Color(red: 0.78, green: 0.2, blue: 0.08), Color(red: 1.0, green: 0.62, blue: 0.25)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.85)))
            // A low red sun.
            context.fill(Path(ellipseIn: CGRect(x: w * 0.12, y: h * 0.48, width: w * 0.16, height: w * 0.16)),
                         with: .color(Color(red: 1, green: 0.85, blue: 0.55).opacity(0.85)))
            // Smoke drifting up.
            var r = Seeded(31)
            for i in 0..<18 {
                let x = w * (0.55 + r.next() * 0.35), y = h * (0.15 + Double(i) * 0.03)
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: w * 0.12, height: h * 0.07)),
                             with: .color(.black.opacity(0.08 + r.next() * 0.08)))
            }
            // The tripod: a hooded body on three long, jointed legs.
            let ink = GraphicsContext.Shading.color(Color(red: 0.08, green: 0.02, blue: 0.03))
            let body = CGPoint(x: w * 0.62, y: h * 0.3)
            context.fill(Path(ellipseIn: CGRect(x: body.x - w * 0.07, y: body.y - h * 0.06, width: w * 0.14, height: h * 0.1)), with: ink)
            context.fill(Path(CGRect(x: body.x - w * 0.05, y: body.y - h * 0.02, width: w * 0.1, height: h * 0.05)), with: ink)
            for (knee, foot) in [(CGPoint(x: w * 0.52, y: h * 0.5), CGPoint(x: w * 0.46, y: h * 0.86)),
                                 (CGPoint(x: w * 0.66, y: h * 0.55), CGPoint(x: w * 0.64, y: h * 0.88)),
                                 (CGPoint(x: w * 0.75, y: h * 0.48), CGPoint(x: w * 0.82, y: h * 0.86))] {
                var leg = Path()
                leg.move(to: body); leg.addLine(to: knee); leg.addLine(to: foot)
                context.stroke(leg, with: ink, style: StrokeStyle(lineWidth: w * 0.008, lineCap: .round, lineJoin: .round))
            }
            // Tentacles hanging below.
            for i in 0..<4 {
                var t = Path()
                let start = CGPoint(x: body.x - w * 0.03 + Double(i) * w * 0.02, y: body.y + h * 0.03)
                t.move(to: start)
                t.addQuadCurve(to: CGPoint(x: start.x + w * 0.015, y: start.y + h * 0.12), control: CGPoint(x: start.x - w * 0.03, y: start.y + h * 0.06))
                context.stroke(t, with: ink, lineWidth: w * 0.0025)
            }
            // The heat-ray.
            var ray = Path()
            ray.move(to: CGPoint(x: body.x - w * 0.06, y: body.y - h * 0.01))
            ray.addLine(to: CGPoint(x: w * 0.18, y: h * 0.8))
            context.stroke(ray, with: .color(Color(red: 1, green: 0.95, blue: 0.6).opacity(0.35)), lineWidth: w * 0.012)
            context.stroke(ray, with: .color(.white.opacity(0.9)), lineWidth: w * 0.003)
            // Victorian rooftops and chimneys.
            var roofs = Path()
            roofs.move(to: CGPoint(x: 0, y: h))
            var x = 0.0
            var rr = Seeded(5)
            while x < w {
                let width = w * (0.05 + rr.next() * 0.06), top = h * (0.74 + rr.next() * 0.08)
                roofs.addLine(to: CGPoint(x: x, y: top + h * 0.03))
                roofs.addLine(to: CGPoint(x: x + width / 2, y: top))
                if rr.next() > 0.4 {
                    roofs.addLine(to: CGPoint(x: x + width * 0.55, y: top))
                    roofs.addLine(to: CGPoint(x: x + width * 0.55, y: top - h * 0.04))
                    roofs.addLine(to: CGPoint(x: x + width * 0.65, y: top - h * 0.04))
                    roofs.addLine(to: CGPoint(x: x + width * 0.65, y: top + h * 0.005))
                }
                roofs.addLine(to: CGPoint(x: x + width, y: top + h * 0.03))
                x += width
            }
            roofs.addLine(to: CGPoint(x: w, y: h))
            roofs.closeSubpath()
            context.fill(roofs, with: .color(Color(red: 0.06, green: 0.02, blue: 0.03)))
        }
    }
}

// MARK: - Mothership

/// A vast ship filling the night sky over a city, lights along its rim and a beam to the ground.
private struct MothershipArt: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(red: 0.02, green: 0.03, blue: 0.08), Color(red: 0.08, green: 0.12, blue: 0.25), Color(red: 0.2, green: 0.25, blue: 0.4)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            drawStars(context, size, count: 120, seed: 11, maxY: 0.2, opacity: 0.6)
            // The ship: wider than the window, its underside lit.
            let ship = CGRect(x: -w * 0.1, y: h * 0.05, width: w * 1.2, height: h * 0.42)
            context.fill(Path(ellipseIn: ship), with: .linearGradient(
                Gradient(colors: [Color(red: 0.12, green: 0.13, blue: 0.17), Color(red: 0.03, green: 0.03, blue: 0.05)]),
                startPoint: CGPoint(x: 0, y: ship.minY), endPoint: CGPoint(x: 0, y: ship.maxY)))
            context.stroke(Path(ellipseIn: ship.insetBy(dx: w * 0.08, dy: h * 0.05)), with: .color(.white.opacity(0.06)), lineWidth: 2)
            context.stroke(Path(ellipseIn: ship.insetBy(dx: w * 0.2, dy: h * 0.1)), with: .color(.white.opacity(0.05)), lineWidth: 2)
            // Lights round the rim.
            for i in 0..<48 {
                let a = Double(i) / 48 * .pi
                let p = CGPoint(x: ship.midX + cos(a) * ship.width * 0.46, y: ship.midY + sin(a) * ship.height * 0.44)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)),
                             with: .color(i % 3 == 0 ? Color(red: 1, green: 0.55, blue: 0.3) : Color(red: 0.6, green: 0.85, blue: 1)))
            }
            // The glowing core and its beam.
            let core = CGRect(x: w * 0.44, y: ship.midY + h * 0.06, width: w * 0.12, height: h * 0.06)
            context.fill(Path(ellipseIn: core), with: .color(Color(red: 0.7, green: 0.95, blue: 1)))
            var beam = Path()
            beam.move(to: CGPoint(x: core.minX + core.width * 0.2, y: core.midY))
            beam.addLine(to: CGPoint(x: core.maxX - core.width * 0.2, y: core.midY))
            beam.addLine(to: CGPoint(x: w * 0.62, y: h))
            beam.addLine(to: CGPoint(x: w * 0.38, y: h))
            beam.closeSubpath()
            context.fill(beam, with: .linearGradient(Gradient(colors: [Color(red: 0.7, green: 0.95, blue: 1).opacity(0.55), .clear]),
                                                     startPoint: CGPoint(x: 0, y: core.midY), endPoint: CGPoint(x: 0, y: h)))
            // The city, windows lit.
            var r = Seeded(19)
            var x = 0.0
            while x < w {
                let bw = w * (0.03 + r.next() * 0.05), bh = h * (0.12 + r.next() * 0.25)
                let rect = CGRect(x: x, y: h - bh, width: bw, height: bh)
                context.fill(Path(rect), with: .color(Color(red: 0.03, green: 0.04, blue: 0.08)))
                var wy = rect.minY + 6
                while wy < h - 6 {
                    var wx = rect.minX + 4
                    while wx < rect.maxX - 5 {
                        if r.next() > 0.55 {
                            context.fill(Path(CGRect(x: wx, y: wy, width: 3, height: 4)), with: .color(Color(red: 1, green: 0.85, blue: 0.5).opacity(0.7)))
                        }
                        wx += 7
                    }
                    wy += 9
                }
                x += bw + 2
            }
        }
    }
}

// MARK: - Area 51 Nights

/// 90s neon: a striped sunset, a glowing grid to the horizon, desert peaks, a neon saucer and a road sign.
private struct SynthwaveArt: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Canvas { context, size in
                    let horizon = h * 0.62
                    context.fill(Path(CGRect(x: 0, y: 0, width: w, height: horizon)), with: .linearGradient(
                        Gradient(colors: [Color(red: 0.08, green: 0.02, blue: 0.2), Color(red: 0.55, green: 0.08, blue: 0.5), Color(red: 1, green: 0.45, blue: 0.35)]),
                        startPoint: .zero, endPoint: CGPoint(x: 0, y: horizon)))
                    drawStars(context, size, count: 90, seed: 23, maxY: 0.35, opacity: 0.7)
                    // The striped sun.
                    let sun = CGRect(x: w * 0.38, y: horizon - w * 0.2, width: w * 0.24, height: w * 0.24)
                    var sunContext = context
                    sunContext.clip(to: Path(CGRect(x: 0, y: 0, width: w, height: horizon)))
                    sunContext.fill(Path(ellipseIn: sun), with: .linearGradient(Gradient(colors: [Color(red: 1, green: 0.9, blue: 0.4), Color(red: 1, green: 0.3, blue: 0.55)]),
                                                                                  startPoint: CGPoint(x: 0, y: sun.minY), endPoint: CGPoint(x: 0, y: sun.maxY)))
                    for i in 0..<6 {
                        let y = sun.midY + Double(i) * sun.height * 0.08
                        sunContext.fill(Path(CGRect(x: sun.minX, y: y, width: sun.width, height: sun.height * 0.025 * Double(i + 1) * 0.6)),
                                        with: .color(Color(red: 0.55, green: 0.08, blue: 0.5)))
                    }
                    // Desert peaks.
                    var peaks = Path()
                    peaks.move(to: CGPoint(x: 0, y: horizon))
                    for (px, py) in [(0.08, 0.9), (0.18, 0.84), (0.28, 0.93), (0.7, 0.9), (0.8, 0.82), (0.92, 0.91), (1.0, 0.88)] {
                        peaks.addLine(to: CGPoint(x: w * px, y: horizon * py))
                    }
                    peaks.addLine(to: CGPoint(x: w, y: horizon)); peaks.closeSubpath()
                    context.fill(peaks, with: .color(Color(red: 0.12, green: 0.02, blue: 0.2)))
                    // The ground and its neon grid.
                    context.fill(Path(CGRect(x: 0, y: horizon, width: w, height: h - horizon)), with: .color(Color(red: 0.04, green: 0.0, blue: 0.1)))
                    let neon = GraphicsContext.Shading.color(Color(red: 1, green: 0.25, blue: 0.85).opacity(0.85))
                    for i in -14...14 {
                        var line = Path()
                        line.move(to: CGPoint(x: w / 2 + Double(i) * w * 0.012, y: horizon))
                        line.addLine(to: CGPoint(x: w / 2 + Double(i) * w * 0.16, y: h))
                        context.stroke(line, with: neon, lineWidth: 1.2)
                    }
                    for i in 1...14 {
                        let t = pow(Double(i) / 14, 2.2)
                        let y = horizon + (h - horizon) * t
                        context.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: w, y: y)) }, with: neon, lineWidth: 1.2)
                    }
                }
                WallpaperSaucer(glow: Color(red: 0.3, green: 1, blue: 0.95))
                    .frame(width: w * 0.12, height: w * 0.055)
                    .shadow(color: Color(red: 0.3, green: 1, blue: 0.95).opacity(0.8), radius: 14)
                    .position(x: w * 0.74, y: h * 0.2)
                // The road sign.
                VStack(spacing: 2) {
                    Text("AREA 51").font(.system(size: max(10, w * 0.016), weight: .heavy, design: .rounded))
                    Text("NEXT EXIT ↗").font(.system(size: max(7, w * 0.009), weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, w * 0.012).padding(.vertical, w * 0.006)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color(red: 0.05, green: 0.45, blue: 0.25)))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.white, lineWidth: 1.5).padding(2))
                .position(x: w * 0.14, y: h * 0.7)
            }
        }
    }
}

// MARK: - The Sighting

/// A grainy night-vision camera view of a tic-tac shaped object, with a targeting display.
private struct SightingArt: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                        Gradient(colors: [Color(red: 0.12, green: 0.28, blue: 0.14), Color(red: 0.02, green: 0.07, blue: 0.03)]),
                        center: CGPoint(x: w / 2, y: h / 2), startRadius: 0, endRadius: w * 0.7))
                    // Grain.
                    var r = Seeded(41)
                    for _ in 0..<2500 {
                        context.fill(Path(CGRect(x: r.next() * w, y: r.next() * h, width: 1.5, height: 1.5)),
                                     with: .color(Color(red: 0.6, green: 1, blue: 0.6).opacity(r.next() * 0.12)))
                    }
                    // Scan lines.
                    var y = 0.0
                    while y < h { context.fill(Path(CGRect(x: 0, y: y, width: w, height: 1)), with: .color(.black.opacity(0.18))); y += 3 }
                    // The object: white-hot, tic-tac shaped, with a soft halo.
                    let obj = CGRect(x: w * 0.47, y: h * 0.46, width: w * 0.07, height: w * 0.026)
                    context.fill(Path(roundedRect: obj.insetBy(dx: -w * 0.012, dy: -w * 0.012), cornerRadius: w * 0.025),
                                 with: .color(Color(red: 0.8, green: 1, blue: 0.8).opacity(0.18)))
                    context.fill(Path(roundedRect: obj, cornerRadius: obj.height / 2), with: .color(Color(red: 0.95, green: 1, blue: 0.95)))
                }
                // The targeting display.
                let hud = Color(red: 0.75, green: 1, blue: 0.75)
                let mono = Font.system(size: max(9, w * 0.011), weight: .semibold, design: .monospaced)
                RoundedRectangle(cornerRadius: 2).strokeBorder(hud.opacity(0.8), lineWidth: 1.5)
                    .frame(width: w * 0.12, height: w * 0.07)
                Path { p in
                    p.move(to: CGPoint(x: w / 2 - w * 0.2, y: h / 2)); p.addLine(to: CGPoint(x: w / 2 - w * 0.08, y: h / 2))
                    p.move(to: CGPoint(x: w / 2 + w * 0.08, y: h / 2)); p.addLine(to: CGPoint(x: w / 2 + w * 0.2, y: h / 2))
                    p.move(to: CGPoint(x: w / 2, y: h / 2 - w * 0.12)); p.addLine(to: CGPoint(x: w / 2, y: h / 2 - w * 0.05))
                    p.move(to: CGPoint(x: w / 2, y: h / 2 + w * 0.05)); p.addLine(to: CGPoint(x: w / 2, y: h / 2 + w * 0.12))
                }
                .stroke(hud.opacity(0.7), lineWidth: 1.2)
                VStack {
                    HStack {
                        Text("NAR  WHT HOT  2.0X").font(mono)
                        Spacer()
                        Text("TRACK  AUTO").font(mono)
                    }
                    Spacer()
                    HStack(alignment: .bottom) {
                        Text("RNG  --.-  NM\nALT  25,000 FT").font(mono)
                        Spacer()
                        Text("UNKNOWN OBJECT").font(mono)
                    }
                }
                .foregroundStyle(hud.opacity(0.85))
                .padding(w * 0.04)
            }
        }
    }
}

/// A small preview of a wallpaper for Settings.
struct AlienWallpaperThumb: View {
    let wallpaper: AlienWallpaper
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 5) {
                wallpaper.view
                    .frame(width: 1280, height: 800)
                    .scaleEffect(0.1, anchor: .topLeading)
                    .frame(width: 128, height: 80, alignment: .topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 2.5 : 1))
                Text(wallpaper.title).font(.system(size: 11, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(wallpaper.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
