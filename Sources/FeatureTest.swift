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

/// UFOLIO_RECOVERY_TEST=1 (testing only): one pass each of Translate, a page's process ending
/// (in front and in the background), the Mac sleeping and waking, and a load failing then working.
enum RecoveryTest {
    @MainActor static func startIfAsked(in model: BrowserModel) {
        guard ProcessInfo.processInfo.environment["UFOLIO_RECOVERY_TEST"] != nil else { return }
        func log(_ s: String) { FileHandle.standardError.write("recovery: \(s)\n".data(using: .utf8)!) }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func pid(_ web: WKWebView) -> pid_t {
            let sel = NSSelectorFromString("_webProcessIdentifier")
            guard let m = class_getInstanceMethod(type(of: web), sel) else { return 0 }
            typealias Get = @convention(c) (AnyObject, Selector) -> pid_t
            return unsafeBitCast(method_getImplementation(m), to: Get.self)(web, sel)
        }
        func heading(_ tab: BrowserTab?) async -> String {
            (try? await tab?.webView.evaluateJavaScript("(document.querySelector('h1,p')||{}).innerText||''") as? String)?.prefix(60).description ?? "-"
        }
        Task { @MainActor in
            await sleep(4)
            // Translate: a French page, then the tab closed (it should be let go). Done in a
            // function of its own, so this test holds the tab only weakly afterwards.
            @MainActor func translateOnce() async -> PageTranslator.TabBox {
                let fr = model.newTab(url: URL(string: "https://fr.wikipedia.org/wiki/Lune")!, select: true)
                await sleep(8)
                log("translate: language \(fr.pageLanguage?.minimalIdentifier ?? "-") state \(fr.translation) before \"\(await heading(fr))\"")
                PageTranslator.shared.translate(fr)
                await sleep(20)
                log("translate: state \(fr.translation) after \"\(await heading(fr))\"")
                model.close(fr, remember: false)
                return PageTranslator.TabBox(fr)
            }
            let gone = await translateOnce()
            await sleep(10)
            log("translate: closed tab let go \(gone.tab == nil)")

            // A page's process ends in front: the Reload screen, then reloading works.
            let front = model.newTab(url: URL(string: "https://example.com/?front")!, select: true)
            await sleep(5)
            kill(pid(front.webView), SIGKILL)
            await sleep(2)
            log("crash front: crashed \(front.crashed) hidden \(front.crashedWhileHidden)")
            front.reload()
            await sleep(5)
            log("crash front: after reload crashed \(front.crashed) heading \"\(await heading(front))\"")

            // In the background: reloads by itself when you come back to it.
            let back = model.newTab(url: URL(string: "https://example.com/?back")!, select: false)
            await sleep(5)
            kill(pid(back.webView), SIGKILL)
            await sleep(2)
            log("crash background: crashed \(back.crashed) hidden \(back.crashedWhileHidden)")
            model.selectedID = back.id
            await sleep(5)
            log("crash background: after switching crashed \(back.crashed) heading \"\(await heading(back))\"")

            // The Mac sleeping and waking.
            let ws = NSWorkspace.shared.notificationCenter
            ws.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
            ws.post(name: NSWorkspace.screensDidSleepNotification, object: NSWorkspace.shared)
            await sleep(2)
            ws.post(name: NSWorkspace.screensDidWakeNotification, object: NSWorkspace.shared)
            ws.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
            back.load(URL(string: "https://example.com/?woke")!)
            await sleep(5)
            log("wake: loads \(back.webView.url?.query ?? "-") error \(back.loadError?.message ?? "none") heading \"\(await heading(back))\"")

            // No connection (nothing answers), then back.
            back.load(URL(string: "http://127.0.0.1:59999/")!)
            await sleep(5)
            log("offline: error \(back.loadError?.message ?? "none")")
            back.load(URL(string: "https://example.com/?online")!)
            await sleep(5)
            log("online: error \(back.loadError?.message ?? "none") heading \"\(await heading(back))\"")
            // UFOLIO_SHOW_CLOAK: then Cloak's panel, open (its button lit, as when pressed).
            if ProcessInfo.processInfo.environment["UFOLIO_SHOW_CLOAK"] != nil {
                NSApp.activate(ignoringOtherApps: true)
                model.window?.makeKeyAndOrderFront(nil)
                try? await Task.sleep(nanoseconds: 500_000_000)
                NotificationCenter.default.post(name: BurnerMail.showAgain, object: nil)
            }
            // UFOLIO_OPEN_HISTORY: then the History center, as from the menu (to look at it).
            if ProcessInfo.processInfo.environment["UFOLIO_OPEN_HISTORY"] != nil {
                let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
                if let item = items.first(where: { $0.title == "Show All History" }), let menu = item.menu {
                    menu.performActionForItem(at: menu.index(of: item))
                }
            }
            log("done")
        }
    }
}

/// UFOLIO_EXTENSION_TEST=<folder> (testing only): one pass with an extension: added, works on a
/// page, switched off and on, tabs opened and closed, removed; then whether closed tabs went.
enum ExtensionTest {
    @MainActor static func startIfAsked(in model: BrowserModel) {
        guard let folder = ProcessInfo.processInfo.environment["UFOLIO_EXTENSION_TEST"] else { return }
        func log(_ s: String) { FileHandle.standardError.write("extension: \(s)\n".data(using: .utf8)!) }
        func sleep(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        func marked(_ tab: BrowserTab?) async -> String {
            (try? await tab?.webView.evaluateJavaScript("document.documentElement.getAttribute('data-ufolio-test-ext') || 'no'") as? String) ?? "-"
        }
        Task { @MainActor in
            await sleep(4)
            let store = ExtensionStore.shared
            let before = store.installed.count
            await store.install(fromFolder: URL(fileURLWithPath: folder))
            await sleep(3)
            guard let ext = store.installed.first(where: { $0.name == "Ufolio Test Marker" }) else {
                log("not added: \(store.status ?? "-") (had \(before))"); log("done"); return
            }
            log("added \(ext.name) enabled \(ext.enabled)")
            let tab = model.newTab(url: URL(string: "https://example.com/?ext1")!, select: true)
            await sleep(5)
            log("on: page marked \(await marked(tab))")
            store.setEnabled(ext, false)
            await sleep(2)
            tab.load(URL(string: "https://example.com/?ext2")!)
            await sleep(5)
            log("off: page marked \(await marked(tab))")
            if let now = store.installed.first(where: { $0.id == ext.id }) { store.setEnabled(now, true) }
            await sleep(2)
            tab.load(URL(string: "https://example.com/?ext3")!)
            await sleep(5)
            log("on again: page marked \(await marked(tab))")
            for i in 0..<5 {
                let t = model.newTab(url: URL(string: "https://example.com/?t\(i)")!, select: i % 2 == 0)
                await sleep(1.5)
                model.close(t, remember: false)
            }
            if let now = store.installed.first(where: { $0.id == ext.id }) { store.remove(now) }
            await sleep(2)
            log("removed: still listed \(store.installed.contains { $0.id == ext.id })")
            tab.load(URL(string: "https://example.com/?ext4")!)
            await sleep(5)
            log("after removing: page marked \(await marked(tab))")
            await sleep(8)
            let live = ChaosTest.everyTab.allObjects.filter { t in !BrowserModel.all.allObjects.contains { $0.tabs.contains { $0 === t } } }
            log("closed tabs still in memory \(live.count)")
            log("done")
        }
    }
}
#else
enum FeatureTest { @MainActor static func startIfAsked(in model: BrowserModel) {} }
enum RecoveryTest { @MainActor static func startIfAsked(in model: BrowserModel) {} }
enum ExtensionTest { @MainActor static func startIfAsked(in model: BrowserModel) {} }
#endif
