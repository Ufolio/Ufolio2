import SwiftUI
import UniformTypeIdentifiers
import Combine

/// The History center (⌘Y): everything you've visited, by day, filtered by when and by site, with search. Each
/// profile has its own history: it opens on the profile of the window you're using, and you can
/// switch at the top when you have more than one.
struct HistoryWindowView: View {
    @ObservedObject private var spaces = SpaceStore.shared
    @State private var profile: UUID? = BrowserModel.frontmostNormal?.profileID

    var body: some View {
        VStack(spacing: 0) {
            if !spaces.profiles.isEmpty {
                Picker("Profile", selection: $profile) {
                    Text("Default").tag(UUID?.none)
                    ForEach(spaces.profiles) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding([.horizontal, .top], 14)
            }
            HistoryWindowContent(history: HistoryStore.store(for: profile), profile: profile)
                .id(profile)
        }
        // A profile deleted while its history is showing: back to the default profile's (it
        // used to keep showing the deleted one's, and removing a page saved its file again).
        .onChange(of: spaces.profiles.map(\.id)) { _, ids in
            if let profile, !ids.contains(profile) { self.profile = nil }
        }
    }

    static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

/// What the History center shows: a stretch of time, a site, a search, an order.
private struct HistoryFilter: Equatable, Sendable {
    enum Period: String, CaseIterable, Identifiable, Sendable {
        case all, today, yesterday, week, month, older, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: return "All History"
            case .today: return "Today"
            case .yesterday: return "Yesterday"
            case .week: return "Last 7 Days"
            case .month: return "Last 30 Days"
            case .older: return "Older"
            case .custom: return "Choose Dates…"
            }
        }
        var symbol: String {
            switch self {
            case .all: return "clock"
            case .today: return "sun.max"
            case .yesterday: return "moon"
            case .week: return "calendar"
            case .month: return "calendar.badge.clock"
            case .older: return "archivebox"
            case .custom: return "calendar.day.timeline.left"
            }
        }
    }
    enum Order: String, Sendable { case newest, mostVisited }

    var query = ""
    var period = Period.all
    var from = Calendar.current.date(byAdding: .day, value: -7, to: Date()) ?? Date()
    var to = Date()
    var site: String?
    var order = Order.newest

    /// The times the period covers: from (inclusive) up to (not including).
    func range(now: Date = Date()) -> (from: Date, to: Date) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        let day: TimeInterval = 86_400
        switch period {
        case .all: return (.distantPast, .distantFuture)
        case .today: return (today, .distantFuture)
        case .yesterday: return (cal.date(byAdding: .day, value: -1, to: today) ?? today - day, today)
        case .week: return (now - 7 * day, .distantFuture)
        case .month: return (now - 30 * day, .distantFuture)
        case .older: return (.distantPast, now - 30 * day)
        case .custom:
            let a = cal.startOfDay(for: min(from, to)), b = cal.startOfDay(for: max(from, to))
            return (a, cal.date(byAdding: .day, value: 1, to: b) ?? b + day)
        }
    }
}

private struct HistoryResult: Sendable {
    var days: [(day: Date, entries: [HistoryEntry])] = []
    var flat: [HistoryEntry] = []
    var pages = 0
    /// Every page the filter shows (the list itself stops at 3,000).
    var ids: Set<String> = []
    var sites: [(site: String, visits: Int)] = []
}

/// The History center: when on the left (and your most visited sites in that time), the pages
/// on the right, searchable, newest first or most visited.
private struct HistoryWindowContent: View {
    /// Not observed: the list is worked out again (throttled, away from the main thread) when
    /// history changes; watching it redrew the whole window for every page visited meanwhile.
    let history: HistoryStore
    let profile: UUID?
    @ObservedObject private var closed = RecentlyClosed.shared
    @State private var filter = HistoryFilter()
    @State private var result = HistoryResult()
    @State private var ready = false
    @State private var revision = 0
    @State private var selection = Set<String>()
    @State private var confirmRemoveShown = false
    @FocusState private var searchFocused: Bool

    nonisolated private static func work(_ all: [HistoryEntry], _ filter: HistoryFilter) -> HistoryResult {
        let q = filter.query.trimmingCharacters(in: .whitespaces).lowercased()
        let (from, to) = filter.range()
        let inTime = all.filter { e in
            e.lastVisit >= from && e.lastVisit < to
                && (q.isEmpty || e.title.lowercased().contains(q) || e.url.absoluteString.lowercased().contains(q))
        }
        var bySite: [String: Int] = [:]
        for e in inTime { bySite[Domains.site(e.url.host ?? ""), default: 0] += e.visits }
        bySite[""] = nil
        var r = HistoryResult()
        r.sites = bySite.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(12).map { ($0.key, $0.value) }
        let shown = filter.site.map { site in inTime.filter { Domains.site($0.url.host ?? "") == site } } ?? inTime
        r.pages = shown.count
        r.ids = Set(shown.map(\.id))
        switch filter.order {
        case .mostVisited:
            r.flat = Array(shown.sorted { $0.visits > $1.visits || ($0.visits == $1.visits && $0.lastVisit > $1.lastVisit) }.prefix(3000))
        case .newest:
            let cal = Calendar.current
            var groups: [Date: [HistoryEntry]] = [:]
            for e in shown.sorted(by: { $0.lastVisit > $1.lastVisit }).prefix(3000) {
                groups[cal.startOfDay(for: e.lastVisit), default: []].append(e)
            }
            r.days = groups.keys.sorted(by: >).map { ($0, groups[$0] ?? []) }
        }
        return r
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 220)
            Divider()
            VStack(spacing: 0) {
                header
                Divider()
                list
            }
        }
        .background(VisualEffect(material: .underWindowBackground, blending: .behindWindow).ignoresSafeArea())
        // ⌘F: to the search field.
        .background { Button("") { searchFocused = true }.keyboardShortcut("f").hidden() }
        .frame(width: 1000, height: 700)   // one size, as it opens: not resized
        .hushDialogs(DialogHost.history)
        .task(id: "\(revision)|\(filter.query)|\(filter.period)|\(filter.from)|\(filter.to)|\(filter.site ?? "")|\(filter.order)") {
            if ready { try? await Task.sleep(nanoseconds: 150_000_000) }   // a pause in typing
            guard !Task.isCancelled else { return }
            let all = Array(history.entries.values), f = filter
            let worked = await Task.detached(priority: .userInitiated) { Self.work(all, f) }.value
            guard !Task.isCancelled else { return }
            result = worked
            ready = true
        }
        .onReceive(history.$entries.dropFirst().throttle(for: .seconds(0.5), scheduler: RunLoop.main, latest: true)) { _ in revision += 1 }
    }

    // MARK: Left: when, and which site

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                SectionLabel("When")
                ForEach(HistoryFilter.Period.allCases) { period in
                    SideRow(symbol: period.symbol, title: period.title, selected: filter.period == period) {
                        filter.period = period
                    }
                    if period == .custom && filter.period == .custom {
                        VStack(alignment: .leading, spacing: 6) {
                            DatePicker("From", selection: $filter.from, in: ...Date(), displayedComponents: .date)
                            DatePicker("To", selection: $filter.to, in: ...Date(), displayedComponents: .date)
                        }
                        .datePickerStyle(.field)
                        .font(.system(size: 12))
                        .padding(.leading, 30).padding(.trailing, 8).padding(.vertical, 4)
                    }
                }
                let closedTabs = Array(closed.tabs.filter { $0.profile == profile }.prefix(8))
                if !closedTabs.isEmpty {
                    SectionLabel("Recently Closed").padding(.top, 14)
                    ForEach(closedTabs) { tab in
                        SideRow(url: tab.url, title: tab.title, selected: false) { reopen(tab) }
                            .help(tab.url.absoluteString)
                            .accessibilityHint("Reopens this tab")
                    }
                }
                if !result.sites.isEmpty {
                    SectionLabel("Most Visited Sites").padding(.top, 14)
                    ForEach(result.sites, id: \.site) { item in
                        SideRow(url: URL(string: "https://\(item.site)"), title: item.site, count: item.visits,
                                selected: filter.site == item.site) {
                            filter.site = filter.site == item.site ? nil : item.site
                        }
                        .contextMenu {
                            Button { history.remove(site: item.site); if filter.site == item.site { filter.site = nil } } label: {
                                Label("Remove All from \(item.site)", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    // MARK: Right: search, totals, order, then the pages

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search history", text: $filter.query).textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onExitCommand { filter.query = "" }   // Esc clears the search
                    .accessibilityLabel("Search history")
                if !filter.query.isEmpty {
                    Button { filter.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: 360)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
            if let site = filter.site {
                Button { filter.site = nil } label: {
                    Label(site, systemImage: "xmark").labelStyle(.titleAndIcon).font(.system(size: 11.5))
                }
                .buttonStyle(.bordered).controlSize(.small)
                .help("Show every site")
            }
            Spacer(minLength: 8)
            if ready {
                Text("\(result.pages) page\(result.pages == 1 ? "" : "s")")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).monospacedDigit()
            }
            Button { export() } label: { Image(systemName: "square.and.arrow.up") }
                .help("Export the pages shown")
                .accessibilityLabel("Export History")
                .disabled(result.pages == 0)
            Picker("Order", selection: $filter.order) {
                Text("Newest").tag(HistoryFilter.Order.newest)
                Text("Most Visited").tag(HistoryFilter.Order.mostVisited)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if filter.period != .all || filter.site != nil || !filter.query.isEmpty {
                // Whatever's showing: a day, a stretch of time, a site, a search.
                Button("Remove \(result.pages) Page\(result.pages == 1 ? "" : "s")…") { confirmRemoveShown = true }
                    .disabled(result.pages == 0)
            } else {
                Button("Clear History…") { HushDialogs.clearHistory(in: .history) }
            }
        }
        .padding(14)
        .confirmationDialog("Remove \(result.pages) page\(result.pages == 1 ? "" : "s") from your history?",
                            isPresented: $confirmRemoveShown) {
            Button("Remove", role: .destructive) { remove(result.ids) }
        } message: {
            Text(removeShownMessage)
        }
    }

    /// Reopens a closed tab in a window of its profile (its sign-ins), else as a page.
    private func reopen(_ tab: ClosedTab) {
        if let model = BrowserModel.all.allObjects.first(where: { !$0.isPrivate && $0.profileID == profile && $0.window != nil }) {
            model.reopenClosedTab(tab)
            model.window?.makeKeyAndOrderFront(nil)
        } else {
            RecentlyClosed.shared.take(tab)   // off the list, as when a window reopens it
            HistoryRow.open([tab.url], newTab: true)
        }
    }

    /// Saves the pages showing (the current filter) as a spreadsheet file (CSV).
    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Ufolio History.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ids = result.ids
        let entries = history.entries.values.filter { ids.contains($0.id) }.sorted { $0.lastVisit > $1.lastVisit }
        Task.detached(priority: .userInitiated) {
            func cell(_ raw: String) -> String {
                // A page title starting with = + - or @ would run as a formula in a spreadsheet app.
                let s = raw.first.map { "=+-@\t\r".contains($0) } == true ? "'" + raw : raw
                return "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            let iso = ISO8601DateFormatter()
            var text = "Title,Address,Visits,Last Visit\n"
            for e in entries { text += "\(cell(e.title)),\(cell(e.url.absoluteString)),\(e.visits),\(iso.string(from: e.lastVisit))\n" }
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private var removeShownMessage: String {
        var parts: [String] = []
        if filter.period != .all { parts.append(filter.period == .custom ? "the dates you chose" : filter.period.title.lowercased()) }
        if let site = filter.site { parts.append("from \(site)") }
        if !filter.query.isEmpty { parts.append("matching “\(filter.query)”") }
        return "The pages shown (\(parts.joined(separator: ", "))) are removed from this Mac and your synced Macs."
    }

    @ViewBuilder private var list: some View {
        if !ready {
            Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if result.pages == 0 {
            VStack(spacing: 10) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 34, weight: .light)).foregroundStyle(.tertiary)
                Text(filter.query.isEmpty ? (filter.period == .all && filter.site == nil ? "No history yet" : "Nothing from this time")
                     : "Nothing matches “\(filter.query)”").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: $selection) {
                if filter.order == .newest {
                    ForEach(result.days, id: \.day) { group in
                        Section(header: Text(HistoryWindowView.dayTitle(group.day)).font(.system(size: 12, weight: .semibold))) {
                            ForEach(group.entries) { entry in HistoryRow(entry: entry, history: history, showsDate: false) }
                        }
                    }
                } else {
                    ForEach(result.flat) { entry in HistoryRow(entry: entry, history: history, showsDate: true) }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            // Select pages (⌘-click, ⇧-click) and press Delete to remove them all.
            .onDeleteCommand { removeSelected() }
            .contextMenu(forSelectionType: String.self) { ids in
                if ids.count == 1, let entry = entries(ids).first {
                    Button { HistoryRow.open([entry.url], newTab: false) } label: { Label("Open", systemImage: "arrow.up.forward.square") }
                    Button { HistoryRow.open([entry.url], newTab: true) } label: { Label("Open in New Tab", systemImage: "plus.square.on.square") }
                    Button("Copy Address") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(entry.url.absoluteString, forType: .string)
                    }
                    let site = Domains.site(entry.url.host ?? "")
                    Button { filter.site = site } label: { Label("Show Only This Site", systemImage: "line.3.horizontal.decrease.circle") }
                    Divider()
                    Button { remove(ids) } label: { Label("Remove from History", systemImage: "trash") }
                    if !site.isEmpty {
                        Button { history.remove(site: site); selection = [] } label: { Label("Remove All from \(site)", systemImage: "trash.slash") }
                    }
                } else if ids.count > 1 {
                    Button { open(ids) } label: { Label("Open \(ids.count) Pages in New Tabs", systemImage: "plus.square.on.square") }
                    Divider()
                    Button { remove(ids) } label: { Label("Remove \(ids.count) Pages", systemImage: "trash") }
                }
            } primaryAction: { ids in
                if ids.count == 1 { open(ids) }
            }
        }
    }

    private func entries(_ ids: Set<String>) -> [HistoryEntry] { ids.compactMap { history.entries[$0] } }

    private func remove(_ ids: Set<String>) {
        history.remove(ids: ids)
        selection.subtract(ids)
    }

    private func removeSelected() { remove(selection) }

    private func open(_ ids: Set<String>) {
        let urls = entries(ids).sorted { $0.lastVisit > $1.lastVisit }.map(\.url)
        HistoryRow.open(urls, newTab: ids.count > 1)
    }
}

private struct SectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 8).padding(.bottom, 4)
    }
}

private struct SideRow: View {
    var symbol: String?
    var url: URL?
    let title: String
    var count: Int?
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    init(symbol: String? = nil, url: URL? = nil, title: String, count: Int? = nil, selected: Bool, action: @escaping () -> Void) {
        self.symbol = symbol; self.url = url; self.title = title; self.count = count; self.selected = selected; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).frame(width: 18).foregroundStyle(selected ? Color.accentColor : .secondary)
                } else if let url {
                    Favicon(url: url, size: 16).frame(width: 18)
                }
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if let count { Text("\(count)").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit() }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.16) : hovering ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(count.map { "\(title), \($0) visits" } ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    let history: HistoryStore
    /// Most Visited lists pages from any day: each shows its date as well as its time.
    var showsDate = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            Favicon(url: entry.url, size: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title.isEmpty ? (entry.url.host ?? entry.url.absoluteString) : entry.title)
                    .lineLimit(1)
                Text(entry.url.host?.strippingWWW ?? entry.url.absoluteString)
                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if entry.visits > 1 {
                Text("\(entry.visits) visits").font(.system(size: 11)).foregroundStyle(.tertiary).monospacedDigit()
            }
            Text(entry.lastVisit.formatted(date: showsDate ? .abbreviated : .omitted, time: .shortened))
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .frame(minWidth: showsDate ? 120 : 60, alignment: .trailing)
            Button { history.remove(entry) } label: { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)   // the hidden × could remove a page by accident
                .accessibilityLabel("Remove from History")
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // VoiceOver reads a row as one: its title, site and when.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.title.isEmpty ? (entry.url.host ?? entry.url.absoluteString) : entry.title), \(entry.url.host?.strippingWWW ?? ""), \(entry.lastVisit.formatted(date: showsDate ? .abbreviated : .omitted, time: .shortened))")
        .accessibilityAction(named: "Remove from History") { history.remove(entry) }
    }

    /// Opens pages in the browser window (several go in new tabs).
    static func open(_ urls: [URL], newTab: Bool) {
        WindowOpener.ensureWindow()
        // If the browser window was closed it takes a moment to come back: wait for it, rather
        // than opening the page in a window that isn't there yet (which did nothing).
        func attempt(_ tries: Int) {
            if let model = BrowserModel.frontmostNormal, model.window != nil {
                for (i, url) in urls.enumerated() { model.open(url, inNewTab: newTab || i > 0) }
                model.window?.makeKeyAndOrderFront(nil)
            } else if tries < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { attempt(tries + 1) }
            }
        }
        attempt(0)
    }
}
