#if UFOLIO_TESTS
import AppKit
import QuartzCore

/// Testing only (UFOLIO_FLUID_TEST=1): Project Fluid's smoothness meter. Opens Settings and, for
/// every section: how long switching to it takes, then a smooth scroll to the bottom and back
/// (as a trackpad would), counting frames that arrived late (each one a visible stutter).
/// UFOLIO_FLUID_TABS=general,appearance limits it to those sections.
@MainActor
enum FluidTest {
    private static var started = false

    static func startIfAsked() {
        guard !started, ProcessInfo.processInfo.environment["UFOLIO_FLUID_TEST"] != nil else { return }
        started = true
        let only = ProcessInfo.processInfo.environment["UFOLIO_FLUID_TABS"].map { Set($0.split(separator: ",").map(String.init)) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            SettingsOpener.open(tab: .general)
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard let window = SettingsWindow.current, let view = window.contentView else { report("no settings window"); NSApp.terminate(nil); return }
            let meter = Meter(view: view)
            var lines: [String] = []
            var totalLate = 0, totalFrames = 0
            // UFOLIO_FLUID_PASSES=2: round every section twice (the second visit shows what's left
            // once each section has been built once); scrolling is measured on the last round.
            let passes = ProcessInfo.processInfo.environment["UFOLIO_FLUID_PASSES"].flatMap(Int.init) ?? 1
            for pass in 1...max(1, passes) {
            var switches: [String] = []
            for tab in SettingsTab.allCases where only?.contains(tab.rawValue) ?? true {
                // Switching section: from the click until the new section's first frame is drawn.
                meter.reset()
                let begin = CACurrentMediaTime()
                UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab")
                await meter.nextFrame()
                let switchMs = Int((CACurrentMediaTime() - begin) * 1000)
                try? await Task.sleep(nanoseconds: 700_000_000)
                let settleLate = meter.late
                switches.append("\(tab.rawValue) \(switchMs)")
                if pass == passes {
                    // How many AppKit views the section is made of (each is laid out, tracked and
                    // searched under the pointer as you scroll).
                    var count = 0, kinds: [String: Int] = [:]
                    func walk(_ v: NSView) { count += 1; kinds[String(describing: type(of: v)).prefix(40).description, default: 0] += 1; v.subviews.forEach(walk) }
                    walk(view)
                    let top = kinds.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                    lines.append("\(tab.rawValue): \(count) views (\(top))")
                }
                if pass < passes { continue }
                // Scrolling: down to the bottom and back up at a steady trackpad speed.
                guard let scroll = detailScrollView(in: view) else { lines.append("\(tab.rawValue): switch \(switchMs) ms, no scroll view"); continue }
                // UFOLIO_FLUID_POINTER=over|away: the pointer parked over the page, or off the window.
                if let where_ = ProcessInfo.processInfo.environment["UFOLIO_FLUID_POINTER"], let screen = window.screen {
                    let f = window.frame, h = screen.frame.height
                    let p = where_ == "away" ? CGPoint(x: 5, y: 5) : CGPoint(x: f.midX + 120, y: h - f.midY)
                    CGWarpMouseCursorPosition(p)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                meter.reset()
                await meter.scroll(scroll, speed: 1400)
                let frames = meter.frames, late = meter.late, worst = Int(meter.worst * 1000)
                totalLate += late; totalFrames += frames
                lines.append("\(tab.rawValue): switch \(switchMs) ms (late after: \(settleLate)), scroll \(frames) frames, \(late) late, worst \(worst) ms, height \(Int(scroll.documentView?.frame.height ?? 0))")
            }
            lines.append("pass \(pass) switches (ms): " + switches.joined(separator: ", "))
            }
            lines.append("TOTAL scroll: \(totalFrames) frames, \(totalLate) late (\(totalFrames > 0 ? totalLate * 1000 / totalFrames : 0)‰)")
            for line in lines { report(line) }
            NSApp.terminate(nil)
        }
    }

    /// Testing only (UFOLIO_FLUID_UI=1): the browser window's everyday moves, each timed from the
    /// action to its first frame, with late frames counted over the half second after (when its
    /// animation plays). Each is done several times and the median reported.
    static func browserIfAsked(in model: BrowserModel) {
        guard ProcessInfo.processInfo.environment["UFOLIO_FLUID_UI"] != nil, !started else { return }
        started = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let window = model.window, let view = window.contentView else { report("no window"); NSApp.terminate(nil); return }
            NSApp.activate(ignoringOtherApps: true); window.makeKeyAndOrderFront(nil)
            // A few ordinary tabs to switch between.
            for url in ["https://en.wikipedia.org/wiki/Mars", "https://www.apple.com/", "https://news.ycombinator.com/"] {
                model.newTab(url: URL(string: url)!)
            }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            let meter = Meter(view: view)
            // UFOLIO_FLUID_SHOTS=<folder>: the top of the window, window buttons and all.
            if let folder = ProcessInfo.processInfo.environment["UFOLIO_FLUID_SHOTS"], let frameView = view.superview {
                for (name, side) in [("titlebar-top", false), ("titlebar-side", true)] {
                    UserDefaults.standard.set(side ? TabLayout.side.rawValue : TabLayout.top.rawValue, forKey: Prefs.tabLayout)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    TrafficLights.align(in: window)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    // As macOS does when it lays the title bar out again: buttons back to its own spot.
                    for (i, t) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
                        window.standardWindowButton(t)?.setFrameOrigin(NSPoint(x: 7 + CGFloat(i) * 20, y: 9))
                    }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    let b = frameView.bounds
                    let r = NSRect(x: 0, y: frameView.isFlipped ? 0 : b.height - 120, width: 520, height: 120)
                    if let rep = frameView.bitmapImageRepForCachingDisplay(in: r) {
                        frameView.cacheDisplay(in: r, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
                    }
                    var lines: [String] = []
                    func walk(_ v: NSView, _ d: Int) {
                        if v.frame.minY > b.height - 140 || d < 3 { lines.append(String(repeating: " ", count: d) + "\(type(of: v)) \(v.frame.integral) hidden=\(v.isHidden)") }
                        if d < 7 { v.subviews.forEach { walk($0, d + 1) } }
                    }
                    if let close = window.standardWindowButton(.closeButton), let bar = close.superview?.superview { walk(bar, 0) }
                    report("\(name):\n" + lines.prefix(40).joined(separator: "\n"))
                }
                UserDefaults.standard.set(TabLayout.top.rawValue, forKey: Prefs.tabLayout)
                NSApp.terminate(nil); return
            }
            @MainActor func measure(_ name: String, times: Int = 6, _ action: @escaping @MainActor () -> Void, undo: (@MainActor () -> Void)? = nil) async {
                var firsts: [Int] = [], lates: [Int] = [], worst = 0.0
                for _ in 0..<times {
                    meter.reset()
                    let begin = CACurrentMediaTime()
                    action()
                    await meter.nextFrame()
                    firsts.append(Int((CACurrentMediaTime() - begin) * 1000))
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    lates.append(meter.late); worst = max(worst, meter.worst)
                    if let undo { undo(); try? await Task.sleep(nanoseconds: 500_000_000) }
                }
                let median = firsts.sorted()[firsts.count / 2]
                await report("\(name): each \(firsts)")
                await report("\(name): first frame \(median) ms (median), late frames \(lates.reduce(0, +)) over \(times), worst \(Int(worst * 1000)) ms")
            }
            // UFOLIO_FLUID_ONLY=switch|sidebar|palette|newtab, UFOLIO_FLUID_TIMES=n: one action, n times (to profile it).
            let only = ProcessInfo.processInfo.environment["UFOLIO_FLUID_ONLY"]
            let times = ProcessInfo.processInfo.environment["UFOLIO_FLUID_TIMES"].flatMap(Int.init) ?? 6
            if only == nil || only == "palette" { await measure("command palette", times: times, { model.paletteOpen = true }, undo: { model.paletteOpen = false }) }
            if only == nil || only == "sidebar" { await measure("sidebar", times: times, { model.sidebarOpen = true }, undo: { model.sidebarOpen = false }) }
            if only == nil || only == "switch" { await measure("switch tab", times: times, { model.selectAdjacentTab(1) }) }
            // Popovers (More, Sync, Burner Email): pressed like a click, timed until the popover
            // is on screen, with late frames counted while it glides in.
            for (key, label) in [("more", "More"), ("sync", "Ufolio Sync"), ("burner", "Burner Email"), ("shield", "Force Field")] where only == key || only == nil || only == "popovers" {
                var opens: [Int] = [], lates = 0, worst = 0.0, found = true
                for _ in 0..<times {
                    _ = label
                    meter.reset()
                    let begin = CACurrentMediaTime()
                    NotificationCenter.default.post(name: fluidOpen, object: key)
                    var shownAt: CFTimeInterval?
                    for _ in 0..<90 {
                        await meter.nextFrame()
                        if shownAt == nil, NSApp.windows.contains(where: { $0.isVisible && $0.className.contains("Popover") }) { shownAt = CACurrentMediaTime() }
                        if let shownAt, CACurrentMediaTime() - shownAt > 0.4 { break }
                    }
                    guard let shownAt else { found = false; break }
                    // UFOLIO_FLUID_SHOTS=<folder>: a picture of each popover as it opened.
                    if let folder = ProcessInfo.processInfo.environment["UFOLIO_FLUID_SHOTS"], opens.isEmpty,
                       let pop = NSApp.windows.first(where: { $0.isVisible && $0.className.contains("Popover") }), let v = pop.contentView,
                       let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(key).png"))
                        report("\(key) popover size \(Int(pop.frame.width))x\(Int(pop.frame.height)) at x \(Int(pop.frame.midX - window.frame.minX))")
                    }
                    opens.append(Int((shownAt - begin) * 1000))
                    lates += meter.late; worst = max(worst, meter.worst)
                    NotificationCenter.default.post(name: fluidClose, object: key)
                    window.makeKeyAndOrderFront(nil)
                    try? await Task.sleep(nanoseconds: 600_000_000)
                }
                if !found { report("\(key) popover: didn't open"); continue }
                report("\(key) popover: on screen in \(opens.sorted()[opens.count / 2]) ms (median; all \(opens)), late frames \(lates) over \(times), worst \(Int(worst * 1000)) ms")
            }
            if only == nil || only == "newtab" { await measure("new tab", times: times, { model.newTab(focus: true) }, undo: { if let t = model.selectedTab { model.close(t) } }) }
            NSApp.terminate(nil)
        }
    }

    private static func report(_ text: String) { FileHandle.standardError.write("fluid: \(text)\n".data(using: .utf8)!) }

    /// The section's own scroll area: the widest scroll view in the window (the sidebar is narrower).
    private static func detailScrollView(in root: NSView) -> NSScrollView? {
        var found: [NSScrollView] = []
        func walk(_ v: NSView) { if let s = v as? NSScrollView { found.append(s) }; v.subviews.forEach(walk) }
        walk(root)
        // Only one that's actually showing (sections you've visited stay built, faded out).
        func visible(_ v: NSView) -> Bool {
            var view: NSView? = v
            while let current = view {
                if current.isHidden || current.alphaValue < 0.05 || (current.layer?.opacity ?? 1) < 0.05 { return false }
                view = current.superview
            }
            return true
        }
        return found.filter { ($0.documentView?.frame.height ?? 0) > $0.contentView.bounds.height + 20 && visible($0) }
            .max { $0.frame.width < $1.frame.width }
    }

    /// Counts frames from the display, noting any that came late.
    private final class Meter: NSObject {
        private var link: CADisplayLink?
        private var last: CFTimeInterval = 0
        private(set) var frames = 0
        private(set) var late = 0
        private(set) var worst: CFTimeInterval = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var onTick: ((CFTimeInterval) -> Bool)?

        init(view: NSView) {
            super.init()
            link = view.displayLink(target: self, selector: #selector(tick(_:)))
            link?.add(to: .main, forMode: .common)
        }

        func reset() { frames = 0; late = 0; worst = 0; last = 0 }

        @objc private func tick(_ link: CADisplayLink) {
            let now = link.timestamp
            let expected = max(link.targetTimestamp - link.timestamp, 1.0 / 240)
            if last > 0 {
                let gap = now - last
                frames += 1
                worst = max(worst, gap)
                if gap > expected * 1.5 { late += 1 }
            }
            last = now
            let pending = waiters; waiters = []
            pending.forEach { $0.resume() }
            if let onTick, !onTick(now) { self.onTick = nil }
        }

        func nextFrame() async { await withCheckedContinuation { waiters.append($0) } }

        /// Scrolls to the bottom and back, a step every frame, `speed` points a second.
        func scroll(_ scroll: NSScrollView, speed: CGFloat) async {
            let clip = scroll.contentView
            let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
            clip.scroll(to: .zero); scroll.reflectScrolledClipView(clip)
            var y: CGFloat = 0, down = true, previous: CFTimeInterval = 0
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                onTick = { now in
                    let dt = previous > 0 ? now - previous : 1.0 / 60
                    previous = now
                    y += (down ? 1 : -1) * speed * CGFloat(dt)
                    if down, y >= maxY { y = maxY; down = false }
                    if !down, y <= 0 {
                        clip.scroll(to: .zero); scroll.reflectScrolledClipView(clip)
                        done.resume(); return false
                    }
                    // Flipped or not, the visible top moves through the document.
                    let origin = scroll.documentView?.isFlipped ?? true ? y : maxY - y
                    clip.scroll(to: NSPoint(x: 0, y: origin)); scroll.reflectScrolledClipView(clip)
                    return true
                }
            }
        }
    }
}
let fluidOpen = Notification.Name("FluidTest.open"), fluidClose = Notification.Name("FluidTest.close")

import SwiftUI
extension View {
    /// Testing only: lets the smoothness meter open and close this popover as a click would.
    func fluidTestOpens(_ key: String, _ showing: Binding<Bool>) -> some View {
        onReceive(NotificationCenter.default.publisher(for: fluidOpen)) { if $0.object as? String == key { showing.wrappedValue = true } }
            .onReceive(NotificationCenter.default.publisher(for: fluidClose)) { if $0.object as? String == key { showing.wrappedValue = false } }
    }
}
#else
// Test builds only (UFOLIO_TESTS).
import AppKit
import SwiftUI
extension View {
    @inline(__always) func fluidTestOpens(_ key: String, _ showing: Binding<Bool>) -> some View { self }
}
enum FluidTest {
    static func startIfAsked() {}
    static func browserIfAsked(in model: BrowserModel) {}
}
#endif
