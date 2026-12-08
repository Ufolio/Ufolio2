import Foundation

/// PushQuick (Ufolio's live pack): wording and on/off switches that can change without a new version.
///
/// `rules/live.json` on main holds:
/// - `version`: raised with every change (Ufolio only ever takes a newer pack).
/// - `text`: wording by key, e.g. `"notice.headStart.frequent": "We preloaded {site} because…"`.
///   `{name}` is filled in by Ufolio. A missing key (or one whose `{names}` don't match) keeps the
///   wording built into the app.
/// - `switches`: features that can be turned off remotely if one misbehaves. A missing switch
///   means on.
/// - `targeted`: switches for some copies only (a version range and/or channels), checked before
///   `switches`: e.g. Head Start off in 0.62.0 alone.
/// - `announcements`: a notice shown once to every copy it's meant for.
/// - `sites`: fixes for one site (and its subdomains): features off there, or another browser's
///   user agent for a site that turns Safari away.
/// - `lists`: extra tracking tags, sites protected from look-alikes, search suggestion addresses,
///   new installs' starter bookmarks and the sites warmed up for a new copy.
/// - `tuning`: numbers Ufolio runs by, each kept within safe limits built into the app.
///
/// Every field is optional, and older copies of Ufolio simply skip the ones they don't know.
/// The full list is in live/README.md.
///
/// Pushing a change to it runs .github/workflows/live.yml, which checks it, signs it with Ufolio's
/// update key and publishes it to the `live-pack` branch. Copies of Ufolio fetch it from there a
/// couple of minutes after launch and every 4 hours: one plain download, no identifiers. An
/// unsigned, altered or older pack is ignored, and with no pack at all the built-in wording and
/// switches are used, so nothing depends on being online.
/// Read from any thread; updated on the main thread.
final class LivePack: @unchecked Sendable {
    static let shared = LivePack()

    struct Pack: Codable {
        var version: Int
        var text: [String: String]?
        var switches: [String: Bool]?
        var targeted: [Targeted]?
        var announcements: [Announcement]?
        var sites: [String: SiteFix]?
        var lists: Lists?
        var tuning: [String: Double]?
    }

    /// Which copies something is for: from `minVersion` to `maxVersion` (both included, either
    /// left out) and/or only these channels ("stable", "beta", "experimental").
    struct Audience: Codable {
        var minVersion: String?
        var maxVersion: String?
        var channels: [String]?

        func includes(version: String, channel: String) -> Bool {
            if let min = minVersion, Updater.isNewer(min, than: version) { return false }
            if let max = maxVersion, Updater.isNewer(version, than: max) { return false }
            if let channels, !channels.isEmpty, !channels.contains(channel) { return false }
            return true
        }
    }

    struct Targeted: Codable {
        var `switch`: String
        var on: Bool
        var audience: Audience?
    }

    struct Announcement: Codable {
        /// Shown once per id: give a new announcement a new id.
        var id: String
        var title: String
        var detail: String
        /// An SF Symbol for its tile (a megaphone if left out).
        var symbol: String?
        /// "green", "amber" or "blue" (blue if left out).
        var color: String?
        /// Not shown after this day ("2026-12-31").
        var until: String?
        var audience: Audience?
    }

    struct SiteFix: Codable {
        /// Features off on this site: "headStart", "forceField", "adWall", "autoPiP", "tabPreviews".
        var off: [String]?
        /// "chrome" or "firefox": the site is told this is that browser (for sites that turn
        /// Safari away). Left out: Ufolio's usual Safari user agent.
        var userAgent: String?
    }

    struct Lists: Codable {
        /// More tracking tags for Clean Links to strip (added to the built-in ones).
        var trackingTags: [String]?
        /// More sites that look-alike addresses are checked against (added to your own sites).
        var protectedSites: [String]?
        /// Search suggestion addresses by engine ("google", "duckduckgo", "bing", "brave",
        /// "ecosia"), with {query} where the typed words go. https only.
        var suggestions: [String: String]?
        /// New installs' starter bookmarks (replace the built-in ones).
        var starterBookmarks: [Starter]?
        /// Sites a brand-new copy warms up during the setup guide (replace the built-in ones).
        var warmSites: [String]?
    }

    struct Starter: Codable {
        var title: String
        var url: String
    }

    private let lock = NSLock()
    private var current = Pack(version: 0)
    private(set) var pack: Pack {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
    private let signingPrefix = Data("ufolio-live\n".utf8)
    private var savedFile: URL { AppPaths.support.appendingPathComponent("live.json") }
    private var savedSignature: URL { AppPaths.support.appendingPathComponent("live.json.sig") }
    private var timer: Timer?
    private var checking = false

    static func url(_ file: String) -> URL {
        URL(string: "https://raw.githubusercontent.com/\(Updater.repo)/live-pack/\(file)")!
    }

    private init() {
        // A downloaded copy is checked again every launch: a file changed on disk isn't trusted.
        if let data = try? Data(contentsOf: savedFile),
           let sig = try? String(contentsOf: savedSignature, encoding: .utf8),
           isSigned(data, signature: sig),
           let saved = try? JSONDecoder().decode(Pack.self, from: data) {
            // A pack set aside for crashing Ufolio keeps only its number (see startUpdates).
            pack = saved.version == UserDefaults.standard.integer(forKey: Self.setAsideKey) ? Pack(version: saved.version) : saved
        }
    }

    /// Crash-loop guard: launches in a row that followed a crash while this pack was in use, and
    /// the pack set aside after two of them.
    private static let crashesKey = "pushQuick.crashesInARow"
    private static let setAsideKey = "pushQuick.setAsideVersion"

    // MARK: Reading

    /// The pack's wording for `key`, with `{name}` filled in from `values`, else `fallback` (the
    /// app's own wording). A pack text that leaves out one of the values, or names one Ufolio
    /// doesn't have, isn't used: a typo can't show "{site}" to anyone or drop the site's name.
    func text(_ key: String, _ fallback: String, _ values: [String: String] = [:]) -> String {
        guard let template = pack.text?[key], !template.isEmpty, template.count < 600 else { return fallback }
        // A name Ufolio doesn't fill in would show as "{name}": the built-in wording instead.
        // (Leaving one out is fine: "Installs itself soon" needn't give the date.)
        let named = Set(Self.placeholders(in: template))
        guard named.isSubset(of: Set(values.keys)) else { return fallback }
        var result = template
        for (name, value) in values { result = result.replacingOccurrences(of: "{\(name)}", with: value) }
        return result
    }

    /// Whether a feature is switched on (everything is, unless the pack says otherwise). A switch
    /// meant for this copy's version or channel comes first.
    func isOn(_ name: String) -> Bool {
        let pack = self.pack
        if let rule = pack.targeted?.first(where: { $0.switch == name && ($0.audience?.includes(version: Self.version, channel: Self.channel) ?? true) }) {
            return rule.on
        }
        return pack.switches?[name] ?? true
    }

    /// Whether a feature is on for this site: off if the pack's fix for the site (or a parent
    /// domain) turns it off, and otherwise as `isOn`.
    func isOn(_ name: String, host: String?) -> Bool {
        if let fix = siteFix(for: host), fix.off?.contains(name) == true { return false }
        return isOn(name)
    }

    func siteFix(for host: String?) -> SiteFix? {
        guard let sites = pack.sites, !sites.isEmpty, var h = host?.lowercased() else { return nil }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        while true {
            if let fix = sites[h] { return fix }
            guard let dot = h.firstIndex(of: ".") else { return nil }
            h = String(h[h.index(after: dot)...])
            guard h.contains(".") else { return nil }   // never a bare "com"
        }
    }

    /// The user agent a site should be sent, when the pack has one for it.
    func userAgent(for host: String?) -> String? {
        switch siteFix(for: host)?.userAgent?.lowercased() {
        case "chrome": return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        case "firefox": return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10.15; rv:133.0) Gecko/20100101 Firefox/133.0"
        default: return nil
        }
    }

    /// A number from the pack, kept between `min` and `max`; `fallback` if it has none.
    func number(_ key: String, _ fallback: Double, min: Double, max: Double) -> Double {
        guard let value = pack.tuning?[key], value.isFinite else { return fallback }
        return Swift.min(Swift.max(value, min), max)
    }

    var lists: Lists? { pack.lists }

    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    static var channel: String {
        switch Updater.channel {
        case .stable: return "stable"
        case .beta: return "beta"
        case .experimental: return "experimental"
        }
    }

    private static func placeholders(in text: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: #"\{([A-Za-z]+)\}"#)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // MARK: Updating

    func isSigned(_ data: Data, signature: String) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Updater.isSigned(signingPrefix + data, signature: sig)
    }

    /// Checks a couple of minutes after launch, then every 4 hours while Ufolio stays open.
    func startUpdates() {
        #if UFOLIO_TESTS
        // Testing only: UFOLIO_PACK_TEST=<file> uses that pack (unsigned) and shows its
        // announcements a few seconds after launch, so a pack can be tried before it's sent.
        if let path = ProcessInfo.processInfo.environment["UFOLIO_PACK_TEST"],
           let data = FileManager.default.contents(atPath: path),
           let test = try? JSONDecoder().decode(Pack.self, from: data) {
            pack = test
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { Announcements.showDue() }
            return
        }
        #endif
        // If Ufolio crashed twice in a row with this pack in use, set it aside: built-in wording
        // and behaviour until a newer pack arrives (a bad pack can't keep Ufolio crashing).
        let defaults = UserDefaults.standard
        if pack.version > 0, defaults.integer(forKey: Self.setAsideKey) != pack.version {
            let crashes = CrashLog.crashedLastTime ? defaults.integer(forKey: Self.crashesKey) + 1 : 0
            defaults.set(crashes, forKey: Self.crashesKey)
            if crashes >= 2 {
                defaults.set(pack.version, forKey: Self.setAsideKey)
                pack = Pack(version: pack.version)
                NSLog("Ufolio: PushQuick pack %d set aside after two crashes in a row", pack.version)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 110) {
            self.checkForUpdate()
            Announcements.showDue()   // one already downloaded and not yet seen
            let hours = self.number("pushQuick.checkHours", 4, min: 1, max: 24)
            self.timer = Timer.scheduledTimer(withTimeInterval: hours * 3_600, repeats: true) { _ in
                LivePack.shared.checkForUpdate()
            }
            self.timer?.tolerance = 600
        }
    }

    @MainActor func checkForUpdate() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            func fetch(_ file: String) async -> Data? {
                var request = URLRequest(url: Self.url(file), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200, data.count < 200_000 else { return nil }
                return data
            }
            guard let data = await fetch("live.json"),
                  let next = try? JSONDecoder().decode(Pack.self, from: data),
                  next.version > pack.version else { return }   // nothing newer (an older copy is never taken back)
            guard let sigData = await fetch("live.json.sig"),
                  let signature = String(data: sigData, encoding: .utf8),
                  isSigned(data, signature: signature) else {
                NSLog("Ufolio: a live pack wasn't signed by Ufolio, so it was ignored")
                return
            }
            UserDefaults.standard.set(0, forKey: Self.crashesKey)   // a new pack starts with a clean slate
            try? data.write(to: savedFile, options: .atomic)
            try? sigData.write(to: savedSignature, options: .atomic)
            pack = next
            Announcements.showDue()
        }
    }
}

/// Short forms: `Live.text("key", "Built-in wording")`, `Live.isOn("feature")`.
enum Live {
    static func text(_ key: String, _ fallback: String, _ values: [String: String] = [:]) -> String {
        LivePack.shared.text(key, fallback, values)
    }
    static func isOn(_ name: String) -> Bool { LivePack.shared.isOn(name) }
    static func isOn(_ name: String, host: String?) -> Bool { LivePack.shared.isOn(name, host: host) }
    static func number(_ key: String, _ fallback: Double, min: Double, max: Double) -> Double {
        LivePack.shared.number(key, fallback, min: min, max: max)
    }
    /// Settings and Setup Guide wording, keyed by its English words ("ui:Show bookmarks bar").
    static func ui(_ english: String) -> String { LivePack.shared.text("ui:" + english, english) }
}

/// PushQuick announcements: each shown once, as a notice in the front window.
@MainActor
enum Announcements {
    private static let seenKey = "pushQuick.announcementsSeen"

    static func showDue() {
        guard let list = LivePack.shared.pack.announcements, !list.isEmpty,
              let model = BrowserModel.all.allObjects.first(where: { $0.window?.isKeyWindow == true }) ?? BrowserModel.all.allObjects.first
        else { return }
        var seen = Set(UserDefaults.standard.stringArray(forKey: seenKey) ?? [])
        let today = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        guard let due = list.first(where: { a in
            !seen.contains(a.id) && !a.id.isEmpty && a.title.count < 120 && a.detail.count < 600
                && (a.until.map { today <= $0 } ?? true)
                && (a.audience?.includes(version: LivePack.version, channel: LivePack.channel) ?? true)
        }) else { return }
        seen.insert(due.id)
        UserDefaults.standard.set(Array(Array(seen).suffix(200)), forKey: seenKey)   // an Array: a slice crashes UserDefaults
        model.notices.announce(title: due.title, detail: due.detail, symbol: due.symbol, color: due.color)
    }
}
