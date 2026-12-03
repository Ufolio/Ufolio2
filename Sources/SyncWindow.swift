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
                NotificationCenter.default.post(name: SetupGuide.showSync, object: nil)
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
    @State private var hoverSync = false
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
                        Text("Ufolio Sync").font(.system(size: 28, weight: .bold, design: .rounded))
                        SyncStatusLine(sync: sync).font(.system(size: 13))
                    }
                    Button { Task { await sync.sync() } } label: {
                        HStack(spacing: 8) {
                            if sync.status == .syncing { ProgressView().controlSize(.small).tint(.white) }
                            else { Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12.5, weight: .bold)) }
                            Text(sync.status == .syncing ? "Syncing…" : "Sync Now").font(.system(size: 14, weight: .semibold))
                        }
                        .frame(width: 180, height: 40)
                        .foregroundStyle(.white)
                        .background(
                            RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.accentColor.gradient)
                                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(LinearGradient(colors: [Color.white.opacity(hoverSync ? 0.26 : 0.18), .clear], startPoint: .top, endPoint: .center)))
                                .shadow(color: Color.accentColor.opacity(hoverSync ? 0.45 : 0.28), radius: hoverSync ? 14 : 8, y: 5)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(sync.status == .syncing)
                    .onHover { h in withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { hoverSync = h } }

                    section("Your Macs") {
                        VStack(spacing: 6) { ForEach(sync.devices) { DeviceRow(device: $0) } }
                    }
                    section("What syncs") {
                        VStack(spacing: 6) { ForEach(UfolioSync.Kind.allCases) { SyncToggleCard(kind: $0) } }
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
                     : "Seen \(SyncStatusLine.ago(device.seen)) · \(device.tabs.count) open tab\(device.tabs.count == 1 ? "" : "s")")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if !device.isThisMac && hovering {
                Button { UfolioSync.shared.forget(device) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Remove this Mac from Ufolio Sync")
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
            case .syncing: Text("Syncing…").foregroundStyle(.secondary)
            case .failed(let message): Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            case .upToDate:
                Label("Up to date · " + Self.ago(sync.lastSynced ?? Date()), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.55))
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
                Image(systemName: "arrow.triangle.2.circlepath.icloud")
                    .font(.system(size: 14.5, weight: .regular))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(Color.primary.opacity(hovering || showing ? 0.9 : 0.7))
                    .symbolEffect(.pulse, options: .repeating, isActive: sync.status == .syncing)
                    .frame(width: ToolbarTile.size.width, height: ToolbarTile.size.height)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(showing ? 0.12 : (hovering ? 0.07 : 0))))
                    .overlay(alignment: .topTrailing) {
                        if case .failed = sync.status { Circle().fill(.orange).frame(width: 6, height: 6).offset(x: -3, y: 4) }
                        else if sync.status == .needsICloud { Circle().fill(.orange).frame(width: 6, height: 6).offset(x: -3, y: 4) }
                    }
                    .contentShape(Rectangle())
                    .onHover { hovering = $0 }
            }
            .buttonStyle(.plain)
            .help("Ufolio Sync")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                SyncPopover(model: model) { showing = false }
            }
        }
    }
}

private struct SyncPopover: View {
    let model: BrowserModel
    let close: () -> Void
    @ObservedObject private var sync = UfolioSync.shared

    private var others: [UfolioSync.Device] { sync.devices.filter { !$0.isThisMac } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                MiniSaucer(size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ufolio Sync").font(.system(size: 14, weight: .semibold, design: .rounded))
                    SyncStatusLine(sync: sync).font(.system(size: 11.5)).labelStyle(.titleOnly)
                }
                Spacer()
                Button { Task { await sync.sync() } } label: {
                    Image(systemName: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeating, isActive: sync.status == .syncing)
                }
                .buttonStyle(.borderless)
                .help("Sync Now")
            }
            .padding(14)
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
                            ForEach(device.tabs.prefix(25), id: \.self) { tab in
                                RemoteTabRow(tab: tab) {
                                    model.open(tab.url, inNewTab: true)
                                    close()
                                }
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
        .help(tab.url.absoluteString)
    }
}
