import SwiftUI

/// What a new tab shows: the Ufolio logo and a greeting, your widgets (clock, calendar, weather),
/// your favourites on a dock of glass, then suggestions and recently closed tabs side by side,
/// over the green glass or a wallpaper. Always one screen: nothing to scroll.
struct StartPage: View {
    let model: BrowserModel   // only used to open pages; tab changes needn't redraw this
    @ObservedObject private var bookmarks: BookmarkStore
    @ObservedObject private var history: HistoryStore
    @ObservedObject private var closed = RecentlyClosed.shared
    @ObservedObject private var backdrop = BackdropStore.shared
    @AppStorage(Prefs.startGreeting) private var showGreeting = true
    @AppStorage(Prefs.startRecentlyClosed) private var showClosed = true
    @AppStorage(Prefs.startBookmarks) private var showFavourites = true
    @AppStorage(Prefs.startFrequent) private var showSuggestions = true
    @AppStorage(Prefs.startShowAdult) private var showAdult = false
    @AppStorage(Prefs.startWidgets) private var showWidgets = true
    @AppStorage(Prefs.festivities) private var festive = true
    /// Each part's measured height (and the header's), so the page can tell which parts fit.
    /// A new start page begins with the last one's, so its first layout is already right.
    @State private var partHeights: [Part: CGFloat] = StartPage.lastPartHeights
    @State private var headerHeight: CGFloat = StartPage.lastHeaderHeight
    @MainActor private static var lastPartHeights: [Part: CGFloat] = [:]
    @MainActor private static var lastHeaderHeight: CGFloat = 0
    /// The parts last shown, and a nudge to lay the page out again once a resize ends.
    @MainActor private static var lastShown: [Part]?
    @State private var resizeEnded = 0
    /// Customise and the widget gallery. Only the layer above the page reads these, so opening
    /// and closing them never lays out or recomputes the page itself.
    @State private var overlays = StartOverlays()

    init(model: BrowserModel) {
        self.model = model
        _bookmarks = ObservedObject(wrappedValue: model.bookmarks)
        _history = ObservedObject(wrappedValue: model.history)
    }

    var body: some View {
        let favouriteHosts = Set(bookmarks.items(in: nil).prefix(12).compactMap { $0.url.host?.lowercased().strippingWWW })
        let hideAdult = !showAdult
        let suggestions = showSuggestions
            ? PopularSites.mix(yours: history.frequentSites(limit: 12, excluding: favouriteHosts)
                                .filter { !hideAdult || !AdultSites.isAdult($0.url) },
                               excluding: favouriteHosts, hidden: history.hiddenHosts, count: 9)
            : []
        let profile = model.profileID
        let closedTabs = showClosed ? closed.tabs.filter { $0.profile == profile && (!hideAdult || !AdultSites.isAdult($0.url)) } : []
        let picture = backdrop.image != nil
        ZStack {
            // In the background, so it can never affect the page's size.
            Color.clear.background { StartBackdrop() }
            let parts = startParts(closedTabs: closedTabs, suggestions: suggestions)
            GeometryReader { geo in
                let width = min(860, geo.size.width - 72).rounded()
                let shown = settled(fitting(parts, available: geo.size.height - 112))
                // One container for all the page's glass, so the system draws it as one: separate
                // panes each sampling the page behind them can leave squares of stale picture.
                StartGlassContainer {
                    page(shown, width: width, closedTabs: closedTabs, suggestions: suggestions, picture: picture)
                }
                    .frame(width: max(width, 0))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.bottom, 30)
            }
            .clipped()
            StartOverlayLayer(overlays: overlays, model: model)
        }
        .environment(\.openWidgetGallery) { [overlays] in overlays.openGallery() }
        // On a picture everything reads as on dark glass.
        .environment(\.colorScheme, picture ? .dark : colorScheme)
        .animation(.smooth(duration: 0.3), value: closed.tabs.count)
        .animation(.smooth(duration: 0.45), value: parts(closedTabs, suggestions))
        // While the window is being resized, parts that come and go appear at once.
        .transaction { if model.window?.inLiveResize == true { $0.disablesAnimations = true; $0.animation = nil } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { note in
            if (note.object as? NSWindow) === model.window { resizeEnded += 1 }
        }
        .onAppear {
            LaunchWarmup.startIfFast(in: model)
            // The sites you're most likely to open from here get their connections ready now.
            let likely = bookmarks.items(in: nil).prefix(6).map(\.url) + suggestions.prefix(3).map(\.url)
            let view = model.selectedTab?.webView
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                for url in likely { Speed.preconnect(url, in: view) }
            }
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private func parts(_ closedTabs: [ClosedTab], _ suggestions: [FrequentSite]) -> [Part] {
        startParts(closedTabs: closedTabs, suggestions: suggestions)
    }

    enum Part: Hashable { case widgets, favourites, more }

    private func startParts(closedTabs: [ClosedTab], suggestions: [FrequentSite]) -> [Part] {
        var parts: [Part] = []
        if showWidgets { parts.append(.widgets) }
        if showFavourites && bookmarks.items.contains(where: { $0.folder == nil }) { parts.append(.favourites) }
        if !closedTabs.isEmpty || !suggestions.isEmpty { parts.append(.more) }
        return parts
    }

    /// Layouts from fullest to simplest: suggestions and recently closed go first, then the widgets.
    static func layouts(for parts: [Part]) -> [[Part]] {
        var result = [parts]
        var current = parts
        for drop in [Part.more, .widgets] where current.contains(drop) {
            current.removeAll { $0 == drop }
            result.append(current)
        }
        return result
    }

    /// While the window is being resized, parts can go but don't come back until you let go.
    private func settled(_ fitted: [Part]) -> [Part] {
        _ = resizeEnded
        let resizing = model.window?.inLiveResize == true
        let shown = resizing ? (Self.lastShown ?? fitted).filter(fitted.contains) : fitted
        Self.lastShown = shown
        return shown
    }

    /// The fullest layout whose measured parts fit (a part not measured yet counts as nothing).
    private func fitting(_ parts: [Part], available: CGFloat) -> [Part] {
        for layout in Self.layouts(for: parts) {
            let total = headerHeight + layout.reduce(0) { $0 + (partHeights[$1] ?? 0) + 28 }
            if total <= available { return layout }
        }
        return []
    }

    private func page(_ parts: [Part], width: CGFloat, closedTabs: [ClosedTab], suggestions: [FrequentSite], picture: Bool) -> some View {
        VStack(spacing: 28) {
            header(picture: picture).riseIn(0)
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { height in
                    Self.lastHeaderHeight = height
                    if headerHeight != height { headerHeight = height }
                }
            ForEach(parts, id: \.self) { part in
                Group {
                    switch part {
                    case .widgets: StartWidgetsRow(model: model, width: width).riseIn(1)
                    case .favourites: favouritesDock(width: width).riseIn(2)
                    case .more: moreRow(width: width, closedTabs: closedTabs, suggestions: suggestions).riseIn(3)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity.combined(with: .scale(scale: 0.97)))
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { height in
                    Self.lastPartHeights[part] = height
                    if partHeights[part] != height { partHeights[part] = height }
                }
            }
        }
    }

    /// The logo, then the greeting with how many ads Ufolio has blocked so far.
    private func header(picture: Bool) -> some View {
        let christmas = Holiday.testing || (festive && Holiday.current() != nil)
        return VStack(spacing: 6) {
            DeveloperUnlockLogo()
                // At Christmas, snow settles on the icon…
                .overlay(alignment: .top) { if christmas { GrowingSnowCap(width: 48).offset(y: -5) } }
            AlienTitle(size: 44, snowy: christmas)
            HStack(spacing: 8) {
                if showGreeting {
                    Text(greeting)
                    Text("·").foregroundStyle(.tertiary)
                }
                BlockedSoFar()
            }
            .font(.system(size: 14, weight: picture ? .medium : .regular))
            .foregroundStyle(picture ? AnyShapeStyle(.white.opacity(0.88)) : AnyShapeStyle(.secondary))
        }
        // Only on a picture: an invisible shadow would still draw the header off screen.
        .modifier(PictureShadow(on: picture))
        // …and on the lettering, falling from above the logo. Outside the shadow, so it isn't
        // worked out afresh 30 times a second.
        .overlay(alignment: .top) {
            if christmas {
                LogoSnow(landings: [(238, 282, 60), (186, 334, 136)])
                    .frame(width: 520, height: 230)
                    .offset(y: -62)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Favourites on a dock of glass: one row, as many as fit.
    private func favouritesDock(width: CGFloat) -> some View {
        let fits = max(1, Int((width - 28 + 8) / (80 + 8)))
        return VStack(alignment: .leading, spacing: 8) {
            // Headed like Popular Sites and Recently Closed.
            Text("Favourites")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            HStack(spacing: 8) {
                ForEach(bookmarks.items(in: nil).prefix(min(fits, 12))) { bookmark in
                    FavouriteTile(bookmark: bookmark, model: model)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(width: width)   // the same width as the widgets and the panels
        .startGlass(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .beforeLiquidGlass { $0.shadow(color: .black.opacity(0.16), radius: 10, y: 5) }
    }

    /// Suggestions and recently closed tabs, side by side on glass.
    private func moreRow(width: CGFloat, closedTabs: [ClosedTab], suggestions: [FrequentSite]) -> some View {
        let roomForBoth = width >= 760
        let showSuggestions = !suggestions.isEmpty
        let showClosed = !closedTabs.isEmpty && (roomForBoth || !showSuggestions)
        let columns = (showClosed ? width - 296 : width) >= 480 ? 3 : 2
        return HStack(alignment: .top, spacing: 16) {
            if showSuggestions {
                StartPanel(title: "Popular Sites") {
                    Text("Based on your browsing")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                } content: {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 3) {
                        ForEach(suggestions.prefix(columns * 3)) { site in SuggestionRow(site: site, model: model) }
                    }
                }
            }
            if showClosed {
                StartPanel(title: "Recently Closed") {
                    Button("Clear") { withAnimation(.smooth) { RecentlyClosed.shared.clear(profile: model.profileID) } }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                } content: {
                    VStack(spacing: 2) {
                        ForEach(closedTabs.prefix(4)) { tab in
                            ClosedRow(tab: tab) { model.reopenClosedTab(tab) }
                                .transition(.opacity.combined(with: .move(edge: .leading)))
                        }
                    }
                }
                .frame(width: showSuggestions ? 280 : nil)
            }
        }
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }
}

/// "12,345 ads blocked so far": on its own, so the count ticking up as other tabs block things
/// redraws only these words, not the whole start page.
private struct BlockedSoFar: View {
    @ObservedObject private var stats = BlockStats.shared

    var body: some View {
        Text(stats.total == 1 ? "1 ad blocked so far" : "\(stats.total.formatted()) ads blocked so far")
            .contentTransition(.numericText())
            .animation(.smooth(duration: 0.3), value: stats.total)
    }
}

// MARK: - Panels

/// A pane of the green glass with a small heading.
private struct StartPanel<Content: View, Accessory: View>: View {
    let title: String
    let accessory: Accessory
    let content: Content

    init(title: String, @ViewBuilder accessory: () -> Accessory = { EmptyView() }, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                accessory
            }
            .padding(.horizontal, 4)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .startGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .beforeLiquidGlass { $0.shadow(color: .black.opacity(0.14), radius: 10, y: 5) }
    }
}

/// A hover highlight for rows on glass.
private struct RowHover: ViewModifier {
    @State private var hovering = false
    var onHover: (Bool) -> Void = { _ in }
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.white.opacity(hovering ? 0.11 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .onHover { hovering = $0; onHover($0) }
            .animation(.snappy(duration: 0.18), value: hovering)
    }
}

private struct ClosedRow: View {
    let tab: ClosedTab
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Favicon(url: tab.url, size: 15)
                Text(tab.title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .modifier(RowHover())
        }
        .buttonStyle(.plain)
        .help(tab.url.absoluteString)
    }
}

/// A favourite: an app-icon-style tile. Big site icons fill it; small ones sit centred.
private struct FavouriteTile: View {
    let bookmark: Bookmark
    let model: BrowserModel   // only used to open pages; tab changes needn't redraw this
    @State private var icon: SiteIcon?
    @State private var loaded = false
    @State private var hovering = false

    var body: some View {
        Button {
            model.open(bookmark.url, inNewTab: NSEvent.modifierFlags.contains(.command))
        } label: {
            VStack(spacing: 6) {
                tile
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.1)))
                    .shadow(color: .black.opacity(hovering ? 0.3 : 0.18), radius: hovering ? 8 : 3, y: hovering ? 5 : 2)
                    .scaleEffect(hovering ? 1.1 : 1, anchor: .bottom)
                    .offset(y: hovering ? -3 : 0)
                Text(bookmark.title)
                    .font(.system(size: 11.5))
                    .lineLimit(1)
                    .frame(width: 80)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hovering = inside
            // Pointing at a favourite: get its connection ready before the click.
            if inside {
                Speed.preconnect(bookmark.url, in: model.selectedTab?.webView)
                Preloader.preloadSoon(bookmark.url, for: model.selectedTab, delay: Preloader.restDelay)   // rested on it: load it
            } else { Preloader.cancelSoon() }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.62), value: hovering)
        .task(id: bookmark.url) {
            icon = await FaviconCache.shared.info(for: bookmark.url)
            loaded = true
        }
        .contextMenu {
            Button { model.open(bookmark.url, inNewTab: true) } label: { Label("Open in New Tab", systemImage: "plus.square.on.square") }
            Divider()
            Button { model.bookmarks.remove(bookmark) } label: { Label("Remove from Favourites", systemImage: "star.slash") }
        }
    }

    @ViewBuilder private var tile: some View {
        if let icon, icon.isLarge {
            Image(nsImage: icon.image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else if let icon {
            ZStack {
                StartColors.tile
                Image(nsImage: icon.image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: 30, height: 30)
            }
        } else {
            Favicon(url: loaded ? bookmark.url : nil, size: 56)
        }
    }
}

enum StartColors {
    /// Behind small site icons: white in light mode, a soft lift in dark mode.
    static let tile = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 0.26, alpha: 1) : NSColor(white: 1, alpha: 1)
    })
}

/// A suggestion: the site's icon on a chip in its own colour, its name and address.
private struct SuggestionRow: View {
    let site: FrequentSite
    let model: BrowserModel   // only used to open pages; tab changes needn't redraw this
    @State private var icon: SiteIcon?

    private var tint: Color {
        if let c = icon?.tint?.usingColorSpace(.deviceRGB) {
            var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
            return Color(hue: h, saturation: sat < 0.12 ? sat * 0.5 : min(max(sat, 0.4), 0.7), brightness: min(max(b, 0.45), 0.62))
        }
        let hue = Double(site.host.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }) / 360
        return Color(hue: hue, saturation: 0.5, brightness: 0.55)
    }

    var body: some View {
        Button {
            model.open(site.url, inNewTab: NSEvent.modifierFlags.contains(.command))
        } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(LinearGradient(colors: [tint.opacity(0.95), tint.opacity(0.7)], startPoint: .top, endPoint: .bottom))
                    if let icon, icon.isLarge {
                        Image(nsImage: icon.image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                            .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
                    } else {
                        Favicon(url: site.url, size: 16)
                    }
                }
                .frame(width: 28, height: 28)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                VStack(alignment: .leading, spacing: 0) {
                    Text(site.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    Text(site.host).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .modifier(RowHover { inside in
                if inside {
                    Speed.preconnect(site.url, in: model.selectedTab?.webView)
                    Preloader.preloadSoon(site.url, for: model.selectedTab, delay: Preloader.restDelay)
                } else { Preloader.cancelSoon() }
            })
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.3), value: icon?.pixels)
        .task(id: site.host) { icon = await FaviconCache.shared.info(for: site.url) }
        .contextMenu {
            Button { model.open(site.url, inNewTab: true) } label: { Label("Open in New Tab", systemImage: "plus.square.on.square") }
            Button { model.bookmarks.toggle(url: site.url, title: site.title) } label: { Label("Add to Favourites", systemImage: "star") }
            Divider()
            Button { model.history.hideFromStartPage(site.host) } label: { Label("Remove from Popular Sites", systemImage: "eye.slash") }
        }
    }
}

// MARK: - Arriving

private struct RiseIn: ViewModifier {
    let order: Int
    @State private var shown = false
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.smooth(duration: 0.5).delay(0.04 + Double(order) * 0.05)) { shown = true }
            }
    }
}

private extension View {
    func riseIn(_ order: Int) -> some View { modifier(RiseIn(order: order)) }
}

/// The Start page's logo. Five quick clicks spin it round and open Settings at the developer
/// area at the foot of Software Update, where experimental builds can be turned on.
private struct DeveloperUnlockLogo: View {
    @State private var clicks = 0
    @State private var lastClick = Date.distantPast
    @State private var spin = 0.0

    var body: some View {
        AnimatedHushLogo(size: 54)
            .rotationEffect(.degrees(spin))
            .contentShape(Circle())
            .onTapGesture {
                clicks = Date().timeIntervalSince(lastClick) < 1.2 ? clicks + 1 : 1
                lastClick = Date()
                guard clicks >= 5 else { return }
                clicks = 0
                NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
                withAnimation(.spring(response: 0.9, dampingFraction: 0.72)) { spin += 720 }
                Updater.experimentsUnlocked = true
                UserDefaults.standard.set(true, forKey: Updater.showDeveloperKey)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { SettingsOpener.open(tab: .updates) }
            }
            .accessibilityHidden(true)
    }
}

/// On macOS 26, one Liquid Glass container for the whole start page.
private struct StartGlassContainer<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
    }
}

/// A soft shadow under the header, so it reads over a wallpaper.
private struct PictureShadow: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.shadow(color: .black.opacity(0.5), radius: 6, y: 1) } else { content }
    }
}

/// Whether Customise or the widget gallery is open.
@MainActor @Observable
final class StartOverlays {
    var customising = false
    var gallery = false

    func toggleCustomise() {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { customising.toggle() }
    }
    func closeCustomise() {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.92)) { customising = false }
    }
    func openGallery() {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.86)) {
            customising = false
            gallery = true
        }
    }
    func closeGallery() {
        withAnimation(.spring(response: 0.3, dampingFraction: 0.92)) { gallery = false }
    }
}

/// Above the page: the wallpaper's credit, Customise (its panel grows up out of the button,
/// always inside the page), and the widget gallery over the page dimmed behind it.
private struct StartOverlayLayer: View {
    let overlays: StartOverlays
    let model: BrowserModel
    @ObservedObject private var backdrop = BackdropStore.shared

    var body: some View {
        ZStack {
            // Clicking anywhere else closes Customise.
            if overlays.customising {
                Color.black.opacity(0.001)
                    .onTapGesture { overlays.closeCustomise() }
            }
            VStack(alignment: .trailing, spacing: 10) {
                Spacer()
                if overlays.customising {
                    StartCustomiser(editWidgets: overlays.openGallery)
                        .overlayGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
                        .background(Button("", action: overlays.closeCustomise).keyboardShortcut(.cancelAction).opacity(0))
                }
                HStack(alignment: .bottom) {
                    if let credit = backdrop.credit {
                        Text(credit)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                    Spacer(minLength: 12)
                    CustomiseButton(open: overlays.customising, toggle: overlays.toggleCustomise)
                }
                .padding(16)
            }
            if overlays.gallery {
                Color.black.opacity(0.3)
                    .onTapGesture { overlays.closeGallery() }
                    .transition(.opacity)
                GeometryReader { geo in
                    ViewThatFits(in: .vertical) {
                        WidgetGallery(model: model, close: overlays.closeGallery)
                        ScrollView { WidgetGallery(model: model, close: overlays.closeGallery) }
                            .scrollIndicators(.never)
                            .frame(maxHeight: geo.size.height - 48)
                    }
                    .overlayGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .background(Button("", action: overlays.closeGallery).keyboardShortcut(.cancelAction).opacity(0))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            }
        }
    }
}

private extension View {
    /// Customise and the gallery: Liquid Glass on macOS 26, drawn by the system (the frosted glass
    /// blurred the whole window again on every frame of their animation). Before, the popup glass.
    @ViewBuilder
    func overlayGlass<S: InsettableShape>(in shape: S) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular.tint(.black.opacity(0.28)), in: shape)
                .environment(\.colorScheme, .dark)
        } else {
            popupGlass(in: shape)
                .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
        }
    }
}
