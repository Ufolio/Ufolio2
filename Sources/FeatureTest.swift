import AppKit
import WebKit

#if UFOLIO_TESTS
/// UFOLIO_FEATURE_TEST=<seconds> (testing only): uses downloads, extensions, Translate, Cloak,
/// Sync, Orbits, the find bar, Reader and settings at random while browsing, then reports.
/// UFOLIO_FEATURE_FILE=<url>: a file to download (a local server, so nothing big is fetched).
enum FeatureTest {
    @MainActor static func startIfAsked(in model: BrowserModel) {
        let env = ProcessInfo.processInfo.environment
        guard let text = env["UFOLIO_FEATURE_TEST"], let seconds = Double(text) else { return }
        // UFOLIO_FEATURE_SKIP=cloak: leaves Cloak out (a re-signed test copy asks for Keychain access).
        let cloak = !(env["UFOLIO_FEATURE_SKIP"] ?? "").contains("cloak")
        let file = env["UFOLIO_FEATURE_FILE"].flatMap(URL.init(string:))
        let sites = ["https://en.wikipedia.org/wiki/Mars", "https://fr.wikipedia.org/wiki/Mars_(plan%C3%A8te)",
                     "https://de.wikipedia.org/wiki/Mars_(Planet)", "https://example.com", "https://www.bbc.co.uk/news",
                     "https://news.ycombinator.com", "https://github.com/apple"].compactMap(URL.init(string:))
        let toggles = [Prefs.showBookmarkBar, Prefs.compactMode, Prefs.adBlockEnabled, Prefs.trackerBlockEnabled,
                       Prefs.hideCookieBanners, Prefs.collapseAdSpace, Prefs.cleanLinks, Prefs.showBurnerMail,
                       Prefs.tabPreviews, Prefs.reduceMotion]
        let saved = toggles.map { UserDefaults.standard.object(forKey: $0) }
        func log(_ s: String) { FileHandle.standardError.write("feature: \(s)\n".data(using: .utf8)!) }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            LagMonitor.start()
            let store = SpaceStore.shared
            while store.spaces.count < 3 { _ = store.addSpace(name: "Test \(store.spaces.count)", symbol: "star", color: store.spaces.count) }
            if cloak, BurnerMail.shared.account == nil { Task { await BurnerMail.shared.create() } }
            if !UfolioSync.shared.isOn { Task { await UfolioSync.shared.turnOn() } }
            var counts: [String: Int] = [:]
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                let tab = model.selectedTab
                let action = Int.random(in: 0..<14)
                switch action {
                case 0: model.newTab(url: sites.randomElement(), select: true); counts["open", default: 0] += 1
                case 1: if model.tabs.count > 3, let t = model.tabs.randomElement() { model.close(t) }; counts["close", default: 0] += 1
                case 2: tab?.load(sites.randomElement()!); counts["navigate", default: 0] += 1
                case 3: model.switchSpace(by: Bool.random() ? 1 : -1); counts["orbit", default: 0] += 1
                case 4:
                    if model.find.isVisible { model.find.hide(in: tab?.webView) } else {
                        model.find.show(); model.find.query = ["the", "Mars", "a", "zzzz", ""].randomElement()!
                        model.find.search(in: tab?.webView, backwards: Bool.random())
                    }
                    counts["find", default: 0] += 1
                case 5: model.find.searchSoon(in: tab?.webView); counts["findNext", default: 0] += 1
                case 6: tab?.toggleReader(); counts["reader", default: 0] += 1
                case 7:
                    if let tab { Bool.random() ? PageTranslator.shared.translate(tab) : PageTranslator.shared.showOriginal(tab) }
                    counts["translate", default: 0] += 1
                case 8:
                    if let file, let tab { tab.webView.startDownload(using: URLRequest(url: file)) { $0.delegate = Downloads.shared } }
                    if Bool.random(), let item = Downloads.shared.items.first(where: { $0.state == .downloading }) {
                        Bool.random() ? Downloads.shared.cancel(item) : Downloads.shared.pause(item)
                    }
                    if let item = Downloads.shared.items.first(where: { $0.state == .paused }) { Downloads.shared.resume(item) }
                    counts["download", default: 0] += 1
                case 9:
                    let key = toggles.randomElement()!
                    UserDefaults.standard.set(!Prefs.bool(key), forKey: key); counts["setting", default: 0] += 1
                case 10: if cloak, BurnerMail.shared.account != nil { Task { await BurnerMail.shared.refresh() } }; counts["cloak", default: 0] += 1
                case 11: Task { await UfolioSync.shared.syncNow() }; counts["sync", default: 0] += 1
                case 12:
                    if let ext = ExtensionStore.shared.installed.randomElement() { ExtensionStore.shared.setEnabled(ext, !ext.enabled) }
                    counts["extension", default: 0] += 1
                default: if let t = model.tabs.randomElement() { model.selectedID = t.id }; counts["switch", default: 0] += 1
                }
                try? await Task.sleep(nanoseconds: UInt64.random(in: 50_000_000...600_000_000))
            }
            for (key, value) in zip(toggles, saved) { UserDefaults.standard.set(value, forKey: key) }
            model.find.hide(in: model.selectedTab?.webView)
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            let states = Dictionary(grouping: Downloads.shared.items, by: \.state.rawValue).mapValues(\.count)
            log("actions \(counts.sorted { $0.key < $1.key })")
            log("downloads \(states) cloak \(cloak ? "\(BurnerMail.shared.phase) inbox \(BurnerMail.shared.messages.count)" : "skipped") sync \(UfolioSync.shared.status)")
            log("tabs \(model.tabs.count) extensions \(ExtensionStore.shared.installed.count) \(LagMonitor.summary)")
            model.selectedTab?.load(URL(string: "https://example.com/?after-features")!)
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            let t = model.selectedTab
            log("front tab after: \(t?.webView.url?.absoluteString ?? "-") loading \(t?.isLoading ?? true) title \(t?.title ?? "-")")
            // Closed tabs still alive: used the window a little first, so SwiftUI lets go of old views.
            let extra = model.newTab(select: true)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            model.close(extra, remember: false)
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            for t in ChaosTest.everyTab.allObjects where !BrowserModel.all.allObjects.contains(where: { $0.tabs.contains { $0 === t } }) {
                log("survivor \(t.url?.absoluteString ?? "-") asleep \(t.isAsleep) pageView \(t.hasPageView) model \(t.model != nil) wasPreview \(ChaosTest.previewTabs.contains(t)) at \(Unmanaged.passUnretained(t).toOpaque())")
            }
            log("live \(ChaosTest.everyTab.allObjects.count) in windows \(BrowserModel.all.allObjects.reduce(0) { $0 + $1.tabs.count })")
            if let hold = ProcessInfo.processInfo.environment["UFOLIO_CHAOS_HOLD"].flatMap(Double.init) {
                try? await Task.sleep(nanoseconds: UInt64(hold * 1_000_000_000))
            }
            log("done")
        }
    }
}
#else
enum FeatureTest { @MainActor static func startIfAsked(in model: BrowserModel) {} }
#endif
