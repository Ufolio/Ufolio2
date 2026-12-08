import SwiftUI

/// Holiday notices: as a holiday comes up, a card in the page's corner with a little animated
/// scene. At Christmas, snow falls over a hillside where Ufolio's aliens build a snowman and
/// throw snowballs under a hovering UFO, and settles on Ufolio's icon.
///
/// Once a day at most (across all windows), only while notices are on, gone by itself after
/// 14 seconds (the pointer resting on it keeps it up). The scene is drawn afresh from the clock
/// on each frame, at 30 frames a second and only while the card is up: nothing builds up, so it
/// can't leak, and it stops entirely once the card goes.
enum Holiday: String {
    case christmas

    /// The holiday coming up today, if any, and its words.
    static func current(on date: Date = Date()) -> (Holiday, title: String, detail: String)? {
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month, .day], from: date)
        guard c.month == 12, let day = c.day, (1...26).contains(day),
              let christmas = cal.date(from: DateComponents(year: c.year, month: 12, day: 25)) else { return nil }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: christmas).day ?? 0
        switch days {
        case 2...:
            return (.christmas, Live.text("holiday.christmas.soonTitle", "Christmas Is Coming"),
                    Live.text("holiday.christmas.soon", "\(days) days to go. The aliens have started on the snowman.", ["days": "\(days)"]))
        case 1:
            return (.christmas, Live.text("holiday.christmas.eveTitle", "Christmas Eve"),
                    Live.text("holiday.christmas.eve", "One more sleep. Everyone at Ufolio wishes you a cosy Christmas."))
        case 0:
            return (.christmas, Live.text("holiday.christmas.dayTitle", "Merry Christmas"),
                    Live.text("holiday.christmas.day", "From all the aliens at Ufolio. Enjoy the day."))
        default:
            return (.christmas, Live.text("holiday.christmas.boxingTitle", "Happy Boxing Day"),
                    Live.text("holiday.christmas.boxing", "The snowman survived Christmas. Have a lovely day."))
        }
    }

    /// Testing only (UFOLIO_HOLIDAY_TEST=1): shown whatever the date and however recently.
    static let testing = ProcessInfo.processInfo.environment["UFOLIO_HOLIDAY_TEST"] != nil

    private static let shownKey = "holidayNoticeShownDay"
    /// True once a day, for the first window to ask.
    @MainActor static func claimToday() -> Bool {
        if testing { return true }
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let today = "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
        guard UserDefaults.standard.string(forKey: shownKey) != today else { return false }
        UserDefaults.standard.set(today, forKey: shownKey)
        return true
    }
}

/// Where the holiday card appears: above the other notices in the page's corner.
struct HolidayNoticeHost: View {
    @State private var shown: (Holiday, title: String, detail: String)?
    @State private var hovering = false
    @State private var asked = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let shown {
                HolidayCard(holiday: shown.0, title: shown.title, detail: shown.detail)
                    .transition(.scale(scale: 0.6, anchor: .bottomTrailing).combined(with: .opacity))
                    .onHover { hovering = $0 }
                    .onTapGesture { close() }
                    .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.width > 30 { close() } })
                    .task { await hideByItself() }
            }
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.82), value: shown?.title)
        .task {
            guard !asked else { return }
            asked = true
            // A moment after the window opens, once the page has settled.
            try? await Task.sleep(for: .seconds(2.5))
            guard (Prefs.bool(Prefs.showNotices) && Prefs.bool(Prefs.festivities)) || Holiday.testing,
                  let today = Holiday.testing ? Holiday.current(on: Self.testDate) : Holiday.current(),
                  Holiday.claimToday() else { return }
            shown = today
        }
    }

    private static var testDate: Date {
        let year = Calendar.current.component(.year, from: Date())
        return Calendar.current.date(from: DateComponents(year: year, month: 12, day: 8)) ?? Date()
    }

    private func close() {
        withAnimation(.easeOut(duration: 0.3)) { shown = nil }
    }

    private func hideByItself() async {
        try? await Task.sleep(for: .seconds(14))
        while !Task.isCancelled, hovering { try? await Task.sleep(for: .seconds(2)) }
        guard !Task.isCancelled else { return }
        close()
    }
}

/// The card: the scene, then Ufolio's icon (with snow settled on top) and the words.
private struct HolidayCard: View {
    let holiday: Holiday
    let title: String
    let detail: String
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let t = reduceMotion ? 2.0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)
            VStack(alignment: .leading, spacing: 10) {
                Canvas(rendersAsynchronously: false) { gc, size in ChristmasScene.draw(in: &gc, size: size, t: t) }
                    .frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                HStack(alignment: .top, spacing: 10) {
                    icon
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 13, weight: .semibold))
                        Text(detail)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary.opacity(0.78))
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Text("now").font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
            }
            .padding(7)
            // A few flakes drift down over the whole card, the icon and words too.
            .overlay {
                Canvas(rendersAsynchronously: false) { gc, size in
                    ChristmasScene.snow(in: &gc, size: size, t: t, count: 16, seed: 91, near: false)
                }
                .allowsHitTesting(false)
            }
        }
        .frame(width: 330)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(HolidayGlass())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(detail)")
        .accessibilityAddTraits(.isStaticText)
    }

    /// Ufolio's icon with a soft cap of snow along its top.
    private var icon: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable().interpolation(.high)
            .frame(width: 34, height: 34)
            .overlay(alignment: .top) {
                SnowCap()
                    .fill(LinearGradient(colors: [.white, Color(red: 0.88, green: 0.92, blue: 0.98)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 30, height: 9)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                    .offset(y: -1)
            }
            .accessibilityHidden(true)
    }
}

private struct HolidayGlass: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .ufolioGlass(in: shape)
                .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
        }
    }
}

/// A lumpy little drift of snow, flat underneath.
struct SnowCap: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY * 0.75))
        p.addQuadCurve(to: CGPoint(x: r.width * 0.3, y: r.minY + 1), control: CGPoint(x: r.width * 0.08, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.width * 0.62, y: r.minY + 2), control: CGPoint(x: r.width * 0.46, y: r.minY - 2))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY * 0.7), control: CGPoint(x: r.width * 0.95, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// The Christmas scene, drawn from the time alone: a starry night, snowy hills and pines, a
/// UFO hovering with its festive lights, one alien patting a snowman into shape, and two more
/// in a snowball fight, all under falling snow.
enum ChristmasScene {
    private static let ink = Color(red: 0.07, green: 0.09, blue: 0.2)
    private static let alienGreen = Color(red: 0.5, green: 0.86, blue: 0.46)
    private static let alienShade = Color(red: 0.33, green: 0.68, blue: 0.33)
    private static let festiveRed = Color(red: 0.86, green: 0.2, blue: 0.22)

    static func draw(in gc: inout GraphicsContext, size: CGSize, t: Double) {
        let w = size.width, h = size.height
        let ground = h * 0.78

        // Sky.
        gc.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
            Gradient(colors: [Color(red: 0.05, green: 0.07, blue: 0.19), Color(red: 0.14, green: 0.19, blue: 0.38)]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
        // Stars, twinkling gently.
        for i in 0..<20 {
            let x = rand(i, 1) * w, y = rand(i, 2) * h * 0.5
            let a = 0.35 + 0.5 * (0.5 + 0.5 * sin(t * (1.2 + rand(i, 3)) + Double(i)))
            let r = 0.6 + rand(i, 4) * 0.8
            gc.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(a)))
        }

        ufo(in: &gc, at: CGPoint(x: w * 0.8, y: h * 0.2 + 3 * sin(t * 1.3)), t: t)

        // Far hill, pines, near hill.
        var far = Path()
        far.move(to: CGPoint(x: 0, y: h * 0.62))
        far.addCurve(to: CGPoint(x: w, y: h * 0.58), control1: CGPoint(x: w * 0.3, y: h * 0.48), control2: CGPoint(x: w * 0.65, y: h * 0.7))
        far.addLine(to: CGPoint(x: w, y: h)); far.addLine(to: CGPoint(x: 0, y: h)); far.closeSubpath()
        gc.fill(far, with: .color(Color(red: 0.74, green: 0.81, blue: 0.93)))
        pine(in: &gc, x: w * 0.08, base: h * 0.6, height: 34)
        pine(in: &gc, x: w * 0.15, base: h * 0.58, height: 26)
        pine(in: &gc, x: w * 0.93, base: h * 0.6, height: 30)

        var near = Path()
        near.move(to: CGPoint(x: 0, y: ground + 2))
        near.addCurve(to: CGPoint(x: w, y: ground - 4), control1: CGPoint(x: w * 0.35, y: ground - 10), control2: CGPoint(x: w * 0.7, y: ground + 6))
        near.addLine(to: CGPoint(x: w, y: h)); near.addLine(to: CGPoint(x: 0, y: h)); near.closeSubpath()
        gc.fill(near, with: .linearGradient(Gradient(colors: [.white, Color(red: 0.86, green: 0.9, blue: 0.97)]),
                                            startPoint: CGPoint(x: 0, y: ground - 10), endPoint: CGPoint(x: 0, y: h)))

        // The snowman, and the alien patting it into shape.
        let snowmanX = w * 0.27
        snowman(in: &gc, x: snowmanX, ground: ground - 2)
        let pat = max(0, sin(t * 4.2))
        alien(in: &gc, x: snowmanX + 30, ground: ground - 3, hat: true, facing: -1, arm: -0.6 - 0.7 * pat, hop: 0)

        // The snowball fight: one throws, the snowball arcs across, the other hops as it lands.
        let cycle = 3.4
        let c = t.truncatingRemainder(dividingBy: cycle)
        let thrower = CGPoint(x: w * 0.5, y: ground - 3)
        let target = CGPoint(x: w * 0.76, y: ground - 1)
        let windup = c < 0.35 ? c / 0.35 : 0
        alien(in: &gc, x: thrower.x, ground: thrower.y, hat: false, facing: 1,
              arm: c < 0.35 ? -1.2 * windup : (c < 0.6 ? 0.9 : 0.1), hop: 0)
        let flight = (c - 0.4) / 0.85
        let landed = c - 1.25
        let hop = landed > 0 && landed < 0.45 ? sin(landed / 0.45 * .pi) * 6 : 0
        alien(in: &gc, x: target.x, ground: target.y, hat: false, facing: -1, arm: hop > 0 ? 1.1 : 0.2, hop: hop, scarf: true)
        if flight > 0 && flight < 1 {
            let from = CGPoint(x: thrower.x + 9, y: thrower.y - 24)
            let to = CGPoint(x: target.x - 2, y: target.y - 20)
            let x = from.x + (to.x - from.x) * flight
            let y = from.y + (to.y - from.y) * flight - sin(flight * .pi) * 26
            gc.fill(Path(ellipseIn: CGRect(x: x - 3.2, y: y - 3.2, width: 6.4, height: 6.4)), with: .color(.white))
        }
        if landed > 0 && landed < 0.6 {
            // A puff of snow where it hit.
            let p = landed / 0.6
            for i in 0..<7 {
                let angle = Double(i) / 7 * 2 * .pi
                let d = 3 + 11 * p
                let r = 2.2 * (1 - p) + 0.4
                let center = CGPoint(x: target.x - 2 + cos(angle) * d, y: target.y - 20 + sin(angle) * d * 0.7)
                gc.fill(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(1 - p)))
            }
        }

        snow(in: &gc, size: size, t: t, count: 46, seed: 7, near: true)
    }

    /// Falling snow: each flake's place comes from its number and the time, so there's nothing
    /// to keep or tidy away.
    static func snow(in gc: inout GraphicsContext, size: CGSize, t: Double, count: Int, seed: Int, near: Bool) {
        for i in 0..<count {
            let k = i + seed * 1000
            let speed = near ? 9 + rand(k, 5) * 16 : 7 + rand(k, 5) * 9
            let r = near ? 0.7 + rand(k, 6) * 1.4 : 0.8 + rand(k, 6) * 1.1
            let span = Double(size.height) + 10
            let y = (t * speed + rand(k, 7) * span).truncatingRemainder(dividingBy: span) - 5
            let x = rand(k, 8) * Double(size.width) + sin(t * (0.6 + rand(k, 9) * 0.6) + Double(i)) * 6
            gc.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                    with: .color(.white.opacity(near ? 0.55 + 0.4 * rand(k, 10) : 0.7)))
        }
    }

    private static func ufo(in gc: inout GraphicsContext, at p: CGPoint, t: Double) {
        // A soft glow beneath it.
        gc.fill(Path(ellipseIn: CGRect(x: p.x - 30, y: p.y - 4, width: 60, height: 26)),
                with: .radialGradient(Gradient(colors: [Color(red: 0.6, green: 0.95, blue: 0.75).opacity(0.22), .clear]),
                                      center: CGPoint(x: p.x, y: p.y + 8), startRadius: 0, endRadius: 30))
        // Dome, with a little alien inside.
        gc.fill(Path(ellipseIn: CGRect(x: p.x - 10, y: p.y - 12, width: 20, height: 16)),
                with: .color(Color(red: 0.6, green: 0.88, blue: 1).opacity(0.45)))
        gc.fill(Path(ellipseIn: CGRect(x: p.x - 4.5, y: p.y - 8, width: 9, height: 8)), with: .color(alienGreen))
        // Saucer.
        gc.fill(Path(ellipseIn: CGRect(x: p.x - 23, y: p.y - 3, width: 46, height: 12)),
                with: .linearGradient(Gradient(colors: [Color(red: 0.88, green: 0.9, blue: 0.95), Color(red: 0.55, green: 0.58, blue: 0.66)]),
                                      startPoint: CGPoint(x: p.x, y: p.y - 3), endPoint: CGPoint(x: p.x, y: p.y + 9)))
        // Festive lights, taking turns.
        let colors = [festiveRed, Color(red: 0.35, green: 0.85, blue: 0.45), Color(red: 1, green: 0.82, blue: 0.35)]
        for i in 0..<5 {
            let x = p.x - 16 + CGFloat(i) * 8
            let on = Int(t * 2.5 + Double(i)) % 3
            gc.fill(Path(ellipseIn: CGRect(x: x - 1.6, y: p.y + 2.2, width: 3.2, height: 3.2)),
                    with: .color(colors[on].opacity(0.95)))
        }
    }

    private static func pine(in gc: inout GraphicsContext, x: CGFloat, base: CGFloat, height: CGFloat) {
        let green = Color(red: 0.11, green: 0.3, blue: 0.27)
        for tier in 0..<3 {
            let top = base - height + CGFloat(tier) * height * 0.24
            let half = height * (0.2 + CGFloat(tier) * 0.09)
            let bottom = top + height * 0.42
            var p = Path()
            p.move(to: CGPoint(x: x, y: top))
            p.addLine(to: CGPoint(x: x + half, y: bottom))
            p.addLine(to: CGPoint(x: x - half, y: bottom))
            p.closeSubpath()
            gc.fill(p, with: .color(green))
            // Snow along the tier's top.
            var cap = Path()
            cap.move(to: CGPoint(x: x, y: top))
            cap.addLine(to: CGPoint(x: x + half * 0.45, y: top + height * 0.19))
            cap.addQuadCurve(to: CGPoint(x: x - half * 0.45, y: top + height * 0.19), control: CGPoint(x: x, y: top + height * 0.12))
            cap.closeSubpath()
            gc.fill(cap, with: .color(.white.opacity(0.92)))
        }
    }

    private static func snowman(in gc: inout GraphicsContext, x: CGFloat, ground: CGFloat) {
        let snowShade = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [.white, Color(red: 0.84, green: 0.88, blue: 0.95)]),
            startPoint: CGPoint(x: x - 10, y: ground - 60), endPoint: CGPoint(x: x + 12, y: ground))
        gc.fill(Path(ellipseIn: CGRect(x: x - 15, y: ground - 27, width: 30, height: 27)), with: snowShade)
        gc.fill(Path(ellipseIn: CGRect(x: x - 11, y: ground - 45, width: 22, height: 21)), with: snowShade)
        gc.fill(Path(ellipseIn: CGRect(x: x - 8, y: ground - 59, width: 16, height: 16)), with: snowShade)
        // Scarf.
        gc.fill(Path(roundedRect: CGRect(x: x - 9, y: ground - 46, width: 18, height: 4), cornerRadius: 2), with: .color(festiveRed))
        gc.fill(Path(roundedRect: CGRect(x: x + 3, y: ground - 44, width: 4, height: 10), cornerRadius: 2), with: .color(festiveRed))
        // Hat.
        gc.fill(Path(roundedRect: CGRect(x: x - 9, y: ground - 60, width: 18, height: 2.5), cornerRadius: 1), with: .color(ink))
        gc.fill(Path(roundedRect: CGRect(x: x - 6, y: ground - 70, width: 12, height: 11), cornerRadius: 1.5), with: .color(ink))
        // Face and buttons.
        for dx in [-3.0, 3.0] {
            gc.fill(Path(ellipseIn: CGRect(x: x + dx - 1, y: ground - 54, width: 2, height: 2)), with: .color(ink))
        }
        var nose = Path()
        nose.move(to: CGPoint(x: x, y: ground - 51.5))
        nose.addLine(to: CGPoint(x: x + 7, y: ground - 50.5))
        nose.addLine(to: CGPoint(x: x, y: ground - 49.5))
        nose.closeSubpath()
        gc.fill(nose, with: .color(Color(red: 1, green: 0.55, blue: 0.15)))
        for dy in [-36.0, -30.0] {
            gc.fill(Path(ellipseIn: CGRect(x: x - 1.2, y: ground + dy, width: 2.4, height: 2.4)), with: .color(ink))
        }
        // Twig arms.
        var arms = Path()
        arms.move(to: CGPoint(x: x - 10, y: ground - 37)); arms.addLine(to: CGPoint(x: x - 22, y: ground - 46))
        arms.move(to: CGPoint(x: x - 18, y: ground - 43)); arms.addLine(to: CGPoint(x: x - 21, y: ground - 39))
        gc.stroke(arms, with: .color(Color(red: 0.4, green: 0.27, blue: 0.16)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
    }

    /// A little green alien: big head, big eyes, antennae; a Santa hat or a scarf for some.
    /// `arm`: how far the near arm is raised (radians from hanging down); `hop`: points up.
    private static func alien(in gc: inout GraphicsContext, x: CGFloat, ground: CGFloat, hat: Bool, facing: CGFloat,
                              arm: Double, hop: Double, scarf: Bool = false) {
        let y = ground - hop
        // Shadow on the snow.
        gc.fill(Path(ellipseIn: CGRect(x: x - 7, y: ground - 1.5, width: 14, height: 3)),
                with: .color(Color(red: 0.55, green: 0.62, blue: 0.78).opacity(0.35)))
        // Legs and body.
        gc.fill(Path(roundedRect: CGRect(x: x - 4.5, y: y - 6, width: 3.2, height: 6), cornerRadius: 1.6), with: .color(alienShade))
        gc.fill(Path(roundedRect: CGRect(x: x + 1.3, y: y - 6, width: 3.2, height: 6), cornerRadius: 1.6), with: .color(alienShade))
        gc.fill(Path(roundedRect: CGRect(x: x - 6, y: y - 17, width: 12, height: 13), cornerRadius: 5.5), with: .color(alienGreen))
        // Arm, pivoting at the shoulder.
        let shoulder = CGPoint(x: x + 4.5 * facing, y: y - 14)
        let angle = arm * Double(facing)
        let hand = CGPoint(x: shoulder.x + CGFloat(sin(angle)) * 8, y: shoulder.y + CGFloat(cos(angle)) * 8)
        var limb = Path(); limb.move(to: shoulder); limb.addLine(to: hand)
        gc.stroke(limb, with: .color(alienGreen), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        if scarf {
            gc.fill(Path(roundedRect: CGRect(x: x - 6, y: y - 17.5, width: 12, height: 3.2), cornerRadius: 1.6), with: .color(festiveRed))
        }
        // Head and eyes.
        gc.fill(Path(ellipseIn: CGRect(x: x - 9, y: y - 31, width: 18, height: 15)), with: .color(alienGreen))
        for dx in [-4.2, 4.2] {
            var eye = Path(ellipseIn: CGRect(x: -2.6, y: -3.6, width: 5.2, height: 7.2))
            eye = eye.applying(CGAffineTransform(rotationAngle: dx < 0 ? -0.35 : 0.35))
                .applying(CGAffineTransform(translationX: x + dx + facing * 0.8, y: y - 24))
            gc.fill(eye, with: .color(ink))
            gc.fill(Path(ellipseIn: CGRect(x: x + dx + facing * 0.8 - 0.4, y: y - 26.4, width: 1.5, height: 1.5)), with: .color(.white.opacity(0.85)))
        }
        if hat {
            // A Santa hat, its bobble swinging.
            var cone = Path()
            cone.move(to: CGPoint(x: x - 8, y: y - 28))
            cone.addQuadCurve(to: CGPoint(x: x + 9 * facing * -1 + 2, y: y - 40), control: CGPoint(x: x - 2, y: y - 42))
            cone.addLine(to: CGPoint(x: x + 8, y: y - 28))
            cone.closeSubpath()
            gc.fill(cone, with: .color(festiveRed))
            gc.fill(Path(roundedRect: CGRect(x: x - 9, y: y - 30, width: 18, height: 4), cornerRadius: 2), with: .color(.white))
            gc.fill(Path(ellipseIn: CGRect(x: x + 9 * facing * -1 + 2 - 2.5, y: y - 42.5, width: 5, height: 5)), with: .color(.white))
        } else {
            // Antennae.
            var stalks = Path()
            stalks.move(to: CGPoint(x: x - 3.5, y: y - 30)); stalks.addLine(to: CGPoint(x: x - 6, y: y - 37))
            stalks.move(to: CGPoint(x: x + 3.5, y: y - 30)); stalks.addLine(to: CGPoint(x: x + 6, y: y - 37))
            gc.stroke(stalks, with: .color(alienShade), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            for dx in [-6.0, 6.0] {
                gc.fill(Path(ellipseIn: CGRect(x: x + dx - 1.8, y: y - 39.5, width: 3.6, height: 3.6)), with: .color(alienGreen))
            }
        }
    }

    /// A steady pseudo-random number in 0..<1 for (index, channel).
    private static func rand(_ i: Int, _ channel: Int) -> Double {
        var z = UInt64(truncatingIfNeeded: i &* 73_856_093 ^ channel &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z % 10_000) / 10_000
    }
}


// MARK: - The start page's logo at Christmas

/// Snow falling around Ufolio's logo on the start page, as Google dresses its logo for a
/// holiday. Flakes that reach the icon or the lettering settle there and melt into the snow
/// already lying on them. Drawn from the clock alone, 30 frames a second, only while the start
/// page is showing.
struct LogoSnow: View {
    /// Where flakes come to rest, in this view's space: (left, right, the height they land at).
    let landings: [(CGFloat, CGFloat, CGFloat)]
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @Environment(\.colorScheme) private var scheme
    /// Still while the window is behind another app, rather than drawing on unseen.
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || activeState == .inactive)) { context in
            let t = reduceMotion ? 4.0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10_000)
            Canvas(rendersAsynchronously: false) { gc, size in
                if scheme == .light { gc.addFilter(.shadow(color: Color(red: 0.2, green: 0.3, blue: 0.5).opacity(0.35), radius: 1)) }
                draw(in: &gc, size: size, t: t)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(in gc: inout GraphicsContext, size: CGSize, t: Double) {
        let h = Double(size.height), w = Double(size.width)
        for i in 0..<44 {
            let speed = 10 + rand(i, 1) * 13
            let r = 0.8 + rand(i, 2) * 1.5
            let span = h + 12
            let y = (t * speed + rand(i, 3) * span).truncatingRemainder(dividingBy: span) - 6
            let x = rand(i, 4) * w + sin(t * (0.5 + rand(i, 5) * 0.6) + Double(i)) * 7
            var drawY = y
            var alpha = 0.55 + 0.4 * rand(i, 6)
            // Landed: it stays put where it fell and melts into the snow there.
            if let landing = landings.first(where: { x >= Double($0.0) && x <= Double($0.1) && y >= Double($0.2) }) {
                let since = (y - Double(landing.2)) / speed
                guard since < 1.4 else { continue }
                drawY = Double(landing.2)
                alpha *= 1 - since / 1.4
            }
            // Thinning out softly in every direction from the logo: no edges anywhere.
            let dx = (x - w / 2) / (w / 2), dy = (drawY - h * 0.45) / (h * 0.55)
            alpha *= max(0, 1 - (dx * dx + dy * dy))
            alpha *= min(1, max(0, drawY) / 30)
            guard alpha > 0.01 else { continue }
            gc.fill(Path(ellipseIn: CGRect(x: x - r, y: drawY - r, width: r * 2, height: r * 2)), with: .color(.white.opacity(alpha)))
        }
    }

    private func rand(_ i: Int, _ channel: Int) -> Double {
        var z = UInt64(truncatingIfNeeded: (i + 5_000) &* 73_856_093 ^ channel &* 19_349_663) &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z % 10_000) / 10_000
    }
}

/// The drift on top of the logo's icon, building up over the first few seconds.
struct GrowingSnowCap: View {
    let width: CGFloat
    @State private var grown = false
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false

    var body: some View {
        SnowCap()
            .fill(LinearGradient(colors: [.white, Color(red: 0.86, green: 0.91, blue: 0.99)], startPoint: .top, endPoint: .bottom))
            .frame(width: width, height: width * 0.22)
            .shadow(color: .black.opacity(0.18), radius: 1.5, y: 1)
            .scaleEffect(x: 1, y: grown || reduceMotion ? 1 : 0.15, anchor: .bottom)
            .opacity(grown || reduceMotion ? 1 : 0.4)
            .onAppear { withAnimation(.easeOut(duration: 8)) { grown = true } }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
