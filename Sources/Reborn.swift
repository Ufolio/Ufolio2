import SwiftUI
import WebKit
import UniformTypeIdentifiers

/// Ufolio Reborn: the new main window, tried out on the Experimental channel first.
/// A light window: a soft peach-to-lavender sidebar (tinted by the site you're on) with your
/// favourite sites as white tiles, your tabs in a serif list and what's playing in a card;
/// a white toolbar with the address in a grey pill; the page edge to edge beneath it.
enum Reborn {
    /// On in experimental builds ("0.62.0-exp.1"), and in test copies that ask for it.
    static let isOn: Bool = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        #if UFOLIO_TESTS
        if ProcessInfo.processInfo.environment["UFOLIO_REBORN"] == "1" { return true }
        #endif
        return Updater.isExperimental(version)
    }()

    /// Settings › Performance › Limit how much memory Ufolio uses (off: Reborn uses what it needs).
    static let limitMemoryKey = "reborn.limitMemory"
    /// Reborn trades some memory for speed unless you've asked it to stay lean.
    static var generousMemory: Bool { isOn && !UserDefaults.standard.bool(forKey: limitMemoryKey) }

    static let sidebarWidth: CGFloat = 264
    /// The page's corners, as a sheet set into the window.
    static let pageRadius: CGFloat = 12
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.86)

    // MARK: Type

    /// Everything is set in SF, the Mac's own typeface (its optical sizes come for free).
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    // MARK: Colour

    static let ink = Color(red: 0.11, green: 0.11, blue: 0.13)
    static let ink2 = Color(red: 0.38, green: 0.38, blue: 0.42)
    static let ink3 = Color(red: 0.55, green: 0.55, blue: 0.6)
    /// Day and night pairs, following the Mac's appearance.
    private static func dayNight(_ day: NSColor, _ night: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? night : day })
    }
    static let pill = dayNight(NSColor(red: 0.945, green: 0.945, blue: 0.955, alpha: 1), NSColor(white: 1, alpha: 0.09))
    static let hairline = dayNight(NSColor(white: 0, alpha: 0.07), NSColor(white: 1, alpha: 0.08))
    /// The toolbar and page behind it: white by day, a deep blue-black by night.
    static let canvas = dayNight(.white, NSColor(red: 0.105, green: 0.105, blue: 0.13, alpha: 1))
    static let peach = Color(red: 0.98, green: 0.79, blue: 0.76)
    static let blush = Color(red: 0.96, green: 0.78, blue: 0.82)
    static let lavender = Color(red: 0.72, green: 0.73, blue: 0.91)

    /// Each site's badge colour: picked from Ufolio's palette by its name, so a site always
    /// wears the same one, in its tile and in its tab.
    private static let palette: [Color] = [
        Color(red: 0.95, green: 0.33, blue: 0.36),   // coral
        Color(red: 0.96, green: 0.64, blue: 0.16),   // amber
        Color(red: 0.49, green: 0.37, blue: 0.99),   // violet
        Color(red: 0.16, green: 0.53, blue: 1.0),    // blue
        Color(red: 0.96, green: 0.25, blue: 0.37),   // rose
        Color(red: 0.16, green: 0.76, blue: 0.40),   // green
        Color(red: 0.36, green: 0.36, blue: 0.84),   // indigo
        Color(red: 0.17, green: 0.71, blue: 0.79),   // teal
    ]

    static func badgeColor(for name: String) -> Color {
        var hash: UInt32 = 5381
        for byte in name.lowercased().utf8 { hash = (hash &<< 5) &+ hash &+ UInt32(byte) }
        return palette[Int(hash % UInt32(palette.count))]
    }

    /// "clipstream" from "www.clipstream.tv", "bbc" from "www.bbc.co.uk".
    static func siteName(_ url: URL?) -> String? {
        guard var host = url?.host?.lowercased(), !host.isEmpty else { return nil }
        for prefix in ["www.", "m.", "mobile."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return parts.first }
        let second = parts[parts.count - 2]
        if parts.count >= 3, ["co", "com", "org", "net", "ac", "gov", "edu"].contains(second) { return parts[parts.count - 3] }
        return second
    }
}

// MARK: - Window colour

/// The window's colour (Settings › Appearance › Window): Green, Grey or White. Each has a day
/// form (white-based) and a night form (black-based), following the Mac's appearance.
enum RebornTint: String, CaseIterable, Identifiable {
    case green, grey, white
    var id: String { rawValue }

    static let key = "reborn.tint"
    /// Ufolio green, for switches and highlights when the window is green.
    static let accentGreen = Color(red: 0.20, green: 0.70, blue: 0.38)
    static let frostingKey = "reborn.frosting"

    var title: String {
        switch self {
        case .green: return "Green"
        case .grey: return "Grey"
        case .white: return "White"
        }
    }

    /// Top to bottom, a gentle fall of light.
    func colors(night: Bool) -> [Color] {
        switch (self, night) {
        case (.green, false): return [Color(red: 0.86, green: 0.96, blue: 0.89), Color(red: 0.79, green: 0.92, blue: 0.83)]
        case (.green, true): return [Color(red: 0.10, green: 0.32, blue: 0.19), Color(red: 0.05, green: 0.19, blue: 0.12)]
        case (.grey, false): return [Color(white: 0.94), Color(white: 0.89)]
        case (.grey, true): return [Color(white: 0.18), Color(white: 0.13)]
        case (.white, false): return [Color(white: 1), Color(white: 0.975)]
        case (.white, true): return [Color(white: 0.05), Color(white: 0.02)]
        }
    }

    /// For the swatches in Settings.
    var swatch: [Color] { colors(night: false) }
}

/// The window's glass: frosted (the desktop glows through it) or solid, in the chosen colour.
/// Stealth windows keep their own violet night.
struct RebornChrome: View {
    var stealth = false
    /// (Kept for callers; every use now has its own glass.)
    var ownGlass = false
    @AppStorage(RebornTint.key) private var tint = RebornTint.green.rawValue
    @AppStorage(RebornTint.frostingKey) private var frosting = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let night = scheme == .dark || stealth
        let colors = stealth
            ? [Color(red: 0.20, green: 0.14, blue: 0.33), Color(red: 0.10, green: 0.09, blue: 0.22)]
            : (RebornTint(rawValue: tint) ?? .green).colors(night: night)
        ZStack {
            // The Mac's most see-through glass (the sidebar's), lightly tinted, so the desktop
            // really does glow through; solid when frosting is off.
            // At night the HUD glass, the most see-through dark glass the Mac has.
            if frosting { VisualEffect(material: night ? .hudWindow : .sidebar, blending: .behindWindow) }
            LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
                .opacity(frosting ? (night ? 0.42 : 0.3) : 1)
        }
        .animation(.easeInOut(duration: 0.35), value: tint)
        .animation(.easeInOut(duration: 0.35), value: frosting)
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

/// Settings › Appearance › Window: frosted glass on or off, and the window's colour.
struct RebornWindowSettings: View {
    @AppStorage(RebornTint.key) private var tint = RebornTint.green.rawValue
    @AppStorage(RebornTint.frostingKey) private var frosting = true

    var body: some View {
        LabeledContent("Colour") {
            HStack(spacing: 14) {
                ForEach(RebornTint.allCases) { choice in
                    let chosen = tint == choice.rawValue
                    Button { withAnimation(.snappy(duration: 0.2)) { tint = choice.rawValue } } label: {
                        VStack(spacing: 5) {
                            Circle()
                                .fill(LinearGradient(colors: choice.swatch, startPoint: .top, endPoint: .bottom))
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15)))
                                .frame(width: 26, height: 26)
                                .padding(3)
                                .overlay(Circle().strokeBorder(chosen ? Color.accentColor : .clear, lineWidth: 2))
                            Text(choice.title).font(.system(size: 11, weight: chosen ? .semibold : .regular))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.title)
                    .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
                }
            }
        }
        Toggle("Frosted glass", isOn: $frosting)
        Text("White by day and black by night, following your Mac’s appearance. Frosted glass lets your desktop glow softly through the window.")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Letter badge

/// A site's initial on a rounded square of its colour, as on the tiles and tabs.
struct RebornBadge: View {
    let url: URL?
    var size: CGFloat = 20

    var body: some View {
        let name = Reborn.siteName(url)
        let color = name.map(Reborn.badgeColor) ?? Color(white: 0.7)
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [color.opacity(0.92), color], startPoint: .top, endPoint: .bottom))
            .overlay {
                if let first = name?.first {
                    Text(String(first).uppercased())
                        .font(.system(size: size * 0.52, weight: .heavy))
                        .foregroundStyle(.white)
                } else {
                    Image(systemName: "sparkle")
                        .font(.system(size: size * 0.45, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

// MARK: - Sidebar

struct RebornSidebar: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject private var bookmarks: BookmarkStore
    let onHide: () -> Void

    init(model: BrowserModel, onHide: @escaping () -> Void) {
        self.model = model
        self.onHide = onHide
        _bookmarks = ObservedObject(wrappedValue: model.bookmarks)
    }

    var body: some View {
        VStack(spacing: 0) {
            topRow
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    tiles
                    RebornTabList(model: model)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
            RebornNowPlaying(model: model)
        }
        .frame(width: Reborn.sidebarWidth)
    }

    /// The window buttons sit here; hide the sidebar at the right.
    private var topRow: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 76, height: 1)
            Spacer(minLength: 0)
            GlassCluster { ToolbarIconButton(symbol: "sidebar.left", help: "Hide Sidebar", action: onHide) }
        }
        .padding(.trailing, 12)
        .frame(height: Chrome.titleRowHeight)
        .background(Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()))
    }

    /// Pinned tabs first, then favourites not open as one: up to eight, four to a row.
    @ViewBuilder private var tiles: some View {
        let pinned = model.visibleTabs.filter(\.isPinned)
        let pinnedHosts = Set(pinned.compactMap { $0.url?.host?.lowercased() })
        // One tile per site: two bookmarks on the same site would show the same badge twice.
        var seen = pinnedHosts
        let favourites = model.isPrivate ? [] : Array(bookmarks.items(in: nil)
            .filter { seen.insert($0.url.host?.lowercased() ?? $0.url.absoluteString).inserted }
            .prefix(max(0, 8 - pinned.count)))
        if !pinned.isEmpty || !favourites.isEmpty {
            // Not a lazy grid: SwiftUI's kept hold of tiles (and their closed tabs) after they'd gone.
            TileGrid(minimum: 50, spacing: 10) {
                ForEach(pinned.prefix(8)) { tab in
                    let id = tab.id
                    RebornTile(title: tab.displayTitle, url: tab.url, selected: id == model.selectedTab?.id,
                               playing: tab.isPlayingAudio) { [weak model] in model?.selectedID = id }
                        .contextMenu { TabMenuItems(model: model, tab: tab, vertical: true) }
                }
                ForEach(favourites) { bookmark in
                    let host = bookmark.url.host
                    RebornTile(title: bookmark.title, url: bookmark.url,
                               selected: host != nil && model.selectedTab?.url?.host == host, playing: false) { [weak model] in
                        guard let model else { return }
                        // Already open: go to it rather than opening it twice.
                        if let open = model.visibleTabs.first(where: { host != nil && $0.url?.host == host }) {
                            model.selectedID = open.id
                        } else {
                            model.open(bookmark.url, inNewTab: !(model.selectedTab?.isBlank ?? true) || NSEvent.modifierFlags.contains(.command))
                        }
                    }
                }
            }
            .padding(.top, 4)
            .padding(.bottom, 22)
        }
    }
}

/// A favourite or pinned site: its badge on a white tile.
private struct RebornTile: View {
    let title: String
    let url: URL?
    let selected: Bool
    let playing: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            RebornBadge(url: url, size: 30)
                .frame(maxWidth: .infinity)
                .frame(height: 60)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(scheme == .dark ? Color.white.opacity(hovering ? 0.16 : 0.1) : Color.white.opacity(hovering ? 1 : 0.88))
                        .shadow(color: .black.opacity(hovering ? 0.1 : 0.05), radius: hovering ? 8 : 4, y: hovering ? 3 : 1.5)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(selected ? Reborn.ink.opacity(scheme == .dark ? 0 : 0.18) : .clear, lineWidth: 1.2)
                )
                .overlay(alignment: .topTrailing) {
                    if playing {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color(red: 0.95, green: 0.33, blue: 0.36))
                            .padding(6)
                    }
                }
                .offset(y: hovering ? -1 : 0)
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressScale())
        .onHover { inside in withAnimation(.snappy(duration: 0.18)) { hovering = inside } }
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: - Tabs

private struct RebornTabList: View {
    @ObservedObject var model: BrowserModel
    @State private var dragging: UUID?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let others = model.visibleTabs.filter { !$0.isPinned }
        VStack(alignment: .leading, spacing: 3) {
            header
            ForEach(others) { tab in
                let id = tab.id
                RebornTabRow(model: model, tab: tab, selected: id == model.selectedTab?.id, inSplit: model.isInSplit(tab))
                    .opacity(dragging == id ? 0.4 : 1)
                    .onDrag {
                        dragging = id
                        clearWhenReleased(id)
                        return NSItemProvider(object: id.uuidString as NSString)
                    }
                    .onDrop(of: [.text], delegate: SideTabDrop(target: id, model: model, dragging: $dragging))
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                    .id(id)
            }
            RebornNewTabRow { model.newTab(focus: true) }
        }
        .animation(Reborn.spring, value: others.map(\.id))
    }

    /// "Tabs", with the Orbit you're in and its switcher at the right.
    private var header: some View {
        HStack(spacing: 4) {
            Text(model.isPrivate ? "Stealth Tabs" : "Tabs")
                .font(Reborn.font(13, .medium))
                .foregroundStyle(scheme == .dark ? Color.white.opacity(0.6) : Reborn.ink2)
            Spacer(minLength: 4)
            if !model.isPrivate {
                SpaceName(spaceID: model.spaceID)
                SpaceButton(model: model).scaleEffect(0.82)
            }
        }
        .padding(.leading, 10)
        .frame(height: 26)
        .padding(.bottom, 2)
    }

    private func clearWhenReleased(_ id: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            guard dragging == id else { return }
            if NSEvent.pressedMouseButtons & 1 == 0 { dragging = nil } else { clearWhenReleased(id) }
        }
    }
}

private struct RebornTabRow: View {
    /// Not observed: a row only redraws when its own tab changes.
    let model: BrowserModel
    @ObservedObject var tab: BrowserTab
    let selected: Bool
    let inSplit: Bool
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    private var text: Color { scheme == .dark ? .white : Reborn.ink }

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                RebornBadge(url: tab.url, size: 20)
                if tab.isLoading && tab.url != nil {
                    // Loading: a fine ring round the badge.
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .trim(from: 0, to: max(0.08, tab.progress))
                        .stroke(text.opacity(0.55), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                        .frame(width: 25, height: 25)
                        .animation(.easeOut(duration: 0.25), value: tab.progress)
                }
            }
            .frame(width: 24, height: 24)
            if inSplit {
                Image(systemName: "rectangle.split.2x1").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(text.opacity(0.6))
            }
            Text(tab.displayTitle)
                .font(Reborn.font(14.5))
                .foregroundStyle(text.opacity(selected ? 1 : 0.86))
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(tab.isAsleep ? 0.55 : 1)
            Spacer(minLength: 2)
            if tab.isPlayingAudio || tab.isMuted {
                Button { tab.toggleMute() } label: {
                    Image(systemName: tab.isMuted ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tab.isMuted ? text.opacity(0.45) : Color(red: 0.95, green: 0.33, blue: 0.36))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(tab.isMuted ? "Unmute Tab" : "Mute Tab")
                .accessibilityLabel(tab.isMuted ? "Unmute Tab" : "Mute Tab")
            }
            if hovering {
                Button { model.close(tab) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(text.opacity(0.5))
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(text.opacity(0.07)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Close Tab (⌘W)")
                .accessibilityLabel("Close Tab")
                .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }
        }
        .padding(.leading, 9)
        .padding(.trailing, 7)
        .frame(height: 42)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? (scheme == .dark ? Color.white.opacity(0.14) : Color.white)
                      : (scheme == .dark ? Color.white.opacity(hovering ? 0.06 : 0) : Color.white.opacity(hovering ? 0.38 : 0)))
                .shadow(color: .black.opacity(selected ? 0.07 : 0), radius: 6, y: 2)
        )
        .contentShape(Rectangle())
        .onTapGesture { model.selectedID = tab.id }
        .onHover { inside in
            withAnimation(.snappy(duration: 0.15)) { hovering = inside }
            model.pointerOverTab(tab, inside)
        }
        .contextMenu { TabMenuItems(model: model, tab: tab, vertical: true) }
        .tabPreview(tab, selected: selected, edge: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.displayTitle)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

private struct RebornNewTabRow: View {
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 24, height: 24)
                Text("New Tab").font(Reborn.font(14.5))
                Spacer()
                Text("⌘T").font(.system(size: 11)).opacity(hovering ? 0.8 : 0)
            }
            .foregroundStyle(scheme == .dark ? Color.white.opacity(0.55) : Reborn.ink3)
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .frame(height: 40)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(hovering ? (scheme == .dark ? 0.06 : 0.38) : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in withAnimation(.snappy(duration: 0.15)) { hovering = inside } }
        .accessibilityLabel("New Tab")
    }
}

// MARK: - Now playing

/// What's playing in this window, in a white card at the foot of the sidebar: artwork, title,
/// where it's up to, and play/pause with a skip back and forward. Only asks the page while
/// something plays.
private struct RebornNowPlaying: View {
    @ObservedObject var model: BrowserModel
    @StateObject private var player = NowPlaying()
    @Environment(\.colorScheme) private var scheme

    private var text: Color { scheme == .dark ? .white : Reborn.ink }

    var body: some View {
        // Only the playing tab's ID is held on to: SwiftUI keeps these closures, and holding the
        // tab itself kept it alive after it was closed.
        let playingID = model.tabs.first { $0.isPlayingAudio && !$0.isAsleep }?.id
        Group {
            if let tab = player.tab, let info = player.info {
                card(tab: tab, info: info)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Reborn.spring, value: player.info == nil)
        .onAppear { [weak model] in player.follow(model?.tabs.first { $0.id == playingID }) }
        .onChange(of: playingID) { [weak model] _, id in player.follow(model?.tabs.first { $0.id == id }) }
        // Its tab closed: the card goes with it (a closed tab may not have let go of its page yet).
        .onChange(of: model.tabs.map(\.id)) { _, ids in
            if let id = player.tab?.id, !ids.contains(id) { player.stop() }
        }
    }

    private func card(tab: BrowserTab, info: NowPlaying.Info) -> some View {
        let site = Reborn.siteName(tab.url).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                artwork(tab: tab, info: info)
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.title)
                        .font(Reborn.font(15, .semibold))
                        .foregroundStyle(text)
                        .lineLimit(1)
                    Text([info.artist, site.map { "from \($0)" }].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · "))
                        .font(Reborn.font(13))
                        .foregroundStyle(text.opacity(0.55))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture { model.selectedID = tab.id }
            .help("Go to this tab")

            if info.duration > 0 {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(text.opacity(0.1))
                        Capsule().fill(text.opacity(0.85))
                            .frame(width: max(3, geo.size.width * min(1, info.position / info.duration)))
                    }
                }
                .frame(height: 3)
                .animation(.linear(duration: info.paused ? 0.2 : 1), value: info.position)
            }

            HStack(spacing: 0) {
                Text(info.duration > 0 ? Self.time(info.position) : "")
                    .frame(width: 44, alignment: .leading)
                Spacer()
                control("backward.fill", "Back 10 Seconds") { player.skip(-10) }
                Spacer()
                control(info.paused ? "play.fill" : "pause.fill", info.paused ? "Play" : "Pause", size: 18) { player.togglePlay() }
                    .contentTransition(.symbolEffect(.replace))
                Spacer()
                control("forward.fill", "Forward 10 Seconds") { player.skip(10) }
                Spacer()
                Text(info.duration > 0 ? Self.time(info.duration) : "")
                    .frame(width: 44, alignment: .trailing)
            }
            .font(Reborn.font(12).monospacedDigit())
            .foregroundStyle(text.opacity(0.5))
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(scheme == .dark ? Color.white.opacity(0.1) : Color.white.opacity(0.92))
                .shadow(color: .black.opacity(0.07), radius: 10, y: 3)
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 14)
    }

    private func artwork(tab: BrowserTab, info: NowPlaying.Info) -> some View {
        let color = Reborn.siteName(tab.url).map(Reborn.badgeColor) ?? Color(red: 0.36, green: 0.36, blue: 0.84)
        return ZStack {
            // No artwork from the site: a little sunset in its colour.
            LinearGradient(colors: [Color(red: 0.98, green: 0.55, blue: 0.4), color], startPoint: .top, endPoint: .bottom)
            Circle().fill(Color(red: 1, green: 0.62, blue: 0.42)).frame(width: 22, height: 22).offset(x: -5, y: -6)
            Rectangle().fill(color).frame(height: 18).frame(maxHeight: .infinity, alignment: .bottom)
            if let art = info.artwork {
                AsyncImage(url: art) { image in image.resizable().scaledToFill() } placeholder: { Color.clear }
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func control(_ symbol: String, _ label: String, size: CGFloat = 13, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(text)
                .frame(width: 32, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .help(label)
        .accessibilityLabel(label)
    }

    static func time(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// Reads and drives the media in one tab, once a second while something plays there (and
/// stops asking as soon as nothing does).
@MainActor
private final class NowPlaying: ObservableObject {
    struct Info: Equatable {
        var title: String
        var artist: String
        var artwork: URL?
        var position: Double
        var duration: Double
        var paused: Bool
    }

    @Published private(set) var info: Info?
    private(set) weak var tab: BrowserTab?
    private var timer: Timer?
    private var idleTicks = 0

    private static let read = """
    (() => { const all = [...document.querySelectorAll('video,audio')].filter(e => e.duration > 0 || !e.paused);
      if (!all.length) return null;
      const m = all.find(e => !e.paused) || all[0];
      const md = navigator.mediaSession && navigator.mediaSession.metadata;
      const art = md && md.artwork && md.artwork.length ? md.artwork[md.artwork.length - 1].src : null;
      return { t: (md && md.title) || document.title || '', a: (md && md.artist) || '', art: art,
               cur: m.currentTime || 0, dur: isFinite(m.duration) ? m.duration : 0, paused: m.paused }; })()
    """

    func follow(_ newTab: BrowserTab?) {
        guard let newTab else {
            // Nothing plays any more: the card stays (paused) while its tab is open.
            if tab == nil || tab?.hasPageView != true { stop() }
            return
        }
        if newTab !== tab { tab = newTab; info = nil }
        idleTicks = 0
        refresh()
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate(); timer = nil
        tab = nil
        info = nil
    }

    private func refresh() {
        guard let tab, tab.hasPageView, !tab.isAsleep else { stop(); return }
        let pageURL = tab.url
        let fallbackTitle = tab.displayTitle
        tab.webView.evaluateJavaScript(Self.read, in: nil, in: .defaultClient) { [weak self] result in
            guard let self else { return }
            guard case .success(let value) = result, let d = value as? [String: Any] else { self.stop(); return }
            let artwork = (d["art"] as? String).flatMap { URL(string: $0, relativeTo: pageURL) }.flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil }
            var title = (d["t"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { title = fallbackTitle }
            let next = Info(title: String(title.prefix(120)), artist: String((d["a"] as? String ?? "").prefix(80)),
                            artwork: artwork, position: d["cur"] as? Double ?? 0,
                            duration: d["dur"] as? Double ?? 0, paused: d["paused"] as? Bool ?? true)
            if next != self.info { self.info = next }
            // Paused a while: stop asking every second (playing again starts it up).
            self.idleTicks = next.paused ? self.idleTicks + 1 : 0
            if self.idleTicks > 5 { self.timer?.invalidate(); self.timer = nil }
        }
    }

    func togglePlay() {
        run("(() => { const all = [...document.querySelectorAll('video,audio')]; const m = all.find(e => !e.paused) || all.find(e => e.duration > 0); if (m) { m.paused ? m.play() : m.pause(); } })()")
    }

    func skip(_ seconds: Double) {
        run("(() => { const all = [...document.querySelectorAll('video,audio')]; const m = all.find(e => !e.paused) || all.find(e => e.duration > 0); if (m) m.currentTime = Math.max(0, Math.min((m.duration || 1e9), m.currentTime + (\(seconds)))); })()")
    }

    private func run(_ script: String) {
        guard let tab, tab.hasPageView else { return }
        tab.webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] _ in
            Task { @MainActor in
                guard let self, let tab = self.tab else { return }
                self.follow(tab)
            }
        }
    }
}

// MARK: - Toolbar pieces

/// A plain icon button, as in the photo: no capsule, a soft square under the pointer.
struct RebornIconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 15
    var weight: Font.Weight = .regular
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: weight))
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hovering && enabled ? 0.06 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary.opacity(enabled ? 0.75 : 0.25))
        .onHover { inside in withAnimation(.snappy(duration: 0.15)) { hovering = inside } }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Back and forward: plain chevrons, faded when there's nowhere to go.
struct RebornNavButtons: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        GlassCluster {
            ToolbarIconButton(symbol: "chevron.left", help: "Back (⌘[)") { tab.goBack() }
                .disabled(!tab.canGoBack)
            Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 20)
            ToolbarIconButton(symbol: "chevron.right", help: "Forward (⌘])") { tab.goForward() }
                .disabled(!tab.canGoForward)
        }
    }
}

/// "PiP" in red inside the address pill while the page has a video that can float.
struct RebornPiPBadge: View {
    let floating: Bool
    let hovering: Bool

    var body: some View {
        Text(floating ? "Exit PiP" : "PiP")
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 19)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(red: 0.95, green: 0.27, blue: 0.33)))
            .shadow(color: Color(red: 0.95, green: 0.27, blue: 0.33).opacity(hovering ? 0.4 : 0.15), radius: hovering ? 5 : 2, y: 1)
            .scaleEffect(hovering ? 1.05 : 1)
    }
}

// MARK: - Downloads

/// A file's kind as a small coloured tile with its extension: music rose, video violet,
/// documents orange, pictures teal, everything else slate.
struct RebornFileBadge: View {
    let filename: String

    static func colors(for filename: String) -> [Color] {
        let ext = (filename as NSString).pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        func conforms(_ t: UTType) -> Bool { type?.conforms(to: t) == true }
        if conforms(.audio) { return [Color(red: 1, green: 0.36, blue: 0.47), Color(red: 0.95, green: 0.2, blue: 0.38)] }
        if conforms(.movie) { return [Color(red: 0.55, green: 0.42, blue: 1), Color(red: 0.42, green: 0.27, blue: 0.95)] }
        if conforms(.pdf) || conforms(.presentation) { return [Color(red: 1, green: 0.62, blue: 0.4), Color(red: 0.98, green: 0.47, blue: 0.27)] }
        if conforms(.image) { return [Color(red: 0.25, green: 0.82, blue: 0.76), Color(red: 0.1, green: 0.66, blue: 0.64)] }
        if conforms(.text) || conforms(.spreadsheet) || ["doc", "docx", "pages", "rtf"].contains(ext) {
            return [Color(red: 0.33, green: 0.62, blue: 1), Color(red: 0.2, green: 0.47, blue: 0.95)]
        }
        return [Color(red: 0.52, green: 0.56, blue: 0.66), Color(red: 0.4, green: 0.43, blue: 0.53)]
    }

    /// The colour its progress line fills with.
    static func tint(for filename: String) -> Color { colors(for: filename)[1] }

    var body: some View {
        let ext = (filename as NSString).pathExtension
        let colors = Self.colors(for: filename)
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) {
                Text(ext.isEmpty ? "FILE" : String(ext.uppercased().prefix(4)))
                    .font(.system(size: 10.5, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.bottom, 6)
            }
            .frame(width: 42, height: 42)
            .accessibilityHidden(true)
    }
}
