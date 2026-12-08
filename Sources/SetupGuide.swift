import SwiftUI

/// The setup guide shown the first time Hush opens (and again from Settings › General):
/// one question per screen, each answer saved as you go, so Back always shows what you picked.
struct SetupGuide: View {
    /// The whole guide, or just Ufolio Sync (for those who set Ufolio up before it had sync).
    enum Mode { case full, sync }
    var mode: Mode = .full
    let onDone: () -> Void
    static let showAgain = Notification.Name("HushShowSetupGuide")
    /// Shows the Ufolio Sync guide in the front window.
    static let showSync = Notification.Name("UfolioShowSyncGuide")

    enum Step: Int, CaseIterable {
        case welcome, bringStuff, search, guardMode, tabs, look, defaultBrowser, sync, syncKinds, done, syncIntro
    }

    private var steps: [Step] {
        mode == .full ? [.welcome, .bringStuff, .search, .guardMode, .tabs, .look, .defaultBrowser, .sync, .syncKinds, .done]
                      : [.syncIntro, .sync, .syncKinds, .done]
    }
    private var index: Int { steps.firstIndex(of: step) ?? 0 }
    private var isEnd: Bool { step == .welcome || step == .syncIntro || step == .done }

    @State private var step: Step = .welcome
    @State private var started = false
    @State private var forward = true
    @State private var appeared = false
    @State private var buttonHover = false

    // Answers (each starts from the current setting).
    /// Found when the guide appears. (As starting values these were worked out again, scanning
    /// for other browsers, every time the window redrew behind the guide.)
    @State private var sources: [BrowserImporter.Source] = []
    /// Each browser's app icon, looked up once with the scan (asking macOS for them on every
    /// redraw, each hover and click on that step, made it stutter).
    @State private var icons: [String: NSImage] = [:]
    @State private var importChoice: String? = nil          // nil = start fresh
    @State private var importing = false
    @State private var importResult: String?
    /// The browser already brought over: Back then Next again used to import it a second time
    /// (bookmarks are never doubled, but every visit was counted twice).
    @State private var imported: String?
    @AppStorage(Prefs.searchEngine) private var engine = SearchEngine.google.rawValue
    @AppStorage(Prefs.blockingMode) private var blocking = BlockingMode.strict.rawValue
    @AppStorage(Prefs.tabLayout) private var tabLayout = TabLayout.top.rawValue
    @AppStorage(Prefs.appearance) private var appearance = AppearanceMode.system.rawValue
    @AppStorage(Prefs.accent) private var accent = AccentChoice.system.rawValue
    /// Set when the guide appears (as a starting value, macOS was asked again every time the
    /// window behind the guide redrew).
    @State private var makeDefault = true
    @State private var isDefault = false
    // Ufolio Sync.
    @State private var wantSync = true
    @State private var hasICloud = UfolioSync.iCloudDrive != nil
    @State private var macName = UfolioSync.shared.deviceName
    @State private var syncStarted = false
    @ObservedObject private var sync = UfolioSync.shared

    var body: some View {
        // Shrinks to fit a small window (the card is 860 by 540, and its edges used to be cut off).
        GeometryReader { geo in
            content
                .scaleEffect(min(1, (geo.size.width - 24) / 860, (geo.size.height - 24) / 540))
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(SetupBackdrop(hue: step.hue).ignoresSafeArea())
        // Ufolio green throughout (follows the Mac's light or dark appearance, like the rest of Ufolio).
        .tint(SetupBackdrop.green)
        .accentColor(SetupBackdrop.green)
    }

    private var content: some View {
        ZStack {
            HStack(spacing: 0) {
                leftPanel
                    .frame(width: 330)
                // A hairline between question and choices, fading out at both ends.
                LinearGradient(colors: [.clear, Color.primary.opacity(0.1), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(width: 1)
                    .padding(.vertical, 30)
                rightPanel
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: 860, height: 540)
            // One sheet of Liquid Glass over the colour wash (frosted, with a still shadow, before
            // macOS 26). It glides up as it arrives rather than growing: scaling frosted glass with
            // a big shadow is drawn in tiles, and their edges showed as squares over the window.
            .ufolioGlass(in: RoundedRectangle(cornerRadius: 34, style: .continuous), edge: 0.14)
            .beforeLiquidGlass { $0.shadow(color: .black.opacity(0.28), radius: 40, y: 20) }
            .offset(y: appeared ? 0 : 18)
            .opacity(appeared ? 1 : 0)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from System Settings with iCloud Drive turned on.
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { hasICloud = UfolioSync.iCloudDrive != nil }
        }
        .onAppear {
            if !started { started = true; step = steps[0] }
            isDefault = DefaultBrowser.isDefault
            makeDefault = !isDefault
            // Looking for other browsers and their icons touches the disk: done off the main
            // thread, well before you reach that step.
            Task.detached(priority: .userInitiated) {
                let found = BrowserImporter.available()
                var art: [String: NSImage] = [:]
                // A browser since removed (its bookmarks still on the Mac) has no app to take an icon
                // from: macOS handed back a blank document. It gets a globe instead.
                for source in found.prefix(5) where FileManager.default.fileExists(atPath: source.appPath) {
                    art[source.name] = NSWorkspace.shared.icon(forFile: source.appPath)
                }
                let ready = art
                await MainActor.run { sources = found; icons = ready }
            }
            withAnimation(.spring(response: 0.7, dampingFraction: 0.86)) { appeared = true }
            #if UFOLIO_TESTS
            if let every = ProcessInfo.processInfo.environment["UFOLIO_SETUP_TOUR"].flatMap(Double.init) {
                Task { @MainActor in
                    for (i, s) in steps.enumerated() {
                        if i > 0 { forward = true; withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) { step = s } }
                        FileHandle.standardError.write("tour: \(i) \(s) window \(NSApp.keyWindow?.windowNumber ?? 0)\n".data(using: .utf8)!)
                        try? await Task.sleep(nanoseconds: UInt64(every * 1e9))
                    }
                    FileHandle.standardError.write("tour: end\n".data(using: .utf8)!)
                }
            }
            #endif
            // The address bar behind the guide had the keyboard: Return (and any typing) went into
            // it, unseen, instead of pressing Get Started. (Once more a moment later, as a new
            // window puts the cursor in its address bar as it opens.)
            let unfocus = { if let window = NSApp.keyWindow, window.firstResponder is NSText { window.makeFirstResponder(nil) } }
            DispatchQueue.main.async(execute: unfocus)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: unfocus)
        }
    }

    // MARK: Left: the question

    private var leftPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if !isEnd {
                    // Round glass, as Apple's sheets have it.
                    Button { go(-1) } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                            .ufolioGlass(in: Circle(), edge: 0.12, interactive: true)
                    }
                    .buttonStyle(GuidePress())
                    .disabled(importing)
                    .help("Back")
                    .accessibilityLabel("Back")
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .transition(.opacity.combined(with: .offset(x: -6)))
                } else {
                    Color.clear
                }
            }
            .frame(height: 34)
            .padding(.bottom, 18)

            VStack(alignment: .leading, spacing: 14) {
                if !isEnd {
                    Text("STEP \(index) OF \(steps.count - 2)")
                        .font(.system(size: 10.5, weight: .bold)).tracking(1.4)
                        .foregroundStyle(Color.accentColor.opacity(0.9))
                }
                Text(step.title(mode))
                    .font(.system(size: 32, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(step.detail(mode))
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .id(step)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 10)), removal: .opacity))

            Spacer()

            ProgressDots(count: steps.count, current: index)
                .padding(.bottom, 18)

            Button(action: next) {
                HStack(spacing: 8) {
                    if importing { ProgressView().controlSize(.small).tint(.white) }
                    Text(importing ? "Importing…" : buttonTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .contentTransition(.interpolate)
                    if !importing {
                        Image(systemName: step == .done ? "sparkles" : "arrow.right")
                            .font(.system(size: 12.5, weight: .bold))
                            .offset(x: buttonHover ? 3 : 0)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .foregroundStyle(.white)
                .contentShape(Capsule())
                .modifier(ProminentGlass(hovering: buttonHover))
            }
            .buttonStyle(GuidePress(scale: 0.965))
            .onHover { hovering in withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { buttonHover = hovering } }
            .disabled(importing)
            .keyboardShortcut(.defaultAction)
        }
        .padding(36)
    }

    // MARK: Right: the choices

    @ViewBuilder private var rightPanel: some View {
        ZStack {
            switch step {
            case .welcome: welcomeArt
            case .bringStuff: bringStuffChoices
            case .search: searchChoices
            case .guardMode: guardChoices
            case .tabs: tabChoices
            case .look: lookChoices
            case .defaultBrowser: defaultChoices
            case .syncIntro: syncIntroArt
            case .sync: syncChoices
            case .syncKinds: syncKindChoices
            case .done: if mode == .sync { syncSummary } else { summary }
            }
        }
        .id(step)
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .offset(x: forward ? 36 : -36)),
            removal: .opacity.combined(with: .offset(x: forward ? -36 : 36))))
        .padding(36)
    }

    private var welcomeArt: some View {
        VStack(spacing: 22) {
            // The website's mothership, beaming the ads up (the same scene as the Force Field panel).
            GuardIllustration(on: true, blocked: 0, scale: 0.8, stars: false, onlyWhenKey: true)
                .frame(height: 210)
                // The ads rise in from below: faded in over the bottom rather than cut off at an edge.
                .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.72),
                                             .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 14) {
                Highlight(symbol: "bolt.fill", color: .orange, text: "Blazing fast: ads and trackers stopped before they reach the page")
                    .staggered(0, base: 0.25)
                Highlight(symbol: "memorychip.fill", color: .green, text: "Native and light on memory and battery")
                    .staggered(1, base: 0.25)
                Highlight(symbol: "hand.raised.fill", color: .blue, text: "No account, no tracking: your data stays on this Mac")
                    .staggered(2, base: 0.25)
            }
        }
    }

    private var bringStuffChoices: some View {
        VStack(spacing: 12) {
            ChoiceCard(title: "No, start fresh", selected: importChoice == nil) { importChoice = nil }
                .staggered(0)
            ForEach(Array(sources.prefix(5).enumerated()), id: \.element.id) { index, source in
                ChoiceCard(title: source.name, subtitle: "Bookmarks and the sites you visit most",
                           selected: importChoice == source.name,
                           art: AnyView(Group {
                               if let icon = icons[source.name] { Image(nsImage: icon).resizable().frame(width: 34, height: 34) }
                               else { Image(systemName: "globe").font(.system(size: 20)).foregroundStyle(.secondary).frame(width: 34, height: 34) }
                           })) {
                    importChoice = source.name
                }
                .staggered(index + 1)
            }
            if let importResult {
                Label(importResult, systemImage: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: 380)
    }

    private var searchChoices: some View {
        VStack(spacing: 10) {
            ForEach(Array(SearchEngine.allCases.enumerated()), id: \.element.id) { index, option in
                ChoiceCard(title: option.name, subtitle: option.setupNote, selected: engine == option.rawValue,
                           art: AnyView(Favicon(url: option.homepage, size: 26))) {
                    engine = option.rawValue
                }
                .staggered(index)
            }
        }
        .frame(maxWidth: 380)
    }

    private var guardChoices: some View {
        VStack(spacing: 12) {
            ForEach(Array(BlockingMode.allCases.enumerated()), id: \.element.id) { index, option in
                ChoiceCard(title: option.label + (option == .standard ? " (recommended)" : ""), subtitle: option.detail,
                           selected: blocking == option.rawValue,
                           art: AnyView(IconTile(symbol: option.symbol, colors: option.colors, size: 34))) {
                    blocking = option.rawValue
                }
                .staggered(index)
            }
        }
        .frame(maxWidth: 400)
    }

    private var tabChoices: some View {
        HStack(alignment: .top, spacing: 18) {
            ForEach(Array(TabLayout.allCases.enumerated()), id: \.element.id) { index, option in
                PreviewCard(title: option.label, subtitle: option.detail, selected: tabLayout == option.rawValue) {
                    LayoutPreview(side: option == .side)
                } action: { tabLayout = option.rawValue }
                .staggered(index)
            }
        }
    }

    private var lookChoices: some View {
        VStack(spacing: 26) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(Array(AppearanceMode.allCases.enumerated()), id: \.element.id) { index, option in
                    PreviewCard(title: option.label, subtitle: nil, selected: appearance == option.rawValue) {
                        ThemePreview(mode: option)
                    } action: { appearance = option.rawValue }
                    .staggered(index)
                }
            }
            VStack(spacing: 10) {
                Text("Accent colour").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    ForEach(AccentChoice.allCases) { option in
                        Button { accent = option.rawValue } label: {
                            Circle()
                                .fill(option.color.map { AnyShapeStyle($0.gradient) }
                                      ?? AnyShapeStyle(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center)))
                                .frame(width: 22, height: 22)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(accent == option.rawValue ? 0.75 : 0), lineWidth: 2)
                                    .padding(accent == option.rawValue ? -4 : 2))
                                .scaleEffect(accent == option.rawValue ? 1.12 : 1)
                                .animation(.spring(response: 0.32, dampingFraction: 0.6), value: accent)
                        }
                        .buttonStyle(GuidePress(scale: 0.85))
                        .help(option.label)
                    }
                }
            }
        }
    }

    private var defaultChoices: some View {
        VStack(spacing: 12) {
            if isDefault {
                ChoiceCard(title: "Ufolio is already your default browser", selected: true,
                           art: AnyView(Image(systemName: "checkmark.seal.fill").font(.system(size: 24)).foregroundStyle(.green))) {}
            } else {
                ChoiceCard(title: "Yes, make Ufolio my default", subtitle: "macOS will ask you to confirm.", selected: makeDefault) { makeDefault = true }
                    .staggered(0)
                ChoiceCard(title: "Not yet, I’m still exploring", selected: !makeDefault) { makeDefault = false }
                    .staggered(1)
            }
        }
        .frame(maxWidth: 380)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            SummaryRow(symbol: "magnifyingglass", text: "Searching with \((SearchEngine(rawValue: engine) ?? .google).name)")
                .staggered(0)
            SummaryRow(symbol: "shield.lefthalf.filled", text: "Force Field: \((BlockingMode(rawValue: blocking) ?? .standard).label)")
                .staggered(1)
            SummaryRow(symbol: tabLayout == TabLayout.side.rawValue ? "sidebar.left" : "rectangle.topthird.inset.filled",
                       text: (TabLayout(rawValue: tabLayout) ?? .top).label)
                .staggered(2)
            SummaryRow(symbol: "paintbrush.fill", text: "\((AppearanceMode(rawValue: appearance) ?? .system).label) theme")
                .staggered(3)
            if let importResult { SummaryRow(symbol: "square.and.arrow.down", text: importResult) }
            if isDefault { SummaryRow(symbol: "checkmark.seal.fill", text: "Ufolio is your default browser") }
            if syncStarted { SummaryRow(symbol: "arrow.triangle.2.circlepath.icloud", text: "Ufolio Sync is on, through your iCloud Drive") }
            Text("You can change any of these in Settings (⌘,).")
                .font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 6)
        }
        .frame(maxWidth: 380, alignment: .leading)
    }

    private var buttonTitle: String {
        switch step {
        case .welcome: return "Get Started"
        case .syncIntro: return "Set Up Sync"
        case .sync: return wantSync && !hasICloud ? "Open iCloud Settings" : "Next"
        case .syncKinds: return "Start Syncing"
        case .done: return mode == .sync ? "Done" : "Start Browsing"
        default: return "Next"
        }
    }

    // MARK: Ufolio Sync

    private var syncIntroArt: some View {
        VStack(spacing: 22) {
            SyncBeam()
                .frame(height: 190)
            VStack(alignment: .leading, spacing: 14) {
                Highlight(symbol: "macbook.and.iphone", color: .blue, text: "Pick up on your other Mac exactly where you left off")
                    .staggered(0, base: 0.25)
                Highlight(symbol: "lock.icloud.fill", color: .green, text: "Private: only ever in your own iCloud Drive")
                    .staggered(1, base: 0.25)
                Highlight(symbol: "person.crop.circle.badge.xmark", color: .purple, text: "No account to make, nothing to sign in to")
                    .staggered(2, base: 0.25)
            }
        }
    }

    private var syncChoices: some View {
        VStack(spacing: 12) {
            ChoiceCard(title: "Yes, sync my Macs", subtitle: "Bookmarks, history, open tabs and settings.", selected: wantSync,
                       art: AnyView(IconTile(symbol: "arrow.triangle.2.circlepath.icloud",
                                             colors: [Color(red: 0.35, green: 0.8, blue: 0.95), Color(red: 0.3, green: 0.45, blue: 0.95)], size: 34))) {
                wantSync = true
            }
            .staggered(0)
            ChoiceCard(title: "Not now", subtitle: "Set it up later from the More menu or Settings.", selected: !wantSync) {
                wantSync = false
            }
            .staggered(1)
            Group {
                if wantSync && hasICloud {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.icloud.fill").font(.system(size: 20)).foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("This Mac’s name").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary)
                            TextField("This Mac", text: $macName)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14, weight: .medium))
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.primary.opacity(0.045)))
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
                } else if wantSync {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.icloud.fill").font(.system(size: 20)).foregroundStyle(.orange)
                        Text("iCloud Drive is off on this Mac. In System Settings, click your name, then iCloud, and turn on iCloud Drive.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.orange.opacity(0.1)))
                }
            }
            .padding(.top, 6)
            .transition(.opacity.combined(with: .offset(y: 6)))
        }
        .frame(maxWidth: 400)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: wantSync)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: hasICloud)
    }

    private var syncKindChoices: some View {
        VStack(spacing: 8) {
            ForEach(Array(UfolioSync.Kind.allCases.enumerated()), id: \.element.id) { index, kind in
                SyncToggleCard(kind: kind).staggered(index)
            }
            HStack(spacing: 8) {
                Image(systemName: "key.fill").font(.system(size: 11)).foregroundStyle(.secondary)
                // (It said iCloud Keychain syncs them: Ufolio keeps passwords in its own vault, which never syncs.)
                Text("Passwords never sync: they stay on this Mac, in Ufolio’s encrypted vault.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            .padding(.top, 4)
            .staggered(UfolioSync.Kind.allCases.count)
        }
        .frame(maxWidth: 400)
    }

    private var syncSummary: some View {
        VStack(spacing: 20) {
            SyncBeam(active: sync.isOn)
                .frame(height: 170)
            if sync.isOn {
                VStack(alignment: .leading, spacing: 14) {
                    SummaryRow(symbol: "book.fill", text: "\(counted(BookmarkStore.shared.items.count, "bookmark")) in sync").staggered(0)
                    SummaryRow(symbol: "clock.fill", text: "\(counted(HistoryStore.shared.entries.count, "page")) of history in sync").staggered(1)
                    SummaryRow(symbol: "laptopcomputer", text: sync.status == .syncing ? "Syncing for the first time…"
                               : "\(max(sync.devices.count, 1)) Mac\(sync.devices.count > 1 ? "s" : "") in sync").staggered(2)
                }
                .frame(maxWidth: 380, alignment: .leading)
            }
        }
    }

    // MARK: Moving between steps

    private func go(_ delta: Int) {
        var i = index + delta
        // Not syncing: what syncs is skipped.
        if steps.indices.contains(i), steps[i] == .syncKinds, !wantSync { i += delta }
        guard steps.indices.contains(i) else { return }
        let target = steps[i]
        forward = delta > 0
        withAnimation(.spring(response: 0.5, dampingFraction: 0.88)) { step = target }
    }

    private func next() {
        switch step {
        case .bringStuff:
            guard let name = importChoice, let source = sources.first(where: { $0.name == name }) else { importResult = nil; go(1); return }
            guard imported != name else { go(1); return }
            importing = true
            DispatchQueue.global(qos: .userInitiated).async {
                let message: String
                do {
                    let pages = try BrowserImporter.importTopSites(from: source)
                    let marks = (try? BrowserImporter.importBookmarks(from: source)) ?? 0
                    message = "Brought over \(counted(marks, "bookmark")) and \(counted(pages, "favourite site")) from \(source.name)"
                    DispatchQueue.main.async { imported = source.name }
                } catch {
                    message = error.localizedDescription
                }
                DispatchQueue.main.async {
                    importing = false
                    importResult = message
                    if step == .bringStuff { go(1) }   // you might have gone back meanwhile
                }
            }
        case .defaultBrowser:
            if makeDefault && !isDefault {
                DefaultBrowser.makeDefault { isDefault = $0 }
            }
            go(1)
        case .sync:
            if wantSync && !hasICloud {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings*iCloud")!)
                return
            }
            if wantSync {
                let trimmed = macName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, trimmed != sync.deviceName { sync.deviceName = trimmed }
            }
            go(1)
        case .syncKinds:
            syncStarted = true
            Task { await sync.turnOn() }
            go(1)
        case .done:
            UserDefaults.standard.set(true, forKey: Prefs.hasOnboarded)
            UserDefaults.standard.set(true, forKey: Prefs.syncIntroSeen)
            onDone()
        default:
            go(1)
        }
    }
}

// MARK: - Steps

extension SetupGuide.Step {
    func title(_ mode: SetupGuide.Mode) -> String {
        switch self {
        case .syncIntro: return "Meet Ufolio Sync."
        case .sync: return "Keep your Macs in sync?"
        case .syncKinds: return "Choose what travels."
        case .done where mode == .sync: return UfolioSync.shared.isOn ? "You’re in sync." : "Maybe later, then."
        case .welcome: return "Welcome to Ufolio."
        case .bringStuff: return "Bring your stuff along."
        case .search: return "Pick your search engine."
        case .guardMode: return "How much should Ufolio block?"
        case .tabs: return "Where should your tabs go?"
        case .look: return "Make it yours."
        case .defaultBrowser: return "Make Ufolio your default?"
        case .done: return "You’re all set."
        }
    }

    func detail(_ mode: SetupGuide.Mode) -> String {
        switch self {
        case .syncIntro: return "Your bookmarks, history, open tabs and settings, the same on every Mac you use. It all travels through your own iCloud Drive: no account to make, and nothing ever touches a Ufolio server."
        case .sync: return "Ufolio Sync uses your own iCloud Drive. Turn it on here, then on your other Macs, and everything meets in the middle."
        case .syncKinds: return "Switch off anything you’d rather keep on this Mac. You can change this whenever you like."
        case .done where mode == .sync:
            return UfolioSync.shared.isOn ? "Find Ufolio Sync any time in the toolbar, at the top right." : "Set up Ufolio Sync whenever you like, from the More menu or Settings › General."
        case .welcome: return "Light on your Mac, yet seriously powerful. Ads and trackers are blocked before they ever reach the page. Let’s set it up: it takes less than a minute."
        case .bringStuff: return "Pick a browser to bring over your bookmarks and favourite sites, and pick up right where you left off."
        case .search: return "Used when you type in the address bar. You can change it any time."
        case .guardMode: return "Force Field blocks ads and trackers before they load, so pages are cleaner and faster."
        case .tabs: return "Tabs along the top, or down the side where long titles have room. Switch any time in Settings."
        case .look: return "Day, Night, or follow your Mac. Then pick an accent colour."
        case .defaultBrowser: return "Links from other apps will open in Ufolio. You can always change this later."
        case .done: return "Fast, private and light. Here’s how Ufolio is set up."
        }
    }

    /// Each step tints the backdrop its own colour.
    var hue: Double {
        [0.74, 0.58, 0.52, 0.76, 0.62, 0.92, 0.44, 0.5, 0.7, 0.33, 0.56][rawValue]
    }
}

extension SearchEngine {
    var homepage: URL {
        switch self {
        case .google: return URL(string: "https://www.google.com")!
        case .duckduckgo: return URL(string: "https://duckduckgo.com")!
        case .bing: return URL(string: "https://www.bing.com")!
        case .brave: return URL(string: "https://search.brave.com")!
        case .ecosia: return URL(string: "https://www.ecosia.org")!
        }
    }

    var setupNote: String? {
        switch self {
        case .duckduckgo: return "Doesn’t track your searches"
        case .brave: return "Its own private index"
        case .ecosia: return "Plants trees with its profits"
        default: return nil
        }
    }
}

// MARK: - Pieces

/// Behind the guide: Ufolio's frosted glass, the desktop glowing softly through it, in the
/// window's colour (green unless changed).
private struct SetupBackdrop: View {
    /// Ufolio green, as in the logo.
    static let green = Color(red: 0.24, green: 0.74, blue: 0.40)
    let hue: Double
    @Environment(\.colorScheme) private var scheme
    private var night: Bool { scheme == .dark }

    var body: some View {
        ZStack {
            // Solid to the pointer: the page behind can't be clicked through it.
            ClickBlocker()
            // Frosted glass, lightly tinted Ufolio green: white-based by day, black-based by night.
            VisualEffect(material: night ? .hudWindow : .sidebar, blending: .behindWindow)
            LinearGradient(colors: night
                               ? [Color(red: 0.10, green: 0.32, blue: 0.19), Color(red: 0.05, green: 0.19, blue: 0.12)]
                               : [Color(red: 0.86, green: 0.96, blue: 0.89), Color(red: 0.79, green: 0.92, blue: 0.83)],
                           startPoint: .top, endPoint: .bottom)
                .opacity(night ? 0.42 : 0.3)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.2), value: hue)
        .contentShape(Rectangle())
        .onTapGesture {}   // clicks around the guide do nothing
    }
}

private struct ChoiceCard: View {
    let title: String
    var subtitle: String? = nil
    let selected: Bool
    var art: AnyView? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.5), lineWidth: 1.5)
                    Circle().fill(Color.accentColor)
                        .overlay(Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.white))
                        .scaleEffect(selected ? 1 : 0.2)
                        .opacity(selected ? 1 : 0)
                }
                .frame(width: 20, height: 20)
                .animation(.spring(response: 0.34, dampingFraction: 0.58), value: selected)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : .primary)
                    if let subtitle {
                        Text(subtitle).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if let art { art }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, subtitle == nil ? 15 : 12)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(selected ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.075 : 0.045))))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(selected ? Color.accentColor.opacity(0.85) : Color.primary.opacity(hovering ? 0.14 : 0.08), lineWidth: selected ? 1.5 : 1))
            .shadow(color: .black.opacity(hovering ? 0.14 : 0), radius: 10, y: 4)
            .offset(y: hovering ? -1.5 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(GuidePress(scale: 0.98))
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.28, dampingFraction: 0.75), value: hovering)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selected)
    }
}

private struct PreviewCard<Preview: View>: View {
    let title: String
    let subtitle: String?
    let selected: Bool
    @ViewBuilder let preview: Preview
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                preview
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 2.5 : 1))
                    .shadow(color: .black.opacity(hovering ? 0.25 : 0.12), radius: hovering ? 10 : 5, y: 3)
                Text(title).font(.system(size: 13, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.accentColor : .primary)
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .frame(width: 180)
                }
            }
            .offset(y: hovering ? -2 : 0)   // lifted, not enlarged, so the words stay crisp
            .contentShape(Rectangle())
        }
        .buttonStyle(GuidePress(scale: 0.97))
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.72), value: hovering)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: selected)
    }
}

/// A tiny drawing of the window with tabs along the top or down the side.
struct LayoutPreview: View {
    let side: Bool

    var body: some View {
        let frame = Color.primary.opacity(0.08)
        let page = Color(nsColor: .textBackgroundColor)
        let line = Color.primary.opacity(0.18)
        ZStack(alignment: .topLeading) {
            frame
            if side {
                HStack(spacing: 5) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 3) { ForEach(0..<3) { _ in Circle().fill(line).frame(width: 5, height: 5) } }
                        RoundedRectangle(cornerRadius: 3).fill(line).frame(height: 9)
                        RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(0.55)).frame(height: 9)
                        ForEach(0..<4) { _ in RoundedRectangle(cornerRadius: 3).fill(line).frame(height: 7) }
                        Spacer()
                    }
                    .frame(width: 52)
                    RoundedRectangle(cornerRadius: 5).fill(page)
                }
                .padding(6)
            } else {
                VStack(spacing: 5) {
                    HStack(spacing: 4) {
                        HStack(spacing: 3) { ForEach(0..<3) { _ in Circle().fill(line).frame(width: 5, height: 5) } }
                        RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(0.55)).frame(width: 34, height: 9)
                        ForEach(0..<2) { _ in RoundedRectangle(cornerRadius: 3).fill(line).frame(width: 28, height: 7) }
                        Spacer()
                    }
                    RoundedRectangle(cornerRadius: 3).fill(line).frame(height: 9)
                    RoundedRectangle(cornerRadius: 5).fill(page)
                }
                .padding(6)
            }
        }
        .frame(width: 180, height: 120)
    }
}

private struct ThemePreview: View {
    let mode: AppearanceMode

    var body: some View {
        ZStack {
            switch mode {
            case .light: mini(dark: false)
            case .dark: mini(dark: true)
            case .system:
                mini(dark: false)
                mini(dark: true).mask(LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black, location: 0.5)],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
            }
        }
        .frame(width: 120, height: 80)
    }

    private func mini(dark: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 5, height: 5) }
                Spacer()
            }
            .padding(6)
            .background(dark ? Color(white: 0.2) : Color(white: 0.9))
            (dark ? Color(white: 0.12) : Color.white)
                .overlay(Text("Ufolio").font(.system(size: 13, weight: .light))
                    .foregroundStyle(dark ? Color.white.opacity(0.8) : Color.black.opacity(0.7)))
        }
    }
}

private struct Highlight: View {
    let symbol: String
    let color: Color
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold)).foregroundStyle(color)
                .frame(width: 32, height: 32)
                .background(Circle().fill(color.opacity(0.15)))
            Text(text).font(.system(size: 13.5))
        }
    }
}

private struct SummaryRow: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 16)).foregroundStyle(.green)
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18)
            Text(text).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ProgressDots: View {
    let count: Int
    let current: Int
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i < current ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.18))
                    .frame(width: i == current ? 22 : 6, height: 6)
                    .overlay {
                        if i == current { Capsule().fill(Color.accentColor.gradient).matchedGeometryEffect(id: "pill", in: pill) }
                    }
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.78), value: current)
    }
}

/// The guide's main button: accent-tinted Liquid Glass that answers the pointer on macOS 26, and
/// a solid accent capsule before.
private struct ProminentGlass: ViewModifier {
    let hovering: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.tint(Color.accentColor).interactive(), in: Capsule())
        } else {
            content.background(
                Capsule().fill(Color.accentColor.gradient)
                    .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(hovering ? 0.26 : 0.18), .clear],
                                                           startPoint: .top, endPoint: .center)))
                    .shadow(color: Color.accentColor.opacity(hovering ? 0.45 : 0.28), radius: hovering ? 14 : 8, y: 5)
            )
        }
    }
}

// MARK: - Fluid motion

/// Presses down a touch while held and springs back, like a button on iPhone.
private struct GuidePress: ButtonStyle {
    var scale: CGFloat = 0.95

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(.spring(response: 0.24, dampingFraction: 0.62), value: configuration.isPressed)
    }
}

/// Drifts in shortly after the one before it, so a list arrives as a gentle wave.
private struct Staggered: ViewModifier {
    let index: Int
    let base: Double
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 10)
            .onAppear {
                guard !reduceMotion else { shown = true; return }
                withAnimation(.spring(response: 0.5, dampingFraction: 0.82).delay(base + Double(index) * 0.05)) { shown = true }
            }
    }
}

extension View {
    fileprivate func staggered(_ index: Int, base: Double = 0.08) -> some View { modifier(Staggered(index: index, base: base)) }
}

/// Something that syncs, as a card with its switch.
struct SyncToggleCard: View {
    let kind: UfolioSync.Kind
    @ObservedObject private var sync = UfolioSync.shared
    @State private var hovering = false

    var body: some View {
        let on = sync.syncs(kind)
        Button { sync.setSyncs(kind, !on) } label: {
            HStack(spacing: 13) {
                IconTile(symbol: kind.symbol, colors: kind.colors, size: 30)
                    .saturation(on ? 1 : 0.2)
                    .opacity(on ? 1 : 0.6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(kind.title).font(.system(size: 13.5, weight: .semibold))
                    Text(kind.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { on }, set: { sync.setSyncs(kind, $0) }))
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(on ? AnyShapeStyle(Color.accentColor.opacity(0.09)) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.07 : 0.045))))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(on ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(GuidePress(scale: 0.98))
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: on)
    }
}

/// Ufolio Sync's picture: the saucer carrying sparks of data between two Macs.
struct SyncBeam: View {
    var active = true
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    /// Still while its window is behind others: it drew 30 times a second for as long as the
    /// Sync window stayed open anywhere.
    @Environment(\.controlActiveState) private var activeState

    // The scene, in a 360 × 190 frame: a Mac at each end, the saucer above the middle, and an
    // arc from one to the other passing under the saucer's beam.
    private static let left = CGPoint(x: 60, y: 140), right = CGPoint(x: 300, y: 140)
    private static let start = CGPoint(x: 60, y: 104), end = CGPoint(x: 300, y: 104), bend = CGPoint(x: 180, y: 36)
    /// One trip along the arc, in seconds (the next trip comes back the other way).
    private static let trip = 2.6

    var body: some View {
        let still = !active || reduceMotion
        TimelineView(.animation(minimumInterval: PerformanceCenter.shared.isPowerSaving ? 1.0 / 30 : 1.0 / 60,
                                paused: still || activeState == .inactive)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let leg = Int(t / Self.trip)
            let p = (t / Self.trip).truncatingRemainder(dividingBy: 1)
            let head = Self.eased(p)
            let outbound = leg.isMultiple(of: 2)           // laptop → desktop, then back
            // How close the comet is to the middle (the saucer lights up as it passes under).
            let under = still ? 0 : exp(-pow((head - 0.5) / 0.13, 2))
            // The Mac it's arriving at glows, with a ring spreading out, over the trip's last stretch.
            let arrival = still ? 0 : max(0, (p - 0.82) / 0.18)
            ZStack {
                track
                if !still { comet(head: head, outbound: outbound) }
                device("laptopcomputer", at: Self.left, glow: !outbound ? arrival : 0)
                device("desktopcomputer", at: Self.right, glow: outbound ? arrival : 0)
                SaucerArt(beam: active ? 0.4 + 0.6 * under : 0.3)
                    .frame(width: 96, height: 96)
                    .offset(y: still ? 0 : sin(t * 1.1) * 4)
                    .position(x: 180, y: 52)
                    .shadow(color: Color.accentColor.opacity(0.25 + 0.3 * under), radius: 18)
            }
            .frame(width: 360, height: 190)
            .opacity(active ? 1 : 0.75)
        }
    }

    /// Slow out of one Mac, quick across, gentle into the other.
    private static func eased(_ p: Double) -> Double { p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2 }

    private static func arc(reversed: Bool) -> Path {
        Path { path in
            path.move(to: reversed ? end : start)
            path.addQuadCurve(to: reversed ? start : end, control: bend)
        }
    }

    private static func point(at u: Double, reversed: Bool) -> CGPoint {
        let u = reversed ? 1 - u : u
        return CGPoint(x: (1 - u) * (1 - u) * start.x + 2 * (1 - u) * u * bend.x + u * u * end.x,
                       y: (1 - u) * (1 - u) * start.y + 2 * (1 - u) * u * bend.y + u * u * end.y)
    }

    /// The path between the Macs: a fine line, brightest in the middle, on a faint glow.
    private var track: some View {
        let fade = LinearGradient(colors: [Color.accentColor.opacity(0.08), Color.accentColor.opacity(0.4), Color.accentColor.opacity(0.08)],
                                  startPoint: .leading, endPoint: .trailing)
        return ZStack {
            Self.arc(reversed: false).stroke(fade, style: StrokeStyle(lineWidth: 6, lineCap: .round)).blur(radius: 5).opacity(0.5)
            Self.arc(reversed: false).stroke(fade, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }

    /// A short streak of light with a bright head, travelling the arc.
    private func comet(head: Double, outbound: Bool) -> some View {
        let path = Self.arc(reversed: !outbound)
        let tail = max(0, head - 0.2)
        let tip = Self.point(at: head, reversed: !outbound)
        let fade = sin(head * .pi)   // in from one Mac, out into the other
        return ZStack {
            path.trimmedPath(from: tail, to: head)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 9, lineCap: .round)).blur(radius: 7).opacity(0.75)
            path.trimmedPath(from: tail, to: head)
                .stroke(LinearGradient(colors: [Color.accentColor.opacity(0), Color.accentColor, .white],
                                       startPoint: outbound ? .leading : .trailing, endPoint: outbound ? .trailing : .leading),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            Circle().fill(.white).frame(width: 6, height: 6)
                .shadow(color: Color.accentColor, radius: 6).shadow(color: .white.opacity(0.8), radius: 2)
                .position(tip)
        }
        .opacity(fade)
    }

    /// A Mac on a pane of frosted glass; `glow` (0–1) as something arrives.
    private func device(_ symbol: String, at point: CGPoint, glow: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return ZStack {
            // The ring spreading out as it arrives.
            shape.strokeBorder(Color.accentColor.opacity(0.6 * (1 - glow)), lineWidth: 1.5)
                .frame(width: 78, height: 78)
                .scaleEffect(1 + 0.35 * glow)
                .opacity(glow > 0 ? 1 : 0)
            shape.fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.accentColor.opacity(0.18 * glow)))
                .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.05)],
                                                           startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .frame(width: 78, height: 78)
                .shadow(color: Color.accentColor.opacity(0.45 * glow), radius: 16)
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .thin))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.primary.opacity(0.85 + 0.15 * glow))
        }
        .position(point)
    }
}
