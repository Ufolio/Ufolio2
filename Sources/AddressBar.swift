import SwiftUI
import AppKit

/// The rounded address field in the middle of the toolbar.
/// Shows the site's name while browsing and the full address while typing.
struct AddressBar: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject var tab: BrowserTab
    @ObservedObject var suggestions: SuggestionsModel
    /// This tab's profile's bookmarks (for the star).
    @ObservedObject private var bookmarks: BookmarkStore
    @AppStorage(Prefs.showFullAddress) private var showFullAddress = false
    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    let onGo: (String) -> Void

    init(model: BrowserModel, tab: BrowserTab, suggestions: SuggestionsModel, onGo: @escaping (String) -> Void) {
        _model = ObservedObject(wrappedValue: model)
        _tab = ObservedObject(wrappedValue: tab)
        _suggestions = ObservedObject(wrappedValue: suggestions)
        _bookmarks = ObservedObject(wrappedValue: BookmarkStore.store(for: tab.profileID))
        self.onGo = onGo
    }

    @State private var text = ""
    @State private var isEditing = false
    @State private var hovering = false

    private var displayText: String { display(tab.url, hovering: hovering) }

    /// The site's name normally; the full address while the pointer is over the bar.
    private func display(_ url: URL?, hovering: Bool = false) -> String {
        guard let url else { return "" }
        if showFullAddress || hovering { return url.absoluteString }
        return url.host.map { Self.readableHost($0).strippingWWW } ?? url.absoluteString
    }

    /// An international name shown as written ("münchen.de", not "xn--mnchen-3ya.de") when it
    /// uses only Latin letters, accented or not. Anything else stays in its raw form, so a name
    /// mixing alphabets to look like another site can't hide.
    static func readableHost(_ host: String) -> String {
        guard host.lowercased().contains("xn--"), Lookalike.check(host: host) == nil else { return host }
        let decoded = Punycode.decodeHost(host)
        let latin = decoded.unicodeScalars.allSatisfy { s in
            s.isASCII ? (s.properties.isAlphabetic || ("0"..."9").contains(s) || s == "-" || s == ".")
                      : (0x00C0...0x024F).contains(s.value) && s.value != 0x00D7 && s.value != 0x00F7
        }
        return latin ? decoded : host
    }

    private var isBookmarked: Bool {
        tab.url.map { bookmarks.contains($0) } ?? false
    }

    var body: some View {
        HStack(spacing: 6) {
            // The padlock (or globe): click for Site Settings. One view whatever it shows: swapping
            // it for another while its tooltip was due could bring Ufolio down (see TabStrip).
            Button { if siteHost != nil { showSiteSettings.toggle() } } label: {
                Image(systemName: leadingSymbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(showSiteSettings ? Color.accentColor : .secondary)
                    .frame(width: 14, height: 18)
                    // Loading: a thin ring filling round the padlock, in place of a line racing
                    // across the top of the page. Gone once the page is in.
                    .overlay { LoadingRing(tab: tab) }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(siteHost != nil)
            .help(siteHost == nil ? "" : (leadingSymbol == "lock.open" ? "Parts of this page aren’t sent securely. "
                   : leadingSymbol == "lock.fill" ? "Secure connection. " : "") + "Click for Site Settings")
            .accessibilityLabel((leadingSymbol == "lock.open" ? "Not fully secure" : leadingSymbol == "lock.fill" ? "Secure connection" : "Website") + ", Site Settings")
            .accessibilityHidden(siteHost == nil)
            .butterPopover(isPresented: $showSiteSettings) {
                if let host = siteHost { SiteSettingsPanel(host: host, privately: model.isPrivate) }
            }

            AddressTextField(
                register: { [weak model] field in model?.addressField = field },
                text: $text,
                isEditing: $isEditing,
                placeholder: "Search \((SearchEngine(rawValue: engine) ?? .google).name) or enter a website",
                centered: Reborn.isOn && !isEditing,
                focusToken: model.addressFocusToken,
                onBeginEditing: {
                    text = tab.url?.absoluteString ?? ""
                    suggestions.activate()
                },
                onChange: { suggestions.update(query: $0) },
                onSubmit: {
                    let chosen = suggestions.selected?.text ?? text
                    onGo(chosen)
                },
                onMove: { suggestions.move(by: $0) },
                onCancel: {
                    if suggestions.isVisible {
                        suggestions.dismiss()
                        return false
                    }
                    text = displayText
                    // Back to the page, so Space and the arrow keys scroll it again (focus used to go nowhere).
                    if let page = model.selectedTab?.webView, !(model.selectedTab?.isBlank ?? true) {
                        DispatchQueue.main.async { page.window?.makeFirstResponder(page) }
                    }
                    return true
                },
                onEndEditing: {
                    text = displayText
                    suggestions.dismiss()
                },
                onPasteAndGo: { pasted in
                    suggestions.dismiss()
                    onGo(pasted)
                }
            )

            if tab.url != nil && !isEditing {
                ReaderButton(tab: tab)
                TranslateButton(tab: tab)
                if tab.canPictureInPicture { PiPAddressButton(tab: tab) }
                Button { model.toggleBookmarkForSelectedTab() } label: {
                    Image(systemName: isBookmarked ? "star.fill" : "star")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(isBookmarked ? Color.yellow : Color.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isBookmarked ? "Remove Bookmark (⌘D)" : "Bookmark This Page (⌘D)")
                .accessibilityLabel(isBookmarked ? "Remove Bookmark" : "Bookmark This Page")
                .opacity(hovering || isBookmarked ? 1 : 0)
                // Force Field for this site: what it stopped, and its switch (click for the panel).
                // (Reborn has Force Field in the toolbar instead.)
                if !Reborn.isOn, tab.url?.scheme?.hasPrefix("http") == true { ShieldsButton(tab: tab) }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Reborn.isOn ? 40 : Chrome.controlHeight)
        .background {
            if Reborn.isOn {
                // Reborn: a soft grey pill on the white toolbar; white with a fine ring while typing.
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isEditing ? Color(nsColor: .textBackgroundColor) : Reborn.pill.opacity(hovering ? 1 : 0.92))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(isEditing ? 0.45 : 0), lineWidth: 1.5))
                    .shadow(color: .black.opacity(isEditing ? 0.08 : 0), radius: 8, y: 2)
            }
        }
        .background(
            Capsule()
                // On macOS 26 the bar is Liquid Glass (below), so it's only tinted while typing.
                .fill(isEditing ? Color(nsColor: .textBackgroundColor)
                      : LiquidGlass.isOn ? Color.clear : Color.primary.opacity(hovering ? 0.08 : 0.055))
                // On the field's shape, not the field: around the text being typed, the whole bar
                // was drawn off-screen again for every letter.
                .shadow(color: .black.opacity(isEditing ? 0.08 : 0), radius: 6, y: 2)
                .opacity(Reborn.isOn ? 0 : 1)
        )
        // Always applied (not only while idle), so the field is never rebuilt and never loses focus.
        // (Reborn's pill sits on white, not glass.)
        .modifier(AddressGlass())
        // (No coloured ring while typing: the bar turning light is enough, and the ring outlined it.)
        .onHover { inside in
            hovering = inside
            if !isEditing { text = display(model.selectedTab?.url, hovering: inside) }
        }
        .animation(.easeOut(duration: 0.15), value: isEditing)
        .animation(.snappy(duration: 0.16), value: hovering)
        .onAppear { text = displayText }
        // onChange actions can still see the previous values, so always use the new value
        // or read the selected tab from the model, never the captured `tab`.
        .onChange(of: tab.url) { _, newURL in
            // A page arriving while the bar is focused but untouched (e.g. a link from another app).
            if !isEditing || text.isEmpty { text = display(newURL, hovering: hovering) }
        }
        // Switching tabs must show the new tab's address (or nothing, for a new tab).
        // (Even while typing: half-typed text used to follow you to the other tab, where Return
        // then opened it.)
        .onChange(of: isEditing) { _, editing in if editing { showSiteSettings = false } }
        .onChange(of: tab.id) { _, _ in
            showSiteSettings = false
            text = display(model.selectedTab?.url, hovering: hovering)
            suggestions.dismiss()
        }
        .onChange(of: showFullAddress) { _, _ in if !isEditing { text = display(model.selectedTab?.url, hovering: hovering) } }
    }

    @State private var showSiteSettings = false
    /// The site, when there's one to have settings for (not while typing, not a blank tab).
    private var siteHost: String? {
        guard !isEditing, let url = tab.url, url.scheme?.hasPrefix("http") == true, let host = url.host, !host.isEmpty else { return nil }
        return host
    }

    private var leadingSymbol: String {
        if isEditing || tab.url == nil { return "magnifyingglass" }
        guard tab.url?.scheme == "https" else { return "globe" }
        // Secure address, but parts of the page came over plain http: an open padlock, honestly.
        return tab.isSecure || tab.isLoading ? "lock.fill" : "lock.open"
    }
}

/// An NSTextField wrapper, so the arrow keys, Return and Esc can drive the suggestions.
struct AddressTextField: NSViewRepresentable {
    /// Hands the field to its window, so "focus the address bar" can go straight to it.
    var register: (NSTextField) -> Void = { _ in }
    @Binding var text: String
    @Binding var isEditing: Bool
    let placeholder: String
    let centered: Bool
    let focusToken: Int
    let onBeginEditing: () -> Void
    let onChange: (String) -> Void
    let onSubmit: () -> Void
    let onMove: (Int) -> Void
    /// Return true to leave the field (give focus back to the page).
    let onCancel: () -> Bool
    let onEndEditing: () -> Void
    /// Paste and Go: straight to what was pasted (never a suggestion that happened to be selected).
    var onPasteAndGo: ((String) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FocusTextField {
        let field = FocusTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.identifier = BrowserModel.addressFieldID
        register(field)
        field.onPasteAndGo = { [weak field, weak coordinator = context.coordinator] text in
            guard let field, let coordinator else { return }
            field.stringValue = text
            coordinator.parent.text = text
            if let go = coordinator.parent.onPasteAndGo { go(text) } else { coordinator.parent.onSubmit() }
            field.window?.makeFirstResponder(nil)
        }
        field.onFocus = { [weak field, weak coordinator = context.coordinator] in
            guard let field, let coordinator else { return }
            coordinator.beginEditing(field)
        }
        return field
    }

    func updateNSView(_ field: FocusTextField, context: Context) {
        context.coordinator.parent = self
        // Follow the toolbar's light or dark look (a Stealth window is always dark).
        let look = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
        if field.appearance?.name != look?.name { field.appearance = look }
        if field.stringValue != text { field.setText(text) }
        let alignment: NSTextAlignment = centered ? .center : .left
        if field.alignment != alignment { field.alignment = alignment }   // re-setting it can drop the selection
        register(field)
        // (Focusing is done directly by BrowserModel.focusAddressBar, which checks it worked.)
        context.coordinator.lastFocusToken = focusToken
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AddressTextField
        var lastFocusToken: Int

        init(_ parent: AddressTextField) {
            self.parent = parent
            self.lastFocusToken = parent.focusToken
        }

        func beginEditing(_ field: NSTextField) {
            guard !parent.isEditing else { return }
            parent.isEditing = true
            parent.onBeginEditing()
            if field.alignment != .left { field.alignment = .left }
            DispatchQueue.main.async { (field as? FocusTextField)?.selectEverything() }
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            (field as? FocusTextField)?.keepAllSelected = false   // you're typing now
            parent.text = field.stringValue
            parent.onChange(field.stringValue)
        }

        func controlTextDidEndEditing(_ note: Notification) {
            parent.isEditing = false
            parent.onEndEditing()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMove(-1); return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMove(1); return true
            // ⌥Return and ⌃Return go too: they put a line break into the address instead.
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)),
                 #selector(NSResponder.insertLineBreak(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                if parent.onCancel() {
                    control.window?.makeFirstResponder(nil)
                }
                return true
            default:
                return false
            }
        }
    }
}

final class FocusTextField: NSTextField {
    var onFocus: (() -> Void)?
    /// Paste and Go: opens what's on the clipboard straight away.
    var onPasteAndGo: ((String) -> Void)?

    /// What's on the clipboard, as one line (nil: nothing to paste).
    private var clipboardText: String? {
        // Only the start of a big clipboard: splitting megabytes of copied text on every
        // right-click held the main thread, and no address or search is that long.
        let text = NSPasteboard.general.string(forType: .string).map { String($0.prefix(2048)) }?
            .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return text?.isEmpty == false ? text : nil
    }

    /// "Paste and Go" for an address, "Paste and Search" for anything else (as in Safari).
    private func pasteAndGoItem() -> NSMenuItem? {
        guard let text = clipboardText else { return nil }
        let item = NSMenuItem(title: URLResolver.looksLikeAddress(text) ? "Paste and Go" : "Paste and Search",
                              action: #selector(pasteAndGo(_:)), keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func pasteAndGo(_ sender: Any?) {
        guard let text = clipboardText else { return }
        onPasteAndGo?(text)
    }

    // Right-click while typing: the usual menu, with Paste and Go under Paste.
    @objc func textView(_ view: NSTextView, menu: NSMenu, for event: NSEvent, at charIndex: Int) -> NSMenu? {
        guard let item = pasteAndGoItem() else { return menu }
        let paste = menu.items.firstIndex { $0.action == #selector(NSText.paste(_:)) }
        menu.insertItem(item, at: paste.map { $0 + 1 } ?? 0)
        return menu
    }

    // Right-click on the address bar when it isn't being typed in.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard currentEditor() == nil else { return super.menu(for: event) }
        let menu = NSMenu()
        if let item = pasteAndGoItem() { menu.addItem(item) }
        return menu.items.isEmpty ? super.menu(for: event) : menu
    }
    /// While true, the whole address stays selected, whatever else redraws or updates the
    /// field. It ends when you type, press a key or click inside the field again.
    var keepAllSelected = false
    private var selectionObserver: NSObjectProtocol?
    private var eventMonitor: Any?
    /// The click that gave the field focus. macOS focuses a clicked field *before* handing it
    /// the click, so without this the focusing click would look like a second click inside.
    private var focusingClick: TimeInterval?

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            keepAllSelected = true
            let event = NSApp.currentEvent
            focusingClick = event?.type == .leftMouseDown ? event?.timestamp : nil
            onFocus?()
            selectEverything()
            startGuarding()
        }
        return ok
    }

    // The first click into the field selects the whole address, like Safari, so you can copy
    // it or type over it. A second click places the cursor as usual.
    override func mouseDown(with event: NSEvent) {
        // The click that focuses the field selects the whole address (and keeps it selected
        // through the release). Only a later click places the cursor.
        if currentEditor() == nil || event.timestamp == focusingClick {
            if currentEditor() == nil { window?.makeFirstResponder(self) }
            focusingClick = event.timestamp
            keepAllSelected = true
            selectEverything()
            return
        }
        keepAllSelected = false
        super.mouseDown(with: event)
    }

    override func textDidEndEditing(_ notification: Notification) {
        stopGuarding()
        super.textDidEndEditing(notification)
    }

    func selectEverything() {
        guard let editor = currentEditor() else { return }
        let all = NSRange(location: 0, length: (editor.string as NSString).length)
        if editor.selectedRange != all { editor.selectedRange = all }
    }

    /// Puts in new text, keeping everything selected if the field has just been focused.
    func setText(_ text: String) {
        stringValue = text
        if keepAllSelected { selectEverything() }
    }

    /// Keeps the address selected until you do something with it.
    private func startGuarding() {
        stopGuarding()
        if let editor = currentEditor() {
            selectionObserver = NotificationCenter.default.addObserver(
                forName: NSTextView.didChangeSelectionNotification, object: editor, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.keepAllSelected else { return }
                    // Something moved the selection on its own: select everything again.
                    DispatchQueue.main.async { if self.keepAllSelected { self.selectEverything() } }
                }
            }
        }
        // Your own typing, keys or a click inside the field end it (seen before they're handled).
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.keepAllSelected, event.window === self.window else { return event }
            if event.type == .keyDown {
                self.keepAllSelected = false
            } else {
                let point = self.convert(event.locationInWindow, from: nil)
                if self.bounds.contains(point), self.currentEditor() != nil, event.timestamp != self.focusingClick {
                    self.keepAllSelected = false
                }
            }
            return event
        }
    }

    private func stopGuarding() {
        keepAllSelected = false
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        selectionObserver = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
    }

    deinit {
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
    }
}

/// Turns what was typed into a URL: a web address if it looks like one, otherwise a Google search.
enum URLResolver {
    static func resolve(_ raw: String) -> URL? {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        // Pasted text with line breaks (a long link wrapped in an email, or a few lines of text)
        // used to do nothing at all: a link is joined back up, anything else searched as one line.
        if input.contains(where: \.isNewline) {
            let joined = input.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.joined()
            if joined.contains("://") || looksLikeAddress(joined) {
                input = joined
            } else {
                input = input.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.joined(separator: " ")
            }
        }

        if let url = URL(string: input), let scheme = url.scheme?.lowercased(),
           ["http", "https", "file", "about"].contains(scheme) {
            return url
        }
        if looksLikeAddress(input) {
            let url = addressURL(input)
            if let url { lastGuess = (url, input) }
            return url
        }
        return searchURL(for: input)
    }

    /// The last address guessed from typed text (e.g. "node.js" → https://node.js). If no such
    /// server exists, the tab searches for the text instead (see BrowserTab).
    static var lastGuess: (url: URL, text: String)?

    /// The web address typed text stands for (no record of the guess is kept: see resolve()).
    static func addressURL(_ input: String) -> URL? {
        // Local servers usually don't do HTTPS.
        let site = input.split(maxSplits: 1, whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? ""
        let host = String(site.split(separator: ":").first ?? "")
        let local = host.lowercased() == "localhost" || host.lowercased().hasSuffix(".local") || isIPv4(host) || site.hasPrefix("[")
        return URL(string: (local ? "http://" : "https://") + input)
    }

    static func searchURL(for query: String) -> URL? {
        SearchEngine.current.searchURL(query)
    }

    static func looksLikeAddress(_ s: String) -> Bool {
        if s.contains(" ") { return false }
        // The site part ends at the first / ? or # ("example.com?q=1" and "example.com#top" used
        // to be searched for instead of opened).
        let host = s.split(maxSplits: 1, whereSeparator: { "/?#".contains($0) }).first.map(String.init) ?? s
        // An email address is searched for, as in other browsers (it used to open the site,
        // signing in as the name before the @).
        if host.contains("@") { return false }
        // An IPv6 address in brackets, like [::1]:8080.
        if host.hasPrefix("["), let close = host.firstIndex(of: "]"), host.distance(from: host.startIndex, to: close) > 2 { return true }
        let hostOnly = host.split(separator: ":").first.map(String.init) ?? host
        if hostOnly.lowercased() == "localhost" { return true }
        // Numbers only count as an address when they're a whole IP address: "3.14" or "10.50"
        // used to open http://3.14 (an IP address) instead of searching.
        if isIPv4(hostOnly) { return true }
        let parts = hostOnly.split(separator: ".")
        guard parts.count >= 2, let tld = parts.last, tld.count >= 2 else { return false }
        // An international ending in its encoded form (.xn--p1ai is .рф) counts too: it used to be
        // searched for, as it has digits and dashes.
        if tld.lowercased().hasPrefix("xn--"), tld.count > 4 { return tld.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }
        return tld.allSatisfy { $0.isLetter }
    }

    /// Four numbers from 0 to 255, like 192.168.1.1.
    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3 && part.allSatisfy(\.isASCII) && (Int(part).map { (0...255).contains($0) } ?? false)
        }
    }
}

/// How far the page has loaded: a ring round the padlock, filling clockwise from the top over a
/// faint track, fading away once it's done.
private struct LoadingRing: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        let shown = tab.isLoading && tab.url != nil
        ZStack {
            Circle().stroke(Color.primary.opacity(0.1), lineWidth: 1.5)
            Circle()
                .trim(from: 0, to: max(0.06, min(1, tab.progress)))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.3), value: tab.progress)
        }
        .frame(width: 19, height: 19)
        .opacity(shown ? 1 : 0)
        .animation(.easeOut(duration: 0.35), value: shown)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Liquid Glass round the address bar, except in Reborn (its grey pill sits on white).
private struct AddressGlass: ViewModifier {
    func body(content: Content) -> some View {
        if Reborn.isOn { content } else { content.liquidGlassOnly(in: Capsule()) }
    }
}
