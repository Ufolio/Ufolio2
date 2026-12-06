import SwiftUI
import WebKit
import Translation
import NaturalLanguage

/// Quick translation: Hush notices pages in another language and translates them in place,
/// on your Mac, with Apple's Translation framework. The page's text never leaves your Mac.
enum TranslationState: Equatable {
    case none                  // same language as you, or not supported
    case available             // can be translated
    case translating
    case translated
    case failed(String)
}

@MainActor
final class PageTranslator: ObservableObject {
    static let shared = PageTranslator()

    /// Drives the hidden SwiftUI view that owns the translation session.
    @Published var configuration: TranslationSession.Configuration?
    private weak var pendingTab: BrowserTab?

    /// The language pages are translated into: your Mac's first preferred language.
    static var target: Locale.Language {
        Locale.Language(identifier: Locale.preferredLanguages.first ?? "en")
    }

    static func name(of language: Locale.Language) -> String {
        guard let code = language.languageCode?.identifier else { return "another language" }
        return Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    // MARK: Detecting

    // Pages that say they're in your language skip the text sample (reading innerText makes
    // the page lay itself out, so it's only done when needed).
    private static let sampleScript = """
    const lang = document.documentElement.lang || '';
    if (lang && lang.toLowerCase().split(/[-_]/)[0] === target) return { lang, text: '' };
    // The first paragraphs are plenty to tell the language: reading the whole page's visible
    // text after every load was slow on long pages. (The page's own text is the fallback.)
    let text = Array.from(document.querySelectorAll('p, h1, h2, li')).slice(0, 40)
      .map(e => e.textContent || '').join(' ').replace(/\\s+/g, ' ').slice(0, 3000);
    if (text.length < 200 && document.body) text = (document.body.textContent || '').replace(/\\s+/g, ' ').slice(0, 3000);
    return { lang, text };
    """

    /// Works out the page's language after it loads, and offers translation if it isn't yours.
    func detect(in tab: BrowserTab) {
        guard tab.translation == .none || tab.translation == .available else { return }
        let page = tab.url
        Task { @MainActor in
            let target = Self.target.languageCode?.identifier ?? "en"
            guard let result = try? await tab.webView.callAsyncJavaScript(Self.sampleScript, arguments: ["target": target],
                                                                          in: nil, contentWorld: .defaultClient) as? [String: Any] else { return }
            let text = result["text"] as? String ?? ""
            let declared = result["lang"] as? String ?? ""
            var language: Locale.Language?
            if text.count >= 60 {
                let recognizer = NLLanguageRecognizer()
                recognizer.processString(text)
                if let found = recognizer.dominantLanguage, found != .undetermined,
                   (recognizer.languageHypotheses(withMaximum: 1)[found] ?? 0) > 0.6 {
                    language = Locale.Language(identifier: found.rawValue)
                }
            }
            if language == nil, !declared.isEmpty { language = Locale.Language(identifier: declared) }
            guard tab.url == page else { return }
            guard let language, let code = language.languageCode,
                  code != Self.target.languageCode else { tab.setTranslation(.none, language: nil); return }
            let status = await LanguageAvailability().status(from: language, to: Self.target)
            // A different page by now: its own check decides (this answer was for the old one).
            guard tab.url == page else { return }
            guard status != .unsupported else { tab.setTranslation(.none, language: nil); return }
            tab.setTranslation(.available, language: language)
            if status == .installed { installed.insert(code.identifier) }
            autoTranslateIfWanted(tab)
        }
    }

    // MARK: Instant Translate

    /// Languages whose translation is already on this Mac (translating them needs no download).
    private var installed: Set<String> = []

    /// Translates the page straight away if Instant Translate is on, the language is already on
    /// this Mac (otherwise macOS would ask about downloading it in the middle of browsing), and
    /// neither the language nor the site is one you said never to translate. Only for the tab
    /// you're looking at: a background tab translates when you switch to it.
    func autoTranslateIfWanted(_ tab: BrowserTab?) {
        guard let tab, tab.translation == .available, Prefs.bool(Prefs.translateAutomatically), tab.model?.selectedTab === tab,
              let code = tab.pageLanguage?.languageCode?.identifier, installed.contains(code),
              !Self.neverLanguages.contains(code), !Self.isNeverSite(tab.url?.host) else { return }
        translate(tab)
    }

    static var neverLanguages: Set<String> { Set(UserDefaults.standard.stringArray(forKey: Prefs.translateNeverLanguages) ?? []) }
    static func isNeverSite(_ host: String?) -> Bool {
        guard let host else { return false }
        return (UserDefaults.standard.stringArray(forKey: Prefs.translateNeverSites) ?? []).contains(Domains.site(host))
    }
    static func setNever(language code: String, _ never: Bool) {
        var all = neverLanguages
        if never { all.insert(code) } else { all.remove(code) }
        UserDefaults.standard.set(all.sorted(), forKey: Prefs.translateNeverLanguages)
    }
    static func setNever(site host: String, _ never: Bool) {
        var all = Set(UserDefaults.standard.stringArray(forKey: Prefs.translateNeverSites) ?? [])
        if never { all.insert(Domains.site(host)) } else { all.remove(Domains.site(host)) }
        UserDefaults.standard.set(all.sorted(), forKey: Prefs.translateNeverSites)
    }

    // MARK: Translating

    func translate(_ tab: BrowserTab) {
        guard let source = tab.pageLanguage, tab.translation != .translating else { return }
        // Only one page waits for the session at a time: one still waiting (its language download
        // not yet agreed to, say) used to spin forever once another page took its place.
        if let waiting = pendingTab, waiting !== tab, waiting.translation == .translating {
            waiting.setTranslation(.available, language: waiting.pageLanguage)
        }
        pendingTab = tab
        tab.setTranslation(.translating, language: source)
        if let configuration, configuration.source == source, configuration.target == Self.target {
            self.configuration?.invalidate()   // same languages: run the session again
        } else {
            configuration = TranslationSession.Configuration(source: source, target: Self.target)
        }
    }

    func showOriginal(_ tab: BrowserTab) {
        Task { @MainActor in
            _ = try? await tab.webView.callAsyncJavaScript(Self.restoreScript, arguments: [:], in: nil, contentWorld: .defaultClient)
            tab.setTranslation(.available, language: tab.pageLanguage)
        }
    }

    /// Called by the translation session with permission to translate (after any language
    /// download the system asks you about).
    func run(_ session: TranslationSession) async {
        // No strong local for the tab: one would hold it for the whole wait below.
        guard let box = pendingTab.flatMap({ $0.translation == .translating ? TabBox($0) : nil }) else { return }
        pendingTab = nil
        // The first pass holds the tab; the watching that follows only remembers which tab it was
        // (a closed, translated tab used to be kept alive by it, page and all, for good).
        guard let watch = await translatePage(box, session) else { return }
        await keepTranslating(watch, session)
    }

    /// The whole page, in batches from the top. Returns what to keep watching, or nil.
    /// The tab being translated, held weakly: macOS may ask about downloading languages first, and
    /// a tab closed while that question waited stayed in memory, page and all.
    final class TabBox { weak var tab: BrowserTab?; init(_ tab: BrowserTab) { self.tab = tab } }

    private func translatePage(_ box: TabBox, _ session: TranslationSession) async -> (id: UUID, model: WeakModel, page: URL?)? {
        do {
            guard let webView = box.tab?.webView else { return nil }
            guard let texts = try await webView.callAsyncJavaScript(Self.collectScript, arguments: ["limit": 4000],
                                                                     in: nil, contentWorld: .defaultClient) as? [String],
                  !texts.isEmpty else {
                box.tab?.setTranslation(.failed("There’s no text to translate on this page."), language: box.tab?.pageLanguage)
                return nil
            }
            try await session.prepareTranslation()
            guard let tab = box.tab else { return nil }   // closed while macOS asked about languages
            // In batches from the top of the page, so what you're looking at changes first.
            var start = 0
            while start < texts.count {
                guard tab.translation == .translating else { return nil }   // navigated away or cancelled
                let end = min(start + 150, texts.count)
                try await apply(Array(texts[start..<end]), from: start, in: tab, session)
                start = end
            }
            tab.setTranslation(.translated, language: tab.pageLanguage)
            return (tab.id, WeakModel(tab.model), tab.url)
        } catch is CancellationError {
            return nil   // another page's translation took over the session
        } catch {
            box.tab?.setTranslation(.failed("Ufolio couldn’t translate this page."), language: box.tab?.pageLanguage)
            return nil
        }
    }

    /// Text the page adds later (more results, comments, the next screenful) is translated too:
    /// checked every 1.5 s, only once the page has changed, while it stays translated in the tab
    /// you're looking at. Stops when the tab closes or moves on.
    private func keepTranslating(_ watch: (id: UUID, model: WeakModel, page: URL?), _ session: TranslationSession) async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let model = watch.model.value, let tab = model.tabs.first(where: { $0.id == watch.id }),
                  tab.translation == .translated, tab.url == watch.page else { return }
            guard model.selectedTab === tab else { continue }
            guard let added = try? await tab.webView.callAsyncJavaScript(Self.collectNewScript, arguments: ["limit": 600],
                                                                          in: nil, contentWorld: .defaultClient) as? [String: Any],
                  let base = added["start"] as? Int, let fresh = added["texts"] as? [String], !fresh.isEmpty else { continue }
            do { try await apply(fresh, from: base, in: tab, session) } catch { return }
        }
    }

    private func apply(_ texts: [String], from base: Int, in tab: BrowserTab, _ session: TranslationSession) async throws {
        let requests = texts.indices.map { TranslationSession.Request(sourceText: texts[$0], clientIdentifier: String(base + $0)) }
        let responses = try await session.translations(from: requests)
        var updates: [String: String] = [:]
        for response in responses {
            if let id = response.clientIdentifier { updates[id] = response.targetText }
        }
        _ = try await tab.webView.callAsyncJavaScript(Self.applyScript, arguments: ["updates": updates],
                                                      in: nil, contentWorld: .defaultClient)
    }

    /// A window, held weakly (closing it ends the watching too).
    final class WeakModel {
        weak var value: BrowserModel?
        init(_ value: BrowserModel?) { self.value = value }
    }

    // Runs in Hush's own script world: the page can't see or tamper with it. Text is only
    // ever set as plain text (nodeValue), never as HTML.
    private static let collectScript = """
    const skip = new Set(['SCRIPT','STYLE','NOSCRIPT','CODE','PRE','TEXTAREA','INPUT','SELECT','OPTION','SVG','MATH','KBD','SAMP','VAR','TEMPLATE']);
    const ok = new Map();
    function allowed(el) {
      if (!el) return true;
      if (ok.has(el)) return ok.get(el);
      const bad = skip.has(el.tagName) || el.isContentEditable || el.getAttribute('translate') === 'no' || el.classList.contains('notranslate');
      const result = !bad && allowed(el.parentElement);
      ok.set(el, result);
      return result;
    }
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    const nodes = [];
    let n;
    while ((n = walker.nextNode()) && nodes.length < limit) {
      const t = n.nodeValue;
      if (t && /\\p{L}/u.test(t) && allowed(n.parentElement)) nodes.push(n);
    }
    const state = { nodes, originals: nodes.map(x => x.nodeValue), lang: document.documentElement.lang,
                    seen: new WeakSet(nodes), dirty: false };
    // Notes when the page adds anything (Ufolio's own text changes aren't additions).
    state.observer = new MutationObserver(() => { state.dirty = true; });
    state.observer.observe(document.body, { childList: true, subtree: true });
    window.__hushTranslation = state;
    return nodes.map(x => x.nodeValue.trim());
    """

    /// Text added since the last look (nothing at all unless the page has changed).
    private static let collectNewScript = """
    const s = window.__hushTranslation;
    if (!s || !s.dirty) return { start: 0, texts: [] };
    s.dirty = false;
    const skip = new Set(['SCRIPT','STYLE','NOSCRIPT','CODE','PRE','TEXTAREA','INPUT','SELECT','OPTION','SVG','MATH','KBD','SAMP','VAR','TEMPLATE']);
    function allowed(el) {
      for (; el; el = el.parentElement) {
        if (skip.has(el.tagName) || el.isContentEditable || el.getAttribute('translate') === 'no' || el.classList.contains('notranslate')) return false;
      }
      return true;
    }
    // At most 20,000 pieces of text per page: an endless feed used to grow this list for good.
    if (s.nodes.length >= 20000) { s.observer.disconnect(); return { start: s.nodes.length, texts: [] }; }
    const start = s.nodes.length, texts = [];
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let n;
    while ((n = walker.nextNode()) && texts.length < limit) {
      if (s.seen.has(n)) continue;
      const t = n.nodeValue;
      if (!t || !/\\p{L}/u.test(t) || !allowed(n.parentElement)) continue;
      s.seen.add(n); s.nodes.push(n); s.originals.push(t); texts.push(t.trim());
    }
    return { start, texts };
    """

    private static let applyScript = """
    const s = window.__hushTranslation;
    if (!s) return;
    for (const [key, text] of Object.entries(updates)) {
      const i = Number(key), node = s.nodes[i], original = s.originals[i];
      if (!node || typeof text !== 'string') continue;
      node.nodeValue = original.match(/^\\s*/)[0] + text + original.match(/\\s*$/)[0];
    }
    """

    private static let restoreScript = """
    const s = window.__hushTranslation;
    if (!s) return;
    if (s.observer) s.observer.disconnect();
    s.nodes.forEach((node, i) => { node.nodeValue = s.originals[i]; });
    window.__hushTranslation = null;
    """
}

/// Invisible view that hosts the translation session (Apple only hands sessions to SwiftUI views).
struct TranslationHost: View {
    @ObservedObject private var translator = PageTranslator.shared

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .translationTask(translator.configuration) { session in
                await translator.run(session)
            }
    }
}

/// The translate button in the address bar.
struct TranslateButton: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        if tab.translation != .none, let language = tab.pageLanguage {
            let from = PageTranslator.name(of: language)
            let to = PageTranslator.name(of: PageTranslator.target)
            Menu {
                switch tab.translation {
                case .translated:
                    // Weakly: macOS keeps the last menu built after the button goes, and it held a
                    // closed tab (page and all) until the menu was next rebuilt.
                    Button("Show Original (\(from))") { [weak tab] in if let tab { PageTranslator.shared.showOriginal(tab) } }
                case .translating:
                    Text("Translating from \(from)…")
                default:
                    Button("Translate to \(to)") { [weak tab] in if let tab { PageTranslator.shared.translate(tab) } }
                }
                if case .failed(let message) = tab.translation {
                    Divider()
                    Text(message)
                }
                Divider()
                if let code = language.languageCode?.identifier {
                    let never = PageTranslator.neverLanguages.contains(code)
                    Button(never ? "Translate \(from) Pages Automatically" : "Never Translate \(from) Automatically") {
                        PageTranslator.setNever(language: code, !never)
                    }
                }
                if let host = tab.url?.host {
                    let never = PageTranslator.isNeverSite(host)
                    Button(never ? "Translate This Site Automatically" : "Never Translate This Site Automatically") {
                        PageTranslator.setNever(site: host, !never)
                    }
                }
                Divider()
                Text("Translated on your Mac. The page never leaves it.")
            } label: {
                Group {
                    if tab.translation == .translating {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "translate")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(tab.translation == .translated ? Color.accentColor : Color.secondary)
                    }
                }
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
            } primaryAction: { [weak tab] in
                guard let tab else { return }
                switch tab.translation {
                case .translated: PageTranslator.shared.showOriginal(tab)
                case .translating: break
                default: PageTranslator.shared.translate(tab)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(tab.translation == .translated ? "Show the original \(from)" : "Translate this \(from) page to \(to)")
        }
    }
}
