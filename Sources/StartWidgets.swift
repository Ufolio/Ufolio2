import SwiftUI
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
            store.refresh()
            withAnimation(.easeOut(duration: 1.6)) { settled = true }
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

/// A widget's size, as on the Mac's desktop: small (square) or medium (twice as wide).
enum WidgetSize: String {
    case small, medium
    var width: CGFloat { self == .small ? 156 : 328 }
}

private struct WidgetSizeKey: EnvironmentKey { static let defaultValue = WidgetSize.small }
private struct WidgetResizeKey: EnvironmentKey { static let defaultValue: @MainActor (WidgetSize) -> Void = { _ in } }
extension EnvironmentValues {
    var widgetSize: WidgetSize {
        get { self[WidgetSizeKey.self] }
        set { self[WidgetSizeKey.self] = newValue }
    }
    var resizeWidget: @MainActor (WidgetSize) -> Void {
        get { self[WidgetResizeKey.self] }
        set { self[WidgetResizeKey.self] = newValue }
    }
}

/// A widget: a rounded pane of Liquid Glass, lifting as you point at it. Resized from its menu,
/// or by dragging the grip at its corner (it follows the pointer, then springs to a size).
struct WidgetCard<Content: View, Menu: View>: View {
    var tint: Color? = nil
    let content: Content
    let menu: Menu
    @Environment(\.widgetSize) private var size
    @Environment(\.resizeWidget) private var resize
    @State private var hovering = false
    @State private var stretch: CGFloat = 0

    init(tint: Color? = nil, @ViewBuilder content: () -> Content, @ViewBuilder menu: () -> Menu = { EmptyView() }) {
        self.tint = tint
        self.content = content()
        self.menu = menu()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content
            .frame(width: size.width + stretch, height: 156)
            .startGlass(in: shape, tint: tint)
            .overlay(alignment: .bottomTrailing) { grip.opacity(hovering || stretch != 0 ? 1 : 0) }
            .shadow(color: .black.opacity(hovering ? 0.3 : 0.16), radius: hovering ? 18 : 8, y: hovering ? 9 : 4)
            .offset(y: hovering ? -3 : 0)
            .onHover { hovering = $0 }
            .animation(.spring(response: 0.32, dampingFraction: 0.78), value: hovering)
            .animation(.spring(response: 0.42, dampingFraction: 0.8), value: size)
            .contextMenu {
                menu
                Section("Size") {
                    Toggle("Small", isOn: Binding(get: { size == .small }, set: { if $0 { resize(.small) } }))
                    Toggle("Medium", isOn: Binding(get: { size == .medium }, set: { if $0 { resize(.medium) } }))
                }
            }
    }

    private var grip: some View {
        Image(systemName: "arrow.left.and.right")
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 20, height: 20)
            .background(Circle().fill(.black.opacity(0.28)))
            .overlay(Circle().strokeBorder(.white.opacity(0.18)))
            .padding(7)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        // Follows the pointer between the two sizes, easing off past either end.
                        let room = WidgetSize.medium.width - WidgetSize.small.width
                        let t = value.translation.width
                        let raw = t
                        let low = size == .small ? 0 : -room, high = size == .small ? room : 0
                        stretch = raw < low ? low - Self.ease(low - raw) : raw > high ? high + Self.ease(raw - high) : raw
                    }
                    .onEnded { value in
                        let room = WidgetSize.medium.width - WidgetSize.small.width
                        let predicted = value.predictedEndTranslation.width
                        let target: WidgetSize = size == .small ? (predicted > room * 0.4 ? .medium : .small)
                                                                : (predicted < -room * 0.4 ? .small : .medium)
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
                            stretch = 0
                            if target != size { resize(target) }
                        }
                        if target != size { NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now) }
                    }
            )
            .help("Drag to resize")
    }

    private static func ease(_ over: CGFloat) -> CGFloat { 18 * (1 - exp(-over / 40)) }
}

/// The clock, calendar and weather, side by side. Drag one to move it: the others slide out of
/// its way, and the order is kept.
struct StartWidgetsRow: View {
    let model: BrowserModel
    @AppStorage("startWidgetOrder") private var saved = "clock,calendar,weather"
    @AppStorage("startWidgetSizes") private var savedSizes = "weather:medium"
    @State private var dragging: String?
    @State private var dragX: CGFloat = 0
    @State private var startX: CGFloat = 0
    private static let all = ["clock", "calendar", "weather"]
    private static let spacing: CGFloat = 16

    private var order: [String] {
        let ids = saved.split(separator: ",").map(String.init).filter(Self.all.contains)
        return ids + Self.all.filter { !ids.contains($0) }
    }
    private func size(_ id: String) -> WidgetSize {
        for pair in savedSizes.split(separator: ",") {
            let parts = pair.split(separator: ":")
            if parts.count == 2, parts[0] == id, let size = WidgetSize(rawValue: String(parts[1])) { return size }
        }
        return .small
    }
    private func setSize(_ id: String, _ size: WidgetSize) {
        var pairs = Self.all.map { "\($0):\(self.size($0).rawValue)" }
        if let i = Self.all.firstIndex(of: id) { pairs[i] = "\(id):\(size.rawValue)" }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) { savedSizes = pairs.joined(separator: ",") }
    }
    private func width(_ id: String) -> CGFloat { size(id).width }
    private func slotX(_ index: Int, in ids: [String]) -> CGFloat {
        ids.prefix(index).reduce(0) { $0 + width($1) + Self.spacing }
    }

    var body: some View {
        HStack(spacing: Self.spacing) {
            ForEach(order, id: \.self) { id in
                let lifted = dragging == id
                widget(id)
                    .environment(\.widgetSize, size(id))
                    .environment(\.resizeWidget) { setSize(id, $0) }
                    .scaleEffect(lifted ? 1.05 : 1)
                    .shadow(color: .black.opacity(lifted ? 0.3 : 0), radius: 22, y: 12)
                    .offset(x: lifted ? dragX : 0)
                    .zIndex(lifted ? 1 : 0)
                    .gesture(drag(id))
                    .pointerStyle(lifted ? .grabActive : nil)
            }
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: order)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: dragging)
    }

    @ViewBuilder private func widget(_ id: String) -> some View {
        switch id {
        case "clock": ClockWidget()
        case "calendar": CalendarWidget()
        default: WeatherWidget(model: model)
        }
    }

    private func drag(_ id: String) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                var ids = order
                if dragging != id {
                    dragging = id
                    startX = slotX(ids.firstIndex(of: id) ?? 0, in: ids)
                }
                // Where the widget's middle is now, and the slot it's nearest.
                let middle = startX + value.translation.width + width(id) / 2
                if let from = ids.firstIndex(of: id) {
                    var best = from, bestDistance = CGFloat.infinity
                    for to in ids.indices {
                        var trial = ids
                        trial.remove(at: from)
                        trial.insert(id, at: to)
                        let distance = abs(slotX(to, in: trial) + width(id) / 2 - middle)
                        if distance < bestDistance { best = to; bestDistance = distance }
                    }
                    if best != from {
                        ids.remove(at: from)
                        ids.insert(id, at: best)
                        saved = ids.joined(separator: ",")
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                    }
                }
                // Kept under the pointer as the row rearranges around it.
                dragX = startX + value.translation.width - slotX(ids.firstIndex(of: id) ?? 0, in: ids)
            }
            .onEnded { _ in
                withAnimation(.spring(response: 0.4, dampingFraction: 0.72)) {
                    dragging = nil
                    dragX = 0
                }
            }
    }
}

struct ClockWidget: View {
    @AppStorage(Prefs.reduceMotion) private var reduceMotion = false
    @Environment(\.widgetSize) private var size
    var body: some View {
        WidgetCard {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 18) {
                    ClockFace(date: context.date, smooth: !reduceMotion)
                    if size == .medium {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(context.date.formatted(.dateTime.hour().minute()))
                                .font(.system(size: 34, weight: .light))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize()
                        .transition(.opacity.combined(with: .move(edge: .trailing)))
                    }
                }
                .animation(.smooth(duration: 0.5), value: context.date.formatted(.dateTime.hour().minute()))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Date(), style: .time))
    }
}

private struct ClockFace: View {
    let date: Date
    let smooth: Bool

    var body: some View {
        let c = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        let minute = Double(c.minute ?? 0) + Double(c.second ?? 0) / 60
        let hour = Double((c.hour ?? 0) % 12) + minute / 60
        // Counted from far back, so the second hand never spins backwards at the top of the minute.
        let tick = floor(date.timeIntervalSinceReferenceDate)
        ZStack {
            Circle().fill(RadialGradient(colors: [.white.opacity(0.1), .white.opacity(0.03)], center: .center, startRadius: 0, endRadius: 64))
            Circle().strokeBorder(.white.opacity(0.08))
            ForEach(0..<60, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(i % 5 == 0 ? 0.85 : 0.22))
                    .frame(width: i % 5 == 0 ? 2 : 1, height: i % 5 == 0 ? 7 : 3.5)
                    .offset(y: -55)
                    .rotationEffect(.degrees(Double(i) * 6))
            }
            ForEach([12, 3, 6, 9], id: \.self) { n in
                Text("\(n)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                    .offset(x: n == 3 ? 40 : n == 9 ? -40 : 0, y: n == 12 ? -40 : n == 6 ? 40 : 0)
            }
            hand(width: 4, length: 32, degrees: hour * 30, color: .white)
            hand(width: 3, length: 46, degrees: minute * 6, color: .white)
            hand(width: 1.3, length: 54, degrees: tick * 6, color: .orange, tail: 10)
                .animation(smooth ? .spring(response: 0.22, dampingFraction: 0.55) : nil, value: tick)
            Circle().fill(.orange).frame(width: 7, height: 7)
            Circle().fill(.black.opacity(0.7)).frame(width: 2.5, height: 2.5)
        }
        .frame(width: 128, height: 128)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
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
    var body: some View {
        WidgetCard {
            TimelineView(.everyMinute) { context in
                HStack(spacing: 14) {
                    if size == .medium {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(context.date.formatted(.dateTime.weekday(.wide)).uppercased())
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color(red: 1, green: 0.32, blue: 0.3))
                            Text(context.date.formatted(.dateTime.day()))
                                .font(.system(size: 54, weight: .light))
                                .foregroundStyle(.white)
                            Spacer(minLength: 0)
                            Text(context.date.formatted(.dateTime.month(.wide).year()))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 122, alignment: .leading)
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                    MonthGrid(today: context.date)
                        .frame(width: 132)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 13)
        }
    }
}

private struct MonthGrid: View {
    let today: Date
    @State private var appeared = false

    var body: some View {
        let cal = Calendar.current
        let day = cal.component(.day, from: today)
        let first = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
        let days = cal.range(of: .day, in: .month, for: today)?.count ?? 30
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let weekdays = (0..<7).map { symbols[($0 + cal.firstWeekday - 1) % 7] }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
        VStack(alignment: .leading, spacing: 5) {
            Text(today.formatted(.dateTime.month(.wide)).uppercased())
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(red: 1, green: 0.32, blue: 0.3))
                .padding(.leading, 3)
            LazyVGrid(columns: columns, spacing: 2.5) {
                ForEach(0..<7, id: \.self) { i in
                    Text(weekdays[i]).font(.system(size: 8.5, weight: .semibold)).foregroundStyle(.white.opacity(0.45))
                }
                ForEach(0..<(lead + days), id: \.self) { i in
                    let n = i - lead + 1
                    ZStack {
                        if n == day {
                            Circle().fill(Color(red: 1, green: 0.27, blue: 0.25))
                                .frame(width: 16, height: 16)
                                .scaleEffect(appeared ? 1 : 0.2)
                                .opacity(appeared ? 1 : 0)
                        }
                        if n >= 1 {
                            Text("\(n)")
                                .font(.system(size: 9.5, weight: n == day ? .bold : .medium))
                                .foregroundStyle(.white.opacity(n == day ? 1 : n < day ? 0.55 : 0.88))
                        }
                    }
                    .frame(height: 15)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { withAnimation(.spring(response: 0.5, dampingFraction: 0.6).delay(0.35)) { appeared = true } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(today.formatted(date: .complete, time: .omitted))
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

    @Published private(set) var place: Place?
    @Published private(set) var temperature: Int?
    @Published private(set) var symbol = "cloud.sun.fill"
    @Published private(set) var summary = ""
    @Published private(set) var high: Int?
    @Published private(set) var low: Int?
    @Published private(set) var hours: [Hour] = []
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
            temperature = nil; summary = ""; high = nil; low = nil; hours = []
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
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            .init(name: "forecast_days", value: "2"),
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
        withAnimation(.smooth(duration: 0.5)) {
            temperature = Int(temp.rounded())
            (symbol, summary) = Self.describe(code, isDay: isDay)
            high = whole((daily?["temperature_2m_max"] as? [Any])?.first)
            low = whole((daily?["temperature_2m_min"] as? [Any])?.first)
            hours = next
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

struct WeatherWidget: View {
    let model: BrowserModel
    @ObservedObject private var weather = LocalWeather.shared
    @Environment(\.widgetSize) private var size
    @State private var editing = false

    var body: some View {
        WidgetCard(tint: weather.place == nil ? nil : weather.sky[0].opacity(0.75)) {
            Group {
                if let place = weather.place {
                    if size == .medium { forecast(place) } else { now(place) }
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
            // A start page left open keeps its weather current.
            while !Task.isCancelled {
                weather.refreshIfNeeded()
                try? await Task.sleep(for: .seconds(600))
            }
        }
    }

    /// Small: the weather now.
    private func now(_ place: LocalWeather.Place) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(place.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(weather.temperature.map { "\($0)°" } ?? "–")
                .font(.system(size: 38, weight: .light))
                .contentTransition(.numericText())
            Spacer(minLength: 0)
            Image(systemName: weather.symbol)
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 17))
                .symbolEffect(.bounce, value: weather.symbol)
            Text(weather.summary).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
            if let high = weather.high, let low = weather.low {
                Text("H:\(high)°  L:\(low)°").font(.system(size: 11.5, weight: .medium)).opacity(0.85)
            }
        }
        .foregroundStyle(.white)
    }

    private func forecast(_ place: LocalWeather.Place) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(place.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(weather.temperature.map { "\($0)°" } ?? "–")
                        .font(.system(size: 40, weight: .light))
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Image(systemName: weather.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 20))
                        .symbolEffect(.bounce, value: weather.symbol)
                        .contentTransition(.symbolEffect(.replace))
                    Text(weather.summary).font(.system(size: 12, weight: .semibold))
                    if let high = weather.high, let low = weather.low {
                        Text("H:\(high)°  L:\(low)°").font(.system(size: 12, weight: .medium)).opacity(0.85)
                    }
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 0) {
                ForEach(weather.hours) { hour in
                    VStack(spacing: 5) {
                        Text(Self.label(hour.hour)).font(.system(size: 11, weight: .medium)).opacity(0.75)
                        Image(systemName: hour.symbol).symbolRenderingMode(.multicolor).font(.system(size: 14)).frame(height: 16)
                        Text("\(hour.temperature)°").font(.system(size: 12.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .transition(.opacity.combined(with: .offset(y: 6)))
                }
            }
        }
        .foregroundStyle(.white)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: "cloud.sun.fill").symbolRenderingMode(.multicolor).font(.system(size: 26))
                .symbolEffect(.pulse, options: .repeat(2))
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

/// Type a town or postcode.
private struct TownEntry: View {
    let done: () -> Void
    @State private var text = ""
    @State private var searching = false
    @State private var failed = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Your Town").font(.system(size: 14, weight: .semibold))
            HStack(spacing: 8) {
                TextField("Town or postcode", text: $text)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(find)
                if searching { ProgressView().controlSize(.small) }
                Button("Set", action: find).disabled(text.trimmingCharacters(in: .whitespaces).count < 2 || searching)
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
        .frame(width: 300)
        .animation(.smooth, value: failed)
        .onAppear { focused = true }
    }

    private func find() {
        searching = true
        failed = false
        Task {
            let place = await LocalWeather.lookUp(text)
            searching = false
            if let place { LocalWeather.shared.save(place); done() } else { failed = true }
        }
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
    @AppStorage(Prefs.startWidgets) private var widgets = true
    @AppStorage(Prefs.startBookmarks) private var favourites = true
    @AppStorage(Prefs.startFrequent) private var suggestions = true
    @AppStorage(Prefs.startRecentlyClosed) private var closed = true
    @AppStorage(Prefs.startGreeting) private var greeting = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Customise Start Page").font(.system(size: 15, weight: .semibold))
            Text("WALLPAPER").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            WallpaperGrid()
            Divider().opacity(0.5)
            Text("SHOW").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
            VStack(spacing: 9) {
                row("Widgets", "square.grid.2x2.fill", $widgets)
                row("Favourites", "star.fill", $favourites)
                row("Suggestions", "sparkles", $suggestions)
                row("Recently Closed", "clock.arrow.circlepath", $closed)
                row("Greeting", "hand.wave.fill", $greeting)
            }
        }
        .padding(18)
        .frame(width: 380)
    }

    private func row(_ title: String, _ symbol: String, _ value: Binding<Bool>) -> some View {
        Toggle(isOn: value.animation(.smooth(duration: 0.4))) {
            Label(title, systemImage: symbol).font(.system(size: 13))
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }
}

/// Bottom right of the start page: opens Customise.
struct CustomiseButton: View {
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "paintbrush.pointed.fill")
                    .rotationEffect(.degrees(hovering ? -14 : 0))
                Text("Customise")
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .popupGlass(in: Capsule())
            .scaleEffect(hovering ? 1.04 : 1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: hovering)
        .glassPopover(isPresented: $open, arrowEdge: .top) { StartCustomiser() }
        .help("Wallpaper, widgets and what the start page shows")
    }
}
