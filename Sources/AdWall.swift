import SwiftUI
import WebKit

/// Ad-block walls: "We noticed that ads aren't being displayed", "Please turn off your ad blocker".
///
/// A small script in every page looks for one: a message laid over the page (fixed in place,
/// large, above everything) whose words are about ad blockers. When it finds one, Ufolio offers
/// to remove it; with a yes, the message, the dark backdrop behind it and the scroll lock go, and
/// the page carries on. The site is remembered, so next time it's removed straight away (with a
/// quiet note). If a site's wall won't go, Ufolio says so and offers Element Zapper instead of
/// leaving you clicking a button that does nothing.
///
/// Off remotely with the live pack switch `adWall`.
final class AdWall: NSObject, WKScriptMessageHandler {
    static let shared = AdWall()
    static let handlerName = "ufolioAdWall"

    enum State: Equatable {
        case none
        /// A wall is up and Ufolio is offering to remove it.
        case found
        /// Removing it didn't work: Element Zapper is offered instead.
        case failed
    }

    private let tabs = NSMapTable<WKWebView, BrowserTab>.weakToWeakObjects()
    private let registered = NSHashTable<WKUserContentController>.weakObjects()
    /// Sites whose walls are removed without asking (you said yes once).
    private var autoSites: Set<String>
    private let autoKey = "adWall.autoSites"

    private override init() {
        autoSites = Set(UserDefaults.standard.stringArray(forKey: autoKey) ?? [])
        super.init()
    }

    func register(_ tab: BrowserTab) {
        tabs.setObject(tab, forKey: tab.webView)
        let controller = tab.webView.configuration.userContentController
        guard !registered.contains(controller) else { return }
        registered.add(controller)
        controller.add(self, contentWorld: .defaultClient, name: Self.handlerName)
        controller.addUserScript(WKUserScript(source: Self.watchScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, Live.isOn("adWall"),
              let body = message.body as? [String: Any], body["type"] as? String == "found",
              let webView = message.webView, let tab = tabs.object(forKey: webView) else { return }
        let site = ContentBlocker.normalize(message.frameInfo.securityOrigin.host)
        guard !site.isEmpty, tab.adWall == .none, Live.isOn("adWall", host: site) else { return }
        if autoSites.contains(site) {
            remove(in: tab, remember: false)
        } else {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab.adWall = .found }
        }
    }

    /// Removes the wall on the tab's page. `remember`: remove it on this site from now on.
    func remove(in tab: BrowserTab, remember: Bool) {
        let site = ContentBlocker.normalize(tab.url?.host ?? "")
        tab.webView.callAsyncJavaScript("return window.__ufolioHideWall ? window.__ufolioHideWall() : false",
                                        arguments: [:], in: nil, in: .defaultClient) { [weak tab] result in
            guard let tab else { return }
            let gone = (try? result.get()) as? Bool ?? false
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab.adWall = gone ? .none : .failed }
            guard gone else { return }
            if remember, !site.isEmpty, !tab.isPrivate { self.remember(site) }
            tab.model?.notices.adWallRemoved()
        }
    }

    func dismiss(in tab: BrowserTab) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { tab.adWall = .none }
    }

    private func remember(_ site: String) {
        guard autoSites.count < 2_000, autoSites.insert(site).inserted else { return }
        UserDefaults.standard.set(Array(autoSites), forKey: autoKey)
    }

    /// Forget This Site / Clear History.
    func forget(site: String) {
        guard autoSites.remove(site) != nil else { return }
        UserDefaults.standard.set(Array(autoSites), forKey: autoKey)
    }

    // MARK: The page script

    /// Watches the page for a wall for its first half minute (walls usually appear a few seconds
    /// in), reports one once, and keeps `__ufolioHideWall` ready. Only reads the page's top layers,
    /// never every element, so a long page doesn't slow down.
    static let watchScript = #"""
    (() => {
      if (window.__ufolioAdWallWatch) return;
      window.__ufolioAdWallWatch = true;
      const words = /\bad[\s-]?block(er|ing)?s?\b|\bads? (are|aren['’]t|are not|is not|isn['’]t) (being )?(displayed|shown|showing|loading)|\b(allow|enable|accept|permit|turn on) ads\b|\b(disable|turn off|pause|deactivate|switch off) (your |the )?(ad|content)[\s-]?block|\bwhitelist (us|this site|our site)|\ballow[\s-]?list (us|this site|our site)|werbeblocker|werbe-?blocker|bloqueur de pub|bloqueurs? de publicit|bloqueador de (anuncios|publicidad)|blocco (degli )?annunci|adblocker/i;
      let wall = null, reported = false, hiding = false;

      const area = r => Math.max(0, Math.min(r.right, innerWidth) - Math.max(r.left, 0)) *
                        Math.max(0, Math.min(r.bottom, innerHeight) - Math.max(r.top, 0));
      const visible = (el, cs) => cs.display !== 'none' && cs.visibility !== 'hidden' && parseFloat(cs.opacity || '1') > 0.05;
      const layered = cs => cs.position === 'fixed' || cs.position === 'sticky' ||
                            (cs.position === 'absolute' && (parseInt(cs.zIndex) || 0) >= 100);

      // The page's top layers: what's directly in <body> (two levels down) and anything marked as
      // a dialog.
      function layers() {
        const b = document.body;
        if (!b) return [];
        const list = new Set(b.querySelectorAll(':scope > *, :scope > * > *, [role="dialog"], [role="alertdialog"], [aria-modal="true"], dialog[open]'));
        return [...list].slice(0, 600);
      }

      const scrollLocked = () => [document.documentElement, document.body].some(el => el && getComputedStyle(el).overflowY === 'hidden');
      // Another layer covering the whole window behind this one (the dark sheet behind a wall).
      function darkened(el) {
        const view = innerWidth * innerHeight;
        return layers().some(o => o !== el && !o.contains(el) && getComputedStyle(o).position === 'fixed' &&
                                  area(o.getBoundingClientRect()) > view * 0.8 && (o.innerText || '').trim().length < 40);
      }

      function findWall() {
        const view = innerWidth * innerHeight;
        for (const el of layers()) {
          const cs = getComputedStyle(el);
          if (!visible(el, cs)) continue;
          const dialogish = el.matches('[role="dialog"], [role="alertdialog"], [aria-modal="true"], dialog[open]');
          if (!dialogish && !layered(cs)) continue;
          const r = el.getBoundingClientRect();
          if (area(r) < view * 0.12) continue;
          // A bar across the top or bottom (a site's menu, a cookie banner) isn't a wall.
          if (!dialogish && r.height < innerHeight * 0.25) continue;
          // It has to stand in the way: a dialog, or stacked above everything, or with the page
          // behind it locked or darkened.
          if (!dialogish && (parseInt(cs.zIndex) || 0) < 100 && !scrollLocked() && !darkened(el)) continue;
          const text = (el.innerText || '').slice(0, 2500);
          if (text.length < 12 || text.length > 2400 || !words.test(text)) continue;
          return el;
        }
        return null;
      }

      // Dark sheets laid over the whole page behind a wall (little or no text of their own).
      function backdrops() {
        const view = innerWidth * innerHeight, found = [];
        for (const el of layers()) {
          if (el === wall || (wall && (el.contains(wall) && (el.innerText || '').length > (wall.innerText || '').length + 40))) continue;
          const cs = getComputedStyle(el);
          if (!visible(el, cs) || cs.position !== 'fixed') continue;
          if (area(el.getBoundingClientRect()) < view * 0.6) continue;
          if ((el.innerText || '').trim().length > 40 && !(wall && el.contains(wall))) continue;
          found.push(el);
        }
        return found;
      }

      function scan() {
        if (reported || hiding) return;
        const el = findWall();
        if (!el) return;
        wall = el;
        reported = true;
        try { window.webkit.messageHandlers.ufolioAdWall.postMessage({ type: 'found' }); } catch (e) {}
      }

      function unlock() {
        if (!document.getElementById('ufolio-adwall-unlock')) {
          const style = document.createElement('style');
          style.id = 'ufolio-adwall-unlock';
          style.textContent = 'html, body { overflow: auto !important; overflow-y: auto !important; pointer-events: auto !important; }' +
                              ' html.no-scroll, body.no-scroll, body.modal-open { position: static !important; }';
          (document.head || document.documentElement).appendChild(style);
        }
        for (const el of [document.documentElement, document.body]) {
          if (!el) continue;
          el.style.removeProperty('overflow');
          if (getComputedStyle(el).position === 'fixed') el.style.setProperty('position', 'static', 'important');
        }
        // Content made blurry, see-through or unclickable behind the wall.
        for (const el of document.querySelectorAll('[inert]')) el.removeAttribute('inert');
        for (const el of document.body ? document.body.children : []) {
          const cs = getComputedStyle(el);
          if (cs.filter && cs.filter !== 'none') el.style.setProperty('filter', 'none', 'important');
          if (cs.pointerEvents === 'none') el.style.setProperty('pointer-events', 'auto', 'important');
          if (el.getAttribute('aria-hidden') === 'true' && !el.contains(wall)) el.removeAttribute('aria-hidden');
        }
      }

      function hideOnce() {
        const targets = [];
        if (wall && wall.isConnected) targets.push(wall);
        const again = findWall();
        if (again && !targets.includes(again)) targets.push(again);
        wall = targets[0] || wall;
        for (const el of [...targets, ...backdrops()]) el.style.setProperty('display', 'none', 'important');
        unlock();
      }

      window.__ufolioHideWall = () => {
        hiding = true;
        hideOnce();
        // Some sites put the wall straight back: for the next half minute it's taken away again.
        const keep = new MutationObserver(() => {
          clearTimeout(keep.t);
          keep.t = setTimeout(() => { if (findWall()) hideOnce(); else unlock(); }, 120);
        });
        keep.observe(document.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['style', 'class'] });
        setTimeout(() => keep.disconnect(), 30000);
        return !findWall();
      };

      // Look now, as the page changes for its first half minute, and a few times besides.
      scan();
      const watch = new MutationObserver(() => {
        clearTimeout(watch.t);
        watch.t = setTimeout(scan, 600);
      });
      if (document.body) watch.observe(document.body, { childList: true, subtree: true });
      for (const t of [1500, 4000, 9000, 20000, 60000]) setTimeout(scan, t);
      setTimeout(() => watch.disconnect(), 30000);
      // Some sites raise their wall once you start reading (after a scroll), not as the page
      // opens: a look shortly after each of the first three scrolls, then no more listening.
      let scrolls = 0;
      const onScroll = () => {
        clearTimeout(onScroll.t);
        onScroll.t = setTimeout(() => {
          scan();
          if (++scrolls >= 3) removeEventListener('scroll', onScroll);
        }, 900);
      };
      addEventListener('scroll', onScroll, { passive: true });
    })();
    """#
}

/// The bar above the page: Ufolio found a "turn off your ad blocker" message and offers to remove it.
struct AdWallBar: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        if tab.adWall != .none {
            let failed = tab.adWall == .failed
            VStack(spacing: 0) {
                Hairline()
                HStack(spacing: 12) {
                    IconTile(symbol: failed ? "hand.point.up.left.fill" : "shield.lefthalf.filled",
                             colors: [Color(red: 0.35, green: 0.85, blue: 0.48), Color(red: 0.13, green: 0.58, blue: 0.27)], size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failed ? Live.text("bar.adWall.failedTitle", "This message didn’t want to go quietly")
                                    : Live.text("bar.adWall.title", "This site is asking you to turn off Force Field"))
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text(failed ? Live.text("bar.adWall.failedDetail", "Click Pick It Yourself, then click the message to hide it for good.")
                                    : Live.text("bar.adWall.detail", "Ufolio can remove the message so you can carry on, and do it for you on this site from now on."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    Button(Live.text("bar.adWall.notNow", "Not Now")) { AdWall.shared.dismiss(in: tab) }
                        .fixedSize()
                    if failed {
                        Button(Live.text("bar.adWall.pick", "Pick It Yourself")) {
                            AdWall.shared.dismiss(in: tab)
                            ElementZapper.shared.start(in: tab)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        // No Return shortcut: the bar sits over web pages and their forms.
                        Button(Live.text("bar.adWall.remove", "Remove It")) { AdWall.shared.remove(in: tab, remember: true) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}
