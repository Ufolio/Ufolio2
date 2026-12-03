import SwiftUI
import WebKit
import Combine
import UserNotifications

/// The Apps rail: a slim rail at the window's right edge holding your apps
/// (WhatsApp, Messenger, mail…), each in a panel beside the page. A docked app stays loaded
/// (chats stay connected, music keeps playing) until you undock it, or the Mac runs short of
/// memory while it's tucked away. Apps that keep running in the background show their unread
/// count on the rail, and can tell you when something new arrives. Not in Stealth windows.
struct DockedSite: Codable, Identifiable, Equatable {
    var id = UUID()
    var url: URL
    var title: String
    /// A Mac app the rail opens instead (Messages has no web version), by its bundle ID.
    var app: String?
    /// Loaded in the background when a window opens, so its unread count shows (nil: yes).
    var background: Bool?
    /// A notification when its unread count goes up (nil: yes).
    var notify: Bool?

    var isLauncher: Bool { app != nil }
    var keepsRunning: Bool { background ?? true }
    var notifies: Bool { notify ?? true }
}

final class DockedSites: ObservableObject {
    static let shared = DockedSites()
    static let limit = 10

    @Published private(set) var sites: [DockedSite] = []
    /// Each docked page's title watcher (for notifications), by page.
    private var watchers: [ObjectIdentifier: AnyCancellable] = [:]

    /// Apps you can add with one click.
    static let presets: [(name: String, url: String)] = [
        ("WhatsApp", "https://web.whatsapp.com/"),
        ("Messenger", "https://www.messenger.com/"),
        ("Gmail", "https://mail.google.com/"),
        ("Outlook", "https://outlook.live.com/mail/"),
        ("Google Messages", "https://messages.google.com/web/"),
        ("Telegram", "https://web.telegram.org/a/"),
        ("Slack", "https://app.slack.com/client"),
        ("Discord", "https://discord.com/app"),
    ]
    static let messagesApp = "com.apple.MobileSMS"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Prefs.dockedSites),
           let saved = try? JSONDecoder().decode([DockedSite].self, from: data) {
            sites = Array(saved.prefix(Self.limit))
        }
    }

    /// Docks a site (or returns the one already docked for that website).
    @discardableResult
    func dock(_ url: URL, title: String) -> DockedSite? {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host else { return nil }
        if let existing = sites.first(where: { $0.url.host == host }) { return existing }
        guard sites.count < Self.limit else { return nil }
        FeatureUsage.mark(.docked)
        let site = DockedSite(url: url, title: title.isEmpty ? host.strippingWWW : String(title.prefix(80)))
        sites.append(site)
        save()
        return site
    }

    /// A Mac app on the rail (opened, not shown in a panel).
    @discardableResult
    func addLauncher(_ bundleID: String, title: String) -> DockedSite? {
        if let existing = sites.first(where: { $0.app == bundleID }) { return existing }
        guard sites.count < Self.limit, NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil,
              let url = URL(string: "app:" + bundleID) else { return nil }
        let site = DockedSite(url: url, title: title, app: bundleID)
        sites.append(site)
        save()
        return site
    }

    func undock(_ site: DockedSite) {
        sites.removeAll { $0.id == site.id }
        save()
        for model in BrowserModel.all.allObjects { model.dockRemoved(site.id) }
    }

    /// Ufolio Sync: puts the merged apps in place; any no longer docked leave every window.
    func replaceFromSync(_ new: [DockedSite]) {
        let gone = Set(sites.map(\.id)).subtracting(new.map(\.id))
        sites = Array(new.prefix(Self.limit))
        save()
        for id in gone { for model in BrowserModel.all.allObjects { model.dockRemoved(id) } }
    }

    func isDocked(_ url: URL?) -> Bool {
        guard let host = url?.host else { return false }
        return sites.contains { $0.url.host == host }
    }

    func setBackground(_ id: UUID, _ on: Bool) { change(id) { $0.background = on } }
    func setNotify(_ id: UUID, _ on: Bool) {
        change(id) { $0.notify = on }
        if on { AppNotifications.ask() }
    }

    private func change(_ id: UUID, _ edit: (inout DockedSite) -> Void) {
        guard let index = sites.firstIndex(where: { $0.id == id }) else { return }
        edit(&sites[index])
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(sites), forKey: Prefs.dockedSites)
    }

    /// The docked page showing a site in any window (for its unread count).
    func liveTab(for id: UUID) -> BrowserTab? {
        BrowserModel.all.allObjects.lazy.compactMap { $0.dockTabs[id] }.first
    }

    // MARK: Unread counts and notifications

    enum Unread: Equatable { case none, dot, count(Int) }

    /// What a page's title says is waiting: "(3) WhatsApp", "Inbox (12) - Gmail", "* Slack".
    static func unread(in title: String) -> Unread {
        if let match = title.range(of: #"\((\d{1,5})\+?\)"#, options: .regularExpression) {
            let digits = title[match].filter(\.isNumber)
            // (A year in brackets, like "(2024)", isn't a count.)
            if let n = Int(digits), n > 0, !(digits.count == 4 && (1900...2099).contains(n)) { return .count(n) }
        }
        let start = title.trimmingCharacters(in: .whitespaces)
        if start.hasPrefix("* ") || start.hasPrefix("! ") || start.hasPrefix("•") { return .dot }
        return .none
    }

    /// Watches a docked page's title: a notification when its unread count goes up (not for
    /// what was already waiting when it loaded, and not while you're looking at it).
    func watch(_ tab: BrowserTab, site id: UUID) {
        let started = Date()
        var last: Int?
        watchers[ObjectIdentifier(tab)] = tab.$title
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] title in
                let count: Int
                switch Self.unread(in: title) {
                case .count(let n): count = n
                case .dot: count = 1
                case .none: count = 0
                }
                defer { last = count }
                guard let self, let previous = last, count > previous, Date().timeIntervalSince(started) > 8,
                      let site = self.sites.first(where: { $0.id == id }), site.notifies else { return }
                let looking = NSApp.isActive && BrowserModel.all.allObjects.contains {
                    $0.dockOpen == id && $0.window?.isKeyWindow == true
                }
                if !looking { AppNotifications.post(site: site, count: count) }
            }
    }

    func unwatch(_ tab: BrowserTab) { watchers[ObjectIdentifier(tab)] = nil }
}

/// macOS notifications for docked apps.
enum AppNotifications {
    private static let delegate = Delegate()

    /// At launch: clicking a notification opens that app's panel.
    static func setUp() { UNUserNotificationCenter.current().delegate = delegate }

    /// macOS asks you once; after that it's in System Settings › Notifications.
    static func ask() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(site: DockedSite, count: Int) {
        let content = UNMutableNotificationContent()
        content.title = site.title
        content.body = count == 1 ? "1 unread" : "\(count) unread"
        content.sound = .default
        content.threadIdentifier = site.id.uuidString
        content.userInfo = ["dock": site.id.uuidString]
        // One notification per app: a newer count replaces the last.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "dock-" + site.id.uuidString, content: content, trigger: nil))
    }

    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
            completionHandler([.banner, .sound])
        }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                    withCompletionHandler completionHandler: @escaping () -> Void) {
            let id = UUID(uuidString: response.notification.request.content.userInfo["dock"] as? String ?? "")
            DispatchQueue.main.async {
                guard let id, let site = DockedSites.shared.sites.first(where: { $0.id == id }),
                      let model = BrowserModel.frontmostNormal else { return }
                NSApp.activate()
                model.window?.makeKeyAndOrderFront(nil)
                if model.dockOpen != id { model.toggleDock(site) }
            }
            completionHandler()
        }
    }
}

extension BrowserModel {
    /// Opens a docked site's panel (loading it the first time), or tucks it away if it's open.
    /// A Mac app on the rail just opens.
    func toggleDock(_ site: DockedSite) {
        guard !isPrivate else { return }
        if let app = site.app {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
            return
        }
        if dockOpen == site.id { dockOpen = nil; return }
        loadDock(site)
        dockOpen = site.id
    }

    /// A docked site's page in this window, made if it isn't yet.
    private func loadDock(_ site: DockedSite) {
        guard dockTabs[site.id] == nil, !site.isLauncher else { return }
        let tab = BrowserTab(model: self, store: currentStore)
        // In this Orbit's profile: its sign-ins, and its history (not the default profile's).
        tab.spaceID = spaceID
        tab.load(site.url)
        dockTabs[site.id] = tab
        DockedSites.shared.watch(tab, site: site.id)
    }

    /// When a window opens: apps that keep running load in the background (once, in one window),
    /// so their unread counts show and they can notify you.
    func warmUpDocks() {
        guard !isPrivate, window != nil else { return }
        var loaded = false
        for site in DockedSites.shared.sites where site.keepsRunning && !site.isLauncher
            && DockedSites.shared.liveTab(for: site.id) == nil {
            loadDock(site)
            loaded = true
        }
        if loaded { objectWillChange.send() }
    }

    private func dropDock(_ id: UUID) {
        if dockOpen == id { dockOpen = nil }
        if let tab = dockTabs.removeValue(forKey: id) {
            DockedSites.shared.unwatch(tab)
            tab.tearDown()
        }
    }

    func dockRemoved(_ id: UUID) { dropDock(id) }

    /// Memory running short: docked sites that are tucked away let go of their pages (they
    /// load again when you next open them).
    func releaseHiddenDocks() {
        for id in dockTabs.keys where id != dockOpen { dropDock(id) }
    }

    /// Lets go of docked pages: all of them (the window closing, website data cleared), or one
    /// site's (Forget This Site). They load afresh the next time you open them.
    func releaseDocks(site: String? = nil) {
        for (id, tab) in dockTabs where site == nil || Domains.site(tab.url?.host ?? "") == site { dropDock(id) }
    }

    /// Switching to an Orbit with another profile (or an Orbit's profile changing): docked pages signed in under the old profile
    /// let go (they load again, in the new profile, when you next open them). A docked chat
    /// used to stay signed in to the other profile's account.
    func releaseDocksFromOtherProfiles() {
        for (id, tab) in dockTabs where tab.dataStore !== currentStore { dropDock(id) }
        // Their history goes to this Orbit's profile from now on.
        for tab in dockTabs.values { tab.spaceID = spaceID }
    }

    /// Docks the page in a tab and opens its panel.
    func dock(_ tab: BrowserTab) {
        guard !isPrivate, let url = tab.url, let site = DockedSites.shared.dock(url, title: tab.displayTitle) else { return }
        if dockOpen != site.id { toggleDock(site) }
    }
}

/// The docked panel (if one is open) and the Apps rail, at the page's right.
struct DockArea: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject private var store = DockedSites.shared
    @AppStorage(Prefs.appsRail) private var showRail = true
    @AppStorage("dock.wide") private var wide = false
    /// The window's width, so a panel never takes more than 40% of it (a narrow window's page
    /// was squeezed to almost nothing).
    @State private var windowWidth: CGFloat = 1400

    var body: some View {
        if !model.isPrivate && showRail {
            HStack(spacing: 6) {
                if let id = model.dockOpen, let site = store.sites.first(where: { $0.id == id }), let tab = model.dockTabs[id] {
                    DockPanel(model: model, site: site, tab: tab, wide: $wide)
                        .frame(width: min(wide ? 560 : 390, max(260, windowWidth * 0.4)))
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                DockRail(model: model, sites: store.sites)
            }
            .padding(.leading, 6)
            .animation(.spring(response: 0.3, dampingFraction: 0.88), value: model.dockOpen)
            .onAppear {
                windowWidth = model.window?.frame.width ?? windowWidth
                // A moment after the window opens, so it doesn't slow down the first page.
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak model] in model?.warmUpDocks() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
                if let window = note.object as? NSWindow, window === model.window { windowWidth = window.frame.width }
            }
        }
    }
}

private struct DockRail: View {
    @ObservedObject var model: BrowserModel
    let sites: [DockedSite]
    @State private var adding = false

    var body: some View {
        VStack(spacing: 6) {
            ForEach(sites) { site in
                DockIcon(site: site, open: model.dockOpen == site.id) { model.toggleDock(site) }
                    .contextMenu { menu(for: site) }
            }
            if sites.count < DockedSites.limit {
                Button { adding.toggle() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(Circle().strokeBorder(Color.primary.opacity(0.15), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Add an app")
                .accessibilityLabel("Add an App")
                .popover(isPresented: $adding, arrowEdge: .leading) {
                    AddAppPicker(model: model) { adding = false }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .frame(width: 34)
    }

    @ViewBuilder private func menu(for site: DockedSite) -> some View {
        if site.isLauncher {
            Button { model.toggleDock(site) } label: { Label("Open \(site.title)", systemImage: "arrow.up.forward.app") }
            Divider()
            Button("Remove from Rail", role: .destructive) { DockedSites.shared.undock(site) }
        } else {
            Button { model.toggleDock(site) } label: {
                Label(model.dockOpen == site.id ? "Tuck Away" : "Open", systemImage: "sidebar.right")
            }
            Button { model.open(site.url, inNewTab: true) } label: { Label("Open in New Tab", systemImage: "plus.square.on.square") }
            Divider()
            Toggle("Keep Running in the Background", isOn: Binding(
                get: { site.keepsRunning }, set: { DockedSites.shared.setBackground(site.id, $0) }))
            Toggle("Notify Me of New Messages", isOn: Binding(
                get: { site.notifies }, set: { DockedSites.shared.setNotify(site.id, $0) }))
            Divider()
            Button("Undock", role: .destructive) { DockedSites.shared.undock(site) }
        }
    }
}

/// One-click apps, Messages, this site, or any address.
private struct AddAppPicker: View {
    let model: BrowserModel
    let done: () -> Void
    @ObservedObject private var store = DockedSites.shared
    @State private var address = ""

    private let columns = Array(repeating: GridItem(.fixed(74), spacing: 6), count: 4)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add an App").font(.system(size: 13, weight: .semibold))
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(DockedSites.presets, id: \.name) { preset in
                    if let url = URL(string: preset.url) {
                        let docked = store.isDocked(url)
                        Button {
                            if let site = store.dock(url, title: preset.name) {
                                AppNotifications.ask()
                                if model.dockOpen != site.id { model.toggleDock(site) }
                            }
                            done()
                        } label: {
                            VStack(spacing: 5) {
                                Favicon(url: url, size: 26)
                                    .overlay(alignment: .bottomTrailing) {
                                        if docked {
                                            Image(systemName: "checkmark.circle.fill").font(.system(size: 11))
                                                .foregroundStyle(.white, Color.accentColor).offset(x: 4, y: 4)
                                        }
                                    }
                                Text(preset.name).font(.system(size: 10.5)).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(width: 74, height: 58)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: DockedSites.messagesApp) != nil,
               !store.sites.contains(where: { $0.app == DockedSites.messagesApp }) {
                Button {
                    store.addLauncher(DockedSites.messagesApp, title: "Messages")
                    done()
                } label: {
                    HStack(spacing: 8) {
                        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: DockedSites.messagesApp) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 22, height: 22)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Messages").font(.system(size: 12, weight: .medium))
                            Text("Opens Apple’s Messages app (iMessage has no web version)")
                                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Divider()
            if let tab = model.selectedTab, let url = tab.url, DockedSites.isWeb(url), !store.isDocked(url) {
                Button {
                    model.dock(tab)
                    done()
                } label: {
                    Label("Dock \(url.host?.strippingWWW ?? "This Site")", systemImage: "sidebar.right")
                        .font(.system(size: 12))
                }
                .buttonStyle(.link)
            }
            HStack(spacing: 6) {
                TextField("Or type an address", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .onSubmit(addAddress)
                Button("Add", action: addAddress).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("\(store.sites.count) of \(DockedSites.limit) on the rail. Right-click an app for its settings.")
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 344)
    }

    private func addAddress() {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text), DockedSites.isWeb(url), url.host?.contains(".") == true,
              let site = store.dock(url, title: "") else { return }
        if model.dockOpen != site.id { model.toggleDock(site) }
        done()
    }
}

extension DockedSites {
    static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }
}

/// A round button on the rail, with the open-panel marker.
private struct RailButton<Label: View>: View {
    let open: Bool
    let help: String
    @ViewBuilder let label: () -> Label
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(open ? 0.12 : hovering ? 0.07 : 0)))
                .overlay(alignment: .trailing) {
                    if open { Capsule().fill(Color.accentColor).frame(width: 3, height: 14).offset(x: 5) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct DockIcon: View {
    let site: DockedSite
    let open: Bool
    let action: () -> Void

    var body: some View {
        RailButton(open: open, help: site.title) {
            Group {
                if let app = site.app, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                } else {
                    Favicon(url: site.url, size: 20)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let tab = DockedSites.shared.liveTab(for: site.id) { UnreadBadge(tab: tab).offset(x: 7, y: -6) }
            }
        } action: { action() }
    }
}

/// The unread count from a docked app's title ("(3) WhatsApp"), or a dot.
private struct UnreadBadge: View {
    @ObservedObject var tab: BrowserTab

    var body: some View {
        switch DockedSites.unread(in: tab.title) {
        case .none:
            EmptyView()
        case .dot:
            Circle().fill(Color.red).frame(width: 8, height: 8)
                .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
        case .count(let n):
            Text(n > 99 ? "99+" : "\(n)")
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .frame(minWidth: 15, minHeight: 15)
                .background(Capsule().fill(Color.red))
                .overlay(Capsule().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                .accessibilityLabel("\(n) unread")
        }
    }
}

private struct DockPanel: View {
    let model: BrowserModel
    let site: DockedSite
    @ObservedObject var tab: BrowserTab
    @Binding var wide: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Favicon(url: tab.url ?? site.url, size: 14)
                Text(tab.displayTitle).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 6)
                DockButton(symbol: "arrow.clockwise", help: "Reload") { tab.reload() }
                DockButton(symbol: wide ? "arrow.right.to.line" : "arrow.left.to.line", help: wide ? "Narrower" : "Wider") { wide.toggle() }
                DockButton(symbol: "sidebar.right", help: "Tuck Away") { model.toggleDock(site) }
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            ZStack(alignment: .topLeading) {
                WebViewHost(webView: tab.webView).id(ObjectIdentifier(tab.webView))
                ProgressLine(tab: tab)
            }
            .overlay(PageCorners.shape.strokeBorder(Color.primary.opacity(0.08)).allowsHitTesting(false))
        }
    }
}

private struct DockButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(hovering ? 0.09 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(help)
    }
}
