import Foundation
import Network
import WebKit

// Project Skywalker: the web at your fingertips, so fast it feels instant.

/// The servers a site's pages fetch their files from (pictures, scripts, video) get their
/// connections opened the moment you head to the site, alongside the page itself, instead of one
/// by one as the page asks for them. Facebook, X and Reddit are known from the start; any other
/// site is learned on your first visit (the outside servers its page used in its first seconds).
/// A connection is a look-up and a secure handshake: nothing is downloaded, and never to an ad or
/// tracking server.
enum OriginWarmup {
    static let enabled = Speed.enabled && ProcessInfo.processInfo.environment["UFOLIO_ORIGINS_OFF"] == nil

    /// Known from the start: the servers these sites' pages always use.
    private static let known: [String: [String]] = [
        "facebook.com": ["https://static.xx.fbcdn.net", "https://scontent.xx.fbcdn.net", "https://video.xx.fbcdn.net"],
        "x.com": ["https://abs.twimg.com", "https://api.x.com", "https://pbs.twimg.com", "https://video.twimg.com"],
        "twitter.com": ["https://abs.twimg.com", "https://api.x.com", "https://pbs.twimg.com", "https://video.twimg.com"],
        "reddit.com": ["https://www.redditstatic.com", "https://styles.redditmedia.com", "https://preview.redd.it",
                       "https://i.redd.it", "https://external-preview.redd.it", "https://v.redd.it"],
    ]
    private static let storeKey = "skywalker.origins"
    private static let maxSites = 300
    private static let perSite = 6
    /// Learned per site, newest last (the oldest go first past the limit).
    private static var learned: [String: [String]] = (UserDefaults.standard.dictionary(forKey: storeKey) as? [String: [String]] ?? [:])
        .reduce(into: [:]) { kept, entry in
            let ok = entry.value.filter { URL(string: $0)?.host.map { isContentServer($0, on: entry.key) } ?? false }
            if !ok.isEmpty { kept[entry.key] = ok }
        }
    private static var order: [String] = Array(learned.keys)
    /// Sites already looked at since launch: each is learned (or refreshed) once per run at most.
    private static var checked: Set<String> = []
    private static var saveWork: DispatchWorkItem?

    /// Opens the connections a page on this site is about to need, through this web view (its
    /// profile, or a Stealth window's own). Stealth windows use only the built-in list.
    static func warm(_ url: URL?, in webView: WKWebView?, privately: Bool = false) {
        guard enabled, Live.isOn("headStart", host: url?.host), let host = url?.host, let webView else { return }
        let site = Domains.site(host)
        var origins = known[site] ?? []
        if !privately { origins += (learned[site] ?? []).filter { !origins.contains($0) } }
        for origin in origins.prefix(8) { Speed.preconnect(URL(string: origin), in: webView, related: false) }
    }

    /// After a page has loaded: notes the outside servers it used in its first few seconds.
    @MainActor static func learn(from webView: WKWebView, url: URL) {
        guard enabled, let host = url.host, url.scheme == "https" else { return }
        let site = Domains.site(host)
        guard !site.isEmpty, known[site] == nil, checked.insert(site).inserted else { return }
        // In Ufolio's own script world: the page can't see or change this.
        let script = """
        const here = location.origin, seen = new Map();
        for (const e of performance.getEntriesByType('resource')) {
          if (e.startTime > 4000) continue;
          let o; try { o = new URL(e.name).origin; } catch (_) { continue; }
          if (o === here || !o.startsWith('https://')) continue;
          const s = seen.get(o) || [0, e.startTime]; s[0] += 1; seen.set(o, s);
        }
        return [...seen.entries()].filter(x => x[1][0] >= 2)
          .sort((a, b) => b[1][0] - a[1][0] || a[1][1] - b[1][1]).slice(0, 12).map(x => x[0]);
        """
        Task { @MainActor in
            guard let found = (try? await webView.callAsyncJavaScript(script, contentWorld: .defaultClient)) as? [String] else { return }
            let keep = found.filter { URL(string: $0)?.host.map { isContentServer($0, on: site) } ?? false }
            remember(site, Array(keep.prefix(perSite)))
        }
    }

    /// Only servers that deliver the page's own pictures, scripts and video: never one that's
    /// blocked, a known tracking company's, or named like an ad, analytics or consent server
    /// (some get past the blocker, and a connection made ahead would tell them you're coming).
    /// Servers used for a single request (a tracking ping, typically) were already left out.
    static func isContentServer(_ host: String, on page: String) -> Bool {
        let host = host.lowercased()
        if BuiltInRules.isBlocked(host) || TorrentTools.isAdNetwork(host) { return false }
        let site = Domains.site(host)
        if TrackerCompanies.owner(of: site) != site { return false }
        // The big search and social sites on someone else's page are there for ads, sign-in
        // buttons or tracking, not the page's own content.
        if site != page, bigWatchers.contains(site) { return false }
        if adWords.contains(where: { host.contains($0) }) { return false }
        return host.split(whereSeparator: { $0 == "." || $0 == "-" }).allSatisfy { !adLabels.contains(String($0)) }
    }
    private static let bigWatchers: Set<String> = ["google.com", "facebook.com", "facebook.net", "x.com", "twitter.com",
        "linkedin.com", "tiktok.com", "instagram.com", "pinterest.com", "amazon.com", "microsoft.com", "bing.com", "yahoo.com"]
    private static let adLabels: Set<String> = ["ad", "ads", "adserver", "adservice", "adsystem", "metrics", "smetrics", "securemetrics",
        "analytics", "stats", "stat", "track", "tracker", "tracking", "pixel", "beacon", "telemetry", "tag", "tags",
        "collect", "collector", "log", "logs", "logging", "consent", "cmp", "privacy", "survey", "insights"]
    private static let adWords = ["doubleclick", "googletag", "googlesyndication", "adnxs", "cookielaw", "onetrust", "btloader",
        "concert.io", "ad-delivery", "adsafe", "taboola", "outbrain", "criteo", "quantserve", "scorecardresearch", "hotjar", "segment."]

    private static func remember(_ site: String, _ origins: [String]) {
        if origins.isEmpty { if learned.removeValue(forKey: site) != nil { order.removeAll { $0 == site }; saveSoon() }; return }
        guard learned[site] != origins else { return }
        learned[site] = origins
        order.removeAll { $0 == site }
        order.append(site)
        while order.count > maxSites { learned[order.removeFirst()] = nil }
        saveSoon()
    }

    /// Clear History and Forget This Site take these notes too (they show which sites you visit).
    /// The site launch warmup would load first goes as well (it used to load a forgotten site
    /// again at the next launch, setting its cookies straight back).
    static func forgetAll() { learned = [:]; order = []; checked = []; saveSoon(); LaunchWarmup.forget(site: nil) }
    static func forget(site: String) {
        LaunchWarmup.forget(site: site)
        guard learned.removeValue(forKey: site) != nil else { return }
        order.removeAll { $0 == site }
        saveSoon()
    }

    private static func saveSoon() {
        saveWork?.cancel()
        let work = DispatchWorkItem { UserDefaults.standard.set(learned, forKey: storeKey) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }
}

/// Head Start at launch: the site you're most likely to open first is loading before you click it.
/// Ufolio learns this from use: the first site you open each time you start it (recent days count
/// most, and so does the time of day: your morning news, your evening streaming), then the sites
/// you visit most. On a fast connection the first start page after launch loads the top one (kept
/// three minutes while the start page waits, let go at once if you go somewhere else), connects to
/// the next few, and quietly fills the cache for the two after it, one at a time. Not on a metered
/// or Low Data connection, in Low Power Mode, or with Head Start off.
enum LaunchWarmup {
    /// The first site opened in each of the last launches: [url, when, hour of day], newest last.
    private static let picksKey = "skywalker.firstPicks"
    private static let oldKey = "skywalker.firstSite"   // the single site kept before 0.54
    private static let maxPicks = 40
    private static var noted = false
    private static var started = false
    private static let off = ProcessInfo.processInfo.environment["UFOLIO_WARMUP_OFF"] != nil

    private struct Pick { let url: URL; let when: Date; let hour: Int }

    private static var picks: [Pick] {
        get {
            var list = (UserDefaults.standard.array(forKey: picksKey) as? [[String: Any]] ?? []).compactMap { d -> Pick? in
                guard let text = d["u"] as? String, let url = URL(string: text), let t = d["t"] as? Double else { return nil }
                return Pick(url: url, when: Date(timeIntervalSince1970: t), hour: d["h"] as? Int ?? 12)
            }
            if list.isEmpty, let old = UserDefaults.standard.string(forKey: oldKey).flatMap(URL.init(string:)) {
                list = [Pick(url: old, when: Date(), hour: Calendar.current.component(.hour, from: Date()))]
            }
            return list
        }
        set {
            UserDefaults.standard.set(newValue.suffix(maxPicks).map { ["u": $0.url.absoluteString, "t": $0.when.timeIntervalSince1970, "h": $0.hour] },
                                      forKey: picksKey)
            UserDefaults.standard.removeObject(forKey: oldKey)
        }
    }

    /// The first page opened from a bookmark, favourite or suggestion since launch.
    static func noteOpen(_ url: URL, privately: Bool) {
        guard !noted, !privately, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        noted = true
        Task { @MainActor in CacheWarmer.stop() }   // you're browsing now: the network is yours
        picks.append(Pick(url: url, when: Date(), hour: Calendar.current.component(.hour, from: Date())))
    }

    /// Forgets what was learned: all of it (Clear History), or one site's (Forget This Site).
    static func forget(site: String?) {
        guard let site else {
            UserDefaults.standard.removeObject(forKey: picksKey)
            UserDefaults.standard.removeObject(forKey: oldKey)
            return
        }
        picks = picks.filter { Domains.site($0.url.host ?? "") != site }
    }

    /// The sites you're most likely to open first, best first (one address per site).
    static func likelySites(in model: BrowserModel) -> [URL] {
        let now = Date(), hour = Calendar.current.component(.hour, from: now)
        var score: [String: Double] = [:], address: [String: URL] = [:]
        func add(_ url: URL, _ points: Double) {
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { return }
            let site = Domains.site(host)
            score[site, default: 0] += points
            if address[site] == nil { address[site] = url }
        }
        // First picks: newer ones count more (half as much after about a week), and ones made
        // around this time of day count half as much again.
        for pick in picks.reversed() {
            let days = max(0, now.timeIntervalSince(pick.when) / 86_400)
            let recency = pow(0.5, days / 7)
            let gap = abs(pick.hour - hour), hours = min(gap, 24 - gap)
            add(pick.url, 3 * recency * (hours <= 2 ? 1.5 : 1))
        }
        // Then the sites you visit most, and your favourites, in that order.
        for (i, site) in model.history.frequentSites(limit: 8).enumerated() { add(site.url, 1.2 / Double(i + 2)) }
        for (i, mark) in model.bookmarks.items(in: nil).prefix(8).enumerated() { add(mark.url, 0.6 / Double(i + 2)) }
        return score.sorted { $0.value > $1.value }.compactMap { address[$0.key] }
    }

    /// The first start page since launch: load the likely first site, if the connection is fast.
    static func startIfFast(in model: BrowserModel) {
        guard !started, !off, !model.isPrivate, Preloader.enabled, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        started = true
        let likely = likelySites(in: model)
        guard let target = likely.first else { return }
        onFastConnection {
            // Still on the start page: a click elsewhere already went somewhere.
            guard let tab = model.selectedTab, tab.url == nil, !noted else { return }
            Preloader.preload(target, for: tab, lifetime: 180)
            // The next few get their connections ready (a look-up and a handshake each)...
            for url in likely.dropFirst().prefix(5) { Speed.preconnect(url, in: tab.webView) }
            // ...and the two after the top one, then your favourites, fill the cache a few
            // seconds on, so the launch itself isn't slowed: each opens from the cache when you
            // click it. One page at a time, each let go once loaded; they stop as soon as you
            // open something.
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                // (Not during a new Ufolio's setup guide: that's filling the cache with popular sites.)
                guard !noted, Prefs.bool(Prefs.hasOnboarded) else { return }
                CacheWarmer.warm(warmList(likely, favourites: model.bookmarks.items(in: nil).prefix(8).map(\.url)), store: tab.dataStore)
            }
        }
    }

    /// What fills the cache after launch: the two likeliest sites after the one already loading,
    /// then your favourites, each site once, at most eight.
    static func warmList(_ likely: [URL], favourites: [URL]) -> [URL] {
        var seen = Set(likely.prefix(1).compactMap { $0.host.map(Domains.site) })
        return (Array(likely.dropFirst().prefix(2)) + favourites).filter { url in
            guard let host = url.host else { return false }
            return seen.insert(Domains.site(host)).inserted
        }.prefix(8).map { $0 }
    }

    /// Runs `work` on the main thread if the connection is fast and unmetered.
    static func onFastConnection(_ work: @escaping () -> Void) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            monitor.cancel()
            guard path.status == .satisfied, !path.isExpensive, !path.isConstrained else { return }
            DispatchQueue.main.async(execute: work)
        }
        monitor.start(queue: .global(qos: .utility))
    }
}

/// A new Ufolio has nothing to learn from yet, so while you go through the setup guide the most
/// popular sites are fetched once into the cache (and connected to), and the start page then has
/// Google loading by the time you finish. Only the first time Ufolio is set up, only on a fast
/// unmetered connection, never in Low Power Mode or with Head Start off.
enum PopularStart {
    static func sites() -> [URL] {
        let amazon: String
        switch Locale.current.region?.identifier ?? "US" {
        case "GB", "IE": amazon = "www.amazon.co.uk"
        case "DE", "AT": amazon = "www.amazon.de"
        case "FR": amazon = "www.amazon.fr"
        case "IT": amazon = "www.amazon.it"
        case "ES": amazon = "www.amazon.es"
        case "CA": amazon = "www.amazon.ca"
        case "AU": amazon = "www.amazon.com.au"
        case "JP": amazon = "www.amazon.co.jp"
        case "IN": amazon = "www.amazon.in"
        default: amazon = "www.amazon.com"
        }
        // PushQuick can change the list (hosts only, at most ten).
        if let pushed = LivePack.shared.lists?.warmSites, !pushed.isEmpty {
            return pushed.prefix(10).compactMap { host in
                host.contains("/") || host.contains(":") ? nil : URL(string: "https://\(host)/")
            }
        }
        return ["www.google.com", "www.youtube.com", "chatgpt.com", amazon, "www.facebook.com", "www.reddit.com"]
            .compactMap { URL(string: "https://\($0)/") }
    }

    private static var started = false

    /// The setup guide has appeared for a brand-new Ufolio.
    static func setupBegan(in model: BrowserModel) {
        guard !started, !Prefs.bool(Prefs.hasOnboarded), !model.isPrivate, Preloader.enabled,
              !ProcessInfo.processInfo.isLowPowerModeEnabled, ProcessInfo.processInfo.environment["UFOLIO_WARMUP_OFF"] == nil else { return }
        started = true
        LaunchWarmup.onFastConnection {
            guard let tab = model.selectedTab else { return }
            for url in sites() { Speed.preconnect(url, in: tab.webView) }
            Task { @MainActor in CacheWarmer.warm(sites(), store: tab.dataStore) }
        }
    }

    /// The setup guide has finished: the most likely first site starts loading for real.
    static func setupFinished(in model: BrowserModel) {
        guard started, Preloader.enabled, let tab = model.selectedTab, tab.url == nil,
              let first = LaunchWarmup.likelySites(in: model).first ?? sites().first else { return }
        Preloader.preload(first, for: tab, lifetime: 180)
    }
}

/// Loads pages out of sight, one at a time, only so their files land in the cache (and their
/// connections are open); each page is let go as soon as it has loaded, or after 8 seconds, so
/// at most one extra page is ever in memory. Muted, no pop-ups, downloads or dialogs, with your
/// blocking rules and script settings applied, as for any page.
@MainActor
final class CacheWarmer: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static var current: CacheWarmer?
    private var queue: [URL]
    private let store: WKWebsiteDataStore
    private var view: WKWebView?
    private var timeout: DispatchWorkItem?

    private init(_ urls: [URL], store: WKWebsiteDataStore) {
        queue = urls
        self.store = store
    }

    static func warm(_ urls: [URL], store: WKWebsiteDataStore) {
        guard Live.isOn("headStart") else { return }
        let wanted = urls.filter { url in
            guard let host = url.host else { return false }
            return !BuiltInRules.isBlocked(host) && !Preloader.hasSideEffects(url)
        }
        guard Preloader.enabled, !wanted.isEmpty, store.isPersistent else { return }
        stop()
        let warmer = CacheWarmer(wanted, store: store)
        current = warmer
        warmer.next()
    }

    /// Stops at once (you started browsing, or memory is short).
    static func stop() {
        current?.finishPage()
        current?.queue = []
        current = nil
    }

    private func next() {
        finishPage()
        guard Self.current === self, Preloader.enabled, !queue.isEmpty else { Self.current = nil; return }
        let url = queue.removeFirst()
        let config = BrowserTab.makeConfiguration(privately: false, store: store)
        let page = HushWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
        page.navigationDelegate = self
        page.uiDelegate = self
        ContentBlocker.shared.attach(config.userContentController)
        ContentBlocker.shared.update(config.userContentController, forHost: url.host)
        WebKitExtras.setMuted(true, page)
        page.setAllMediaPlaybackSuspended(true)
        view = page
        page.load(URLRequest(url: url))
        let work = DispatchWorkItem { [weak self] in self?.next() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    private func finishPage() {
        timeout?.cancel()
        timeout = nil
        guard let page = view else { return }
        view = nil
        page.navigationDelegate = nil
        page.uiDelegate = nil
        page.stopLoading()
        WebKitExtras.close(page)
    }

    // Loaded: a moment for the files it asks for straight after, then on to the next.
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === view else { return }
        timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.next() }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { if webView === view { next() } }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { if webView === view { next() } }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { if webView === view { next() } }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        let scheme = action.request.url?.scheme?.lowercased() ?? ""
        let host = action.request.url?.host
        let siteOn = !(host.map(ContentBlocker.shared.isShieldsDown) ?? false)
        let blocked = siteOn && ShieldSettings.shared.effective(for: host).scripts == .blockAll
        preferences.allowsContentJavaScript = Prefs.bool(Prefs.javaScript) && !blocked
        decisionHandler(["http", "https", "about", "blob", "data"].contains(scheme) ? .allow : .cancel, preferences)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && !response.canShowMIMEType ? .cancel : .allow)   // never a download
    }
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest {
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
}

/// Whether the Mac's connection is metered: Low Data Mode is on, or it's a phone's hotspot (or
/// another connection macOS marks as expensive). Watched for the whole session, cheaply.
enum Connection {
    private static let lock = NSLock()
    private static var metered = false
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let now = path.isExpensive || path.isConstrained
            lock.withLock { metered = now }
        }
        monitor.start(queue: .global(qos: .utility))
        return monitor
    }()
    static var isMetered: Bool {
        _ = monitor   // starts watching on first use
        return lock.withLock { metered }
    }
}
