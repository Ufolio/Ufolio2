import SwiftUI
import AppKit

@main
struct HushApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(Prefs.appearance) private var appearance = AppearanceMode.system.rawValue
    @AppStorage(Prefs.accent) private var accent = AccentChoice.system.rawValue
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @AppStorage(Prefs.theme) private var theme = "classic"

    init() {
        LaunchTimer.mark("app init")
        Prefs.register()
        // Before any window: if this version has failed to start twice, offer the previous one.
        Rollback.checkAtLaunch()
    }

    var body: some Scene {
        // ONE WINDOW: Hush has a single browser window with unlimited tabs.
        Window("Ufolio Browser", id: "browser") {
            BrowserWindow()
                .accentColor(AlienTheme.isActive(theme) ? AlienTheme.accent : AccentChoice(rawValue: accent)?.color)
                .transaction { if reduceMotion { $0.animation = nil } }
                .onAppear { AppearanceMode.apply(appearance) }
                .onChange(of: appearance) { _, mode in AppearanceMode.apply(mode) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
        // Shown at every launch: SwiftUI otherwise often didn't (the windows aren't restorable),
        // and the window waited for the fallback below.
        .defaultLaunchBehavior(.presented)
        .commands { HushCommands() }

        // Private Browsing windows (⇧⌘N): as many as you like, each forgetting everything when closed.
        WindowGroup("Stealth Mode", id: "private") {
            BrowserWindow(isPrivate: true)
                .accentColor(Color(red: 0.70, green: 0.60, blue: 1.0))
                .transaction { if reduceMotion { $0.animation = nil } }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)

        Window("History", id: "history") {
            HistoryWindowView()
        }
        .windowResizability(.contentSize)   // the History center stays the size it opens at

        // Settings is Hush's own window (SettingsWindow), which opens much faster than SwiftUI's.

    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        LaunchTimer.mark("will finish launching")
        // Only one Hush at a time: if another copy is already running, bring it forward and quit.
        if let id = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .filter { $0 != NSRunningApplication.current }
            if let running = others.first {
                running.activate(options: [.activateAllWindows])
                Rollback.launchWasDuplicate()
                exit(0)
            }
        }
        // After the one-copy check, so a second copy that only brings this one forward doesn't
        // touch the crash record.
        CrashLog.install()
        CrashLog.offerReportIfNeeded()
        // Hush has its own tabs; switch off macOS's window tabbing.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    /// Quitting cancels downloads that are still running, so ask first (as Safari does).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let running = Downloads.shared.activeCount
        if running > 0 {
            let alert = NSAlert()
            alert.messageText = running == 1 ? "A download is still in progress." : "\(running) downloads are still in progress."
            alert.informativeText = "If you quit now, \(running == 1 ? "it" : "they") will be cancelled."
            alert.addButton(withTitle: "Don’t Quit")
            alert.addButton(withTitle: "Quit")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        BrowserModel.appQuitting = true
        // Settings › Performance › Clear page cache when Ufolio quits: finish that first.
        guard Prefs.bool(Prefs.clearCacheOnQuit) else { return .terminateNow }
        PerformanceCenter.clearPageCache { sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        Rollback.launchSucceeded()   // quitting normally isn't a failed launch
        CrashLog.quittingNormally()
        // Write everything out before Hush exits (background saves might not finish otherwise).
        BrowserModel.all.allObjects.forEach { $0.saveSessionNow() }   // the last second of changes too
        BookmarkStore.all.forEach { $0.saveNow(waiting: true) }
        BlockStats.shared.save()
        PrivacyReport.shared.save(waiting: true)
        HistoryStore.all.forEach { $0.save(waiting: true) }
        RecentlyClosed.finishSaving()
    }

    /// Clicking Hush in the Dock with no window open brings one back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !BrowserModel.hasVisibleWindow { WindowOpener.ensureWindow() }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        LaunchTimer.mark("did finish launching")
        ForgetOnClose.start()   // sites left open at the last quit are cleared first
        UfolioSync.shared.start()
        // The Apps rail (docked sites) is gone: its saved settings go too.
        ["dockedSites", "dock.wide", "appsRail", "sync.kind.apps"].forEach { UserDefaults.standard.removeObject(forKey: $0) }
        defer { LaunchTimer.mark("did finish launching done") }
        // If Hush last quit with its window closed, show it again. With a single-window
        // scene this can only ever show the one window, never a second, so it needn't wait
        // for SwiftUI (it waited a full second, and every launch with it).
        DispatchQueue.main.async {
            if !BrowserModel.hasVisibleWindow { WindowOpener.ensureWindow() }
        }
        Lookalike.refreshKnown()   // ready before the first page loads
        AppearanceMode.apply(Prefs.string(Prefs.appearance))   // before any window shows
        LaunchSound.playIfWanted()   // the short "arrival" sound (Settings › Appearance)
        MyCard.refreshStatus()   // the Contacts permission, worked out in the background (it takes macOS a moment)
        DispatchQueue.global(qos: .background).asyncAfter(deadline: .now() + 30) { FaviconCache.pruneDisk() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) { PerformanceCenter.tidyDisk() }
        ContentBlocker.shared.prepare()
        MainActor.assumeIsolated { HaGeZi.retireHushlist() }   // Hushlist has been retired
        ContentBlocker.shared.startListUpdates()
        YouTubeAds.startUpdates()
        RemoteRules.shared.startUpdates()   // Force Field's rules pack from GitHub
        LivePack.shared.startUpdates()      // wording and switches from GitHub (see LivePack.swift)
        if BackdropStore.usesWallpaper { WallpaperPack.shared.startUpdates() }   // new NASA wallpapers
        AutoPictureInPicture.watchLeavingApp()   // a playing video floats while you're in another app
        ExtensionEvents.launch()
        PerformanceCenter.shared.start()
        Updater.shared.start()
        UpdateGate.shared.start()
        RemovedFeatures.cleanUp()
        #if SNAPSHOT
        Snapshotter.run()   // automated screenshots in test builds only; never in releases
        #endif
    }
}

struct HushCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    /// Redraws the menus when you change a shortcut in Settings › Keyboard.
    @AppStorage(Shortcuts.storageKey) private var shortcutOverrides = ""
    @FocusedValue(\.browserWindow) private var focusedWindow: BrowserWindowRef?
    private var browser: BrowserModel? { focusedWindow?.model ?? BrowserModel.frontmost }
    @ObservedObject private var bookmarks = BookmarkStore.shared
    @ObservedObject private var otherProfileBookmarks = BookmarkMenuSignal.shared
    @ObservedObject private var spaces = SpaceStore.shared
    @AppStorage(Prefs.showBookmarkBar) private var showBookmarkBar = true
    @AppStorage(Prefs.tabLayout) private var tabLayout = TabLayout.top.rawValue
    @AppStorage(Prefs.adBlockEnabled) private var adBlockEnabled = true
    @AppStorage(Prefs.appearance) private var appearance = AppearanceMode.system.rawValue

    private var menuBookmarks: [Bookmark] {
        _ = otherProfileBookmarks.tick
        return Array((browser?.bookmarks ?? bookmarks).items(in: nil).prefix(40))
    }

    var body: some Commands {
        // SwiftUI refuses to quit while one of its sheets is open, so Quit closes them first.
        // Help: where questions and reports go, and what's new (macOS's own item only said
        // "Help isn't available").
        CommandGroup(replacing: .help) {
            Button("Ufolio Help and Feedback") {
                NSWorkspace.shared.open(URL(string: "https://github.com/\(Updater.repo)/issues")!)
            }
            Button("Release Notes") { NSWorkspace.shared.open(URL(string: "https://ufoliobrowser.com/releases/")!) }
        }
        CommandGroup(replacing: .appTermination) {
            Button("Quit Ufolio Browser") { QuitHelper.quit() }
                .keyboardShortcut("q")
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { SettingsWindow.show() }
                .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                SettingsOpener.open(tab: .updates)
                Task { await Updater.shared.check(userInitiated: true) }
            }
            Button("Ufolio Sync…") { SyncWindow.show() }
        }

        CommandGroup(replacing: .newItem) {
            Button("New Tab") {
                WindowOpener.ensureWindow()
                browser?.newTab(focus: true)
            }
            .keyboardShortcut(Shortcuts.get(.newTab))
            Button("New Stealth Window") { openWindow(id: "private") }
                .keyboardShortcut(Shortcuts.get(.privateWindow))
            Button("Open Location…") { browser?.focusAddressBar() }
                .keyboardShortcut(Shortcuts.get(.openLocation))
            Button("Command Palette…") {
                WindowOpener.ensureWindow()
                browser?.paletteOpen.toggle()
            }
            .keyboardShortcut(Shortcuts.get(.commandPalette))
            Button("Search Tabs…") {
                WindowOpener.ensureWindow()
                guard let browser else { return }
                browser.palette.tabsOnly = true
                if browser.paletteOpen { browser.paletteOpen = false; DispatchQueue.main.async { browser.palette.tabsOnly = true; browser.paletteOpen = true } }
                else { browser.paletteOpen = true }
            }
            .keyboardShortcut(Shortcuts.get(.searchTabs))
        }

        Group {
        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find on Page…") { browser?.find.show() }
                .keyboardShortcut(Shortcuts.get(.find))
            Button("Find Next") { browser?.find.search(in: browser?.selectedTab?.webView) }
                .keyboardShortcut(Shortcuts.get(.findNext))
            Button("Find Previous") { browser?.find.search(in: browser?.selectedTab?.webView, backwards: true) }
                .keyboardShortcut(Shortcuts.get(.findPrevious))
        }

        CommandGroup(replacing: .printItem) {
            Button("Print…") { browser?.pageInFront?.printPage() }
                .keyboardShortcut(Shortcuts.get(.print))
        }

        CommandGroup(after: .pasteboard) {
            Button("Copy Clean Link") {
                guard let url = browser?.pageInFront?.url else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(CleanLinks.clean(url).absoluteString, forType: .string)
            }
            .keyboardShortcut(Shortcuts.get(.copyCleanLink))
        }

        CommandGroup(replacing: .saveItem) {
            Button("Close Tab") {
                // In Settings or History, ⌘W closes that window, not a tab in the browser behind it.
                if let key = NSApp.keyWindow, !BrowserModel.all.allObjects.contains(where: { $0.window === key }) {
                    key.performClose(nil)
                } else {
                    browser?.closeSelectedTab()
                }
            }
                .keyboardShortcut(Shortcuts.get(.closeTab))
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut(Shortcuts.get(.closeWindow))
            Divider()
            Button("Save Page As…") { browser?.pageInFront?.savePage() }
                .keyboardShortcut(Shortcuts.get(.savePage))
            Button("Send to iPhone…") {
                if let b = browser, let tab = b.selectedTab, let url = tab.url { Beam.show(url, title: tab.displayTitle, in: b.window) }
            }
            // (Not greyed out by the page: the menu bar isn't told when a page finishes loading, so
            // it could stay greyed out on a loaded page. On a blank tab it simply does nothing.)
            .disabled(browser?.isPrivate == true)
        }

        CommandGroup(before: .toolbar) {
            Button("Reload Page") { browser?.pageInFront?.reload() }
                .keyboardShortcut(Shortcuts.get(.reload))
            Divider()
            Button("Zoom In") { browser?.pageInFront?.zoom(by: 0.1) }
                .keyboardShortcut(Shortcuts.get(.zoomIn))
            Button("Zoom Out") { browser?.pageInFront?.zoom(by: -0.1) }
                .keyboardShortcut(Shortcuts.get(.zoomOut))
            Button("Actual Size") { browser?.pageInFront?.resetZoom() }
                .keyboardShortcut(Shortcuts.get(.actualSize))
            Divider()
            // One label that's always right (the sidebar's open state isn't something menus watch).
            Button("Show or Hide Sidebar") { browser?.sidebarOpen.toggle() }
                .keyboardShortcut(Shortcuts.get(.sidebar))
            Button(browser?.splitPair != nil ? "Close Split View" : "Split View") {
                guard let model = browser else { return }
                if model.splitPair != nil { model.closeSplit(keeping: model.selectedID) } else { model.openSplit() }
            }
            .keyboardShortcut(Shortcuts.get(.splitView))
            Button("Compact Mode") { CompactMode.toggle() }
                .keyboardShortcut(Shortcuts.get(.compactMode))
            // Labels that are always right: menus aren't told when a single tab changes, so a
            // "Mute"/"Unmute" style label could show the wrong one until you switched tabs.
            Button("Show or Leave Reader") { browser?.selectedTab?.toggleReader() }
                .keyboardShortcut(Shortcuts.get(.reader))
            Button("Picture in Picture") {
                if let view = browser?.pageInFront?.webView { WebKitExtras.togglePictureInPicture(view) }
            }
            .keyboardShortcut(Shortcuts.get(.pictureInPicture))
            Button("Translate Page") {
                guard let tab = browser?.selectedTab else { return }
                if tab.translation == .translated { PageTranslator.shared.showOriginal(tab) } else { PageTranslator.shared.translate(tab) }
            }
            .keyboardShortcut(Shortcuts.get(.translate))
            Divider()
            Toggle("Show Bookmarks Bar", isOn: $showBookmarkBar)
                .keyboardShortcut(Shortcuts.get(.bookmarksBar))
            Toggle("Show Tabs Down the Side", isOn: Binding(
                get: { tabLayout == TabLayout.side.rawValue },
                set: { tabLayout = ($0 ? TabLayout.side : TabLayout.top).rawValue }))
            Toggle("Block Ads", isOn: $adBlockEnabled)
            Picker("Appearance", selection: Binding(get: { appearance },
                                                    set: { appearance = $0; AppearanceMode.apply($0) })) {
                ForEach(AppearanceMode.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Divider()
        }

        CommandMenu("Tab") {
            Button("Mute or Unmute Tab") { browser?.selectedTab?.toggleMute() }
                .keyboardShortcut(Shortcuts.get(.muteTab))
            Button("Pin or Unpin Tab") {
                if let model = browser, let tab = model.selectedTab { model.togglePin(tab) }
            }
            Divider()
            Button("Next Orbit") { browser?.switchSpace(by: 1) }
                .keyboardShortcut(Shortcuts.get(.nextSpace))
                .disabled(browser?.isPrivate != false)
            Button("Previous Orbit") { browser?.switchSpace(by: -1) }
                .keyboardShortcut(Shortcuts.get(.previousSpace))
                .disabled(browser?.isPrivate != false)
            ForEach(Array(spaces.spaces.prefix(9).enumerated()), id: \.element.id) { index, space in
                Button("Show \(space.name)") { browser?.switchSpace(to: space.id) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .control)
                    .disabled(browser?.isPrivate != false)
            }
        }
        }

        CommandMenu("History") {
            Button("Show All History") { openWindow(id: "history") }
                .keyboardShortcut(Shortcuts.get(.history))
            Divider()
            Button("Reopen Closed Tab") { browser?.reopenClosedTab() }
                .keyboardShortcut(Shortcuts.get(.reopenTab))
            Divider()
            Button("Back") { browser?.pageInFront?.goBack() }
                .keyboardShortcut(Shortcuts.get(.back))
            Button("Forward") { browser?.pageInFront?.goForward() }
                .keyboardShortcut(Shortcuts.get(.forward))
            Divider()
            Button("Show Next Tab") { browser?.selectAdjacentTab(1) }
                .keyboardShortcut(Shortcuts.get(.nextTab))
            Button("Show Previous Tab") { browser?.selectAdjacentTab(-1) }
                .keyboardShortcut(Shortcuts.get(.previousTab))
            // The keys every other browser uses too: ⌃Tab / ⌃⇧Tab to cycle, ⌘1–⌘8 for that
            // tab and ⌘9 for the last.
            Button("Next Tab") { browser?.selectAdjacentTab(1) }
                .keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Tab") { browser?.selectAdjacentTab(-1) }
                .keyboardShortcut(.tab, modifiers: [.control, .shift])
            Menu("Go to Tab") {
                ForEach(1..<9) { number in
                    Button("Tab \(number)") { browser?.selectTab(number: number) }
                        .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                }
                Button("Last Tab") { browser?.selectTab(number: 0) }
                    .keyboardShortcut("9", modifiers: .command)
            }
        }

        CommandMenu("Bookmarks") {
            Button("Bookmark This Page") { browser?.toggleBookmarkForSelectedTab() }
                .keyboardShortcut(Shortcuts.get(.bookmark))
            // The window's own profile's bookmarks (it checked the default profile's to decide
            // whether to show any). The first 40 not in a folder: macOS rebuilds the whole menu bar
            // whenever bookmarks change, and listing thousands made that a noticeable pause.
            if !menuBookmarks.isEmpty {
                Divider()
                ForEach(menuBookmarks) { bookmark in
                    Button(bookmark.title) { browser?.open(bookmark.url) }
                }
            }
        }
    }
}

/// A window last used on a display that's no longer connected came back off-screen, invisible.
enum WindowPlacement {
    static func keepOnScreen(_ window: NSWindow) {
        let frame = window.frame
        // Enough of it on some screen to grab: leave it where it is.
        if NSScreen.screens.contains(where: { $0.visibleFrame.intersection(frame).width > 100 && $0.visibleFrame.intersection(frame).height > 60 }) {
            return
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let size = NSSize(width: min(frame.width, area.width), height: min(frame.height, area.height))
        window.setFrame(NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                               width: size.width, height: size.height), display: true)
    }
}

enum QuitHelper {
    static let closeSheets = Notification.Name("HushCloseSheets")

    static func quit() {
        let hasSheet = NSApp.windows.contains { !$0.sheets.isEmpty }
        guard hasSheet else { NSApp.terminate(nil); return }
        NotificationCenter.default.post(name: closeSheets, object: nil)
        for window in NSApp.windows {
            for sheet in window.sheets { window.endSheet(sheet) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { NSApp.terminate(nil) }
    }
}

enum WindowOpener {
    /// Shows the browser window, bringing it back if it was closed. There is only ever one.
    static func ensureWindow() {
        LaunchTimer.mark("ensure window")
        if BrowserModel.hasVisibleWindow {
            BrowserModel.frontmost?.window?.makeKeyAndOrderFront(nil)
            return
        }
        // Only minimised ones: the Dock brings one back, as in every Mac app.
        if let minimised = BrowserModel.all.allObjects.compactMap(\.window).first(where: \.isMiniaturized) {
            minimised.deminiaturize(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // SwiftUI lists the single window in the Window menu; choosing it reopens that window.
        let items = NSApp.mainMenu?.items.flatMap { $0.submenu?.items ?? [] } ?? []
        if let item = items.first(where: { $0.title == "Ufolio Browser" && $0.action != nil }), let menu = item.menu {
            menu.performActionForItem(at: menu.index(of: item))
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}


/// Hush's Settings window. SwiftUI's built-in Settings window took most of a second to appear
/// every time; this one is built when you first open it and then kept ready, so it reopens
/// instantly. If the Mac runs short of memory it's let go (see PerformanceCenter).
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?
    /// The Settings window, if it's been made (for testing).
    static var current: NSWindow? { window }

    /// Whether the window's contents are live. A closed Settings window would otherwise keep
    /// redrawing in the background whenever ads are blocked, stats change or memory is measured.
    final class Presence: ObservableObject { @Published var live = true }
    static let presence = Presence()
    private static var closeObserver: NSObjectProtocol?
    private static var idleRelease: DispatchWorkItem?

    static func show() {
        let w = window ?? make()
        window = w
        idleRelease?.cancel()
        if !presence.live { presence.live = true }
        if !w.isVisible { centre(w) }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// Opens in the middle of your Ufolio window (or the screen), not wherever it was last left:
    /// it used to come up at the far right.
    private static func centre(_ w: NSWindow) {
        w.layoutIfNeeded()
        let size = w.frame.size
        // The window you were using (a Stealth one too), so it opens where you are.
        let front = NSApp.keyWindow.flatMap { key in BrowserModel.all.allObjects.first { $0.window === key }?.window }
            ?? BrowserModel.frontmostNormal?.window ?? NSApp.mainWindow
        let anchor = front?.frame
            ?? (NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900))
        var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.midY - size.height / 2)
        if let screen = (front?.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
            origin.y = min(max(origin.y, screen.minY), screen.maxY - size.height)
        }
        w.setFrameOrigin(origin)
    }

    /// Lets go of the window (when memory is short), unless it's open.
    static func releaseNow() {
        // (Minimised counts as open: it used to be emptied in the Dock, and a second one opened.)
        guard let w = window, !w.isVisible, !w.isMiniaturized else { return }
        w.contentViewController = nil
        window = nil
        // The old window's close-watcher goes too (a new one is made with the next window).
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = nil
        idleRelease?.cancel()
    }

    private static func make() -> NSWindow {
        let controller = NSHostingController(rootView: SettingsRoot())
        controller.sceneBridgingOptions = []   // Settings draws its own title bar and search
        let w = NSWindow(contentViewController: controller)
        w.title = "Settings"
        // A see-through title bar over the sidebar and page, as tall as a toolbar's, so the
        // close/minimise/zoom buttons sit in the middle of it (and it still drags the window).
        let toolbar = NSToolbar(identifier: "settings")
        w.toolbar = toolbar
        w.toolbarStyle = .unified
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.titlebarSeparatorStyle = .none
        w.identifier = NSUserInterfaceItemIdentifier("settings")
        w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        UserDefaults.standard.removeObject(forKey: "NSWindow Frame HushSettings")   // the old remembered place
        WindowPlacement.keepOnScreen(w)
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
            MainActor.assumeIsolated {
                // Reopening within half a minute is instant; after that the contents are put away.
                let work = DispatchWorkItem { if !(window?.isVisible ?? false) { presence.live = false } }
                idleRelease?.cancel()
                idleRelease = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
            }
        }
        return w
    }
}

private struct SettingsRoot: View {
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    /// Applied from here too: with the browser window closed, changing it in Settings did nothing.
    @AppStorage(Prefs.appearance) private var appearance = AppearanceMode.system.rawValue
    @ObservedObject private var presence = SettingsWindow.presence
    var body: some View {
        if presence.live {
            SettingsView()
                .hushDialogs(DialogHost.settings)
                .transaction { if reduceMotion { $0.animation = nil } }
                .onChange(of: appearance) { _, mode in AppearanceMode.apply(mode) }
        } else {
            Color.clear
        }
    }
}
