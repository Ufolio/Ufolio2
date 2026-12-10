import SwiftUI
import WebKit

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, appearance, spaces, performance, adBlocker, extensions, privacy, passwords, keyboard, updates
    var id: String { rawValue }

    /// The sidebar's sections.
    static let groups: [(title: String, tabs: [SettingsTab])] = [
        ("", [.general, .appearance, .spaces]),
        ("Browsing", [.performance, .extensions, .keyboard]),
        ("Protection", [.adBlocker, .privacy, .passwords]),
        ("Ufolio", [.updates]),
    ]

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .spaces: return "Orbits & Profiles"
        case .performance: return "Performance"
        case .adBlocker: return "Force Field"
        case .extensions: return "Extensions"
        case .privacy: return "Privacy & Security"
        case .passwords: return "Passwords & AutoFill"
        case .keyboard: return "Keyboard"
        case .updates: return "Software Update"
        }
    }

    /// Words that find this section in the Settings search.
    var keywords: String {
        switch self {
        case .general: return "default browser homepage startup new tab window search engine suggestions history import downloads safe files favourites translate translation language"
        case .appearance: return "tabs vertical side sidebar layout theme dark light night day accent colour color start page greeting favourites suggestions recently closed motion animation zoom bookmarks bar tab bar address"
        case .spaces: return "spaces profiles workspaces work personal accounts sign in cookies separate containers"
        case .performance: return "performance speed fast power battery saver eco carbon energy green memory ram tab sleep graphics 120hz smooth frame rate video pause"
        case .adBlocker: return "blocking mode strict standard off ads ad blocker trackers block filter list easylist cookie banners collapse zapper hidden elements counter statistics forget close closed sign out signed out scripts fingerprinting hagezi pop-ups"
        case .extensions: return "chrome extension extensions web store add-on plugin dark reader"
        case .privacy: return "torrent torrents magnet bittorrent transmission qbittorrent fingerprinting farbling redirects debounce amp cookies https tracking gpc fraud phishing look-alike clean links camera microphone pop-ups autoplay javascript website data clear location"
        case .passwords: return "autofill passwords credit cards contact card keychain vault touch id lock ask"
        case .keyboard: return "keyboard shortcuts keys hotkeys customise command"
        case .updates: return "update updates version changelog what's new release notes"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintbrush.fill"
        case .spaces: return "square.stack.3d.up.fill"
        case .performance: return "speedometer"
        case .adBlocker: return "hush"
        case .extensions: return "puzzlepiece.extension.fill"
        case .privacy: return "hand.raised.fill"
        case .passwords: return "key.fill"
        case .keyboard: return "keyboard.fill"
        case .updates: return "arrow.down.circle.fill"
        }
    }

    /// The tile colours, picked to match the System Settings palette.
    var colors: [Color] {
        switch self {
        case .general: return [Color(white: 0.62), Color(white: 0.45)]
        case .appearance: return [Color(red: 0.30, green: 0.55, blue: 1.0), Color(red: 0.42, green: 0.32, blue: 0.95)]
        case .spaces: return [Color(red: 0.20, green: 0.78, blue: 0.65), Color(red: 0.10, green: 0.55, blue: 0.55)]
        case .performance: return [Color(red: 1.0, green: 0.45, blue: 0.35), Color(red: 0.90, green: 0.25, blue: 0.30)]
        case .adBlocker: return [Color(red: 0.55, green: 0.40, blue: 1.0), Color(red: 0.36, green: 0.26, blue: 0.86)]
        case .extensions: return [Color(red: 1.0, green: 0.62, blue: 0.25), Color(red: 0.95, green: 0.42, blue: 0.18)]
        case .privacy: return [Color(red: 0.25, green: 0.60, blue: 1.0), Color(red: 0.10, green: 0.42, blue: 0.95)]
        case .passwords: return [Color(red: 0.60, green: 0.62, blue: 0.66), Color(red: 0.40, green: 0.42, blue: 0.46)]
        case .keyboard: return [Color(white: 0.55), Color(white: 0.38)]
        case .updates: return [Color(red: 0.62, green: 0.62, blue: 0.65), Color(red: 0.44, green: 0.44, blue: 0.48)]
        }
    }
}

enum SettingsOpener {
    /// Opens Hush Settings (⌘,), optionally on a particular section.
    static func open(tab: SettingsTab? = nil) {
        if let tab { UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab") }
        // After any open popover or menu has closed.
        DispatchQueue.main.async { MainActor.assumeIsolated { SettingsWindow.show() } }
    }
}

/// Ufolio Settings, in the look of ufoliobrowser.com: flat solid colours, big tight headlines,
/// white cards on a soft grey canvas, pill buttons and Ufolio violet. A sidebar of sections on the
/// left (the chosen one in a violet pill that glides between them), the section on the right.
struct SettingsView: View {
    @AppStorage("settingsTab") private var selection = SettingsTab.general.rawValue
    @AppStorage(Prefs.accent) private var accent = AccentChoice.system.rawValue
    @State private var query = ""
    @State private var scrolled = false
    @FocusState private var searching: Bool
    @Namespace private var pill
    @Environment(\.colorScheme) private var scheme

    private var tab: SettingsTab { SettingsTab(rawValue: selection) ?? .general }

    private var visibleTabs: [SettingsTab] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return SettingsTab.allCases }
        return SettingsTab.allCases.filter { $0.title.lowercased().contains(q) || $0.keywords.contains(q) }
    }

    /// Ufolio violet, as on the website, unless you've picked an accent colour of your own.
    private var tint: Color {
        let choice = AccentChoice(rawValue: accent) ?? .system
        return choice == .system ? SettingsColors.violet : (choice.color ?? SettingsColors.violet)
    }

    var body: some View {
        Group {
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 250)
                    // Frosted, like the browser's own sidebar.
                    .background(GreenGlass())
                Rectangle().fill(SettingsColors.divider).frame(width: 1)
                detail
            }
            .overlay(GlassReflection().allowsHitTesting(false))
            
        }
        .ignoresSafeArea()
        .frame(width: 960, height: 720)
        .tint(tint)
        .accentColor(tint)
        .environment(\.settingsScrolled) { value in if scrolled != value { scrolled = value } }
        .onChange(of: query) { _, q in
            // Searching jumps straight to the first matching section.
            if !q.isEmpty, let first = visibleTabs.first, first != tab { select(first) }
        }
        // The window opens with nothing chosen (macOS would otherwise put the cursor in Search).
        .onAppear {
            DispatchQueue.main.async {
                searching = false
                // Only the Settings window's own field (this used to take the cursor out of the
                // address bar when Settings was opened behind the browser).
                SettingsWindow.current?.makeFirstResponder(nil)
            }
        }
        .background {
            // ⌘F goes to the search field.
            Button("") { searching = true }.keyboardShortcut("f").hidden()
        }
    }

    private func select(_ new: SettingsTab) {
        withAnimation(SettingsMotion.page) { selection = new.rawValue }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 52)   // the window's close/minimise/zoom buttons sit here
            SettingsSearchField(text: $query, focused: $searching)
                .padding(.horizontal, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    SidebarCard { select(.updates) }
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                    ForEach(SettingsTab.groups, id: \.title) { group in
                        let tabs = group.tabs.filter(visibleTabs.contains)
                        if !tabs.isEmpty {
                            if query.isEmpty, !group.title.isEmpty {
                                Text(Live.ui(group.title))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(SettingsColors.text3)
                                    .padding(.leading, 10)
                                    .padding(.top, 16)
                                    .padding(.bottom, 5)
                            } else {
                                Color.clear.frame(height: 10)
                            }
                            ForEach(tabs) { item in
                                SidebarRow(tab: item, chosen: item == tab, pill: pill) { select(item) }
                            }
                        }
                    }
                    if visibleTabs.isEmpty {
                        Text("No settings match “\(query)”")
                            .font(.system(size: 12.5))
                            .foregroundStyle(SettingsColors.text2)
                            .padding(.horizontal, 10)
                            .padding(.top, 18)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.never)
        }
    }

    // MARK: Section

    private var detail: some View {
        ZStack(alignment: .top) {
            ZStack {
                Group {
                    switch tab {
                    case .general: GeneralSettings()
                    case .appearance: AppearanceSettings()
                    case .adBlocker: AdBlockerSettings()
                    case .extensions: ExtensionSettings()
                    case .privacy: PrivacySettings()
                    case .passwords: PasswordSettings()
                    case .performance: PerformanceSettings()
                    case .spaces: SpacesSettings()
                    case .keyboard: KeyboardSettings()
                    case .updates: UpdateSettings()
                    }
                }
                .id(tab)
                // Every button on every Settings page is the same pill (they used to vary with their words).
                .buttonStyle(SettingsButtonStyle())
                .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 12)), removal: .opacity))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // The bar along the top: clear over the headline, then (once it has scrolled away) the
            // section's name in small type over a solid strip with a hairline, as on Apple's pages.
            ZStack {
                VisualEffect(material: .headerView, blending: .withinWindow).opacity(scrolled ? 1 : 0)
                Text(Live.ui(tab.title))
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(-0.1)
                    .opacity(scrolled ? 1 : 0)
                    .offset(y: scrolled ? 0 : 4)
            }
            .frame(height: 52)
            .overlay(alignment: .bottom) {
                Rectangle().fill(SettingsColors.stroke).frame(height: 1).opacity(scrolled ? 1 : 0)
            }
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.2), value: scrolled)
        }
        // The whole window is frosted glass: your desktop shows softly through it.
        .background {
            GreenGlass()
        }
        .onChange(of: tab) { _, _ in scrolled = false }
    }
}

/// Settings' animations, in one place so every part moves alike.
enum SettingsMotion {
    /// Changing section, the sidebar's pill and the page under it.
    static let page = Animation.spring(response: 0.38, dampingFraction: 0.86)
    /// Pointer feedback: hovering and pressing.
    static let hover = Animation.easeOut(duration: 0.14)
}

private struct SettingsScrolledKey: EnvironmentKey { static let defaultValue: (Bool) -> Void = { _ in } }

extension EnvironmentValues {
    /// Told whether the Settings page has scrolled its headline away (for the bar along the top).
    var settingsScrolled: (Bool) -> Void {
        get { self[SettingsScrolledKey.self] }
        set { self[SettingsScrolledKey.self] = newValue }
    }
}

/// A section in the sidebar: its tile and name, in a violet pill when chosen.
private struct SidebarRow: View {
    let tab: SettingsTab
    let chosen: Bool
    let pill: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                IconTile(symbol: tab.symbol, colors: tab.colors, size: 26)
                Text(Live.ui(tab.title))
                    .font(.system(size: 13.5, weight: chosen ? .semibold : .medium))
                    .tracking(-0.15)
                    .foregroundStyle(chosen ? Color.accentColor : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(height: 36)
            .background {
                if chosen {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(SettingsColors.violetSoft)
                        .matchedGeometryEffect(id: "pill", in: pill)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(SettingsColors.raised)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(SettingsMotion.hover, value: hovering)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Shrinks a touch while pressed.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

/// The sidebar's search field: a soft grey pill, as on the website.
private struct SettingsSearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SettingsColors.text3)
            TextField("Search", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused(focused)
                .onExitCommand { text = ""; focused.wrappedValue = false }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(SettingsColors.text3)
                }
                .buttonStyle(.plain)
                .transition(.opacity.combined(with: .scale(scale: 0.7)))
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(SettingsColors.raised))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(focused.wrappedValue ? 0.55 : 0), lineWidth: 1.5))
        .animation(SettingsMotion.hover, value: text.isEmpty)
        .animation(SettingsMotion.hover, value: focused.wrappedValue)
    }
}

/// The card at the top of the sidebar: Ufolio, its version and whether it's up to date.
private struct SidebarCard: View {
    let action: () -> Void
    @ObservedObject private var updater = Updater.shared
    @State private var hovering = false

    private var update: String? {
        switch updater.state {
        case .available(let v), .downloading(let v, _), .ready(let v): return v
        default: return nil
        }
    }

    private var status: String {
        if let update { return "Update available: \(update)" }
        switch updater.state {
        case .upToDate: return "Up to date"
        case .checking: return "Checking for updates…"
        default: return "Version \(updater.currentVersion)"
        }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                HushLogoTile(size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ufolio Browser").font(.system(size: 13.5, weight: .semibold)).tracking(-0.2)
                    HStack(spacing: 5) {
                        if update != nil { Circle().fill(SettingsColors.green).frame(width: 6, height: 6) }
                        Text(status).font(.system(size: 11.5)).foregroundStyle(SettingsColors.text2).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(hovering ? SettingsColors.violetSoft : SettingsColors.raised))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(SettingsMotion.hover, value: hovering)
    }
}

// MARK: - Shared pieces

/// Settings' page layout: one centred column of white cards on the grey canvas, each with its
/// title above and any note below. The page's headline and "bare" sections are drawn as they are.
struct SafariFormStyle: FormStyle {
    /// For a form inside a sheet: no page margins (they're for the Settings window, under its
    /// title bar) and no telling the window's top bar about scrolling.
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        FormBody(configuration: configuration, compact: compact)
    }

    private struct FormBody: View {
        let configuration: FormStyleConfiguration
        let compact: Bool
        @Environment(\.settingsScrolled) private var scrolled

        var body: some View {
            ScrollView {
                // Lazy: only the sections on screen are built, so a long page opens straight away.
                LazyVStack(alignment: .leading, spacing: 0) {
                    Group(sections: configuration.content) { sections in
                        ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                            if index == 0 && section.header.isEmpty || section.containerValues.bareSection {
                                section.header
                                section.content
                                section.footer
                            } else {
                                if !section.header.isEmpty {
                                    section.header.padding(.leading, 4)
                                } else {
                                    Color.clear.frame(height: 14)
                                }
                                SettingsCard { section.content }
                                if !section.footer.isEmpty {
                                    section.footer
                                        .font(.system(size: 12))
                                        .foregroundStyle(SettingsColors.text3)
                                        .padding(.horizontal, 6)
                                        .padding(.top, 8)
                                }
                            }
                        }
                    }
                }
                .font(.system(size: 13.5))
                .toggleStyle(SettingsSwitchStyle())
                .textFieldStyle(SettingsFieldStyle())
                .labeledContentStyle(SafariLabeledStyle())
                .padding(.horizontal, compact ? 2 : 44)
                .padding(.top, compact ? 0 : 52)
                .padding(.bottom, compact ? 4 : 48)
                .frame(maxWidth: 700, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollContentBackground(.hidden)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 96 } action: { _, now in
                if !compact { scrolled(now) }
            }
        }
    }
}

/// Settings toggles: the label on the left and the switch on the right.
struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 12) {
            configuration.label
            Spacer(minLength: 16)
            Toggle("", isOn: configuration.$isOn)
                .labelsHidden()
                .toggleStyle(FluidSwitchStyle())
        }
    }
}

private struct BareSectionKey: ContainerValueKey { static let defaultValue = false }

extension ContainerValues {
    /// A Settings section drawn without a card (for content that has its own cards).
    var bareSection: Bool {
        get { self[BareSectionKey.self] }
        set { self[BareSectionKey.self] = newValue }
    }
}

extension View {
    /// Draws this Settings section without a card around it.
    func bareSection() -> some View { containerValue(\.bareSection, true) }
}

/// The website's colours (ufoliobrowser.com's styles.css), light and dark; the surfaces are
/// see-through veils, so the window's frosted glass shows through.
enum SettingsColors {
    private static func pair(_ light: UInt32, _ dark: UInt32, _ alpha: CGFloat = 1) -> Color {
        func ns(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
        }
        return Color(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark) : ns(light)
        })
    }

    /// Behind the cards (--bg-tint; black in dark mode, as the website).
    static let canvas = pair(0xF5F5F7, 0x000000)
    /// The sidebar (--bg).
    static let sidebar = pair(0xFFFFFF, 0x0E0E10)
    /// The cards: a frosted veil of --surface.
    static let card = veil(light: 0.55, dark: 0.07)
    /// Buttons, fields and hover: a fainter veil.
    static let raised = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.09) : NSColor(white: 0, alpha: 0.055)
    })
    /// The cards' edge.
    static let edge = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 1, alpha: 0.7)
    })
    private static func veil(light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            NSColor(white: 1, alpha: a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
    }
    /// Lines (--line).
    static let stroke = pair(0xE3E3E8, 0x2A2A2E)
    /// The hairlines between a card's rows.
    static let divider = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 0, alpha: 0.07)
    })
    static let text2 = pair(0x6E6E73, 0xA1A1A6)
    static let text3 = pair(0x86868B, 0x86868B)
    static let violet = pair(0x6C3FD1, 0x9B78FF)
    static let violetSoft = pair(0xEFE9FC, 0x241A3F)
    static let green = pair(0x4CC94A, 0x4CC94A)
}

/// A rounded white card of rows with hairlines between them.
struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(SettingsColors.divider).frame(height: 1).padding(.leading, 18)
                    }
                    row
                        .padding(.horizontal, 18)
                        .padding(.vertical, 13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background {
            // The shadow is on a plain shape, not on the rows (which would redraw with it).
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(SettingsColors.card)
                .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.04), radius: 1, y: 1)
                .shadow(color: Color(red: 0.11, green: 0.11, blue: 0.12).opacity(scheme == .dark ? 0 : 0.05), radius: 14, y: 6)
        }
        // A fine bright edge, like light catching frosted glass.
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(SettingsColors.edge, lineWidth: 0.75))
    }
}

/// The label on the left, the control on the right of the row.
struct SafariLabeledStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label
            Spacer(minLength: 16)
            configuration.content
        }
    }
}

/// A section's title above its card: bold and tight, as the website's headings.
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(Live.ui(text))
            .font(.system(size: 17, weight: .bold))
            .tracking(-0.45)
            .foregroundStyle(.primary)
            .padding(.top, 30)
            .padding(.bottom, 10)
    }
}

/// A rounded icon tile in one flat colour.
struct IconTile: View {
    let symbol: String
    let colors: [Color]
    var size: CGFloat = 22

    private var fill: Color {
        guard let first = colors.first else { return .gray }
        guard colors.count > 1 else { return first }
        return first.mix(with: colors[1], by: 0.5)
    }

    var body: some View {
        Group {
            if symbol == "hush" {
                // Force Field uses the Ufolio mark itself.
                HushMark(showStars: false).padding(size * 0.16)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(fill))
    }
}

/// The top of every Settings page, like a section of the website: the tile, the group's name in
/// violet, a big tight headline and a line saying what's here.
struct SettingsHeader: View {
    let tab: SettingsTab
    let subtitle: String

    private var eyebrow: String {
        let group = SettingsTab.groups.first { $0.tabs.contains(tab) }?.title ?? ""
        return group.isEmpty ? "Settings" : group
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            IconTile(symbol: tab.symbol, colors: tab.colors, size: 52)
                .padding(.bottom, 18)
            Text(eyebrow)
                .font(.system(size: 14, weight: .semibold))
                .tracking(-0.2)
                .foregroundStyle(Color.accentColor)
                .padding(.bottom, 4)
            Text(Live.ui(tab.title))
                .font(.system(size: 38, weight: .bold))
                .tracking(-1.5)
                .padding(.bottom, 8)
            Text(subtitle)
                .font(.system(size: 15))
                .tracking(-0.2)
                .lineSpacing(2)
                .foregroundStyle(SettingsColors.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20)
        .padding(.bottom, 4)
    }
}

/// A toggle with a small coloured icon and a grey explanation underneath.
struct DescribedToggle: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    private static let blue = [Color(red: 0.30, green: 0.60, blue: 1.0), Color(red: 0.15, green: 0.42, blue: 0.95)]
    private static let green = [Color(red: 0.30, green: 0.78, blue: 0.45), Color(red: 0.15, green: 0.58, blue: 0.30)]
    private static let orange = [Color(red: 1.0, green: 0.65, blue: 0.25), Color(red: 0.95, green: 0.45, blue: 0.15)]
    private static let purple = [Color(red: 0.62, green: 0.48, blue: 1.0), Color(red: 0.42, green: 0.30, blue: 0.88)]
    private static let pink = [Color(red: 1.0, green: 0.42, blue: 0.62), Color(red: 0.85, green: 0.22, blue: 0.45)]
    private static let red = [Color(red: 1.0, green: 0.42, blue: 0.36), Color(red: 0.86, green: 0.22, blue: 0.20)]
    private static let teal = [Color(red: 0.25, green: 0.78, blue: 0.82), Color(red: 0.10, green: 0.55, blue: 0.62)]
    private static let grey = [Color(white: 0.62), Color(white: 0.44)]

    private static let icons: [String: (String, [Color])] = [
        "Show search suggestions": ("magnifyingglass", blue),
        "Suggest favourites": ("star.fill", orange),
        "Block annoyances": ("bell.slash.fill", orange),
        "Block chat widgets": ("bubble.left.and.bubble.right.fill", blue),
        "Keep lists up to date": ("arrow.triangle.2.circlepath", green),
        "Fingerprinting protection": ("touchid", purple),
        "Skip tracking redirects": ("arrow.uturn.right", teal),
        "Open original pages instead of AMP": ("bolt.slash.fill", orange),
        "Pause sound and video in background tabs": ("pause.circle.fill", green),
        "Free up memory automatically": ("memorychip.fill", blue),
        "Open “safe” files after downloading": ("arrow.down.doc.fill", teal),
        "Translucent background": ("square.on.square.squareshape.controlhandles", purple),
        "Reduce motion": ("figure.walk.motion", grey),
        "Block third-party cookies": ("hand.raised.fill", blue),
        "Upgrade connections to HTTPS": ("lock.fill", green),
        "Clean tracking from links": ("link", teal),
        "Warn about look-alike websites": ("exclamationmark.triangle.fill", orange),
        "Ask websites not to sell or share my data": ("person.crop.circle.badge.xmark", purple),
        "Warn when visiting a fraudulent website": ("shield.lefthalf.filled.trianglebadge.exclamationmark", red),
        "Collapse empty ad spaces": ("rectangle.compress.vertical", purple),
        "Reject cookie banners automatically": ("xmark.seal.fill", pink),
        "Hide cookie banners": ("eye.slash.fill", grey),
        "Download and install updates automatically": ("arrow.down.circle.fill", green),
        "Show Browser Alerts": ("bell.badge.fill", orange),
    ]

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 11) {
                if let icon = Self.icons[title] {
                    IconTile(symbol: icon.0, colors: icon.1, size: 26)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(Live.ui(title))
                    Text(Live.ui(detail)).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Grey explanatory text under a section.
struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(Live.ui(text)).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Sites you've answered, with a menu to change each answer.
private struct RememberedPermissions: View {
    let kinds: [PermissionKind]
    @ObservedObject private var permissions = SitePermissions.shared

    private struct Row { let host: String; let kind: PermissionKind; let allowed: Bool; var id: String { host + "|" + kind.rawValue } }
    private var rows: [Row] {
        permissions.decisions.keys.sorted().flatMap { host in
            kinds.compactMap { kind in permissions.decisions[host]?[kind.rawValue].map { Row(host: host, kind: kind, allowed: $0) } }
        }
    }

    var body: some View {
        if rows.isEmpty {
            Text("No websites yet. When you choose Always Allow, the site appears here.")
                .foregroundStyle(.secondary)
        } else {
            // Site and kind together: a site with camera and microphone answers has two rows,
            // and identical IDs made SwiftUI mix them up (the menu could change the wrong one).
            ForEach(rows, id: \.id) { row in
                HStack(spacing: 10) {
                    Favicon(url: URL(string: "https://\(row.host)"), size: 16)
                    Text(row.host)
                    if kinds.count > 1 {
                        Image(systemName: row.kind.symbol).foregroundStyle(.secondary).font(.system(size: 11))
                    }
                    Spacer()
                    Menu {
                        Button("Always Allow") { permissions.set(true, for: row.host, [row.kind]) }
                        Button("Don’t Allow") { permissions.set(false, for: row.host, [row.kind]) }
                        Divider()
                        Button("Ask Next Time") { permissions.forget(row.host, kinds: [row.kind]) }
                    } label: {
                        Text(row.allowed ? "Always Allow" : "Don’t Allow")
                    }
                    .fixedSize()
                }
            }
        }
    }
}

// MARK: - General

private struct GeneralSettings: View {
    @AppStorage(Prefs.translateAutomatically) private var translateAutomatically = true
    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.searchSuggestions) private var suggestions = true
    @AppStorage(Prefs.launchBehavior) private var launch = LaunchBehavior.startPage.rawValue
    @AppStorage(Prefs.newWindowPage) private var newWindowPage = NewTabPage.startPage.rawValue
    @AppStorage(Prefs.newTabPage) private var newTabPage = NewTabPage.startPage.rawValue
    @AppStorage(Prefs.homepage) private var homepage = ""
    @AppStorage(Prefs.historyRetention) private var historyRetention = HistoryRetention.year.rawValue
    @AppStorage(Prefs.offerBookmarks) private var offerBookmarks = true
    @AppStorage(Prefs.downloadFolder) private var downloadFolder = ""
    @AppStorage(Prefs.downloadRetention) private var downloadRetention = DownloadRetention.oneDay.rawValue
    @AppStorage(Prefs.askWhereToSave) private var askWhereToSave = false
    @AppStorage(Prefs.sortDownloads) private var sortDownloads = false
    @AppStorage(Prefs.openSafeFiles) private var openSafeFiles = false
    @AppStorage(Prefs.askDefaultBrowser) private var askDefault = true
    @State private var isDefaultBrowser = false   // checked when the pane appears (asking macOS isn't free)
    /// Other browsers to import from, found when the pane appears (not on every redraw).
    @State private var importSources: [BrowserImporter.Source] = []
    @State private var importStatus: String?
    @State private var importing = false

    private var engineName: String { (SearchEngine(rawValue: engine) ?? .google).name }

    var body: some View {
        Form {
            Section {
                SettingsHeader(tab: .general, subtitle: "How Ufolio starts, searches, remembers and downloads.")
            }

            Section {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                    Text(isDefaultBrowser ? "Ufolio is your default web browser." : "Ufolio isn’t your default web browser.")
                    Spacer()
                    if isDefaultBrowser {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                    } else {
                        Button("Set Default…") { DefaultBrowser.makeDefault { isDefaultBrowser = $0 } }
                    }
                }
                if !isDefaultBrowser {
                    Toggle("Ask when Ufolio opens", isOn: $askDefault)
                }
            } header: { SectionTitle("Default browser") }

            Section {
                SyncSettingsRow()
            } header: { SectionTitle("Ufolio Sync") }

            Section {
                HStack(spacing: 10) {
                    IconTile(symbol: "sparkles", colors: [Color(red: 0.62, green: 0.48, blue: 1.0), Color(red: 0.42, green: 0.30, blue: 0.88)], size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Setup guide")
                        Text("Go through the first-run questions again: importing, search, Force Field, tabs and look.")
                            .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    }
                    Spacer()
                    Button("Run Again…") {
                        NotificationCenter.default.post(name: SetupGuide.showAgain, object: nil)
                        NSApp.keyWindow?.close()   // close Settings so the guide is in view
                    }
                }
            }

            Section {
                LabeledContent("Ufolio opens with") { FluidPicker(selection: $launch, options: LaunchBehavior.allCases.map { ($0.rawValue, $0.label) }) }
                LabeledContent("New windows open with") { FluidPicker(selection: $newWindowPage, options: NewTabPage.allCases.map { ($0.rawValue, $0.label) }) }
                LabeledContent("New tabs open with") { FluidPicker(selection: $newTabPage, options: NewTabPage.allCases.map { ($0.rawValue, $0.label) }) }
                LabeledContent("Homepage") {
                    HStack {
                        TextField("", text: $homepage, prompt: Text("example.com"))
                            .textFieldStyle(SettingsFieldStyle())
                            .frame(maxWidth: 260)
                        // Never a Stealth window's page: that wrote what you visited in Stealth into Settings.
                        Button("Set to Current Page") {
                            if let url = BrowserModel.frontmostNormal?.selectedTab?.url { homepage = url.absoluteString }
                        }
                        .disabled(BrowserModel.frontmostNormal?.selectedTab?.url == nil)
                    }
                }
            } header: { SectionTitle("Startup") }

            Section {
                SearchPreview(engineName: engineName)
                LabeledContent("Search engine") { FluidPicker(selection: $engine, options: SearchEngine.allCases.map { ($0.rawValue, $0.name) }) }
                DescribedToggle(title: "Show search suggestions",
                                detail: "What you type in the address bar is sent to \(engineName) to suggest searches.",
                                isOn: $suggestions)
            } header: { SectionTitle("Search") }

            Section {
                LabeledContent("Remove history items") { FluidPicker(selection: $historyRetention, options: HistoryRetention.allCases.map { ($0.rawValue, $0.label) }) }
                // A shorter time takes effect straight away.
                .onChange(of: historyRetention) { _, _ in HistoryStore.all.forEach { $0.prune() } }
                HStack {
                    Menu("Import History and Bookmarks") {
                        ForEach(importSources) { source in
                            Button(source.name) { runImport(source) }
                        }
                    }
                    .fixedSize()
                    // No other browsers found: it used to open an empty menu.
                    .disabled(importing || importSources.isEmpty)
                    if importing { ProgressView().controlSize(.small) }
                    if let importStatus { Text(importStatus).font(.system(size: 12)).foregroundStyle(SettingsColors.text2).lineLimit(2) }
                    Spacer()
                    Button("Clear History…") { HushDialogs.clearHistory(in: .settings) }
                }
                DescribedToggle(title: "Suggest favourites",
                                detail: "When you visit a site at least 6 times a day for 3 days in a row, Ufolio offers to add it to your Favourites.",
                                isOn: $offerBookmarks)
            } header: { SectionTitle("History") } footer: {
                // (It said "stays on this Mac" even with Ufolio Sync sending it to your other Macs.)
                Footnote(UfolioSync.shared.isOn && UfolioSync.shared.syncs(.history)
                         ? "History syncs with your other Macs through your iCloud Drive. It powers Frequently Visited and address-bar suggestions."
                         : "History stays on this Mac. It powers Frequently Visited and address-bar suggestions.")
            }

            Section {
                LabeledContent("File download location") {
                    HStack(spacing: 8) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: Downloads.folder.path))
                            .resizable().frame(width: 16, height: 16)
                        Text(FileManager.default.displayName(atPath: Downloads.folder.path))
                        Button("Change…", action: chooseFolder)
                    }
                }
                LabeledContent("Remove download list items") { FluidPicker(selection: $downloadRetention, options: DownloadRetention.allCases.map { ($0.rawValue, $0.label) }) }
                Toggle("Ask where to save each download", isOn: $askWhereToSave)
                Toggle("Sort downloads into folders by type (Images, Documents, Videos…)", isOn: $sortDownloads)
                DescribedToggle(title: "Open “safe” files after downloading",
                                detail: "“Safe” files are movies, pictures, sounds, PDFs and text documents. Archives and installers never open by themselves.",
                                isOn: $openSafeFiles)
            } header: { SectionTitle("Downloads") }

            Section {
                DescribedToggle(title: "Translate pages automatically",
                                detail: "Pages in another language are translated into \(PageTranslator.name(of: PageTranslator.target)) as they load, including text they add later. Only for languages already downloaded to this Mac; for others, use the translate button in the address bar.",
                                isOn: $translateAutomatically)
            } header: { SectionTitle("Translation") } footer: {
                Text("Translation happens on your Mac: pages are never sent anywhere. The translate button’s menu lets you skip a language or a site.")
                    .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(SafariFormStyle())
        .onAppear {
            isDefaultBrowser = DefaultBrowser.isDefault
            importSources = BrowserImporter.available()
        }
    }

    private func runImport(_ source: BrowserImporter.Source) {
        importing = true
        importStatus = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let message: String
            do {
                let count = try BrowserImporter.importTopSites(from: source)
                let marks = (try? BrowserImporter.importBookmarks(from: source)) ?? 0
                message = "Imported \(counted(count, "page")) and \(counted(marks, "bookmark")) from \(source.name)."
            } catch {
                message = error.localizedDescription
            }
            DispatchQueue.main.async { importing = false; importStatus = message }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = Downloads.folder
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { downloadFolder = url.path }
    }
}

// MARK: - Appearance

struct AppearanceSettings: View {
    @AppStorage(Prefs.appearance) private var appearance = AppearanceMode.system.rawValue
    @AppStorage(Prefs.tabLayout) private var tabLayout = TabLayout.top.rawValue
    @AppStorage(Prefs.accent) private var accent = AccentChoice.system.rawValue
    @AppStorage(Prefs.startGreeting) private var greeting = true
    @AppStorage(Prefs.startBookmarks) private var startBookmarks = true
    @AppStorage(Prefs.startFrequent) private var startFrequent = true
    @AppStorage(Prefs.startRecentlyClosed) private var startClosed = true
    @AppStorage(Prefs.startShowAdult) private var startAdult = false
    @AppStorage(Prefs.startWidgets) private var startWidgets = true
    @AppStorage(Prefs.showBookmarkBar) private var bookmarkBar = true
    @AppStorage(Prefs.siteColorToolbar) private var siteColor = true
    @AppStorage(Prefs.tabPreviews) private var tabPreviews = true
    @AppStorage(Prefs.autoPictureInPicture) private var autoPiP = true
    @AppStorage(Prefs.autoPictureInPictureAway) private var autoPiPAway = true
    @AppStorage(Prefs.showFullAddress) private var fullAddress = false
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @AppStorage(Prefs.defaultZoom) private var zoom = 1.0
    @AppStorage(Prefs.launchSound) private var launchSound = true
    @AppStorage(Prefs.theme) private var alienTheme = "classic"
    @AppStorage(Prefs.frostedWindow) private var frostedWindow = !Prefs.isIntel
    @AppStorage(Prefs.windowTint) private var windowTint = "natural"
    @AppStorage(Prefs.badges) private var badges = true
    @AppStorage(Prefs.funEffects) private var funEffects = true
    @AppStorage(Prefs.showNotices) private var showNotices = true

    private let zoomLevels: [Double] = [0.75, 0.85, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75]

    var body: some View {
        Form {
            Section {
                SettingsHeader(tab: .appearance, subtitle: "Make Ufolio look and feel the way you like.")
            }
            Section {
                HStack(spacing: 18) {
                    ForEach(AppearanceMode.allCases) { mode in
                        ThemeCard(mode: mode, selected: appearance == mode.rawValue) { appearance = mode.rawValue }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                LabeledContent("Accent colour") {
                    HStack(spacing: 9) {
                        ForEach(AccentChoice.allCases) { choice in
                            AccentDot(choice: choice, selected: accent == choice.rawValue) { accent = choice.rawValue }
                        }
                    }
                }
                .disabled(alienTheme == "area51")
                DescribedToggle(title: "Area 51 alien theme",
                                detail: "Radioactive-green accents, green-tinted glass, a green aurora on the start page and a green saucer, in light and dark mode.",
                                isOn: Binding(get: { alienTheme == "area51" }, set: { alienTheme = $0 ? "area51" : "classic" }))
                DescribedToggle(title: "Frosted window",
                                detail: "Your desktop shows softly through the window. Off, the window is a solid colour."
                                    + (Prefs.isIntel ? " On an Intel Mac, turning this on can make scrolling and animations less smooth." : ""),
                                isOn: $frostedWindow)
                DescribedToggle(title: "Alien badges",
                                detail: "Win badges and rise through the ranks for visiting X, GitHub and Reddit day after day. Counted only on this Mac.",
                                isOn: $badges)
                LabeledContent("Window colour") {
                    HStack(spacing: 9) {
                        ForEach(WindowTint.allCases) { tint in
                            Button { windowTint = tint.rawValue } label: {
                                Circle().fill(tint.swatch)
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                                    .padding(3)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(windowTint == tint.rawValue ? 0.7 : 0), lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .help(tint.name)
                            .accessibilityLabel(tint.name)
                            .accessibilityAddTraits(windowTint == tint.rawValue ? .isSelected : [])
                        }
                    }
                }
            } header: { SectionTitle("Theme") }


            Section {
                HStack(spacing: 18) {
                    ForEach(TabLayout.allCases) { option in
                        Button { withAnimation(.spring(response: 0.35, dampingFraction: 0.88)) { tabLayout = option.rawValue } } label: {
                            VStack(spacing: 7) {
                                LayoutPreview(side: option == .side)
                                    .scaleEffect(0.8)
                                    .frame(width: 144, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .strokeBorder(tabLayout == option.rawValue ? Color.accentColor : Color.primary.opacity(0.1),
                                                      lineWidth: tabLayout == option.rawValue ? 2.5 : 1))
                                Text(option.label).font(.system(size: 12, weight: tabLayout == option.rawValue ? .semibold : .regular))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            } header: { SectionTitle("Tabs") } footer: {
                Footnote("Down the side, drag the column’s edge to resize it, or double-click the edge for icons only.")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Wallpaper")
                    WallpaperGrid()
                }
                .padding(.vertical, 4)
                Toggle("Show widgets (clock, calendar and weather)", isOn: $startWidgets)
                Toggle("Show greeting", isOn: $greeting)
                Toggle("Show Recently Closed Tabs", isOn: $startClosed)
                Toggle("Show Favourites", isOn: $startBookmarks)
                Toggle("Show Suggestions", isOn: $startFrequent)
                Toggle("Show adult sites in Recently Closed and Suggestions", isOn: $startAdult)
            } header: { SectionTitle("Start page") }

            Section {
                Toggle("Show bookmarks bar", isOn: $bookmarkBar)
                // Tabs down the side always use Ufolio's own look: shown off, and can't be switched on.
                Toggle("Colour the toolbar to match the website",
                       isOn: Binding(get: { siteColor && tabLayout != TabLayout.side.rawValue }, set: { siteColor = $0 }))
                    .disabled(tabLayout == TabLayout.side.rawValue)
                    .onChange(of: siteColor) { _, _ in for m in BrowserModel.all.allObjects { m.refreshChromeColor() } }
                Toggle("Show a preview when you hover a tab", isOn: $tabPreviews)
                Toggle("Pop playing videos out into Picture in Picture when you switch tabs", isOn: $autoPiP)
                Toggle("…and when you switch to another app or minimise the window", isOn: $autoPiPAway)
                    .disabled(!autoPiP)
                Toggle("Show full website address", isOn: $fullAddress)
            } header: { SectionTitle("Toolbar and tabs") }

            Section {
                HStack {
                    DescribedToggle(title: "Play the arrival sound when Ufolio opens",
                                    detail: "A short, retro sci-fi “ooo-weee-ooo” as the saucer lands.",
                                    isOn: $launchSound)
                    Button("Play") { UserDefaults.standard.set(true, forKey: Prefs.launchSound); LaunchSound.playIfWanted() }
                        .controlSize(.small)
                        .disabled(!launchSound)
                }
                DescribedToggle(title: "Effects",
                                detail: "The little touches: shooting stars, warp speed between Orbits, the Stealth shimmer and the download beam.",
                                isOn: $funEffects)
                DescribedToggle(title: "Show Browser Alerts",
                                detail: "Small alerts in the corner of the page: how many ads Force Field stopped, or a page that opened instantly.",
                                isOn: $showNotices)
                DescribedToggle(title: "Reduce motion",
                                detail: "Turns off Ufolio’s animations, for an instant, snappier feel.",
                                isOn: $reduceMotion)
                LabeledContent("Default page zoom") { FluidPicker(selection: $zoom, options: zoomLevels.map { ($0, "\(Int(($0 * 100).rounded()))%") }) }
                // Open pages still at the old default follow the new one (it used to apply only to
                // new tabs); pages you've zoomed yourself keep their zoom.
                .onChange(of: zoom) { old, new in
                    let previous = old > 0 ? old : 1
                    for model in BrowserModel.all.allObjects {
                        for tab in model.tabs where !tab.isAsleep && abs(tab.webView.pageZoom - previous) < 0.001 {
                            tab.webView.pageZoom = new
                        }
                    }
                }
            } header: { SectionTitle("Motion and zoom") }
        }
        .formStyle(SafariFormStyle())
    }
}

/// A small picture of a browser window in each theme.
private struct ThemeCard: View {
    let mode: AppearanceMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                ZStack {
                    switch mode {
                    case .light: miniWindow(dark: false)
                    case .dark: miniWindow(dark: true)
                    case .system:
                        ZStack {
                            miniWindow(dark: false)
                            miniWindow(dark: true).mask(
                                GeometryReader { geo in
                                    Path { p in
                                        p.move(to: CGPoint(x: geo.size.width, y: 0))
                                        p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                                        p.addLine(to: CGPoint(x: 0, y: geo.size.height))
                                        p.closeSubpath()
                                    }
                                })
                        }
                    }
                }
                .frame(width: 104, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12),
                                      lineWidth: selected ? 2.5 : 1)
                )
                .shadow(color: .black.opacity(0.1), radius: 3, y: 1)
                Text(mode.label)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func miniWindow(dark: Bool) -> some View {
        let bg = dark ? Color(red: 0.11, green: 0.11, blue: 0.15) : Color(red: 0.97, green: 0.97, blue: 0.99)
        let bar = dark ? Color(red: 0.2, green: 0.2, blue: 0.24) : Color(red: 0.88, green: 0.88, blue: 0.91)
        let field = dark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)
        return ZStack(alignment: .top) {
            bg
            VStack(spacing: 0) {
                HStack(spacing: 3) {
                    ForEach([Color.red, Color.yellow, Color.green], id: \.self) {
                        Circle().fill($0.opacity(0.85)).frame(width: 4.5, height: 4.5)
                    }
                    RoundedRectangle(cornerRadius: 2.5).fill(field).frame(height: 7).padding(.leading, 8)
                }
                .padding(.horizontal, 7)
                .frame(height: 15)
                .background(bar)
                Spacer()
                Text("Ufolio")
                    .font(.system(size: 11, weight: .thin))
                    .foregroundStyle(dark ? Color.white.opacity(0.85) : Color.black.opacity(0.7))
                Spacer()
            }
        }
    }
}

private struct AccentDot: View {
    let choice: AccentChoice
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if let color = choice.color {
                    Circle().fill(color)
                } else {
                    Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red],
                                                  center: .center))
                }
                if selected {
                    Circle().fill(.white).frame(width: 6, height: 6)
                }
            }
            .frame(width: 18, height: 18)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.12)))
            .padding(2)
            .overlay(Circle().strokeBorder(selected ? (choice.color ?? .accentColor).opacity(0.5) : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .help(choice.label)
    }
}

// MARK: - Privacy

private struct PrivacySettings: View {
    @AppStorage(Prefs.httpsUpgrade) private var https = true
    @AppStorage(Prefs.globalPrivacyControl) private var gpc = true
    @AppStorage(Prefs.cleanLinks) private var cleanLinks = true
    @AppStorage(Prefs.debounceLinks) private var debounce = true
    @AppStorage(Prefs.deAMP) private var deAMP = true
    @AppStorage(Prefs.lookalikeWarning) private var lookalike = true
    @AppStorage(Prefs.fraudWarning) private var fraud = true
    @AppStorage(Prefs.cameraPolicy) private var camera = PermissionPolicy.ask.rawValue
    @AppStorage(Prefs.blockPopups) private var popups = true
    @AppStorage(Prefs.autoplay) private var autoplay = AutoplayPolicy.stopSound.rawValue
    @AppStorage(Prefs.javaScript) private var javaScript = true
    @AppStorage(Prefs.showBurnerMail) private var burnerMail = true
    @State private var siteCount: Int?

    var body: some View {
        Form {
            Section {
                SettingsHeader(tab: .privacy, subtitle: "Ufolio keeps what you do on one site from following you to the next.")
            }

            Section {
                LabeledContent {
                    Button("Force Field Settings…") { UserDefaults.standard.set(SettingsTab.adBlocker.rawValue, forKey: "settingsTab") }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cookies, scripts and fingerprinting")
                        Text("Set for every site, or one site at a time, in Force Field.")
                            .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    }
                }
                DescribedToggle(title: "Cloak in the toolbar",
                                detail: "A free throwaway address for sign-ups, with its inbox right in Ufolio. Also in the Command Palette (⌘K).",
                                isOn: $burnerMail)
                DescribedToggle(title: "Upgrade connections to HTTPS",
                                detail: "Loads the secure version of a site whenever it exists.",
                                isOn: $https)
                DescribedToggle(title: "Clean tracking from links",
                                detail: "Removes tags like utm_source and fbclid that follow you between sites.",
                                isOn: $cleanLinks)
                DescribedToggle(title: "Skip tracking redirects",
                                detail: "Goes straight to the real page instead of through link trackers like l.facebook.com.",
                                isOn: $debounce)
                DescribedToggle(title: "Open original pages instead of AMP",
                                detail: "Swaps Google’s AMP copies of articles for the publisher’s real page.",
                                isOn: $deAMP)
                DescribedToggle(title: "Warn about look-alike websites",
                                detail: "Stops fake copies of sites you use, like paypa1.com, before they load.",
                                isOn: $lookalike)
                DescribedToggle(title: "Ask websites not to sell or share my data",
                                detail: "Sends the Global Privacy Control signal, which some laws require sites to honour.",
                                isOn: $gpc)
                DescribedToggle(title: "Warn when visiting a fraudulent website",
                                detail: "Uses the same Safe Browsing check as Safari.",
                                isOn: $fraud)
            } header: { SectionTitle("Tracking protection") }

            Section {
                LabeledContent("Camera and microphone") { FluidPicker(selection: $camera, options: PermissionPolicy.allCases.map { ($0.rawValue, $0.label) }) }
                LabeledContent("Auto-play") { FluidPicker(selection: $autoplay, options: AutoplayPolicy.allCases.map { ($0.rawValue, $0.label) }) }
                Toggle("Block pop-up windows", isOn: $popups)
                Toggle("Allow JavaScript", isOn: $javaScript)
            } header: { SectionTitle("Websites") } footer: {
                Text("Changes apply from the next page you open, in every tab. With “Stop media with sound”, a video on a page you open yourself still plays, as in Safari.")
                    .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                RememberedPermissions(kinds: [.camera, .microphone])
            } header: { SectionTitle("Camera and microphone decisions") }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cookies and website data")
                        Text(siteCount.map { $0 == 0 ? "No websites have stored anything" : "Stored by \(counted($0, "website"))" } ?? "Checking…")
                            .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    }
                    Spacer()
                    Button("Clear All…") {
                        DialogHost.settings.present(HushDialog(
                            art: .symbol("externaldrive.fill"), badge: "trash.fill", theme: .danger, motion: .drift,
                            title: "Clear all website data?",
                            message: "You’ll be signed out of websites and they’ll forget your preferences. This can’t be undone.",
                            choices: [.init(title: "Cancel", role: .cancel), .init(title: "Clear All", role: .destructive)],
                            completion: { choice, _ in if choice == 1 { clearData() } }))
                    }
                        .disabled(siteCount == 0)
                }
            } header: { SectionTitle("Website data") }

            CookieCleanerSection()

            LocationSections()

            TorrentToolsSection()
        }
        .formStyle(SafariFormStyle())
        .onAppear(perform: countSites)
    }

    /// Counted across the default profile and every other profile.
    private func countSites() {
        let stores = SpaceStore.shared.allDataStores
        // No stores at all left it saying "Checking…" for good.
        guard !stores.isEmpty else { siteCount = 0; return }
        var sites = Set<String>()
        var remaining = stores.count
        for store in stores {
            store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
                records.forEach { sites.insert($0.displayName) }
                remaining -= 1
                if remaining == 0 { siteCount = sites.count }
            }
        }
    }

    private func clearData() {
        // What's held in memory goes too: a page loading ahead, pages kept for an instant Back,
        // and closed tabs' cached page processes (Back used to show a page still signed in).
        Preloader.discard()
        for model in BrowserModel.all.allObjects { model.tabs.forEach { $0.dropParkedPages(forget: true) }; model.closePreview() }
        Speed.releaseCachedProcesses()
        let stores = SpaceStore.shared.allDataStores
        var remaining = stores.count
        for store in stores {
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                remaining -= 1
                if remaining == 0 { countSites() }
            }
        }
    }
}

/// Settings › Privacy & Security › Torrent tools: one switch, with its options underneath.
private struct TorrentToolsSection: View {
    @AppStorage(Prefs.torrentTools) private var on = false
    @AppStorage(Prefs.torrentApp) private var app = ""
    @AppStorage(Prefs.torrentPreview) private var preview = true
    @AppStorage(Prefs.torrentSiteMode) private var siteMode = true
    @AppStorage(Prefs.torrentFakeWarnings) private var fakeWarnings = true
    @State private var apps: [URL] = []

    private var uniqueApps: [URL] {
        var seen = Set<String>()
        return apps.filter { url in
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else { return false }
            return seen.insert(id).inserted
        }
    }

    var body: some View {
        Section {
            DescribedToggle(title: "Torrent tools",
                            detail: "See what a magnet link or .torrent file contains before your torrent app opens it, and stay safe on torrent sites. Ufolio never downloads or shares torrents itself.",
                            isOn: $on)
            if on {
                // Apps without an ID (they'd share the "Mac default" choice) are left out, and each
                // app is listed once even if macOS knows several copies of it.
                LabeledContent("Torrent app") {
                    FluidPicker(selection: $app, options: [("", "Mac default")]
                        + uniqueApps.compactMap { url in Bundle(url: url)?.bundleIdentifier.map { ($0, TorrentTools.appName(url)) } })
                }
                DescribedToggle(title: "Preview .torrent files",
                                detail: "Lists the files and sizes when one finishes downloading, and warns about programs hidden in videos or names like movie.mp4.exe.",
                                isOn: $preview)
                DescribedToggle(title: "Torrent site mode",
                                detail: "On torrent sites, stops pop-ups, pop-unders and redirects to other sites.",
                                isOn: $siteMode)
                DescribedToggle(title: "Mark fake download buttons",
                                detail: "On torrent sites, outlines the real magnet links in green and marks fake “Download” ads and disguised programs in red.",
                                isOn: $fakeWarnings)
            }
        } header: { SectionTitle("Torrent tools") } footer: {
            if on && uniqueApps.isEmpty {   // apps without an ID aren't listed, so they don't count
                Footnote("No torrent app found on this Mac. Magnet links can still be copied.")
            }
        }
        .onAppear { apps = TorrentTools.installedApps() }
    }
}

// MARK: - Ad blocker

extension BlockingMode {
    var symbol: String {
        switch self {
        case .standard: return "shield.lefthalf.filled"
        case .strict: return "shield.fill"
        case .off: return "shield.slash"
        }
    }
    var colors: [Color] {
        switch self {
        case .standard: return [Color(red: 0.55, green: 0.40, blue: 1.0), Color(red: 0.36, green: 0.26, blue: 0.86)]
        case .strict: return [Color(red: 1.0, green: 0.45, blue: 0.35), Color(red: 0.88, green: 0.24, blue: 0.30)]
        case .off: return [Color(white: 0.62), Color(white: 0.45)]
        }
    }
}

struct BlockingModeCard: View {
    let mode: BlockingMode
    let selected: Bool
    var compact = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    IconTile(symbol: mode.symbol, colors: mode.colors, size: compact ? 22 : 28)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.5))
                }
                Text(mode.label).font(.system(size: compact ? 12 : 13, weight: .semibold))
                if !compact {
                    Text(mode.detail).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(compact ? 9 : 11)
            .frame(maxWidth: .infinity, minHeight: compact ? 0 : 108, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(selected ? SettingsColors.violetSoft : SettingsColors.raised.opacity(hovering ? 1 : 0.7)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(selected ? 0.9 : 0), lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .animation(SettingsMotion.hover, value: hovering)
        .animation(SettingsMotion.page, value: selected)
    }
}

private struct AdBlockerSettings: View {
    @ObservedObject private var blocker = ContentBlocker.shared
    /// Not observed here: only the stats card redraws as the count goes up, not the whole pane.
    private let stats = BlockStats.shared
    @ObservedObject private var zapper = ElementZapper.shared
    @AppStorage(Prefs.adBlockEnabled) private var ads = true
    @AppStorage(Prefs.trackerBlockEnabled) private var trackers = true
    @AppStorage(Prefs.hideCookieBanners) private var cookieBanners = true
    @AppStorage(Prefs.collapseAdSpace) private var collapse = true
    @AppStorage(Prefs.autoRejectCookies) private var autoReject = true
    @AppStorage(Prefs.blockingMode) private var mode = BlockingMode.strict.rawValue
    @AppStorage(Prefs.blockAnnoyances) private var annoyances = true
    @AppStorage(Prefs.blockChatWidgets) private var chatWidgets = false
    @AppStorage(Prefs.autoUpdateLists) private var autoUpdateLists = true
    @ObservedObject private var siteShields = ShieldSettings.shared
    @State private var defaultsRevision = 0
    @State private var showWebSheet = false

    /// A picker binding for a default stored as text (with older on/off answers carried over).
    @AppStorage(Prefs.forgetOnClose) private var forgetOnClose = false

    private func defaultBinding(_ key: String, _ current: String) -> Binding<String> {
        Binding(get: { _ = defaultsRevision; return current },
                set: { UserDefaults.standard.set($0, forKey: key); defaultsRevision += 1 })
    }

    var body: some View {
        Form {
            Section {
                SettingsHeader(tab: .adBlocker, subtitle: "Blocks ads, trackers and annoyances on every site, so pages load faster and follow you less.")
            }
            Section {
                StatsCard(stats: stats) {
                    DialogHost.settings.present(HushDialog(
                        art: .symbol("hush"), badge: "arrow.counterclockwise", theme: .hush, motion: .drift,
                        title: "Reset the counter?",
                        message: "The count of blocked ads and trackers starts again from zero.",
                        choices: [.init(title: "Cancel", role: .cancel), .init(title: "Reset", role: .destructive)],
                        completion: { choice, _ in if choice == 1 { BlockStats.shared.reset() } }))
                }
            }

            HaGeZiSection()

            Section {
                HStack(alignment: .top, spacing: 10) {
                    ForEach(BlockingMode.allCases) { option in
                        BlockingModeCard(mode: option, selected: mode == option.rawValue) {
                            withAnimation(.easeOut(duration: 0.15)) { mode = option.rawValue }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Scripts") {
                    FluidPicker(selection: defaultBinding(Prefs.scriptPolicy, ShieldSettings.defaults.scripts.rawValue), options: ScriptPolicy.allCases.map { ($0.rawValue, $0.label) })
                }
                LabeledContent("Fingerprinting protection") {
                    FluidPicker(selection: defaultBinding(Prefs.fingerprintMode, ShieldSettings.defaults.fingerprinting.rawValue), options: FingerprintLevel.allCases.map { ($0.rawValue, $0.label) })
                }
                LabeledContent("Cookies") {
                    FluidPicker(selection: defaultBinding(Prefs.cookiePolicy, ShieldSettings.defaults.cookies.rawValue), options: CookiePolicy.allCases.map { ($0.rawValue, $0.label) })
                }
                DescribedToggle(title: "Forget me when I close a site",
                                detail: "Clears a site’s cookies and data once you close its last tab, so you’re signed out next time. Sites kept in the Cookie auto-cleaner are left alone.",
                                isOn: $forgetOnClose)
            } header: { SectionTitle("Defaults for every site") } footer: {
                Footnote("Each site can be set differently from the Force Field panel in the toolbar. Blocking scripts or all cookies makes many sites stop working, so they’re best chosen for single sites.")
            }

            Section {
                Toggle("Block ads", isOn: $ads)
                Toggle("Block trackers", isOn: $trackers)
                DescribedToggle(title: "Collapse empty ad spaces",
                                detail: "Closes the gaps and “Advertisement” labels blocked ads leave behind.",
                                isOn: $collapse)
                DescribedToggle(title: "Reject cookie banners automatically",
                                detail: "Clicks “Reject all” on cookie pop-ups for you.",
                                isOn: $autoReject)
                DescribedToggle(title: "Hide cookie banners",
                                detail: "Hides common “accept cookies” pop-ups without accepting anything.",
                                isOn: $cookieBanners)
                DescribedToggle(title: "Block annoyances",
                                detail: "“Sign in with Google” pop-ups, push-notification prompts and newsletter pop-ups.",
                                isOn: $annoyances)
                DescribedToggle(title: "Block chat widgets",
                                detail: "Hides the support-chat bubbles many sites show in the corner.",
                                isOn: $chatWidgets)
            } header: { SectionTitle("Built-in protection") }

            Section {
                if !blocker.lists.contains(where: { !HaGeZi.isHaGeZi($0) }) {
                    Text("Add EasyList, a hosts file or any Adblock Plus–style list to block even more.")
                        .foregroundStyle(.secondary)
                }
                ForEach(blocker.lists.filter { !HaGeZi.isHaGeZi($0) }) { list in   // (HaGeZi lists are chosen above)
                    FilterListRow(list: list)
                }
                HStack {
                    Button("Import from File…", action: importFile)
                    Button("Add from the Web…") { showWebSheet = true }
                    Spacer()
                    if blocker.isWorking { ProgressView().controlSize(.small) }
                }
                .disabled(blocker.isWorking)
                if let status = blocker.status {
                    Label(status, systemImage: blocker.isWorking ? "hourglass"
                          : blocker.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(blocker.statusIsError ? Color.orange : Color.secondary)
                }
                DescribedToggle(title: "Keep lists up to date",
                                detail: "Refreshes lists added from the web once a week, quietly in the background.",
                                isOn: $autoUpdateLists)
            } header: { SectionTitle("Your filter lists") } footer: {
                Text("Works with Adblock Plus and uBlock Origin lists, hosts files and Safari content-blocker JSON. Advanced rules WebKit can’t run are skipped.")
                    .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section {
                let custom = Set(siteShields.sites.keys).union(blocker.shieldsDown).sorted()
                if custom.isEmpty {
                    Text("None yet. Change a site’s settings from the Force Field panel in the toolbar.")
                        .foregroundStyle(.secondary)
                }
                ForEach(custom, id: \.self) { site in
                    let off = blocker.isShieldsDown(site)
                    HStack(spacing: 10) {
                        Favicon(url: URL(string: "https://\(site)"), size: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(site)
                            Text(off ? "Force Field off" : siteShields.summary(for: site))
                                .font(.system(size: 11)).foregroundStyle(off ? Color.orange : .secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Reset") {
                            if off { blocker.setShields(true, for: site) }
                            siteShields.reset(site)
                        }
                        .controlSize(.small)   // (no tooltip: the row vanishes when clicked, see TabStrip)
                    }
                }
            } header: { SectionTitle("Site settings") }

            Section {
                if zapper.hidden.isEmpty {
                    Text("None yet. Right-click a page and choose “Hide Elements on This Page…”, then click anything you don’t want to see.")
                        .foregroundStyle(.secondary)
                }
                ForEach(zapper.hidden.keys.sorted(), id: \.self) { site in
                    HStack(spacing: 10) {
                        Favicon(url: URL(string: "https://\(site)"), size: 16)
                        Text(site)
                        Text("\(zapper.hidden[site]?.count ?? 0) hidden").foregroundStyle(.secondary).font(.system(size: 11.5))
                        Spacer()
                        Button("Show Again") { zapper.showAgain(site) }.controlSize(.small)
                    }
                }
            } header: { SectionTitle("Hidden elements") }
        }
        .formStyle(SafariFormStyle())
        .sheet(isPresented: $showWebSheet) { AddListSheet() }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a filter list (.txt), hosts file or content-blocker .json"
        panel.prompt = "Import"
        if panel.runModal() == .OK, let url = panel.url {
            blocker.importFile(url)
        }
    }
}

private struct StatsCard: View {
    @ObservedObject var stats: BlockStats
    let onReset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                HushLogoTile(size: 50)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stats.total.formatted())
                        .font(.system(size: 34, weight: .bold))
                        .tracking(-1.2)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        
                    Text("ads and trackers blocked since \(stats.since.formatted(date: .abbreviated, time: .omitted))")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset…", action: onReset)
                    .controlSize(.small)
            }
            HStack(spacing: 10) {
                StatPill(label: "Ads", value: stats.ads, color: Color(red: 0.95, green: 0.45, blue: 0.4))
                StatPill(label: "Trackers", value: stats.trackers, color: Color(red: 0.3, green: 0.6, blue: 1))
                StatPill(label: "Your lists", value: stats.fromLists, color: Color(red: 0.55, green: 0.45, blue: 0.95))
            }
        }
        .padding(.vertical, 6)
        .animation(.easeOut(duration: 0.3), value: stats.total)
    }
}

private struct StatPill: View {
    let label: String
    let value: Int
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(label).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(value.formatted())
                .font(.system(size: 20, weight: .bold))
                .tracking(-0.5)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(color.opacity(0.1))
        )
    }
}

private struct FilterListRow: View {
    let list: FilterList
    @ObservedObject private var blocker = ContentBlocker.shared

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: list.sourceURL == nil ? "doc.text" : "globe")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(list.name).lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Menu {
                if list.sourceURL != nil {
                    Button("Update Now") { blocker.update(list) }
                }
                Button("Remove", role: .destructive) { blocker.remove(list) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            Toggle("", isOn: Binding(get: { list.enabled }, set: { blocker.setEnabled(list, $0) }))
                .toggleStyle(FluidSwitchStyle())
                .labelsHidden()
        }
    }

    private var detail: String {
        var parts = [counted(list.ruleCount, "rule")]
        if list.skippedCount > 0 { parts.append("\(list.skippedCount.formatted()) skipped") }
        parts.append("updated \(list.updatedAt.formatted(.relative(presentation: .named)))")
        return parts.joined(separator: " · ")
    }
}

/// Add a list by web address, with a few well-known lists one click away.
private struct AddListSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""

    private let popular: [(name: String, detail: String, url: String)] = [
        ("EasyList", "The most widely used ad-blocking list", "https://easylist.to/easylist/easylist.txt"),
        ("EasyPrivacy", "Blocks tracking and analytics", "https://easylist.to/easylist/easyprivacy.txt"),
        ("Peter Lowe’s list", "Compact list of ad and tracking servers",
         "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext"),
        ("Fanboy’s Annoyances", "Cookie notices, pop-ups and social widgets",
         "https://secure.fanboy.co.nz/fanboy-annoyance.txt"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add a Filter List").font(.system(size: 15, weight: .semibold))
            Text("Paste the address of any Adblock Plus–style list or hosts file.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("https://…", text: $address)
                .textFieldStyle(SettingsFieldStyle())
                .onSubmit(add)

            VStack(alignment: .leading, spacing: 8) {
                Text("Popular lists").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(popular, id: \.url) { item in
                    Button {
                        address = item.url
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.name).font(.system(size: 12.5, weight: .medium))
                                Text(item.detail).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                            }
                            Spacer()
                            if address == item.url {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(address == item.url ? SettingsColors.violetSoft : SettingsColors.raised))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add List", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(URL(string: address)?.scheme?.hasPrefix("http") != true)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func add() {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)),
              url.scheme?.hasPrefix("http") == true else { return }
        let name = popular.first { $0.url == url.absoluteString }?.name
        ContentBlocker.shared.importFromWeb(url, name: name)
        dismiss()
    }
}

// MARK: - Location

/// Location, as part of Privacy & Security (it used to be a Settings section of its own).
private struct LocationSections: View {
    @AppStorage(Prefs.locationPolicy) private var policy = PermissionPolicy.ask.rawValue

    var body: some View {
        Section {
            LabeledContent("When a website asks for your location") { FluidPicker(selection: $policy, options: PermissionPolicy.allCases.map { ($0.rawValue, $0.label) }) }
            RememberedPermissions(kinds: [.location])
        } header: { SectionTitle("Location") } footer: {
            Text("Ufolio itself never uses your Mac’s location: it asks you before a website can.")
                .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Updates

private struct UpdateSettings: View {
    @ObservedObject private var updater = Updater.shared
    @AppStorage(Prefs.autoCheckUpdates) private var autoCheck = true
    @AppStorage(Prefs.autoInstallUpdates) private var autoInstall = true
    // Watched so the channel picker redraws when it changes.
    @AppStorage(Prefs.betaUpdates) private var betaUpdates = false
    @AppStorage(Prefs.experimentalUpdates) private var experimentalUpdates = false
    @AppStorage(Prefs.experimentsUnlocked) private var experimentsUnlocked = false
    @State private var confirmExperimental = false

    /// Stable and Beta as cards; Experimental is switched on in the developer area below.
    private var channels: [Updater.Channel] { [.stable, .beta] }

    /// The developer area's switch: on asks first (with a warning), off goes back to Beta.
    private var experimentalBinding: Binding<Bool> {
        Binding(get: { _ = experimentalUpdates; return Updater.channel == .experimental },
                set: { on in
                    if on {
                        confirmExperimental = true
                    } else {
                        withAnimation(LegacyFluidSwitch.spring) { Updater.channel = .beta }
                        Task { await Updater.shared.check(userInitiated: false) }
                    }
                })
    }
    private var channelBinding: Binding<Updater.Channel> {
        Binding(get: { _ = betaUpdates; _ = experimentalUpdates; return Updater.channel },
                set: { wanted in
                    guard wanted != Updater.channel else { return }
                    Updater.channel = wanted
                    Task { await Updater.shared.check(userInitiated: false) }
                })
    }

    var body: some View {
        ScrollViewReader { proxy in
        Form {
            Section {
                SettingsHeader(tab: .updates, subtitle: "Keep Ufolio up to date with the latest features and fixes.")
            }
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ufolio Browser \(updater.currentVersion)")
                            .font(.system(size: 17, weight: .semibold))
                        statusLine
                    }
                    Spacer()
                    actionButton
                }
                .padding(.vertical, 6)

                if case .downloading(_, let progress) = updater.state {
                    ProgressView(value: progress)
                        .progressViewStyle(.linear)
                }
            }

            Section {
                LabeledContent("Every version and what changed in it") {
                    Button("Release Notes") { NSWorkspace.shared.open(URL(string: "https://ufoliobrowser.com/releases/")!) }
                }
            }

            if let notes = updater.releaseNotes, isShowingRelease {
                Section {
                    ScrollView {
                        Text(notes)
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                    if let page = updater.releasePage {
                        Link("View on GitHub", destination: page)
                            .font(.system(size: 12))
                    }
                } header: { SectionTitle("What’s new") }
            }

            Section {
                Toggle("Check for updates automatically", isOn: $autoCheck)
                DescribedToggle(title: "Download and install updates automatically",
                                detail: "New versions download in the background and a notice offers to restart. If you wait a week, the update installs itself the next time Ufolio restarts.",
                                isOn: $autoInstall)
                    .disabled(!autoCheck)
            } header: { SectionTitle("Automatic updates") }

            Section {
                // A card for each channel (it was a plain two-part switch).
                HStack(spacing: 10) {
                    ForEach(channels) { channel in
                        ChannelCard(channel: channel, chosen: channelBinding.wrappedValue == channel) {
                            withAnimation(LegacyFluidSwitch.spring) { channelBinding.wrappedValue = channel }
                        }
                    }
                }
                .padding(.vertical, 4)
                Text(channelBinding.wrappedValue.detail)
                    .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    .fixedSize(horizontal: false, vertical: true)
            } header: { SectionTitle("Update channel") } footer: {
                Text("Updates come from github.com/\(Updater.repo). Every channel’s downloads are checked against Ufolio’s signature and GitHub’s fingerprint before they’re installed.")
                    .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // The developer area: only once unlocked (five clicks on the Start page's logo).
            if experimentsUnlocked || Updater.experimentsUnlocked {
                Section {
                    DescribedToggle(title: "Experimental builds",
                                    detail: "Try out new ideas before they’re finished. Turn this off to go back to Beta.",
                                    isOn: experimentalBinding)
                } header: { SectionTitle("Developer") }
                .id("developer")
            }
        }
        .formStyle(SafariFormStyle())
        // Opened from the Start page's logo: straight down to the developer area.
        .onAppear {
            guard UserDefaults.standard.bool(forKey: Updater.showDeveloperKey) else { return }
            UserDefaults.standard.removeObject(forKey: Updater.showDeveloperKey)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                withAnimation(.easeInOut(duration: 0.6)) { proxy.scrollTo("developer", anchor: .bottom) }
            }
        }
        }
        .alert("Turn on experimental builds?", isPresented: $confirmExperimental) {
            Button("Turn On") {
                withAnimation(LegacyFluidSwitch.spring) { Updater.channel = .experimental }
                Task { await Updater.shared.check(userInitiated: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Experimental builds are early versions for trying new ideas. They may be unstable, change a lot from one version to the next, and have bugs that could lose your tabs or settings. Ufolio will update to the newest experimental build. You can switch back to Beta at any time.")
        }
    }

    private var isShowingRelease: Bool {
        switch updater.state {
        case .available, .downloading, .ready: return true
        default: return false
        }
    }

    @ViewBuilder private var statusLine: some View {
        switch updater.state {
        case .idle:
            Text(lastCheckedText).foregroundStyle(.secondary)
        case .checking:
            Text("Checking for updates…").foregroundStyle(.secondary)
        case .upToDate:
            Label("You’re up to date", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
        case .available(let version):
            Label("Version \(version) is available", systemImage: "sparkles")
                .foregroundStyle(Color.accentColor)
        case .downloading(let version, let progress):
            Text("Downloading \(version)… \(Int(progress * 100))%").foregroundStyle(.secondary)
        case .ready(let version):
            Label("Version \(version) is ready to install", systemImage: "arrow.down.circle.fill")
                .foregroundStyle(Color.accentColor)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var actionButton: some View {
        switch updater.state {
        case .checking, .downloading:
            ProgressView().controlSize(.small)
        case .available:
            Button("Download and Install") { Task { await updater.download() } }
                .controlSize(.regular)   // the same size as every other button in Settings
        case .ready:
            Button("Restart to Update") { updater.restartToUpdate() }
                .controlSize(.regular)   // the same size as every other button in Settings
                .keyboardShortcut(.defaultAction)
        default:
            Button("Check for Updates") { Task { await updater.check(userInitiated: true) } }
                .controlSize(.regular)   // the same size as every other button in Settings
        }
    }

    private var lastCheckedText: String {
        guard let date = updater.lastChecked else { return "Not checked yet" }
        return "Last checked \(date.formatted(.relative(presentation: .named)))"
    }
}

// MARK: - Passwords & AutoFill

private struct PasswordSettings: View {
    @AppStorage(Prefs.autofillContact) private var contact = true
    @AppStorage(Prefs.autofillPasswords) private var passwords = true
    @AppStorage(Prefs.autofillCards) private var cards = true
    @AppStorage(Prefs.passwordFillLock) private var fillLock = UserAuth.FillLock.never.rawValue
    @State private var unlocked = false
    @State private var logins: [SavedLogin] = []
    @State private var cardList: [CardVault.Summary] = []
    @State private var revealed: [String: String] = [:]
    @State private var search = ""
    @State private var neverSave = PasswordVault.neverSave
    @State private var showAddCard = false
    /// Loaded once when the pane appears. (As a starting value it was worked out again, with a
    /// Contacts lookup, every time Settings redrew this pane.)
    @State private var myName: String?
    @State private var copiedID: String?

    private var filtered: [SavedLogin] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()   // a stray space found nothing
        return q.isEmpty ? logins : logins.filter { $0.host.lowercased().contains(q) || $0.account.lowercased().contains(q) }
    }

    @State private var importMessage: String?

    var body: some View {
        Form {
            Section {
                SettingsHeader(tab: .passwords,
                               subtitle: "Kept encrypted in Ufolio’s own vault. Save a password once and it fills in from then on.")
            }

            Section {
                AutofillToggleRow(title: "Using information from my contact card",
                                  detail: myName.map { "Fills in forms as \($0)." } ?? "Fills in names, emails, phone numbers and addresses.",
                                  isOn: $contact, button: "Edit…") {
                    if MyCard.status == .notDetermined {
                        MyCard.requestAccess { _ in myName = MyCard.displayName }
                    } else {
                        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Contacts.app"))
                    }
                }
                AutofillToggleRow(title: "Usernames and passwords",
                                  detail: "Offers to save passwords when you sign in, and fills them in next time.",
                                  isOn: $passwords, button: unlocked ? nil : "Edit…") { unlock() }
                AutofillToggleRow(title: "Credit cards",
                                  detail: "Fills in card details on checkout pages. Security codes are never stored.",
                                  isOn: $cards, button: "Add Card…") { showAddCard = true }
            } header: { SectionTitle("AutoFill web forms") } footer: {
                Footnote("AutoFill only works on secure (https) pages, and only fills a password on the exact site it was saved for.")
            }

            Section {
                LabeledContent("Ask for Touch ID or your Mac password before filling") {
                    FluidPicker(selection: $fillLock, options: UserAuth.FillLock.allCases.map { ($0.rawValue, $0.label) })
                }
            } header: { SectionTitle("Security") } footer: {
                Footnote("Seeing or copying a password here always asks. Your vault is encrypted on your Mac, and FileVault protects it while your Mac is locked or off.")
            }

            Section {
                if !unlocked {
                    HStack {
                        Image(systemName: "lock.fill").foregroundStyle(.secondary)
                        Text("Your passwords are locked.")
                        Spacer()
                        Button("Unlock…", action: unlock)
                            .keyboardShortcut(.defaultAction)
                    }
                } else if logins.isEmpty {
                    Text("No saved passwords yet. Ufolio offers to save one when you sign in to a website.")
                        .foregroundStyle(.secondary)
                } else {
                    TextField("Search", text: $search, prompt: Text("Search passwords"))
                        .textFieldStyle(SettingsFieldStyle())
                    if filtered.isEmpty {
                        // A search that matched nothing left a blank list, as if every password had gone.
                        Text("No passwords match “\(search.trimmingCharacters(in: .whitespaces))”.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(filtered) { login in
                        HStack(spacing: 10) {
                            Favicon(url: URL(string: "https://\(login.host)"), size: 20)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(login.host).font(.system(size: 12.5, weight: .medium))
                                Text(login.account.isEmpty ? "(no username)" : login.account)
                                    .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                            }
                            Spacer()
                            Text(revealed[login.id] ?? "••••••••")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .lineLimit(1)
                            Button {
                                if revealed[login.id] != nil { revealed[login.id] = nil }
                                else {
                                    // Read in the background: an older password still in the keychain makes
                                    // macOS ask once, and Ufolio used to freeze behind that question.
                                    DispatchQueue.global(qos: .userInitiated).async {
                                        let password = PasswordVault.password(for: login) ?? ""
                                        DispatchQueue.main.async { revealed[login.id] = password }
                                    }
                                }
                            } label: { Image(systemName: revealed[login.id] == nil ? "eye" : "eye.slash") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(revealed[login.id] == nil ? "Show password" : "Hide password")
                            Button { copy(login) } label: {
                                Image(systemName: copiedID == login.id ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(.borderless).accessibilityLabel("Copy password (cleared from the clipboard after 90 seconds)")
                            Button {
                                // Asks first: one stray click used to delete a saved password for good.
                                DialogHost.settings.present(HushDialog(
                                    art: .symbol("key.fill"), theme: .danger, motion: .drift,
                                    title: "Delete the password for \(login.host)?",
                                    message: "\(login.account.isEmpty ? "This password" : "The password for \(login.account)") will be deleted from Ufolio. This can’t be undone.",
                                    choices: [.init(title: "Cancel", role: .cancel), .init(title: "Delete", role: .destructive)],
                                    completion: { choice, _ in
                                        guard choice == 1 else { return }
                                        PasswordVault.delete(login)
                                        logins.removeAll { $0.id == login.id }
                                    }))
                            } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless).accessibilityLabel("Delete")
                        }
                    }
                }
            } header: {
                HStack {
                    Text("Passwords")
                    Spacer()
                    if unlocked {
                        Button("Lock") { lock() }.buttonStyle(.link).font(.system(size: 11))
                    }
                }
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Bring your passwords from another browser")
                        if let importMessage {
                            Text(importMessage).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                        }
                    }
                    Spacer()
                    // Pick the browser: Ufolio shows how to export from it, then opens the file.
                    Menu {
                        ForEach(PasswordSource.all) { source in
                            Button(source.name) {
                                source.guide { PasswordImporter.run { importMessage = $0; if unlocked { logins = PasswordVault.logins() } } }
                            }
                        }
                        Divider()
                        Button("Choose a File…") { PasswordImporter.run { importMessage = $0; if unlocked { logins = PasswordVault.logins() } } }
                    } label: {
                        HStack {
                            Text("Transfer from…").font(.system(size: 12.5, weight: .medium))
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .frame(width: SettingsButtonStyle.size.width, height: SettingsButtonStyle.size.height)
                        .background(Capsule().fill(SettingsColors.raised))
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                }
            } header: { SectionTitle("Transfer passwords") } footer: {
                Footnote("Choose the browser or password manager you’re coming from: Ufolio shows how to export your passwords from it, then brings them in. Delete the exported file afterwards: it isn’t protected.")
            }

            Section {
                if cardList.isEmpty {
                    Text("No cards saved.").foregroundStyle(.secondary)
                }
                ForEach(cardList) { card in
                    HStack(spacing: 10) {
                        Image(systemName: "creditcard.fill").foregroundStyle(Color.accentColor)
                        Text(card.label)
                        Spacer()
                        Button {
                            DialogHost.settings.present(HushDialog(
                                art: .symbol("creditcard.fill"), theme: .danger, motion: .drift,
                                title: "Delete “\(card.label)”?",
                                message: "This card will be deleted from Ufolio. This can’t be undone.",
                                choices: [.init(title: "Cancel", role: .cancel), .init(title: "Delete", role: .destructive)],
                                completion: { choice, _ in
                                    guard choice == 1 else { return }
                                    CardVault.delete(card.id)
                                    cardList = CardVault.list()
                                }))
                        } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless).accessibilityLabel("Delete")
                    }
                }
            } header: { SectionTitle("Credit cards") }

            if !neverSave.isEmpty {
                Section {
                    ForEach(neverSave, id: \.self) { host in
                        HStack {
                            Favicon(url: URL(string: "https://\(host)"), size: 16)
                            Text(host)
                            Spacer()
                            Button("Remove") {
                                PasswordVault.neverSave = PasswordVault.neverSave.filter { $0 != host }
                                neverSave = PasswordVault.neverSave
                            }
                            .controlSize(.small)
                        }
                    }
                } header: { SectionTitle("Never save passwords for") }
            }
        }
        .formStyle(SafariFormStyle())
        .onAppear {
            // Read in the background, so opening this pane never stalls.
            DispatchQueue.global(qos: .userInitiated).async {
                let cards = CardVault.list()
                DispatchQueue.main.async { cardList = cards }
            }
            // Asked in the background as well: checking the Contacts permission takes macOS about
            // 0.2 s, and this pane used to freeze for that long every time it opened.
            DispatchQueue.global(qos: .userInitiated).async {
                guard MyCard.status == .authorized else { return }
                let name = MyCard.displayName
                DispatchQueue.main.async { myName = name }
            }
        }
        .onDisappear { lock() }
        // Lock again as soon as you switch to another app.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in lock() }
        .sheet(isPresented: $showAddCard) {
            AddCardSheet { cardList = CardVault.list() }
        }
    }

    private func unlock() {
        UserAuth.confirm("show your saved passwords") { ok in
            guard ok else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                let all = PasswordVault.logins()
                DispatchQueue.main.async { logins = all; unlocked = true }
            }
        }
    }

    private func lock() {
        unlocked = false
        revealed = [:]
        logins = []
    }

    /// Copies a password and clears it from the clipboard 90 s later (if it's still there).
    private func copy(_ login: SavedLogin) {
        DispatchQueue.global(qos: .userInitiated).async {
            guard let password = PasswordVault.password(for: login) else { return }
            DispatchQueue.main.async { putOnClipboard(password, for: login) }
        }
    }

    private func putOnClipboard(_ password: String, for login: SavedLogin) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(password, forType: .string)
        // Tells clipboard-history apps not to keep it (the convention 1Password and others use).
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let change = board.changeCount
        copiedID = login.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if copiedID == login.id { copiedID = nil } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
            if board.changeCount == change { board.clearContents() }
        }
    }
}

private struct AutofillToggleRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool
    let button: String?
    let action: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Toggle("", isOn: $isOn).toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let button {
                Button(button, action: action).disabled(!isOn)
            }
        }
    }
}

private struct AddCardSheet: View {
    let onSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var number = ""
    @State private var name = ""
    @State private var month = Calendar.current.component(.month, from: Date())
    @State private var year = Calendar.current.component(.year, from: Date()) + 2
    @State private var error: String?

    private var thisYear: Int { Calendar.current.component(.year, from: Date()) }

    private var digits: String { number.filter { $0.isASCII && $0.isNumber } }

    /// The card's network, from its first digits (for the preview only).
    private var brand: String {
        let d = digits
        if d.hasPrefix("4") { return "VISA" }
        if let two = Int(d.prefix(2)), (51...55).contains(two) || (22...27).contains(two) { return "Mastercard" }
        if d.hasPrefix("34") || d.hasPrefix("37") { return "AMEX" }
        return ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Add a Card")
                .font(.system(size: 22, weight: .bold))
                .tracking(-0.6)
            Text("Saved encrypted in Ufolio’s own vault. The security code is never stored.")
                .font(.system(size: 12.5))
                .foregroundStyle(SettingsColors.text2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)

            preview
                .padding(.top, 18)

            VStack(alignment: .leading, spacing: 14) {
                field("Card number") {
                    TextField("", text: $number, prompt: Text("1234 5678 9012 3456"))
                        .textFieldStyle(SettingsFieldStyle())
                        .monospacedDigit()
                        .onChange(of: number) { _, typed in
                            // Grouped in fours as you type, and no longer than a card number can be.
                            let d = String(typed.filter { $0.isASCII && $0.isNumber }.prefix(19))
                            let grouped = stride(from: 0, to: d.count, by: 4).map { i -> String in
                                let start = d.index(d.startIndex, offsetBy: i)
                                return String(d[start..<d.index(start, offsetBy: min(4, d.count - i))])
                            }.joined(separator: " ")
                            if grouped != typed { number = grouped }
                            error = nil
                        }
                }
                field("Name on card") {
                    TextField("", text: $name, prompt: Text("As it appears on the card"))
                        .textFieldStyle(SettingsFieldStyle())
                }
                field("Expires") {
                    HStack(spacing: 10) {
                        FluidPicker(selection: $month, options: (1...12).map { ($0, String(format: "%02d", $0)) })
                        FluidPicker(selection: $year, options: (thisYear...(thisYear + 15)).map { ($0, String($0)) })
                    }
                }
            }
            .padding(.top, 20)

            if let error {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.red)
                    .padding(.top, 12)
                    .transition(.opacity.combined(with: .offset(y: -4)))
            }

            HStack(spacing: 10) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(SettingsButtonStyle())
                Button("Add Card", action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(SettingsButtonStyle(prominent: true))
                    .disabled(digits.count < 12)
            }
            .padding(.top, 24)
        }
        .padding(28)
        .frame(width: 420)
        .background(GreenGlass().ignoresSafeArea())
        .animation(SettingsMotion.hover, value: error)
    }

    /// A label above its box.
    private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(SettingsColors.text2)
                .padding(.leading, 4)
            content()
        }
    }

    /// The card as you fill it in, in Ufolio violet.
    private var preview: some View {
        let shown = digits.isEmpty ? "•••• •••• •••• ••••" : number
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "wave.3.right")
                    .font(.system(size: 13, weight: .semibold))
                    .opacity(0.8)
                Spacer()
                Text(brand)
                    .font(.system(size: 13, weight: .heavy))
                    .italic(brand == "VISA")
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            Text(shown)
                .font(.system(size: 19, weight: .semibold, design: .monospaced))
                .tracking(0.5)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            HStack(alignment: .lastTextBaseline) {
                Text(name.trimmingCharacters(in: .whitespaces).isEmpty ? "YOUR NAME" : name.uppercased())
                    .font(.system(size: 11.5, weight: .semibold))
                    .tracking(0.6)
                    .lineLimit(1)
                    .opacity(name.isEmpty ? 0.6 : 1)
                Spacer()
                Text(String(format: "%02d/%02d", month, year % 100))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
            }
            .padding(.top, 10)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(height: 150)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [Color(red: 0.49, green: 0.33, blue: 0.93), Color(red: 0.30, green: 0.16, blue: 0.70)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .shadow(color: Color(red: 0.42, green: 0.25, blue: 0.82).opacity(0.35), radius: 14, y: 8)
        }
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 0.75))
        .animation(.easeOut(duration: 0.15), value: digits)
    }

    private func save() {
        // Plain 0–9 only: full-width digits (some keyboards, pasted text) passed the check but
        // were filled into checkout forms as characters sites reject.
        guard (12...19).contains(digits.count), Self.luhn(digits) else {
            error = "That card number doesn’t look right."
            return
        }
        let card = SavedCard(name: name.trimmingCharacters(in: .whitespaces), number: digits, expMonth: month, expYear: year)
        guard CardVault.save(card) else {
            error = "The card couldn’t be saved."
            return
        }
        onSave()
        dismiss()
    }

    /// The standard check-digit test every real card number passes.
    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }
}

// MARK: - Extensions

private struct ExtensionSettings: View {
    @ObservedObject private var store = ExtensionStore.shared
    @State private var link = ""
    @State private var safariExtensions: [SafariExtensionInfo] = []
    /// Still looking: "No Safari extensions found" used to show first, before the search had finished.
    @State private var searchingSafari = true

    var body: some View {
        Form {
            Section {
                SettingsHeader(tab: .extensions,
                               subtitle: "Add Chrome extensions from the Chrome Web Store. Most work in Ufolio; a few that rely on Chrome-only features may not.")
            }

            if !ExtensionStore.isSupported {
                Section {
                    Label("Extensions need macOS 15.4 or later. Update macOS in System Settings › General › Software Update to use them.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Section {
                    HStack {
                        TextField("", text: $link, prompt: Text("Paste a Chrome Web Store link"))
                            .textFieldStyle(SettingsFieldStyle())
                            .onSubmit(add)
                        Button("Add", action: add)
                            .keyboardShortcut(.defaultAction)
                            .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.isWorking)
                    }
                    HStack {
                        // Full size, both: the longer one was squeezed into smaller text.
                        Button("Open the Chrome Web Store") {
                            BrowserModel.frontmost?.newTab(url: URL(string: "https://chromewebstore.google.com/")!)
                        }
                        .fixedSize()
                        Button("Load Unpacked…", action: loadFolder)
                            .fixedSize()
                        Spacer()
                        if store.isWorking { ProgressView().controlSize(.small) }
                    }
                    if let status = store.status {
                        Label(status, systemImage: store.statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(store.statusIsError ? Color.orange : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: { SectionTitle("Add an extension") } footer: {
                    Footnote("Find an extension in the Chrome Web Store, copy the address of its page and paste it here. Ufolio shows what it can access before adding it.")
                }

                Section {
                    if searchingSafari {
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking for Safari extensions…").foregroundStyle(.secondary) }
                    } else if safariExtensions.isEmpty {
                        Text("No Safari extensions found. They come inside apps, usually from the Mac App Store — install one and it appears here.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(safariExtensions) { info in
                        SafariExtensionRow(info: info)
                    }
                } header: { SectionTitle("Safari extensions on this Mac") } footer: {
                    Footnote("Safari web extensions run in Ufolio straight from their app. Content blockers can share their rules with Force Field when the app includes them as a file.")
                }

                Section {
                    if store.installed.isEmpty {
                        Text("No extensions yet.").foregroundStyle(.secondary)
                    }
                    ForEach(store.installed) { ext in
                        ExtensionRow(ext: ext)
                    }
                } header: { SectionTitle("Installed") } footer: {
                    if store.installed.filter(\.enabled).count > 3 {
                        Footnote("The first three extensions that are turned on have a button next to Force Field. Choose Show in Toolbar from an extension’s ⋯ menu to give it one.")
                    }
                }
            }
        }
        .formStyle(SafariFormStyle())
        .onAppear(perform: refreshSafari)
    }

    private func refreshSafari() {
        DispatchQueue.global(qos: .userInitiated).async {
            let found = SafariExtensionFinder.find()
            DispatchQueue.main.async { safariExtensions = found; searchingSafari = false }
        }
    }

    private func add() {
        // Return in the field still ran while an install was under way, or with nothing pasted
        // (the Add button was disabled, the field wasn't); a pasted link's stray spaces broke it.
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !store.isWorking else { return }
        Task { @MainActor in
            await store.install(fromWebStore: text)
            if !store.statusIsError { link = "" }
        }
    }

    private func loadFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Load Extension"
        panel.message = "Choose an unpacked extension folder (the one containing manifest.json)."
        if panel.runModal() == .OK, let url = panel.url {
            Task { @MainActor in await store.install(fromFolder: url) }
        }
    }
}

private struct ExtensionRow: View {
    let ext: InstalledExtension
    @ObservedObject private var store = ExtensionStore.shared
    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let icon { Image(nsImage: icon).resizable() } else { Image(systemName: "puzzlepiece.extension.fill").foregroundStyle(.secondary) }
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(ext.name).font(.system(size: 13, weight: .medium))
                Text(ext.version.isEmpty ? "Extension" : "Version \(ext.version)").font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
            }
            Spacer()
            Menu {
                if ext.enabled {
                    if #available(macOS 15.4, *) {
                        Button("Use on Current Page") { ExtensionManager.shared.performAction(ext.id) }
                    }
                    if !store.inToolbar(ext) {
                        Button("Show in Toolbar") { store.showInToolbar(ext) }
                    }
                    Divider()
                }
                if let source = ext.source, let url = URL(string: source), url.scheme == "https",
                   url.host == "chromewebstore.google.com" || url.host == "chrome.google.com" {
                    Button("Open in Chrome Web Store") { BrowserModel.frontmost?.newTab(url: url) }
                }
                Divider()
                Button("Remove", role: .destructive) { store.remove(ext) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            Toggle("", isOn: Binding(get: { ext.enabled }, set: { store.setEnabled(ext, $0) }))
                .toggleStyle(FluidSwitchStyle()).labelsHidden()
        }
        .task {
            if #available(macOS 15.4, *) {
                var loaded: WKWebExtension?
                if let appex = ext.safariBundleURL, let bundle = Bundle(url: appex) {
                    loaded = try? await WKWebExtension(appExtensionBundle: bundle)
                } else {
                    loaded = try? await WKWebExtension(resourceBaseURL: store.directory(for: ext))
                }
                icon = loaded?.icon(for: CGSize(width: 28, height: 28))
            }
        }
    }
}

/// A Safari extension found in an installed app, with Add (web extensions) or
/// Import Rules (content blockers that include their rules).
private struct SafariExtensionRow: View {
    let info: SafariExtensionInfo
    @ObservedObject private var store = ExtensionStore.shared
    @ObservedObject private var blocker = ContentBlocker.shared
    /// Looked up once (the row redraws whenever filter-list status changes).
    @State private var appIcon: NSImage?

    private var added: Bool {
        switch info.kind {
        case .webExtension: return store.installed.contains { $0.id == "safari-" + info.bundleID }
        case .contentBlocker: return blocker.lists.contains { $0.name == info.name }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: appIcon ?? NSImage())
                .resizable().frame(width: 28, height: 28)
                .task(id: info.appURL) { appIcon = NSWorkspace.shared.icon(forFile: info.appURL.path) }
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name).font(.system(size: 13, weight: .medium))
                Text(info.kind == .webExtension ? "Safari extension · \(info.appName)" : "Content blocker · \(info.appName)")
                    .font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
            }
            Spacer()
            if added {
                Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(Color.green).font(.system(size: 12))
            } else {
                switch info.kind {
                case .webExtension:
                    Button("Add") { Task { @MainActor in await store.install(safari: info) } }
                        .disabled(store.isWorking)
                case .contentBlocker:
                    if let rules = info.blockerList {
                        Button("Import Rules") { blocker.importFile(rules, name: info.name) }
                            .disabled(blocker.isWorking)
                    } else {
                        Text("Rules not shareable").font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                            .help("This content blocker keeps its rules inside its own app, so Ufolio can’t read them.")
                    }
                }
            }
        }
    }
}


/// A preview of the address bar at the top of Settings › General › Search, as you'll see it.
private struct SearchPreview: View {
    let engineName: String

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.accentColor.opacity(0.35), Color.purple.opacity(0.25), Color.primary.opacity(0.05)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                Text("Search \(engineName) or enter a website").font(.system(size: 14)).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: 380)
            .frame(height: 40)
            .ufolioGlass(in: Capsule(), edge: 0)
            .beforeLiquidGlass { $0.shadow(color: .black.opacity(0.12), radius: 8, y: 3) }
        }
        .frame(height: 120)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}


/// An update channel, as a card: its symbol, name and what it means, the chosen one outlined.
private struct ChannelCard: View {
    let channel: Updater.Channel
    let chosen: Bool
    let choose: () -> Void
    @State private var hovering = false

    private var symbol: String {
        switch channel {
        case .stable: return "checkmark.seal.fill"
        case .beta: return "flask.fill"
        case .experimental: return "sparkles"
        }
    }
    private var tint: Color {
        switch channel {
        case .stable: return .green
        case .beta: return .orange
        case .experimental: return .purple
        }
    }
    private var line: String {
        switch channel {
        case .stable: return "Finished releases"
        case .beta: return "New features first"
        case .experimental: return "Ideas in progress"
        }
    }

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint))
                    Spacer()
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16))
                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary.opacity(0.5))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(channel.title).font(.system(size: 13, weight: .semibold))
                    Text(line).font(.system(size: 12)).foregroundStyle(SettingsColors.text2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(chosen ? SettingsColors.violetSoft : SettingsColors.raised.opacity(hovering ? 1 : 0.7)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(chosen ? 0.9 : 0), lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .animation(SettingsMotion.page, value: chosen)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .accessibilityLabel("\(channel.title) channel")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}


/// Where passwords can be brought in from, and how to export them there.
private struct PasswordSource: Identifiable {
    let name: String
    let steps: String
    var id: String { name }

    static let all: [PasswordSource] = [
        PasswordSource(name: "Safari or the Passwords app", steps: "In the Passwords app (or Safari on older macOS), choose File › Export All Passwords…, save the file, then choose it in the next step."),
        PasswordSource(name: "Chrome", steps: "In Chrome, open chrome://password-manager/settings, click Export passwords › Download file, then choose that file in the next step."),
        PasswordSource(name: "Edge", steps: "In Edge, open edge://wallet/passwords, click ⋯ › Export passwords, then choose that file in the next step."),
        PasswordSource(name: "Brave", steps: "In Brave, open brave://password-manager/settings, click Export passwords, then choose that file in the next step."),
        PasswordSource(name: "Arc", steps: "In Arc, open arc://password-manager/settings, click Export passwords, then choose that file in the next step."),
        PasswordSource(name: "Firefox", steps: "In Firefox, open about:logins, click ⋯ › Export Passwords…, then choose that file in the next step."),
        PasswordSource(name: "1Password or Bitwarden", steps: "Export your vault as a CSV file (1Password: File › Export; Bitwarden: Tools › Export vault › .csv), then choose that file in the next step."),
    ]

    /// Shows how to export from here, then (on Continue) asks for the file.
    func guide(then choose: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Transfer passwords from \(name)"
        alert.informativeText = steps + "\n\nYour passwords stay on this Mac. Delete the exported file afterwards: it isn’t protected."
        alert.addButton(withTitle: "Choose Exported File…")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { choose() }
    }
}

/// Settings › General: Ufolio Sync, set up or managed in its own window.
private struct SyncSettingsRow: View {
    @ObservedObject private var sync = UfolioSync.shared
    var body: some View {
        HStack(spacing: 10) {
            IconTile(symbol: "arrow.triangle.2.circlepath.icloud", colors: [Color(red: 0.35, green: 0.85, blue: 0.75), Color(red: 0.3, green: 0.45, blue: 0.95)], size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text("Bookmarks, history, tabs and more on all your Macs")
                if sync.isOn { SyncStatusLine(sync: sync).font(.caption).labelStyle(.titleOnly) }
                else { Text("Through your own iCloud Drive. No account needed.").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Button(sync.isOn ? "Manage…" : "Set Up…") { SyncWindow.show() }
        }
    }
}

/// A soft glint on the frosted glass that follows the pointer round the Settings window, as light
/// catches real glass. One Core Animation layer moved by the pointer: nothing else redraws, and it
/// never gets in the way of a click.
struct GlassReflection: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { GlintView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class GlintView: NSView {
        private let glint = CAGradientLayer()
        private let size: CGFloat = 560

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            glint.type = .radial
            glint.startPoint = CGPoint(x: 0.5, y: 0.5)
            glint.endPoint = CGPoint(x: 1, y: 1)
            glint.locations = [0, 0.35, 1]
            glint.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            glint.opacity = 0
            layer?.addSublayer(glint)
            colour()
        }
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }   // clicks go straight through

        override func viewDidChangeEffectiveAppearance() { colour() }

        private func colour() {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let peak: CGFloat = dark ? 0.075 : 0.32
            glint.colors = [NSColor(white: 1, alpha: peak).cgColor,
                            NSColor(white: 1, alpha: peak * 0.4).cgColor,
                            NSColor(white: 1, alpha: 0).cgColor]
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseMoved(with event: NSEvent) {
            // Not with Reduce Motion on (Ufolio's or the Mac's): it's movement on screen.
            if Prefs.bool(Prefs.reduceMotion) || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                if glint.opacity != 0 { fade(to: 0) }
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            CATransaction.begin()
            // Trails the pointer a touch, so it glides rather than sticks.
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            if glint.opacity == 0 { CATransaction.setDisableActions(true) }
            glint.position = point
            CATransaction.commit()
            if glint.opacity == 0 { fade(to: 1) }
        }
        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { fade(to: 0) }

        private func fade(to value: Float) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.4)
            glint.opacity = value
            CATransaction.commit()
        }
    }
}
