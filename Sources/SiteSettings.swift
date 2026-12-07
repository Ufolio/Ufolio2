import SwiftUI

/// Site Settings: everything this site may do, in one place. Click the padlock in the address
/// bar. Location, camera and microphone (Ask, Allow or Block, remembered for the site), and
/// Force Field on or off for it.
struct SiteSettingsPanel: View {
    let host: String
    let privately: Bool
    @ObservedObject private var permissions = SitePermissions.shared
    @ObservedObject private var blocker = ContentBlocker.shared

    private var site: String { ContentBlocker.normalize(host) }

    private enum Answer: String, CaseIterable { case ask = "Ask", allow = "Allow", block = "Block" }

    private func binding(_ kind: PermissionKind) -> Binding<Answer> {
        Binding(get: {
            switch permissions.decision(for: site, kind) { case true?: return .allow; case false?: return .block; case nil: return .ask }
        }, set: { answer in
            switch answer {
            case .ask: permissions.forget(site, kinds: [kind])
            case .allow: permissions.set(true, for: site, [kind])
            case .block: permissions.set(false, for: site, [kind])
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Favicon(url: URL(string: "https://\(host)"), size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(site).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text("Site Settings").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            }
            Divider()
            ForEach(PermissionKind.allCases, id: \.self) { kind in
                HStack {
                    Label(kind.label, systemImage: kind.symbol).font(.system(size: 13))
                    Spacer(minLength: 12)
                    Picker(kind.label, selection: binding(kind)) {
                        ForEach(Answer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .disabled(privately)
                }
            }
            Toggle(isOn: Binding(get: { !blocker.isShieldsDown(site) },
                                 set: { blocker.setShields($0, for: site, privately: privately) })) {
                Label("Force Field", systemImage: "shield.lefthalf.filled").font(.system(size: 13))
            }
            .toggleStyle(.switch)
            if privately {
                Text("In a Stealth window, answers last until the window closes, so they can’t be changed here.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button("All Site Permissions…") { SettingsOpener.open(tab: .privacy) }
                .buttonStyle(.link).font(.system(size: 12))
        }
        .padding(16)
        .frame(width: 330)
        .environment(\.isPrivateWindow, privately)   // (a popover may not pass it on: no icon saved from Stealth)
    }
}
