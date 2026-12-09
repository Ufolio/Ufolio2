import SwiftUI

/// The release notes bundled inside Hush (CHANGELOG.md), split into versions and sections,
/// for the What's New screen and Settings › Software Update.
struct ReleaseNotes {
    struct Section: Identifiable {
        let id = UUID()
        let heading: String       // "New", "Fixed", "Improved"… (may be empty)
        let items: [String]       // bullet points (Markdown)
    }

    struct Version: Identifiable {
        let version: String
        let intro: [String]       // lines before the first bullet that aren't headings
        let sections: [Section]
        /// The release's name, after the version ("## 0.54.0-beta.4: smooth as butter").
        var title = ""
        var id: String { version }

        /// "Beta 4" for a beta, "Release" otherwise (for the timeline's badges).
        var badge: (label: String, beta: Bool) {
            guard let range = version.range(of: "-beta") else { return ("Release", false) }
            let number = version[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return (number.isEmpty ? "Beta" : "Beta \(number)", true)
        }
        /// The first headline feature (or the first section), for a timeline card.
        var headline: String { sections.first { !$0.heading.lowercased().contains("fix") }?.heading ?? sections.first?.heading ?? "" }
    }

    let versions: [Version]

    static let bundled: ReleaseNotes = {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return ReleaseNotes(versions: []) }
        return parse(text)
    }()

    func notes(for version: String) -> Version? {
        versions.first { $0.version == version }
    }

    /// Everything new since the version you last used (up to five versions), as one list: an
    /// update that skipped versions (0.51.5 straight to 0.51.7) only showed the newest one's notes.
    func notes(since lastSeen: String?, upTo current: String) -> Version? {
        guard let start = versions.firstIndex(where: { $0.version == current }) else { return nil }
        var picked: [Version] = []
        for version in versions[start...].prefix(5) {
            if version.version == lastSeen { break }
            picked.append(version)
        }
        // Several versions: each untitled section is named after its version (they all read
        // "What's new" before), and a line already listed for a newer version isn't repeated.
        var sections: [Section] = []
        var listed = Set<String>()
        for version in picked {
            for section in version.sections {
                let items = section.items.filter { listed.insert($0.lowercased()).inserted }
                guard !items.isEmpty else { continue }
                let heading = picked.count > 1 && section.heading.isEmpty ? Self.name(of: version.version) : section.heading
                sections.append(Section(heading: heading, items: items))
            }
        }
        return Version(version: current, intro: versions[start].intro, sections: sections, title: versions[start].title)
    }

    /// "0.63.0-beta.2" → "0.63.0 Beta 2", "0.62.0-exp.1" → "0.62.0 Experimental 1".
    static func name(of version: String) -> String {
        let halves = version.split(separator: "-", maxSplits: 1)
        guard halves.count == 2 else { return version }
        let label = halves[1].split(separator: ".")
        let kind = label.first.map { $0 == "beta" ? "Beta" : $0 == "exp" ? "Experimental" : $0.capitalized } ?? ""
        return ([String(halves[0]), kind] + label.dropFirst().map(String.init)).joined(separator: " ")
    }

    static func parse(_ text: String) -> ReleaseNotes {
        var versions: [Version] = []
        var version: String?
        var sections: [Section] = []
        var heading = ""
        var items: [String] = []
        var intro: [String] = []
        var title = ""

        func closeSection() {
            if !items.isEmpty { sections.append(Section(heading: heading, items: items)) }
            items = []
        }
        func closeVersion() {
            closeSection()
            if let v = version { versions.append(Version(version: v, intro: intro, sections: sections, title: title)) }
            sections = []; intro = []; heading = ""; title = ""
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                closeVersion()
                // "## 0.43.0: the stability release" → "0.43.0" (the title after it is optional).
                let rest = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                version = rest.split(whereSeparator: { $0 == ":" || $0 == " " }).first.map(String.init) ?? rest
                if let colon = rest.firstIndex(of: ":") {
                    title = rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            } else if version == nil {
                continue
            } else if line.hasPrefix("**") && line.hasSuffix("**") && line.count > 4 {
                closeSection()
                heading = String(line.dropFirst(2).dropLast(2))
            } else if line.hasPrefix("- ") {
                items.append(String(line.dropFirst(2)))
            } else if !line.isEmpty, raw.hasPrefix("  "), !items.isEmpty {
                items[items.count - 1] += " " + line   // a bullet continued on the next line
            } else if !line.isEmpty {
                // A plain sentence, not a change ("Everything in 0.51.7 is in this beta too."): it
                // used to be listed as one more bullet point.
                intro.append(line)
            }
        }
        closeVersion()
        return ReleaseNotes(versions: versions)
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static func symbol(for heading: String) -> (String, [Color]) {
        let h = heading.lowercased()
        if h.contains("fix") { return ("wrench.and.screwdriver.fill", [Color(red: 0.25, green: 0.70, blue: 0.45), Color(red: 0.12, green: 0.52, blue: 0.32)]) }
        if h.contains("fast") || h.contains("speed") || h.contains("perform") { return ("bolt.fill", [Color(red: 1.0, green: 0.75, blue: 0.2), Color(red: 0.95, green: 0.55, blue: 0.1)]) }
        if h.contains("improv") || h.contains("chang") { return ("wand.and.stars", [Color(red: 0.30, green: 0.60, blue: 1.0), Color(red: 0.15, green: 0.40, blue: 0.95)]) }
        if h.contains("look") || h.contains("design") || h.contains("animation") { return ("paintbrush.fill", [Color(red: 0.95, green: 0.40, blue: 0.65), Color(red: 0.80, green: 0.22, blue: 0.50)]) }
        if h.contains("test") { return ("checkmark.seal.fill", [Color(white: 0.6), Color(white: 0.42)]) }
        return ("sparkles", [Color(red: 0.58, green: 0.44, blue: 1.0), Color(red: 0.38, green: 0.26, blue: 0.86)])
    }

    /// Renders a bullet's Markdown (bold, code, links).
    static func attributed(_ markdown: String) -> AttributedString {
        (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
    }
}

/// One version's notes: each version a small heading, each line a row. A line that starts with a
/// short name ("NEW START PAGE: …", "YouTube: …") shows that name in bold above the rest.
/// Laid out at a fixed width, so nothing re-wraps or shifts while it scrolls.
struct ReleaseNotesView: View {
    let notes: ReleaseNotes.Version
    var width: CGFloat = 452

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ForEach(notes.sections) { section in
                let style = ReleaseNotes.symbol(for: section.heading)
                VStack(alignment: .leading, spacing: 12) {
                    if !section.heading.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: style.0)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(style.1.first ?? .accentColor)
                            Text(section.heading.uppercased())
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(0.6)
                                .foregroundStyle(.secondary)
                            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
                        }
                    }
                    ForEach(Array(section.items.enumerated()), id: \.offset) { _, item in
                        row(item, tint: style.1.first ?? .accentColor)
                    }
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func row(_ item: String, tint: Color) -> some View {
        let parts = Self.split(item)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Circle().fill(tint).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            VStack(alignment: .leading, spacing: 2) {
                if let name = parts.name {
                    Text(name).font(.system(size: 13, weight: .semibold))
                }
                Text(ReleaseNotes.attributed(parts.text))
                    .font(.system(size: 12.5))
                    .foregroundStyle(parts.name == nil ? .primary : .secondary)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "NEW START PAGE: clock, …" → ("New start page", "Clock, …").
    static func split(_ item: String) -> (name: String?, text: String) {
        guard let r = item.range(of: ": "), item.distance(from: item.startIndex, to: r.lowerBound) <= 24 else { return (nil, item) }
        var name = String(item[..<r.lowerBound])
        if name == name.uppercased(), name.contains(where: \.isLetter) {
            name = name.prefix(1) + name.dropFirst().lowercased()
        }
        var text = String(item[r.upperBound...])
        if let first = text.first, first.isLowercase { text = first.uppercased() + text.dropFirst() }
        return (name, text)
    }
}

/// Shown once after Ufolio updates: the new version's highlights, in a card over the window.
struct WhatsNewView: View {
    let notes: ReleaseNotes.Version
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                AppIconImage(size: 52)
                VStack(alignment: .leading, spacing: 3) {
                    Text(notes.title.isEmpty ? "What’s New" : notes.title.prefix(1).uppercased() + notes.title.dropFirst())
                        .font(.system(size: 22, weight: .bold))
                        .tracking(-0.4)
                    HStack(spacing: 7) {
                        ReleaseBadge(version: notes)
                        Text(notes.version).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 34)
            .padding(.top, 28)
            .padding(.bottom, 18)

            // No scroll bar (one appearing took width and moved the words sideways); soft fades
            // at the edges show there's more.
            ScrollView(.vertical) {
                ReleaseNotesView(notes: notes)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
            .frame(height: 340)
            .modifier(SoftScrollEdges())

            HStack {
                Button("See All Updates") {
                    onDone()
                    NSWorkspace.shared.open(URL(string: "https://ufoliobrowser.com/releases/")!)
                }
                .buttonStyle(.link)
                Spacer()
                Button("Continue", action: onDone)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
            .padding(.horizontal, 34)
            .padding(.top, 14)
            .padding(.bottom, 24)
        }
        .frame(width: 520)
    }
}

/// The app's own icon, drawn once.
private struct AppIconImage: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
    }
}

/// A version's badge: orange for a beta, green for a release.
struct ReleaseBadge: View {
    let version: ReleaseNotes.Version
    var body: some View {
        let badge = version.badge
        let tint = badge.beta ? Color.orange : Color.green
        Text(badge.label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(Capsule().fill(tint.opacity(0.16)))
    }
}


/// Soft fades where the notes scroll out of sight. On macOS 26 the system's own scroll edge, drawn
/// with the scrolling; before, a gradient mask (which had the whole list redrawn off screen on
/// every frame of a scroll on Liquid Glass: the judder in What's New).
private struct SoftScrollEdges: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            content.mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                                .init(color: .black, location: 0.92), .init(color: .clear, location: 1)],
                                        startPoint: .top, endPoint: .bottom))
        }
    }
}
