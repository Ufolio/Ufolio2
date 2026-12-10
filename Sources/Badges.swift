import SwiftUI

/// Alien badges: visit a qualifying site (X, GitHub, Reddit to start) on 7 days in a row to win
/// its badge; a day with over an hour on it counts double. Your first visit to any of them wins
/// Recruit. Badges add up to a soldier's rank. Everything stays on this Mac: only days and
/// minutes for these sites are counted, nothing else, and nothing is sent anywhere.
@MainActor
final class Badges: ObservableObject {
    static let shared = Badges()

    /// The welcome card, shown once, the first time you visit a qualifying site.
    @Published var welcomeShown = false

    static let sites: [String: String] = ["x.com": "X", "github.com": "GitHub", "reddit.com": "Reddit"]
    static let ranks = ["Recruit", "Private", "Corporal", "Sergeant", "Captain", "Major", "Commander of the Fleet"]

    private struct Progress: Codable {
        var lastDay = ""
        var streak = 0
        var minutesDay = ""
        var minutes = 0
        var boostedDay = ""
    }
    private struct State: Codable {
        var welcomed = false
        var earned: [String] = []          // "recruit" and site addresses
        var progress: [String: Progress] = [:]
    }

    private static let key = "badgesState"
    private var state: State
    private var timer: Timer?

    private init() {
        state = (UserDefaults.standard.data(forKey: Self.key)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        // Minutes on a site: counted once a minute, only for the page in front while Ufolio is in use.
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated { Badges.shared.countMinute() }
        }
        timer?.tolerance = 10
    }

    static var on: Bool { Prefs.bool(Prefs.badges) }
    var rank: String? { state.earned.isEmpty ? nil : Self.ranks[min(state.earned.count, Self.ranks.count) - 1] }
    var earnedCount: Int { state.earned.count }

    static func site(_ host: String?) -> String? {
        guard var host = host?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        if host == "twitter.com" { host = "x.com" }
        if host == "old.reddit.com" { host = "reddit.com" }
        return sites[host] != nil ? host : sites.keys.first { host.hasSuffix("." + $0) }
    }

    private static var today: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
    private static var yesterday: String {
        let d = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }

    /// A page opened: returns a notice when there's news (at most once a day per site).
    func visited(_ host: String?, privately: Bool) -> NoticeCenter.Notice? {
        guard Self.on, !privately, let site = Self.site(host), let name = Self.sites[site] else { return nil }
        var notice: NoticeCenter.Notice?
        if !state.welcomed {
            state.welcomed = true
            welcomeShown = true
        }
        if !state.earned.contains("recruit") {
            state.earned.append("recruit")
            notice = Self.notice("Badge Won: Recruit", "Your first badge, for visiting \(name). Keep coming back to rise through the ranks.")
        }
        var p = state.progress[site] ?? Progress()
        let today = Self.today
        if p.lastDay != today {
            p.streak = p.lastDay == Self.yesterday ? p.streak + 1 : 1
            p.lastDay = today
            if notice == nil { notice = progressNotice(site: site, name: name, streak: p.streak) }
            state.progress[site] = p
            award(site: site, name: name, progress: p, notice: &notice)
        }
        save()
        return notice
    }

    private func countMinute() {
        guard Self.on, NSApp.isActive, let model = BrowserModel.frontmostNormal, model.window?.isKeyWindow == true,
              let tab = model.selectedTab, !tab.isPrivate, let site = Self.site(tab.url?.host), let name = Self.sites[site],
              var p = state.progress[site], p.lastDay == Self.today else { return }
        let today = Self.today
        if p.minutesDay != today { p.minutesDay = today; p.minutes = 0 }
        p.minutes += 1
        var notice: NoticeCenter.Notice?
        // Over an hour today: the day counts double, once.
        if p.minutes >= 60, p.boostedDay != today {
            p.boostedDay = today
            p.streak += 1
            notice = progressNotice(site: site, name: name, streak: p.streak, boosted: true)
        }
        state.progress[site] = p
        award(site: site, name: name, progress: p, notice: &notice)
        save()
        if let notice { model.notices.badge(notice) }
    }

    private func award(site: String, name: String, progress: Progress, notice: inout NoticeCenter.Notice?) {
        guard progress.streak >= 7, !state.earned.contains(site) else { return }
        state.earned.append(site)
        notice = Self.notice("Badge Won: \(name)", "7 days strong on \(name). Your rank is now \(rank ?? "Recruit").")
    }

    private func progressNotice(site: String, name: String, streak: Int, boosted: Bool = false) -> NoticeCenter.Notice? {
        guard !state.earned.contains(site) else { return nil }
        let left = max(0, 7 - streak)
        guard left > 0 else { return nil }
        let lead = boosted ? "Over an hour on \(name) today counts double. " : ""
        return Self.notice("Day \(min(streak, 7)) of 7 on \(name)",
                           lead + (left == 1 ? "1 more day to win your \(name) badge." : "\(left) more days to win your \(name) badge."))
    }

    private static func notice(_ title: String, _ detail: String) -> NoticeCenter.Notice {
        NoticeCenter.Notice(symbol: "star.circle.fill",
                            colors: [Color(red: 0.62, green: 0.44, blue: 1.0), Color(red: 0.40, green: 0.24, blue: 0.86)],
                            title: title, detail: detail)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

/// The badge itself: a glowing alien insignia with a star.
struct BadgeEmblem: View {
    var size: CGFloat = 120
    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color(red: 0.55, green: 1.0, blue: 0.55), Color(red: 0.10, green: 0.50, blue: 0.28)],
                                     center: .topLeading, startRadius: 0, endRadius: size))
            Circle().strokeBorder(LinearGradient(colors: [Color(red: 1.0, green: 0.86, blue: 0.45), Color(red: 0.80, green: 0.55, blue: 0.15)],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: size * 0.07)
            Image(systemName: "star.fill")
                .font(.system(size: size * 0.24, weight: .bold))
                .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.45))
                .offset(y: -size * 0.24)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: size * 0.46, height: size * 0.46)
                .offset(y: size * 0.1)
        }
        .frame(width: size, height: size)
        .shadow(color: Color(red: 0.4, green: 1.0, blue: 0.5).opacity(0.45), radius: size * 0.18)
        .accessibilityHidden(true)
    }
}

/// The welcome card: the badge, then how badges work.
struct BadgeWelcomeView: View {
    let onDone: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            BadgeEmblem(size: 120).padding(.top, 8)
            Text("Earn Alien Badges").font(.system(size: 24, weight: .bold)).tracking(-0.4)
            VStack(alignment: .leading, spacing: 10) {
                row("1.circle.fill", "You've just won your first badge, Recruit, for visiting a qualifying site.")
                row("calendar", "Visit X, GitHub or Reddit on 7 days in a row to win that site's badge.")
                row("clock.fill", "Spend over an hour on a site in a day and that day counts double.")
                row("chevron.up.2", "Every badge raises your rank, from Recruit all the way to Commander of the Fleet.")
                row("lock.fill", "Only stays on your Mac. Turn badges off any time in Settings.")
            }
            .frame(maxWidth: 380, alignment: .leading)
            Button("Let's Go", action: onDone)
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .padding(.top, 6)
        }
        .padding(.horizontal, 36).padding(.vertical, 28)
        .frame(width: 480)
    }

    private func row(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Color(red: 0.45, green: 0.9, blue: 0.5)).frame(width: 18)
            Text(text).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Shows the welcome card over the window when it's due.
struct BadgeWelcomeHost: View {
    @ObservedObject private var badges = Badges.shared
    var body: some View {
        if badges.welcomeShown {
            LaunchCardOverlay { BadgeWelcomeView { withAnimation(.easeOut(duration: 0.25)) { badges.welcomeShown = false } } }
                .transition(.opacity)
        }
    }
}
