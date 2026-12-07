import AppKit
import SwiftUI
import WebKit

/// Forget This Site (right-click a tab): wipes everything Hush and WebKit keep about a site.
enum SiteForgetter {
    /// Asks first (with Hush's dialog card), then forgets the site of the given tab.
    static func confirmAndForget(_ tab: BrowserTab) {
        guard let model = tab.model, let host = tab.url?.host else { return }
        let site = Domains.site(host)
        let tabs = windows(like: model).flatMap(\.tabs).filter { Domains.site($0.url?.host ?? "") == site }.count
        model.dialogs.present(HushDialog(
            art: .site(tab.url), badge: "eraser.fill", theme: .danger, motion: .drift,
            title: "Forget \(site)?",
            message: "Signs you out and removes its history, permissions and \(tabs == 1 ? "open tab" : "\(tabs) open tabs").",
            note: ("checkmark.shield.fill", "Bookmarks and passwords are kept"),
            choices: [.init(title: "Cancel", role: .cancel), .init(title: "Forget", role: .destructive)],
            completion: { choice, _ in if choice == 1 { forget(site, in: model) } }))
    }

    /// The windows that share this one's website data: this Stealth window alone, or every
    /// normal window (a tab of the site left open in another one put its sign-in straight back).
    private static func windows(like model: BrowserModel) -> [BrowserModel] {
        model.isPrivate ? [model] : BrowserModel.all.allObjects.filter { !$0.isPrivate }
    }

    static func forget(_ site: String, in model: BrowserModel) {
        // Website data (cookies, storage, caches): this private window's, or every profile's.
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        for store in model.isPrivate ? [model.dataStore] : SpaceStore.shared.allDataStores {
            store.fetchDataRecords(ofTypes: types) { records in
                let matching = records.filter { Domains.site($0.displayName) == site }
                store.removeData(ofTypes: types, for: matching) {}
            }
        }
        if !model.isPrivate {
            HistoryStore.everyProfile.forEach { $0.remove(site: site) }   // every profile's history
            RecentlyClosed.shared.remove(site: site)
            SitePermissions.shared.forget(site: site)
            BookmarkOffer.shared.forget(site: site)
            AdWall.shared.forget(site: site)
            PrivacyReport.shared.forget(site: site)   // it lists the sites you visited too
            CookieCleaner.forget(site: site)          // and the cleaner's note of when you last used it
            OriginWarmup.forget(site: site)           // and which servers its pages use
            Task { await FaviconCache.shared.forget(site: site) }
        }
        // Nothing of it stays in memory either: a page of it loading ahead, pages of it kept for
        // Back in other tabs, and closed tabs' cached page processes.
        Preloader.discard()
        for browser in BrowserModel.all.allObjects {
            browser.tabs.forEach { $0.forgetParkedPages(site: site) }
            // And the earlier pages WebKit keeps whole in each tab for an instant Back (Back still
            // works: they load again).
            browser.tabs.filter(\.hasPageView).forEach { WebKitExtras.clearBackForwardCache($0.webView) }
            if let preview = browser.preview, Domains.site(preview.url?.host ?? "") == site { browser.closePreview() }
        }
        Speed.releaseCachedProcesses()
        // Close the site's tabs, in every window sharing this data (a new tab replaces them if
        // nothing else is left in a window).
        for browser in windows(like: model) {
            let tabs = browser.tabs.filter { Domains.site($0.url?.host ?? "") == site }
            guard !tabs.isEmpty else { continue }
            if browser.visibleTabs.allSatisfy({ open in tabs.contains { $0 === open } }) { browser.newTab(focus: browser === model) }
            for tab in tabs { browser.close(tab, remember: false) }
        }
    }
}

