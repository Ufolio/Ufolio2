import Foundation
import WebKit

/// Force Field's rules pack: changes pushed from GitHub that reach every copy of Ufolio within a few
/// hours, without a new version of the app.
///
/// `rules/forcefield.json` (signed like updates; Ufolio refuses an unsigned or older copy) holds:
/// - `switches`: parts of Force Field that can be turned off remotely if one misbehaves
///   (`youtubeShield`, `youtubeAds`, `videoCodecs`, `youtubeNotice`). A missing switch means on.
/// - `blockDomains`: extra ad and tracker domains, blocked when loaded by another site.
/// - `hideSelectors`: extra page elements hidden on every site.
/// - `siteHide`: elements hidden on particular sites (`{"example.com": "selector, selector"}`).
///
/// Everything is read from the `rules-live` branch, which GitHub only updates after the YouTube
/// test run passes (see .github/workflows/rules.yml), so a change that stops videos playing can't
/// reach anyone. The YouTube scripts come from there too.
final class RemoteRules {
    static let shared = RemoteRules()

    /// Where published rules live: the branch the YouTube test run publishes to.
    static func url(_ file: String) -> URL {
        URL(string: "https://raw.githubusercontent.com/\(Updater.repo)/rules-live/rules/\(file)")!
    }

    struct Pack: Codable {
        var version: Int
        var switches: [String: Bool]?
        var blockDomains: [String]?
        var hideSelectors: [String]?
        var siteHide: [String: String]?
    }

    private(set) var pack = Pack(version: 0)
    /// The compiled rule list for the pack's domains and hiding rules (nil when it has none).
    private(set) var ruleListID: String?
    private let signingPrefix = Data("ufolio-forcefield\n".utf8)
    private var savedFile: URL { AppPaths.support.appendingPathComponent("forcefield.json") }
    private var savedSignature: URL { AppPaths.support.appendingPathComponent("forcefield.json.sig") }
    private var timer: Timer?
    private var checking = false

    private init() {
        var best = Bundle.main.url(forResource: "forcefield", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode(Pack.self, from: $0) }
        // A downloaded copy is checked again every launch: a file changed on disk isn't trusted.
        if let data = try? Data(contentsOf: savedFile),
           let sig = try? String(contentsOf: savedSignature, encoding: .utf8),
           isSigned(data, signature: sig),
           let saved = try? JSONDecoder().decode(Pack.self, from: data),
           saved.version > (best?.version ?? 0) {
            best = saved
        }
        if let best { pack = best }
    }

    /// Whether a part of Force Field is switched on (everything is, unless the pack says otherwise).
    func isOn(_ name: String) -> Bool { pack.switches?[name] ?? true }

    /// The pack's own rules, as a WebKit rule list (third-party blocking and element hiding).
    var ruleJSON: String? {
        var rules: [[String: Any]] = []
        for domain in pack.blockDomains ?? [] where Self.isDomain(domain) {
            rules.append(BuiltInRules.blockThirdParty(domain))
        }
        let selectors = (pack.hideSelectors ?? []).filter { !$0.isEmpty }
        if !selectors.isEmpty {
            rules.append(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none", "selector": selectors.joined(separator: ", ")]])
        }
        for (site, selector) in pack.siteHide ?? [:] where Self.isDomain(site) && !selector.isEmpty {
            rules.append(["trigger": ["url-filter": ".*", "if-domain": ["*" + site.lowercased()]] as [String: Any],
                          "action": ["type": "css-display-none", "selector": selector]])
        }
        guard !rules.isEmpty, let data = try? JSONSerialization.data(withJSONObject: rules) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func isDomain(_ text: String) -> Bool {
        text.count < 254 && text.range(of: #"\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+\z"#,
                                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    func isSigned(_ data: Data, signature: String) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Updater.isSigned(signingPrefix + data, signature: sig)
    }

    /// Applies the pack: its rule list is compiled (named by version, so a new pack compiles afresh)
    /// and every tab is set up again, so switches take effect on each tab's next page.
    /// At launch (`changed: false`) tabs are only set up again if the pack has rules to add: an
    /// empty pack used to rebuild every restored tab's rules and scripts for nothing.
    func apply(changed: Bool = true) {
        guard let json = ruleJSON else {
            let had = ruleListID != nil
            ruleListID = nil
            if changed || had { ContentBlocker.shared.refresh() }
            return
        }
        let id = "ufolio-remote-\(pack.version)"
        ContentBlocker.shared.installRemoteRules(json: json, identifier: id) { [weak self] ok in
            self?.ruleListID = ok ? id : nil
        }
    }

    // MARK: Updating

    /// Checks a couple of minutes after launch, then every 4 hours while Ufolio stays open.
    func startUpdates() {
        apply(changed: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 100) {
            self.checkForUpdate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 4 * 3_600, repeats: true) { [weak self] _ in
                self?.checkForUpdate()
            }
            self.timer?.tolerance = 600
        }
    }

    func checkForUpdate() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            defer { checking = false }
            func fetch(_ file: String) async -> Data? {
                var request = URLRequest(url: Self.url(file), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
                guard let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200, data.count < 500_000 else { return nil }
                return data
            }
            guard let data = await fetch("forcefield.json"),
                  let next = try? JSONDecoder().decode(Pack.self, from: data),
                  next.version > pack.version else { return }   // nothing newer (an older copy is never taken back)
            guard let sigData = await fetch("forcefield.json.sig"),
                  let signature = String(data: sigData, encoding: .utf8),
                  isSigned(data, signature: signature) else {
                NSLog("Ufolio: a Force Field rules update wasn't signed by Ufolio, so it was ignored")
                return
            }
            try? data.write(to: savedFile, options: .atomic)
            try? sigData.write(to: savedSignature, options: .atomic)
            pack = next
            apply()
        }
    }
}
