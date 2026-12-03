import SwiftUI
import UniformTypeIdentifiers

// The start page hub: a big search box, breaking news that flips over, and cards (weather,
// markets, favourites…) you can drag into any order or remove with ×.

// MARK: - The cards

/// Every card the hub can show, in the order a new start page has them.
enum HubWidget: String, CaseIterable, Identifiable {
    case bulletin, weather, markets, favourites, otherMacs, notes, suggestions, downloads, closed, privacy, news
    var id: String { rawValue }

    var title: String {
        switch self {
        case .bulletin: return "Breaking News"
        case .weather: return "Weather"
        case .markets: return "Markets"
        case .favourites: return "Favourites"
        case .otherMacs: return "On Your Other Macs"
        case .suggestions: return "Suggestions"
        case .notes: return "Notes"
        case .downloads: return "Downloads"
        case .closed: return "Recently Closed Tabs"
        case .privacy: return "Privacy Report"
        case .news: return "News"
        }
    }

    var symbol: String {
        switch self {
        case .bulletin: return "bolt.horizontal.fill"
        case .weather: return "cloud.sun.fill"
        case .markets: return "chart.line.uptrend.xyaxis"
        case .favourites: return "star.fill"
        case .otherMacs: return "laptopcomputer.and.iphone"
        case .suggestions: return "sparkles"
        case .notes: return "note.text"
        case .downloads: return "arrow.down.circle.fill"
        case .closed: return "clock.arrow.circlepath"
        case .privacy: return "hand.raised.fill"
        case .news: return "newspaper.fill"
        }
    }

    /// Its size until you choose another.
    var defaultSize: HubSize {
        switch self {
        case .weather, .notes, .downloads, .privacy: return .small
        case .markets, .otherMacs, .favourites, .suggestions: return .medium
        default: return .large
        }
    }

    /// Sizes as saved ("weather:1,markets:2"), with each card's own default for the rest.
    static func sizes(from saved: String) -> [HubWidget: HubSize] {
        var result: [HubWidget: HubSize] = [:]
        for pair in saved.split(separator: ",") {
            let parts = pair.split(separator: ":")
            guard parts.count == 2, let widget = HubWidget(rawValue: String(parts[0])),
                  let units = Int(parts[1]), let size = HubSize(rawValue: units) else { continue }
            result[widget] = size
        }
        return result
    }

    static func saving(_ sizes: [HubWidget: HubSize]) -> String {
        allCases.compactMap { w in sizes[w].map { "\(w.rawValue):\($0.rawValue)" } }.joined(separator: ",")
    }

    /// The setting that shows or hides it (the same switches as Settings › Appearance › Start page).
    var pref: String {
        switch self {
        case .bulletin: return Prefs.startBulletin
        case .weather: return Prefs.startWeather
        case .markets: return Prefs.startMarkets
        case .favourites: return Prefs.startBookmarks
        case .otherMacs: return Prefs.startOtherMacs
        case .suggestions: return Prefs.startFrequent
        case .notes: return Prefs.startNotes
        case .downloads: return Prefs.startDownloads
        case .closed: return Prefs.startRecentlyClosed
        case .privacy: return Prefs.startPrivacyReport
        case .news: return Prefs.startNews
        }
    }

    /// The saved order, with any card it doesn't mention yet in its usual place.
    static func order(from saved: String) -> [HubWidget] {
        var result = saved.split(separator: ",").compactMap { HubWidget(rawValue: String($0)) }
        var seen = Set<HubWidget>()
        result = result.filter { seen.insert($0).inserted }
        for widget in allCases where !seen.contains(widget) {
            // Just after the card that comes before it by default.
            if let before = allCases.prefix(while: { $0 != widget }).last, let i = result.firstIndex(of: before) {
                result.insert(widget, at: i + 1)
            } else {
                result.insert(widget, at: 0)
            }
            seen.insert(widget)
        }
        return result
    }

    /// Cards as rows three units wide, side by side wherever they fit. A card too wide for the
    /// space left in a row lets the next card that does fit move up into the gap, and a row that
    /// still isn't full has its last card widened to the edge, so there are never holes.
    static func rows(_ widgets: [HubWidget], size: (HubWidget) -> HubSize) -> [[HubSlot]] {
        var rows: [[HubSlot]] = []
        var waiting = widgets
        while !waiting.isEmpty {
            var row: [HubSlot] = []
            var used = 0
            var i = 0
            while i < waiting.count, used < 3 {
                let units = size(waiting[i]).rawValue
                if used + units <= 3 {
                    row.append(HubSlot(widget: waiting[i], units: units))
                    used += units
                    waiting.remove(at: i)
                } else if row.isEmpty {
                    i += 1
                } else {
                    // Look only a little way ahead, so the order you chose still mostly holds.
                    if i >= 2 { break }
                    i += 1
                }
            }
            if used < 3, let last = row.indices.last { row[last].units += 3 - used }
            rows.append(row)
        }
        return rows
    }
}

/// A card's place in a row: how many thirds of the width it takes there.
struct HubSlot: Hashable, Identifiable {
    let widget: HubWidget
    var units: Int
    var id: HubWidget { widget }
    var size: HubSize { HubSize(rawValue: min(max(units, 1), 3)) ?? .large }
}

/// A card's size: a third, two thirds or the whole width.
enum HubSize: Int, CaseIterable, Identifiable {
    case small = 1, medium = 2, large = 3
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }
    var symbol: String {
        switch self {
        case .small: return "square"
        case .medium: return "rectangle"
        case .large: return "rectangle.split.3x1"
        }
    }
}

/// How many thirds of the row a card takes.
private struct HubUnitsKey: LayoutValueKey { static let defaultValue = 3 }

extension View {
    func hubUnits(_ units: Int) -> some View { layoutValue(key: HubUnitsKey.self, value: units) }
}

/// A row of cards on a three-column grid: each card a third, two thirds or the whole width,
/// all as tall as the tallest, from the left.
struct HubRowLayout: Layout {
    var spacing: CGFloat = 24
    /// Narrower than this, a row's cards go one above the other, each the full width.
    private static let stackBelow: CGFloat = 620

    private func widths(_ total: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        if total < Self.stackBelow { return subviews.map { _ in total } }
        let unit = max(0, (total - spacing * 2) / 3)
        return subviews.map { view in
            let u = CGFloat(min(max(view[HubUnitsKey.self], 1), 3))
            return unit * u + spacing * (u - 1)
        }
    }

    private func heights(_ total: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        zip(subviews, widths(total, subviews)).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 900
        let h = heights(total, subviews)
        let height = total < Self.stackBelow ? h.reduce(0, +) + spacing * CGFloat(max(h.count - 1, 0)) : (h.max() ?? 0)
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let stacked = bounds.width < Self.stackBelow
        let h = stacked ? heights(bounds.width, subviews) : []
        var point = CGPoint(x: bounds.minX, y: bounds.minY)
        for (i, (view, width)) in zip(subviews, widths(bounds.width, subviews)).enumerated() {
            view.place(at: point, anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: stacked ? h[i] : bounds.height))
            if stacked { point.y += h[i] + spacing } else { point.x += width + spacing }
        }
    }
}

/// A start-page section in the original style: a big title straight on the frosting, its
/// content underneath, and a × beside the title on hover. The whole section can be dragged.
struct HubCard<Content: View>: View {
    let widget: HubWidget
    var accessory: AnyView? = nil
    let size: HubSize
    let onResize: (HubSize) -> Void
    let onRemove: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(widget.title)
                    .font(.system(size: 21, weight: .semibold))
                    .tracking(-0.45)
                    .lineLimit(1)
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.1)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)   // an invisible × mustn't remove the card
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                // No tooltip: the section goes as it's clicked (a tooltip on a view that's gone can crash).
                .accessibilityLabel("Remove \(widget.title)")
                Menu {
                    sizeChoices
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(Color.primary.opacity(0.1)))
                        .contentShape(Circle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                .accessibilityLabel("Resize \(widget.title)")
                Spacer(minLength: 8)
                if let accessory { accessory }
            }
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .contextMenu {
            sizeChoices
            Divider()
            Button("Remove \(widget.title)", action: onRemove)
        }
    }

    @ViewBuilder private var sizeChoices: some View {
        ForEach(HubSize.allCases) { choice in
            Button {
                onResize(choice)
            } label: {
                if choice == size { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
            }
        }
    }
}

/// A card's size, for content that lays itself out differently when small.
private struct HubSizeKey: EnvironmentKey { static let defaultValue = HubSize.large }
extension EnvironmentValues {
    var hubSize: HubSize {
        get { self[HubSizeKey.self] }
        set { self[HubSizeKey.self] = newValue }
    }
}

/// The soft box the original start page used for its Privacy Report, for content that needs one
/// (weather, markets, notes). A plain tint: nothing to redraw while scrolling.
struct HubBox: ViewModifier {
    var padding: CGFloat = 18
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(shape.fill(Color.primary.opacity(0.07)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.06)))
    }
}

extension View {
    func hubBox(padding: CGFloat = 18) -> some View { modifier(HubBox(padding: padding)) }
}

/// The hub's frosted glass: a real blur of what's behind, a faint tint and a fine bright edge.
/// No shadow: a shadow under frosted glass made the Mac redraw the whole card off-screen on every
/// frame of a scroll, which is what made scrolling stutter. The edge gives the lift instead.
struct HubGlass: View {
    var cornerRadius: CGFloat
    var lifted = false
    var material: Material = .ultraThinMaterial
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = scheme == .dark
        shape
            .fill(material)
            .overlay(shape.fill(dark ? Color.white.opacity(lifted ? 0.07 : 0.03) : Color.white.opacity(lifted ? 0.28 : 0.18)))
            .overlay(shape.strokeBorder(
                LinearGradient(colors: dark ? [.white.opacity(lifted ? 0.3 : 0.2), .white.opacity(0.06)]
                                            : [.white.opacity(0.9), .black.opacity(0.06)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1))
    }
}

/// Moves a card while it's dragged over another, so the others glide out of its way.
struct HubDropDelegate: DropDelegate {
    let target: HubWidget
    @Binding var order: [HubWidget]
    @Binding var dragging: HubWidget?
    let save: () -> Void

    func dropEntered(info: DropInfo) {
        guard let dragging, dragging != target,
              let from = order.firstIndex(of: dragging), let to = order.firstIndex(of: target) else { return }
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
            order.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    // Only a card being moved: text dragged in from elsewhere isn't taken.
    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: dragging == nil ? .forbidden : .move) }

    func performDrop(info: DropInfo) -> Bool {
        guard dragging != nil else { return false }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { dragging = nil }
        save()
        return true
    }
}

// MARK: - Search

/// The big search box, with live suggestions as you type (the chosen search engine's, Google
/// unless you've picked another, plus your bookmarks and history).
struct HubSearchField: View {
    let model: BrowserModel
    @StateObject private var suggestions = SuggestionsModel()
    @State private var text = ""
    @FocusState private var focused: Bool
    /// Watched so the prompt names a newly chosen search engine straight away.
    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("", text: $text, prompt: Text("Search \((SearchEngine(rawValue: engine) ?? .google).name) or type an address"))
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($focused)
                .accessibilityLabel("Search or enter website address")
                .onSubmit(go)
                .onKeyPress(.downArrow) { suggestions.move(by: 1); return .handled }
                .onKeyPress(.upArrow) { suggestions.move(by: -1); return .handled }
                .onKeyPress(.escape) {
                    if text.isEmpty { focused = false } else { text = "" }
                    suggestions.dismiss()
                    return .handled
                }
            if !text.isEmpty {
                Button { text = ""; suggestions.dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
            }
        }
        .padding(.horizontal, 22)
        .frame(height: 56)
        .background(HubGlass(cornerRadius: 28, lifted: focused, material: .regularMaterial))
        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(focused ? 0.75 : 0), lineWidth: 2))
        .animation(.easeOut(duration: 0.18), value: focused)
        .overlay(alignment: .top) {
            if focused && suggestions.isVisible {
                SuggestionList(suggestions: suggestions) { item in
                    text = item.text
                    go()
                }
                .offset(y: 64)
                .transition(.opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: suggestions.isVisible && focused)
        .zIndex(10)
        .onAppear { suggestions.browser = model }
        .onChange(of: text) { _, new in
            if new.trimmingCharacters(in: .whitespaces).isEmpty { suggestions.dismiss() } else { suggestions.update(query: new) }
        }
        .onChange(of: focused) { _, now in
            if now { suggestions.activate(); if !text.isEmpty { suggestions.update(query: text) } }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { if !focused { suggestions.dismiss() } } }
        }
    }

    private func go() {
        // Trimmed: a pasted address with a stray space or line break at either end still opens.
        let chosen = (suggestions.selected?.text ?? text).trimmingCharacters(in: .whitespacesAndNewlines)
        suggestions.dismiss()
        guard !chosen.isEmpty, let url = URLResolver.resolve(chosen) else { return }
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        model.open(url, inNewTab: flags.contains(.command))
        text = ""
    }
}

// MARK: - Breaking news

/// Breaking headlines for the start page, by topic: GB News first, then Sky News, then the BBC.
/// Local news comes from Google News's public feed for the town you set in Personalise (only the
/// town's name is sent). Fetched by Ufolio itself, without cookies, every ten minutes at most.
@MainActor
final class BulletinStore: ObservableObject {
    static let shared = BulletinStore()

    enum Topic: String, CaseIterable, Identifiable {
        case uk, local, world, politics, business, sport, tech
        var id: String { rawValue }
        var title: String {
            switch self {
            case .uk: return "UK"
            case .local: return "Local"
            case .world: return "World"
            case .politics: return "Politics"
            case .business: return "Business"
            case .sport: return "Sport"
            case .tech: return "Tech"
            }
        }
    }

    @Published private(set) var headlines: [NewsArticle] = []
    @Published private(set) var loading = false
    @Published private(set) var updated: Date?
    private var fetchedFor: String?
    private var inFlight = Set<String>()
    private var cache: [String: (Date, [NewsArticle])] = [:]

    private static func source(_ name: String, _ feed: String, _ site: String) -> NewsSource {
        NewsSource(name: name, feed: URL(string: feed)!, site: URL(string: site)!, channel: .top)
    }

    /// Each topic's feeds, in order: GB News, then Sky News, then the BBC.
    private static func sources(_ topic: Topic) -> [NewsSource] {
        switch topic {
        case .uk, .local:
            return [source("GB News", "https://www.gbnews.com/feeds/news.rss", "https://www.gbnews.com"),
                    source("Sky News", "https://feeds.skynews.com/feeds/rss/home.xml", "https://news.sky.com"),
                    source("BBC News", "https://feeds.bbci.co.uk/news/rss.xml", "https://www.bbc.co.uk/news")]
        case .world:
            return [source("GB News", "https://www.gbnews.com/feeds/news/world.rss", "https://www.gbnews.com"),
                    source("Sky News", "https://feeds.skynews.com/feeds/rss/world.xml", "https://news.sky.com"),
                    source("BBC News", "https://feeds.bbci.co.uk/news/world/rss.xml", "https://www.bbc.co.uk/news")]
        case .politics:
            return [source("GB News", "https://www.gbnews.com/feeds/politics.rss", "https://www.gbnews.com"),
                    source("Sky News", "https://feeds.skynews.com/feeds/rss/politics.xml", "https://news.sky.com"),
                    source("BBC News", "https://feeds.bbci.co.uk/news/politics/rss.xml", "https://www.bbc.co.uk/news")]
        case .business:
            return [source("GB News", "https://www.gbnews.com/feeds/money.rss", "https://www.gbnews.com"),
                    source("Sky News", "https://feeds.skynews.com/feeds/rss/business.xml", "https://news.sky.com"),
                    source("BBC News", "https://feeds.bbci.co.uk/news/business/rss.xml", "https://www.bbc.co.uk/news")]
        case .sport:
            return [source("GB News", "https://www.gbnews.com/feeds/sport.rss", "https://www.gbnews.com"),
                    source("Sky Sports", "https://www.skysports.com/rss/12040", "https://www.skysports.com"),
                    source("BBC Sport", "https://feeds.bbci.co.uk/sport/rss.xml", "https://www.bbc.co.uk/sport")]
        case .tech:
            return [source("GB News", "https://www.gbnews.com/feeds/tech.rss", "https://www.gbnews.com"),
                    source("Sky News", "https://feeds.skynews.com/feeds/rss/technology.xml", "https://news.sky.com"),
                    source("BBC News", "https://feeds.bbci.co.uk/news/technology/rss.xml", "https://www.bbc.co.uk/news")]
        }
    }

    private static func localSource(_ place: String) -> NewsSource? {
        var parts = URLComponents(string: "https://news.google.com/rss/search")!
        parts.queryItems = [.init(name: "q", value: "\"\(place)\" when:2d"), .init(name: "hl", value: "en-GB"),
                            .init(name: "gl", value: "GB"), .init(name: "ceid", value: "GB:en")]
        guard let feed = parts.url else { return nil }
        return NewsSource(name: place, feed: feed, site: URL(string: "https://news.google.com")!, channel: .uk)
    }

    func refresh(_ topic: Topic, place: String?, force: Bool = false) {
        let key = topic == .local ? "local:" + (place ?? "") : topic.rawValue
        // Switching topics shows what's already been fetched for it straight away.
        if key != fetchedFor {
            fetchedFor = key
            headlines = cache[key]?.1 ?? []
            updated = cache[key]?.0
        }
        // The spinner shows only while this topic is being fetched (not one switched away from).
        loading = inFlight.contains(key)
        if !force, let (when, stories) = cache[key], !stories.isEmpty, Date().timeIntervalSince(when) < 600 { return }
        let sources = topic == .local ? place.flatMap(Self.localSource).map { [$0] } ?? [] : Self.sources(topic)
        // Several start pages open at once ask together: fetch once.
        guard !sources.isEmpty, inFlight.insert(key).inserted else { return }
        loading = true
        Task {
            let fetched = await withTaskGroup(of: (Int, [NewsArticle]).self) { group in
                for (rank, source) in sources.enumerated() { group.addTask { (rank, await NewsStore.fetch(source)) } }
                var all: [(Int, [NewsArticle])] = []
                for await batch in group { all.append(batch) }
                return all.sorted { $0.0 < $1.0 }.map(\.1)
            }
            // Google News's titles end with the publisher ("Road closed - Manchester Evening News"):
            // that becomes the story's source, where the town's name used to show.
            let batches = topic != .local ? fetched : fetched.map { batch in
                batch.map { article in
                    var article = article
                    // Its summary only repeats the headline and the publisher.
                    article.summary = ""
                    if let dash = article.title.range(of: " - ", options: .backwards) {
                        let publisher = article.title[dash.upperBound...].trimmingCharacters(in: .whitespaces)
                        let headline = article.title[..<dash.lowerBound].trimmingCharacters(in: .whitespaces)
                        if !publisher.isEmpty, publisher.count <= 60, !headline.isEmpty {
                            article.sourceName = publisher
                            article.title = headline
                        }
                    }
                    return article
                }
            }
            // Each source's newest, in the sources' order (GB News, then Sky News, then the BBC):
            // six from each when there are several, so the first always leads.
            var seen = Set<String>()
            let perSource = batches.count > 1 ? 6 : 18
            let fresh = batches.flatMap { batch in
                batch.filter { Date().timeIntervalSince($0.published) < 3 * 86_400 }
                    .sorted { $0.published > $1.published }
                    .filter { seen.insert($0.title.lowercased()).inserted }
                    .prefix(perSource)
            }
            let stories = Array(fresh.prefix(18))
            inFlight.remove(key)
            if !stories.isEmpty { cache[key] = (Date(), stories) }
            guard fetchedFor == key else { return }   // switched topic meanwhile
            loading = false
            if !stories.isEmpty { headlines = stories; updated = Date() }
        }
    }
}

/// The news module, laid out like a newspaper's front page: sections along the top; a big lead
/// story (its headline flips over to the next every few seconds, like a departures board); a grid
/// of picture stories beside it; and a row of headlines underneath. Smaller sizes keep the lead.
struct BulletinCard: View {
    let model: BrowserModel
    @ObservedObject private var store = BulletinStore.shared
    @ObservedObject private var weather = LocalWeather.shared
    @AppStorage("startBulletinScope") private var topicRaw = BulletinStore.Topic.uk.rawValue
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @Environment(\.hubSize) private var size
    let onPersonalise: () -> Void
    @State private var index = 0
    @State private var hovering = false

    private var topic: BulletinStore.Topic { BulletinStore.Topic(rawValue: topicRaw) ?? .uk }
    private var stories: [NewsArticle] { store.headlines }
    /// The lead turns through the first few stories; the grid and the row take the rest, so no
    /// story is ever shown twice.
    private var leadPool: Int { min(stories.count, size == .large ? 3 : 5) }
    private var gridStories: ArraySlice<NewsArticle> { stories.dropFirst(leadPool).prefix(size == .large ? 6 : 0) }
    private var rowStories: ArraySlice<NewsArticle> {
        stories.dropFirst(leadPool + gridStories.count).prefix(size == .large ? 5 : size == .medium ? 3 : 0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            sections
            if stories.isEmpty {
                empty
            } else {
                if size == .large {
                    LeadSplit(spacing: 26) {
                        lead
                        grid
                    }
                } else {
                    lead
                }
                if !rowStories.isEmpty { row }
            }
        }
        .onHover { hovering = $0 }
        .onAppear { refresh() }
        .task {
            // A start page left open stays current: the store fetches again once its stories
            // are ten minutes old.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                if !Task.isCancelled { refresh() }
            }
        }
        .onChange(of: topicRaw) { _, _ in index = 0; refresh() }
        .onChange(of: weather.place?.name) { _, _ in if topic == .local { index = 0; refresh() } }
        .task(id: "\(topicRaw)-\(stories.count)-\(size.rawValue)") {
            // The lead turns over every seven seconds, unless the pointer is resting on the news.
            while !Task.isCancelled, leadPool > 1 {
                try? await Task.sleep(for: .seconds(7))
                guard !Task.isCancelled, !hovering else { continue }
                withAnimation(.spring(response: 0.7, dampingFraction: 0.9)) { index = (index + 1) % leadPool }
            }
        }
    }

    private func refresh(force: Bool = false) {
        store.refresh(topic, place: weather.place?.name, force: force)
    }

    private func open(_ article: NewsArticle) {
        // In a new tab, brought to the front (⌘ keeps it in the background).
        LaunchWarmup.noteOpen(article.link, privately: model.isPrivate)
        _ = model.newTab(url: article.link, select: !NSEvent.modifierFlags.contains(.command))
    }

    // MARK: Sections along the top

    private var sections: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(BulletinStore.Topic.allCases.enumerated()), id: \.element) { i, item in
                        if i > 0 {
                            Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1, height: 13)
                        }
                        SectionLink(title: item == .local ? (weather.place?.name ?? "Local") : item.title,
                                    local: item == .local, selected: item == topic) {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { topicRaw = item.rawValue }
                        }
                    }
                }
            }
            .scrollIndicators(.never)
            Spacer(minLength: 10)
            if let updated = store.updated {
                // Kept current while the page stays open ("12 seconds ago" used to stay put).
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(updated, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }
            }
            Button { refresh(force: true) } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(store.loading ? 360 : 0))
                    .animation(store.loading ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default, value: store.loading)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Refresh the news")
        }
    }

    @ViewBuilder private var empty: some View {
        HStack(spacing: 10) {
            if topic == .local && weather.place == nil {
                Image(systemName: "location.circle.fill").foregroundStyle(Color.accentColor)
                Text("Set your town or postcode to see news from your area.")
                Button("Set Town or Postcode…", action: onPersonalise)
            } else if store.loading {
                ProgressView().controlSize(.small)
                Text("Getting the latest headlines…")
            } else {
                Image(systemName: "wifi.exclamationmark").foregroundStyle(.secondary)
                Text("The news couldn’t be loaded just now.")
                Button("Try Again") { refresh(force: true) }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: 140)
        .hubBox()
    }

    // MARK: The lead

    private var lead: some View {
        let article = stories[index % max(leadPool, 1)]
        let small = size == .small
        return Button { open(article) } label: {
            VStack(alignment: .leading, spacing: 12) {
                if !small {
                    NewsPicture(article: article, maxPixels: 1400)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .id(article.id + "-picture")
                        .transition(.opacity)
                }
                ZStack(alignment: .topLeading) {
                    // Marked as breaking while it's under an hour old.
                    (Date().timeIntervalSince(article.published) < 3600
                        ? Text(Image(systemName: "dot.radiowaves.left.and.right")).foregroundColor(.red)
                            + Text(" BREAKING  ").foregroundColor(.red).fontWeight(.bold)
                            + Text(article.title)
                        : Text(article.title))
                        .font(.system(size: small ? 17 : 26, weight: .semibold, design: .serif))
                        .lineSpacing(1)
                        .lineLimit(small ? 4 : 3)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .id(article.id)
                        .transition(reduceMotion ? .opacity : .asymmetric(insertion: .flipIn, removal: .flipOut))
                }
                .frame(height: small ? 92 : 100, alignment: .topLeading)
                .clipped()
                if !small, !article.summary.isEmpty {
                    Text(article.summary)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
                        .id(article.id + "-summary")
                        .transition(.opacity)
                }
                HStack(spacing: 8) {
                    StoryByline(article: article)
                    Spacer()
                    if leadPool > 1 {
                        HStack(spacing: 4) {
                            ForEach(0..<leadPool, id: \.self) { i in
                                Capsule()
                                    .fill(Color.primary.opacity(i == index % leadPool ? 0.55 : 0.16))
                                    .frame(width: i == index % leadPool ? 14 : 5, height: 5)
                            }
                        }
                        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: index)
                        .accessibilityHidden(true)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryButtonStyle())
    }

    // MARK: Picture stories beside the lead

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: 3),
                  alignment: .leading, spacing: 22) {
            ForEach(Array(gridStories)) { article in
                Button { open(article) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        NewsPicture(article: article, maxPixels: 600)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text(article.title)
                            .font(.system(size: 14, weight: .semibold, design: .serif))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 54, alignment: .topLeading)
                        StoryByline(article: article)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryButtonStyle())
            }
        }
    }

    // MARK: Headlines underneath

    private var row: some View {
        // Five across when there's room, otherwise three, so the headlines never get cramped.
        ViewThatFits(in: .horizontal) {
            headlineRow(Array(rowStories))
            headlineRow(Array(rowStories.prefix(3)))
        }
    }

    private func headlineRow(_ items: [NewsArticle]) -> some View {
        HStack(alignment: .top, spacing: 18) {
            ForEach(items) { article in
                Button { open(article) } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
                        Text(article.title)
                            .font(.system(size: 14, weight: .semibold, design: .serif))
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                        StoryByline(article: article)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryButtonStyle())
                .frame(minWidth: 160, idealWidth: 160, maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// The lead story beside the picture grid: the lead takes a little over two fifths of the width.
/// In a narrow window the grid goes underneath instead, so its pictures never get too small.
private struct LeadSplit: Layout {
    var spacing: CGFloat
    private static let sideBySide: CGFloat = 860

    private func widths(_ total: CGFloat) -> (CGFloat, CGFloat) {
        guard total >= Self.sideBySide else { return (total, total) }
        let lead = ((total - spacing) * 0.42).rounded()
        return (lead, max(0, total - spacing - lead))
    }

    private func heights(_ total: CGFloat, _ subviews: Subviews) -> [CGFloat] {
        let (a, b) = widths(total)
        return zip(subviews, [a, b]).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 900
        let h = heights(total, subviews)
        let height = total >= Self.sideBySide ? (h.max() ?? 0) : h.reduce(0, +) + spacing * CGFloat(max(h.count - 1, 0))
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (a, b) = widths(bounds.width)
        let wide = bounds.width >= Self.sideBySide
        let h = heights(bounds.width, subviews)
        var point = CGPoint(x: bounds.minX, y: bounds.minY)
        for (i, (view, w)) in zip(subviews, [a, b]).enumerated() {
            view.place(at: point, anchor: .topLeading, proposal: ProposedViewSize(width: w, height: nil))
            if wide { point.x += w + spacing } else { point.y += h[i] + spacing }
        }
    }
}

/// A section along the top of the news: the chosen one underlined.
private struct SectionLink: View {
    let title: String
    let local: Bool
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if local { Image(systemName: "location.fill").font(.system(size: 9.5)) }
                Text(title)
            }
            .font(.system(size: 13.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected || hovering ? .primary : .secondary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) {
                Capsule()
                    .fill(Color.red)
                    .frame(height: 2.5)
                    .padding(.horizontal, 11)
                    .opacity(selected ? 1 : 0)
                    .scaleEffect(x: selected ? 1 : 0.4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selected)
    }
}

/// "GB News · 2h", the publisher in red, as on a news site's front page.
private struct StoryByline: View {
    let article: NewsArticle

    var body: some View {
        HStack(spacing: 5) {
            Text(article.sourceName).foregroundStyle(Color.red.opacity(0.9))
            Text("·").foregroundStyle(.tertiary)
            Text(Self.age(article.published)).foregroundStyle(.secondary)
        }
        .font(.system(size: 11.5, weight: .medium))
        .lineLimit(1)
    }

    /// "7min", "2h", "3d".
    static func age(_ date: Date) -> String {
        let minutes = max(0, Int(Date().timeIntervalSince(date) / 60))
        if minutes < 60 { return "\(max(minutes, 1))min" }
        if minutes < 24 * 60 { return "\(minutes / 60)h" }
        return "\(minutes / (24 * 60))d"
    }
}

/// Stories dim a touch under the pointer and press in slightly when clicked.
private struct StoryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StoryButtonBody(configuration: configuration)
    }
}

private struct StoryButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false

    var body: some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : hovering ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// A story's picture, loaded at the size shown (a soft placeholder while there's none).
private struct NewsPicture: View {
    let article: NewsArticle
    let maxPixels: Int
    @State private var image: NSImage?

    /// A steady colour for a publisher, from its name.
    static func tint(_ name: String) -> Color {
        let hue = Double(name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        return Color(hue: hue, saturation: 0.55, brightness: 0.75)
    }

    var body: some View {
        Color.primary.opacity(0.08)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else if article.image == nil {
                    // No picture with the story (local news, often): the publisher's name, set
                    // like a masthead, on a soft wash of colour from it.
                    ZStack {
                        LinearGradient(colors: [Self.tint(article.sourceName).opacity(0.35), Self.tint(article.sourceName).opacity(0.12)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        Text(article.sourceName)
                            .font(.system(size: 17, weight: .bold, design: .serif))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.7)
                            .padding(12)
                    }
                } else {
                    Image(systemName: "newspaper")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.tertiary)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.3), value: image != nil)
            .task(id: article.id) {
                image = nil
                guard let url = article.image else { return }
                let loaded = await NewsImages.shared.image(url, maxPixels: maxPixels)
                if !Task.isCancelled { image = loaded }
            }
    }
}

/// The departures-board flip: the old headline tips away backwards over its top edge as the
/// new one swings down into place.
private struct FlipModifier: ViewModifier {
    let angle: Double
    let opacity: Double
    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), anchor: .center, anchorZ: 0, perspective: 0.45)
            .opacity(opacity)
    }
}

extension AnyTransition {
    static var flipIn: AnyTransition { .modifier(active: FlipModifier(angle: -88, opacity: 0), identity: FlipModifier(angle: 0, opacity: 1)) }
    static var flipOut: AnyTransition { .modifier(active: FlipModifier(angle: 88, opacity: 0), identity: FlipModifier(angle: 0, opacity: 1)) }
}

// MARK: - Weather

struct WeatherCard: View {
    let model: BrowserModel
    @ObservedObject private var weather = LocalWeather.shared
    let onPersonalise: () -> Void

    var body: some View {
        content
            // Centred up and down when the row is taller than the weather (beside the markets).
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .task {
                // A start page left open keeps its weather current (at most every 20 minutes).
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(600))
                    weather.refreshIfNeeded()
                }
            }
    }

    @ViewBuilder private var content: some View {
        if let place = weather.place {
            // Opens Ventusky's live map at your town (it has no data feed Ufolio could use, so the
            // numbers here come from Open-Meteo).
            Button { model.open(Self.ventusky(place), inNewTab: NSEvent.modifierFlags.contains(.command)) } label: {
                HStack(alignment: .center, spacing: 14) {
                    Image(systemName: weather.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 40))
                        .symbolEffect(.bounce, value: weather.symbol)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(weather.temperature.map { "\($0)°" } ?? "–")
                            .font(.system(size: 38, weight: .semibold, design: .rounded))
                            .contentTransition(.numericText())
                        Text(place.name).font(.system(size: 13, weight: .semibold))
                        Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the forecast map on Ventusky")
            // Top right, beside the temperature: at the bottom it ran into a long forecast line.
            .overlay(alignment: .topTrailing) {
                Button("Change", action: onPersonalise)
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                    .accessibilityLabel("Change your town or postcode")
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("Your local weather, here every time you open a tab.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Set Town or Postcode…", action: onPersonalise)
            }
        }
    }

    static func ventusky(_ place: LocalWeather.Place) -> URL {
        URL(string: String(format: "https://www.ventusky.com/?p=%.2f;%.2f;9", place.latitude, place.longitude))!
    }

    private var detail: String {
        var parts: [String] = []
        if !weather.summary.isEmpty { parts.append(weather.summary) }
        if let high = weather.high, let low = weather.low { parts.append("H \(high)°  L \(low)°") }
        return parts.isEmpty ? (weather.problem ?? "") : parts.joined(separator: " · ")
    }
}

// MARK: - Markets

struct MarketsCard: View {
    @ObservedObject private var store = MarketStore.shared
    @Environment(\.hubSize) private var size

    var body: some View {
        VStack(spacing: 9) {
            if store.quotes.isEmpty {
                Text(store.failed ? "Prices aren’t available right now." : "Getting prices…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(store.quotes) { quote in
                HStack(spacing: 10) {
                    Text(quote.name)
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 70, alignment: .leading)
                        .lineLimit(1)
                    if size == .small {
                        Spacer(minLength: 4)   // no room for the little chart
                    } else {
                        Sparkline(points: quote.points, up: quote.change >= 0)
                            .frame(height: 18)
                    }
                    Text(quote.price.formatted(.number.precision(.fractionLength(quote.decimals))))
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .frame(minWidth: 58, alignment: .trailing)
                    Text((quote.change >= 0 ? "+" : "") + quote.change.formatted(.number.precision(.fractionLength(2))) + "%")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(quote.change >= 0 ? Color.green.opacity(0.8) : Color.red.opacity(0.8)))
                        .frame(minWidth: 58, alignment: .trailing)
                }
                // Read out as one: "FTSE 100, 10,927, up 0.02 percent".
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(quote.name), \(quote.price.formatted(.number.precision(.fractionLength(quote.decimals)))), \(quote.change >= 0 ? "up" : "down") \(abs(quote.change).formatted(.number.precision(.fractionLength(2)))) percent")
            }
        }
        .animation(.smooth, value: store.quotes)
        .onAppear { store.refreshIfNeeded() }
        .task {
            // Every five minutes while the card is on screen.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                store.refreshIfNeeded()
            }
        }
    }
}

/// Today's prices as a little line.
struct Sparkline: View {
    let points: [Double]
    let up: Bool

    var body: some View {
        GeometryReader { geo in
            let low = points.min() ?? 0, high = points.max() ?? 1
            let span = max(high - low, .ulpOfOne)
            Path { path in
                for (i, value) in points.enumerated() {
                    let x = geo.size.width * CGFloat(i) / CGFloat(max(points.count - 1, 1))
                    let y = geo.size.height * (1 - CGFloat((value - low) / span))
                    if i == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(up ? Color.green : Color.red, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Tabs on your other Macs

/// Ufolio Sync's tabs from your other Macs: a click opens one here.
struct OtherMacsCard: View {
    let model: BrowserModel
    @ObservedObject private var sync = UfolioSync.shared

    static func hasTabs(_ sync: UfolioSync) -> Bool {
        sync.isOn && sync.devices.contains { !$0.isThisMac && !$0.tabs.isEmpty }
    }

    var body: some View {
        let macs = sync.devices.filter { !$0.isThisMac && !$0.tabs.isEmpty }
        VStack(alignment: .leading, spacing: 14) {
            ForEach(macs) { mac in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: mac.laptop ? "laptopcomputer" : "desktopcomputer")
                        Text(mac.name).fontWeight(.semibold)
                        Text("·")
                        TimelineView(.periodic(from: .now, by: 60)) { _ in
                            Text(mac.seen, format: .relative(presentation: .named))
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], alignment: .leading, spacing: 8) {
                        ForEach(Array(mac.tabs.prefix(6).enumerated()), id: \.offset) { _, tab in
                            HubLinkPill(url: tab.url, title: tab.title) {
                                model.open(tab.url, inNewTab: NSEvent.modifierFlags.contains(.command))
                            }
                        }
                    }
                }
            }
        }
    }
}

/// A site's icon and title in a soft pill (other Macs' tabs, recent downloads).
struct HubLinkPill: View {
    let url: URL?
    let title: String
    var symbol: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 16)
                } else {
                    Favicon(url: url, size: 16)
                }
                Text(title.isEmpty ? (url?.host ?? "") : title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.12 : 0.06)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.16), value: hovering)
    }
}

// MARK: - Notes

/// A scratchpad that's always there on a new tab. Kept on this Mac only.
struct NotesCard: View {
    @AppStorage("startNotes.text") private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextEditor(text: $text)
            .font(.system(size: 13.5))
            .scrollContentBackground(.hidden)
            .focused($focused)
            .frame(minHeight: 96, maxHeight: 160)
            .overlay(alignment: .topLeading) {
                if text.isEmpty && !focused {
                    Text("Jot something down…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            .onChange(of: text) { _, new in if new.count > 5_000 { text = String(new.prefix(5_000)) } }
    }
}

// MARK: - Downloads

struct DownloadsCard: View {
    @ObservedObject private var downloads = Downloads.shared

    static func recent(_ downloads: Downloads) -> [DownloadItem] {
        // Only files that are still there: one moved or put in the Bin did nothing when clicked.
        Array(downloads.items.lazy.filter { $0.state == .finished && !$0.isPrivate }
            .filter { $0.destination.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
            .prefix(4))
    }

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Self.recent(downloads), id: \.id) { item in
                HubLinkPill(url: nil, title: item.filename, symbol: "doc.fill") { downloads.open(item) }
                    .contextMenu { Button("Show in Finder") { downloads.reveal(item) } }
            }
        }
    }
}

// MARK: - Jiggle

/// iOS's jiggle while you rearrange: each section wobbles gently, slightly out of step with the
/// others, and settles the moment you let go. Wide sections tilt less, so their ends don't swing.
struct Jiggle: ViewModifier {
    let active: Bool
    let seed: Int
    let wide: Bool
    @State private var phase = false
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false

    func body(content: Content) -> some View {
        let degrees = wide ? 0.32 : 0.9
        content
            .rotationEffect(.degrees(active && !reduceMotion ? (phase ? degrees : -degrees) : 0))
            .offset(y: active && !reduceMotion ? (phase ? -0.6 : 0.6) : 0)
            .onChange(of: active, initial: true) { _, on in
                if on && !reduceMotion {
                    phase = seed % 2 == 0
                    // Each a little different (0.13–0.17 s), as on iOS, so they don't move as one.
                    let duration = 0.13 + Double(seed % 5) * 0.01
                    withAnimation(.easeInOut(duration: duration).repeatForever(autoreverses: true).delay(Double(seed % 3) * 0.03)) {
                        phase.toggle()
                    }
                } else {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { phase = false }
                }
            }
    }
}
