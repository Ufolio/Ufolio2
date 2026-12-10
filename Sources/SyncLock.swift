import Foundation
import CryptoKit

/// Ufolio Sync's encryption: every Mac's file in iCloud Drive is sealed (AES-256-GCM), so only
/// your own Macs can read your bookmarks, history and tabs, not anyone who can see iCloud Drive.
///
/// The key comes from a pairing code (`K7QD-3MXP-9WTA-HF2R`, 80 random bits) that the first Mac
/// makes. Each other Mac asks for it once. iCloud Drive holds only a random salt and a sealed
/// check value (`pairing.json`), which tell whether a typed code is right and give the code away
/// to no one. The code itself stays on each Mac, in Ufolio's support folder, readable only by
/// your Mac account (Ufolio isn't signed in a way that lets it use iCloud Keychain).
///
/// Files from a Mac still on an older Ufolio (plain JSON) are still read, so mixing versions
/// works while your Macs update.
enum SyncLock {
    /// Every sealed file starts with this.
    static let magic = Data("UFSYNC1\n".utf8)

    enum State {
        /// Paired: files are sealed and opened with this key.
        case ready(SymmetricKey)
        /// Your other Macs already sync with a code this Mac doesn't have yet.
        case needsCode
        /// iCloud is still bringing the pairing file down: try again shortly.
        case waiting
    }

    private struct Pairing: Codable {
        var version = 1
        var salt: String    // base64
        var check: String   // base64: a known phrase sealed with the key
    }

    private static let checkPhrase = Data("ufolio-sync-check".utf8)
    /// Crockford's base32: no I, L, O or U, so the code can't be misread.
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static var codeFile: URL { AppPaths.support.appendingPathComponent("sync-pairing-code") }
    private static func pairingFile(in folder: URL) -> URL { folder.appendingPathComponent("pairing.json") }

    // MARK: The code

    /// This Mac's pairing code, once it has one (shown in Ufolio Sync to pair your other Macs).
    static var code: String? {
        (try? String(contentsOf: codeFile, encoding: .utf8)).flatMap { normalized($0) }
    }

    private static func save(_ code: String) {
        try? Data(code.utf8).write(to: codeFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: codeFile.path)
    }

    static func newCode() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return group(String(bytes.map { alphabet[Int($0) % 32] }))   // 256 is a multiple of 32: no bias
    }

    /// A typed code, tidied: any case, spaces or dashes, O for 0 and I or L for 1.
    static func normalized(_ typed: String) -> String? {
        var chars: [Character] = []
        for c in typed.uppercased() {
            switch c {
            case "O": chars.append("0")
            case "I", "L": chars.append("1")
            case _ where alphabet.contains(c): chars.append(c)
            case " ", "-", "\n", "\t": continue
            default: return nil
            }
        }
        return chars.count == 16 ? group(String(chars)) : nil
    }

    private static func group(_ s: String) -> String {
        stride(from: 0, to: s.count, by: 4).map { i -> String in
            let start = s.index(s.startIndex, offsetBy: i)
            return String(s[start..<s.index(start, offsetBy: 4)])
        }.joined(separator: "-")
    }

    private static func key(code: String, salt: Data) -> SymmetricKey {
        // The code is already 80 random bits, so a quick derivation is enough (nothing to guess).
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(code.utf8)), salt: salt,
                               info: Data("Ufolio Sync v1".utf8), outputByteCount: 32)
    }

    private static func opens(_ pairing: Pairing, with code: String) -> SymmetricKey? {
        guard let salt = Data(base64Encoded: pairing.salt), let check = Data(base64Encoded: pairing.check),
              let box = try? AES.GCM.SealedBox(combined: check) else { return nil }
        let key = key(code: code, salt: salt)
        return (try? AES.GCM.open(box, using: key)) == checkPhrase ? key : nil
    }

    // MARK: Pairing

    /// Before each sync round. The first Mac to sync makes the code; the others need it typed.
    static func state(in folder: URL) -> State {
        let url = pairingFile(in: folder)
        if let data = try? Data(contentsOf: url) {
            guard let pairing = try? JSONDecoder().decode(Pairing.self, from: data) else { return .needsCode }
            if let code, let key = opens(pairing, with: code) { return .ready(key) }
            return .needsCode
        }
        // Not downloaded yet ("…/.pairing.json.icloud"): ask for it, and wait.
        let placeholder = folder.appendingPathComponent(".pairing.json.icloud")
        if FileManager.default.fileExists(atPath: placeholder.path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            return .waiting
        }
        // No pairing yet: this Mac starts it (keeping its code if it had one).
        let code = code ?? newCode()
        var salt = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, salt.count, &salt)
        let key = key(code: code, salt: Data(salt))
        guard let check = try? AES.GCM.seal(checkPhrase, using: key).combined,
              let data = try? JSONEncoder().encode(Pairing(salt: Data(salt).base64EncodedString(), check: check.base64EncodedString())),
              (try? data.write(to: url, options: .atomic)) != nil else { return .waiting }
        save(code)
        return .ready(key)
    }

    /// A code typed on this Mac: kept if it opens your other Macs' pairing.
    static func pair(with typed: String, in folder: URL) -> Bool {
        guard let code = normalized(typed), let data = try? Data(contentsOf: pairingFile(in: folder)),
              let pairing = try? JSONDecoder().decode(Pairing.self, from: data), opens(pairing, with: code) != nil else { return false }
        save(code)
        return true
    }

    // MARK: Files

    static func seal(_ data: Data, with key: SymmetricKey) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key).combined else { throw CocoaError(.fileWriteUnknown) }
        return magic + combined
    }

    static func isSealed(_ data: Data) -> Bool { data.starts(with: magic) }

    /// A file's JSON: opened if sealed (nil if this key can't), as it is if plain (an older Ufolio).
    static func open(_ data: Data, with key: SymmetricKey?) -> Data? {
        guard isSealed(data) else { return data }
        guard let key, let box = try? AES.GCM.SealedBox(combined: data.dropFirst(magic.count)) else { return nil }
        return try? AES.GCM.open(box, using: key)
    }
}
