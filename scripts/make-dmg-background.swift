// Draws the background of the installer window (the "drag Ufolio into Applications" box): the
// same night sky as Ufolio's setup guide, with a shooting star, two panes of glass for the icons
// to sit on, and a glowing trail from Ufolio to Applications.
// Usage: swift scripts/make-dmg-background.swift <output-folder>
// Writes background.png (640×420) and background@2x.png; build-app.sh combines them.
import AppKit

let width: CGFloat = 640
let height: CGFloat = 420
// Icon centres, measured from the top-left like Finder does (must match scripts/dmg-settings.py).
let appCenter = CGPoint(x: 170, y: 214)
let applicationsCenter = CGPoint(x: 470, y: 214)
/// How far below an icon's centre Finder writes its name (128-point icons, 13-point names).
let labelDrop: CGFloat = 83

/// A small fixed random sequence (SplitMix64), so the sky is the same in every build.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

/// From the top-left (as Finder measures) to AppKit's bottom-left.
func flip(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: height - p.y) }

func render(scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height) // points, so @2x is treated as Retina
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let cg = NSGraphicsContext.current!.cgContext
    let canvas = NSRect(x: 0, y: 0, width: width, height: height)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    // The night: deep blue-black at the top, a little violet towards the horizon.
    NSGradient(colorsAndLocations: (rgb(0.012, 0.016, 0.05), 0), (rgb(0.03, 0.04, 0.11), 0.55), (rgb(0.075, 0.06, 0.17), 1))!
        .draw(in: canvas, angle: -90)

    func glow(_ color: NSColor, at center: CGPoint, radius: CGFloat) {
        let gradient = CGGradient(colorsSpace: space,
                                  colors: [color.cgColor, color.withAlphaComponent(color.alphaComponent * 0.4).cgColor,
                                           color.withAlphaComponent(0).cgColor] as CFArray,
                                  locations: [0, 0.45, 1])!
        let c = flip(center)
        cg.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: radius, options: [])
    }
    // The nebula, and a faint glow along the horizon.
    glow(rgb(0.52, 0.32, 0.95, 0.30), at: CGPoint(x: 110, y: 70), radius: 330)
    glow(rgb(0.22, 0.45, 0.95, 0.24), at: CGPoint(x: 560, y: 380), radius: 340)
    glow(rgb(0.38, 0.30, 0.80, 0.30), at: CGPoint(x: 320, y: 560), radius: 380)

    // Stars: most white, a few faintly blue or warm, fewer low down.
    var r = Seeded(state: 7)
    for i in 0..<170 {
        let x = CGFloat.random(in: 0...width, using: &r)
        let y = pow(CGFloat.random(in: 0...1, using: &r), 1.3) * height
        let size = CGFloat.random(in: 0.5...1.5, using: &r) * (i % 13 == 0 ? 1.6 : 1)
        let brightness = CGFloat.random(in: 0.25...0.9, using: &r)
        let tint = i % 9 == 0 ? rgb(0.78, 0.85, 1) : i % 11 == 0 ? rgb(1, 0.9, 0.78) : .white
        let p = flip(CGPoint(x: x, y: y))
        if size > 1.6 {
            // The brightest few with a soft halo.
            tint.withAlphaComponent(0.08).setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - size * 2, y: p.y - size * 2, width: size * 4, height: size * 4)).fill()
        }
        tint.withAlphaComponent(brightness).setFill()
        NSBezierPath(ovalIn: NSRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)).fill()
    }

    // A shooting star high on the right, streaking down and to the left.
    do {
        let head = flip(CGPoint(x: 512, y: 46)), tail = flip(CGPoint(x: 612, y: 14))
        let dx = head.x - tail.x, dy = head.y - tail.y, len = hypot(dx, dy)
        let nx = -dy / len * 1.2, ny = dx / len * 1.2
        let streak = CGMutablePath()
        streak.move(to: tail)
        streak.addLine(to: CGPoint(x: head.x + nx, y: head.y + ny))
        streak.addLine(to: CGPoint(x: head.x - nx, y: head.y - ny))
        streak.closeSubpath()
        cg.saveGState()
        cg.addPath(streak); cg.clip()
        let fade = CGGradient(colorsSpace: space, colors: [rgb(1, 1, 1, 0).cgColor, rgb(0.75, 0.85, 1, 0.5).cgColor, rgb(1, 1, 1, 0.95).cgColor] as CFArray,
                              locations: [0, 0.6, 1])!
        cg.drawLinearGradient(fade, start: tail, end: head, options: [])
        cg.restoreGState()
        let halo = CGGradient(colorsSpace: space, colors: [rgb(0.8, 0.88, 1, 0.7).cgColor, rgb(0.8, 0.88, 1, 0).cgColor] as CFArray, locations: [0, 1])!
        cg.drawRadialGradient(halo, startCenter: head, startRadius: 0, endCenter: head, endRadius: 7, options: [])
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: head.x - 1.5, y: head.y - 1.5, width: 3, height: 3)).fill()
    }

    // Two panes of glass for the icons (and their names) to rest on.
    func pane(around center: CGPoint) {
        let rect = NSRect(x: center.x - 88, y: height - (center.y + 108), width: 176, height: 192)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 36, yRadius: 36)
        // A soft shadow beneath, then the frosted body: lighter at the top, as glass catches light.
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: rgb(0, 0, 0.04, 0.35).cgColor)
        rgb(0.09, 0.09, 0.2, 0.5).setFill()
        shape.fill()
        cg.restoreGState()
        NSGradient(colors: [rgb(1, 1, 1, 0.11), rgb(1, 1, 1, 0.035), rgb(1, 1, 1, 0.05)])!.draw(in: shape, angle: -90)
        // The bright rim: strongest along the top edge, fading round the sides.
        cg.saveGState()
        shape.lineWidth = 2
        shape.addClip()
        let rim = CGGradient(colorsSpace: space, colors: [rgb(1, 1, 1, 0.42).cgColor, rgb(1, 1, 1, 0.08).cgColor, rgb(1, 1, 1, 0.16).cgColor] as CFArray,
                             locations: [0, 0.55, 1])!
        cg.addPath(shape.cgPathCompat); cg.setLineWidth(2); cg.replacePathWithStrokedPath(); cg.clip()
        cg.drawLinearGradient(rim, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
        cg.restoreGState()
        // A sheen across the upper part.
        cg.saveGState()
        shape.addClip()
        let sheen = CGGradient(colorsSpace: space, colors: [rgb(1, 1, 1, 0.10).cgColor, rgb(1, 1, 1, 0).cgColor] as CFArray, locations: [0, 1])!
        cg.drawRadialGradient(sheen, startCenter: CGPoint(x: rect.minX + 40, y: rect.maxY), startRadius: 0,
                              endCenter: CGPoint(x: rect.minX + 40, y: rect.maxY), endRadius: 150, options: [])
        cg.restoreGState()
    }
    pane(around: appCenter)
    pane(around: applicationsCenter)

    // A soft white glow behind each name: Finder writes the names in black over a picture,
    // which vanished against the night.
    func nameTag(under center: CGPoint, width: CGFloat) {
        let c = flip(CGPoint(x: center.x, y: center.y + labelDrop))
        let glow = CGGradient(colorsSpace: space,
                              colors: [rgb(1, 1, 1, 0.92).cgColor, rgb(0.96, 0.95, 1, 0.75).cgColor, rgb(0.9, 0.88, 1, 0.3).cgColor, rgb(0.9, 0.88, 1, 0).cgColor] as CFArray,
                              locations: [0, 0.45, 0.75, 1])!
        cg.saveGState()
        // Stretched sideways to the name's length.
        cg.translateBy(x: c.x, y: c.y)
        cg.scaleBy(x: width / 2 / 22, y: 1)
        cg.drawRadialGradient(glow, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 22, options: [])
        cg.restoreGState()
    }
    nameTag(under: appCenter, width: 150)
    nameTag(under: applicationsCenter, width: 136)

    // The trail from Ufolio to Applications: glowing dots along a gentle arc, violet to blue,
    // growing as they go, then an arrowhead.
    let start = CGPoint(x: appCenter.x + 98, y: appCenter.y + 2), end = CGPoint(x: applicationsCenter.x - 104, y: applicationsCenter.y + 2)
    let lift: CGFloat = 14
    func point(_ t: CGFloat) -> CGPoint {
        // A quadratic arc through the middle, raised by `lift`.
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - lift * 2)
        let a = 1 - t
        return CGPoint(x: a * a * start.x + 2 * a * t * mid.x + t * t * end.x,
                       y: a * a * start.y + 2 * a * t * mid.y + t * t * end.y)
    }
    let dots = 13
    for i in 0..<dots {
        let t = CGFloat(i) / CGFloat(dots)
        let p = flip(point(t))
        let size = 2.2 + 2.4 * t
        let colour = rgb(0.62 - 0.26 * t, 0.52 + 0.24 * t, 1, 0.45 + 0.5 * t)
        let halo = CGGradient(colorsSpace: space, colors: [colour.withAlphaComponent(0.35 * t + 0.1).cgColor, colour.withAlphaComponent(0).cgColor] as CFArray,
                              locations: [0, 1])!
        cg.drawRadialGradient(halo, startCenter: p, startRadius: 0, endCenter: p, endRadius: size * 2.4, options: [])
        colour.setFill()
        NSBezierPath(ovalIn: NSRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size)).fill()
    }
    do {
        let tip = flip(point(1)), back = flip(point(0.9))
        let angle = atan2(tip.y - back.y, tip.x - back.x)
        let head = NSBezierPath()
        let wing: CGFloat = 10, spread: CGFloat = 0.62
        head.move(to: CGPoint(x: tip.x - wing * cos(angle - spread), y: tip.y - wing * sin(angle - spread)))
        head.line(to: tip)
        head.line(to: CGPoint(x: tip.x - wing * cos(angle + spread), y: tip.y - wing * sin(angle + spread)))
        head.lineWidth = 3.2
        head.lineCapStyle = .round
        head.lineJoinStyle = .round
        cg.saveGState()
        cg.setShadow(offset: .zero, blur: 8, color: rgb(0.45, 0.75, 1, 0.9).cgColor)
        rgb(0.62, 0.84, 1).setStroke()
        head.stroke()
        cg.restoreGState()
    }

    func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, y: CGFloat, kern: CGFloat = 0, glow: NSColor? = nil) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributed = NSAttributedString(string: string, attributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style, .kern: kern,
        ])
        let h = attributed.size().height
        cg.saveGState()
        if let glow { cg.setShadow(offset: .zero, blur: 18, color: glow.cgColor) }
        attributed.draw(in: NSRect(x: 0, y: height - y - h / 2, width: width, height: h))
        cg.restoreGState()
    }

    text("Ufolio.", size: 30, weight: .bold, color: rgb(0.97, 0.97, 1), y: 46, kern: 0.2, glow: rgb(0.55, 0.45, 1, 0.6))
    text("The coolest web browser you’ll own.", size: 14.5, weight: .medium, color: rgb(0.80, 0.81, 0.93), y: 79)
    text("Drag Ufolio into the Applications folder to install.", size: 13, weight: .regular, color: rgb(0.70, 0.72, 0.86), y: 352)
    text("github.com/Ufolio/Ufolio2", size: 10.5, weight: .medium, color: rgb(0.5, 0.52, 0.66), y: height - 22, kern: 0.3)

    NSGraphicsContext.restoreGraphicsState()
    return rep
}

extension NSBezierPath {
    /// The path as Core Graphics draws it (NSBezierPath.cgPath is macOS 14 and later only).
    var cgPathCompat: CGPath {
        let path = CGMutablePath()
        var points = [NSPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            switch element(at: i, associatedPoints: &points) {
            case .moveTo: path.move(to: points[0])
            case .lineTo: path.addLine(to: points[0])
            case .curveTo, .cubicCurveTo: path.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .quadraticCurveTo: path.addQuadCurve(to: points[1], control: points[0])
            case .closePath: path.closeSubpath()
            @unknown default: break
            }
        }
        return path
    }
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try! render(scale: 1).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("background.png"))
try! render(scale: 2).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("background@2x.png"))
print("Wrote installer background to \(out.path)")
