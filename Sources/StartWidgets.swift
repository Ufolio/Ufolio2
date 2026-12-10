import SwiftUI
import MapKit
import AppKit
import CoreLocation
import CryptoKit
import ImageIO

// The start page's wallpaper, its widgets (clock, calendar, weather) and its Customise panel.

extension Prefs {
    /// "frosted" (the green glass), "wallpaper:<id>" (a NASA photograph) or "photo" (your own).
    static let startBackdrop = "startBackdrop"
    static let startPhotoPath = "startPhotoPath"
    static let startWidgets = "startShowWidgets"
}

// MARK: - NASA wallpapers

/// Wallpapers pushed from GitHub without a new version of Ufolio. `rules/wallpapers.json` (on
/// rules-live, signed with Ufolio's key) lists each one's title, credit, files and SHA-256; a file
/// that doesn't match is thrown away. Only the small thumbnails are fetched for the picker; a
/// full picture (several MB) only once you choose it. Publish with scripts/publish-wallpapers.py.
@MainActor
final class WallpaperPack: ObservableObject {
    static let shared = WallpaperPack()

    struct Wallpaper: Codable, Identifiable, Equatable {
        var id: String
        var title: String
        var credit: String?
        var file: String
        var sha256: String
        var thumb: String
        var thumbSHA256: String
    }
    struct Manifest: Codable {
        var version: Int
        var wallpapers: [Wallpaper]
    }

    /// Wallpapers whose thumbnails are here (the ones the picker offers).
    @Published private(set) var ready: [Wallpaper] = []
    private var manifest = Manifest(version: 0, wallpapers: [])
    private let signingPrefix = Data("ufolio-wallpapers\n".utf8)
    private var folder: URL { AppPaths.support.appendingPathComponent("Wallpapers", isDirectory: true) }
    private var manifestFile: URL { folder.appendingPathComponent("wallpapers.json") }
    private var signatureFile: URL { folder.appendingPathComponent("wallpapers.json.sig") }
    private var lastCheck = Date.distantPast
    private var checking = false

    private init() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Checked again every launch: a file changed on disk isn't trusted.
        if let data = try? Data(contentsOf: manifestFile),
           let sig = try? String(contentsOf: signatureFile, encoding: .utf8),
           isSigned(data, signature: sig),
           let saved = try? JSONDecoder().decode(Manifest.self, from: data) {
            manifest = saved
        }
        ready = manifest.wallpapers.filter { exists($0.thumbSHA256, $0.thumb) }
    }

    func wallpaper(_ id: String) -> Wallpaper? { manifest.wallpapers.first { $0.id == id } }
    func thumbnailURL(_ w: Wallpaper) -> URL { local(w.thumbSHA256, w.thumb) }

    /// The full picture, fetched and checked first if it isn't here yet.
    func picture(_ id: String) async -> URL? {
        guard let w = wallpaper(id) else { return nil }
        let url = local(w.sha256, w.file)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        return await download(w.file, sha: w.sha256, limit: 25_000_000) ? url : nil
    }

    private func local(_ sha: String, _ name: String) -> URL {
        let ext = (name as NSString).pathExtension
        return folder.appendingPathComponent(sha + "." + (ext.isEmpty ? "jpg" : ext))
    }
    private func exists(_ sha: String, _ name: String) -> Bool { FileManager.default.fileExists(atPath: local(sha, name).path) }

    private func isSigned(_ data: Data, signature: String) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return Updater.isSigned(signingPrefix + data, signature: sig)
    }

    /// At launch, only for someone using a wallpaper: checked after two minutes, then every 4 hours.
    func startUpdates() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 110) { self.checkSoon() }
        let timer = Timer.scheduledTimer(withTimeInterval: 4 * 3_600, repeats: true) { _ in
            Task { @MainActor in WallpaperPack.shared.checkSoon() }
        }
        timer.tolerance = 600
    }

    /// When the picker opens (at most every 4 hours, sooner if none are here yet).
    func checkSoon() {
        guard !checking, ready.isEmpty || Date().timeIntervalSince(lastCheck) > 4 * 3_600 else { return }
        checking = true
        lastCheck = Date()
        Task {
            defer { checking = false }
            if let data = await Self.fetch(RemoteRules.url("wallpapers.json"), limit: 200_000),
               let next = try? JSONDecoder().decode(Manifest.self, from: data), next.version > manifest.version,
               let sigData = await Self.fetch(RemoteRules.url("wallpapers.json.sig"), limit: 10_000),
               let signature = String(data: sigData, encoding: .utf8), isSigned(data, signature: signature) {
                try? data.write(to: manifestFile, options: .atomic)
                try? sigData.write(to: signatureFile, options: .atomic)
                manifest = next
            }
            for w in manifest.wallpapers where !exists(w.thumbSHA256, w.thumb) {
                _ = await download(w.thumb, sha: w.thumbSHA256, limit: 2_000_000)
            }
            // Only what's listed is kept.
            let keep = Set(manifest.wallpapers.flatMap { [local($0.sha256, $0.file).lastPathComponent, local($0.thumbSHA256, $0.thumb).lastPathComponent] }
                           + ["wallpapers.json", "wallpapers.json.sig"])
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where !keep.contains(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
            withAnimation(.smooth) { ready = manifest.wallpapers.filter { exists($0.thumbSHA256, $0.thumb) } }
        }
    }

    private func download(_ name: String, sha: String, limit: Int) async -> Bool {
        guard let url = URL(string: "https://raw.githubusercontent.com/\(Updater.repo)/rules-live/" + name),
              let data = await Self.fetch(url, limit: limit) else { return false }
        let target = local(sha, name)
        return await Task.detached(priority: .utility) { () -> Bool in
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard digest == sha.lowercased() else { return false }
            return (try? data.write(to: target, options: .atomic)) != nil
        }.value
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    private static func fetch(_ url: URL, limit: Int) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Ufolio", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < limit else { return nil }
        return data
    }
}

// MARK: - The backdrop

/// Loads the chosen picture once, at screen size (never the full 5K original), shared by every
/// start page.
@MainActor
final class BackdropStore: ObservableObject {
    static let shared = BackdropStore()

    @Published private(set) var image: NSImage?
    @Published private(set) var credit: String?
    /// Goes up with each new picture (it settles into place as it arrives).
    @Published private(set) var generation = 0
    private var loadedKey: String?
    private var loading: Task<Void, Never>?

    static var usesWallpaper: Bool { Prefs.string(Prefs.startBackdrop).hasPrefix("wallpaper:") }

    private static var folder: URL {
        let dir = AppPaths.support.appendingPathComponent("Backdrop", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Lets go of the decoded picture (up to ~18 MB) when no start page is showing.
    func releaseIfHidden() {
        let showing = BrowserModel.all.allObjects.contains { $0.window?.isVisible == true && $0.selectedTab?.isBlank == true }
        guard !showing, image != nil else { return }
        loading?.cancel()
        image = nil
        loadedKey = nil
    }

    func choose(_ choice: String) {
        UserDefaults.standard.set(choice, forKey: Prefs.startBackdrop)
        refresh()
    }

    func refresh() {
        let choice = Prefs.string(Prefs.startBackdrop)
        let path = Prefs.string(Prefs.startPhotoPath)
        let id = choice.hasPrefix("wallpaper:") ? String(choice.dropFirst(10)) : nil
        guard id != nil || (choice == "photo" && !path.isEmpty) else {
            loading?.cancel(); loadedKey = nil
            withAnimation(.easeInOut(duration: 0.5)) { image = nil; credit = nil }
            return
        }
        let key = id.map { "w:" + $0 } ?? "p:" + path
        guard key != loadedKey else { return }
        loadedKey = key
        loading?.cancel()
        let maxPixels = Self.screenPixels
        loading = Task {
            let url: URL? = if let id { await WallpaperPack.shared.picture(id) } else { URL(fileURLWithPath: path) }
            let credit = id.flatMap { WallpaperPack.shared.wallpaper($0)?.credit }
            let decoded = await Task.detached(priority: .userInitiated) { url.flatMap { Self.downsampled($0, maxPixels: maxPixels) } }.value
            guard !Task.isCancelled else { return }
            if decoded == nil { loadedKey = nil }   // offline, say: tried again next time
            withAnimation(.easeInOut(duration: 0.7)) {
                image = decoded.map { NSImage(cgImage: $0, size: .zero) }
                self.credit = decoded == nil ? nil : credit
                generation += 1
            }
        }
    }

    /// Your own photo: copied in the background (so moving the original doesn't lose it).
    func usePhoto(from source: URL, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ext = source.pathExtension.isEmpty ? "jpg" : source.pathExtension.lowercased()
            let dest = Self.folder.appendingPathComponent("photo-\(UUID().uuidString.prefix(8)).\(ext)")
            let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var ok = size < 150_000_000 && Self.downsampled(source, maxPixels: 64) != nil
            if ok {
                ok = (try? FileManager.default.copyItem(at: source, to: dest)) != nil
                if ok {
                    for old in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
                    where old.lastPathComponent != dest.lastPathComponent { try? FileManager.default.removeItem(at: old) }
                }
            }
            DispatchQueue.main.async {
                if ok {
                    UserDefaults.standard.set(dest.path, forKey: Prefs.startPhotoPath)
                    self.choose("photo")
                }
                completion(ok)
            }
        }
    }

    private static var screenPixels: Int {
        let biggest = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 2880
        return Int(min(biggest, 2880))
    }

    nonisolated static func downsampled(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// Behind the start page: the green glass, or the picture settling gently into place with a soft
/// shade so everything on it reads well.
struct StartBackdrop: View {
    @ObservedObject private var store = BackdropStore.shared
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @State private var settled = false

    var body: some View {
        ZStack {
            GreenGlass()
            if let image = store.image {
                Color.clear
                    .overlay {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                            .scaleEffect(settled || reduceMotion ? 1 : 1.035)
                    }
                    .clipped()
                    .id(store.generation)
                    .transition(.opacity)
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.22), .black.opacity(0.5)],
                               startPoint: .top, endPoint: .bottom)
                    .transition(.opacity)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .onAppear {
            settled = true   // already in place: only a newly arrived picture settles
            store.refresh()
        }
        .onChange(of: store.generation) { _, _ in
            settled = false
            withAnimation(.easeOut(duration: 1.6)) { settled = true }
        }
    }
}

// MARK: - Widgets

extension View {
    /// The start page's cards (widgets, the favourites dock, panels): pure Liquid Glass on macOS
    /// 26, untinted and unfrosted; the green popup glass before (the weather's sky as its tint).
    @ViewBuilder
    func startGlass<S: InsettableShape>(in shape: S, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background { if let tint { shape.fill(tint) } }
                .popupGlass(in: shape)
        }
    }
}

/// A widget's size, as on macOS: small, medium (twice as wide) and large (twice as wide and
/// twice as tall). Each size has its own designed layout: nothing is stretched or dragged to size.
enum WidgetSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var shares: Int { self == .small ? 1 : 2 }
    var title: String { rawValue.capitalized }
    /// The size the gallery draws it at.
    var canonical: CGSize {
        switch self {
        case .small: CGSize(width: 160, height: WidgetLayout.unit)
        case .medium: CGSize(width: 336, height: WidgetLayout.unit)
        case .large: CGSize(width: 336, height: WidgetLayout.unit * 2 + WidgetLayout.spacing)
        }
    }
}

/// The widgets, their saved sizes ("clock:medium,calendar:small,…"; all small until you choose)
/// and where each goes in the row.
enum WidgetLayout {
    static let key = "startWidgetSizes"
    static let all = ["clock", "calendar", "weather"]
    static let unit: CGFloat = 156
    static let spacing: CGFloat = 16

    static func size(_ id: String, in saved: String) -> WidgetSize {
        for pair in saved.split(separator: ",") {
            let parts = pair.split(separator: ":")
            if parts.count == 2, parts[0] == id, let size = WidgetSize(rawValue: String(parts[1])) { return size }
        }
        return .small
    }

    static func setting(_ id: String, to size: WidgetSize, in saved: String) -> String {
        all.map { "\($0):\(($0 == id ? size : self.size($0, in: saved)).rawValue)" }.joined(separator: ",")
    }

    static func name(_ id: String) -> String {
        switch id {
        case "clock": "Clock"
        case "calendar": "Calendar"
        default: "Weather"
        }
    }

    static func blurb(_ id: String) -> String {
        switch id {
        case "clock": "The time, at a glance."
        case "calendar": "Today and the month ahead."
        default: "Your town’s weather, by the hour and the day."
        }
    }

    /// Each widget's place in a row `width` wide. The row is shared out like the favourites
    /// below it, so it always spans the same width. Beside a large widget, smaller ones stack
    /// two to a column, as on macOS.
    /// The narrowest a small widget's design fits in (the calendar's month).
    static let minimumShare: CGFloat = 156

    static func frames(_ ids: [String], width: CGFloat, size: (String) -> WidgetSize) -> (rects: [String: CGRect], height: CGFloat, width: CGFloat) {
        let anyLarge = ids.contains { size($0) == .large }
        var columns: [[String]] = []
        for id in ids {
            if anyLarge, size(id) != .large, let last = columns.last, last.count == 1, size(last[0]) != .large {
                columns[columns.count - 1].append(id)
            } else {
                columns.append([id])
            }
        }
        let shares = columns.map { column in column.map { size($0).shares }.max() ?? 1 }
        let total = CGFloat(shares.reduce(0, +))
        let share = max(minimumShare, (width - spacing * (total - 1)) / total)
        var rects: [String: CGRect] = [:]
        var x: CGFloat = 0
        for (index, column) in columns.enumerated() {
            let n = CGFloat(shares[index])
            var w = (share * n + spacing * (n - 1)).rounded()
            // The last column takes up any rounding, so the row ends exactly at the page's edge.
            if index == columns.count - 1, width - x >= w - 2 { w = width - x }
            for (row, id) in column.enumerated() {
                rects[id] = CGRect(x: x, y: CGFloat(row) * (unit + spacing), width: w,
                                   height: size(id) == .large ? unit * 2 + spacing : unit)
            }
            x += w + spacing
        }
        return (rects, anyLarge ? unit * 2 + spacing : unit, max(width, x - spacing))
    }
}

private struct WidgetSizeKey: EnvironmentKey { static let defaultValue = WidgetSize.small }
private struct WidgetWidthKey: EnvironmentKey { static let defaultValue: CGFloat = 156 }
private struct WidgetHeightKey: EnvironmentKey { static let defaultValue: CGFloat = 156 }
private struct WidgetPreviewKey: EnvironmentKey { static let defaultValue = false }
private struct WidgetResizeKey: EnvironmentKey { static let defaultValue: @MainActor (WidgetSize) -> Void = { _ in } }
private struct WidgetGalleryKey: EnvironmentKey { static let defaultValue: @MainActor () -> Void = {} }
extension EnvironmentValues {
    var widgetSize: WidgetSize {
        get { self[WidgetSizeKey.self] }
        set { self[WidgetSizeKey.self] = newValue }
    }
    var widgetWidth: CGFloat {
        get { self[WidgetWidthKey.self] }
        set { self[WidgetWidthKey.self] = newValue }
    }
    var widgetHeight: CGFloat {
        get { self[WidgetHeightKey.self] }
        set { self[WidgetHeightKey.self] = newValue }
    }
    /// Drawn in the gallery: shows sample content where there's none yet.
    var widgetPreview: Bool {
        get { self[WidgetPreviewKey.self] }
        set { self[WidgetPreviewKey.self] = newValue }
    }
    var resizeWidget: @MainActor (WidgetSize) -> Void {
        get { self[WidgetResizeKey.self] }
        set { self[WidgetResizeKey.self] = newValue }
    }
    var openWidgetGallery: @MainActor () -> Void {
        get { self[WidgetGalleryKey.self] }
        set { self[WidgetGalleryKey.self] = newValue }
    }
}

/// A widget: a rounded pane of Liquid Glass that stays still, as on macOS. Pointing at it, a
/// faint light follows the pointer across the glass and its edge catches the light. Its menu
/// offers the sizes and the gallery.
struct WidgetCard<Content: View, Menu: View>: View {
    var tint: Color? = nil
    let content: Content
    let menu: Menu
    @Environment(\.widgetSize) private var size
    @Environment(\.widgetWidth) private var width
    @Environment(\.widgetHeight) private var height
    @Environment(\.resizeWidget) private var resize
    @Environment(\.openWidgetGallery) private var openGallery
    @State private var pointer: CGPoint?

    init(tint: Color? = nil, @ViewBuilder content: () -> Content, @ViewBuilder menu: () -> Menu = { EmptyView() }) {
        self.tint = tint
        self.content = content()
        self.menu = menu()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content
            .frame(width: width, height: height)
            .background {
                if let pointer {
                    ZStack {
                        shape.fill(RadialGradient(colors: [.white.opacity(0.075), .white.opacity(0)],
                                                  center: UnitPoint(x: pointer.x / max(width, 1), y: pointer.y / max(height, 1)),
                                                  startRadius: 0, endRadius: max(width, height) * 0.75))
                        shape.strokeBorder(.white.opacity(0.14), lineWidth: 1)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    if pointer == nil {
                        withAnimation(.easeOut(duration: 0.3)) { pointer = point }
                    } else {
                        pointer = point
                    }
                case .ended:
                    withAnimation(.easeOut(duration: 0.4)) { pointer = nil }
                }
            }
            .startGlass(in: shape, tint: tint)
            .beforeLiquidGlass { $0.shadow(color: .black.opacity(0.16), radius: 8, y: 4) }
            .contextMenu {
                menu
                Section {
                    ForEach(WidgetSize.allCases) { option in
                        Toggle(option.title, isOn: Binding(get: { size == option }, set: { if $0 { resize(option) } }))
                    }
                }
                Button("Edit Widgets…") { openGallery() }
            }
    }
}

/// The clock, calendar and weather across the page's width (the same width as the favourites
/// and the panels below). Drag one to move it: it follows the pointer, the others slide out of
/// its way, and the order is kept.
struct StartWidgetsRow: View {
    let model: BrowserModel
    let width: CGFloat
    @AppStorage("startWidgetOrder") private var saved = "clock,calendar,weather"
    @AppStorage(WidgetLayout.key) private var savedSizes = ""
    @State private var dragging: String?
    @State private var drag: CGSize = .zero
    @State private var start: CGPoint = .zero

    private var order: [String] {
        let ids = saved.split(separator: ",").map(String.init).filter(WidgetLayout.all.contains)
        return ids + WidgetLayout.all.filter { !ids.contains($0) }
    }
    private func size(_ id: String) -> WidgetSize { WidgetLayout.size(id, in: savedSizes) }
    private func setSize(_ id: String, _ size: WidgetSize) {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.84)) {
            savedSizes = WidgetLayout.setting(id, to: size, in: savedSizes)
        }
    }
    private func frames(_ ids: [String]) -> (rects: [String: CGRect], height: CGFloat, width: CGFloat) {
        WidgetLayout.frames(ids, width: width, size: size)
    }

    var body: some View {
        let ids = order
        let layout = frames(ids)
        ZStack(alignment: .topLeading) {
            ForEach(ids, id: \.self) { id in
                let rect = layout.rects[id] ?? .zero
                let lifted = dragging == id
                widget(id)
                    .environment(\.widgetSize, size(id))
                    .environment(\.widgetWidth, rect.width)
                    .environment(\.widgetHeight, rect.height)
                    .environment(\.resizeWidget) { setSize(id, $0) }
                    .scaleEffect(lifted ? 1.04 : 1)
                    // Liquid Glass casts its own shadow; a shadow modifier here would draw every
                    // widget off screen, all the time, and the glass can't see the page from there.
                    .beforeLiquidGlass { $0.shadow(color: .black.opacity(lifted ? 0.32 : 0), radius: lifted ? 24 : 0, y: lifted ? 14 : 0) }
                    .offset(x: rect.minX + (lifted ? drag.width : 0), y: rect.minY + (lifted ? drag.height : 0))
                    .zIndex(lifted ? 1 : 0)
                    .gesture(dragGesture(id))
                    .pointerStyle(lifted ? .grabActive : nil)
            }
        }
        .frame(width: layout.width, height: layout.height, alignment: .topLeading)
        .coordinateSpace(.named("startWidgets"))
        // In a window too narrow for the widgets' designs, the row is drawn a little smaller
        // rather than spilling past the page.
        .scaleEffect(min(1, width / layout.width), anchor: .top)
        .frame(width: width, height: layout.height * min(1, width / layout.width), alignment: .top)
        .animation(.spring(response: 0.38, dampingFraction: 0.8), value: ids)
        .animation(.spring(response: 0.3, dampingFraction: 0.72), value: dragging)
    }

    @ViewBuilder private func widget(_ id: String) -> some View {
        switch id {
        case "clock": ClockWidget()
        case "calendar": CalendarWidget()
        default: WeatherWidget(model: model)
        }
    }

    private func dragGesture(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("startWidgets"))
            .onChanged { value in
                var ids = order
                if dragging != id {
                    dragging = id
                    start = frames(ids).rects[id]?.origin ?? .zero
                }
                // The place nearest where the widget's middle is now.
                let here = frames(ids).rects[id] ?? .zero
                let middle = CGPoint(x: start.x + value.translation.width + here.width / 2,
                                     y: start.y + value.translation.height + here.height / 2)
                func distance(_ trial: [String]) -> CGFloat {
                    guard let r = frames(trial).rects[id] else { return .infinity }
                    return hypot(r.midX - middle.x, r.midY - middle.y)
                }
                if let from = ids.firstIndex(of: id) {
                    var best = ids, bestDistance = distance(ids)
                    for to in ids.indices where to != from {
                        var trial = ids
                        trial.remove(at: from)
                        trial.insert(id, at: to)
                        let d = distance(trial)
                        if d < bestDistance - 1 { best = trial; bestDistance = d }
                    }
                    if best != ids {
                        ids = best
                        saved = ids.joined(separator: ",")
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                }
                // Under the pointer as the row rearranges. In a single row, up and down it
                // follows with a little give.
                let now = frames(ids)
                let origin = now.rects[id]?.origin ?? .zero
                let dy = start.y + value.translation.height - origin.y
                drag = CGSize(width: start.x + value.translation.width - origin.x,
                              height: now.height > WidgetLayout.unit ? dy : dy / (1 + abs(dy) / 160))
            }
            .onEnded { _ in
                withAnimation(.spring(response: 0.42, dampingFraction: 0.74)) {
                    dragging = nil
                    drag = .zero
                }
            }
    }
}

/// Choose how each widget looks: its small, medium and large designs, drawn side by side.
struct WidgetGallery: View {
    let model: BrowserModel
    let close: () -> Void
    @AppStorage(WidgetLayout.key) private var savedSizes = ""
    private static let scale: CGFloat = 0.42

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Widgets").font(.system(size: 18, weight: .semibold))
                    Text("Choose a size for each widget. Drag them on the start page to rearrange.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 16)
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.bottom, 18)
            ForEach(WidgetLayout.all, id: \.self) { id in
                if id != WidgetLayout.all.first {
                    Divider().opacity(0.5).padding(.vertical, 14)
                }
                row(id)
            }
        }
        .padding(24)
        .frame(width: 640)
    }

    private func row(_ id: String) -> some View {
        let current = WidgetLayout.size(id, in: savedSizes)
        return HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(WidgetLayout.name(id)).font(.system(size: 14, weight: .semibold))
                Text(WidgetLayout.blurb(id))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 132, alignment: .leading)
            .padding(.top, 4)
            HStack(alignment: .top, spacing: 16) {
                ForEach(WidgetSize.allCases) { size in
                    option(id, size, selected: current == size)
                }
            }
        }
    }

    private func option(_ id: String, _ size: WidgetSize, selected: Bool) -> some View {
        let s = Self.scale
        let c = size.canonical
        let ring = RoundedRectangle(cornerRadius: 24 * s + 4, style: .continuous)
        return Button {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.84)) {
                savedSizes = WidgetLayout.setting(id, to: size, in: savedSizes)
            }
        } label: {
            VStack(spacing: 7) {
                preview(id)
                    .environment(\.widgetSize, size)
                    .environment(\.widgetWidth, c.width)
                    .environment(\.widgetHeight, c.height)
                    .environment(\.widgetPreview, true)
                    .allowsHitTesting(false)
                    .scaleEffect(s, anchor: .topLeading)
                    .frame(width: c.width * s, height: c.height * s, alignment: .topLeading)
                    .padding(4)
                    .overlay(ring.strokeBorder(Color.accentColor, lineWidth: 2.5).opacity(selected ? 1 : 0))
                HStack(spacing: 4) {
                    if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                            .transition(.scale.combined(with: .opacity))
                    }
                    Text(size.title)
                }
                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? .primary : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(WidgetLayout.name(id)), \(size.title)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func preview(_ id: String) -> some View {
        switch id {
        case "clock": ClockWidget()
        case "calendar": CalendarWidget()
        default: WeatherWidget(model: model)
        }
    }
}

struct ClockWidget: View {
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @Environment(\.widgetSize) private var size
    /// The gallery's previews keep time by the minute: three second hands is a lot of ticking.
    @Environment(\.widgetPreview) private var preview

    var body: some View {
        WidgetCard {
            TimelineView(.periodic(from: .now, by: preview ? 60 : 1)) { context in
                let date = context.date
                Group {
                    switch size {
                    case .small:
                        ClockFace(date: date, smooth: !reduceMotion, diameter: 128)
                    case .medium:
                        HStack(spacing: 18) {
                            ClockFace(date: date, smooth: !reduceMotion, diameter: 128)
                            VStack(alignment: .leading, spacing: 4) {
                                time(date, size: 34)
                                Text(date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize()
                        }
                    case .large:
                        VStack(spacing: 14) {
                            ClockFace(date: date, smooth: !reduceMotion, diameter: 206, allNumbers: true)
                            VStack(spacing: 2) {
                                time(date, size: 36)
                                Text("\(date.formatted(.dateTime.weekday(.wide).day().month(.wide))) · Week \(Calendar.current.component(.weekOfYear, from: date))")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize()
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.smooth(duration: 0.5), value: date.formatted(.dateTime.hour().minute()))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Date(), style: .time))
    }

    private func time(_ date: Date, size: CGFloat) -> some View {
        Text(date.formatted(.dateTime.hour().minute()))
            .font(.system(size: size, weight: .light))
            .monospacedDigit()
            .contentTransition(.numericText())
    }
}

/// The clock's face, drawn once and flattened (not again with every tick of the second hand),
/// at the size it's shown so it stays sharp.
private struct ClockDial: View {
    let diameter: CGFloat
    let allNumbers: Bool

    var body: some View {
        let k = diameter / 128
        ZStack {
            Circle().fill(RadialGradient(colors: [.white.opacity(0.1), .white.opacity(0.03)], center: .center, startRadius: 0, endRadius: 64 * k))
            Circle().strokeBorder(.white.opacity(0.08))
            ForEach(0..<60, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(i % 5 == 0 ? 0.85 : 0.22))
                    .frame(width: (i % 5 == 0 ? 2 : 1) * k, height: (i % 5 == 0 ? 7 : 3.5) * k)
                    .offset(y: -55 * k)
                    .rotationEffect(.degrees(Double(i) * 6))
            }
            ForEach(allNumbers ? Array(1...12) : [12, 3, 6, 9], id: \.self) { n in
                let angle = Double(n) * .pi / 6
                Text("\(n)")
                    .font(.system(size: (allNumbers ? 10 : 11) * k, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                    .offset(x: sin(angle) * 40 * k, y: -cos(angle) * 40 * k)
            }
        }
        .frame(width: diameter, height: diameter)
        .drawingGroup()
    }
}

private struct ClockFace: View {
    let date: Date
    let smooth: Bool
    var diameter: CGFloat = 128
    var allNumbers = false

    var body: some View {
        let k = diameter / 128
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let minute = Double(c.minute ?? 0) + Double(c.second ?? 0) / 60
        let hour = Double((c.hour ?? 0) % 12) + minute / 60
        // Counted from far back, so the second hand never spins backwards at the top of the minute.
        let tick = floor(date.timeIntervalSinceReferenceDate)
        ZStack {
            ClockDial(diameter: diameter, allNumbers: allNumbers)
            hand(width: 4 * k, length: 32 * k, degrees: hour * 30, color: .white)
            hand(width: 3 * k, length: 46 * k, degrees: minute * 6, color: .white)
            hand(width: 1.3 * k, length: 54 * k, degrees: tick * 6, color: .orange, tail: 10 * k)
                .animation(smooth ? .spring(response: 0.22, dampingFraction: 0.55) : nil, value: tick)
            Circle().fill(.orange).frame(width: 7 * k, height: 7 * k)
            Circle().fill(.black.opacity(0.7)).frame(width: 2.5 * k, height: 2.5 * k)
        }
        .frame(width: diameter, height: diameter)
    }

    private func hand(width: CGFloat, length: CGFloat, degrees: Double, color: Color, tail: CGFloat = 0) -> some View {
        Capsule().fill(color)
            .frame(width: width, height: length + tail)
            .offset(y: -(length - tail) / 2)
            .rotationEffect(.degrees(degrees))
    }
}

struct CalendarWidget: View {
    @Environment(\.widgetSize) private var size
    @Environment(\.widgetWidth) private var width
    private static let red = Color(red: 1, green: 0.32, blue: 0.3)

    var body: some View {
        WidgetCard {
            TimelineView(.everyMinute) { context in
                let date = context.date
                Group {
                    switch size {
                    case .small:
                        MonthGrid(today: date).frame(maxWidth: 150)
                    case .medium:
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 0) {
                                weekday(date, size: 11)
                                Text(date.formatted(.dateTime.day()))
                                    .font(.system(size: 54, weight: .light))
                                    .foregroundStyle(.white)
                                Spacer(minLength: 0)
                                Text(date.formatted(.dateTime.month(.wide).year()))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 122, alignment: .leading)
                            MonthGrid(today: date).frame(maxWidth: 150)
                        }
                    case .large:
                        if width >= 440 {
                            HStack(alignment: .top, spacing: 22) {
                                VStack(alignment: .leading, spacing: 0) {
                                    weekday(date, size: 12)
                                    Text(date.formatted(.dateTime.day()))
                                        .font(.system(size: 72, weight: .light))
                                        .foregroundStyle(.white)
                                    Text(date.formatted(.dateTime.month(.wide).year()))
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                    Text("Week \(Calendar.current.component(.weekOfYear, from: date))")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                                .frame(width: 128, alignment: .leading)
                                MonthGrid(today: date, scale: 2).frame(maxWidth: 360)
                            }
                            .padding(8)
                        } else {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(alignment: .lastTextBaseline, spacing: 12) {
                                    Text(date.formatted(.dateTime.day()))
                                        .font(.system(size: 50, weight: .light))
                                        .foregroundStyle(.white)
                                    VStack(alignment: .leading, spacing: 1) {
                                        weekday(date, size: 12)
                                        Text(date.formatted(.dateTime.month(.wide).year()))
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                MonthGrid(today: date, scale: 1.8, showsMonth: false)
                            }
                            .padding(.horizontal, 6)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }

    private func weekday(_ date: Date, size: CGFloat) -> some View {
        Text(date.formatted(.dateTime.weekday(.wide)).uppercased())
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(Self.red)
    }
}

private struct MonthGrid: View {
    let today: Date
    var scale: CGFloat = 1
    var showsMonth = true
    @State private var appeared = false
    @State private var hovered: Int?
    private static let red = Color(red: 1, green: 0.27, blue: 0.25)

    var body: some View {
        let cal = Calendar.current
        let day = cal.component(.day, from: today)
        let first = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
        let days = cal.range(of: .day, in: .month, for: today)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let weekdays = (0..<7).map { symbols[($0 + cal.firstWeekday - 1) % 7] }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        VStack(alignment: .leading, spacing: 4 * scale) {
            if showsMonth {
                Text(today.formatted(.dateTime.month(.wide)).uppercased())
                    .font(.system(size: 11 * min(scale, 1.15), weight: .bold))
                    .foregroundStyle(Color(red: 1, green: 0.32, blue: 0.3))
                    .padding(.leading, 3)
            }
            LazyVGrid(columns: columns, spacing: 1.5 * scale) {
                ForEach(0..<7, id: \.self) { i in
                    Text(weekdays[i]).font(.system(size: 8.5 * scale, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                }
                ForEach(0..<(lead + days), id: \.self) { i in
                    let n = i - lead + 1
                    let pointed = n >= 1 && hovered == n
                    ZStack {
                        // Today in red; the day under the pointer in red with a white ring, as on iOS.
                        if n == day || pointed {
                            Circle().fill(Self.red)
                                .overlay(Circle().strokeBorder(.white, lineWidth: max(1.2, 1.1 * scale)).opacity(pointed ? 1 : 0))
                                .frame(width: 19 * scale, height: 19 * scale)
                                .scaleEffect(n == day && !appeared ? 0.2 : 1)
                                .opacity(n == day && !appeared ? 0 : 1)
                                .transition(.scale(scale: 0.4).combined(with: .opacity))
                        }
                        if n >= 1 {
                            Text("\(n)")
                                .font(.system(size: 13.5 * scale, weight: n == day || pointed ? .bold : .medium))
                                .foregroundStyle(.white.opacity(n == day || pointed ? 1 : n < day ? 0.55 : 0.88))
                        }
                    }
                    .frame(height: 17.5 * scale)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        guard n >= 1 else { return }
                        if inside { hovered = n } else if hovered == n { hovered = nil }
                    }
                    .onTapGesture { if n >= 1 { Self.openCalendar() } }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.26, dampingFraction: 0.72), value: hovered)
        .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.6).delay(0.35)) { appeared = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(today.formatted(date: .complete, time: .omitted))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { Self.openCalendar() }
        .help("Open Calendar")
    }

    /// Clicking a date opens the Calendar app.
    @MainActor static func openCalendar() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }
}

// MARK: - Weather

/// Your town's weather. Ufolio never asks macOS where you are: you type a town or postcode,
/// Apple finds the place, and only its rough position (about 1 km) goes to Open-Meteo.
@MainActor
final class LocalWeather: ObservableObject {
    static let shared = LocalWeather()

    struct Place: Codable, Equatable {
        var name: String
        var latitude: Double
        var longitude: Double
    }
    struct Hour: Identifiable, Equatable {
        var id: Int { hour }
        var hour: Int
        var temperature: Int
        var symbol: String
    }
    struct Day: Identifiable, Equatable {
        var id: Int
        var label: String
        var symbol: String
        var high: Int
        var low: Int
    }

    @Published private(set) var place: Place?
    @Published private(set) var temperature: Int?
    @Published private(set) var symbol = "cloud.sun.fill"
    @Published private(set) var summary = ""
    @Published private(set) var high: Int?
    @Published private(set) var low: Int?
    @Published private(set) var hours: [Hour] = []
    @Published private(set) var days: [Day] = []
    @Published private(set) var isDay = true
    @Published private(set) var code = 0

    private static let placeKey = "startWeatherPlace"
    private var lastUpdate = Date.distantPast
    private var lastAttempt = Date.distantPast
    private var loading = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.placeKey) {
            place = try? JSONDecoder().decode(Place.self, from: data)
        }
    }

    /// Finds a town or postcode (no location access needed or asked for).
    static func lookUp(_ query: String) async -> Place? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...100).contains(text.count),
              let mark = try? await CLGeocoder().geocodeAddressString(text).first,
              let location = mark.location else { return nil }
        return Place(name: mark.locality ?? mark.subAdministrativeArea ?? mark.name ?? text,
                     latitude: (location.coordinate.latitude * 100).rounded() / 100,
                     longitude: (location.coordinate.longitude * 100).rounded() / 100)
    }

    func save(_ newPlace: Place?) {
        if let newPlace, let data = try? JSONEncoder().encode(newPlace) {
            UserDefaults.standard.set(data, forKey: Self.placeKey)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.placeKey)
        }
        withAnimation(.smooth) {
            place = newPlace
            temperature = nil; summary = ""; high = nil; low = nil; hours = []; days = []
        }
        lastUpdate = .distantPast; lastAttempt = .distantPast; loading = false
        refreshIfNeeded()
    }

    /// At most every 20 minutes (every 2 after a failure).
    func refreshIfNeeded() {
        guard let place, !loading,
              Date().timeIntervalSince(lastUpdate) > 20 * 60 || temperature == nil,
              Date().timeIntervalSince(lastAttempt) > 120 else { return }
        lastAttempt = Date()
        loading = true
        Task {
            await update(for: place)
            loading = false
        }
    }

    private func update(for place: Place) async {
        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: String(format: "%.2f", place.latitude)),
            .init(name: "longitude", value: String(format: "%.2f", place.longitude)),
            .init(name: "current", value: "temperature_2m,weather_code,is_day"),
            .init(name: "hourly", value: "temperature_2m,weather_code,is_day"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min"),
            .init(name: "forecast_days", value: "5"),
            .init(name: "timezone", value: "auto"),
            .init(name: "temperature_unit", value: Locale.current.measurementSystem == .us ? "fahrenheit" : "celsius"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any],
              let temp = current["temperature_2m"] as? Double, temp.isFinite, abs(temp) < 200,
              self.place == place else { return }
        func whole(_ v: Any?) -> Int? { (v as? Double).flatMap { $0.isFinite && abs($0) < 200 ? Int($0.rounded()) : nil } }
        let code = current["weather_code"] as? Int ?? 0
        let isDay = (current["is_day"] as? Int ?? 1) == 1
        let daily = json["daily"] as? [String: Any]
        // The next five hours, from the hour after the place's current time.
        var next: [Hour] = []
        if let hourly = json["hourly"] as? [String: Any], let times = hourly["time"] as? [String],
           let temps = hourly["temperature_2m"] as? [Any], let codes = hourly["weather_code"] as? [Any],
           let days = hourly["is_day"] as? [Any], let now = current["time"] as? String,
           let start = times.firstIndex(where: { $0 > now }) {
            for i in start..<min(start + 5, times.count, temps.count, codes.count, days.count) {
                guard let t = whole(temps[i]), let h = Int(times[i].dropFirst(11).prefix(2)) else { continue }
                next.append(Hour(hour: h, temperature: t, symbol: Self.describe(codes[i] as? Int ?? 0, isDay: (days[i] as? Int ?? 1) == 1).0))
            }
        }
        // Today and the next four days.
        var week: [Day] = []
        if let daily, let dates = daily["time"] as? [String], let codes = daily["weather_code"] as? [Any],
           let highs = daily["temperature_2m_max"] as? [Any], let lows = daily["temperature_2m_min"] as? [Any] {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.dateFormat = "yyyy-MM-dd"
            for i in 0..<min(5, dates.count, codes.count, highs.count, lows.count) {
                guard let high = whole(highs[i]), let low = whole(lows[i]) else { continue }
                let label = i == 0 ? "Today" : parser.date(from: dates[i])?.formatted(.dateTime.weekday(.abbreviated)) ?? ""
                week.append(Day(id: i, label: label, symbol: Self.describe(codes[i] as? Int ?? 0, isDay: true).0, high: high, low: low))
            }
        }
        withAnimation(.smooth(duration: 0.5)) {
            temperature = Int(temp.rounded())
            (symbol, summary) = Self.describe(code, isDay: isDay)
            high = whole((daily?["temperature_2m_max"] as? [Any])?.first)
            low = whole((daily?["temperature_2m_min"] as? [Any])?.first)
            hours = next
            days = week
            self.isDay = isDay
            self.code = code
        }
        lastUpdate = Date()
    }

    /// WMO weather codes → SF Symbol and words.
    static func describe(_ code: Int, isDay: Bool) -> (String, String) {
        switch code {
        case 0: return (isDay ? "sun.max.fill" : "moon.stars.fill", "Clear")
        case 1, 2: return (isDay ? "cloud.sun.fill" : "cloud.moon.fill", "Partly Cloudy")
        case 3: return ("cloud.fill", "Cloudy")
        case 45, 48: return ("cloud.fog.fill", "Foggy")
        case 51, 53, 55, 56, 57: return ("cloud.drizzle.fill", "Drizzle")
        case 61, 63, 65, 66, 67, 80, 81, 82: return ("cloud.rain.fill", "Rain")
        case 71, 73, 75, 77, 85, 86: return ("cloud.snow.fill", "Snow")
        case 95, 96, 99: return ("cloud.bolt.rain.fill", "Thunderstorms")
        default: return ("cloud.fill", "")
        }
    }

    /// The widget's sky: blue by day, deep navy by night, slate when it's grey out.
    var sky: [Color] {
        if !isDay { return [Color(red: 0.11, green: 0.15, blue: 0.33), Color(red: 0.03, green: 0.05, blue: 0.15)] }
        if code >= 3 { return [Color(red: 0.42, green: 0.5, blue: 0.6), Color(red: 0.24, green: 0.3, blue: 0.4)] }
        return [Color(red: 0.3, green: 0.6, blue: 0.93), Color(red: 0.13, green: 0.38, blue: 0.78)]
    }
}

/// What the weather widget shows: your town's weather, or in the gallery before you've added a
/// town, a sample so each size's design can be seen.
struct WeatherSnapshot {
    var name: String
    var temperature: Int?
    var symbol: String
    var summary: String
    var high: Int?
    var low: Int?
    var hours: [LocalWeather.Hour]
    var days: [LocalWeather.Day]
    var code: Int
    var isDay: Bool

    @MainActor init(_ weather: LocalWeather, place: LocalWeather.Place) {
        name = place.name
        code = weather.code
        isDay = weather.isDay
        temperature = weather.temperature
        symbol = weather.symbol
        summary = weather.summary
        high = weather.high
        low = weather.low
        hours = weather.hours
        days = weather.days
    }

    private init(sampleAt date: Date) {
        name = "Cupertino"
        temperature = 18
        symbol = "cloud.sun.fill"
        summary = "Partly Cloudy"
        code = 2
        isDay = true
        high = 21
        low = 9
        let hour = Calendar.current.component(.hour, from: date)
        hours = zip(0..<5, [18, 19, 19, 18, 16]).map { i, t in
            LocalWeather.Hour(hour: (hour + 1 + i) % 24, temperature: t, symbol: i < 3 ? "sun.max.fill" : "cloud.sun.fill")
        }
        let symbols = ["sun.max.fill", "cloud.sun.fill", "cloud.rain.fill", "cloud.fill", "sun.max.fill"]
        let highs = [21, 19, 16, 17, 20], lows = [9, 8, 9, 7, 8]
        days = (0..<5).map { i in
            let day = Calendar.current.date(byAdding: .day, value: i, to: date) ?? date
            return LocalWeather.Day(id: i, label: i == 0 ? "Today" : day.formatted(.dateTime.weekday(.abbreviated)),
                                    symbol: symbols[i], high: highs[i], low: lows[i])
        }
    }

    static var sample: WeatherSnapshot { WeatherSnapshot(sampleAt: Date()) }
    static let sampleSky = [Color(red: 0.3, green: 0.6, blue: 0.93), Color(red: 0.13, green: 0.38, blue: 0.78)]
}

struct WeatherWidget: View {
    let model: BrowserModel
    @ObservedObject private var weather = LocalWeather.shared
    @Environment(\.widgetSize) private var size
    @Environment(\.widgetPreview) private var preview
    @State private var editing = false

    private var snapshot: WeatherSnapshot? {
        if let place = weather.place { return WeatherSnapshot(weather, place: place) }
        return preview ? .sample : nil
    }
    private var tint: Color? {
        if weather.place != nil { return weather.sky[0].opacity(0.75) }
        return preview ? WeatherSnapshot.sampleSky[0].opacity(0.75) : nil
    }

    var body: some View {
        WidgetCard(tint: tint) {
            Group {
                if let snapshot {
                    switch size {
                    case .small: now(snapshot)
                    case .medium: forecast(snapshot)
                    case .large: week(snapshot)
                    }
                } else { empty }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } menu: {
            Button(weather.place == nil ? "Add Your Town…" : "Change Town…") { editing = true }
            if weather.place != nil { Button("Remove Weather") { weather.save(nil) } }
        }
        .animation(.smooth(duration: 0.6), value: weather.sky)
        .glassPopover(isPresented: $editing, arrowEdge: .bottom) { TownEntry { editing = false } }
        .task {
            guard !preview else { return }
            // A start page left open keeps its weather current.
            while !Task.isCancelled {
                weather.refreshIfNeeded()
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    /// Small: the weather now, its sky animated beside the temperature.
    private func now(_ s: WeatherSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    place(s)
                    temperature(s, size: 44)
                }
                Spacer(minLength: 0)
                WeatherIcon(code: s.code, isDay: s.isDay, size: 46)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            conditions(s, alignment: .leading)
        }
        .foregroundStyle(.white)
    }

    private func place(_ s: WeatherSnapshot) -> some View {
        Text(s.name)
            .font(.system(size: 13.5, weight: .semibold))
            .lineLimit(1)
    }

    private func temperature(_ s: WeatherSnapshot, size: CGFloat) -> some View {
        Text(s.temperature.map { "\($0)°" } ?? "–")
            .font(.system(size: size, weight: .light))
            .monospacedDigit()
            .contentTransition(.numericText())
            .padding(.top, -2)
    }

    /// "Partly Cloudy" over "H:12° L:4°".
    private func conditions(_ s: WeatherSnapshot, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(s.summary).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            if let high = s.high, let low = s.low {
                Text("H:\(high)°  L:\(low)°").font(.system(size: 12, weight: .medium)).opacity(0.8)
            }
        }
    }

    /// Medium: now, and the next five hours.
    private func forecast(_ s: WeatherSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(s)
            Spacer(minLength: 6)
            hourly(s)
        }
        .foregroundStyle(.white)
    }

    /// Large: now, the next five hours, and the days ahead.
    private func week(_ s: WeatherSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(s)
            Spacer(minLength: 8)
            hourly(s)
            Rectangle().fill(.white.opacity(0.22)).frame(height: 0.5).padding(.vertical, 12)
            daily(s)
        }
        .foregroundStyle(.white)
    }

    private func header(_ s: WeatherSnapshot) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                place(s)
                temperature(s, size: 42)
            }
            Spacer(minLength: 8)
            conditions(s, alignment: .trailing)
                .padding(.top, 4)
            WeatherIcon(code: s.code, isDay: s.isDay, size: 50)
        }
    }

    private func hourly(_ s: WeatherSnapshot) -> some View {
        HStack(spacing: 0) {
            ForEach(s.hours) { hour in
                VStack(spacing: 6) {
                    Text(Self.label(hour.hour)).font(.system(size: 11, weight: .medium)).opacity(0.7)
                    Image(systemName: hour.symbol).symbolRenderingMode(.multicolor).font(.system(size: 15)).frame(height: 18)
                    Text("\(hour.temperature)°").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
    }

    /// The days ahead, each with its range on a shared scale, as in Apple's Weather.
    private func daily(_ s: WeatherSnapshot) -> some View {
        let coldest = s.days.map(\.low).min() ?? 0
        let warmest = s.days.map(\.high).max() ?? 1
        return VStack(spacing: 0) {
            ForEach(s.days) { day in
                HStack(spacing: 10) {
                    Text(day.label).font(.system(size: 12.5, weight: .semibold))
                        .frame(width: 46, alignment: .leading)
                    Image(systemName: day.symbol).symbolRenderingMode(.multicolor).font(.system(size: 13.5))
                        .frame(width: 24)
                    Text("\(day.low)°").font(.system(size: 12.5, weight: .medium)).opacity(0.7)
                        .frame(width: 32, alignment: .trailing)
                    TemperatureRange(low: day.low, high: day.high, coldest: coldest, warmest: warmest)
                    Text("\(day.high)°").font(.system(size: 12.5, weight: .semibold))
                        .frame(width: 32, alignment: .leading)
                }
                .frame(maxHeight: .infinity)
            }
        }
        .monospacedDigit()
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            WeatherIcon(code: 2, isDay: true, size: 38)
                .padding(.leading, -3)
            Text("Weather").font(.system(size: 15, weight: .semibold))
            Text("See your town’s forecast every time you open a tab.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Add Your Town…") { editing = true }
                .controlSize(.small)
        }
    }

    static func label(_ hour: Int) -> String {
        var c = DateComponents(); c.hour = hour
        return Calendar.current.date(from: c)?.formatted(.dateTime.hour()) ?? "\(hour)"
    }
}

/// A day's low to high on the week's scale: cool blue to warm amber.
private struct TemperatureRange: View {
    let low: Int
    let high: Int
    let coldest: Int
    let warmest: Int

    var body: some View {
        GeometryReader { geo in
            let span = CGFloat(max(1, warmest - coldest))
            let start = CGFloat(low - coldest) / span * geo.size.width
            let end = CGFloat(high - coldest) / span * geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule()
                    .fill(LinearGradient(colors: [Color(red: 0.45, green: 0.82, blue: 0.96), Color(red: 1, green: 0.8, blue: 0.32)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(4, end - start))
                    .offset(x: start)
            }
        }
        .frame(height: 4)
    }
}

/// Type a town or postcode: places appear as you type, and a click picks one. Apple finds the
/// places (as Maps does); Ufolio never asks macOS where you are.
private struct TownEntry: View {
    let done: () -> Void
    @StateObject private var search = TownSearch()
    @State private var text = ""
    @State private var choosing: String?
    @State private var failed = false
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your Town").font(.system(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Town or postcode", text: $text)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(chooseHighlighted)
                    .onKeyPress(.downArrow) { move(1); return .handled }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                if choosing != nil || search.searching { ProgressView().controlSize(.small) }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.08)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(focused ? 0.22 : 0.1)))
            if !search.results.isEmpty {
                VStack(spacing: 1) {
                    ForEach(Array(search.results.enumerated()), id: \.element.id) { index, result in
                        row(result, highlighted: index == highlighted)
                            .onHover { if $0 { highlighted = index } }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if search.noMatches {
                Text("No places match “\(text.trimmingCharacters(in: .whitespaces))”.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            if failed {
                Label("Ufolio couldn’t find that place.", systemImage: "exclamationmark.circle")
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
                    .transition(.opacity)
            }
            Text("Ufolio never uses your Mac’s location. Only the town’s rough position is sent to Open-Meteo for the forecast.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 320)
        .animation(.smooth(duration: 0.22), value: search.results.map(\.id))
        .animation(.smooth, value: failed)
        .onChange(of: text) { _, new in
            failed = false
            highlighted = 0
            search.query = new
        }
        .onAppear { focused = true }
    }

    private func row(_ result: TownSearch.Result, highlighted: Bool) -> some View {
        Button { choose(result) } label: {
            HStack(spacing: 9) {
                Image(systemName: "mappin.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.white, Color(red: 1, green: 0.27, blue: 0.25))
                VStack(alignment: .leading, spacing: 0) {
                    Text(result.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    if !result.subtitle.isEmpty {
                        Text(result.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if choosing == result.id { ProgressView().controlSize(.mini) }
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(highlighted ? 0.12 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func move(_ by: Int) {
        guard !search.results.isEmpty else { return }
        highlighted = min(max(0, highlighted + by), search.results.count - 1)
    }

    private func chooseHighlighted() {
        if search.results.indices.contains(highlighted) { choose(search.results[highlighted]); return }
        // Nothing listed yet: look the words up directly.
        guard text.trimmingCharacters(in: .whitespaces).count >= 2 else { return }
        choosing = "typed"
        Task {
            let place = await LocalWeather.lookUp(text)
            choosing = nil
            if let place { LocalWeather.shared.save(place); done() } else { failed = true }
        }
    }

    private func choose(_ result: TownSearch.Result) {
        guard choosing == nil else { return }
        choosing = result.id
        failed = false
        Task {
            let place = await search.place(for: result)
            choosing = nil
            if let place { LocalWeather.shared.save(place); done() } else { failed = true }
        }
    }
}

/// Places matching what's typed, updated as you type (MapKit's search completion: towns, cities
/// and postcodes, not businesses).
@MainActor
final class TownSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    struct Result: Identifiable, Equatable {
        let id: String
        let title: String
        let subtitle: String
    }

    @Published private(set) var results: [Result] = []
    @Published private(set) var searching = false
    @Published private(set) var noMatches = false
    private let completer = MKLocalSearchCompleter()
    private var completions: [String: MKLocalSearchCompletion] = [:]

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = .address
    }

    var query = "" {
        didSet {
            let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if q.count < 2 {
                completer.cancel()
                results = []; completions = [:]; searching = false; noMatches = false
            } else {
                searching = true
                completer.queryFragment = q
            }
        }
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated {
            // A late answer for a search since cleared: the box stays empty.
            guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return }
            var seen = Set<String>()
            var list: [Result] = []
            var map: [String: MKLocalSearchCompletion] = [:]
            for c in completer.results where list.count < 6 {
                let id = c.title + "|" + c.subtitle
                guard seen.insert(id).inserted else { continue }
                map[id] = c
                list.append(Result(id: id, title: c.title, subtitle: c.subtitle))
            }
            completions = map
            results = list
            searching = false
            noMatches = list.isEmpty
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        MainActor.assumeIsolated {
            searching = false
            results = []
            noMatches = query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2
        }
    }

    /// The chosen place's name and rough position (rounded to about 1 km).
    func place(for result: Result) async -> LocalWeather.Place? {
        guard let completion = completions[result.id] else { return await LocalWeather.lookUp(result.title) }
        let request = MKLocalSearch.Request(completion: completion)
        guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else {
            return await LocalWeather.lookUp(result.title + " " + result.subtitle)
        }
        let coordinate = item.placemark.coordinate
        return LocalWeather.Place(name: item.placemark.locality ?? result.title,
                                  latitude: (coordinate.latitude * 100).rounded() / 100,
                                  longitude: (coordinate.longitude * 100).rounded() / 100)
    }
}

// MARK: - Customise

/// Wallpapers as thumbnails: the green glass, the NASA photographs, and your own photo.
struct WallpaperGrid: View {
    @ObservedObject private var pack = WallpaperPack.shared
    @AppStorage(Prefs.startBackdrop) private var choice = "frosted"
    @State private var failed = false

    @MainActor private static var thumbs: [String: NSImage] = [:]
    @MainActor private static func thumb(_ w: WallpaperPack.Wallpaper) -> NSImage? {
        if let known = thumbs[w.thumbSHA256] { return known }
        let image = NSImage(contentsOf: WallpaperPack.shared.thumbnailURL(w))
        thumbs[w.thumbSHA256] = image
        return image
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: 10)], spacing: 10) {
                tile("Green Glass", selected: choice == "frosted" || choice.isEmpty) {
                    LinearGradient(colors: [Color(red: 0.16, green: 0.42, blue: 0.26), GreenGlass.nightBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
                } action: { BackdropStore.shared.choose("frosted") }
                ForEach(pack.ready) { w in
                    tile(w.title, selected: choice == "wallpaper:" + w.id) {
                        if let image = Self.thumb(w) { Image(nsImage: image).resizable().scaledToFill() } else { Color.white.opacity(0.06) }
                    } action: { BackdropStore.shared.choose("wallpaper:" + w.id) }
                    .help(w.credit ?? w.title)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
                tile("Your Photo…", selected: choice == "photo") {
                    ZStack {
                        Color.white.opacity(0.07)
                        Image(systemName: "photo.on.rectangle.angled").font(.system(size: 20)).foregroundStyle(.white.opacity(0.8))
                    }
                } action: { choosePhoto() }
            }
            if pack.ready.isEmpty {
                Label("Getting the NASA wallpapers…", systemImage: "arrow.down.circle")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if failed {
                Label("That file couldn’t be used as a picture.", systemImage: "exclamationmark.circle")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
        .animation(.smooth, value: pack.ready)
        .onAppear { pack.checkSoon() }
    }

    private func tile<Art: View>(_ title: String, selected: Bool, @ViewBuilder art: () -> Art, action: @escaping () -> Void) -> some View {
        WallpaperTile(title: title, selected: selected, art: AnyView(art()), action: action)
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a photo for the start page."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        BackdropStore.shared.usePhoto(from: url) { ok in failed = !ok }
    }
}

private struct WallpaperTile: View {
    let title: String
    let selected: Bool
    let art: AnyView
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            VStack(spacing: 5) {
                art
                    .frame(height: 60)
                    .frame(maxWidth: .infinity)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(selected ? Color.accentColor : .white.opacity(0.12), lineWidth: selected ? 2.5 : 1))
                    .overlay(alignment: .topTrailing) {
                        if selected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.white, Color.accentColor)
                                .padding(4)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .scaleEffect(hovering ? 1.04 : 1)
                Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: hovering)
        .animation(.spring(response: 0.35, dampingFraction: 0.65), value: selected)
    }
}

/// The start page's Customise panel: wallpaper, and what the page shows.
struct StartCustomiser: View {
    var editWidgets: () -> Void = {}
    @AppStorage(Prefs.startWidgets) private var widgets = true
    @AppStorage(Prefs.startBookmarks) private var favourites = true
    @AppStorage(Prefs.startFrequent) private var suggestions = true
    @AppStorage(Prefs.startRecentlyClosed) private var closed = true
    @AppStorage(Prefs.startGreeting) private var greeting = true
    @AppStorage(Prefs.festivities) private var festivities = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Customise Start Page").font(.system(size: 15, weight: .semibold))
            Text("WALLPAPER").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            WallpaperGrid()
            Divider().opacity(0.5)
            Text("SHOW").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            VStack(spacing: 6) {
                row("Widgets", "square.grid.2x2.fill", $widgets) {
                    Button("Edit Widgets…", action: editWidgets)
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .opacity(widgets ? 1 : 0)
                        .animation(.smooth(duration: 0.25), value: widgets)
                }
                row("Favourites", "star.fill", $favourites)
                row("Popular Sites", "flame.fill", $suggestions)
                row("Recently Closed", "clock.arrow.circlepath", $closed)
                row("Greeting", "hand.wave.fill", $greeting)
                row("Festivities", "snowflake", $festivities)
            }
        }
        .padding(18)
        .frame(width: 380)
    }

    private func row<Extra: View>(_ title: String, _ symbol: String, _ value: Binding<Bool>,
                                  @ViewBuilder extra: () -> Extra = { EmptyView() }) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(title).font(.system(size: 13))
            Spacer(minLength: 12)
            extra()
            Toggle(title, isOn: value.animation(.smooth(duration: 0.4)))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .frame(height: 22)
    }
}

/// Bottom right of the start page: opens Customise. A Liquid Glass button on macOS 26.
struct CustomiseButton: View {
    let open: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        if #available(macOS 26.0, *) {
            Button(action: toggle) { label }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .onHover { hovering = $0 }
                .help("Wallpaper, widgets and what the start page shows")
        } else {
            Button(action: toggle) {
                label
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .popupGlass(in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Wallpaper, widgets and what the start page shows")
        }
    }

    private var label: some View {
        HStack(spacing: 6) {
            Image(systemName: open ? "xmark" : "paintbrush.pointed.fill")
                .contentTransition(.symbolEffect(.replace))
                .rotationEffect(.degrees(hovering && !open ? -14 : 0))
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hovering)
            Text(open ? "Done" : "Customise")
                .contentTransition(.opacity)
        }
        .font(.system(size: 12.5, weight: .medium))
    }
}
