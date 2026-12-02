// YouTube test rig: loads a YouTube video in WebKit (the engine Ufolio uses), with or without
// Ufolio's YouTube scripts or a web extension, and reports each second what the player is doing.
//
//   ytrig <url> [--shield file.js] [--ads file.js] [--extension dir] [--seconds N] [--click]
//
// Output: one JSON line per second (probe), plus NAV lines for every page load (to see reloads).
import AppKit
import WebKit

let args = CommandLine.arguments
func arg(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
let url = URL(string: args.count > 1 ? args[1] : "https://www.youtube.com/watch?v=jNQXAC9IVRw")!
let seconds = Double(arg("--seconds") ?? "30") ?? 30
let click = args.contains("--click")

let probe = #"""
(() => {
  if (window.__probe) return; window.__probe = true;
  const t0 = performance.now();
  let lastBeat = performance.now(), maxLag = 0, errors = [];
  setInterval(() => { const n = performance.now(); maxLag = Math.max(maxLag, n - lastBeat - 100); lastBeat = n; }, 100);
  addEventListener('error', e => { if (errors.length < 5) errors.push(String(e.message).slice(0, 160)); });
  addEventListener('unhandledrejection', e => { if (errors.length < 5) errors.push('rejection: ' + String(e.reason && (e.reason.message || e.reason)).slice(0, 160)); });
  function report() {
    const p = document.getElementById('movie_player');
    const v = document.querySelector('video.html5-main-video') || document.querySelector('video');
    let r = null; try { r = p && p.getPlayerResponse && p.getPlayerResponse(); } catch (e) {}
    let stats = null; try { stats = p && p.getStatsForNerds && p.getStatsForNerds(); } catch (e) {}
    const out = {
      t: Math.round((performance.now() - t0) / 100) / 10,
      url: location.pathname + location.search.slice(0, 20),
      state: p && p.getPlayerState ? p.getPlayerState() : null,
      time: v ? Math.round(v.currentTime * 10) / 10 : null,
      dur: v ? Math.round(v.duration) : null,
      paused: v ? v.paused : null,
      ready: v ? v.readyState : null,
      adShowing: !!(p && p.classList && p.classList.contains('ad-showing')),
      playability: r && r.playabilityStatus && r.playabilityStatus.status,
      reason: r && r.playabilityStatus && (r.playabilityStatus.reason || '').slice(0, 80),
      adPlacements: r ? (r.adPlacements ? r.adPlacements.length : 0) : null,
      res: stats && stats.resolution, debug: stats && String(stats.debug_info || '').slice(0, 20),
      lag: Math.round(maxLag), errors,
    };
    maxLag = 0; errors = [];
    try { webkit.messageHandlers.probe.postMessage(JSON.stringify(out)); } catch (e) {}
  }
  setInterval(report, 1000);
})();
"""#

final class Rig: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKWebExtensionControllerDelegate {
    let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 1100, height: 720),
                          styleMask: [.titled], backing: .buffered, defer: false)
    var web: WKWebView!
    var controller: WKWebExtensionController?
    var navs = 0

    func start() async {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        config.mediaTypesRequiringUserActionForPlayback = []
        let ucc = config.userContentController
        ucc.add(self, contentWorld: .page, name: "probe")
        if let path = arg("--codecs"), let src = try? String(contentsOfFile: path, encoding: .utf8) {
            ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
            print("RIG codecs \(path)")
        }
        if let path = arg("--shield"), let src = try? String(contentsOfFile: path, encoding: .utf8) {
            ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
            print("RIG shield \(path)")
        }
        if let path = arg("--ads"), let src = try? String(contentsOfFile: path, encoding: .utf8) {
            ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
            print("RIG ads \(path)")
        }
        if let path = arg("--js"), let src = try? String(contentsOfFile: path, encoding: .utf8) {
            ucc.addUserScript(WKUserScript(source: src, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .page))
            print("RIG js \(path)")
        }
        ucc.addUserScript(WKUserScript(source: probe, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .page))

        if let dir = arg("--extension") {
            let c = WKWebExtensionController()
            c.delegate = self
            do {
                let ext = try await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: dir, isDirectory: true))
                let ctx = WKWebExtensionContext(for: ext)
                for p in ext.requestedPermissions { ctx.setPermissionStatus(.grantedExplicitly, for: p) }
                for p in ext.allRequestedMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: p) }
                ctx.setPermissionStatus(.grantedExplicitly, for: try WKWebExtension.MatchPattern(string: "<all_urls>"))
                try c.load(ctx)
                print("RIG extension \(ext.displayName ?? "?") \(ext.version ?? "?") errors=\(ext.errors.map { $0.localizedDescription })")
                controller = c
                config.webExtensionController = c
                try await Task.sleep(nanoseconds: UInt64((Double(arg("--warm") ?? "4") ?? 4) * 1e9))   // let it set up its rules
            } catch {
                print("RIG extension failed: \(error)")
            }
        }

        if let path = arg("--rules"), let json = try? String(contentsOfFile: path, encoding: .utf8) {
            let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "rig-rules", encodedContentRuleList: json)
            if let list { ucc.add(list); print("RIG rules \(path)") } else { print("RIG rules failed to compile") }
        }
        // Skip the EU/UK cookie consent page (reject all).
        let consent = HTTPCookie(properties: [.domain: ".youtube.com", .path: "/", .name: "SOCS", .value: "CAI",
                                              .secure: "TRUE", .expires: Date().addingTimeInterval(86400 * 30)])!
        await config.websiteDataStore.httpCookieStore.setCookie(consent)

        web = WKWebView(frame: window.contentView!.bounds, configuration: config)
        web.autoresizingMask = [.width, .height]
        web.navigationDelegate = self
        if let ua = arg("--ua") {
            web.customUserAgent = ua == "chrome"
                ? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36"
                : ua
            print("RIG ua \(web.customUserAgent!)")
        }
        web.isInspectable = true
        window.contentView!.addSubview(web)
        window.title = "Ufolio YouTube test rig"
        window.orderFrontRegardless()
        web.load(URLRequest(url: url))

        if click {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                let r = try? await self.web.evaluateJavaScript("(() => { const v = document.querySelector('video'); if (v && v.paused) { document.querySelector('.ytp-play-button')?.click(); return 'clicked play'; } return 'already playing'; })()")
                print("RIG click: \(r ?? "nil")")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            print("RIG done navs=\(self.navs)")
            exit(0)
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navs += 1
        print("NAV \(navs) \(webView.url?.absoluteString.prefix(90) ?? "")")
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { print("NAVFAIL \(error.localizedDescription)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { print("NAVFAIL \(error.localizedDescription)") }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { print("CRASH web content process ended") }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        print("P \(message.body)")
        fflush(stdout)
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let rig = Rig()
Task { @MainActor in await rig.start() }
app.run()
