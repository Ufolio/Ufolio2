import Foundation
import CryptoKit
import AppKit

/// Wallpapers pushed from GitHub, without a new version of Ufolio (like the YouTube scripts).
///
/// `rules/wallpapers.json` lists them: each with its title, credit, picture and thumbnail files
/// (in `wallpapers/` on the rules-live branch) and each file's SHA-256. The list is signed with
/// Ufolio's key; a picture whose fingerprint doesn't match the signed list is thrown away, so
/// nobody can swap in a different image. Checked a couple of minutes after launch, then every
/// 4 hours. Pictures dropped from the list are deleted. Publish with scripts/publish-wallpapers.py.
@MainActor
final class WallpaperPack: ObservableObject {
    static let shared = WallpaperPack()

    struct Wallpaper: Codable, Identifiable, Equatable {
        var id: String
        var title: String
        var credit: String?
        var file: String
        var sha256: String
        var thumb: String
        var thumbSHA256: String
    }
    struct Manifest: Codable {
        var version: Int
        var wallpapers: [Wallpaper]
    }

    /// The wallpapers whose pictures are downloaded and checked (only these are offered).
    @Published private(set) var ready: [Wallpaper] = []
    private var manifest = Manifest(version: 0, wallpapers: [])
    private let signingPrefix = Data("ufolio-wallpapers\n".utf8)
    private var folder: URL { AppPaths.support.appendingPathComponent("Wallpapers", isDirectory: true) }
    private var manifestFile: URL { folder.appendingPathComponent("wallpapers.json") }
    private var signatureFile: URL { folder.appendingPathComponent("wallpapers.json.sig") }
    private var timer: Timer?
    private var checking = false

    private init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // A saved list is checked again every launch: a file changed on disk isn't trusted.
        if let data = try? Data(contentsOf: manifestFile),
           let sig = try? String(contentsOf: signatureFile, encoding: .utf8),
           isSigned(data, signature: sig),
           let saved = try? JSONDecoder().decode(Manifest.self, from: data) {
            manifest = saved
        }
        ready = manifest.wallpapers.filter { hasFiles($0) }
    }

    /// The wallpaper shown: the one chosen, or the first there is (if it was withdrawn, or none
    /// was chosen); nil until any have downloaded.
    var shownID: String? {
        let chosen = Prefs.string(Prefs.startAlien)
        return ready.contains { $0.id == chosen } ? chosen : ready.first?.id
    }

    /// The local picture for a wallpaper (nil until it's downloaded and checked).
    func pictureURL(_ id: String) -> URL? {
        guard let w = ready.first(where: { $0.id == id }) else { return nil }
        return localFile(w.sha256, w.file)
    }
    func thumbnailURL(_ wallpaper: Wallpaper) -> URL { localFile(wallpaper.thumbSHA256, wallpaper.thumb) }

    private func localFile(_ sha: String, _ name: String) -> URL {
        folder.appendingPathComponent(sha + "." + ((name as NSString).pathExtension.isEmpty ? "jpg" : (name as NSString).pathExtension))
    }
    private func hasFiles(_ w: Wallpaper) -> Bool {
        FileManager.default.fileExists(atPath: localFile(w.sha256, w.file).path)
            && FileManager.default.fileExists(atPath: localFile(w.thumbSHA256, w.thumb).path)
    }

    func isSigned(_ data: Data, signature: String) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Updater.isSigned(signingPrefix + data, signature: sig)
    }

    // MARK: Updating

    func startUpdates() {
        // With none downloaded yet (a new install, or a new version with this for the first time),
        // fetched straight away: the drawn wallpapers used to be all there was for two minutes.
        DispatchQueue.main.asyncAfter(deadline: .now() + (ready.isEmpty ? 5 : 110)) {
            self.checkForUpdate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 4 * 3_600, repeats: true) { _ in
                Task { @MainActor in WallpaperPack.shared.checkForUpdate() }
            }
            self.timer?.tolerance = 600
        }
    }

    func checkForUpdate() {
        guard !checking else { return }
        checking = true
        Task {
            defer { checking = false }
            guard let data = await Self.fetch(RemoteRules.url("wallpapers.json"), limit: 200_000),
                  let next = try? JSONDecoder().decode(Manifest.self, from: data) else { return }
            if next.version > manifest.version {
                guard let sigData = await Self.fetch(RemoteRules.url("wallpapers.json.sig"), limit: 10_000),
                      let signature = String(data: sigData, encoding: .utf8),
                      isSigned(data, signature: signature) else {
                    NSLog("Ufolio: a wallpapers update wasn't signed by Ufolio, so it was ignored")
                    return
                }
                try? data.write(to: manifestFile, options: .atomic)
                try? sigData.write(to: signatureFile, options: .atomic)
                manifest = next
            }
            await downloadMissing()
        }
    }

    /// Fetches each listed picture and thumbnail not yet here, keeping only files whose SHA-256
    /// matches the signed list; then deletes pictures no longer listed.
    private func downloadMissing() async {
        let base = "https://raw.githubusercontent.com/\(Updater.repo)/rules-live/"
        for w in manifest.wallpapers where !hasFiles(w) {
            for (name, sha, limit) in [(w.thumb, w.thumbSHA256, 2_000_000), (w.file, w.sha256, 25_000_000)] {
                let target = localFile(sha, name)
                if FileManager.default.fileExists(atPath: target.path) { continue }
                guard let url = URL(string: base + name), let data = await Self.fetch(url, limit: limit) else { continue }
                // Checked and saved away from the main thread: a 25 MB picture's fingerprint and
                // write held the window up for a moment each.
                let matched = await Task.detached(priority: .utility) { () -> Bool in
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard digest == sha.lowercased() else { return false }
                    try? data.write(to: target, options: .atomic)
                    return true
                }.value
                if !matched { NSLog("Ufolio: wallpaper \(name) didn't match its fingerprint, so it was ignored") }
            }
        }
        // Only what's listed is kept.
        let keep = Set(manifest.wallpapers.flatMap { [localFile($0.sha256, $0.file).lastPathComponent, localFile($0.thumbSHA256, $0.thumb).lastPathComponent] }
                       + ["wallpapers.json", "wallpapers.json.sig"])
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
        ready = manifest.wallpapers.filter { hasFiles($0) }
        if StartBackground.current == .alien { BackgroundStore.shared.refresh() }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private static func fetch(_ url: URL, limit: Int) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
        // Its own session with no cache: the shared one kept a second copy of every picture.
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < limit else { return nil }
        return data
    }
}
