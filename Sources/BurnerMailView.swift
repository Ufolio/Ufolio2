import SwiftUI
import AppKit

/// The Burner Email button in the toolbar: an envelope, with a dot while new mail waits.
struct BurnerMailButton: View {
    @ObservedObject var model: BrowserModel
    @ObservedObject private var mail = BurnerMail.shared
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: mail.unread > 0 ? "envelope.badge.fill" : "envelope.fill")
                .font(ToolbarIcon.font)
                .foregroundStyle(hovering || showing ? ToolbarIcon.activeColor : ToolbarIcon.color)
                .symbolRenderingMode(.hierarchical)
                .contentTransition(.symbolEffect(.replace))
                .toolbarButtonShape(hovering: hovering, pressed: showing)
                .onHover { hovering = $0 }
        }
        .buttonStyle(.plain)
        .help(mail.account == nil ? "Cloak: a throwaway address for sign-ups"
              : mail.unread > 0 ? "Cloak: \(mail.unread) new" : "Cloak: \(mail.account!.address)")
        .accessibilityLabel(mail.unread > 0 ? "Cloak, \(mail.unread) new" : "Cloak")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            BurnerMailPanel(model: model)
        }
        .fluidTestOpens("burner", $showing)
        // ⌘K › Cloak opens it in the window you're using.
        .onReceive(NotificationCenter.default.publisher(for: BurnerMail.showAgain)) { _ in
            guard model.window?.isKeyWindow == true else { return }
            showing = true
        }
    }
}

/// The panel: your address, what you can do with it, and its inbox.
struct BurnerMailPanel: View {
    let model: BrowserModel
    @ObservedObject private var mail = BurnerMail.shared
    @State private var expanded: String?
    @State private var copied: String?
    init(model: BrowserModel, startExpanded: String? = nil) {
        self.model = model
        _expanded = State(initialValue: startExpanded)
    }
    @State private var fillFailed = false
    @State private var wantedName = ""
    @State private var confirmBurn = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 14)
            if let account = mail.account {
                addressCard(account)
                    .padding(.horizontal, 14)
                Divider().padding(.top, 14)
                inbox
            } else {
                start
            }
            footer
        }
        .frame(width: 380)
        .onAppear { mail.panelOpened() }
        .onDisappear { mail.panelClosed() }
        .animation(.smooth(duration: 0.28), value: mail.account)
        .animation(.smooth(duration: 0.28), value: mail.messages)
        .animation(.smooth(duration: 0.22), value: expanded)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 1.0, green: 0.55, blue: 0.30), Color(red: 0.93, green: 0.27, blue: 0.36)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                Image(systemName: "envelope.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "flame.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: 5, y: 4)
                    }
            }
            .frame(width: 36, height: 36)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
            VStack(alignment: .leading, spacing: 1) {
                Text("Cloak").font(.system(size: 15, weight: .semibold))
                Text("A throwaway address for sign-ups. Free.")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    // MARK: No address yet

    private var start: some View {
        VStack(spacing: 14) {
            Text("Keep your real inbox private. Use a Cloak address to sign up, collect the confirmation email here, then burn it.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            TextField("Name (optional)", text: $wantedName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await mail.create(name: wantedName) } }
                .help("Start the address with a name you choose, like shopping or newsletters")
                .accessibilityLabel("Address name, optional")
            Button {
                Task { await mail.create(name: wantedName) }
            } label: {
                HStack(spacing: 7) {
                    if mail.phase == .working { ProgressView().controlSize(.small) }
                    else { Image(systemName: "sparkles") }
                    Text(mail.phase == .working ? "Creating…" : "Create Cloak Address")
                }
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(mail.phase == .working)
            if case .failed(let reason) = mail.phase { failure(reason) }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
    }

    // MARK: The address

    private func addressCard(_ account: BurnerMail.Account) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(account.address)
                    .font(.system(size: 13.5, weight: .medium, design: .rounded))
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                pill(copied == account.address ? "Copied" : "Copy",
                     symbol: copied == account.address ? "checkmark" : "doc.on.doc", prominent: true) {
                    copy(account.address)
                }
                .help("Copy the address")
            }
            .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.06)))

            HStack(spacing: 6) {
                pill(fillFailed ? "No email field" : "Fill on Page", symbol: fillFailed ? "exclamationmark.circle" : "text.cursor") {
                    Task {
                        copy(account.address)   // also ready to paste elsewhere
                        let filled = await mail.fill(in: model.selectedTab)
                        if !filled {
                            fillFailed = true
                            try? await Task.sleep(nanoseconds: 1_800_000_000)
                            fillFailed = false
                        }
                    }
                }
                .help("Put the address in the email field on this page (and copy it)")
                pill("New Address", symbol: "arrow.clockwise") { Task { await mail.create() } }
                    .help("Burn this address and make a new one")
                    .disabled(mail.phase == .working)
                Spacer()
                pill("Burn", symbol: "flame", tint: .red) { confirmBurn = true }
                    .help("Delete this address and its inbox for good")
                    .confirmationDialog("Burn \(account.address)?", isPresented: $confirmBurn) {
                        Button("Burn Address", role: .destructive) { Task { await mail.burn() } }
                    } message: {
                        Text("The address and every email in it are deleted. This can't be undone.")
                    }
            }
            if case .failed(let reason) = mail.phase { failure(reason) }
        }
    }

    // MARK: Inbox

    private var inbox: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Inbox").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                if mail.unread > 0 {
                    Text("\(mail.unread)")
                        .font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor))
                }
                Spacer()
                LiveDot()
                Text("Live").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 6)

            if mail.messages.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.tertiary)
                        .symbolEffect(.pulse, options: .repeating)
                    Text("Waiting for mail").font(.system(size: 13, weight: .medium))
                    Text("Emails sent to this address appear here within seconds.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .transition(.opacity)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(mail.messages) { message in
                            MessageRow(message: message, body: mail.bodies[message.id], expanded: expanded == message.id,
                                       copied: $copied, model: model) {
                                if expanded == message.id { expanded = nil }
                                else {
                                    expanded = message.id
                                    Task { await mail.open(message) }
                                }
                            }
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .frame(maxHeight: 360)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "info.circle")
            Text("Addresses come from mail.tm. Use them only for sign-ups you don't need to keep.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 18).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03))
    }

    // MARK: Pieces

    private func failure(_ reason: String) -> some View {
        Label(reason, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11.5))
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if copied == text { copied = nil } }
    }

    private func pill(_ title: String, symbol: String, tint: Color? = nil, prominent: Bool = false,
                      action: @escaping () -> Void) -> some View {
        PillButton(title: title, symbol: symbol, tint: tint, prominent: prominent, action: action)
    }
}

/// A small rounded button: tinted on hover, filled with the accent when it's the main action.
private struct PillButton: View {
    let title: String
    let symbol: String
    let tint: Color?
    let prominent: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(prominent ? Color.white : (tint ?? Color.primary).opacity(enabled ? 0.85 : 0.35))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(prominent ? Color.accentColor.opacity(hovering ? 0.9 : 1)
                                           : (tint ?? Color.primary).opacity(hovering ? 0.12 : 0.07)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// One email: who it's from and its subject; opened, its text, code and confirmation link.
private struct MessageRow: View {
    let message: BurnerMail.Message
    let body_: BurnerMail.Body?
    let expanded: Bool
    @Binding var copied: String?
    let model: BrowserModel
    let toggle: () -> Void
    @State private var hovering = false

    init(message: BurnerMail.Message, body: BurnerMail.Body?, expanded: Bool, copied: Binding<String?>,
         model: BrowserModel, toggle: @escaping () -> Void) {
        self.message = message
        self.body_ = body
        self.expanded = expanded
        _copied = copied
        self.model = model
        self.toggle = toggle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: toggle) {
                HStack(alignment: .top, spacing: 10) {
                    ZStack {
                        Circle().fill(Self.color(for: message.fromAddress).gradient)
                        Text(String(message.sender.prefix(1)).uppercased())
                            .font(.system(size: 13, weight: .semibold, design: .rounded)).foregroundStyle(.white)
                    }
                    .frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(message.sender).font(.system(size: 12.5, weight: message.seen ? .medium : .bold)).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(message.date, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            if !message.seen { Circle().fill(Color.accentColor).frame(width: 7, height: 7) }
                        }
                        Text(message.subject).font(.system(size: 12, weight: message.seen ? .regular : .semibold)).lineLimit(1)
                        if !expanded, !message.intro.isEmpty {
                            Text(message.intro).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                if let body = body_ {
                    if body.code != nil || body.link != nil {
                        HStack(spacing: 8) {
                            if let code = body.code {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(code, forType: .string)
                                    copied = code
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if copied == code { copied = nil } }
                                } label: {
                                    HStack(spacing: 6) {
                                        Text(code).font(.system(size: 15, weight: .bold, design: .monospaced)).kerning(1.5)
                                        Image(systemName: copied == code ? "checkmark" : "doc.on.doc")
                                            .font(.system(size: 11, weight: .semibold))
                                            .contentTransition(.symbolEffect(.replace))
                                    }
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.12)))
                                }
                                .buttonStyle(.plain)
                                .help("Copy the code")
                            }
                            if let link = body.link {
                                Button {
                                    model.open(link, inNewTab: true)
                                } label: {
                                    Label("Open Confirmation Link", systemImage: "arrow.up.right.square")
                                        .font(.system(size: 11.5, weight: .medium))
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
                                }
                                .buttonStyle(.plain)
                                .help(link.host ?? link.absoluteString)
                            }
                        }
                    }
                    ScrollView {
                        Text(body.text)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                } else {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Opening…").font(.system(size: 11.5)).foregroundStyle(.secondary) }
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color.primary.opacity(expanded ? 0.06 : hovering ? 0.04 : 0)))
        .onHover { hovering = $0 }
    }

    private static func color(for address: String) -> Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .green, .indigo]
        // (A steady colour for each sender: Swift's own hash changes every launch.)
        return palette[address.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % palette.count]
    }
}

/// A small green dot that breathes: the inbox is being watched.
private struct LiveDot: View {
    @State private var on = false
    var body: some View {
        Circle().fill(Color.green)
            .frame(width: 6, height: 6)
            .opacity(on ? 1 : 0.35)
            .onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { on = true } }
    }
}
