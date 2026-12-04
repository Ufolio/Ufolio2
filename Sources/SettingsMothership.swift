import AppKit
import SwiftUI

/// The website's mothership, beaming ads up out of the page, faded into the background of the
/// Settings pages. Drawn and moved entirely by Core Animation (no SwiftUI redraws, no timers).
///
/// It costs nothing when you're not looking at it: it moves only while the Settings window is the
/// one you're using. Switch to a browser window or another app and it freezes where it is; hide,
/// minimise or close Settings and its animations are taken away altogether. With Reduce Motion
/// on (Ufolio's or the Mac's) it's a still picture.
struct SettingsMothership: NSViewRepresentable {
    func makeNSView(context: Context) -> MothershipView { MothershipView() }
    func updateNSView(_ view: MothershipView, context: Context) {}

    final class MothershipView: NSView {
        /// The scene, in the website's 400 × 520 drawing.
        private let scene = CALayer()
        private let craft = CALayer()
        private let beam = CALayer()
        private var rings: [CAShapeLayer] = []
        private var sparkles: [(layer: CAShapeLayer, x: CGFloat, delay: Double)] = []
        private let emitter = CAGradientLayer()
        private var lights: [CAShapeLayer] = []
        private var ads: [(layer: CALayer, x: CGFloat, turn: CGFloat, delay: Double)] = []
        private var observers: [NSObjectProtocol] = []
        /// Fades the scene out towards the bottom, so the beam dissolves into the page.
        private let fade = CAGradientLayer()
        private var animating = false
        private var frozen = false

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }   // never in the way of a click

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            fade.colors = [NSColor.black.cgColor, NSColor.black.withAlphaComponent(0.75).cgColor, NSColor.clear.cgColor]
            fade.locations = [0, 0.35, 0.92]
            layer?.mask = fade
            build()
        }
        required init?(coder: NSCoder) { fatalError() }

        // MARK: Drawing

        private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
            CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }

        private func ellipse(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ colour: CGColor, rotation: CGFloat = 0) -> CAShapeLayer {
            let shape = CAShapeLayer()
            shape.bounds = CGRect(x: 0, y: 0, width: rx * 2, height: ry * 2)
            shape.position = CGPoint(x: cx, y: cy)
            shape.path = CGPath(ellipseIn: shape.bounds, transform: nil)
            shape.fillColor = colour
            if rotation != 0 { shape.setAffineTransform(CGAffineTransform(rotationAngle: rotation * .pi / 180)) }
            return shape
        }

        /// A vertical gradient clipped to a polygon (in the scene's drawing).
        private func gradient(polygon points: [(CGFloat, CGFloat)], colours: [CGColor]) -> CAGradientLayer {
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) })
            path.closeSubpath()
            let box = path.boundingBox
            let layer = CAGradientLayer()
            layer.frame = box
            layer.colors = colours
            let mask = CAShapeLayer()
            var move = CGAffineTransform(translationX: -box.minX, y: -box.minY)
            mask.path = path.copy(using: &move)
            layer.mask = mask
            return layer
        }

        /// A vertical gradient clipped to an ellipse.
        private func gradient(ellipseAt box: CGRect, colours: [CGColor]) -> CAGradientLayer {
            let layer = CAGradientLayer()
            layer.frame = box
            layer.colors = colours
            let mask = CAShapeLayer()
            mask.path = CGPath(ellipseIn: CGRect(origin: .zero, size: box.size), transform: nil)
            layer.mask = mask
            return layer
        }

        private func build() {
            scene.bounds = CGRect(x: 0, y: 0, width: 400, height: 520)
            scene.anchorPoint = CGPoint(x: 0.5, y: 0)
            layer?.addSublayer(scene)

            // The beam: a soft teal gradient, brightest at the craft, with a bright core.
            beam.frame = scene.bounds
            beam.opacity = 0.16
            beam.addSublayer(gradient(polygon: [(168, 96), (232, 96), (340, 520), (60, 520)],
                                      colours: [Self.rgb(0x7FF5E3, 1), Self.rgb(0x36B3A8, 0.75), Self.rgb(0x36B3A8, 0.15)]))
            beam.addSublayer(gradient(polygon: [(188, 96), (212, 96), (252, 520), (148, 520)],
                                      colours: [Self.rgb(0xFFFFFF, 0.9), Self.rgb(0xB8FFF2, 0.45), Self.rgb(0xB8FFF2, 0)]))
            scene.addSublayer(beam)

            // Scanning rings that travel down the beam, widening with it.
            for _ in 0..<3 {
                let ring = CAShapeLayer()
                ring.bounds = CGRect(x: 0, y: 0, width: 64, height: 12)
                ring.path = CGPath(ellipseIn: ring.bounds, transform: nil)
                ring.fillColor = nil
                ring.strokeColor = Self.rgb(0xB8FFF2, 0.35)
                ring.lineWidth = 0.9
                ring.position = CGPoint(x: 200, y: 104)
                ring.opacity = 0
                scene.addSublayer(ring)
                rings.append(ring)
            }

            // Sparkles drifting up the beam.
            let xs: [CGFloat] = [120, 150, 175, 196, 214, 236, 262, 284, 140, 228, 190, 252]
            for (index, x) in xs.enumerated() {
                let r: CGFloat = index % 3 == 0 ? 2.2 : 1.4
                let dot = ellipse(x, 500, r, r, Self.rgb(0xE6FFFA))
                dot.opacity = 0
                scene.addSublayer(dot)
                sparkles.append((dot, x, Double(index) * 0.45))
            }

            // The ads being beamed up (below the craft, so they vanish into it).
            let chips: [(String, CGFloat, CGFloat, UInt32, UInt32, CGFloat, CGFloat)] = [
                ("AD", 44, 28, 0xFF5A5F, 0xFFFFFF, 170, -14), ("PROMO", 58, 24, 0xFFB340, 0x2A1A00, 232, 10),
                ("AD", 36, 24, 0x0A84FF, 0xFFFFFF, 196, 18), ("ADS", 44, 26, 0xFF375F, 0xFFFFFF, 216, -8),
                ("AD", 32, 22, 0xFF9F0A, 0x2A1A00, 150, 22), ("PROMO", 54, 22, 0x9B78FF, 0xFFFFFF, 246, -16),
                ("AD", 40, 26, 0xE85AD8, 0xFFFFFF, 184, 6), ("ADS", 40, 24, 0xFF5A5F, 0xFFFFFF, 224, -20),
                ("AD", 30, 20, 0x0A84FF, 0xFFFFFF, 206, 12), ("AD", 38, 24, 0xFFB340, 0x2A1A00, 162, -6),
            ]
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            for (index, chip) in chips.enumerated() {
                let tag = CALayer()
                tag.bounds = CGRect(x: 0, y: 0, width: chip.1, height: chip.2)
                tag.cornerRadius = 6
                tag.backgroundColor = Self.rgb(chip.3)
                tag.position = CGPoint(x: chip.5, y: 470)
                tag.opacity = 0
                let text = CATextLayer()
                text.string = chip.0
                text.font = NSFont.systemFont(ofSize: 11, weight: .heavy)
                text.fontSize = 11
                text.alignmentMode = .center
                text.foregroundColor = Self.rgb(chip.4)
                text.contentsScale = scale
                text.frame = CGRect(x: 0, y: (chip.2 - 14) / 2, width: chip.1, height: 14)
                tag.addSublayer(text)
                scene.addSublayer(tag)
                ads.append((tag, chip.5, chip.6, Double(index) * 0.72))
            }

            craft.frame = scene.bounds
            // The glow under the craft, and the emitter the beam comes from.
            let glow = CAGradientLayer()
            glow.type = .radial
            glow.colors = [Self.rgb(0x7FF5E3, 0.55), Self.rgb(0x36B3A8, 0)]
            glow.startPoint = CGPoint(x: 0.5, y: 0.5)
            glow.endPoint = CGPoint(x: 1, y: 1)
            glow.frame = CGRect(x: 110, y: 76, width: 180, height: 44)
            craft.addSublayer(glow)

            // Dome: glass, lighter at the top, with a ring where it meets the hull.
            craft.addSublayer(ellipse(200, 74, 42, 8, Self.rgb(0x7E76B8)))
            craft.addSublayer(gradient(ellipseAt: CGRect(x: 160, y: 28, width: 80, height: 68),
                                       colours: [Self.rgb(0xD8FFF8, 0.55), Self.rgb(0x9FF0E2, 0.3), Self.rgb(0x5FC9B8, 0.35)]))
            // The pilot, antennae and all.
            for (x, tipX) in [(195.0, 189.0), (205.0, 211.0)] {
                let stalk = CAShapeLayer()
                let line = CGMutablePath()
                line.move(to: CGPoint(x: x, y: 46))
                line.addQuadCurve(to: CGPoint(x: tipX, y: 34), control: CGPoint(x: (x + tipX) / 2 + (tipX < x ? 2 : -2), y: 38))
                stalk.path = line
                stalk.strokeColor = Self.rgb(0x4CC94A)
                stalk.fillColor = nil
                stalk.lineWidth = 1.6
                stalk.lineCap = .round
                craft.addSublayer(stalk)
                craft.addSublayer(ellipse(tipX, 33, 2.2, 2.2, Self.rgb(0x9DFF8F)))
            }
            craft.addSublayer(ellipse(200, 58, 13, 15, Self.rgb(0x4CC94A)))
            craft.addSublayer(ellipse(194, 56, 4, 5.5, Self.rgb(0x0B0820), rotation: -18))
            craft.addSublayer(ellipse(206, 56, 4, 5.5, Self.rgb(0x0B0820), rotation: 18))
            craft.addSublayer(ellipse(195, 54, 1.2, 1.6, Self.rgb(0xFFFFFF, 0.8)))
            craft.addSublayer(ellipse(207, 54, 1.2, 1.6, Self.rgb(0xFFFFFF, 0.8)))
            // The dome's highlight, over the pilot.
            craft.addSublayer(ellipse(184, 42, 11, 5.5, Self.rgb(0xFFFFFF, 0.45), rotation: -28))

            // Hull: a dark underside, a metallic top with a bright rim, and a band of panels.
            craft.addSublayer(ellipse(200, 89, 104, 22, Self.rgb(0x4A4380)))
            craft.addSublayer(gradient(ellipseAt: CGRect(x: 96, y: 60, width: 208, height: 40),
                                       colours: [Self.rgb(0xF6F3FF), Self.rgb(0xD9D4F2), Self.rgb(0xA79FD6)]))
            let rim = CAShapeLayer()
            rim.path = CGPath(ellipseIn: CGRect(x: 98, y: 61, width: 204, height: 37), transform: nil)
            rim.fillColor = nil
            rim.strokeColor = Self.rgb(0xFFFFFF, 0.55)
            rim.lineWidth = 1
            craft.addSublayer(rim)
            craft.addSublayer(gradient(ellipseAt: CGRect(x: 108, y: 75, width: 184, height: 18),
                                       colours: [Self.rgb(0x8E86C4), Self.rgb(0xB3ABDD)]))
            for x in stride(from: 122.0, through: 278.0, by: 26) {
                let dx = (x - 200) / 92
                let half = 8.5 * sqrt(max(0, 1 - dx * dx))
                guard half > 2 else { continue }
                let seam = CAShapeLayer()
                let line = CGMutablePath()
                line.move(to: CGPoint(x: x, y: 84 - half + 1))
                line.addLine(to: CGPoint(x: x, y: 84 + half - 1))
                seam.path = line
                seam.strokeColor = Self.rgb(0x6F67A8, 0.7)
                seam.lineWidth = 0.8
                craft.addSublayer(seam)
            }
            // The emitter under the middle.
            emitter.type = .radial
            emitter.colors = [Self.rgb(0xFFFFFF, 0.95), Self.rgb(0x7FF5E3, 0.8), Self.rgb(0x36B3A8, 0)]
            emitter.locations = [0, 0.4, 1]
            emitter.startPoint = CGPoint(x: 0.5, y: 0.5)
            emitter.endPoint = CGPoint(x: 1, y: 1)
            emitter.frame = CGRect(x: 178, y: 92, width: 44, height: 14)
            craft.addSublayer(emitter)
            // Running lights, each with its own glow.
            for (x, y) in [(132.0, 85.0), (166, 88), (200, 89), (234, 88), (268, 85)] {
                let light = ellipse(x, y, 4, 4, Self.rgb(0x4CC94A))
                light.shadowColor = Self.rgb(0x7DFF6E)
                light.shadowOpacity = 0.9
                light.shadowRadius = 4
                light.shadowOffset = .zero
                light.shadowPath = light.path
                craft.addSublayer(light)
                lights.append(light)
            }
            scene.addSublayer(craft)
        }

        override func layout() {
            super.layout()
            // Large, towards the right of the page and behind the cards, fading away lower down.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let size: CGFloat = 1.3
            scene.setAffineTransform(CGAffineTransform(scaleX: size, y: size))
            scene.position = CGPoint(x: bounds.width - 230, y: -6)
            fade.frame = bounds
            CATransaction.commit()
        }

        // MARK: Moving only while you're using Settings

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            if newWindow == nil { stop() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            let centre = NotificationCenter.default
            let names: [Notification.Name] = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                              NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification,
                                              NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification]
            for name in names {
                observers.append(centre.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    // Closing: stop now (the window still counts as visible for a moment).
                    if note.name == NSWindow.willCloseNotification { self?.stop() } else { self?.update() }
                })
            }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                observers.append(centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.update() })
            }
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.update() })
            update()
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        private var reduceMotion: Bool {
            Prefs.bool(Prefs.reduceMotion) || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        private func update() {
            guard let window, window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible) else {
                stop()   // out of sight: nothing left running at all
                return
            }
            if reduceMotion { stop(); return }
            if window.isKeyWindow && NSApp.isActive {
                if !animating { start() } else if frozen { resume() }
            } else if animating && !frozen {
                freeze()   // you've gone back to the browser: held still, so it costs nothing
            }
        }

        private func start() {
            animating = true
            frozen = false
            guard let root = layer else { return }
            root.speed = 1
            root.timeOffset = 0
            root.beginTime = 0

            let hover = CABasicAnimation(keyPath: "transform.translation.y")
            hover.fromValue = 0
            hover.toValue = -8
            hover.duration = 3
            hover.autoreverses = true
            hover.repeatCount = .infinity
            hover.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            craft.add(hover, forKey: "hover")

            let glow = CABasicAnimation(keyPath: "opacity")
            glow.fromValue = 0.14
            glow.toValue = 0.24
            glow.duration = 3
            glow.autoreverses = true
            glow.repeatCount = .infinity
            glow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            beam.add(glow, forKey: "glow")

            for (index, light) in lights.enumerated() {
                let blink = CABasicAnimation(keyPath: "fillColor")
                blink.fromValue = Self.rgb(0x4CC94A)
                blink.toValue = Self.rgb(0xEAFFF0)
                blink.duration = 0.9
                blink.autoreverses = true
                blink.repeatCount = .infinity
                blink.timeOffset = Double(index) * 0.3
                light.add(blink, forKey: "blink")
            }

            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 0.55
            pulse.toValue = 1
            pulse.duration = 1.2
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            emitter.add(pulse, forKey: "pulse")

            for (index, ring) in rings.enumerated() {
                let down = CABasicAnimation(keyPath: "position.y")
                down.fromValue = 104
                down.toValue = 480
                let widen = CABasicAnimation(keyPath: "transform.scale")
                widen.fromValue = 1.05
                widen.toValue = 4.1
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 1, 0.8, 0]
                fade.keyTimes = [0, 0.1, 0.6, 1]
                let group = CAAnimationGroup()
                group.animations = [down, widen, fade]
                group.duration = 4.5
                group.repeatCount = .infinity
                group.timingFunction = CAMediaTimingFunction(name: .easeIn)
                group.timeOffset = Double(index) * 1.5
                ring.add(group, forKey: "scan")
            }

            for sparkle in sparkles {
                let up = CABasicAnimation(keyPath: "position")
                up.fromValue = CGPoint(x: sparkle.x, y: 500)
                up.toValue = CGPoint(x: 200 + (sparkle.x - 200) * 0.15, y: 108)
                let twinkle = CAKeyframeAnimation(keyPath: "opacity")
                twinkle.values = [0, 0.9, 0.4, 0.9, 0]
                twinkle.keyTimes = [0, 0.15, 0.5, 0.8, 1]
                let group = CAAnimationGroup()
                group.animations = [up, twinkle]
                group.duration = 5.4
                group.repeatCount = .infinity
                group.timingFunction = CAMediaTimingFunction(name: .easeIn)
                group.timeOffset = 5.4 - sparkle.delay
                sparkle.layer.add(group, forKey: "rise")
            }

            let curve = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.55, 1)
            for ad in ads {
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = CGPoint(x: ad.x, y: 470)
                move.toValue = CGPoint(x: 200, y: 104)
                move.timingFunction = curve
                let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                turn.fromValue = ad.turn * .pi / 180
                turn.toValue = -2 * ad.turn * .pi / 180
                turn.timingFunction = curve
                let shrink = CABasicAnimation(keyPath: "transform.scale")
                shrink.fromValue = 1
                shrink.toValue = 0.2
                shrink.timingFunction = curve
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 1, 1, 0]
                fade.keyTimes = [0, 0.12, 0.8, 1]
                let group = CAAnimationGroup()
                group.animations = [move, turn, shrink, fade]
                group.duration = 7.2
                group.repeatCount = .infinity
                group.timeOffset = 7.2 - ad.delay   // each one a step behind the last, as on the site
                ad.layer.add(group, forKey: "abduct")
            }
        }

        private func freeze() {
            guard let root = layer else { return }
            let now = root.convertTime(CACurrentMediaTime(), from: nil)
            root.speed = 0
            root.timeOffset = now
            frozen = true
        }

        private func resume() {
            guard let root = layer else { return }
            let paused = root.timeOffset
            root.speed = 1
            root.timeOffset = 0
            root.beginTime = 0
            root.beginTime = root.convertTime(CACurrentMediaTime(), from: nil) - paused
            frozen = false
        }

        /// Every animation taken away (they're added again next time Settings is in front).
        private func stop() {
            guard animating || frozen else { return }
            craft.removeAllAnimations()
            beam.removeAllAnimations()
            lights.forEach { $0.removeAllAnimations() }
            rings.forEach { $0.removeAllAnimations() }
            sparkles.forEach { $0.layer.removeAllAnimations() }
            emitter.removeAllAnimations()
            ads.forEach { $0.layer.removeAllAnimations() }
            if let root = layer { root.speed = 1; root.timeOffset = 0; root.beginTime = 0 }
            animating = false
            frozen = false
        }
    }
}
