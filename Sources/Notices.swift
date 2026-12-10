import SwiftUI

/// Little notices: a small glass card in the page's corner to show a win, such as
/// how many ads Force Field stopped or a page that opened instantly, then fades away by itself
/// after a few seconds (or on a click). Rare by design: one at a time, a few minutes apart, and
/// Force Field's at most once per site. Settings › Appearance › Show Browser Alerts turns them off.
/// The card exists only while it's showing.
final class NoticeCenter: ObservableObject {
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let symbol: String     // an SF Symbol, in a small coloured tile
        let colors: [Color]
        let title: String
        let detail: String
        /// Longer notices wrap onto more lines, sit in a wider card and stay up longer.
        var long = false
    }

    @Published private(set) var current: Notice?
    private static let green = [Color(red: 0.30, green: 0.82, blue: 0.45), Color(red: 0.12, green: 0.60, blue: 0.30)]
    private static let amber = [Color(red: 1.0, green: 0.72, blue: 0.25), Color(red: 0.93, green: 0.50, blue: 0.08)]
    private static let blue = [Color(red: 0.30, green: 0.62, blue: 1.0), Color(red: 0.10, green: 0.42, blue: 0.95)]
    private var hide: DispatchWorkItem?
    private static var lastShown = Date.distantPast
    private static var forceFieldSites: Set<String> = []
    private static var lastInstant = Date.distantPast

    private static var allowed: Bool {
        Prefs.bool(Prefs.showNotices) && Date().timeIntervalSince(lastShown) > Live.number("notices.gapSeconds", 180, min: 30, max: 3_600)
    }

    /// After a page loaded with a lot blocked (once per site per session).
    func forceField(blocked: Int, site: String) {
        guard blocked >= 15, !site.isEmpty, Self.allowed, !Self.forceFieldSites.contains(site) else { return }
        Self.forceFieldSites.insert(site)
        post(Notice(symbol: "shield.lefthalf.filled", colors: Self.green, title: Live.text("notice.forceField.title", "Force Field"),
                    detail: Live.text("notice.forceField.detail", "\(blocked.formatted()) ads and trackers stopped on this page",
                                      ["count": blocked.formatted()])))
    }

    /// Arriving at YouTube with Force Field on: an honest word that YouTube's ads can't always be
    /// stopped. Shown every time a tab arrives at YouTube (not for each video within it), whatever
    /// the other notices' limits, because it sets expectations rather than celebrating a win.
    func youTube() {
        // (Turning Browser Alerts off in Settings used to leave this one coming back every visit.)
        guard Prefs.bool(Prefs.showNotices) else { return }
        post(Notice(symbol: "exclamationmark.shield.fill", colors: Self.amber,
                    title: Live.text("notice.youtube.title", "Force Field on YouTube"),
                    detail: Live.text("notice.youtube.detail", "Ufolio can’t guarantee that Force Field blocks every ad on YouTube. This isn’t something Ufolio does wrong: YouTube often rolls out aggressive changes that ad blockers in other browsers struggle with too."),
                    long: true))
    }

    /// New mail in Cloak (the confirmation you're waiting for, usually): always shown, as it's
    /// what you're waiting on, unless notices are switched off.
    func cloakMail(from sender: String, subject: String) {
        guard Prefs.bool(Prefs.showNotices) else { return }
        post(Notice(symbol: "envelope.fill", colors: Self.blue,
                    title: Live.text("notice.cloak.title", "New in Cloak from \(sender)", ["sender": sender]),
                    detail: Live.text("notice.cloak.detail", "\(subject) — open Cloak in the toolbar to read it", ["subject": subject])))
    }

    /// A PushQuick announcement (see LivePack.swift): shown however recently another notice was,
    /// since each one is shown only once.
    func announce(title: String, detail: String, symbol: String?, color: String?) {
        let tile = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil ? $0 : nil } ?? "megaphone.fill"
        let colors = color == "green" ? Self.green : color == "amber" ? Self.amber : Self.blue
        post(Notice(symbol: tile, colors: colors, title: title, detail: detail, long: detail.count > 100))
    }

    /// A "turn off your ad blocker" message was removed from the page (always shown: you asked
    /// for it, or it's a site you said yes for before).
    func adWallRemoved() {
        guard Prefs.bool(Prefs.showNotices) else { return }
        post(Notice(symbol: "shield.lefthalf.filled", colors: Self.green,
                    title: Live.text("notice.adWall.title", "Force Field"),
                    detail: Live.text("notice.adWall.detail", "Removed a message asking you to turn off your ad blocker.")))
    }

    /// "We preloaded BBC because you visit it often. Preloading makes your favourite sites open faster."
    private static func headStartFrequent(_ site: String) -> String {
        Live.text("notice.headStart.frequent",
                  "We preloaded \(site) because you visit it often. Preloading makes your favourite sites open faster.",
                  ["site": site])
    }

    /// A page Ufolio had loaded ahead was swapped in: told once a day for each site (and at most
    /// every ten minutes in all). `host`: the site's address. `frequentSite`:
    /// its name, when it's one of the sites you visit most (otherwise it was loaded as you rested
    /// on a link).
    /// (Worked out only when the notice will show, and after the page is on screen: finding your
    /// most-visited sites can mean going through all of history.)
    func instant(host: String?, frequentSite: @escaping () -> String?) {
        guard Self.allowed, Date().timeIntervalSince(Self.lastInstant) > Live.number("notices.headStartGapSeconds", 600, min: 60, max: 86_400),
              Self.firstToday(host) else { return }
        Self.lastInstant = Date()
        Self.markToday(host)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.postHeadStart(frequentSite())
        }
    }

    /// The sites whose Head Start notice has shown today (site → day), kept only for today.
    private static let headStartDaysKey = "headStartNoticeDays"
    private static var today: String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        return "\(c.year ?? 0)-\(c.month ?? 0)-\(c.day ?? 0)"
    }
    private static func firstToday(_ host: String?) -> Bool {
        guard let host else { return true }
        return (UserDefaults.standard.dictionary(forKey: headStartDaysKey)?[host] as? String) != today
    }
    private static func markToday(_ host: String?) {
        guard let host else { return }
        let day = today
        var days = (UserDefaults.standard.dictionary(forKey: headStartDaysKey) as? [String: String] ?? [:]).filter { $0.value == day }
        days[host] = day
        UserDefaults.standard.set(days, forKey: headStartDaysKey)
    }

    private func postHeadStart(_ frequentSite: String?) {
        post(Notice(symbol: "bolt.fill", colors: Self.blue, title: Live.text("notice.headStart.title", "Head Start"),
                    detail: frequentSite.map(Self.headStartFrequent)
                        ?? Live.text("notice.headStart.link", "This page was preloaded before you clicked, so it opened faster.")))
    }

    /// A badge notice (see Badges): shown a moment after the page opens, so it never covers Head Start's.
    func badge(_ notice: Notice) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.post(notice) }
    }

    private func post(_ notice: Notice) {
        Self.lastShown = Date()
        withAnimation(LegacyFluidSwitch.spring) { current = notice }
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hide = work
        // Time to read it: a longer line stays up a little longer.
        DispatchQueue.main.asyncAfter(deadline: .now() + (notice.long ? 10 : max(3.4, Double(notice.detail.count) / 17)), execute: work)
    }

    /// Testing only (UFOLIO_NOTICE_TEST=1): a sample notice a few seconds after the window opens.
    func showSampleIfAsked() {
        guard let which = ProcessInfo.processInfo.environment["UFOLIO_NOTICE_TEST"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if which == "headstart" {
                Self.lastInstant = .distantPast
                self.post(Notice(symbol: "bolt.fill", colors: Self.blue, title: "Head Start",
                                 detail: Self.headStartFrequent("BBC")))
                return
            }
            self.post(Notice(symbol: "shield.lefthalf.filled", colors: Self.green, title: "Force Field", detail: "32 ads and trackers stopped on this page"))
        }
    }

    /// Whether the notice's words are cut off (three lines in the narrow card): clicking opens it.
    private static func isCut(_ notice: Notice) -> Bool { !notice.long && notice.detail.count > 100 }

    /// A click: a cut-off notice opens to show all its words (and stays up to be read); any other
    /// notice, or one already open, goes away.
    func tapped() {
        guard var notice = current, Self.isCut(notice) else { dismiss(); return }
        notice.long = true
        withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) { current = notice }
        hideLater(after: 12)
    }

    /// The pointer resting on a notice keeps it up; it leaves a few seconds after the pointer does.
    func holding(_ inside: Bool) {
        guard current != nil else { return }
        if inside { hide?.cancel() } else { hideLater(after: 3) }
    }

    private func hideLater(after seconds: Double) {
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.dismiss() }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    func dismiss() {
        hide?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { current = nil }
    }
}

/// Where notices appear: the page's bottom-right corner, with "Update ready" above any other.
struct NoticeHost: View {
    @ObservedObject var center: NoticeCenter

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            HolidayNoticeHost()
                .padding(.horizontal, 14)
            UpdateNoticeHost()
                .padding(.horizontal, 14)
                .padding(.bottom, center.current == nil ? 14 : 0)
            if let notice = center.current {
                Group {
                    if #available(macOS 26.0, *), !NoticeMotion.reduced {
                        // Liquid Glass: a drop of glass appears and flows open into the card.
                        GlassNotice(notice: notice)
                            .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
                    } else {
                        NoticeCard(notice: notice)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .id(notice.id)
                .onTapGesture { center.tapped() }
                .onHover { center.holding($0) }
                .padding([.horizontal, .bottom], 14)
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: center.current?.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
}

/// Reduce Motion, Ufolio's or the Mac's: notices simply appear, with no glass flowing open.
enum NoticeMotion {
    static var reduced: Bool {
        Prefs.bool(Prefs.reduceMotion) || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

/// The notice's words, set for reading on glass over any page: full-strength title, a softer but
/// still dark line under it, and a little air between lines. `shown` brings them in from a soft
/// blur, so they settle once the glass has opened rather than sliding about while it moves.
private struct NoticeText: View {
    let notice: NoticeCenter.Notice
    var shown = true

    /// The card's width for its words: short notices stay compact, longer ones widen, and the
    /// card grows as tall as the words need, so nothing is ever cut off.
    static func width(for notice: NoticeCenter.Notice) -> CGFloat {
        let length = notice.title.count + notice.detail.count
        return notice.long || length > 150 ? 380 : length > 80 ? 330 : 290
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(notice.detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary.opacity(0.78))
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Text("now").font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .opacity(shown ? 1 : 0)
        .blur(radius: shown ? 0 : 5)
        .offset(y: shown ? 0 : 3)
    }
}

/// Before macOS 26 (and with Reduce Motion): the frosted card, sliding up.
private struct NoticeCard: View {
    let notice: NoticeCenter.Notice

    var body: some View {
        HStack(spacing: 11) {
            IconTile(symbol: notice.symbol, colors: notice.colors, size: 30)
            NoticeText(notice: notice)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: NoticeText.width(for: notice))
        .fixedSize(horizontal: false, vertical: true)
        .ufolioGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .beforeLiquidGlass { $0.shadow(color: .black.opacity(0.22), radius: 14, y: 6) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

/// On macOS 26: the notice arrives as a small drop of Liquid Glass holding its icon, which flows
/// open into the card (the same glass morphing, so it reads as one piece), and then the words
/// fade in, sharp and still. All drawn by the system, so it costs next to nothing.
@available(macOS 26.0, *)
private struct GlassNotice: View {
    let notice: NoticeCenter.Notice
    @Namespace private var glass
    @State private var open = false
    @State private var wordsShown = false

    private var cardShape: RoundedRectangle { RoundedRectangle(cornerRadius: 18, style: .continuous) }

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            if open {
                HStack(spacing: 11) {
                    IconTile(symbol: notice.symbol, colors: notice.colors, size: 30)
                        .glassEffectID("icon", in: glass)
                    NoticeText(notice: notice, shown: wordsShown)
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
                .frame(width: NoticeText.width(for: notice))
                .fixedSize(horizontal: false, vertical: true)
                .glassEffect(.regular.interactive(), in: cardShape)
                .glassEffectID("notice", in: glass)
            } else {
                IconTile(symbol: notice.symbol, colors: notice.colors, size: 30)
                    .glassEffectID("icon", in: glass)
                    .padding(7)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .glassEffectID("notice", in: glass)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(notice.title): \(notice.detail)")
        .accessibilityAddTraits(.isStaticText)
        .task {
            // The drop lands, then flows open; the words follow once the glass has settled.
            try? await Task.sleep(for: .milliseconds(240))
            withAnimation(.smooth(duration: 0.55, extraBounce: 0.08)) { open = true }
            try? await Task.sleep(for: .milliseconds(280))
            withAnimation(.easeOut(duration: 0.35)) { wordsShown = true }
        }
    }
}
