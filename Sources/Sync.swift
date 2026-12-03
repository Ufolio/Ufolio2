import SwiftUI
import AppKit
import Combine

/// Ufolio Sync: bookmarks, history, open tabs, docked apps and settings, the same on every Mac
/// you use, through your own iCloud Drive. No account and no Ufolio servers.
///
/// Each Mac writes one file of its own (iCloud Drive › Ufolio › Macs › <this Mac>.json) and reads
/// the others', so iCloud never has two Macs writing the same file. Things are merged one by one:
/// the newest change wins, and deletions are remembered so they don't come back from another Mac.
/// Only the default profile's bookmarks and history sync (an Orbit's own profile stays put).
final class UfolioSync: ObservableObject {
    static let shared = UfolioSync()

    // MARK: What syncs

    enum Kind: String, CaseIterable, Identifiable {
        case bookmarks, history, tabs, apps, settings
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bookmarks: return "Bookmarks"
            case .history: return "History"
            case .tabs: return "Open Tabs"
            case .apps: return "Docked Apps"
            case .settings: return "Settings"
            }
        }
        var detail: String {
            switch self {
            case .bookmarks: return "Every bookmark and folder, in the same order."
            case .history: return "Pages you’ve visited, for suggestions and History."
            case .tabs: return "See what’s open on your other Macs, and pick up where you left off."
            case .apps: return "WhatsApp, Gmail and the rest of your Apps rail."
            case .settings: return "Your look, search engine and privacy choices."
            }
        }
        var symbol: String {
            switch self {
            case .bookmarks: return "book.fill"
            case .history: return "clock.fill"
            case .tabs: return "square.on.square"
            case .apps: return "sidebar.right"
            case .settings: return "gearshape.fill"
            }
        }
        var colors: [Color] {
            switch self {
            case .bookmarks: return [Color(red: 1.0, green: 0.62, blue: 0.2), Color(red: 0.95, green: 0.42, blue: 0.1)]
            case .history: return [Color(red: 0.35, green: 0.62, blue: 1.0), Color(red: 0.2, green: 0.4, blue: 0.95)]
            case .tabs: return [Color(red: 0.45, green: 0.85, blue: 0.55), Color(red: 0.2, green: 0.65, blue: 0.4)]
            case .apps: return [Color(red: 0.75, green: 0.55, blue: 1.0), Color(red: 0.55, green: 0.35, blue: 0.95)]
            case .settings: return [Color(white: 0.62), Color(white: 0.45)]
            }
        }
    }

    /// Settings that sync: how Ufolio looks and searches, and privacy choices. Nothing tied to
    /// this Mac (folders, memory, windows) and nothing about updates.
    static let syncedSettings: [String] = [
        Prefs.appearance, Prefs.accent, Prefs.theme, Prefs.showBookmarkBar, Prefs.showFullAddress,
        Prefs.tabLayout, Prefs.searchEngine, Prefs.searchSuggestions, Prefs.funEffects, Prefs.showNotices,
        Prefs.startGreeting, Prefs.startBookmarks, Prefs.startFrequent, Prefs.startRecentlyClosed,
        Prefs.startPrivacyReport, Prefs.startNews, Prefs.cleanLinks, Prefs.lookalikeWarning, Prefs.httpsUpgrade,
        Prefs.globalPrivacyControl, Prefs.hideCookieBanners, Prefs.autoRejectCookies, Prefs.collapseAdSpace,
        Prefs.historyRetention, Prefs.translateAutomatically,
    ]

    // MARK: State

    enum Status: Equatable {
        case off, needsICloud, syncing, upToDate, failed(String)
    }

    struct Device: Identifiable, Equatable {
        var id: String
        var name: String
        var laptop: Bool
        var seen: Date
        var tabs: [SyncFile.Tab]
        var isThisMac: Bool
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var devices: [Device] = []
    @Published private(set) var lastSynced: Date?
    /// Counts after the last sync (for the setup's last step).
    @Published private(set) var counts: (bookmarks: Int, history: Int, macs: Int) = (0, 0, 0)

    private enum Key {
        static let on = "sync.on", device = "sync.device", name = "sync.name", last = "sync.last"
        static func kind(_ k: Kind) -> String { "sync.kind." + k.rawValue }
    }

    var isOn: Bool { UserDefaults.standard.bool(forKey: Key.on) }
    func syncs(_ kind: Kind) -> Bool { UserDefaults.standard.object(forKey: Key.kind(kind)) as? Bool ?? true }
    func setSyncs(_ kind: Kind, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: Key.kind(kind))
        objectWillChange.send()
        if on { syncSoon(after: 0.5) }
    }

    /// This Mac's own name for its file (changeable in setup).
    var deviceName: String {
        get { UserDefaults.standard.string(forKey: Key.name) ?? Host.current().localizedName ?? "Mac" }
        set { UserDefaults.standard.set(String(newValue.prefix(60)), forKey: Key.name); syncSoon(after: 1) }
    }
    private var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: Key.device) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Key.device)
        return id
    }
    private static let isLaptop: Bool = {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model).contains("Book")
    }()

    /// This Mac's own records: what it last wrote (and what it has merged from the others).
    private var mine = SyncFile()
    private var mineFile: URL { AppPaths.support.appendingPathComponent("sync-state.json") }
    /// The other Macs' files as last read, with their modification dates.
    private var others: [String: (date: Date, file: SyncFile)] = [:]
    private var lastWritten: Data?
    private var running = false
    private var again = false
    private var timer: Timer?
    private var soon: DispatchWorkItem?
    private var observers: Set<AnyCancellable> = []
    /// While Ufolio itself is putting merged changes in place (they aren't new changes to send).
    private var applying = false

    // MARK: Where

    /// iCloud Drive on this Mac, if it's turned on.
    static var iCloudDrive: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue ? url : nil
    }

    /// iCloud Drive › Ufolio › Macs (test copies of Ufolio keep to a folder of their own).
    static var folder: URL? {
        let name = Bundle.main.bundleIdentifier == "com.danxharvard.hushbrowser" ? "Ufolio" : "Ufolio Test"
        return iCloudDrive?.appendingPathComponent(name, isDirectory: true).appendingPathComponent("Macs", isDirectory: true)
    }

    // MARK: Starting and stopping

    private init() {
        mine = AppPaths.load(SyncFile.self, from: mineFile) ?? SyncFile()
        lastSynced = UserDefaults.standard.object(forKey: Key.last) as? Date
    }

    /// At launch: carries on if sync is on.
    func start() {
        guard isOn else { status = .off; return }
        watch()
        syncSoon(after: 2)
    }

    /// Turns sync on (the end of setup) and syncs straight away.
    func turnOn() async {
        UserDefaults.standard.set(true, forKey: Key.on)
        objectWillChange.send()
        watch()
        await sync()
    }

    /// Stops syncing. Everything stays on this Mac; its file stays in iCloud Drive unless removed.
    func turnOff(removeThisMac: Bool) {
        UserDefaults.standard.set(false, forKey: Key.on)
        timer?.invalidate(); timer = nil
        observers.removeAll()
        soon?.cancel()
        if removeThisMac, let folder = Self.folder {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(deviceID + ".json"))
            mine = SyncFile()
            try? FileManager.default.removeItem(at: mineFile)
            lastWritten = nil
        }
        status = .off
        devices = []
    }

    /// Takes a Mac you no longer use off the list (its file goes from iCloud Drive).
    func forget(_ device: Device) {
        guard !device.isThisMac, let folder = Self.folder else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(device.id + ".json"))
        others[device.id] = nil
        devices.removeAll { $0.id == device.id }
    }

    /// Syncs when things change here, every so often for changes from your other Macs, and
    /// whenever you come back to Ufolio.
    private func watch() {
        observers.removeAll()
        BookmarkStore.shared.$items.dropFirst().sink { [weak self] _ in self?.changedHere(after: 3) }.store(in: &observers)
        DockedSites.shared.$sites.dropFirst().sink { [weak self] _ in self?.changedHere(after: 3) }.store(in: &observers)
        HistoryStore.shared.$entries.dropFirst().sink { [weak self] _ in self?.changedHere(after: 30) }.store(in: &observers)
        // Only the settings that sync (Ufolio's own notes, like when it last synced, aren't changes).
        settingsSeen = settingsNow()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .seconds(4), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let now = self.settingsNow()
                if now != self.settingsSeen { self.settingsSeen = now; self.changedHere(after: 0.5) }
            }.store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.syncSoon(after: 1) }.store(in: &observers)
        timer?.invalidate()
        // Every 45 seconds while you're using Ufolio, every 5 minutes otherwise.
        timer = Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
            guard let self else { return }
            if NSApp.isActive || Date().timeIntervalSince(self.lastSynced ?? .distantPast) > 300 { self.syncSoon(after: 0) }
        }
        timer?.tolerance = 10
    }

    private var settingsSeen: [String] = []
    private func settingsNow() -> [String] {
        Self.syncedSettings.map { SyncFile.Setting.encode(UserDefaults.standard.object(forKey: $0))?.text ?? "" }
    }

    private func changedHere(after seconds: Double) {
        guard isOn, !applying else { return }
        syncSoon(after: seconds)
    }

    func syncSoon(after seconds: Double) {
        guard isOn else { return }
        // A sooner sync replaces a later one; a later one never delays a sooner one.
        soon?.cancel()
        let work = DispatchWorkItem { [weak self] in Task { @MainActor in await self?.sync() } }
        soon = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Syncing

    /// One round: note what changed here, read the other Macs, merge, put the result in place,
    /// and write this Mac's file.
    @MainActor
    func sync() async {
        guard isOn else { return }
        guard let folder = Self.folder else { status = .needsICloud; return }
        if running { again = true; return }
        running = true
        status = .syncing
        defer {
            running = false
            if again { again = false; syncSoon(after: 1) }
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let me = deviceID
            let known = others.mapValues(\.date)
            let read = await Task.detached(priority: .utility) { Self.readOthers(in: folder, except: me, known: known) }.value
            for (id, entry) in read.changed { others[id] = entry }
            for id in others.keys where !read.present.contains(id) { others[id] = nil }
            collectHere(joining: !others.isEmpty)
            merge(others.values.map(\.file))
            applyHere()
            // What was just put in place counts as this Mac's own now.
            collectHere(joining: false)
            try await writeMine(to: folder)
            lastSynced = Date()
            UserDefaults.standard.set(lastSynced, forKey: Key.last)
            refreshDevices()
            status = .upToDate
        } catch {
            status = .failed("Ufolio couldn’t reach iCloud Drive. It’ll try again shortly.")
        }
    }

    /// The other Macs' files (only those changed since last read), away from the main thread.
    private static func readOthers(in folder: URL, except me: String, known: [String: Date])
        -> (changed: [String: (date: Date, file: SyncFile)], present: Set<String>) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return ([:], []) }
        var changed: [String: (date: Date, file: SyncFile)] = [:]
        var present: Set<String> = []
        for name in names {
            // A file iCloud hasn't downloaded yet shows as ".<name>.icloud": ask for it.
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                let real = folder.appendingPathComponent(String(name.dropFirst().dropLast(".icloud".count)))
                try? manager.startDownloadingUbiquitousItem(at: real)
                continue
            }
            guard name.hasSuffix(".json"), !name.contains(" ") else { continue }   // "x 2.json": a conflict copy
            let id = String(name.dropLast(5))
            guard id != me, UUID(uuidString: id) != nil else { continue }
            present.insert(id)
            let url = folder.appendingPathComponent(name)
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if known[id] == date { continue }
            guard let data = try? Data(contentsOf: url), data.count < 60_000_000,
                  let file = try? Self.decoder.decode(SyncFile.self, from: data) else { continue }
            changed[id] = (date, file)
        }
        return (changed, present)
    }

    @MainActor
    private func writeMine(to folder: URL) async throws {
        mine.device = deviceID
        mine.name = deviceName
        mine.laptop = Self.isLaptop
        mine.app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        mine.tabs = syncs(.tabs) ? openTabs() : nil
        var check = mine
        check.updated = nil
        let snapshot = check
        let target = folder.appendingPathComponent(deviceID + ".json"), state = mineFile
        let unchanged = lastWritten
        // Only written when something changed (iCloud uploads every write), at least daily
        // (so your other Macs see this one is still about).
        let fresh = Date().timeIntervalSince(mine.updated ?? .distantPast) < 86_400
        let comparable = try? Self.encoder.encode(snapshot)
        if fresh, comparable == unchanged, FileManager.default.fileExists(atPath: target.path) { return }
        mine.updated = Date()
        let file = mine
        try await Task.detached(priority: .utility) {
            let data = try Self.encoder.encode(file)
            try data.write(to: target, options: .atomic)
            try? data.write(to: state, options: .atomic)
        }.value
        lastWritten = comparable
    }

    // MARK: This Mac → records

    /// Notes what changed on this Mac since the last round, each change with when it happened.
    /// (The first time, everything here counts as old, so another Mac's newer edits win.)
    @MainActor
    private func collectHere(joining: Bool) {
        let now = Date()
        if syncs(.bookmarks) { collectBookmarks(now, joining: joining) }
        if syncs(.history) { collectHistory(now) }
        if syncs(.apps) { collectApps(now) }
        if syncs(.settings) { collectSettings(now) }
    }

    private func collectBookmarks(_ now: Date, joining: Bool) {
        let first = mine.bookmarks == nil
        let when = first ? SyncFile.beginning : now
        var records = mine.bookmarks ?? [:]
        var local = BookmarkStore.shared.items
        // Joining Macs already syncing: Ufolio's untouched starter bookmarks don't come along
        // (you may have removed them on your other Macs); the others' bookmarks take their place.
        if first && joining {
            let starters = Set(BookmarkStore.starters.map { "\($0.title)|\(BookmarkStore.key($0.url))" })
            local.removeAll { $0.folder == nil && starters.contains("\($0.title)|\(BookmarkStore.key($0.url))") }
        }
        var here = Set<String>()
        for bookmark in local {
            let key = BookmarkStore.key(bookmark.url)
            here.insert(key)
            if let r = records[key], r.deleted != true, r.title == bookmark.title, r.folder == bookmark.folder { continue }
            records[key] = .init(title: bookmark.title, url: bookmark.url, folder: bookmark.folder, modified: when, deleted: nil)
        }
        for (key, r) in records where r.deleted != true && !here.contains(key) {
            records[key]?.deleted = true
            records[key]?.modified = now
        }
        mine.bookmarks = records.filter { $0.value.deleted != true || now.timeIntervalSince($0.value.modified) < SyncFile.keepDeletions }
        let order = local.map { BookmarkStore.key($0.url) }
        if order != mine.bookmarkOrder {
            mine.bookmarkOrder = order
            mine.bookmarkOrderModified = first ? SyncFile.beginning : now
        }
    }

    private func collectHistory(_ now: Date) {
        let store = HistoryStore.shared
        guard store.isLoaded else { return }
        let local = store.entries
        var records = mine.history ?? [:]
        let first = mine.history == nil
        // Cleared here (everything gone at once): cleared everywhere.
        if local.isEmpty, records.values.contains(where: { $0.deleted == nil }) {
            mine.history = [:]
            mine.historyCleared = now
            return
        }
        for (id, entry) in local {
            if let r = records[id], r.deleted == nil, r.last == entry.lastVisit, r.title == entry.title, r.visits == entry.visits { continue }
            if let r = records[id], let gone = r.deleted, entry.lastVisit <= gone { continue }   // removed elsewhere since
            records[id] = .init(url: entry.url, title: entry.title, visits: entry.visits, last: entry.lastVisit, deleted: nil)
        }
        if !first {
            // Removed here (one page, or Forget This Site). Pages simply too old for this Mac's
            // history setting are left alone: another Mac may keep history for longer.
            let cutoff = HistoryRetention.current.maxAge.map { now.addingTimeInterval(-$0) } ?? .distantPast
            for (id, r) in records where r.deleted == nil && local[id] == nil && r.last >= cutoff {
                records[id]?.deleted = now
            }
        }
        mine.history = records.filter { $0.value.deleted.map { now.timeIntervalSince($0) < SyncFile.keepDeletions } ?? true }
    }

    private func collectApps(_ now: Date) {
        let first = mine.apps == nil
        let when = first ? SyncFile.beginning : now
        var records = mine.apps ?? [:]
        let local = DockedSites.shared.sites
        var here = Set<String>()
        for site in local {
            let key = Self.appKey(site)
            here.insert(key)
            if let r = records[key], r.deleted != true, r.title == site.title, r.url == site.url { continue }
            records[key] = .init(title: site.title, url: site.url, app: site.app, modified: when, deleted: nil)
        }
        for (key, r) in records where r.deleted != true && !here.contains(key) {
            // A Mac app this Mac doesn't have (so isn't on its rail) isn't removed everywhere.
            if let app = r.app, NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) == nil { continue }
            records[key]?.deleted = true
            records[key]?.modified = now
        }
        mine.apps = records.filter { $0.value.deleted != true || now.timeIntervalSince($0.value.modified) < SyncFile.keepDeletions }
        let order = local.map(Self.appKey)
        if order != mine.appOrder {
            mine.appOrder = order
            mine.appOrderModified = first ? SyncFile.beginning : now
        }
    }

    private func collectSettings(_ now: Date) {
        let first = mine.settings == nil
        var records = mine.settings ?? [:]
        for key in Self.syncedSettings {
            guard let value = SyncFile.Setting.encode(UserDefaults.standard.object(forKey: key)) else { continue }
            if records[key]?.value == value { continue }
            // The first time, a setting you've chosen counts as old, and one you've never touched
            // as older still (so a new Mac takes on your others' choices).
            let chosen = UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[key] != nil
            records[key] = .init(value: value, modified: first ? (chosen ? SyncFile.beginning : SyncFile.untouched) : now)
        }
        mine.settings = records
    }

    private static func appKey(_ site: DockedSite) -> String { site.app ?? site.url.host?.lowercased() ?? site.url.absoluteString }

    /// What's open in this Mac's windows (not Stealth ones), for the other Macs to show.
    private func openTabs() -> [SyncFile.Tab] {
        var seen = Set<String>()
        var tabs: [SyncFile.Tab] = []
        for model in BrowserModel.all.allObjects where !model.isPrivate {
            for tab in model.tabs {
                guard let url = tab.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      seen.insert(url.absoluteString).inserted else { continue }
                tabs.append(.init(title: String(tab.displayTitle.prefix(200)), url: url))
                if tabs.count == 80 { return tabs }
            }
        }
        return tabs
    }

    // MARK: Records from the other Macs

    /// Merges the other Macs' records into this Mac's: for each thing, the newest change wins.
    private func merge(_ files: [SyncFile]) {
        for file in files {
            if syncs(.bookmarks), let theirs = file.bookmarks {
                var records = mine.bookmarks ?? [:]
                for (key, r) in theirs where records[key].map({ SyncFile.newer(r.modified, r.title, than: $0.modified, $0.title) }) ?? true { records[key] = r }
                mine.bookmarks = records
                if let order = file.bookmarkOrder, let when = file.bookmarkOrderModified,
                   SyncFile.newer(when, order.joined(separator: " "), than: mine.bookmarkOrderModified ?? .distantPast, (mine.bookmarkOrder ?? []).joined(separator: " ")) {
                    mine.bookmarkOrder = order
                    mine.bookmarkOrderModified = when
                }
            }
            if syncs(.history) {
                if let cleared = file.historyCleared, cleared > (mine.historyCleared ?? .distantPast) { mine.historyCleared = cleared }
                if let theirs = file.history {
                    var records = mine.history ?? [:]
                    for (id, r) in theirs {
                        guard let ours = records[id] else { records[id] = r; continue }
                        records[id] = SyncFile.HistoryRecord.newer(ours, r)
                    }
                    mine.history = records
                }
            }
            if syncs(.apps), let theirs = file.apps {
                var records = mine.apps ?? [:]
                for (key, r) in theirs where records[key].map({ SyncFile.newer(r.modified, r.title, than: $0.modified, $0.title) }) ?? true { records[key] = r }
                mine.apps = records
                if let order = file.appOrder, let when = file.appOrderModified,
                   SyncFile.newer(when, order.joined(separator: " "), than: mine.appOrderModified ?? .distantPast, (mine.appOrder ?? []).joined(separator: " ")) {
                    mine.appOrder = order
                    mine.appOrderModified = when
                }
            }
            if syncs(.settings), let theirs = file.settings {
                var records = mine.settings ?? [:]
                for (key, r) in theirs where Self.syncedSettings.contains(key) && (records[key].map { SyncFile.newer(r.modified, r.value.text, than: $0.modified, $0.value.text) } ?? true) {
                    records[key] = r
                }
                mine.settings = records
            }
        }
        // History cleared on any Mac: everything visited before then goes.
        if let cleared = mine.historyCleared, var records = mine.history {
            records = records.filter { $0.value.deleted != nil || $0.value.last > cleared }
            mine.history = records
        }
    }

    // MARK: Records → this Mac

    /// Puts the merged result in place here, where it differs from what's here now.
    @MainActor
    private func applyHere() {
        applying = true
        defer { DispatchQueue.main.async { self.applying = false } }
        if syncs(.bookmarks), let records = mine.bookmarks { applyBookmarks(records) }
        if syncs(.history), let records = mine.history { applyHistory(records) }
        if syncs(.apps), let records = mine.apps { applyApps(records) }
        if syncs(.settings), let records = mine.settings { applySettings(records) }
    }

    /// Live keys in the newest order, then any it doesn't mention.
    private static func ordered(_ live: [String: Date], order: [String]?) -> [String] {
        var result = (order ?? []).filter { live[$0] != nil }
        var seen = Set(result)
        result = result.filter { seen.contains($0) }
        for key in live.keys.sorted(by: { (live[$0]!, $0) < (live[$1]!, $1) }) where !seen.contains(key) {
            result.append(key)
            seen.insert(key)
        }
        return result
    }

    private func applyBookmarks(_ records: [String: SyncFile.BookmarkRecord]) {
        let store = BookmarkStore.shared
        let live = records.filter { $0.value.deleted != true }
        let keys = Self.ordered(live.mapValues(\.modified), order: mine.bookmarkOrder)
        let ids = Dictionary(store.items.map { (BookmarkStore.key($0.url), $0.id) }, uniquingKeysWith: { a, _ in a })
        let wanted = keys.compactMap { key -> Bookmark? in
            guard let r = live[key] else { return nil }
            return Bookmark(id: ids[key] ?? UUID(), title: r.title, url: r.url, folder: r.folder)
        }
        if wanted != store.items { store.replaceFromSync(wanted) }
    }

    private func applyHistory(_ records: [String: SyncFile.HistoryRecord]) {
        let store = HistoryStore.shared
        guard store.isLoaded else { return }
        let cutoff = HistoryRetention.current.maxAge.map { Date().addingTimeInterval(-$0) } ?? .distantPast
        var wanted: [String: HistoryEntry] = [:]
        for (id, r) in records where r.deleted == nil && r.last >= cutoff {
            wanted[id] = HistoryEntry(url: r.url, title: r.title, visits: r.visits, lastVisit: r.last)
        }
        if wanted.count > HistoryStore.maxEntries {
            let keep = wanted.sorted { $0.value.lastVisit > $1.value.lastVisit }.prefix(HistoryStore.maxEntries)
            wanted = Dictionary(keep.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        }
        let current = store.entries
        let same = wanted.count == current.count && wanted.allSatisfy { id, entry in
            guard let here = current[id] else { return false }
            return here.lastVisit == entry.lastVisit && here.visits == entry.visits && here.title == entry.title
        }
        if !same { store.replaceFromSync(wanted) }
    }

    private func applyApps(_ records: [String: SyncFile.AppRecord]) {
        let store = DockedSites.shared
        let live = records.filter { $0.value.deleted != true }
        let keys = Self.ordered(live.mapValues(\.modified), order: mine.appOrder)
        let existing = Dictionary(store.sites.map { (Self.appKey($0), $0) }, uniquingKeysWith: { a, _ in a })
        let wanted = keys.prefix(DockedSites.limit).compactMap { key -> DockedSite? in
            guard let r = live[key] else { return nil }
            // A Mac app (Messages) only if this Mac has it.
            if let app = r.app, NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) == nil { return nil }
            var site = existing[key] ?? DockedSite(url: r.url, title: r.title, app: r.app)
            site.title = r.title
            site.url = r.url
            return site
        }
        if wanted != store.sites { store.replaceFromSync(wanted) }
    }

    private func applySettings(_ records: [String: SyncFile.Setting]) {
        for (key, record) in records where Self.syncedSettings.contains(key) {
            guard SyncFile.Setting.encode(UserDefaults.standard.object(forKey: key)) != record.value,
                  let value = record.value.decoded else { continue }
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    // MARK: Your Macs

    private func refreshDevices() {
        var list = others.map { id, entry in
            Device(id: id, name: entry.file.name.isEmpty ? "Mac" : entry.file.name, laptop: entry.file.laptop,
                   seen: entry.file.updated ?? entry.date, tabs: entry.file.tabs ?? [], isThisMac: false)
        }
        .sorted { $0.seen > $1.seen }
        list.insert(Device(id: deviceID, name: deviceName, laptop: Self.isLaptop, seen: lastSynced ?? Date(), tabs: [], isThisMac: true), at: 0)
        devices = list
        counts = (BookmarkStore.shared.items.count, HistoryStore.shared.entries.count, list.count)
    }

    // MARK: Files

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()
    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }()
}

/// One Mac's file in iCloud Drive: its records of everything that syncs.
struct SyncFile: Codable {
    var format = 1
    var device = ""
    var name = ""
    var laptop = false
    var app = ""
    var updated: Date?

    var bookmarks: [String: BookmarkRecord]?
    var bookmarkOrder: [String]?
    var bookmarkOrderModified: Date?
    var history: [String: HistoryRecord]?
    var historyCleared: Date?
    var apps: [String: AppRecord]?
    var appOrder: [String]?
    var appOrderModified: Date?
    var settings: [String: Setting]?
    var tabs: [Tab]?

    /// "Older than anything": what a Mac already had before it first synced.
    static let beginning = Date(timeIntervalSince1970: 0)
    /// Older still: a setting never changed from Ufolio's own default.
    static let untouched = Date(timeIntervalSince1970: -1)
    /// Deletions are remembered for 90 days (a Mac away for longer may bring something back).
    static let keepDeletions: TimeInterval = 90 * 86_400

    /// Whether a change beats another: the newer one, or (made at the same moment) the same pick
    /// on every Mac.
    static func newer(_ a: Date, _ aTieBreak: String, than b: Date, _ bTieBreak: String) -> Bool {
        a != b ? a > b : aTieBreak > bTieBreak
    }

    struct BookmarkRecord: Codable, Equatable {
        var title: String
        var url: URL
        var folder: String?
        var modified: Date
        var deleted: Bool?
    }

    struct HistoryRecord: Codable, Equatable {
        var url: URL
        var title: String
        var visits: Int
        var last: Date
        /// When it was removed (a visit after that brings it back).
        var deleted: Date?

        static func newer(_ a: HistoryRecord, _ b: HistoryRecord) -> HistoryRecord {
            let aTime = a.deleted ?? a.last, bTime = b.deleted ?? b.last
            if a.deleted != nil || b.deleted != nil { return aTime >= bTime ? a : b }
            var merged = a.last >= b.last ? a : b
            merged.visits = max(a.visits, b.visits)
            return merged
        }
    }

    struct AppRecord: Codable, Equatable {
        var title: String
        var url: URL
        var app: String?
        var modified: Date
        var deleted: Bool?
    }

    struct Setting: Codable, Equatable {
        var value: Value
        var modified: Date

        /// A setting's value as text with its kind ("b:1", "i:2", "d:1.5", "s:google").
        struct Value: Codable, Equatable {
            var text: String
            var decoded: Any? {
                let body = String(text.dropFirst(2))
                switch text.prefix(2) {
                case "b:": return body == "1"
                case "i:": return Int(body)
                case "d:": return Double(body)
                case "s:": return body
                default: return nil
                }
            }
        }

        static func encode(_ object: Any?) -> Value? {
            switch object {
            case let number as NSNumber:
                if CFGetTypeID(number) == CFBooleanGetTypeID() { return Value(text: "b:" + (number.boolValue ? "1" : "0")) }
                if CFNumberIsFloatType(number) { return Value(text: "d:\(number.doubleValue)") }
                return Value(text: "i:\(number.intValue)")
            case let string as String:
                return Value(text: "s:" + string)
            default:
                return nil
            }
        }
    }

    struct Tab: Codable, Hashable {
        var title: String
        var url: URL
    }
}
