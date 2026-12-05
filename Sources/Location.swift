import AppKit
import CoreLocation
import WebKit

// MARK: - Website permissions

enum PermissionKind: String, CaseIterable {
    case location, camera, microphone

    var label: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .location: return "location.fill"
        case .camera: return "video.fill"
        case .microphone: return "mic.fill"
        }
    }
}

/// Remembers which websites may use your location, camera and microphone,
/// and asks you the first time a site wants one.
final class SitePermissions: ObservableObject {
    static let shared = SitePermissions()

    /// host → permission → allowed
    @Published private(set) var decisions: [String: [String: Bool]]
    /// "Allow Once" answers, kept until Hush quits.
    private var sessionAllowed: Set<String> = []
    /// The last Stealth window closed: its "allow once" answers go with it.
    func stealthEnded() { sessionAllowed = sessionAllowed.filter { !$0.hasPrefix("stealth|") } }
    /// Stealth windows and normal windows keep separate "until Ufolio quits" answers: an Allow
    /// given in Stealth used to apply silently in normal windows too, and the other way round.
    private func sessionKey(_ site: String, _ kind: PermissionKind, privately: Bool) -> String {
        (privately ? "stealth|" : "") + site + "|" + kind.rawValue
    }

    private init() {
        decisions = UserDefaults.standard.dictionary(forKey: "sitePermissions") as? [String: [String: Bool]] ?? [:]
    }

    func decision(for host: String, _ kind: PermissionKind) -> Bool? {
        decisions[ContentBlocker.normalize(host)]?[kind.rawValue]
    }

    func set(_ allowed: Bool, for host: String, _ kinds: [PermissionKind]) {
        let h = ContentBlocker.normalize(host)
        var entry = decisions[h] ?? [:]
        for kind in kinds { entry[kind.rawValue] = allowed }
        decisions[h] = entry
        save()
    }

    func forget(_ host: String, kinds: [PermissionKind]) {
        for kind in kinds { decisions[host]?[kind.rawValue] = nil }
        if decisions[host]?.isEmpty == true { decisions[host] = nil }
        save()
    }

    /// Forgets every answer for a site and its subdomains (Forget This Site).
    func forget(site: String) {
        decisions = decisions.filter { Domains.site($0.key) != site }
        sessionAllowed = sessionAllowed.filter { key in
            let host = key.split(separator: "|").map(String.init).first { $0 != "stealth" } ?? ""
            return Domains.site(host) != site
        }
        save()
    }

    private func save() {
        UserDefaults.standard.set(decisions, forKey: "sitePermissions")
    }

    private func policy(for kind: PermissionKind) -> PermissionPolicy {
        let key = kind == .location ? Prefs.locationPolicy : Prefs.cameraPolicy
        return PermissionPolicy(rawValue: Prefs.string(key)) ?? .ask
    }

    /// Decides a site's request: remembered answer, the global policy, or a prompt.
    /// Answers given in a Stealth window (`privately`) last until Ufolio quits and are never
    /// written down, so the permissions list can't record a site you visited there.
    func request(_ kinds: [PermissionKind], host: String?, window: NSWindow?, privately: Bool = false,
                 completion: @escaping (Bool) -> Void) {
        guard let host, !host.isEmpty else { completion(false); return }
        if kinds.contains(where: { policy(for: $0) == .never }) { completion(false); return }
        let siteKey = ContentBlocker.normalize(host)
        if kinds.allSatisfy({ sessionAllowed.contains(sessionKey(siteKey, $0, privately: privately)) }) { completion(true); return }
        let remembered = kinds.map { decision(for: host, $0) }
        if remembered.allSatisfy({ $0 == true }) { completion(true); return }
        if remembered.contains(where: { $0 == false }) { completion(false); return }

        let site = ContentBlocker.normalize(host)
        // Only a page you can see may ask: a background tab's request would otherwise pop up over
        // whatever page is in front, where it's easy to think that page is the one asking.
        guard window != nil else { completion(false); return }
        // One question at a time: a page asking over and over can't stack up prompts.
        if DialogHost.isBusy(window) { completion(false); return }
        let what: String
        switch Set(kinds) {
        case [.location]: what = "your location"
        case [.camera]: what = "your camera"
        case [.microphone]: what = "your microphone"
        default: what = "your camera and microphone"
        }
        let dialog = HushDialog(
            art: .site(URL(string: "https://\(host)")), badge: kinds[0].symbol, theme: .permission, motion: .orbit,
            title: "“\(site)” wants to use \(what)",
            message: kinds.contains(.location)
                ? "The website will be told your approximate position. You can change your answer any time in Settings › Location."
                : "You can change your answer any time in Settings › Privacy & Security.",
            choices: [.init(title: "Allow Once"), .init(title: "Always Allow", role: .primary), .init(title: "Don’t Allow", role: .cancel)],
            completion: { [weak self] choice, _ in
                switch choice {
                case 0:                                  // Allow Once: until Hush quits
                    for kind in kinds { self?.sessionAllowed.insert(self?.sessionKey(site, kind, privately: privately) ?? "") }
                    completion(true)
                case 1:                                  // Always Allow: remembered for this site
                    if privately { for kind in kinds { self?.sessionAllowed.insert(self?.sessionKey(site, kind, privately: true) ?? "") } }
                    else { self?.set(true, for: site, kinds) }
                    completion(true)
                default:                                 // Don't Allow: remembered, so the site stops asking
                    // (Not when the question was only put away, by the window closing, say.)
                    if !privately, choice != DialogHost.dismissed { self?.set(false, for: site, kinds) }
                    completion(false)
                }
            })
        DialogHost.show(dialog, in: window)
    }
}

