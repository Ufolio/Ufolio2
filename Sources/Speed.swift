import WebKit
import SwiftUI
import os

/// Speed: the engine settings Safari uses to make pages appear near instantly, which WebKit
/// switches off for every other app, plus getting connections ready before you need them.
///
/// - One shared web-process pool that keeps a fresh page process ready (so a new tab or site
///   doesn't wait for one to start) and reuses recent sites' processes (so Back, and going
///   between sites, doesn't start from scratch).
/// - Preconnecting: as soon as it's likely you'll go somewhere (you hover a link, press on it, or
///   type into the address bar), the address is looked up and the secure connection opened,
///   which takes a tenth to half a second off the wait. Nothing is downloaded.
///
/// Every private call checks the method exists first: if a future macOS removes one, Ufolio
/// simply loses that speed-up instead of crashing.
enum Speed {
    /// Off only for measuring (UFOLIO_SPEED_OFF in the environment), to compare against.
    static let enabled = ProcessInfo.processInfo.environment["UFOLIO_SPEED_OFF"] == nil

    /// Every web view uses this pool.
    static let pool: WKProcessPool = (enabled ? makePool() : nil) ?? WKProcessPool()

    private static func makePool() -> WKProcessPool? {
        guard let configClass = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type else { return nil }
        let config = configClass.init()
        // Background pages are suspended sooner when the Mac runs short of memory (Safari's setting).
        for key in ["usesWebProcessCache", "prewarmsProcessesAutomatically", "suspendsWebProcessesAggressivelyOnMemoryPressure"] {
            let setter = NSSelectorFromString("set" + key.prefix(1).uppercased() + key.dropFirst() + ":")
            if config.responds(to: setter) { config.setValue(true, forKey: key) }
        }
        let initSelector = NSSelectorFromString("_initWithConfiguration:")
        let allocSelector = NSSelectorFromString("alloc")
        guard WKProcessPool.instancesRespond(to: initSelector),
              let initMethod = class_getInstanceMethod(WKProcessPool.self, initSelector) else { return nil }
        typealias Alloc = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
        typealias Init = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<AnyObject>?
        let allocIMP = (WKProcessPool.self as AnyClass).method(for: allocSelector)
        let raw = unsafeBitCast(allocIMP, to: Alloc.self)(WKProcessPool.self, allocSelector)
        let initialise = unsafeBitCast(method_getImplementation(initMethod), to: Init.self)
        return initialise(raw.takeUnretainedValue(), initSelector, config)?.takeRetainedValue() as? WKProcessPool
    }

    /// Gives back the memory of cached page processes (when macOS is short of memory).
    static func releaseCachedProcesses() {
        trimWork?.cancel()
        trimWork = nil
        let selector = NSSelectorFromString("_clearWebProcessCache")
        if pool.responds(to: selector) { pool.perform(selector) }
    }

    private static var trimWork: DispatchWorkItem?

    /// After tabs close, their page processes are kept a little while (Reopen Closed Tab is then
    /// instant), then let go: measured with 30 tabs, the cache otherwise held on to about 2 GB.
    static func trimSoon() {
        trimWork?.cancel()
        let work = DispatchWorkItem { releaseCachedProcesses() }
        trimWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
    }

    // MARK: Preconnecting

    private static var recent: [String: Date] = [:]

    /// Opens a connection to the site's server ahead of time, through this web view (so with its
    /// profile's cookies, or a Stealth window's own). At most once every 30 seconds per site.
    /// `related`: also the servers that site's pages use (OriginWarmup).
    static func preconnect(_ url: URL?, in webView: WKWebView?, related: Bool = true) {
        guard enabled, let url, let webView, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty, !TorrentTools.isAdNetwork(host),
              // Never to an ad or tracking server: pointing at an ad link used to open a connection to
              // it (telling it your IP address) before you'd clicked anything.
              !BuiltInRules.isBlocked(host) || !Prefs.bool(Prefs.adBlockEnabled) else { return }
        let origin = scheme + "://" + host + (url.port.map { ":\($0)" } ?? "")
        // Per profile (and per Stealth window): connections aren't shared between them, so a
        // visit in one used to stop the others warming the same server for 30 seconds.
        let key = "\(ObjectIdentifier(webView.configuration.websiteDataStore).hashValue)|" + origin
        let now = Date()
        if let last = recent[key], now.timeIntervalSince(last) < 30 { return }
        if recent.count > 300 { recent = recent.filter { now.timeIntervalSince($0.value) < 30 } }
        recent[key] = now
        let selector = NSSelectorFromString("_preconnectToServer:")
        guard webView.responds(to: selector), let target = URL(string: origin) else { return }
        webView.perform(selector, with: target)
        if related { OriginWarmup.warm(url, in: webView, privately: !webView.configuration.websiteDataStore.isPersistent) }
    }

    // MARK: Links on the page

    static let handlerName = "ufolioPreconnect"

    /// Watches the pointer over links (in Ufolio's own script world, out of the page's reach):
    /// a link held under the pointer for a moment, or pressed, gets its server connected.
    static let hoverScript = WKUserScript(source: """
    (function () {
      if (window.__ufolioPreconnect) return; window.__ufolioPreconnect = true;
      var sent = Object.create(null), count = 0, timer = null;
      function origin(a) {
        try {
          var u = new URL(a.href, location.href);
          if (u.protocol !== 'https:' && u.protocol !== 'http:') return null;
          return u.origin === location.origin ? null : u.origin;
        } catch (e) { return null; }
      }
      function send(a) {
        var o = a && origin(a);
        if (!o || sent[o] || count >= 40) return;
        sent[o] = true; count++;
        try { window.webkit.messageHandlers.\(handlerName).postMessage(o); } catch (e) {}
      }
      // Resting on a link to another page of this site: its page (the HTML only) is fetched
      // into WebKit's prefetch store, so the click finds it there instead of waiting for the
      // server (measured: Apple's documentation showed in 22 ms instead of 501). Same site
      // only (nothing is sent anywhere you haven't already been), never a link that would do
      // something (sign out, delete…), at most 15 a page, not on sites that switch pages with
      // their own code, and not when Ufolio is saving power.
      var fetched = Object.create(null), fetches = 0;
      var SIDE = /logout|log-out|log_out|signout|sign-out|sign_out|logoff|log-off|unsubscribe|delete|remove|cancel|confirm|action=|token=|\\/api\\//i;
      var OWN = /(^|\\.)(youtube\\.com|twitch\\.tv)$/.test(location.hostname);
      function site(host) { var p = host.split('.'); return p.slice(-2).join('.'); }
      function prefetch(a) {
        if (!window.__ufolioPrefetch || OWN || fetches >= 15 || !a) return;
        if (a.hasAttribute('download') || (a.target && a.target !== '_self')) return;
        try {
          var u = new URL(a.href, location.href);
          if (u.protocol !== 'https:' || site(u.hostname) !== site(location.hostname)) return;
          u.hash = '';
          var key = u.href;
          if (fetched[key] || (u.pathname === location.pathname && u.search === location.search)) return;
          if (SIDE.test(u.pathname + '?' + u.search)) return;
          fetched[key] = true; fetches++;
          var l = document.createElement('link');
          l.rel = 'prefetch'; l.href = key;
          (document.head || document.documentElement).appendChild(l);
        } catch (err) {}
      }
      // Still resting on it a little later (180 ms, past a sweep across the page): Head Start
      // prepares the whole page, so the click finds it finished. Same rules as prefetching, at
      // most 12 a page; Ufolio itself allows one a second and keeps it 8 seconds.
      var headStarts = 0, intent = null;
      function headStart(a) {
        if (!window.__ufolioPrefetch || OWN || headStarts >= 12 || !a) return;
        if (a.hasAttribute('download') || (a.target && a.target !== '_self')) return;
        try {
          var u = new URL(a.href, location.href);
          if (u.protocol !== 'https:' || site(u.hostname) !== site(location.hostname)) return;
          u.hash = '';
          if (u.pathname === location.pathname && u.search === location.search) return;
          if (SIDE.test(u.pathname + '?' + u.search)) return;
          headStarts++;
          window.webkit.messageHandlers.\(handlerName).postMessage({ preload: u.href, hover: true });
        } catch (err) {}
      }
      document.addEventListener('mouseover', function (e) {
        if (!e.isTrusted) return;
        var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        clearTimeout(timer); clearTimeout(intent);
        if (a) {
          timer = setTimeout(function () { send(a); prefetch(a); }, 65);
          intent = setTimeout(function () { headStart(a); }, 180);
        }
      }, { capture: true, passive: true });
      document.addEventListener('mousedown', function (e) {
        if (!e.isTrusted) return;
        var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
        send(a);
        // Pressing on a plain link in this tab: start loading it now, a moment before the click
        // lands (only what the click itself would do; never on hover).
        if (!a || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
        if (a.hasAttribute('download') || (a.target && a.target !== '_self')) return;
        try {
          var u = new URL(a.href, location.href);
          if (u.protocol !== 'https:' && u.protocol !== 'http:') return;
          if (u.origin === location.origin && u.pathname === location.pathname && u.search === location.search) return;
          window.webkit.messageHandlers.\(handlerName).postMessage({ preload: u.href });
        } catch (err) {}
      }, { capture: true, passive: true });
    })();
    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient)

    /// Switches on fetching pages ahead on hover (see hoverScript): only while Speed is on and
    /// Ufolio isn't saving power.
    static let prefetchSwitch = WKUserScript(source: "window.__ufolioPrefetch = true;",
                                             injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient)
    static var prefetchOnHover: Bool { enabled && !PerformanceCenter.shared.isPowerSaving && !ProcessInfo.processInfo.isLowPowerModeEnabled }

    final class Handler: NSObject, WKScriptMessageHandler {
        static let shared = Handler()
        private let registered = NSHashTable<WKUserContentController>.weakObjects()
        /// When resting on a link last started a page loading ahead.
        private var lastHoverStart = Date.distantPast

        func register(_ controller: WKUserContentController) {
            guard !registered.contains(controller) else { return }
            registered.add(controller)
            controller.add(self, contentWorld: .defaultClient, name: Speed.handlerName)
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            if let body = message.body as? [String: Any], let text = body["preload"] as? String, text.count < 2000,
               let url = URL(string: text), let webView = message.webView {
                let tab = BrowserModel.all.allObjects.lazy.flatMap(\.tabs).first { $0.hasPageView && $0.webView === webView }
                // Sites that switch pages with their own code (YouTube, Twitch…) never navigate on
                // a click: loading the link ahead there only loaded a whole second copy of the site
                // alongside the video you'd just clicked.
                if let here = webView.url?.host, let there = url.host, Domains.site(here) == Domains.site(there),
                   Preloader.handlesOwnLinks(here) { return }
                if body["hover"] as? Bool == true {
                    // Resting on a link (Head Start on hover): at most one new page a second, and
                    // never in place of a page pressed on or chosen a moment ago.
                    guard Speed.prefetchOnHover, let there = url.host, let here = webView.url?.host,
                          Domains.site(here) == Domains.site(there),
                          Date().timeIntervalSince(lastHoverStart) > 1, !Preloader.isBusy(for: tab) else { return }
                    lastHoverStart = Date()
                    Preloader.preload(url, for: tab, lifetime: 8)
                    return
                }
                Preloader.preload(url, for: tab, lifetime: 2, pressed: true)
                return
            }
            guard let text = message.body as? String, text.count < 300, let url = URL(string: text) else { return }
            Speed.preconnect(url, in: message.webView)
        }
    }
}


#if UFOLIO_TESTS
// MARK: - Measuring

/// A page-load benchmark, run only when Ufolio is started with UFOLIO_BENCH set to a file of
/// addresses (one per line). It loads each one in turn, twice (a first visit, then a return
/// visit), then tests Back, writes the timings to UFOLIO_BENCH_OUT and quits.
enum SpeedBenchmark {
    static func startIfAsked(in model: BrowserModel) {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["UFOLIO_BENCH"], let out = env["UFOLIO_BENCH_OUT"],
              let text = try? String(contentsOfFile: list, encoding: .utf8) else { return }
        let urls = text.split(whereSeparator: \.isNewline).compactMap { URL(string: String($0).trimmingCharacters(in: .whitespaces)) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)   // let launch settle
            LagMonitor.start()
            var rows: [String] = ["round,url,commit_ms,finish_ms,fcp_ms,video_ready_ms,video_play_ms"]
            for round in ["first", "return"] {
                for url in urls {
                    guard let tab = model.selectedTab else { break }
                    // UFOLIO_BENCH_PRELOAD: as if you'd paused on it first (Instant pages).
                    if ProcessInfo.processInfo.environment["UFOLIO_BENCH_PRELOAD"] != nil {
                        Preloader.preload(url, for: tab)
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                    }
                    // In front, as when you browse (a window behind others is slowed by macOS).
                    NSApp.activate(ignoringOtherApps: true)
                    model.window?.makeKeyAndOrderFront(nil)
                    benchTarget = url.host
                    // UFOLIO_BENCH_SIMCLICK: as when you click a video on YouTube: Ufolio also
                    // loads that link ahead in the background (what it did on every press).
                    if let other = ProcessInfo.processInfo.environment["UFOLIO_BENCH_SIMCLICK"].flatMap(URL.init(string:)) {
                        Preloader.preload(other, for: tab, lifetime: 2)
                    }
                    let (commit, finish, fcp) = await measure(in: tab) { tab.load(url) }
                    rows.append("\(round),\(url.host ?? ""),\(commit),\(finish),\(fcp),\(lastVideo.ready),\(lastVideo.play)")
                    try? rows.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
                }
            }
            // Back: from the last page to the one before it.
            if urls.count >= 2, let tab = model.selectedTab {
                for _ in 0..<3 {
                    let (commit, finish, _) = await measure(in: tab) { tab.goBack() }
                    rows.append("back,\(tab.webView.url?.host ?? ""),\(commit),\(finish),\(gotFinish ? 1 : 0)")
                    try? rows.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
                    _ = await measure(in: tab) { tab.goForward() }
                }
            }
            // UFOLIO_BENCH_BACKALL: Back through every page, noting where each step lands.
            if ProcessInfo.processInfo.environment["UFOLIO_BENCH_BACKALL"] != nil, let tab = model.selectedTab {
                for step in 1..<max(urls.count, 1) {
                    let begin = Date()
                    tab.goBack()
                    var waited = 0
                    while tab.webView.url == nil || (tab.webView.isLoading && waited < 1500) { try? await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
                    rows.append("backall\(step),\(tab.webView.url?.absoluteString ?? "-"),\(Int(Date().timeIntervalSince(begin) * 1000)),live=\(tab.hasParkedPages)")
                    try? rows.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
                }
            }
            rows.append(LagMonitor.summary)
            try? rows.joined(separator: "\n").write(toFile: out, atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    /// Testing only (UFOLIO_PREFETCH_TEST=<file of "from to" pairs>): for each pair, opens `from`,
    /// then opens `to` either straight away or after asking WebKit to prefetch it (alternating),
    /// and prints how long `to` took to show and finish.
    static func prefetchTestIfAsked(in model: BrowserModel) {
        guard let list = ProcessInfo.processInfo.environment["UFOLIO_PREFETCH_TEST"],
              let text = try? String(contentsOfFile: list, encoding: .utf8) else { return }
        let pairs = text.split(whereSeparator: \.isNewline).compactMap { line -> (URL, URL)? in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let a = URL(string: String(parts[0])), let b = URL(string: String(parts[1])) else { return nil }
            return (a, b)
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            for round in 0..<2 {
                for (from, to) in pairs {
                    for prefetch in (round == 0 ? [false, true] : [true, false]) {
                        guard let tab = model.selectedTab else { return }
                        NSApp.activate(ignoringOtherApps: true)
                        model.window?.makeKeyAndOrderFront(nil)
                        _ = await measure(in: tab) { tab.load(from) }
                        if prefetch {
                            let js = "const l = document.createElement('link'); l.rel = 'prefetch'; l.href = url; document.head.appendChild(l); return 1;"
                            _ = try? await tab.webView.callAsyncJavaScript(js, arguments: ["url": to.absoluteString], contentWorld: .defaultClient)
                        }
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        let (commit, finish, fcp) = await measure(in: tab) { tab.load(to) }
                        let script = "const n = performance.getEntriesByType('navigation')[0]; return [Math.round(n.responseStart - n.requestStart), n.transferSize];"
                        let ttfb = (try? await tab.webView.callAsyncJavaScript(script, contentWorld: .defaultClient)) as? [NSNumber]
                        FileHandle.standardError.write("prefetch=\(prefetch) \(to.host ?? "") commit \(commit) finish \(finish) fcp \(fcp) ttfb \(ttfb?.first ?? -1) bytes \(ttfb?.last ?? -1)\n".data(using: .utf8)!)
                    }
                }
            }
            NSApp.terminate(nil)
        }
    }

    /// Testing only (UFOLIO_WARMUP_TEST=1, with UFOLIO_BENCH=1 for the timings): five seconds after
    /// launch, opens the first favourite from the start page and prints how long it took.
    static func warmupTestIfAsked(in model: BrowserModel) {
        guard ProcessInfo.processInfo.environment["UFOLIO_WARMUP_TEST"] != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let tab = model.selectedTab, let url = model.bookmarks.items(in: nil).first?.url else { NSApp.terminate(nil); return }
            NSApp.activate(ignoringOtherApps: true)
            model.window?.makeKeyAndOrderFront(nil)
            let (commit, finish, fcp) = await measure(in: tab) { model.open(url) }
            FileHandle.standardError.write("warmup: \(url.host ?? "") commit \(commit) finish \(finish) fcp \(fcp)\n".data(using: .utf8)!)
            NSApp.terminate(nil)
        }
    }

    @MainActor static var benchTarget: String?
    @MainActor static var lastVideo: (ready: Int, play: Int) = (-1, -1)
    /// Whether the last measured load reported "finished" itself.
    @MainActor static var gotFinish = true
    static let active = ProcessInfo.processInfo.environment["UFOLIO_BENCH"] != nil
    static let committed = Notification.Name("UfolioBenchCommitted")
    static let finished = Notification.Name("UfolioBenchFinished")

    /// Time from starting a load until WebKit says the new page is showing (committed) and
    /// until it has finished loading, and the page's own first-contentful-paint time.
    @MainActor private static func measure(in tab: BrowserTab, _ start: () -> Void) async -> (Int, Int, Int) {
        var commitAt: Date?
        var finishAt: Date?
        let a = NotificationCenter.default.addObserver(forName: committed, object: tab, queue: .main) { _ in if commitAt == nil { commitAt = Date() } }
        let b = NotificationCenter.default.addObserver(forName: finished, object: tab, queue: .main) { _ in if finishAt == nil { finishAt = Date() } }
        defer { NotificationCenter.default.removeObserver(a); NotificationCenter.default.removeObserver(b) }
        let begin = Date()
        let before = tab.webView
        // Video pages: when the first sizeable video had data to show, and when it started playing
        // (polled every 50 ms alongside the load, for up to 20 seconds).
        lastVideo = (-1, -1)
        let wanted = benchTarget ?? ""
        let videoWatch = Task { @MainActor in
            let check = "if (location.host !== target) return null; const v = Array.from(document.querySelectorAll('video')).find(v => v.offsetWidth > 150); return v ? [v.readyState, v.currentTime] : null;"
            var ready = -1, play = -1
            while !Task.isCancelled, Date().timeIntervalSince(begin) < 20, play < 0 {
                if let r = (try? await tab.webView.callAsyncJavaScript(check, arguments: ["target": wanted], in: nil, contentWorld: .defaultClient)) as? [NSNumber], r.count == 2 {
                    let now = Int(Date().timeIntervalSince(begin) * 1000)
                    if ready < 0, r[0].intValue >= 2 { ready = now }
                    if play < 0, r[1].doubleValue > 0.05 { play = now }
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            lastVideo = (ready, play)
        }
        defer { videoWatch.cancel() }
        start()
        // A page swapped in ready-made (Instant pages, or a kept page on Back) shows at once.
        if tab.webView !== before, !tab.webView.isLoading {
            commitAt = Date()
            finishAt = commitAt
        }
        // A page restored from the back/forward cache may not report "finished": committed and
        // no longer loading counts as done.
        while finishAt == nil, !(commitAt != nil && !tab.webView.isLoading), Date().timeIntervalSince(begin) < 30 {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        if finishAt == nil, commitAt != nil { finishAt = Date(); gotFinish = false } else { gotFinish = true }
        let finish = Int(((finishAt ?? Date()).timeIntervalSince(begin)) * 1000)
        let commit = commitAt.map { Int($0.timeIntervalSince(begin) * 1000) } ?? -1
        let script = "const p = performance.getEntriesByName('first-contentful-paint')[0]; return p ? Math.round(p.startTime) : -1;"
        let fcp = ((try? await tab.webView.callAsyncJavaScript(script, contentWorld: .defaultClient)) as? NSNumber)?.intValue ?? -1
        if ProcessInfo.processInfo.environment["UFOLIO_BENCH_VIDEO"] != nil { _ = await videoWatch.value }
        try? await Task.sleep(nanoseconds: 500_000_000)
        return (commit, finish, fcp)
    }
}


// MARK: - Leak checking

/// How many tabs, web views and windows are alive (for the leak test; costs nothing otherwise).
struct LiveCount {
    var tabs = 0
    var webViews = 0
    var windows = 0
    private static var counts = LiveCount()
    private static let lock = NSLock()
    static func change(_ field: WritableKeyPath<LiveCount, Int>, by delta: Int) {
        lock.lock(); counts[keyPath: field] += delta; lock.unlock()
    }
    static var now: LiveCount { lock.lock(); defer { lock.unlock() }; return counts }
}

/// Run only when Ufolio is started with UFOLIO_LEAKTEST set to a file of addresses and
/// UFOLIO_LEAKTEST_DIR to a folder: opens 30 tabs, then closes them, noting what's still alive
/// at each stage (and writing a marker so a script can measure memory from outside).
enum LeakTest {
    static func startIfAsked(in model: BrowserModel) {
        let env = ProcessInfo.processInfo.environment
        guard let list = env["UFOLIO_LEAKTEST"], let dir = env["UFOLIO_LEAKTEST_DIR"],
              let text = try? String(contentsOfFile: list, encoding: .utf8) else { return }
        let urls = text.split(whereSeparator: \.isNewline).compactMap { URL(string: String($0).trimmingCharacters(in: .whitespaces)) }
        Task { @MainActor in
            var report: [String] = []
            func stage(_ name: String) async {
                let c = LiveCount.now
                report.append("\(name): tabs \(c.tabs), webViews \(c.webViews), windows \(c.windows), in list \(model.tabs.count), preview \(model.preview != nil)")
                try? report.joined(separator: "\n").write(toFile: dir + "/report.txt", atomically: true, encoding: .utf8)
                try? name.write(toFile: dir + "/stage", atomically: true, encoding: .utf8)
                try? await Task.sleep(nanoseconds: 12_000_000_000)   // the script measures memory now
            }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await stage("start")
            for round in 0..<3 {
                for url in urls {
                    model.newTab(url: url, select: true)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                }
                _ = round
            }
            // Link previews, opened and let go (they must leave nothing behind).
            if let first = urls.first, let from = model.selectedTab {
                for _ in 0..<3 {
                    model.showPreview(first, from: from)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    model.closePreview()
                }
            }
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            await stage("open")
            // UFOLIO_LEAKTEST_IDLE: the tabs sit in the background this many seconds, measured again.
            if let idle = env["UFOLIO_LEAKTEST_IDLE"].flatMap(Double.init), idle > 0 {
                try? await Task.sleep(nanoseconds: UInt64(idle * 1e9))
                await stage("idle")
            }
            let keep = model.tabs.first
            for tab in model.tabs where tab !== keep { model.close(tab, remember: true) }
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            await stage("closed")
            try? await Task.sleep(nanoseconds: 25_000_000_000)   // the cache trims itself 30 s after closing
            await stage("a minute later")
            try? "done".write(toFile: dir + "/stage", atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }
}


/// Measures how often the main thread (which draws the window and answers clicks and typing)
/// was too busy to respond: a tick every 10 ms that should arrive on time.
enum LagMonitor {
    private static var stalls: [Double] = []
    private static var timer: DispatchSourceTimer?

    static func start() {
        var expected = DispatchTime.now().uptimeNanoseconds + 10_000_000
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(10), repeating: .milliseconds(10), leeway: .milliseconds(1))
        t.setEventHandler {
            let now = DispatchTime.now().uptimeNanoseconds
            let late = Double(Int64(now) - Int64(expected)) / 1_000_000
            if late > 50 { stalls.append(late) }
            expected = now + 10_000_000
            lastTick.withLock { $0 = now }
        }
        t.resume()
        timer = t
        watchForFreezes()
    }

    /// UFOLIO_LAG_SAMPLES=<folder>: when the main thread is stuck for over a second, every
    /// thread is sampled (with /usr/bin/sample) into that folder, to show where it was stuck.
    private static let lastTick = OSAllocatedUnfairLock(initialState: DispatchTime.now().uptimeNanoseconds)
    private static var watchdog: DispatchSourceTimer?
    private static func watchForFreezes() {
        guard let folder = ProcessInfo.processInfo.environment["UFOLIO_LAG_SAMPLES"] else { return }
        var sampling = false
        var count = 0
        let w = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        w.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
        w.setEventHandler {
            let last = lastTick.withLock { $0 }   // read first: the main thread may tick in between
            let stuck = Double(Int64(DispatchTime.now().uptimeNanoseconds) - Int64(last)) / 1_000_000
            guard stuck > 1000, !sampling, count < 5 else { return }
            sampling = true; count += 1
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            task.arguments = ["\(getpid())", "3", "-mayDie", "-file", "\(folder)/stall-\(count).txt"]
            try? task.run(); task.waitUntilExit()
            FileHandle.standardError.write("lag: sampled a freeze into stall-\(count).txt\n".data(using: .utf8)!)
            sampling = false
        }
        w.resume()
        watchdog = w
    }

    static var summary: String {
        let over100 = stalls.filter { $0 > 100 }.count
        let worst = Int(stalls.max() ?? 0)
        let total = Int(stalls.reduce(0, +))
        return "lag,stalls>50ms=\(stalls.count),stalls>100ms=\(over100),worst_ms=\(worst),total_ms=\(total)"
    }
}

#else
// Test hooks only exist in test builds (UFOLIO_TESTS); the app you download carries none of them.
enum SpeedBenchmark {
    static let active = false
    static let committed = Notification.Name("UfolioBenchCommitted")
    static let finished = Notification.Name("UfolioBenchFinished")
    static func startIfAsked(in model: BrowserModel) {}
    static func prefetchTestIfAsked(in model: BrowserModel) {}
    static func warmupTestIfAsked(in model: BrowserModel) {}
}
struct LiveCount {
    var tabs = 0, webViews = 0, windows = 0
    static func change(_ field: WritableKeyPath<LiveCount, Int>, by delta: Int) {}
}
enum LeakTest { static func startIfAsked(in model: BrowserModel) {} }
#endif

// MARK: - Instant pages

/// Loads the page you're most likely about to open in a hidden view, so when you do open it,
/// it's already there: no wait at all. Chosen only when you've as good as decided (the top
/// address-bar suggestion is a page from your history or bookmarks, or you rest the pointer on a
/// favourite, suggestion or bookmark). One page at a time, muted, with Force Field and every
/// protection on; never in Stealth windows or Power Saver; thrown away after 30 seconds unused.
enum Preloader {
    private final class Entry {
        let url: URL
        let tabID: UUID
        let view: WKWebView
        let started = Date()
        /// How long it may be handed over for: 30 seconds, or longer for the launch warmup's page
        /// (it was always 30, so a warmed first site opened after that loaded again from scratch,
        /// with the warmed copy still held in memory).
        var lifetime: TimeInterval = 30
        var failed = false
        /// Pressed on a link on this site (a press-ahead preload), if it was.
        var pressedOn: String?
        /// Requests Force Field blocked while preloading (shown on the tab's counter once opened).
        var blocked: [(String, URL)] = []
        init(url: URL, tabID: UUID, view: WKWebView) { self.url = url; self.tabID = tabID; self.view = view }
    }
    private static var current: Entry?
    /// The page being loaded ahead, if there is one (counted in Ufolio's memory use).
    static var view: WKWebView? { current?.view }
    private static var pending: DispatchWorkItem?
    private static let delegate = Delegate()

    static var enabled: Bool {
        // Not on a metered connection (Low Data Mode, an iPhone's hotspot): pages you might not
        // open would use your data. Connecting early (a few hundred bytes) still happens.
        Speed.enabled && Prefs.bool(Prefs.preloadPages) && !PerformanceCenter.shared.isPowerSaving && !Connection.isMetered
    }

    /// The same page, however it was written (trailing slash, #section).
    static func same(_ a: URL, _ b: URL) -> Bool {
        // Only the scheme and host ignore case: paths don't (/wiki/Apple and /wiki/APPLE are
        // different pages, and used to count as the same, so the wrong one could be swapped in).
        func key(_ u: URL) -> String {
            guard var c = URLComponents(url: u, resolvingAgainstBaseURL: false) else { return u.absoluteString }
            c.fragment = nil
            c.scheme = c.scheme?.lowercased()
            c.host = c.host?.lowercased().strippingWWW
            var s = c.string ?? u.absoluteString
            if s.hasSuffix("/") { s.removeLast() }
            return s
        }
        return key(a) == key(b)
    }

    /// Starts loading `url` for `tab`, replacing any earlier preload. `lifetime`: how long it's
    /// kept if not opened (a press on a link that never became a click, say on a web app that
    /// handles its own links, is let go after 2 seconds rather than 30).
    static func preload(_ url: URL, for tab: BrowserTab?, lifetime: TimeInterval = Live.number("headStart.preloadSeconds", 30, min: 5, max: 120), pressed: Bool = false) {
        guard enabled, Live.isOn("headStart", host: url.host), let tab, !tab.isPrivate, !tab.isAsleep, !tab.javaScriptOff,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host else { return }
        if let here = tab.url, same(here, url) { return }
        if let entry = current, entry.tabID == tab.id, same(entry.url, url), !entry.failed { return }
        // Links that do something rather than show something (sign out, unsubscribe, delete) are
        // never loaded early: a press you drag away from, or a pause on one, used to sign you out.
        if hasSideEffects(url) { return }
        // Video sites are never loaded ahead: their player tried to start while held paused in
        // the background, and once handed over it sat on black at 0:00 showing "playing".
        if isVideoSite(host) { return }
        // Pages the tab would stop or change first (look-alikes, tracking redirects) aren't preloaded.
        if Lookalike.check(host: host) != nil || CleanLinks.skipRedirect(url) != nil
            || (CleanLinks.isEnabled && CleanLinks.cleaned(url) != nil) || TorrentTools.isAdNetwork(host)
            || BuiltInRules.isBlocked(host) { return }   // an ad or tracker's own page: never loaded ahead
        discard()
        let config = BrowserTab.makeConfiguration(privately: false, store: tab.dataStore)
        // Laid out at the tab's own size, so swapping it in needs no second layout (it was always
        // 1280 × 800, so most pages reflowed, and some jumped, as they appeared).
        let size = tab.webView.bounds.size
        let frame = size.width > 100 && size.height > 100 ? NSRect(origin: .zero, size: size) : NSRect(x: 0, y: 0, width: 1280, height: 800)
        let view = HushWebView(frame: frame, configuration: config)
        view.navigationDelegate = delegate
        view.uiDelegate = delegate
        ContentBlocker.shared.attach(config.userContentController)
        ContentBlocker.shared.update(config.userContentController, forHost: host)
        WebKitExtras.setMuted(true, view)
        // Videos wait too: a page loading in the background used to play them (muted, but still
        // decoding) for up to 30 seconds.
        view.setAllMediaPlaybackSuspended(true)
        view.pageZoom = tab.webView.pageZoom
        view.load(URLRequest(url: url))
        let entry = Entry(url: url, tabID: tab.id, view: view)
        entry.lifetime = lifetime
        if pressed, let here = tab.url?.host, Domains.site(here) == Domains.site(host) { entry.pressedOn = Domains.site(here) }
        current = entry
        let pageBefore = tab.url, commitsBefore = tab.pageCommits, viewBefore = tab.webView
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { [weak entry, weak tab] in
            guard let entry, current === entry else { return }
            // Pressed, never opened, and the tab moved to another address without loading a new
            // page: the site switches pages with its own code. Its own links aren't loaded ahead
            // from now on (this run only).
            if let site = entry.pressedOn, let tab, tab.webView === viewBefore, tab.pageCommits == commitsBefore,
               tab.url != pageBefore { ownLinkSites.insert(site) }
            discard()
        }
    }

    private static let videoSites = ["youtube.com", "youtu.be", "youtube-nocookie.com", "twitch.tv", "vimeo.com",
                                     "dailymotion.com", "netflix.com", "primevideo.com", "disneyplus.com", "bbc.co.uk",
                                     "tiktok.com", "kick.com", "rumble.com", "hulu.com", "max.com", "nowtv.com"]
    static func isVideoSite(_ host: String) -> Bool {
        let h = host.lowercased()
        return videoSites.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    /// Preloads after the pointer has rested for a moment (cancelled if it moves away).
    /// How long the pointer rests on a bookmark, favourite or suggested site before it loads
    /// ahead: long enough that sweeping across them loads nothing, short enough that most
    /// clicks find the page already there (measured: shown in under 10 ms, against 130 to 430).
    static let restDelay: TimeInterval = 0.12

    static func preloadSoon(_ url: URL, for tab: BrowserTab?, delay: TimeInterval = 0.25) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak tab] in preload(url, for: tab) }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    static func cancelSoon() {
        pending?.cancel()
        pending = nil
    }

    /// The preloaded page for this address and tab, if there is one: it's handed over and no
    /// longer the preloader's.
    static func take(_ url: URL, for tab: BrowserTab) -> WKWebView? {
        guard let entry = current, entry.tabID == tab.id, !entry.failed,
              Date().timeIntervalSince(entry.started) < max(30, entry.lifetime),
              // Still the tab's own website data (its Orbit may have moved to another profile
              // since, and the page would have shown the other profile's sign-ins).
              sameStore(entry.view.configuration.websiteDataStore, tab.dataStore),
              same(entry.url, url) || (entry.view.url.map { same($0, url) } ?? false) else { return nil }
        current = nil
        taken = entry.blocked
        entry.view.navigationDelegate = nil
        entry.view.uiDelegate = nil
        WebKitExtras.setMuted(false, entry.view)
        entry.view.setAllMediaPlaybackSuspended(false)
        return entry.view
    }

    /// The same website data (the default, or the same profile's), however WebKit hands it back.
    private static func sameStore(_ a: WKWebsiteDataStore, _ b: WKWebsiteDataStore) -> Bool {
        a === b || (a.isPersistent && b.isPersistent && a.identifier == b.identifier)
    }

    private static var taken: [(String, URL)] = []

    /// What was blocked on the page just handed over (once).
    static func takeBlocked() -> [(String, URL)] {
        defer { taken = [] }
        return taken
    }

    fileprivate static func noteBlocked(_ identifier: String, url: URL, in view: WKWebView) {
        guard let entry = current, entry.view === view, entry.blocked.count < 1000 else { return }
        entry.blocked.append((identifier, url))
    }

    /// Sites seen switching pages with their own code (for this run of Ufolio only).
    private static var ownLinkSites: Set<String> = ["youtube.com", "twitch.tv"]   // known; others are learned
    static func handlesOwnLinks(_ host: String) -> Bool { ownLinkSites.contains(Domains.site(host)) }

    /// Words in an address that mean opening it does something (signs you out, unsubscribes…).
    static func hasSideEffects(_ url: URL) -> Bool {
        let text = (url.path + "?" + (url.query ?? "")).lowercased()
        let words = ["logout", "log-out", "log_out", "signout", "sign-out", "sign_out", "logoff", "log-off",
                     "unsubscribe", "delete", "remove", "cancel", "confirm", "action=", "token=", "/api/"]
        return words.contains { text.contains($0) }
    }

    /// True while this tab has a page loading ahead that was pressed on or picked (a suggestion,
    /// a favourite) in the last few seconds: resting on another link mustn't replace it.
    static func isBusy(for tab: BrowserTab?) -> Bool {
        guard let entry = current, let tab, entry.tabID == tab.id, !entry.failed else { return false }
        return entry.lifetime != 8 && Date().timeIntervalSince(entry.started) < 3
    }

    /// Its tab closed: nothing to hand it to.
    static func discard(forTab id: UUID) {
        if current?.tabID == id { discard() }
    }

    static func discard() {
        guard let entry = current else { return }
        current = nil
        entry.view.navigationDelegate = nil
        entry.view.uiDelegate = nil
        entry.view.stopLoading()
        WebKitExtras.close(entry.view)
    }

    private static func fail(_ view: WKWebView) {
        if current?.view === view { current?.failed = true; discard() }
    }

    /// Keeps a preloading page in its place: no pop-ups, downloads, dialogs or other apps.
    private final class Delegate: NSObject, WKNavigationDelegate, WKUIDelegate {
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                     decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
            let scheme = action.request.url?.scheme?.lowercased() ?? ""
            let ok = ["http", "https", "about", "blob", "data"].contains(scheme)
            if !ok, action.targetFrame?.isMainFrame ?? true { Preloader.fail(webView) }
            // JavaScript follows your settings exactly as in a tab (Settings, and a site set to block
            // all scripts in Force Field): a preloaded page used to run scripts regardless.
            let host = action.request.url?.host
            let siteOn = !(host.map(ContentBlocker.shared.isShieldsDown) ?? false)
            let blocked = siteOn && ShieldSettings.shared.effective(for: host).scripts == .blockAll
            preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript) && !blocked
            // The same auto-play rules as a tab: its video buffers while held paused here, and
            // starts the moment you open the page.
            if action.targetFrame?.isMainFrame ?? true {
                let rules = PerformanceCenter.shared.isEco ? (policy: 3, quirks: 0) : AutoplayPolicy.current.webKitPolicy
                WebKitExtras.setAutoplay(policy: rules.policy, quirks: rules.quirks, preferences)
            }
            decisionHandler(ok ? .allow : .cancel, preferences)
        }
        func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            if response.isForMainFrame, !response.canShowMIMEType {
                Preloader.fail(webView)   // a download: only ever started by you
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { Preloader.fail(webView) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { Preloader.fail(webView) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { Preloader.fail(webView) }
        func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                     completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            // A page asking for a password needs you there: leave it for the real visit.
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic
                || challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPDigest {
                Preloader.fail(webView)
                completionHandler(.cancelAuthenticationChallenge, nil)
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) { completionHandler() }
        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) { completionHandler(false) }
        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) { completionHandler(nil) }
        /// Blocked requests, kept for the tab's counter (WebKit's private delegate call, as in tabs).
        @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
        func blocked(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String,
                     performedAction action: NSObject, forURL url: URL) {
            guard action.responds(to: NSSelectorFromString("blockedLoad")),
                  (action.value(forKey: "blockedLoad") as? Bool) == true else { return }
            DispatchQueue.main.async { Preloader.noteBlocked(identifier, url: url, in: webView) }
        }
        /// Never the keychain from a preload (it could ask permission while you're typing).
        @objc(_webCryptoMasterKeyForWebView:)
        func webCryptoKey(_ webView: WKWebView) -> Data? { WebCryptoKey.key(privately: false) }
        @objc(_webCryptoMasterKeyForWebView:completionHandler:)
        func webCryptoKey(_ webView: WKWebView, completionHandler: @escaping (Data?) -> Void) {
            completionHandler(WebCryptoKey.key(privately: false))
        }
    }
}


#if UFOLIO_TESTS
/// UFOLIO_AUTOFILL_TEST=<address of a sign-in page>: loads it, fills it in and sends it, so the
/// offer to save can be checked (testing only).
enum AutofillTest {
    static func startIfAsked(in model: BrowserModel) {
        guard let address = ProcessInfo.processInfo.environment["UFOLIO_AUTOFILL_TEST"], let url = URL(string: address) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let tab = model.selectedTab else { return }
            tab.load(url)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            let fill = """
            for (const [sel, v] of [['#user', 'dan@example.com'], ['#pw', 'hunter2-test']]) {
              const el = document.querySelector(sel); el.value = v;
              el.dispatchEvent(new Event('input', { bubbles: true }));
            }
            document.querySelector('#go').click(); return 1;
            """
            _ = try? await tab.webView.callAsyncJavaScript(fill, contentWorld: .page)
            AutofillCenter.note("test: filled and clicked")
        }
    }
}

// MARK: - Force Field panel picture

/// Testing only (UFOLIO_SHIELD_SNAPSHOT=<png>, UFOLIO_SHIELD_URL=<page>): loads the page, then
/// draws the Force Field panel for it into a picture, and quits.
enum ShieldSnapshot {
    static func startIfAsked(in model: BrowserModel) {
        let env = ProcessInfo.processInfo.environment
        guard let out = env["UFOLIO_SHIELD_SNAPSHOT"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if let page = env["UFOLIO_SHIELD_URL"].flatMap(URL.init(string:)), let tab = model.selectedTab { tab.load(page) }
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            guard let tab = model.selectedTab else { NSApp.terminate(nil); return }
            FileHandle.standardError.write("snapshot: \(tab.url?.absoluteString ?? "-") blocked \(tab.blockedOnPage) ads \(tab.adsOnPage) trackers \(tab.trackersOnPage) sites \(tab.blockedSites.count)\n".data(using: .utf8)!)
            // UFOLIO_SNAPSHOT_VIEW=translate (with UFOLIO_SHIELD_URL a page in another language):
            // checks it's offered for translation, translates it, and prints a little of the result.
            if env["UFOLIO_SNAPSHOT_VIEW"] == "translate" {
                func say(_ s: String) { FileHandle.standardError.write("translate: \(s)\n".data(using: .utf8)!) }
                say("state \(tab.translation) language \(tab.pageLanguage.map { PageTranslator.name(of: $0) } ?? "-")")
                PageTranslator.shared.translate(tab)
                for _ in 0..<40 where tab.translation == .translating { try? await Task.sleep(nanoseconds: 500_000_000) }
                let sample = (try? await tab.webView.evaluateJavaScript("document.querySelector('h1, p')?.textContent.slice(0, 120)")) as? String
                say("state \(tab.translation) sample \(sample ?? "-")")
                NSApp.terminate(nil); return
            }
            // UFOLIO_SNAPSHOT_VIEW=settingstour: Settings in a real window, each pane in turn, its
            // window number printed so a picture can be taken from outside (glass and all).
            if env["UFOLIO_SNAPSHOT_VIEW"] == "settingstour" {
                let host = NSHostingView(rootView: SettingsView().hushDialogs(DialogHost.settings))
                let window = NSWindow(contentRect: NSRect(x: 200, y: 120, width: 960, height: 720),
                                      styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.isReleasedWhenClosed = false
                window.contentView = host
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                for pane in SettingsTab.allCases {
                    UserDefaults.standard.set(pane.rawValue, forKey: "settingsTab")
                    FileHandle.standardError.write("tour: \(pane.rawValue) \(pane.rawValue) window \(window.windowNumber)\n".data(using: .utf8)!)
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                }
                FileHandle.standardError.write("tour: end\n".data(using: .utf8)!)
                NSApp.terminate(nil); return
            }
            // UFOLIO_SNAPSHOT_VIEW: another view instead (start, appearance, spaces), for checking layouts.
            let root: AnyView
            switch env["UFOLIO_SNAPSHOT_VIEW"] {
            case "start": root = AnyView(StartPage(model: model).frame(width: Double(env["UFOLIO_SNAPSHOT_W"] ?? "") ?? 1440, height: Double(env["UFOLIO_SNAPSHOT_H"] ?? "") ?? 2000))
            case "appearance": root = AnyView(AppearanceSettings().frame(width: 700, height: 2400))
            case "spaces": root = AnyView(SpacesSettings().frame(width: 700, height: 900))
            case "burner": root = AnyView(BurnerMailPanel(model: model))
            case "setup": root = AnyView(SetupGuide(onDone: {}).frame(width: 1100, height: 700))
            case "downloads":
                Downloads.shared.showSample()
                root = AnyView(DownloadsListForTests())
            case "toolbarleft":
                model.sidebarOpen = env["UFOLIO_SNAPSHOT_SIDEBAR"] != nil
                root = AnyView(HStack(spacing: 8) {
                    GlassCluster {
                        SidebarButton(model: model).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { FileHandle.standardError.write("snapshot: sidebar width \($0)\n".data(using: .utf8)!) }
                        SpaceButton(model: model).onGeometryChange(for: CGFloat.self) { $0.size.width } action: { FileHandle.standardError.write("snapshot: orbit width \($0)\n".data(using: .utf8)!) }
                    }
                    GlassCluster { ToolbarIconButton(symbol: "chevron.left", help: "Back") {}; ToolbarIconButton(symbol: "chevron.right", help: "Forward") {} }
                }.padding(12).scaleEffect(4).frame(width: 640, height: 240))
            case "burnersample", "burneropen":
                BurnerMail.shared.showSample()
                root = AnyView(BurnerMailPanel(model: model, startExpanded: env["UFOLIO_SNAPSHOT_VIEW"] == "burneropen" ? "1" : nil))
            case "burnerlive":
                await BurnerMail.shared.create()
                FileHandle.standardError.write("burner: \(BurnerMail.shared.phase) \(BurnerMail.shared.account?.address ?? "-")\n".data(using: .utf8)!)
                root = AnyView(BurnerMailPanel(model: model))
            default: root = AnyView(ShieldsPanel(tab: tab, shieldsUp: env["UFOLIO_SHIELD_OFF"] == nil))
            }
            let host = NSHostingView(rootView: root)
            let appearance = NSAppearance(named: env["UFOLIO_SHIELD_LIGHT"] != nil ? .aqua : .darkAqua)
            host.appearance = appearance
            let size = host.fittingSize
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = appearance
            window.backgroundColor = .windowBackgroundColor
            host.wantsLayer = true
            host.layer?.backgroundColor = appearance?.name == .aqua ? NSColor(white: 0.96, alpha: 1).cgColor : NSColor(white: 0.16, alpha: 1).cgColor
            window.contentView = host
            window.orderFront(nil)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            }
            if env["UFOLIO_SNAPSHOT_VIEW"] == "burnerlive" {
                await BurnerMail.shared.refresh()
                FileHandle.standardError.write("burner: inbox \(BurnerMail.shared.messages.count) phase \(BurnerMail.shared.phase)\n".data(using: .utf8)!)
                await BurnerMail.shared.burn()
                FileHandle.standardError.write("burner: after burn \(BurnerMail.shared.account?.address ?? "none") \(BurnerMail.shared.phase)\n".data(using: .utf8)!)
            }
            NSApp.terminate(nil)
        }
    }
}

/// Testing only (UFOLIO_BG_TEST=<url>): opens the page in a background tab, waits ten seconds,
/// notes whether its video is playing (and with sound), then switches to it and checks again.
enum BackgroundPlayTest {
    static func startIfAsked(in model: BrowserModel) {
        guard let text = ProcessInfo.processInfo.environment["UFOLIO_BG_TEST"], let url = URL(string: text) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let tab = model.newTab(url: url, select: false)
            let check = "const v = Array.from(document.querySelectorAll('video')).find(v => v.offsetWidth > 0 || v.currentTime > 0); return v ? [v.currentTime, v.paused ? 1 : 0, v.muted ? 1 : 0] : null;"
            func report(_ label: String) async {
                let r = (try? await tab.webView.callAsyncJavaScript(check, contentWorld: .defaultClient)) as? [NSNumber]
                FileHandle.standardError.write("bgtest \(label): \(r.map { "time \($0[0]) paused \($0[1]) muted \($0[2])" } ?? "no video")\n".data(using: .utf8)!)
            }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await report("in background")
            model.selectedID = tab.id
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            await report("after switching to it")
            NSApp.terminate(nil)
        }
    }
}

/// Testing only (UFOLIO_PRESSURE_TEST=<tabs>): opens that many tabs (all loaded), then for two
/// minutes prints every few seconds how many are awake, asleep and holding kept pages, and the
/// app's memory, so a low-memory warning (memory_pressure -S -l warn|critical) can be watched
/// being handled; at the end it checks the tab in front still loads.
enum PressureTest {
    @MainActor static func startIfAsked(in model: BrowserModel) {
        guard let n = ProcessInfo.processInfo.environment["UFOLIO_PRESSURE_TEST"].flatMap(Int.init) else { return }
        let sites = ["https://en.wikipedia.org/wiki/Mars", "https://www.bbc.co.uk/news", "https://example.com/",
                     "https://github.com/apple", "https://news.ycombinator.com/", "https://www.theverge.com/",
                     "https://developer.apple.com/documentation", "https://en.wikipedia.org/wiki/Jupiter"].compactMap(URL.init(string:))
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            for i in 0..<n { model.newTab(url: sites[i % sites.count], select: true); try? await Task.sleep(nanoseconds: 700_000_000) }
            for t in model.tabs { t.lastActive = Date().addingTimeInterval(-600) }   // as if left a while ago
            model.selectedTab?.lastActive = Date()
            let start = Date()
            while Date().timeIntervalSince(start) < 120 {
                let awake = model.tabs.filter { !$0.isAsleep && $0.hasPageView }.count
                let asleep = model.tabs.filter(\.isAsleep).count
                var info = task_vm_info_data_t(); var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
                _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
                FileHandle.standardError.write("pressure: t \(Int(Date().timeIntervalSince(start))) s tabs \(model.tabs.count) awake \(awake) asleep \(asleep) footprint \(info.phys_footprint / 1_048_576) MB\n".data(using: .utf8)!)
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
            guard let tab = model.selectedTab else { NSApp.terminate(nil); return }
            tab.load(URL(string: "https://example.com/?after-pressure")!)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            FileHandle.standardError.write("pressure: front tab after: \(tab.url?.absoluteString ?? "-") loading \(tab.isLoading) crashed \(tab.crashed)\n".data(using: .utf8)!)
            NSApp.terminate(nil)
        }
    }
}

/// Testing only (UFOLIO_WINDOW_TEST=<rounds>): opens a Stealth window from the File menu, loads a
/// page in it, closes it, again and again; then prints how many windows, tabs and page views are
/// still alive (closed windows should leave nothing behind).
enum WindowTest {
    private static var started = false
    @MainActor static func startIfAsked() {
        guard !started, let rounds = ProcessInfo.processInfo.environment["UFOLIO_WINDOW_TEST"].flatMap(Int.init) else { return }
        started = true
        func item(_ title: String, in menu: NSMenu?) -> (NSMenu, Int)? {
            guard let menu else { return nil }
            for (i, entry) in menu.items.enumerated() {
                if entry.title == title { return (menu, i) }
                if let found = item(title, in: entry.submenu) { return found }
            }
            return nil
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            let before = LiveCount.now
            for round in 1...rounds {
                guard let (menu, index) = item("New Stealth Window", in: NSApp.mainMenu) else { break }
                menu.performActionForItem(at: index)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                let model = BrowserModel.all.allObjects.first { $0.isPrivate }
                model?.selectedTab?.load(URL(string: round % 2 == 0 ? "https://example.com/" : "https://en.wikipedia.org/wiki/Mars")!)
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                model?.window?.performClose(nil)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            let after = LiveCount.now
            let models = BrowserModel.all.allObjects
            FileHandle.standardError.write("window: before windows \(before.windows) tabs \(before.tabs) webViews \(before.webViews); after \(rounds) rounds windows \(after.windows) tabs \(after.tabs) webViews \(after.webViews); models \(models.count) (private \(models.filter(\.isPrivate).count))\n".data(using: .utf8)!)
            if ProcessInfo.processInfo.environment["UFOLIO_CHAOS_HOLD"] == nil { NSApp.terminate(nil) }
        }
    }
}

/// Testing only (UFOLIO_SWITCH_TEST=<n tabs>): opens n tabs (two of them loaded), then switches
/// between the loaded two 30 times, timing each switch until the window has redrawn.
enum SwitchTest {
    static func startIfAsked(in model: BrowserModel) {
        guard let text = ProcessInfo.processInfo.environment["UFOLIO_SWITCH_TEST"], let count = Int(text) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let a = model.newTab(url: URL(string: "https://en.wikipedia.org/wiki/Mars")!, select: true)
            let b = model.newTab(url: URL(string: "https://www.bbc.co.uk/news")!, select: true)
            for i in 0..<max(0, count - 2) { model.openAll([URL(string: "https://example.com/?\(i)")!]) }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            var times: [Double] = []
            for i in 0..<30 {
                let target = i.isMultiple(of: 2) ? a : b
                let start = CACurrentMediaTime()
                model.selectedID = target.id
                model.window?.contentView?.layoutSubtreeIfNeeded()
                model.window?.displayIfNeeded()
                times.append((CACurrentMediaTime() - start) * 1000)
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            let sorted = times.sorted()
            FileHandle.standardError.write("switch: median \(String(format: "%.1f", sorted[15])) ms, worst \(String(format: "%.1f", sorted.last!)) ms (\(model.tabs.count) tabs)\n".data(using: .utf8)!)
            NSApp.terminate(nil)
        }
    }
}

/// Testing only (UFOLIO_CHAOS=<seconds>): random rapid actions (open, close, switch, sleep,
/// wake, previews, Split View, Back/Forward, reload, pointing at tabs, pinning) to shake out crashes,
/// hangs and leaks. Prints what it did, the window's longest stalls and what's left alive.
enum ChaosTest {
    static let on = ProcessInfo.processInfo.environment["UFOLIO_CHAOS"] != nil || ProcessInfo.processInfo.environment["UFOLIO_FEATURE_TEST"] != nil || ProcessInfo.processInfo.environment["UFOLIO_EXTENSION_TEST"] != nil
    /// Every tab made during the test (weakly), to describe any that outlive being closed.
    static let everyTab = NSHashTable<BrowserTab>.weakObjects()
    static let previewTabs = NSHashTable<BrowserTab>.weakObjects()

    static func startIfAsked(in model: BrowserModel) {
        guard let text = ProcessInfo.processInfo.environment["UFOLIO_CHAOS"], let seconds = Double(text) else { return }
        let sites = ["https://en.wikipedia.org/wiki/Mars", "https://www.bbc.co.uk/news", "https://example.com",
                     "https://github.com/apple", "https://news.ycombinator.com", "https://www.theverge.com",
                     "https://developer.apple.com/documentation", "https://www.youtube.com"].compactMap(URL.init(string:))
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            LagMonitor.start()
            var rng = SystemRandomNumberGenerator()
            var counts: [String: Int] = [:]
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                let tabs = model.tabs
                let any = tabs.randomElement(using: &rng)
                var action = Int.random(in: 0..<15, using: &rng)
                // UFOLIO_CHAOS_SKIP=preview,split,sleep,point: leave those actions out (to narrow a problem down).
                let skip = ProcessInfo.processInfo.environment["UFOLIO_CHAOS_SKIP"] ?? ""
                if (skip.contains("preview") && (action == 7 || action == 8)) || (skip.contains("split") && action == 9)
                    || (skip.contains("sleep") && action == 5) || (skip.contains("point") && action == 6) { action = 3 }
                switch action {
                case 0, 1: model.newTab(url: sites.randomElement(using: &rng), select: Bool.random(using: &rng)); counts["open", default: 0] += 1
                case 2: if tabs.count > 2, let t = any { model.close(t) }; counts["close", default: 0] += 1
                case 3, 4: if let t = any { model.selectedID = t.id }; counts["switch", default: 0] += 1
                case 5: if let t = any, t !== model.selectedTab { t.sleep(force: true) }; counts["sleep", default: 0] += 1
                case 6: if let t = any { model.pointerOverTab(t, true) }; counts["point", default: 0] += 1
                case 7: if let from = model.selectedTab { model.showPreview(sites.randomElement(using: &rng)!, from: from) }; counts["preview", default: 0] += 1
                case 8: model.closePreview(); counts["closePreview", default: 0] += 1
                case 9: if model.splitPair == nil, let t = any, t !== model.selectedTab { model.openSplit(with: t) } else { model.closeSplit() }; counts["split", default: 0] += 1
                case 10: model.selectedTab?.goBack(); counts["back", default: 0] += 1
                case 11: model.selectedTab?.goForward(); counts["forward", default: 0] += 1
                case 12: model.selectedTab?.reload(); counts["reload", default: 0] += 1
                case 14: if let t = any { model.togglePin(t) }; counts["pin", default: 0] += 1
                default: model.selectedTab?.load(sites.randomElement(using: &rng)!); counts["navigate", default: 0] += 1
                }
                try? await Task.sleep(nanoseconds: UInt64.random(in: 20_000_000...350_000_000, using: &rng))
            }
            model.closePreview(); model.closeSplit()
            let keep = model.selectedTab
            for t in model.tabs where t !== keep { model.close(t, remember: false) }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            let c = LiveCount.now
            let done = counts.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            FileHandle.standardError.write("chaos: \(done)\nchaos: \(LagMonitor.summary)\nchaos: left alive after 8 s: tabs \(c.tabs), webViews \(c.webViews)\n".data(using: .utf8)!)
            try? await Task.sleep(nanoseconds: 32_000_000_000)
            let later = LiveCount.now
            FileHandle.standardError.write("chaos: after 40 s: tabs \(later.tabs), webViews \(later.webViews), in list \(model.tabs.count), preview \(model.preview != nil)\n".data(using: .utf8)!)
            for t in everyTab.allObjects where !model.tabs.contains(where: { $0 === t }) {
                let blockers = (t.hasPageView ? (t.webView as? HushWebView)?.ignoresBlockers : nil) ?? false
                FileHandle.standardError.write("chaos: survivor \(t.url?.absoluteString ?? "-") asleep \(t.isAsleep) pageView \(t.hasPageView) previewFlag \(blockers) wasPreview \(previewTabs.contains(t)) inWindow \(t.hasPageView && t.webView.window != nil) model \(t.model != nil) at \(Unmanaged.passUnretained(t).toOpaque())\n".data(using: .utf8)!)
            }
            // Then use the window a little (a new tab, a preview, back again): SwiftUI lets go of
            // old views' values when it next redraws them, so this tells a late release from a leak.
            if let first = model.tabs.first {
                let extra = model.newTab(select: true)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                model.showPreview(URL(string: "https://example.com/")!, from: extra)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                model.closePreview()
                model.selectedID = first.id
                model.close(extra, remember: false)
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                let used = LiveCount.now
                FileHandle.standardError.write("chaos: after using the window: tabs \(used.tabs), webViews \(used.webViews)\n".data(using: .utf8)!)
            }
            // UFOLIO_CHAOS_HOLD=<seconds>: stay open afterwards (to inspect with heap/leaks).
            if let hold = ProcessInfo.processInfo.environment["UFOLIO_CHAOS_HOLD"].flatMap(Double.init) {
                try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            }
            NSApp.terminate(nil)
        }
    }
}

/// Testing only (UFOLIO_EVAL_URL=<page>, UFOLIO_EVAL_JS=<script returning a value>): loads the
/// page, waits, prints what the script returns, and quits.
enum EvalTest {
    private static var started = false
    static func startIfAsked(in model: BrowserModel) {
        let env = ProcessInfo.processInfo.environment
        guard !started, let address = env["UFOLIO_EVAL_URL"], let js = env["UFOLIO_EVAL_JS"] else { return }
        started = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            // UFOLIO_EVAL_TAB=<n>: switch to the n-th tab first (a tab restored from last time, say).
            if let n = env["UFOLIO_EVAL_TAB"].flatMap(Int.init), model.tabs.indices.contains(n) { model.selectedID = model.tabs[n].id }
            guard let tab = model.selectedTab else { return }
            // "current": leave the tab as it is (a restored session, say).
            if address != "current", let url = URL(string: address) { tab.load(url) }
            // UFOLIO_EVAL_WAIT: seconds to wait before running the script (6 by default).
            let wait = env["UFOLIO_EVAL_WAIT"].flatMap(Double.init) ?? 6
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            let value = try? await tab.webView.callAsyncJavaScript(js, contentWorld: .page)
            FileHandle.standardError.write("eval: \(value.map { "\($0)" } ?? "nil")\n".data(using: .utf8)!)
            NSApp.terminate(nil)
        }
    }
}

/// Testing only (UFOLIO_LAUNCH_TIME set): prints how long after the process started its first
/// window appeared, and when the next frame was drawn.
enum LaunchTimer {
    private static var done = false
    static let on = ProcessInfo.processInfo.environment["UFOLIO_LAUNCH_TIME"] != nil
    /// A step of launching, with the time since the process started (testing only).
    static func mark(_ step: String) {
        guard on else { return }
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1e6
        FileHandle.standardError.write("launch: \(step) \(Int((Date().timeIntervalSince1970 - started) * 1000)) ms\n".data(using: .utf8)!)
    }
    static func windowAppeared() {
        guard !done, ProcessInfo.processInfo.environment["UFOLIO_LAUNCH_TIME"] != nil else { return }
        done = true
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_un.__p_starttime
        let started = Double(start.tv_sec) + Double(start.tv_usec) / 1e6
        let ms = { Int((Date().timeIntervalSince1970 - started) * 1000) }
        FileHandle.standardError.write("launch: window \(ms()) ms\n".data(using: .utf8)!)
        DispatchQueue.main.async { FileHandle.standardError.write("launch: first frame \(ms()) ms\n".data(using: .utf8)!) }
    }
}
#else
enum AutofillTest { static func startIfAsked(in model: BrowserModel) {} }
enum ShieldSnapshot { static func startIfAsked(in model: BrowserModel) {} }
enum BackgroundPlayTest { static func startIfAsked(in model: BrowserModel) {} }
enum SwitchTest { static func startIfAsked(in model: BrowserModel) {} }
enum WindowTest { @MainActor static func startIfAsked() {} }
enum PressureTest { @MainActor static func startIfAsked(in model: BrowserModel) {} }
enum ChaosTest {
    static let on = false
    static let everyTab = NSHashTable<BrowserTab>.weakObjects()
    static let previewTabs = NSHashTable<BrowserTab>.weakObjects()
    static func startIfAsked(in model: BrowserModel) {}
}
enum EvalTest { static func startIfAsked(in model: BrowserModel) {} }
enum LaunchTimer {
    static func mark(_ step: String) {}
    static func windowAppeared() {}
}
#endif
