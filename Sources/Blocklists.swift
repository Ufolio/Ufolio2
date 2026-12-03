import SwiftUI

/// Extra block lists from HaGeZi (github.com/hagezi/dns-blocklists): one level of the main list,
/// chosen from a single dropdown, plus an optional pop-up ads list. They download in the
/// background, become Force Field rules, and refresh themselves every week. (They replace
/// Hushlist, which has been retired.)
enum HaGeZi {
    struct Level: Identifiable, Equatable {
        let id: String       // the list's file name on GitHub
        let name: String
        let detail: String
        var url: URL { URL(string: "https://raw.githubusercontent.com/hagezi/dns-blocklists/main/adblock/\(id).txt")! }
    }

    static let levels: [Level] = [
        Level(id: "light", name: "Light", detail: "Basic protection with almost no chance of breaking a site."),
        Level(id: "multi", name: "Normal", detail: "All-round protection: ads, tracking, metrics and malware. The best balance for most people."),
        Level(id: "pro", name: "Pro", detail: "Extended protection. Very rarely, a site may need Force Field switched off for it."),
        Level(id: "pro.plus", name: "Pro++", detail: "Maximum protection, for experienced users: more sites may need Force Field switched off."),
        Level(id: "ultimate", name: "Ultimate", detail: "Aggressive, strict blocking. Expect some sites to need Force Field switched off."),
    ]
    static let popupAds = Level(id: "popupads", name: "Pop-up Ads", detail: "Blocks pop-up and pop-under ad networks.")

    static func isHaGeZi(_ list: FilterList) -> Bool {
        list.sourceURL?.host == "raw.githubusercontent.com" && list.sourceURL?.path.hasPrefix("/hagezi/dns-blocklists/") == true
    }
    static func level(of list: FilterList) -> Level? { levels.first { $0.url == list.sourceURL } }

    /// The level you chose, remembered the moment you choose it: the dropdown shows it straight
    /// away (it used to wait for the list to download and be built, snapping back to None meanwhile).
    private static let chosenKey = "hagezi.level"
    static var chosenID: String { UserDefaults.standard.string(forKey: chosenKey) ?? "none" }

    /// Whether a HaGeZi list at this address is one you still want.
    static func isWanted(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url == popupAds.url { return UserDefaults.standard.bool(forKey: popupKey) }
        return levels.first { $0.url == url }?.id == chosenID
    }
    private static let popupKey = "hagezi.popupAds"

    /// The level chosen now (its list is added), or none.
    @MainActor static func choose(_ level: Level?) {
        UserDefaults.standard.set(level?.id ?? "none", forKey: chosenKey)
        let blocker = ContentBlocker.shared
        // Downloads still waiting for a level you've moved on from are dropped.
        blocker.cancelWaiting { url in levels.contains { $0.url == url } && !isWanted(url) }
        for list in blocker.lists where Self.level(of: list) != nil && Self.level(of: list) != level { blocker.remove(list) }
        if let level, !blocker.lists.contains(where: { $0.sourceURL == level.url }) {
            blocker.importFromWeb(level.url, name: "HaGeZi \(level.name)")
        }
    }

    /// Before this was remembered, the chosen level was whichever list was installed.
    @MainActor static func adoptInstalledChoice() {
        guard UserDefaults.standard.string(forKey: chosenKey) == nil else { return }
        let blocker = ContentBlocker.shared
        if let installed = blocker.lists.compactMap(level(of:)).first { UserDefaults.standard.set(installed.id, forKey: chosenKey) }
        if blocker.lists.contains(where: { $0.sourceURL == popupAds.url }) { UserDefaults.standard.set(true, forKey: popupKey) }
    }

    @MainActor static func setPopupAds(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: popupKey)
        let blocker = ContentBlocker.shared
        if on {
            if !blocker.lists.contains(where: { $0.sourceURL == popupAds.url }) { blocker.importFromWeb(popupAds.url, name: "HaGeZi Pop-Up Ads") }
        } else if let list = blocker.lists.first(where: { $0.sourceURL == popupAds.url }) {
            blocker.remove(list)
        }
    }

    /// Hushlist has been retired: a copy that used it moves to HaGeZi Normal (once).
    @MainActor static func retireHushlist() {
        let blocker = ContentBlocker.shared
        adoptInstalledChoice()
        guard let old = blocker.lists.first(where: { $0.sourceURL?.host == "hushlist.online" }) else { return }
        let wasOn = old.enabled
        blocker.remove(old)
        if wasOn { choose(levels[1]) }
    }
}

/// Settings › Force Field › Extra block list: one dropdown, with the rest folded away.
struct HaGeZiSection: View {
    @ObservedObject private var blocker = ContentBlocker.shared
    @State private var showMore = false
    @AppStorage("hagezi.level") private var chosen = "none"
    @AppStorage("hagezi.popupAds") private var popupWanted = false

    private var current: FilterList? { blocker.lists.first { HaGeZi.level(of: $0) != nil } }
    private var popup: FilterList? { blocker.lists.first { $0.sourceURL == HaGeZi.popupAds.url } }

    var body: some View {
        Section {
            LabeledContent {
                FluidPicker(selection: Binding(
                    get: { chosen },
                    set: { id in HaGeZi.choose(HaGeZi.levels.first { $0.id == id }) }),
                            options: [("none", "None")] + HaGeZi.levels.map { ($0.id, $0.name) })
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("HaGeZi block list")
                    HStack(spacing: 6) {
                        if settingUp { ProgressView().controlSize(.mini) }
                        Text(summary).font(.system(size: 11)).foregroundStyle(blocker.statusIsError && settingUp ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            DisclosureGroup(isExpanded: $showMore) {
                Toggle(isOn: Binding(get: { popupWanted }, set: { HaGeZi.setPopupAds($0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pop-up ads")
                        Text(HaGeZi.popupAds.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(FluidSwitchStyle())
                if let list = current ?? popup {
                    LabeledContent("Last updated") {
                        Text(list.updatedAt.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                    }
                }
            } label: {
                Text("More options").font(.system(size: 12.5))
            }
        } header: { SectionTitle("Extra block list") } footer: {
            Text("Lists by HaGeZi, downloaded from GitHub and kept up to date every week. Bigger lists block more but take a little longer to set up.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The chosen level isn't installed yet: it's downloading, waiting its turn, or failed.
    private var settingUp: Bool {
        guard let level = HaGeZi.levels.first(where: { $0.id == chosen }) else { return false }
        return current.flatMap(HaGeZi.level(of:)) != level
    }

    private var summary: String {
        guard let level = HaGeZi.levels.first(where: { $0.id == chosen }) else {
            return "Off. Force Field’s own protection is still on."
        }
        if settingUp {
            if blocker.statusIsError, let status = blocker.status { return status + " Choose it again to retry." }
            return blocker.downloadingURL == level.url || blocker.isWorking
                ? "Setting up HaGeZi \(level.name)… this can take a minute."
                : "Waiting to set up HaGeZi \(level.name)…"
        }
        return "\(level.detail) \(current?.ruleCount.formatted() ?? "0") rules."
    }
}
