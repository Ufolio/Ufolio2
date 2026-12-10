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
            pack = saved
        }
    }

    // MARK: Reading

    /// The pack's wording for `key`, with `{name}` filled in from `values`, else `fallback` (the
    /// app's own wording). A pack text that leaves out one of the values, or names one Ufolio
    /// doesn't have, isn't used: a typo can't show "{site}" to anyone or drop the site's name.
    func text(_ key: String, _ fallback: String, _ values: [String: String] = [:]) -> String {
        guard let template = pack.text?[key], !template.isEmpty, template.count < 600 else { return fallback }
        let named = Set(Self.placeholders(in: template))
        guard named == Set(values.keys) else { return fallback }
        var result = template
        for (name, value) in values { result = result.replacingOccurrences(of: "{\(name)}", with: value) }
        return result
    }

    /// Whether a feature is switched on (everything is, unless the pack says otherwise).
    func isOn(_ name: String) -> Bool { pack.switches?[name] ?? true }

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
        DispatchQueue.main.asyncAfter(deadline: .now() + 110) {
            self.checkForUpdate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 4 * 3_600, repeats: true) { _ in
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
            try? data.write(to: savedFile, options: .atomic)
            try? sigData.write(to: savedSignature, options: .atomic)
            pack = next
        }
    }
}

/// Short forms: `Live.text("key", "Built-in wording")`, `Live.isOn("feature")`.
enum Live {
    static func text(_ key: String, _ fallback: String, _ values: [String: String] = [:]) -> String {
        LivePack.shared.text(key, fallback, values)
    }
    static func isOn(_ name: String) -> Bool { LivePack.shared.isOn(name) }
}
