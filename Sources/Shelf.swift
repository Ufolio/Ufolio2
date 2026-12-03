import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ImageIO

/// The Shelf (Link Collector): links, pictures and quotes gathered from any page, kept on your Mac.
///
/// Add things by right-clicking a link, picture or selected text (Add … to Shelf), by dragging them
/// onto the shelf, or with Add Page to Shelf. Each item remembers where it came from: a quote opens
/// its page at that very passage. Drag items out into other apps, open every link at once, copy
/// everything as Markdown, export it as a file or share it. Never offered in Stealth windows.
final class Shelf: ObservableObject {
    static let shared = Shelf()

    struct Item: Codable, Identifiable, Equatable {
        enum Kind: String, Codable { case link, image, quote }
        var id = UUID()
        var kind: Kind
        var url: URL
        var title: String
        /// A quote's text.
        var text: String?
        /// The page it came from.
        var source: URL?
        var sourceTitle: String?
        var added = Date()
    }

    @Published private(set) var items: [Item] = []
    private static let limit = 500
    private var file: URL { AppPaths.support.appendingPathComponent("shelf.json") }
    private var saveWork: DispatchWorkItem?

    private init() {
        items = AppPaths.load([Item].self, from: file) ?? []
    }

    // MARK: Adding

    func addLink(_ url: URL, title: String, from page: URL?, pageTitle: String?) {
        guard Self.isWeb(url) else { return }
        // The same link again moves to the top rather than appearing twice.
        items.removeAll { $0.kind == .link && $0.url == url }
        insert(Item(kind: .link, url: url, title: Self.clean(title, or: url.host ?? url.absoluteString), source: page, sourceTitle: pageTitle))
    }

    func addImage(_ url: URL, title: String, from page: URL?, pageTitle: String?) {
        guard Self.isWeb(url) else { return }
        items.removeAll { $0.kind == .image && $0.url == url }
        insert(Item(kind: .image, url: url, title: Self.clean(title, or: url.lastPathComponent), source: page, sourceTitle: pageTitle))
    }

    func addQuote(_ text: String, from page: URL, pageTitle: String?) {
        let quote = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !quote.isEmpty, Self.isWeb(page) else { return }
        let clipped = String(quote.prefix(5_000))
        insert(Item(kind: .quote, url: Self.textFragment(clipped, on: page), title: Self.clean(pageTitle ?? "", or: page.host ?? ""),
                    text: clipped, source: page, sourceTitle: pageTitle))
    }

    private func insert(_ item: Item) {
        items.insert(item, at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
        save()
    }

    func clear() {
        items.removeAll()
        save()
    }

    // MARK: Getting things out

    var markdown: String {
        items.map { item in
            switch item.kind {
            case .link: return "- [\(item.title)](\(item.url.absoluteString))"
            case .image: return "- ![\(item.title)](\(item.url.absoluteString))"
            case .quote:
                let quote = (item.text ?? "").split(separator: "\n").map { "> \($0)" }.joined(separator: "\n")
                return quote + "\n>\n> — [\(item.sourceTitle ?? item.title)](\(item.source?.absoluteString ?? item.url.absoluteString))"
            }
        }.joined(separator: "\n\n")
    }

    /// What an item gives other apps when dragged out or copied.
    static func provider(for item: Item) -> NSItemProvider {
        if item.kind == .quote, let text = item.text { return NSItemProvider(object: text as NSString) }
        return NSItemProvider(object: item.url as NSURL)
    }

    // MARK: Saving

    /// Written a moment after the last change, away from the main thread.
    private func save() {
        saveWork?.cancel()
        let snapshot = items, file = file
        let work = DispatchWorkItem {
            DispatchQueue.global(qos: .utility).async {
                if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: file, options: .atomic) }
            }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    // MARK: Helpers

    private static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    private static func clean(_ text: String, or fallback: String) -> String {
        let t = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        return String((t.isEmpty ? fallback : t).prefix(300))
    }

    /// The page's address pointing at the quote itself (a text fragment: the page opens scrolled to
    /// it, highlighted). Long quotes are matched by their first and last few words.
    static func textFragment(_ text: String, on page: URL) -> URL {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        func enc(_ s: some StringProtocol) -> String {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&,-#")
            return String(s).addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }
        let directive = words.count <= 8
            ? enc(words.joined(separator: " "))
            : enc(words.prefix(4).joined(separator: " ")) + "," + enc(words.suffix(4).joined(separator: " "))
        var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
        parts?.fragment = nil
        guard let base = parts?.url?.absoluteString, let url = URL(string: base + "#:~:text=" + directive) else { return page }
        return url
    }
}

// MARK: - The panel

/// The shelf, sliding in at the page's right edge. Takes links, pictures and text dropped on it.
struct ShelfPanel: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject private var shelf = Shelf.shared
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if shelf.items.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(shelf.items) { item in
                            ShelfCard(item: item) { open(item) }
                                .onDrag { Shelf.provider(for: item) }
                                .contextMenu {
                                    Button("Open") { open(item) }
                                    Button("Open in Background Tab") { model.newTab(url: item.url, select: false) }
                                    Button("Copy") { copy(item) }
                                    Divider()
                                    Button("Remove from Shelf") { withAnimation(.snappy) { shelf.remove(item) } }
                                }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .frame(width: 320)
        .background(VisualEffect(material: .sidebar, blending: .withinWindow))
        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.url, .image, .plainText], isTargeted: $dropTargeted) { providers in
            accept(providers)
            return true
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "tray.full").foregroundStyle(Color.accentColor)
            Text("Shelf").font(.system(size: 14, weight: .semibold))
            if !shelf.items.isEmpty {
                Text("\(shelf.items.count)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Add This Page") { addCurrentPage() }
                    .disabled(model.selectedTab?.url == nil || model.isPrivate)
                Divider()
                Button("Open All Links") {
                    for item in shelf.items.reversed() where item.kind != .quote { model.newTab(url: item.url, select: false) }
                }
                .disabled(!shelf.items.contains { $0.kind != .quote })
                Button("Copy All as Markdown") { copyText(shelf.markdown) }
                Button("Export as Markdown…") { export() }
                Button("Share…") { share() }
                Divider()
                Button("Clear Shelf", role: .destructive) { withAnimation(.snappy) { shelf.clear() } }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 14))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(shelf.items.isEmpty && model.selectedTab?.url == nil)
            Button { withAnimation(.snappy(duration: 0.22)) { model.shelfOpen = false } } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).frame(width: 20, height: 20)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).help("Close the Shelf")
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "tray").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
            Text("Your shelf is empty").font(.system(size: 14, weight: .semibold))
            Text("Right-click a link, picture or selected text and choose Add to Shelf, or drag them here.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal, 28)
            Button("Add This Page") { addCurrentPage() }
                .disabled(model.selectedTab?.url == nil || model.isPrivate)
                .padding(.top, 4)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Actions

    private func open(_ item: Shelf.Item) {
        if let tab = model.selectedTab, tab.isBlank { tab.load(item.url) } else { model.newTab(url: item.url) }
    }

    private func addCurrentPage() {
        guard let tab = model.selectedTab, let url = tab.url else { return }
        Shelf.shared.addLink(url, title: tab.title, from: nil, pageTitle: nil)
    }

    private func copy(_ item: Shelf.Item) {
        copyText(item.kind == .quote ? (item.text ?? "") : item.url.absoluteString)
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Shelf.md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        let text = Shelf.shared.markdown
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func share() {
        guard let view = model.window?.contentView else { return }
        let picker = NSSharingServicePicker(items: [Shelf.shared.markdown])
        picker.show(relativeTo: NSRect(x: view.bounds.maxX - 40, y: view.bounds.maxY - 50, width: 1, height: 1), of: view, preferredEdge: .minY)
    }

    /// Links, pictures and text dropped on the shelf (from a page, or another app).
    private func accept(_ providers: [NSItemProvider]) {
        guard !model.isPrivate else { return }
        let page = model.selectedTab?.url, pageTitle = model.selectedTab?.title
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async {
                        let image = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "svg"].contains(url.pathExtension.lowercased())
                        if image { Shelf.shared.addImage(url, title: "", from: page, pageTitle: pageTitle) }
                        else { Shelf.shared.addLink(url, title: provider.suggestedName ?? "", from: page, pageTitle: pageTitle) }
                    }
                }
            } else if provider.canLoadObject(ofClass: NSString.self) {
                _ = provider.loadObject(ofClass: NSString.self) { text, _ in
                    guard let text = text as? String else { return }
                    DispatchQueue.main.async {
                        if let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.hasPrefix("http") == true {
                            Shelf.shared.addLink(url, title: "", from: page, pageTitle: pageTitle)
                        } else if let page {
                            Shelf.shared.addQuote(text, from: page, pageTitle: pageTitle)
                        }
                    }
                }
            }
        }
    }
}

private struct ShelfCard: View {
    let item: Shelf.Item
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                switch item.kind {
                case .image:
                    ShelfThumbnail(url: item.url)
                    .frame(height: 130).frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                case .quote:
                    Text("“\(item.text ?? "")”")
                        .font(.system(size: 13)).italic()
                        .lineLimit(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .link:
                    EmptyView()
                }
                HStack(spacing: 8) {
                    Favicon(url: item.source ?? item.url, size: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.kind == .quote ? (item.sourceTitle ?? item.title) : item.title)
                            .font(.system(size: 12.5, weight: .medium)).lineLimit(2)
                        Text((item.kind == .link ? item.url.host : item.source?.host ?? item.url.host)?.strippingWWW ?? "")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovering ? 0.08 : 0.045)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(item.kind == .quote ? "Open the page at this quote" : item.url.absoluteString)
    }
}

/// The Shelf's toolbar button.
struct ShelfButton: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject private var shelf = Shelf.shared
    @AppStorage(Prefs.shelfEnabled) private var enabled = true

    var body: some View {
        if enabled && !model.isPrivate {
            Button { withAnimation(.snappy(duration: 0.22)) { model.shelfOpen.toggle() } } label: {
                ToolbarTile(art: shelf.items.isEmpty ? .shelf : .shelfFull, pressed: model.shelfOpen)
            }
            .buttonStyle(.plain)
            .help("Shelf: links, pictures and quotes you’ve collected")
        }
    }
}

extension ShelfThumbnail {
    /// Addresses on this Mac or the local network (localhost, 10/8, 172.16/12, 192.168/16,
    /// link-local, IPv6 private ranges and .local names). IP addresses are read the way macOS
    /// reads them, so shorthand forms (127.1, 0x7f.0.0.1, ::ffff:192.168.1.1) count too.
    static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              !host.isEmpty else { return true }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host.hasSuffix(".lan")
            || host.hasSuffix(".home") || host.hasSuffix(".internal") || host.hasSuffix(".arpa") { return true }
        var v4 = in_addr()
        if inet_aton(host, &v4) != 0 { return isLocalIPv4(UInt32(bigEndian: v4.s_addr)) }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            if b[0..<10].allSatisfy({ $0 == 0 }) && ((b[10] == 0xff && b[11] == 0xff) || (b[10] == 0 && b[11] == 0)) {
                // IPv4-mapped (::ffff:a.b.c.d) or IPv4-compatible (::a.b.c.d, which includes :: and ::1)
                return isLocalIPv4(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
            }
            return (b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80)   // fc00::/7, fe80::/10
        }
        return !host.contains(".")   // a bare name: something on your own network
    }

    private static func isLocalIPv4(_ a: UInt32) -> Bool {
        let first = a >> 24, second = (a >> 16) & 0xff
        switch (first, second) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true   // carrier-grade NAT
        default: return first >= 224        // multicast and reserved
        }
    }

    /// Pictures are fetched without cookies, and never follow a redirect onto your own network.
    static let session = URLSession(configuration: {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return config
    }(), delegate: NoLocalRedirects(), delegateQueue: nil)

    final class NoLocalRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http",
                  !ShelfThumbnail.isLocal(url) else { completionHandler(nil); return }
            completionHandler(request)
        }
    }
}

/// A picture card's image, decoded only at thumbnail size (at most 600 pixels): a large photo
/// decoded at full size can take hundreds of megabytes. Downloads over 20 MB are skipped, and
/// thumbnails are kept in a small cache that macOS empties when memory runs short.
private struct ShelfThumbnail: View {
    let url: URL
    @State private var image: NSImage?
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 60
        return cache
    }()

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Rectangle().fill(Color.primary.opacity(0.06))
                    .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
            }
        }
        .task(id: url) {
            if let cached = Self.cache.object(forKey: url as NSURL) { image = cached; return }
            // Never your own network: a page could offer a "picture" at your router's address, and
            // Ufolio itself (not the page) would have asked for it every time the Shelf showed it.
            guard !Self.isLocal(url) else { return }
            var request = URLRequest(url: url, timeoutInterval: 20)
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            guard let (data, response) = try? await Self.session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count < 20_000_000 else { return }
            let thumb = await Task.detached(priority: .utility) { () -> NSImage? in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                          kCGImageSourceCreateThumbnailFromImageAlways: true,
                          kCGImageSourceThumbnailMaxPixelSize: 600,
                          kCGImageSourceCreateThumbnailWithTransform: true,
                      ] as CFDictionary) else { return nil }
                return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }.value
            if let thumb { Self.cache.setObject(thumb, forKey: url as NSURL); image = thumb }
        }
    }
}
