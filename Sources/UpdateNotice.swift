import SwiftUI

/// "Update ready": a notification that drops down under the toolbar, like one on an iPhone, when
/// a new version has downloaded (or, with automatic installs off, when one is out). Restart Now
/// installs it; Later puts it away until Ufolio next opens. A week after it was first ready,
/// the update installs itself the next time Ufolio quits.
struct UpdateNoticeHost: View {
    @ObservedObject private var updater = Updater.shared
    @State private var working = false

    private var version: String? {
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
        ZStack(alignment: .top) {
            if let version, updater.noticeDismissed != version {
                card(version)
                    .id(version)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: version.map { updater.noticeDismissed != $0 } ?? false)
    }

    private var ready: Bool {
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

    private func card(_ version: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 38, height: 38)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(ready ? Live.text("update.readyTitle", "Update Ready") : Live.text("update.availableTitle", "Update Available")).font(.system(size: 13, weight: .semibold))
                    Text("Ufolio \(version)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 6) {
                Button(ready ? Live.text("update.restartButton", "Restart Now") : Live.text("update.installButton", "Install")) { install() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(working && !ready)
                Button(Live.text("update.laterButton", "Later")) { updater.noticeDismissed = version }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .frame(width: 440)
        .ufolioGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        // A flick upwards puts it away, as on an iPhone.
        .gesture(DragGesture(minimumDistance: 12).onEnded { if $0.translation.height < -12 { updater.noticeDismissed = version } })
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(ready ? "Update ready" : "Update available"), Ufolio \(version)")
    }

    private func install() {
        if ready { updater.restartToUpdate(); return }
        working = true
        Task {
            await updater.download()
            if case .ready = updater.state { updater.restartToUpdate() }
            working = false
        }
    }
}
