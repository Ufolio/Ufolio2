import SwiftUI

/// "Update ready": a notice in the page's bottom-right corner, shown the same way as Head Start's
/// (on macOS 26 a drop of Liquid Glass that flows open), when a new version has downloaded (or,
/// with automatic installs off, when one is out). Restart Now installs it; Later puts it away
/// until Ufolio next opens, and so does leaving it: it goes by itself after 15 seconds (the
/// pointer resting on it keeps it up). A week after it was first ready, the update installs
/// itself the next time Ufolio quits. Sits above any other notice, never on top of it.
struct UpdateNoticeHost: View {
    @ObservedObject private var updater = Updater.shared
    @State private var working = false
    @State private var hovering = false

    /// Testing only (UFOLIO_UPDATE_TEST=<version>): the card for an update that isn't really there.
    private static let testVersion = ProcessInfo.processInfo.environment["UFOLIO_UPDATE_TEST"]

    private var version: String? {
        if let test = Self.testVersion { return test }
        switch updater.state {
        case .ready(let v): return v
        case .available(let v) where !Prefs.bool(Prefs.autoInstallUpdates): return v
        case .downloading(let v, _) where working: return v
        // Looking for (or fetching) a newer one while one waits: the waiting one stays offered,
        // instead of the notice sliding away and back every few hours.
        default: return updater.waitingVersion
        }
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if let version, updater.noticeDismissed != version {
                Group {
                    if #available(macOS 26.0, *), !NoticeMotion.reduced {
                        GlassUpdateCard(content: content(version))
                            .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
                    } else {
                        content(version)
                            .ufolioGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .beforeLiquidGlass { $0.shadow(color: .black.opacity(0.22), radius: 14, y: 6) }
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .id(version)
                .onHover { hovering = $0 }
                // A flick to the right puts it away, as with the Mac's own notifications.
                .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.width > 30 { later(version) } })
                .task(id: version) { await hideByItself(version) }
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: version.map { updater.noticeDismissed != $0 } ?? false)
    }

    private var ready: Bool {
        if Self.testVersion != nil { return true }
        if case .ready = updater.state { return true }
        return updater.waitingVersion != nil && !working
    }

    private var detail: String {
        if !ready { return working ? Live.text("update.downloading", "Downloading…") : Live.text("update.available", "A new version is out. Install it now: your tabs come back.") }
        if updater.pastDeadline { return Live.text("update.overdue", "Restart to install it now. Otherwise it installs itself when Ufolio next restarts.") }
        if let due = updater.installDeadline {
            let date = due.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            return Live.text("update.readyBy", "Restart to install it. It takes a moment and your tabs come back. Installs itself on restart after \(date).", ["date": date])
        }
        return Live.text("update.ready", "Restart to install it. It takes a moment and your tabs come back.")
    }

    private func content(_ version: String) -> UpdateCardContent {
        UpdateCardContent(
            title: ready ? Live.text("update.readyTitle", "Update Ready") : Live.text("update.availableTitle", "Update Available"),
            version: "Ufolio \(version)",
            detail: detail,
            primary: ready ? Live.text("update.restartButton", "Restart Now") : Live.text("update.installButton", "Install"),
            primaryEnabled: !(working && !ready),
            later: Live.text("update.laterButton", "Later"),
            onPrimary: install,
            onLater: { later(version) })
    }

    private func later(_ version: String) {
        withAnimation(.easeOut(duration: 0.25)) { updater.noticeDismissed = version }
    }

    /// Gone after 15 seconds, unless the pointer is on it or it's downloading; then a few seconds
    /// after the pointer leaves.
    private func hideByItself(_ version: String) async {
        try? await Task.sleep(for: .seconds(15))
        while !Task.isCancelled, hovering || working {
            try? await Task.sleep(for: .seconds(3))
        }
        guard !Task.isCancelled else { return }
        later(version)
    }

    private func install() {
        guard Self.testVersion == nil else { return }
        if ready { updater.restartToUpdate(); return }
        working = true
        Task {
            await updater.download()
            if case .ready = updater.state { updater.restartToUpdate() }
            working = false
        }
    }
}

/// The card's words and buttons: the app's icon, "Update Ready" and the version, a line on what
/// happens, then Later and Restart Now side by side, the same size.
struct UpdateCardContent: View {
    let title: String
    let version: String
    let detail: String
    let primary: String
    let primaryEnabled: Bool
    let later: String
    let onPrimary: () -> Void
    let onLater: () -> Void
    var wordsShown = true

    static let width: CGFloat = 330

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 11) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                words
            }
            HStack(spacing: 8) {
                button(later, prominent: false, action: onLater)
                button(primary, prominent: true, action: onPrimary)
                    .disabled(!primaryEnabled)
            }
            .opacity(wordsShown ? 1 : 0)
        }
        .padding(.horizontal, 12).padding(.top, 11).padding(.bottom, 12)
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title), \(version)")
    }

    private var words: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(version).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Text(detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary.opacity(0.78))
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Text("now").font(.system(size: 10.5)).foregroundStyle(.secondary)
        }
        .opacity(wordsShown ? 1 : 0)
        .blur(radius: wordsShown ? 0 : 5)
        .offset(y: wordsShown ? 0 : 3)
    }

    /// Both buttons fill half the card, so they're always the same size.
    @ViewBuilder
    private func button(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        let label = Text(title).font(.system(size: 12.5, weight: prominent ? .semibold : .regular)).frame(maxWidth: .infinity)
        if #available(macOS 26.0, *) {
            if prominent {
                Button(action: action) { label }.buttonStyle(.glassProminent).controlSize(.large)
            } else {
                Button(action: action) { label }.buttonStyle(.glass).controlSize(.large)
            }
        } else {
            if prominent {
                Button(action: action) { label }.buttonStyle(.borderedProminent).controlSize(.large)
            } else {
                Button(action: action) { label }.buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    func hidingWords() -> UpdateCardContent {
        var copy = self
        copy.wordsShown = false
        return copy
    }
}

/// On macOS 26: like Head Start's notice, a small drop of Liquid Glass holding the app's icon
/// flows open into the card, then the words and buttons fade in.
@available(macOS 26.0, *)
private struct GlassUpdateCard: View {
    let content: UpdateCardContent
    @Namespace private var glass
    @State private var open = false
    @State private var wordsShown = false

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            if open {
                (wordsShown ? content : content.hidingWords())
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .glassEffectID("update", in: glass)
            } else {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 32, height: 32)
                    .padding(7)
                    .glassEffect(.regular, in: Circle())
                    .glassEffectID("update", in: glass)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(240))
            withAnimation(.smooth(duration: 0.55, extraBounce: 0.08)) { open = true }
            try? await Task.sleep(for: .milliseconds(280))
            withAnimation(.easeOut(duration: 0.35)) { wordsShown = true }
        }
    }
}
