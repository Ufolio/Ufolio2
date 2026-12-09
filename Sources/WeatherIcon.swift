import SwiftUI

/// The weather right now, animated as on iOS: the sun's rays turn and its glow breathes, clouds
/// drift, rain and snow fall from the cloud, lightning flickers, mist slides by, stars twinkle.
/// Held still with Reduce Motion. Drawn at 30 frames a second, only while it's on screen.
struct WeatherIcon: View {
    let code: Int
    let isDay: Bool
    var size: CGFloat = 44
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false

    enum Kind { case clear, partly, cloudy, fog, drizzle, rain, snow, storm }

    /// WMO weather codes, as Open-Meteo gives them.
    static func kind(_ code: Int) -> Kind {
        switch code {
        case 0: .clear
        case 1, 2: .partly
        case 45, 48: .fog
        case 51, 53, 55, 56, 57: .drizzle
        case 61...67, 80...82: .rain
        case 71...77, 85, 86: .snow
        case 95...99: .storm
        default: .cloudy
        }
    }

    /// Still in the widget gallery's previews (one moving sky is plenty), and while the window is
    /// behind another app, rather than drawing on unseen.
    @Environment(\.widgetPreview) private var preview
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || preview || activeState == .inactive)) { context in
            scene(reduceMotion ? 0 : context.date.timeIntervalSince(SceneClock.start))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func scene(_ t: Double) -> some View {
        let s = size
        switch Self.kind(code) {
        case .clear:
            if isDay { sun(t, diameter: s) } else { moon(t, diameter: s, stars: true) }
        case .partly:
            ZStack {
                Group {
                    if isDay { sun(t, diameter: s * 0.7) } else { moon(t, diameter: s * 0.62, stars: false) }
                }
                .offset(x: -s * 0.15, y: -s * 0.15)
                cloud(width: s * 0.78)
                    .offset(x: s * 0.1 + s * 0.025 * sin(t * 0.7), y: s * 0.13)
            }
        case .cloudy:
            ZStack {
                cloud(width: s * 0.62, dim: true)
                    .offset(x: -s * 0.14 + s * 0.03 * sin(t * 0.55), y: -s * 0.1)
                cloud(width: s * 0.82)
                    .offset(x: s * 0.06 - s * 0.025 * sin(t * 0.55 + 1), y: s * 0.08)
            }
        case .fog:
            ZStack {
                cloud(width: s * 0.8, dim: true).offset(y: -s * 0.12)
                ForEach(0..<3, id: \.self) { i in
                    Capsule()
                        .fill(.white.opacity(0.75 - Double(i) * 0.15))
                        .frame(width: s * (0.7 - CGFloat(i) * 0.1), height: s * 0.055)
                        .offset(x: s * 0.07 * sin(t * 0.8 + Double(i) * 1.7), y: s * (0.2 + CGFloat(i) * 0.1))
                }
            }
        case .drizzle:
            falling(t, drops: 4, length: 0.08, speed: 0.9, storm: false)
        case .rain:
            falling(t, drops: 6, length: 0.14, speed: 1.3, storm: false)
        case .snow:
            ZStack {
                ForEach(0..<6, id: \.self) { i in
                    let p = phase(t, speed: 0.38, index: i, of: 6)
                    Circle()
                        .fill(.white)
                        .frame(width: s * 0.065, height: s * 0.065)
                        .offset(x: s * (-0.24 + CGFloat(i) * 0.095) + s * 0.03 * sin(t * 1.6 + Double(i)),
                                y: s * (0.08 + CGFloat(p) * 0.4))
                        .opacity(sin(p * .pi))
                }
                cloud(width: s * 0.86).offset(y: -s * 0.12)
            }
        case .storm:
            ZStack {
                falling(t, drops: 4, length: 0.12, speed: 1.4, storm: true)
                Image(systemName: "bolt.fill")
                    .resizable().scaledToFit()
                    .frame(height: s * 0.36)
                    .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.92, blue: 0.45), Color(red: 1, green: 0.72, blue: 0.1)],
                                                    startPoint: .top, endPoint: .bottom))
                    .offset(x: s * 0.02, y: s * 0.26)
                    .opacity(flash(t))
            }
        }
    }

    // MARK: Parts

    private func sun(_ t: Double, diameter d: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color(red: 1, green: 0.85, blue: 0.3).opacity(0.5), .clear],
                                     center: .center, startRadius: d * 0.2, endRadius: d * 0.5))
                .scaleEffect(1 + 0.07 * sin(t * 1.5))
            ForEach(0..<8, id: \.self) { i in
                Capsule()
                    .fill(Color(red: 1, green: 0.83, blue: 0.25))
                    .frame(width: d * 0.075, height: d * 0.15)
                    .offset(y: -d * 0.38)
                    .rotationEffect(.degrees(Double(i) * 45 + t * 12))
            }
            Circle()
                .fill(LinearGradient(colors: [Color(red: 1, green: 0.9, blue: 0.4), Color(red: 1, green: 0.64, blue: 0.12)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: d * 0.5, height: d * 0.5)
        }
        .frame(width: d, height: d)
    }

    private func moon(_ t: Double, diameter d: CGFloat, stars: Bool) -> some View {
        ZStack {
            Image(systemName: "moon.fill")
                .resizable().scaledToFit()
                .frame(width: d * 0.62)
                .foregroundStyle(LinearGradient(colors: [Color(red: 1, green: 0.97, blue: 0.85), Color(red: 0.9, green: 0.86, blue: 0.7)],
                                                startPoint: .top, endPoint: .bottom))
                .rotationEffect(.degrees(-12 + 3 * sin(t * 0.6)))
            if stars {
                ForEach(0..<3, id: \.self) { i in
                    let spot: [CGPoint] = [CGPoint(x: 0.32, y: -0.3), CGPoint(x: 0.38, y: 0.05), CGPoint(x: 0.18, y: -0.4)]
                    Image(systemName: "sparkle")
                        .font(.system(size: d * (i == 1 ? 0.12 : 0.15)))
                        .foregroundStyle(.white)
                        .offset(x: d * spot[i].x, y: d * spot[i].y)
                        .opacity(0.35 + 0.65 * (0.5 + 0.5 * sin(t * 1.8 + Double(i) * 2.1)))
                        .scaleEffect(0.85 + 0.15 * sin(t * 1.8 + Double(i) * 2.1))
                }
            }
        }
        .frame(width: d, height: d)
    }

    private func cloud(width w: CGFloat, dim: Bool = false, storm: Bool = false) -> some View {
        let colors: [Color] = storm
            ? [Color(red: 0.66, green: 0.69, blue: 0.76), Color(red: 0.44, green: 0.47, blue: 0.55)]
            : dim ? [Color(red: 0.82, green: 0.85, blue: 0.9), Color(red: 0.66, green: 0.7, blue: 0.77)]
                  : [.white, Color(red: 0.86, green: 0.89, blue: 0.94)]
        return Image(systemName: "cloud.fill")
            .resizable().scaledToFit()
            .frame(width: w)
            .foregroundStyle(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
    }

    /// Rain from a cloud: each drop falls, fading in under the cloud and out below it.
    private func falling(_ t: Double, drops: Int, length: CGFloat, speed: Double, storm: Bool) -> some View {
        let s = size
        return ZStack {
            ForEach(0..<drops, id: \.self) { i in
                let p = phase(t, speed: speed, index: i, of: drops)
                Capsule()
                    .fill(LinearGradient(colors: [Color(red: 0.55, green: 0.8, blue: 1).opacity(0.3), Color(red: 0.5, green: 0.78, blue: 1)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: s * 0.045, height: s * length)
                    .rotationEffect(.degrees(14))
                    .offset(x: s * (-0.22 + 0.44 * CGFloat(i) / CGFloat(max(1, drops - 1))) - s * 0.06 * CGFloat(p),
                            y: s * (0.1 + 0.36 * CGFloat(p)))
                    .opacity(sin(p * .pi))
            }
            cloud(width: s * 0.86, storm: storm).offset(y: -s * 0.12)
        }
    }

    /// 0 to 1, again and again, each drop or flake a little after the one before.
    private func phase(_ t: Double, speed: Double, index: Int, of count: Int) -> Double {
        let staggered = t * speed + Double((index * 3) % count) / Double(count)
        return staggered - floor(staggered)
    }

    /// Two quick flashes every few seconds.
    private func flash(_ t: Double) -> Double {
        let c = t.truncatingRemainder(dividingBy: 3.2)
        if c < 0.09 || (c > 0.18 && c < 0.27) { return 1 }
        return 0.12
    }
}

/// The clock the hand-drawn scenes run on: seconds since Ufolio opened. It never wraps round, so
/// nothing jumps (wrapping a bigger clock made every flake and cloud leap once an hour), and it
/// stays small enough to be exact.
enum SceneClock {
    static let start = Date()
}
