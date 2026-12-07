import WebKit
import AppKit
import SwiftUI

/// Picture in Picture on tab switch: when a video is playing and you switch to another tab, it
/// pops out into a floating window, and goes back into its tab when you return. On by default
/// (Settings › Appearance), and can be turned off for any site from the tab's menu.
enum AutoPictureInPicture {
    private static let offSitesKey = "autoPiP.offSites"

    static var offSites: [String] {
        get { UserDefaults.standard.stringArray(forKey: offSitesKey) ?? [] }
        set { UserDefaults.standard.set(Array(Set(newValue)).sorted(), forKey: offSitesKey) }
    }

    static func isOff(for host: String?) -> Bool {
        guard let host else { return true }
        return offSites.contains(Domains.site(host))
    }

    static func setOff(_ off: Bool, for host: String?) {
        guard let host else { return }
        let site = Domains.site(host)
        offSites = off ? offSites + [site] : offSites.filter { $0 != site }
    }

    /// Worth checking: the setting's on, the site isn't excluded, and the page has a video that
    /// can float (a quick question to WebKit, no page script yet).
    static func wanted(for tab: BrowserTab) -> Bool {
        Prefs.bool(Prefs.autoPictureInPicture) && !isOff(for: tab.host)
            && WebKitExtras.canPictureInPicture(tab.webView) && !WebKitExtras.isPictureInPictureActive(tab.webView)
    }

    /// Pops the tab's video out if one is actually playing, with sound (a silent background video
    /// on a landing page used to float off too); tells you whether it did.
    /// `leavingApp`: you switched to another app or minimised the window (the tab is still the
    /// one in front, which otherwise means "don't").
    static func popOut(_ tab: BrowserTab, leavingApp: Bool = false, completion: @escaping (Bool) -> Void) {
        let check = "return Array.from(document.querySelectorAll('video')).some(v => !v.paused && !v.ended && v.readyState > 2 && v.offsetWidth > 150 && !v.muted && v.volume > 0);"
        tab.webView.callAsyncJavaScript(check, arguments: [:], in: nil, in: .defaultClient) { [weak tab] result in
            guard let tab, case .success(let value) = result, (value as? Bool) == true,
                  leavingApp || tab.model?.selectedTab !== tab,
                  // Already floating: minimising the window also reports Ufolio being left, and a
                  // second toggle would put the video straight back.
                  !tab.autoPictureInPicture, !WebKitExtras.isPictureInPictureActive(tab.webView)
            else { completion(false); return }
            WebKitExtras.togglePictureInPicture(tab.webView)
            tab.autoPictureInPicture = true
            completion(true)
        }
    }

    /// Watches Ufolio being left (another app in front, or the window minimised) and returned to:
    /// the video playing in front floats while you're away, and comes back when you return.
    static func watchLeavingApp() {
        let center = NotificationCenter.default
        let away: (BrowserModel?) -> Void = { model in
            guard Prefs.bool(Prefs.autoPictureInPictureAway), let model, !model.windowClosed,
                  let tab = model.selectedTab, !tab.isAsleep, wanted(for: tab) else { return }
            popOut(tab, leavingApp: true) { _ in }
        }
        center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            // The window you were watching in (the frontmost, or the key one as Ufolio was left).
            away(BrowserModel.all.allObjects.first { $0.window?.isMainWindow == true } ?? BrowserModel.frontmostNormal)
        }
        center.addObserver(forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main) { note in
            away(BrowserModel.all.allObjects.first { $0.window === (note.object as? NSWindow) })
        }
        let back: (BrowserModel?) -> Void = { model in
            if let tab = model?.selectedTab { bringBack(tab) }
        }
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            // Not while the window is still minimised: the video keeps floating until it's back.
            for model in BrowserModel.all.allObjects where model.window?.isMiniaturized == false { back(model) }
        }
        center.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main) { note in
            back(BrowserModel.all.allObjects.first { $0.window === (note.object as? NSWindow) })
        }
    }

    /// Back in its tab when you return (if it's still floating: you may have closed it yourself).
    static func bringBack(_ tab: BrowserTab) {
        guard tab.autoPictureInPicture else { return }
        tab.autoPictureInPicture = false
        if WebKitExtras.isPictureInPictureActive(tab.webView) { WebKitExtras.togglePictureInPicture(tab.webView) }
    }
}


/// Picture in Picture in the address bar, whenever the page has a video that can float (⌥⌘P too).
struct PiPAddressButton: View {
    @ObservedObject var tab: BrowserTab
    @State private var hovering = false

    init(tab: BrowserTab) { self.tab = tab }

    var body: some View {
        // Shows which way it goes: the video already floating comes back with it.
        let floating = WebKitExtras.isPictureInPictureActive(tab.webView)
        Button {
            WebKitExtras.togglePictureInPicture(tab.webView)
            tab.autoPictureInPicture = false   // you chose: it isn't brought back automatically
        } label: {
            if Reborn.isOn {
                RebornPiPBadge(floating: floating, hovering: hovering)
            } else {
                Image(systemName: floating ? "pip.exit" : "pip.enter")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(hovering ? Color.accentColor : Color.secondary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(floating ? "Exit Picture in Picture (⌥⌘P)" : "Picture in Picture (⌥⌘P)")
        .accessibilityLabel(floating ? "Exit Picture in Picture" : "Picture in Picture")
    }
}
