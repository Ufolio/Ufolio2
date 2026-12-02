// Checks each published rules file against its signature, with Ufolio's own public key, exactly as
// installed copies will. A file that fails would be refused by every copy of Ufolio.
//   swift tests/youtube/verify-signatures.swift
import CryptoKit
import Foundation

let publicKey = "FKLwuCcTXRyR9HdUM16PNY49xl0lftz0B4qAoWgHkVY="   // Updater.updatePublicKey
let files: [(path: String, prefix: String)] = [
    ("rules/youtube-ads.js", "ufolio-youtube-ads\n"),
    ("rules/youtube-shield.js", "ufolio-youtube-shield\n"),
    ("rules/forcefield.json", "ufolio-forcefield\n"),
    ("rules/wallpapers.json", "ufolio-wallpapers\n"),
]
let key = try Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: publicKey)!)
var ok = true
for file in files where FileManager.default.fileExists(atPath: file.path) || !file.path.hasSuffix("wallpapers.json") {
    guard let data = FileManager.default.contents(atPath: file.path),
          let sigText = try? String(contentsOfFile: file.path + ".sig", encoding: .utf8),
          let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)),
          key.isValidSignature(sig, for: Data(file.prefix.utf8) + data) else {
        print("::error::\(file.path) isn't signed for its current contents. Sign it again (scripts/sign-*.sh) and push.")
        ok = false
        continue
    }
    print("signed: \(file.path)")
}
exit(ok ? 0 : 1)
