import AppKit

/// Report a Broken Site (the Force Field panel): opens a new report on Ufolio's GitHub page,
/// filled in with the site and how Force Field is set for it. Nothing is sent by Ufolio itself:
/// you read the report, add what went wrong and send it (or don't) on GitHub.
enum BrokenSiteReport {
    static let newIssue = "https://github.com/xchancrossings-beep/Ufolio2/issues/new"

    /// Asks first, saying exactly what goes in the report.
    static func confirm(_ tab: BrowserTab) {
        guard let model = tab.model, let host = tab.host else { return }
        let site = host.strippingWWW
        model.dialogs.present(HushDialog(
            art: .site(tab.url), badge: "exclamationmark.bubble.fill", theme: .hush, motion: .rise,
            title: "Report a problem with \(site)?",
            message: "Ufolio opens a report on GitHub with the site’s name (not the page’s full address), your Ufolio and macOS versions, and your Force Field settings for it. You can read and change it, and add what went wrong, before you send it.",
            note: ("person.crop.circle", "Sending it needs a free GitHub account"),
            choices: [.init(title: "Cancel", role: .cancel), .init(title: "Continue", role: .primary)],
            completion: { choice, _ in if choice == 1 { open(for: tab, site: site) } }))
    }

    private static func open(for tab: BrowserTab, site: String) {
        guard var parts = URLComponents(string: newIssue) else { return }
        parts.queryItems = [.init(name: "title", value: "Broken site: \(site)"),
                            .init(name: "body", value: body(for: tab, site: site))]
        guard let url = parts.url else { return }
        // In a normal window: a Stealth one has no GitHub sign-in (and keeps nothing).
        let model = BrowserModel.frontmostNormal ?? tab.model
        _ = model?.newTab(url: url, select: true)
        model?.window?.makeKeyAndOrderFront(nil)
    }

    static func body(for tab: BrowserTab, site: String) -> String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let shields = ShieldSettings.shared.effective(for: tab.host)
        let up = !ContentBlocker.shared.isShieldsDown(tab.host ?? "")
        let custom = !ShieldSettings.shared.overrides(for: tab.host ?? "").isEmpty
        return """
        **Site:** \(site)

        **What doesn’t work?**
        (Describe what you see, or what you tried to do.)

        **Does it work with Force Field turned off for this site?**
        (Yes / No / Didn’t try)

        ---
        Ufolio \(version) · macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)
        Force Field for this site: \(up ? "on" : "off")\(custom ? " (changed for this site)" : "")
        Ads & trackers: \(shields.blocking.label) · Scripts: \(shields.scripts.label) · Fingerprinting: \(shields.fingerprinting.label) · Cookies: \(shields.cookies.label)
        Blocked on the page: \(tab.blockedOnPage.formatted())\(tab.javaScriptOff ? " · JavaScript off in this tab" : "")
        """
    }
}
