import SwiftUI
import AppKit

// MARK: - The window

/// Ufolio Sync's own window, for managing it once it's set up. (Setting up happens in the
/// setup guide, in the browser window.)
enum SyncWindow {
    private static var window: NSWindow?

    static func show() {
        DispatchQueue.main.async {
            guard UfolioSync.shared.isOn else {
                // The guide shows in a browser window: with none open, nothing used to happen.
                let post = { NotificationCenter.default.post(name: SetupGuide.showSync, object: nil) }
                if BrowserModel.hasVisibleWindow { post() } else {
                    WindowOpener.ensureWindow()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: post)
                }
                return
            }
            let w = window ?? make()
            window = w
            if !w.isVisible { centre(w) }
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        }
    }

    private static func make() -> NSWindow {
        let controller = NSHostingController(rootView: SyncManage())
        let w = NSWindow(contentViewController: controller)
        w.title = "Ufolio Sync"
        w.identifier = NSUserInterfaceItemIdentifier("sync")
        w.styleMask = [.titled, .closable, .fullSizeContentView]
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        w.setContentSize(NSSize(width: 480, height: 640))
        return w
    }

    private static func centre(_ w: NSWindow) {
        let size = w.frame.size
        let anchor = (BrowserModel.frontmostNormal?.window ?? NSApp.mainWindow)?.frame
            ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var origin = NSPoint(x: anchor.midX - size.width / 2, y: anchor.midY - size.height / 2)
        if let screen = NSScreen.main?.visibleFrame {
            origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
            origin.y = min(max(origin.y, screen.minY), screen.maxY - size.height)
        }
        w.setFrameOrigin(origin)
    }

    static func close() { window?.close() }
}

// MARK: - Managing

private struct SyncManage: View {
    @ObservedObject private var sync = UfolioSync.shared
    @State private var confirmStop = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            VisualEffect(material: .fullScreenUI, blending: .behindWindow)
            RadialGradient(colors: [Color(hue: 0.56, saturation: 0.55, brightness: 0.85).opacity(scheme == .dark ? 0.4 : 0.5), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 600)
            RadialGradient(colors: [Color(hue: 0.7, saturation: 0.5, brightness: 0.8).opacity(scheme == .dark ? 0.3 : 0.4), .clear],
                           center: .bottomTrailing, startRadius: 0, endRadius: 600)
            ScrollView {
                VStack(spacing: 18) {
                    SyncBeam(active: sync.isOn)
                        .frame(height: 170)
                        .scaleEffect(0.9)
                    VStack(spacing: 6) {
                        Text("Ufolio Sync").font(.system(size: 28, weight: .bold))
                        SyncStatusLine(sync: sync).font(.system(size: 13))
                        // iCloud Drive off: a way to fix it here too (only the toolbar's popover had one).
                        if sync.status == .needsICloud {
                            Button("Open iCloud Settings…") {
                                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings*iCloud")!)
                            }
                            .buttonStyle(.link).font(.system(size: 12.5))
                        }
                    }
                    if sync.status == .needsCode {
                        PairingEntry(sync: sync)
                    } else {
                        SyncNowButton()
                    }

                    section("Your Macs") {
                        VStack(spacing: 6) {
                            ForEach(sync.devices) { DeviceRow(device: $0) }
                            // (The heading used to sit over nothing until the first sync finished,
                            // or for good with iCloud Drive off.)
                            if sync.devices.isEmpty {
                                Text(sync.status == .needsICloud ? "Turn on iCloud Drive to see your Macs here."
                                     : sync.status == .syncing ? "Looking for your Macs…" : "Your Macs appear here once they’ve synced.")
                                    .font(.system(size: 12)).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.vertical, 10)
                            }
                        }
                    }
                    section("What syncs") {
                        VStack(spacing: 6) { ForEach(UfolioSync.Kind.allCases) { SyncToggleCard(kind: $0) } }
                    }
                    if sync.status != .needsCode, let code = SyncLock.code {
                        section("Pairing code") { PairingCodeCard(code: code) }
                    }
                    Button("Stop Syncing…") { confirmStop = true }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 24)
                }
                .padding(.horizontal, 34)
                .padding(.top, 34)
            }
            .scrollIndicators(.never)
        }
        .ignoresSafeArea()
        .frame(width: 480, height: 640)
        .confirmationDialog("Stop syncing this Mac?", isPresented: $confirmStop) {
            Button("Stop Syncing") { sync.turnOff(removeThisMac: false); SyncWindow.close() }
            Button("Stop and Remove This Mac from iCloud", role: .destructive) { sync.turnOff(removeThisMac: true); SyncWindow.close() }
        } message: {
            Text("Everything stays on this Mac. Removing it from iCloud means your other Macs stop seeing its tabs.")
        }
        .task { if sync.devices.isEmpty { await sync.sync() } }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(1.4)
                .foregroundStyle(Color.accentColor.opacity(0.9))
                .padding(.leading, 4)
            content()
        }
    }
}

private struct DeviceRow: View {
    let device: UfolioSync.Device
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: device.laptop ? "laptopcomputer" : "desktopcomputer")
                .font(.system(size: 20, weight: .light)).symbolRenderingMode(.hierarchical)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(device.name).font(.system(size: 13.5, weight: .semibold))
                    if device.isThisMac {
                        Text("THIS MAC").font(.system(size: 9, weight: .heavy)).tracking(0.8)
                            .foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.accentColor.gradient))
                    }
                }
                Text(device.isThisMac ? "Synced " + SyncStatusLine.ago(device.seen)
                     : "Seen \(SyncStatusLine.ago(device.seen)) · \(counted(device.tabs.count, "open tab"))")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if !device.isThisMac && hovering {
                Button { UfolioSync.shared.forget(device) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                // (No tooltip: the row vanishes under the pointer when clicked, which crashes SwiftUI.)
                .accessibilityLabel("Remove this Mac from Ufolio Sync")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(hovering ? 0.07 : 0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
        .onHover { hovering = $0 }
    }
}

/// "Up to date · 2 minutes ago", and so on.
struct SyncStatusLine: View {
    @ObservedObject var sync: UfolioSync

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            switch sync.status {
            case .off: Text("Off").foregroundStyle(.secondary)
            case .needsICloud: Label("Turn on iCloud Drive to sync", systemImage: "exclamationmark.icloud").foregroundStyle(.orange)
            case .needsCode: Label("Enter your pairing code to sync", systemImage: "key.fill").foregroundStyle(.orange)
            case .syncing: Text("Syncing…").foregroundStyle(.secondary)
            case .failed(let message): Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            case .upToDate:
                Label("Up to date · " + Self.ago(sync.lastSynced ?? Date()), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)   // the fixed pale green was hard to read in Light mode
            }
        }
    }

    static func ago(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 { return "just now" }
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - The toolbar button

/// Ufolio Sync in the toolbar (once it's set up): how it's doing, your Macs and their open tabs.
struct SyncToolbarButton: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject private var sync = UfolioSync.shared
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        if sync.isOn && !model.isPrivate {
            Button { showing.toggle() } label: {
                Image(systemName: "arrow.triangle.2.circlepath.icloud.fill")
                    .font(ToolbarIcon.font)
                    .foregroundStyle(hovering || showing ? ToolbarIcon.activeColor : ToolbarIcon.color)
                    .symbolEffect(.pulse, options: .repeating, isActive: sync.status == .syncing)
                    .toolbarButtonShape(hovering: hovering, pressed: showing)
                    .overlay(alignment: .topTrailing) {
                        if case .failed = sync.status { Circle().fill(.orange).frame(width: 6, height: 6).offset(x: -5, y: 5) }
                        else if sync.status == .needsICloud || sync.status == .needsCode { Circle().fill(.orange).frame(width: 6, height: 6).offset(x: -5, y: 5) }
                    }
                    .onHover { hovering = $0 }
            }
            .buttonStyle(.plain)
            .help("Ufolio Sync")
            .accessibilityLabel("Ufolio Sync")
            .butterPopover(isPresented: $showing) {
                SyncPopover(model: model) { showing = false }
            }
            .fluidTestOpens("sync", $showing)
        }
    }
}

private struct SyncPopover: View {
    let model: BrowserModel
    let close: () -> Void
    @ObservedObject private var sync = UfolioSync.shared
    @State private var spinning = false
    @State private var expanded: Set<String> = []

    private var others: [UfolioSync.Device] { sync.devices.filter { !$0.isThisMac } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                MiniSaucer(size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ufolio Sync").font(.system(size: 14, weight: .semibold))
                    SyncStatusLine(sync: sync).font(.system(size: 11.5)).labelStyle(.titleOnly)
                }
                Spacer()
                Button {
                    guard !spinning else { return }
                    spinning = true
                    Task {
                        async let minimum: Void = Task.sleep(nanoseconds: 900_000_000)
                        await sync.syncNow()
                        _ = try? await minimum
                        spinning = false
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeating, isActive: spinning || sync.status == .syncing)
                }
                .buttonStyle(.borderless)
                .help("Sync Now")
            }
            .padding(14)
            if sync.status == .needsCode {
                Button("Enter Pairing Code…") { SyncWindow.show(); close() }
                    .buttonStyle(.borderless).font(.system(size: 12)).padding(.horizontal, 14).padding(.bottom, 10)
            }
            if sync.status == .needsICloud {
                // Off: a way to fix it, not just the news.
                Button("Open iCloud Settings…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings*iCloud")!)
                    close()
                }
                .buttonStyle(.borderless).font(.system(size: 12)).padding(.horizontal, 14).padding(.bottom, 10)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if others.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "macbook.and.iphone").font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
                            Text("No other Macs yet").font(.system(size: 12.5, weight: .medium))
                            Text("Set up Ufolio Sync on your other Macs and their open tabs appear here.")
                                .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 18).padding(.horizontal, 10)
                    }
                    ForEach(others) { device in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: device.laptop ? "laptopcomputer" : "desktopcomputer")
                                Text(device.name).font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text(SyncStatusLine.ago(device.seen)).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.secondary)
                            if device.tabs.isEmpty {
                                Text("No open tabs").font(.system(size: 12)).foregroundStyle(.tertiary).padding(.leading, 4)
                            }
                            ForEach(device.tabs.prefix(expanded.contains(device.id) ? 80 : 12), id: \.self) { tab in
                                RemoteTabRow(tab: tab) {
                                    model.open(tab.url, inNewTab: true)
                                    close()
                                }
                            }
                            // The rest used to be left off without a word.
                            if device.tabs.count > 12 && !expanded.contains(device.id) {
                                Button("Show \(device.tabs.count - 12) More") { expanded.insert(device.id) }
                                    .buttonStyle(.borderless).font(.system(size: 11.5)).padding(.leading, 6)
                            }
                        }
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: 340)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("Manage Ufolio Sync…") { close(); SyncWindow.show() }
                    .buttonStyle(.borderless)
                Spacer()
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
        .frame(width: 330)
    }
}

private struct RemoteTabRow: View {
    let tab: SyncFile.Tab
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.butterOpenCount) private var opens

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Favicon(url: tab.url, size: 16)
                VStack(alignment: .leading, spacing: 0) {
                    Text(tab.title.isEmpty ? (tab.url.host ?? tab.url.absoluteString) : tab.title)
                        .font(.system(size: 12.5)).lineLimit(1)
                    Text(tab.url.host ?? "").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(hovering ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .onChange(of: opens) { hovering = false }
        .accessibilityHint(tab.url.absoluteString)   // (no tooltip: the popover closes under it)
    }
}

/// Sync Now: the arrows spin and a shimmer sweeps across while it syncs (for at least a moment,
/// so a quick sync still shows), then a tick.
struct SyncNowButton: View {
    @ObservedObject private var sync = UfolioSync.shared
    private enum Phase { case idle, loading, done }
    @State private var phase: Phase = .idle
    @State private var hovering = false
    @State private var sweep: CGFloat = -1

    var body: some View {
        Button(action: start) {
            HStack(spacing: 8) {
                Image(systemName: phase == .done ? "checkmark" : "arrow.triangle.2.circlepath")
                    .font(.system(size: 12.5, weight: .bold))
                    .symbolEffect(.rotate, options: .repeating, isActive: phase == .loading)
                    .contentTransition(.symbolEffect(.replace))
                Text(phase == .loading ? "Syncing…" : phase == .done ? "Up to Date" : "Sync Now")
                    .font(.system(size: 14, weight: .semibold))
                    .contentTransition(.interpolate)
            }
            .frame(width: 180, height: 40)
            .foregroundStyle(.white)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(phase == .done ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(Color.accentColor.gradient))
                    .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(LinearGradient(colors: [Color.white.opacity(hovering ? 0.26 : 0.18), .clear], startPoint: .top, endPoint: .center)))
                    // The shimmer travelling across while it syncs.
                    .overlay {
                        if phase == .loading {
                            GeometryReader { geo in
                                LinearGradient(colors: [.clear, .white.opacity(0.45), .clear], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: geo.size.width * 0.45)
                                    .offset(x: sweep * geo.size.width)
                                    .blendMode(.plusLighter)
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .onAppear {
                                sweep = -0.5
                                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: false)) { sweep = 1.05 }
                            }
                        }
                    }
                    .shadow(color: (phase == .done ? Color.green : Color.accentColor).opacity(hovering || phase == .loading ? 0.45 : 0.28),
                            radius: hovering || phase == .loading ? 14 : 8, y: 5)
            )
            .scaleEffect(phase == .loading ? 0.97 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { hovering = h } }
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: phase)
    }

    private func start() {
        guard phase != .loading else { return }
        phase = .loading
        Task {
            async let minimum: Void = Task.sleep(nanoseconds: 1_200_000_000)
            await sync.syncNow()
            _ = try? await minimum
            // Only a real success shows a tick (it said "Up to Date" with iCloud Drive off).
            guard sync.status == .upToDate else { phase = .idle; return }
            phase = .done
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            phase = .idle
        }
    }
}

/// This Mac's pairing code, to type on your other Macs: hidden until you ask to see it.
private struct PairingCodeCard: View {
    let code: String
    @State private var shown = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "lock.fill").font(.system(size: 17)).foregroundStyle(Color.accentColor).frame(width: 30)
                Text(shown ? code : "••••-••••-••••-••••")
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                Spacer()
                Button(shown ? "Hide" : "Show") { shown.toggle() }.buttonStyle(.borderless)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                }
                .buttonStyle(.borderless)
            }
            Text("Everything Ufolio syncs is encrypted with this code before it reaches iCloud, so only your Macs can read it. Type it on your other Macs to sync with them.")
                .font(.system(size: 11.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

/// Your other Macs already sync, encrypted: this Mac needs their pairing code once.
private struct PairingEntry: View {
    @ObservedObject var sync: UfolioSync
    @State private var typed = ""
    @State private var wrong = false
    @State private var checking = false

    var body: some View {
        VStack(spacing: 10) {
            Text("Your other Macs encrypt what they sync. Type the pairing code shown on one of them, in Ufolio Sync, to join them.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                // Frosted like the cards around it (the standard field was a heavy black box here).
                TextField("XXXX-XXXX-XXXX-XXXX", text: $typed)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(width: 230)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(wrong ? Color.orange.opacity(0.8) : Color.primary.opacity(0.14), lineWidth: 1))
                    .onSubmit(pair)
                    .onChange(of: typed) { wrong = false }
                Button(checking ? "Checking…" : "Pair", action: pair)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(checking || SyncLock.normalized(typed) == nil)
            }
            if wrong {
                Text("That code doesn’t match. Check it on your other Mac.")
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
            }
        }
    }

    private func pair() {
        guard !checking, SyncLock.normalized(typed) != nil else { return }
        checking = true
        Task { @MainActor in
            let ok = await sync.pair(with: typed)
            checking = false
            wrong = !ok
        }
    }
}
