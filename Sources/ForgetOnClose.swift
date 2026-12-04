import AppKit
import WebKit

/// "Forget me when I close this site": once a site's last tab closes (or moves on to another
/// site), its cookies and website data are cleared, so you're signed out next time. On for every
/// site from Settings › Force Field, or for single sites from the Force Field panel. Sites kept in
/// the Cookie auto-cleaner are left alone. History, bookmarks and passwords aren't touched.
/// Stealth windows need none of this: everything in them is forgotten when they close.
enum ForgetOnClose {
    /// The sites open at the last look, in normal windows: "profile|site" → (site, profile).
    private static var lastOpen: [String: (site: String, profile: UUID?)] = [:]
    private static var pending: DispatchWorkItem?
    /// Sites still open when Ufolio quit: they count as closed, and are cleared at the next launch.
    private static let quitKey = "forgetOnClose.atQuit"

    /// At launch, before any page loads: clears the sites left open at the last quit, then
    /// watches for Ufolio quitting.
    static func start() {
        if let left = UserDefaults.standard.stringArray(forKey: quitKey) {
            UserDefaults.standard.removeObject(forKey: quitKey)
            for entry in left {
                let parts = entry.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                clear(parts[1], profile: UUID(uuidString: parts[0]))
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            let open = openSites().values.filter { shouldForget($0.site) }
            guard !open.isEmpty else { return }
            UserDefaults.standard.set(open.map { "\($0.profile?.uuidString ?? "default")|\($0.site)" }, forKey: quitKey)
        }
    }

    /// A tab closed, or a page moved to another site: looks again once things settle (a page
    /// passing through a sign-in site and back mustn't lose its sign-in on the way).
    static func noteChange() {
        // What's open now is noted straight away: a site opened and closed again within the
        // pause below used to be missed altogether, and kept its cookies.
        for (key, value) in openSites() { lastOpen[key] = value }
        pending?.cancel()
        let work = DispatchWorkItem { check() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    private static func check() {
        let now = openSites()
        let closed = lastOpen.filter { now[$0.key] == nil }.map(\.value)
        lastOpen = now
        for (site, profile) in closed where shouldForget(site) { clear(site, profile: profile) }
    }

    /// Every web page open in a normal window (sleeping tabs and link previews included).
    private static func openSites() -> [String: (site: String, profile: UUID?)] {
        var result: [String: (site: String, profile: UUID?)] = [:]
        func add(_ url: URL?, _ profile: UUID?) {
            guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { return }
            let site = Domains.site(host)
            guard !site.isEmpty else { return }
            result["\(profile?.uuidString ?? "default")|\(site)"] = (site, profile)
        }
        for model in BrowserModel.all.allObjects where !model.isPrivate {
            for tab in model.tabs { add(tab.url, tab.profileID) }
            if let preview = model.preview { add(preview.url, model.profileID) }
        }
        return result
    }

    static func shouldForget(_ site: String) -> Bool {
        ShieldSettings.shared.effective(for: site).forgetOnClose && !CookieCleaner.kept.contains(site)
    }

    /// The site's cookies and website data in that profile, and anything of it kept in memory.
    private static func clear(_ site: String, profile: UUID?) {
        Preloader.discard()
        for browser in BrowserModel.all.allObjects where !browser.isPrivate {
            browser.tabs.forEach { $0.forgetParkedPages(site: site) }
            // And the earlier pages WebKit keeps whole for an instant Back: going Back to the site
            // in another tab put you straight back on its signed-in page (it loads again now).
            browser.tabs.filter(\.hasPageView).forEach { WebKitExtras.clearBackForwardCache($0.webView) }
        }
        let store = SpaceStore.shared.dataStore(forProfile: profile)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.fetchDataRecords(ofTypes: types) { records in
            let matching = records.filter { Domains.site($0.displayName) == site }
            guard !matching.isEmpty else { return }
            store.removeData(ofTypes: types, for: matching) {}
            Speed.releaseCachedProcesses()   // closed tabs' cached pages of it, still signed in
        }
    }
}
