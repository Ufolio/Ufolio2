import SwiftUI
import AppKit
import Combine
import SystemConfiguration
import CryptoKit

/// Ufolio Sync: bookmarks, history, open tabs and settings, the same on every Mac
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
        case bookmarks, history, tabs, settings
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bookmarks: return "Bookmarks"
            case .history: return "History"
            case .tabs: return "Open Tabs"
            case .settings: return "Settings"
            }
        }
        var detail: String {
            switch self {
            case .bookmarks: return "Every bookmark and folder, in the same order."
            case .history: return "Pages you’ve visited, for suggestions and History."
            case .tabs: return "See what’s open on your other Macs, and pick up where you left off."
            case .settings: return "Your look, search engine and privacy choices."
            }
        }
        var symbol: String {
            switch self {
            case .bookmarks: return "book.fill"
            case .history: return "clock.fill"
            case .tabs: return "square.on.square"
            case .settings: return "gearshape.fill"
            }
        }
        var colors: [Color] {
            switch self {
            case .bookmarks: return [Color(red: 1.0, green: 0.62, blue: 0.2), Color(red: 0.95, green: 0.42, blue: 0.1)]
            case .history: return [Color(red: 0.35, green: 0.62, blue: 1.0), Color(red: 0.2, green: 0.4, blue: 0.95)]
            case .tabs: return [Color(red: 0.45, green: 0.85, blue: 0.55), Color(red: 0.2, green: 0.65, blue: 0.4)]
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
        Prefs.cleanLinks, Prefs.lookalikeWarning, Prefs.httpsUpgrade,
        Prefs.globalPrivacyControl, Prefs.hideCookieBanners, Prefs.autoRejectCookies, Prefs.collapseAdSpace,
        Prefs.historyRetention, Prefs.translateAutomatically,
    ]

    // MARK: State

    enum Status: Equatable {
        case off, needsICloud, syncing, upToDate, failed(String)
        /// Your other Macs sync with a pairing code this Mac hasn't been given yet (see SyncLock).
        case needsCode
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
        localChanged = true
        syncSoon(after: 0.5)   // (off too: this Mac's file is written again without it)
    }

    /// This Mac's own name for its file (changeable in setup).
    var deviceName: String {
        get { UserDefaults.standard.string(forKey: Key.name) ?? Self.computerName }
        set { UserDefaults.standard.set(String(newValue.prefix(60)), forKey: Key.name); localChanged = true; syncSoon(after: 1) }
    }
    private var deviceID: String {
        if let id = UserDefaults.standard.string(forKey: Key.device) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: Key.device)
        return id
    }
    /// The Mac's name from Sharing settings. (Host.current() looks the Mac up on the network and
    /// could hold Ufolio up for seconds.)
    private static let computerName: String = {
        (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? "Mac"
    }()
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
    private var soonAt: Date = .distantFuture
    /// Bumped when sync is turned off, so a round already under way doesn't finish the job.
    private var generation = 0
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
        // Read the way it's written (milliseconds): read as plain dates, every change's time was
        // pushed far into the future at each launch, so old settings beat whatever you chose
        // (vertical tabs went straight back to tabs along the top). Times already pushed out are
        // brought back.
        mine = AppPaths.load(SyncFile.self, from: mineFile, decoder: Self.decoder)?.repairingDates() ?? SyncFile()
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
        localChanged = true
        watch()
        await sync()
    }

    /// Stops syncing. Everything stays on this Mac; its file stays in iCloud Drive unless removed.
    func turnOff(removeThisMac: Bool) {
        UserDefaults.standard.set(false, forKey: Key.on)
        generation += 1
        soonAt = .distantFuture
        timer?.invalidate(); timer = nil
        stopWatchingFolder()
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

    /// The pairing code typed on this Mac (from one that already syncs). False if it's not right.
    @MainActor
    func pair(with typed: String) async -> Bool {
        guard let folder = Self.folder, SyncLock.pair(with: typed, in: folder) else { return false }
        await sync()
        return true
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
        // Your other Macs' changes: macOS says when the sync folder changes (iCloud bringing in a
        // newer file), so they arrive in seconds without Ufolio checking every 45 seconds.
        watchFolder()
        timer?.invalidate()
        // Every 5 minutes, in case a change slipped past the folder watch.
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            self?.syncSoon(after: 0)
        }
        timer?.tolerance = 60
    }

    private var folderStream: FSEventStreamRef?

    private func watchFolder() {
        stopWatchingFolder()
        guard let folder = Self.folder else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            // (On the main queue: the stream is scheduled there.) This Mac's own writes land
            // here too, and come to nothing: nothing new is read, so nothing is written back.
            Unmanaged<UfolioSync>.fromOpaque(info).takeUnretainedValue().syncSoon(after: 1)
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        folderStream = stream
    }

    private func stopWatchingFolder() {
        guard let stream = folderStream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        folderStream = nil
    }

    private var settingsSeen: [String] = []
    private func settingsNow() -> [String] {
        Self.syncedSettings.map { SyncFile.Setting.encode(UserDefaults.standard.object(forKey: $0))?.text ?? "" }
    }

    private func changedHere(after seconds: Double) {
        guard isOn, !applying else { return }
        localChanged = true
        syncSoon(after: seconds)
    }

    /// Something here changed since the last round (or nothing has been worked out yet).
    private var localChanged = true

    func syncSoon(after seconds: Double) {
        guard isOn else { return }
        // A sooner sync replaces a later one; a later one never delays a sooner one (browsing,
        // which syncs history half a minute on, kept putting off a new bookmark's sync).
        let when = Date().addingTimeInterval(seconds)
        if soon != nil, soonAt <= when { return }
        soon?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.soon = nil
            self?.soonAt = .distantFuture
            Task { @MainActor in await self?.sync() }
        }
        soon = work
        soonAt = when
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Syncing

    /// Sync Now: waits for a round already under way, then runs one of its own (pressing it
    /// mid-round used to show "Up to Date" straight away, before anything new was read).
    @MainActor
    func syncNow() async {
        let start = Date()
        while running, Date().timeIntervalSince(start) < 30 { try? await Task.sleep(nanoseconds: 100_000_000) }
        await sync()
    }

    /// One round: note what changed here, read the other Macs, merge, put the result in place,
    /// and write this Mac's file.
    @MainActor
    func sync() async {
        guard isOn else { return }
        guard let folder = Self.folder else { status = .needsICloud; return }
        if running { again = true; return }
        running = true
        let round = generation
        // Rounds in the background stay quiet (the toolbar icon pulsed every 45 seconds); only
        // the first, or one after a problem, shows "Syncing…".
        if status != .upToDate && status != .needsCode { status = .syncing }
        defer {
            running = false
            if again { again = false; syncSoon(after: 1) }
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Encrypted with the pairing code: until this Mac has it, nothing is read or written.
            let key: SymmetricKey
            switch SyncLock.state(in: folder) {
            case .ready(let k): key = k
            case .needsCode: status = .needsCode; return
            case .waiting: syncSoon(after: 5); return
            }
            let me = deviceID
            let known = others.mapValues(\.date)
            let read = await Task.detached(priority: .utility) { Self.readOthers(in: folder, except: me, known: known, key: key) }.value
            for (id, entry) in read.changed { others[id] = entry }
            for id in others.keys where !read.present.contains(id) { others[id] = nil }
            // Only when something changed, here or on another Mac: going through all of history
            // (thousands of pages, several times over) every 45 seconds made Ufolio stutter.
            let tabsNow = syncs(.tabs) ? openTabs() : nil
            let fresh = Date().timeIntervalSince(mine.updated ?? .distantPast) < 86_400
            if !localChanged, read.changed.isEmpty, lastWritten != nil, tabsNow == mine.tabs, fresh {
                lastSynced = Date()
                UserDefaults.standard.set(lastSynced, forKey: Key.last)
                refreshDevices()
                status = .upToDate
                return
            }
            localChanged = false
            collectHere(joining: !others.isEmpty)
            merge(others.values.map(\.file))
            applyHere()
            // What was just put in place counts as this Mac's own now.
            collectHere(joining: false)
            guard round == generation, isOn else { return }   // turned off meanwhile
            try await writeMine(to: folder, key: key)
            guard round == generation, isOn else { return }
            lastSynced = Date()
            UserDefaults.standard.set(lastSynced, forKey: Key.last)
            refreshDevices()
            status = .upToDate
        } catch {
            guard round == generation else { return }
            status = .failed("Ufolio couldn’t reach iCloud Drive. It’ll try again shortly.")
        }
    }

    /// The other Macs' files (only those changed since last read), away from the main thread.
    private static func readOthers(in folder: URL, except me: String, known: [String: Date], key: SymmetricKey)
        -> (changed: [String: (date: Date, file: SyncFile)], present: Set<String>) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: folder.path) else { return ([:], []) }
        var changed: [String: (date: Date, file: SyncFile)] = [:]
        var present: Set<String> = []
        for name in names {
            // A file iCloud hasn't downloaded yet shows as ".<name>.icloud": ask for it.
            if name.hasPrefix("."), name.hasSuffix(".json.icloud") {
                let realName = String(name.dropFirst().dropLast(".icloud".count))
                let real = folder.appendingPathComponent(realName)
                try? manager.startDownloadingUbiquitousItem(at: real)
                // Still one of your Macs while macOS fetches it (or after it cleared space): it used
                // to drop off the list until the download finished.
                let id = String(realName.dropLast(5))
                if id != me, UUID(uuidString: id) != nil { present.insert(id) }
                continue
            }
            guard name.hasSuffix(".json"), !name.contains(" ") else { continue }   // "x 2.json": a conflict copy
            let id = String(name.dropLast(5))
            guard id != me, UUID(uuidString: id) != nil else { continue }
            present.insert(id)
            let url = folder.appendingPathComponent(name)
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if known[id] == date { continue }
            // Sealed with your pairing code (or plain, from a Mac still on an older Ufolio).
            guard let raw = try? Data(contentsOf: url), raw.count < 60_000_000, let data = SyncLock.open(raw, with: key),
                  let file = try? Self.decoder.decode(SyncFile.self, from: data) else { continue }
            // (A Mac still on an older Ufolio writes times pushed far into the future.)
            changed[id] = (date, file.repairingDates())
        }
        return (changed, present)
    }

    @MainActor
    private func writeMine(to folder: URL, key: SymmetricKey) async throws {
        mine.device = deviceID
        mine.name = deviceName
        mine.laptop = Self.isLaptop
        mine.app = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        mine.tabs = syncs(.tabs) ? openTabs() : nil
        let target = folder.appendingPathComponent(deviceID + ".json"), state = mineFile
        let unchanged = lastWritten
        // Only written when something changed (iCloud uploads every write), at least daily
        // (so your other Macs see this one is still about). Worked out away from the main thread:
        // with thousands of pages of history, encoding it all made Ufolio stutter every 45 seconds.
        let fresh = Date().timeIntervalSince(mine.updated ?? .distantPast) < 86_400
        // What you've switched off leaves iCloud Drive too (it used to stay in this Mac's file,
        // for your other Macs to keep reading). This Mac keeps its own records, for if you switch
        // it back on.
        var shared = mine
        if !syncs(.bookmarks) { shared.bookmarks = nil; shared.bookmarkOrder = nil; shared.bookmarkOrderModified = nil }
        if !syncs(.history) { shared.history = nil; shared.historyCleared = nil }
        if !syncs(.settings) { shared.settings = nil }
        let file = shared, full = mine, now = Date()
        let result: (comparable: Data, wrote: Bool) = try await Task.detached(priority: .utility) {
            var check = file
            check.updated = nil
            let comparable = try Self.encoder.encode(check)
            // Just opened: compare with what's already there (it used to be written again at every launch).
            var before = unchanged
            let existing = try? Data(contentsOf: target)
            if before == nil, let existing, let data = SyncLock.open(existing, with: key),
               var there = try? Self.decoder.decode(SyncFile.self, from: data) {
                there.updated = nil
                before = try? Self.encoder.encode(there)
            }
            // A plain file left by an older Ufolio is replaced with a sealed one straight away.
            let sealedThere = existing.map(SyncLock.isSealed) ?? false
            if fresh, comparable == before, sealedThere { return (comparable, false) }
            var stamped = file
            stamped.updated = now
            let data = try SyncLock.seal(try Self.encoder.encode(stamped), with: key)
            try data.write(to: target, options: .atomic)
            var kept = full
            kept.updated = now
            try? Self.encoder.encode(kept).write(to: state, options: .atomic)
            return (comparable, true)
        }.value
        lastWritten = result.comparable
        if result.wrote { mine.updated = now }
    }

    // MARK: This Mac → records

    /// Notes what changed on this Mac since the last round, each change with when it happened.
    /// (The first time, everything here counts as old, so another Mac's newer edits win.)
    @MainActor
    private func collectHere(joining: Bool) {
        let now = Date()
        if syncs(.bookmarks) { collectBookmarks(now, joining: joining) }
        if syncs(.history) { collectHistory(now) }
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
            let starters = Set((BookmarkStore.starters + BookmarkStore.earlierStarters + BookmarkStore.currentStarters).map { "\($0.title)|\(BookmarkStore.key($0.url))" })
            local.removeAll { $0.folder == nil && starters.contains("\($0.title)|\(BookmarkStore.key($0.url))") }
        }
        var here = Set<String>()
        for bookmark in local {
            let key = BookmarkStore.key(bookmark.url)
            // The same page bookmarked twice counts once (the two used to take turns, each round
            // a new "change" that was written to iCloud and flipped the name on your other Macs).
            guard here.insert(key).inserted else { continue }
            if let r = records[key], r.deleted != true, r.title == bookmark.title, r.folder == bookmark.folder { continue }
            records[key] = .init(title: bookmark.title, url: bookmark.url, folder: bookmark.folder, modified: when, deleted: nil)
        }
        for (key, r) in records where r.deleted != true && !here.contains(key) {
            records[key]?.deleted = true
            records[key]?.modified = now
        }
        mine.bookmarks = records.filter { $0.value.deleted != true || now.timeIntervalSince($0.value.modified) < SyncFile.keepDeletions }
        var listed = Set<String>()
        let order = local.map { BookmarkStore.key($0.url) }.filter { listed.insert($0).inserted }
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
        // Cleared here (Clear History): cleared everywhere. Only when you clear it: an empty
        // history (everything older than a day, say) used to wipe your other Macs' too.
        if let cleared = store.clearedAt, cleared > (mine.historyCleared ?? .distantPast) {
            mine.historyCleared = cleared
            records = records.filter { $0.value.deleted != nil || $0.value.last > cleared }
        }
        for (id, entry) in local {
            // (Visits synced in by the old launch bug carry a time far in the future: put right
            // here, and so on this Mac's history too once the merged result is put in place.)
            let last = SyncFile.repaired(entry.lastVisit, now: now)
            if let r = records[id], r.deleted == nil, r.last == last, r.title == entry.title, r.visits == entry.visits { continue }
            if let r = records[id], let gone = r.deleted, last <= gone { continue }   // removed elsewhere since
            records[id] = .init(url: entry.url, title: entry.title, visits: entry.visits, last: last, deleted: nil)
        }
        // Removed here (one page, or Forget This Site). Pages dropped for being old, or past
        // history's limit, are left alone: they used to be removed from your other Macs too.
        for (id, when) in store.takeRemovals() where local[id] == nil {
            if let r = records[id], r.deleted == nil { records[id]?.deleted = max(when, r.last) }
        }
        // Only as much as history itself keeps: pages past its age limit, or beyond its size limit,
        // used to stay in the sync file for good, which grew with every page you ever visited.
        let cutoff = HistoryRetention.current.maxAge.map { now.addingTimeInterval(-$0) } ?? .distantPast
        records = records.filter { $0.value.deleted.map { now.timeIntervalSince($0) < SyncFile.keepDeletions } ?? ($0.value.last >= cutoff) }
        let live = records.filter { $0.value.deleted == nil }
        if live.count > HistoryStore.maxEntries {
            for (id, _) in live.sorted(by: { $0.value.last > $1.value.last }).dropFirst(HistoryStore.maxEntries) { records[id] = nil }
        }
        mine.history = records
    }

    private func collectSettings(_ now: Date) {
        let first = mine.settings == nil
        var records = mine.settings ?? [:]
        // Read once, and only the first time (it copies every setting Ufolio has, large lists
        // included, and was copied again for each setting on every round).
        let chosenKeys = first ? Set(UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?.keys.map { $0 } ?? []) : []
        for key in Self.syncedSettings {
            guard let value = SyncFile.Setting.encode(UserDefaults.standard.object(forKey: key)) else { continue }
            if records[key]?.value == value { continue }
            // The first time, a setting you've chosen counts as old, and one you've never touched
            // as older still (so a new Mac takes on your others' choices).
            let chosen = chosenKeys.contains(key)
            records[key] = .init(value: value, modified: first ? (chosen ? SyncFile.beginning : SyncFile.untouched) : now)
        }
        mine.settings = records
    }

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
        if syncs(.settings), let records = mine.settings { applySettings(records) }
    }

    /// Live keys in the newest order, then any it doesn't mention.
    private static func ordered(_ live: [String: Date], order: [String]?) -> [String] {
        // (Each once: a key listed twice used to give two bookmarks with the same identity.)
        var seen = Set<String>()
        var result = (order ?? []).filter { live[$0] != nil && seen.insert($0).inserted }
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

    private func applySettings(_ records: [String: SyncFile.Setting]) {
        for (key, record) in records where Self.syncedSettings.contains(key) {
            guard SyncFile.Setting.encode(UserDefaults.standard.object(forKey: key)) != record.value,
                  let value = record.value.decoded else { continue }
            UserDefaults.standard.set(value, forKey: key)
            // A shorter history limit chosen on another Mac takes effect here straight away (it
            // used to wait for the next hourly tidy).
            if key == Prefs.historyRetention { DispatchQueue.main.async { HistoryStore.all.forEach { $0.prune() } } }
        }
        settingsSeen = settingsNow()   // put in place by sync: not a change to send back
    }

    // MARK: Your Macs

    private func refreshDevices() {
        var list = others.map { id, entry in
            Device(id: id, name: entry.file.name.isEmpty ? "Mac" : entry.file.name, laptop: entry.file.laptop,
                   seen: entry.file.updated ?? entry.date, tabs: entry.file.tabs ?? [], isThisMac: false)
        }
        .sorted { $0.seen > $1.seen }
        list.insert(Device(id: deviceID, name: deviceName, laptop: Self.isLaptop, seen: lastSynced ?? Date(), tabs: [], isThisMac: true), at: 0)
        // Only when something changed (every round redrew the toolbar and the Sync window).
        if list.map(\.id) != devices.map(\.id) || zip(list, devices).contains(where: { a, b in
            a.name != b.name || a.tabs != b.tabs || abs(a.seen.timeIntervalSince(b.seen)) > 30 }) {
            devices = list
        }
        let newCounts = (BookmarkStore.shared.items.count, HistoryStore.shared.entries.count, list.count)
        if newCounts != counts { counts = newCounts }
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
    var settings: [String: Setting]?
    var tabs: [Tab]?

    /// "Older than anything": what a Mac already had before it first synced.
    static let beginning = Date(timeIntervalSince1970: 0)
    /// Older still: a setting never changed from Ufolio's own default.
    static let untouched = Date(timeIntervalSince1970: -1)
    /// Deletions are remembered for 90 days (a Mac away for longer may bring something back).
    static let keepDeletions: TimeInterval = 90 * 86_400

    /// Undoes the old launch bug: a time saved in milliseconds since 1970 was read back as seconds
    /// since 2001, so each launch moved it about a thousand times further on. Undone a step at a
    /// time until it's no longer in the future (one that started out "old" ends up in 2001, still
    /// older than any real change).
    static func repaired(_ date: Date, now: Date = Date()) -> Date {
        let limit = now.timeIntervalSince1970 + 2 * 86_400
        var t = date.timeIntervalSince1970
        var steps = 0
        while t > limit, t.isFinite, steps < 40 {
            t = (t - Date.timeIntervalBetween1970AndReferenceDate) / 1000
            steps += 1
        }
        return t > limit || !t.isFinite ? beginning : Date(timeIntervalSince1970: t)
    }

    /// This file with any time from the old launch bug brought back (see `repaired`).
    func repairingDates() -> SyncFile {
        let now = Date()
        func fix(_ d: Date) -> Date { Self.repaired(d, now: now) }
        var file = self
        file.updated = updated.map(fix)
        file.bookmarkOrderModified = bookmarkOrderModified.map(fix)
        file.historyCleared = historyCleared.map(fix)
        file.bookmarks = bookmarks?.mapValues { var r = $0; r.modified = fix(r.modified); return r }
        file.history = history?.mapValues { var r = $0; r.last = fix(r.last); r.deleted = r.deleted.map(fix); return r }
        file.settings = settings?.mapValues { var r = $0; r.modified = fix(r.modified); return r }
        return file
    }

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
