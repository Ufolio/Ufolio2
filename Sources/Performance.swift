import AppKit
import WebKit
import IOKit.ps
import Darwin

/// How Hush balances speed against battery life.
enum PowerMode: String, CaseIterable, Identifiable {
    case automatic, performance, balanced, batterySaver, eco
    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .performance: return "Performance"
        case .balanced: return "Balanced"
        case .batterySaver: return "Battery Saver"
        case .eco: return "Eco"
        }
    }

    var detail: String {
        switch self {
        case .automatic: return "Balanced when plugged in, Battery Saver on battery."
        case .performance: return "Smoothest scrolling and the quickest page loads."
        case .balanced: return "Fast and efficient. Ufolio’s everyday setting."
        case .batterySaver: return "Longer battery life and a cooler, quieter Mac."
        case .eco: return "Uses the least energy and data, for a smaller carbon footprint."
        }
    }

    var symbol: String {
        switch self {
        case .automatic: return "wand.and.stars"
        case .performance: return "hare.fill"
        case .balanced: return "gauge.with.dots.needle.50percent"
        case .batterySaver: return "battery.100percent.bolt"
        case .eco: return "leaf.fill"
        }
    }

    var colors: [Color] {
        switch self {
        case .automatic: return [Color(red: 0.58, green: 0.44, blue: 1.0), Color(red: 0.38, green: 0.26, blue: 0.86)]
        case .performance: return [Color(red: 1.0, green: 0.45, blue: 0.35), Color(red: 0.90, green: 0.25, blue: 0.30)]
        case .balanced: return [Color(red: 0.30, green: 0.60, blue: 1.0), Color(red: 0.15, green: 0.40, blue: 0.95)]
        case .batterySaver: return [Color(red: 1.0, green: 0.75, blue: 0.2), Color(red: 0.95, green: 0.55, blue: 0.1)]
        case .eco: return [Color(red: 0.30, green: 0.78, blue: 0.45), Color(red: 0.15, green: 0.58, blue: 0.30)]
        }
    }
}

import SwiftUI

/// Applies the power mode, watches the battery, Low Power Mode and memory pressure, and
/// measures how much memory Hush and its tabs use.
final class PerformanceCenter: ObservableObject {
    /// How much memory the Mac has. Asked once: it never changes while Ufolio runs, and the question
    /// (a call into the system) was asked again on every tab switch.
    static let installedMemory = ProcessInfo.processInfo.physicalMemory
    static let shared = PerformanceCenter()

    /// The mode in effect right now (Automatic resolved to Balanced or Power Saver).
    @Published private(set) var effectiveMode: PowerMode = .balanced {
        didSet { if effectiveMode != oldValue { BrowserTab.applyLivePreferences() } }   // open tabs too
    }
    @Published private(set) var onBattery = false
    @Published private(set) var lowPowerMode = false
    /// Automatic Power Mode: when a tab genuinely needs more (it's heavy, or playing video or
    /// sound, or using the camera), Ufolio lets it have the memory, then drops back to its
    /// low-memory default a few minutes after. nil = not active.
    @Published private(set) var powerBoost: PowerBoost?

    struct PowerBoost: Equatable {
        let reason: String
        let limit: UInt64
    }

    private var pressureSource: DispatchSourceMemoryPressure?
    private var timer: Timer?
    private var defaultsObserver: NSObjectProtocol?

    private init() {}

    var chosenMode: PowerMode { PowerMode(rawValue: Prefs.string(Prefs.powerMode)) ?? .automatic }
    /// Battery Saver and Eco both go easy on the Mac.
    var isPowerSaving: Bool { effectiveMode == .batterySaver || effectiveMode == .eco }
    var isEco: Bool { effectiveMode == .eco }

    /// Eco stops all autoplay; otherwise your Privacy & Security choice applies.
    var autoplayMediaTypes: WKAudiovisualMediaTypes { isEco ? .all : AutoplayPolicy.current.mediaTypes }

    /// Whether tabs you switch away from have their sound and video paused.
    var pausesBackgroundMedia: Bool { isEco || Prefs.bool(Prefs.pauseBackgroundMedia) }

    /// Starts watching. Called once at launch.
    func start() {
        refresh()
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.resolve() != self.effectiveMode else { return }
            self.refresh()
        }
        // Plugging in or unplugging: checked twice a minute (cheap) rather than hooking IOKit run loops.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refresh()
            self?.keepWithinMemoryLimit()
            CookieCleaner.runIfDue()
            self?.checkHeavyPages()
            // The disk is checked every half hour too, not only after launch, so the cache
            // can't grow large during a long session.
            if let self, Date().timeIntervalSince(self.lastDiskTidy) > 1_800 {
                self.lastDiskTidy = Date()
                Self.tidyDisk()
            }
        }
        timer?.tolerance = 10

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            self?.relieveMemory(critical: source?.data.contains(.critical) == true, from: "event")
        }
        source.resume()
        pressureSource = source
        // macOS tells only a few apps, its own choice, when memory runs short, so the event above
        // can't be counted on: the system's pressure level is also read every 10 seconds.
        pressureTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.checkSystemPressure()
        }
        pressureTimer?.tolerance = 3
    }

    private var pressureTimer: Timer?
    private var lastRelief = Date.distantPast
    private var lastPressureLevel: Int32 = 1

    /// 1 normal, 2 warning, 4 critical: readable without special rights.
    private static func systemPressureLevel() -> Int32 {
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 ? level : 1
    }

    /// Acts when the level rises, and again every 2 minutes while it stays high.
    private func checkSystemPressure() {
        let level = Self.systemPressureLevel()
        defer { lastPressureLevel = level }
        guard level >= 2 else { return }
        if level > lastPressureLevel || Date().timeIntervalSince(lastRelief) > 120 {
            relieveMemory(critical: level >= 4, from: "level \(level)")
        }
    }

    private func relieveMemory(critical: Bool, from trigger: String) {
        lastRelief = Date()
        // Pictures kept in memory can always be fetched again, and so can cached page processes.
        // Site icons only when critical: they're small (24 MB at most), and clearing them at every
        // warning brought back letter tiles flashing in place of icons.
        Task { if critical { await FaviconCache.shared.purgeMemory() }; await RemoteImages.shared.purgeMemory() }
        // An early warning is the Mac tidying up, not short: only the pictures above go. What makes
        // Ufolio quick (pages kept for Back, pages loaded ahead, warm processes) stays until the
        // Mac is critically short.
        guard critical else { return }
        Speed.releaseCachedProcesses()
        Preloader.discard()
        for model in BrowserModel.all.allObjects {
            model.tabs.forEach { $0.dropParkedPages(); if $0 !== model.selectedTab { $0.releaseDecodedPictures() } }
        }
        MainActor.assumeIsolated {
            CacheWarmer.stop()                   // no pages loaded ahead while memory is short
            SettingsWindow.releaseNow()          // rebuilt next time you open Settings
            BackdropStore.shared.releaseIfHidden() // the start page's picture, decoded again when one opens
        }
        #if UFOLIO_TESTS
        FileHandle.standardError.write("pressure: \(trigger) \(critical ? "critical" : "warning"), auto-free \(Prefs.bool(Prefs.freeMemoryAutomatically))\n".data(using: .utf8)!)
        #endif
        // Tabs sleep only when the Mac is critically short (or Memory Saver is on): putting them to
        // sleep at the first warning meant switching back to one showed a grey page reloading.
        guard Prefs.bool(Prefs.freeMemoryAutomatically), critical else { return }
        sleepBackgroundTabs(idleFor: 300, keepRecent: 6)   // the Mac itself critically short: still your last 6 stay
    }

    private func refresh() {
        let battery = Self.isOnBattery()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if battery != onBattery { onBattery = battery }
        if lowPower != lowPowerMode { lowPowerMode = lowPower }
        let mode = resolve()
        if mode != effectiveMode { effectiveMode = mode }
    }

    /// Uses the battery state from the last check (refreshed every 30 seconds), so settings
    /// changes don't each ask IOKit again.
    private func resolve() -> PowerMode {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        switch chosenMode {
        case .automatic: return (onBattery || lowPower) ? .batterySaver : .balanced
        // Low Power Mode is the Mac asking every app to go easy: Performance steps down to Balanced.
        case .performance: return lowPower ? .balanced : .performance
        default: return chosenMode
        }
    }

    private static func isOnBattery() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return (type as String) == kIOPSBatteryPowerValue
    }

    // MARK: Tab Sleep

    /// Minutes before an inactive tab sleeps (0 = never). Your choice holds in every power mode:
    /// tabs being there, ready, matters more than the little a sleeping tab saves.
    var sleepMinutes: Double { max(0, Prefs.double(Prefs.tabSleepMinutes)) }

    /// Puts background tabs to sleep, skipping ones playing media or using the camera or microphone.
    func sleepBackgroundTabs(idleFor seconds: TimeInterval, keepRecent: Int = BrowserModel.keptAwake) {
        for model in BrowserModel.all.allObjects {
            model.sleepBackgroundTabs(idleFor: seconds, keepRecent: keepRecent)
        }
    }

    // MARK: Disk tidying

    /// Keeps what websites cache on disk in check, the way other browsers do. WebKit lets its
    /// caches grow to several gigabytes on a big disk, and Ufolio never trimmed them, so they
    /// just kept growing. Checked at launch in the background: past the limits, the caches are
    /// cleared (sites simply download what they need again). Sign-ins and site settings stay.
    private var lastDiskTidy = Date()

    /// Clears the page cache (as Ufolio quits, when Settings › Performance says so), waiting
    /// at most two seconds. Sign-ins, cookies and site storage stay.
    static func clearPageCache(then done: @escaping () -> Void) {
        URLCache.shared.removeAllCachedResponses()
        let stores = SpaceStore.shared.allDataStores
        var remaining = stores.count
        var finished = false
        let finish = { if !finished { finished = true; done() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: finish)
        guard remaining > 0 else { finish(); return }
        for store in stores {
            store.removeData(ofTypes: [WKWebsiteDataTypeDiskCache], modifiedSince: .distantPast) {
                remaining -= 1
                if remaining == 0 { finish() }
            }
        }
    }

    static func tidyDisk() {
        DispatchQueue.global(qos: .background).async {
            let fm = FileManager.default
            let id = Bundle.main.bundleIdentifier ?? "com.danxharvard.hushbrowser"
            let library = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library")
            func size(_ url: URL) -> Int {
                guard let walker = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
                var total = 0
                for case let file as URL in walker {
                    total += (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0
                }
                return total
            }
            let caches = size(library.appendingPathComponent("Caches/\(id)"))
            let siteData = size(library.appendingPathComponent("WebKit/\(id)"))
            // Update downloads that were never installed (a newer one replaced them).
            let temp = fm.temporaryDirectory
            for folder in (try? fm.contentsOfDirectory(at: temp, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where folder.lastPathComponent.hasPrefix("hush-update-") || folder.lastPathComponent.hasPrefix("hush-ext-") {
                let modified = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                if Date().timeIntervalSince(modified) > 86_400 { try? fm.removeItem(at: folder) }
            }
            // Kept small, like Safari: the page cache is cleared past 100 MB, and sites' own
            // offline caches past 400 MB. Sign-ins and cookies are never touched.
            var types: Set<String> = []
            if caches > 100_000_000 { types.insert(WKWebsiteDataTypeDiskCache) }
            if siteData > 400_000_000 { types.formUnion([WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeFetchCache]) }
            guard !types.isEmpty else { return }
            DispatchQueue.main.async {
                for store in SpaceStore.shared.allDataStores {
                    store.removeData(ofTypes: types, modifiedSince: .distantPast) {}
                }
            }
        }
    }

    // MARK: Memory Saver

    static var memorySaverOn: Bool { Prefs.bool(Prefs.memorySaver) }

    /// The usual most memory Ufolio should use: your choice, or a quarter of this Mac's memory.
    static var baseMemoryLimit: UInt64 {
        let chosen = Prefs.double(Prefs.memoryLimitGB)
        if chosen > 0 { return UInt64(chosen * 1_073_741_824) }
        // Plenty: tabs ready and quick matter more than a small memory figure (2 GB at least,
        // 60% of the Mac's memory: about 9.6 GB on a 16 GB Mac; tunable through the live pack).
        return baseAutomaticLimit
    }
    static var baseAutomaticLimit: UInt64 {
        let percent = UInt64(Live.number("memory.limitPercent", 60, min: 20, max: 80))
        return max(2 * 1_073_741_824, PerformanceCenter.installedMemory * percent / 100)
    }
    /// The most Ufolio may use while a heavy page, video or call needs it: 70% of the Mac's memory.
    static var boostCeiling: UInt64 {
        PerformanceCenter.installedMemory * UInt64(Live.number("memory.boostPercent", 70, min: 30, max: 85)) / 100
    }

    /// The limit right now: higher while Power Mode is on.
    static var memoryLimit: UInt64 { shared.powerBoost?.limit ?? baseMemoryLimit }

    // MARK: Power Mode

    /// A tab using more than this is "heavy" (a big web app, a map, a 4K video…).
    static var heavyTabBytes: UInt64 { UInt64(Live.number("heavyPage.megabytes", 250, min: 100, max: 2_000)) * 1_048_576 }
    /// How long after the heavy work stops before Ufolio drops back to its usual limit.
    private static let powerCooldown: TimeInterval = 180
    private var lastNeededPower = Date.distantPast
    private var recentlyHeavy: [UUID: Date] = [:]

    /// Works out whether any tab needs more right now, and raises or lowers the limit to suit.
    func evaluatePowerMode(_ usage: Usage? = nil) {
        guard Prefs.bool(Prefs.autoPowerMode) else { if powerBoost != nil { powerBoost = nil }; return }
        let usage = usage ?? measure()
        let bytesByTab = Dictionary(usage.tabs.map { ($0.id, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        var reason: String?
        for model in BrowserModel.all.allObjects {
            for tab in model.tabs where !tab.isAsleep {
                let bytes = bytesByTab[tab.id] ?? 0   // (was a search through every tab, for every tab)
                if bytes >= Self.heavyTabBytes { recentlyHeavy[tab.id] = Date() }
                let inFront = tab === model.selectedTab
                let capturing = tab.webView.cameraCaptureState != .none || tab.webView.microphoneCaptureState != .none
                if capturing { reason = reason ?? "“\(tab.displayTitle)” is using the camera or microphone" }
                else if tab.isPlayingAudio { reason = reason ?? "“\(tab.displayTitle)” is playing" }
                else if inFront && bytes >= Self.heavyTabBytes { reason = reason ?? "“\(tab.displayTitle)” is a heavy page" }
            }
        }
        recentlyHeavy = recentlyHeavy.filter { Date().timeIntervalSince($0.value) < Self.powerCooldown }
        if reason != nil { lastNeededPower = Date() }
        let stillCooling = Date().timeIntervalSince(lastNeededPower) < Self.powerCooldown
        guard reason != nil || (stillCooling && powerBoost != nil) else {
            if powerBoost != nil { powerBoost = nil }
            return
        }
        let base = Self.baseMemoryLimit
        // Up to 60% more, but never more than the boost ceiling (and never below the usual).
        let boosted = max(base, min(base + base * 3 / 5, Self.boostCeiling))
        let next = PowerBoost(reason: reason ?? powerBoost?.reason ?? "A heavy page", limit: boosted)
        if next != powerBoost { powerBoost = next }
    }

    /// Heavy tabs you used in the last few minutes are kept awake while Power Mode is on.
    func isProtectedHeavy(_ tab: BrowserTab) -> Bool {
        powerBoost != nil && recentlyHeavy[tab.id] != nil && Date().timeIntervalSince(tab.lastActive) < Self.powerCooldown
    }

    /// Called when you switch tabs: a moment later, check whether the new tab needs more.
    func tabSwitched() {
        powerCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.evaluatePowerMode() }
        powerCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }
    private var powerCheck: DispatchWorkItem?

    /// When Hush is over its limit, the tabs you used least recently go to sleep, never the one
    /// you're looking at, either side of Split View, or tabs playing sound or using the camera.
    // MARK: Heavy page warning

    /// Processor time used by each page process at the last check, and how many checks in a row
    /// it has been busy. A page is "heavy" after three busy checks (about 90 seconds of over 60%
    /// of a core), so short bursts (a page loading, a video starting) never set it off.
    private var cpuSeen: [pid_t: (time: UInt64, at: Date)] = [:]
    private var busyChecks: [pid_t: Int] = [:]
    private static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    func checkHeavyPages() {
        var tabsByProcess: [pid_t: [BrowserTab]] = [:]
        for model in BrowserModel.all.allObjects {
            for tab in model.tabs where !tab.isAsleep && !tab.isPagePaused {
                let pid = Self.processID(of: tab.webView, "_webProcessIdentifier")
                if pid > 0 { tabsByProcess[pid, default: []].append(tab) }
            }
        }
        let now = Date()
        var seenNow: [pid_t: (time: UInt64, at: Date)] = [:]
        for (pid, tabs) in tabsByProcess {
            var info = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
            } == 0
            guard ok else { continue }
            let total = info.ri_user_time + info.ri_system_time
            seenNow[pid] = (total, now)
            guard let before = cpuSeen[pid], total >= before.time else { continue }
            let seconds = now.timeIntervalSince(before.at)
            let busy = seconds > 5 ? (Double(total - before.time) * Self.timebase / 1e9) / seconds : 0
            let count = busy > 0.6 ? (busyChecks[pid] ?? 0) + 1 : 0
            busyChecks[pid] = count
            for tab in tabs {
                // Music, calls and video are expected work (a muted or silent video, like Twitch's
                // autoplay, used to bring up the warning on video sites).
                let heavy = count >= 3 && !tab.heavyDismissed && !tab.isPlayingAudio && !tab.canPictureInPicture
                if tab.isHeavy != heavy { tab.isHeavy = heavy }
            }
        }
        cpuSeen = seenNow
        busyChecks = busyChecks.filter { seenNow[$0.key] != nil }
    }

    /// Tabs using 250 MB or more at the last measure (every 30 seconds): they sleep sooner when idle.
    private(set) var heavyTabIDs: Set<UUID> = []

    /// Free Up Memory: what quitting and reopening Ufolio would free, with every tab kept where it
    /// is. Every tab but the one in front (and anything playing or on a call) sleeps, and caches go.
    func freeUpMemory() {
        relieveMemory(critical: true, from: "free up")
        sleepBackgroundTabs(idleFor: 0, keepRecent: 0)
    }

    /// Each page's size soon after it loaded, to tell when one has grown a lot since.
    private var baselines: [UUID: (url: URL, bytes: UInt64)] = [:]

    /// Pages left alone in the background that have grown far past their size when loaded (a web
    /// app running for hours, a feed scrolled a long way) get a fresh copy of themselves, one at a
    /// time and only while you're away from the Mac: what reopening Ufolio does, without closing.
    private func refreshGrownTabs(_ usage: Usage) {
        guard Live.number("memory.refreshGrownTabs", 1, min: 0, max: 1) > 0 else { baselines = [:]; return }
        let away = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
        let now = Date()
        let floor: UInt64 = 150 * 1_048_576
        var seen = Set<UUID>()
        var target: BrowserTab?
        for entry in usage.tabs {
            guard let tab = entry.tab, !entry.isAsleep, let url = tab.url else { continue }
            seen.insert(entry.id)
            guard !tab.isLoading else { continue }
            guard let base = baselines[entry.id], base.url == url else {
                baselines[entry.id] = (url, entry.bytes)
                continue
            }
            let start = max(base.bytes, floor)
            guard target == nil, entry.bytes >= max(start * 2, start + 400 * 1_048_576),
                  away > 180, !entry.isSelected, now.timeIntervalSince(tab.lastActive) > 600,
                  !tab.isPlayingAudio, !WebKitExtras.isPictureInPictureActive(tab.webView),
                  tab.webView.cameraCaptureState == .none, tab.webView.microphoneCaptureState == .none,
                  !(tab.model?.splitPair?.contains(tab.id) ?? false) else { continue }
            target = tab
        }
        baselines = baselines.filter { seen.contains($0.key) }
        if let target {
            baselines[target.id] = nil   // measured afresh once the new copy has loaded
            target.refreshQuietly()
        }
    }

    func keepWithinMemoryLimit() {
        let usage = measure()
        refreshGrownTabs(usage)
        heavyTabIDs = Set(usage.tabs.filter { entry in
            entry.bytes >= Self.heavyTabBytes && !entry.isAsleep && !(entry.tab.map(isProtectedHeavy) ?? true)
        }.map(\.id))
        evaluatePowerMode(usage)
        guard Self.memorySaverOn else { return }
        var over = Int64(usage.total) - Int64(Self.memoryLimit)
        guard over > 0 else { return }
        // Over the limit: first let go of what costs least to lose: closed pages' cached processes,
        // the page being loaded ahead, and the pages background tabs keep for an instant Back.
        // Only then do tabs go to sleep.
        Speed.releaseCachedProcesses()
        Preloader.discard()
        for model in BrowserModel.all.allObjects {
            let visibleSplit = model.splitPair.flatMap { $0.contains(model.selectedID) ? $0 : nil }
            for tab in model.tabs where tab !== model.selectedTab && tab.hasParkedPages && !(visibleSplit?.contains(tab.id) ?? false) {
                tab.dropParkedPages()
            }
        }
        let bytesByTab = Dictionary(usage.tabs.map { ($0.id, $0.bytes) }, uniquingKeysWith: { a, _ in a })
        var candidates: [(tab: BrowserTab, bytes: UInt64)] = []
        for model in BrowserModel.all.allObjects {
            let visibleSplit = model.splitPair.flatMap { $0.contains(model.selectedID) ? $0 : nil }
            let recent = model.recentTabIDs   // your recent tabs stay awake (switching back is instant)
            for tab in model.tabs where tab !== model.selectedTab && !tab.isAsleep && !tab.isLoading && !tab.isPlayingAudio
                && !WebKitExtras.isPictureInPictureActive(tab.webView)   // its floating video is still on screen
                && !(visibleSplit?.contains(tab.id) ?? false)
                && tab.webView.cameraCaptureState == .none && tab.webView.microphoneCaptureState == .none
                && !isProtectedHeavy(tab) && !recent.contains(tab.id) {
                candidates.append((tab, bytesByTab[tab.id] ?? 0))
            }
        }
        // The biggest, longest-idle tabs first: one sleeping web app frees more than five articles.
        let now = Date()
        func cost(_ c: (tab: BrowserTab, bytes: UInt64)) -> Double {
            now.timeIntervalSince(c.tab.lastActive) * (Double(c.bytes) / 1_048_576 + 50)
        }
        for candidate in candidates.sorted(by: { cost($0) > cost($1) }) where over > 0 {
            // Not a tab with something typed and not sent: that one is checked first and left awake.
            candidate.tab.sleepUnlessTyping()
            over -= Int64(candidate.bytes)
        }
    }

    // MARK: Web page settings

    /// Applies the power mode to a new web view's settings (WebKit's own feature switches,
    /// the same ones Safari's Develop menu exposes).
    func configure(_ preferences: WKPreferences) {
        let mode = effectiveMode
        // Up to 120 Hz on ProMotion displays instead of WebKit's usual 60.
        Self.setFeature("PreferPageRenderingUpdatesNear60FPSEnabled", mode != .performance, in: preferences)
        // Look up the addresses of links on a page before you click them, as Safari does
        // (it was only on in Performance mode).
        Self.setFeature("DNSPrefetchingEnabled", Speed.enabled ? !isPowerSaving : mode == .performance, in: preferences)
        // Pages may fetch what they say you'll open next (<link rel="prefetch">), ready in the cache.
        Self.setFeature("LinkPrefetchEnabled", Speed.enabled && !isPowerSaving, in: preferences)
        // Back and Forward show the page instantly from memory, as in Safari. (Memory Saver used
        // to switch this off, so Back reloaded the whole page; WebKit already drops these pages
        // by itself when memory runs short.)
        Self.setFeature("UsesBackForwardCache", Speed.enabled || !Self.memorySaverOn || mode == .performance, in: preferences)
        // 3D graphics on the energy-saving graphics chip, where a Mac has two.
        Self.setFeature("ForceWebGLUsesLowPower", isPowerSaving, in: preferences)
        // Background tabs' timers slow down further the longer they're hidden.
        Self.setFeature("HiddenPageDOMTimerThrottlingAutoIncreases", isPowerSaving, in: preferences)
    }

    private static let features: [String: NSObject] = {
        let selector = NSSelectorFromString("_features")
        guard WKPreferences.responds(to: selector),
              let list = WKPreferences.perform(selector)?.takeUnretainedValue() as? [NSObject] else { return [:] }
        var byKey: [String: NSObject] = [:]
        for feature in list where feature.responds(to: NSSelectorFromString("key")) {
            if let key = feature.value(forKey: "key") as? String { byKey[key] = feature }
        }
        return byKey
    }()

    private static func setFeature(_ key: String, _ enabled: Bool, in preferences: WKPreferences) {
        let selector = NSSelectorFromString("_setEnabled:forFeature:")
        guard let feature = features[key], preferences.responds(to: selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        unsafeBitCast(preferences.method(for: selector), to: Setter.self)(preferences, selector, enabled, feature)
    }

    // MARK: Memory

    struct TabUsage: Identifiable {
        let id: UUID
        let title: String
        let bytes: UInt64
        let isAsleep: Bool
        let isSelected: Bool
        weak var tab: BrowserTab?
    }

    struct Usage {
        var total: UInt64 = 0
        var tabCount = 0
        var asleepCount = 0
        var tabs: [TabUsage] = []
    }

    /// Memory used by Hush itself, its graphics process and each tab's web page.
    func measure() -> Usage {
        var usage = Usage()
        var counted = Set<pid_t>()
        // Each process is asked once (it used to be asked twice per tab, and again for every tab
        // sharing it).
        var footprints: [pid_t: UInt64] = [:]
        func footprint(_ pid: pid_t) -> UInt64 {
            guard pid > 0 else { return 0 }
            if let known = footprints[pid] { return known }
            let bytes = Self.footprint(of: pid) ?? 0
            footprints[pid] = bytes
            return bytes
        }
        func add(_ pid: pid_t) {
            guard pid > 0, !counted.contains(pid) else { return }
            counted.insert(pid)
            usage.total += footprint(pid)
        }
        add(getpid())
        // Tabs of the same site often share one web process. Each used to be credited with the
        // whole process, so sleeping one looked like it freed all of it: Memory Saver stopped too
        // early, and light tabs sharing a busy process counted as "heavy". Now each awake tab in a
        // process gets its share.
        var entries: [(tab: BrowserTab, pid: pid_t, selected: Bool)] = []
        var sharing: [pid_t: Int] = [:]
        for model in BrowserModel.all.allObjects {
            for tab in model.tabs {
                usage.tabCount += 1
                if tab.isAsleep { usage.asleepCount += 1 }
                let pid = tab.isAsleep ? 0 : Self.processID(of: tab.webView, "_webProcessIdentifier")
                if pid > 0 { sharing[pid, default: 0] += 1 }
                add(pid)
                if !tab.isAsleep { add(Self.processID(of: tab.webView, "_gpuProcessIdentifier")) }
                entries.append((tab, pid, model.selectedTab === tab))
            }
        }
        // Pages that aren't tabs still count: the link preview open over a page, and the page
        // being loaded ahead. They weren't counted, so Ufolio could go past its limit with them.
        for model in BrowserModel.all.allObjects {
            if let preview = model.preview, !preview.isAsleep {
                add(Self.processID(of: preview.webView, "_webProcessIdentifier"))
                add(Self.processID(of: preview.webView, "_gpuProcessIdentifier"))
            }
        }
        if let ahead = Preloader.view { add(Self.processID(of: ahead, "_webProcessIdentifier")) }
        // The network process each profile's pages share (only one that's running: asking for
        // its number doesn't start one).
        for store in SpaceStore.shared.allDataStores where Self.bool(store, "_networkProcessExists") {
            add(Self.processID(of: store, "_networkProcessIdentifier"))
        }
        for entry in entries {
            let share = entry.pid > 0 ? footprint(entry.pid) / UInt64(max(1, sharing[entry.pid] ?? 1)) : 0
            usage.tabs.append(TabUsage(id: entry.tab.id, title: entry.tab.displayTitle, bytes: share,
                                       isAsleep: entry.tab.isAsleep, isSelected: entry.selected, tab: entry.tab))
        }
        usage.tabs.sort { $0.bytes > $1.bytes }
        return usage
    }

    private static func processID(of object: NSObject, _ name: String) -> pid_t {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return 0 }
        typealias Getter = @convention(c) (AnyObject, Selector) -> pid_t
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }

    private static func bool(_ object: NSObject, _ name: String) -> Bool {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else { return false }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Getter.self)(object, selector)
    }

    private static func footprint(of pid: pid_t) -> UInt64? {
        guard pid > 0 else { return nil }
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// Downloads Hush Guard spared you in the last 30 days: a rough estimate, using an
    /// average of 20 KB per blocked ad or tracker request.
    var dataSavedThisMonth: UInt64 { UInt64(max(0, PrivacyReport.shared.summary.blocked)) * 20_000 }

    static func format(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)
    }
}
