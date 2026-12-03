import SwiftUI
import ImageIO

/// What sits behind the start page.
enum StartBackground: String, CaseIterable, Identifiable {
    case frosted, alien, daily, photo, sky
    var id: String { rawValue }

    var label: String {
        switch self {
        case .frosted: return "Frosted Glass"
        case .alien: return "NASA"
        case .daily: return "Photo of the Day"
        case .photo: return "Your Photo"
        case .sky: return "Live Sky"
        }
    }

    /// The saved choice. macOS wallpapers and your desktop picture were retired for Ufolio's own
    /// alien wallpapers; anything older (Twilight, Aurora, Plain) becomes Frosted Glass.
    static var current: StartBackground {
        let saved = Prefs.string(Prefs.startBackground)
        if saved == "wallpaper" || saved == "desktop" { return .alien }
        return StartBackground(rawValue: saved) ?? .frosted
    }
}

/// Loads the start page's picture once, at screen size (a 6K wallpaper decoded in full would
/// take well over 100 MB; at screen size it's a fraction of that), and shares it between tabs.
@MainActor
final class BackgroundStore: ObservableObject {
    static let shared = BackgroundStore()

    @Published private(set) var image: NSImage?
    /// "Photo by …" for the photo of the day.
    @Published private(set) var credit: String?
    private var loadedKey: String?
    private var loading: Task<Void, Never>?

    nonisolated static var folder: URL {
        // Ufolio's own folder (a test copy's, for a test copy: they used to share the real one's).
        let dir = AppPaths.support.appendingPathComponent("Background", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Makes sure the picture for the current choice is loaded (cheap when it already is).
    func refresh() {
        let choice = StartBackground.current
        let key: String
        switch choice {
        // (Any picture still loading is stopped: switching from Your Photo to Frosted Glass while it
        // loaded put the photo back a moment later.)
        case .frosted, .sky: loading?.cancel(); image = nil; credit = nil; loadedKey = nil; return   // drawn, not loaded
        case .alien:
            // NASA wallpapers pushed from GitHub. The chosen one, or the first there is if it was
            // withdrawn; frosted glass until any have downloaded.
            guard let id = WallpaperPack.shared.shownID else {
                loading?.cancel(); image = nil; credit = nil; loadedKey = nil; return
            }
            key = "alien:" + id
        case .photo: key = "photo:" + Prefs.string(Prefs.startPhoto)
        case .daily: key = "daily:" + Self.today
        }
        guard key != loadedKey else { return }
        loadedKey = key
        loading?.cancel()
        let maxPixels = Self.screenPixels
        loading = Task {
            var url: URL?
            var credit: String?
            switch choice {
            case .photo: url = Prefs.string(Prefs.startPhoto).isEmpty ? nil : URL(fileURLWithPath: Prefs.string(Prefs.startPhoto))
            case .daily: (url, credit) = await DailyPhoto.today()
            case .alien:
                let id = WallpaperPack.shared.shownID ?? ""
                url = WallpaperPack.shared.pictureURL(id)   // (this task runs on the main thread)
                credit = WallpaperPack.shared.ready.first { $0.id == id }?.credit
            case .frosted, .sky: break
            }
            let decoded = await Task.detached(priority: .utility) { url.flatMap { Self.downsampled($0, maxPixels: maxPixels) } }.value
            guard !Task.isCancelled else { return }
            // Couldn't get it (offline, say): try again next time a start page opens, rather
            // than waiting until tomorrow.
            if decoded == nil { self.loadedKey = nil }
            withAnimation(.easeOut(duration: 0.35)) {
                self.image = decoded.map { NSImage(cgImage: $0, size: .zero) }
                self.credit = decoded == nil ? nil : credit
            }
        }
    }

    /// Lets go of the picture when memory is wanted elsewhere and no start page is showing
    /// (it's decoded again the next time one opens).
    func purgeIfHidden() {
        let showing = BrowserModel.all.allObjects.contains { $0.window?.isVisible == true && $0.selectedTab?.isBlank == true }
        guard !showing else { return }
        image = nil
        loadedKey = nil
    }

    /// Saves a copy of your own photo (so it still works if you move or delete the original).
    /// Checked and copied in the background (a big camera file used to freeze the window while
    /// it copied); `completion` gets whether it worked, on the main thread.
    func usePhoto(from source: URL, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ext = source.pathExtension.isEmpty ? "jpg" : source.pathExtension.lowercased()
            let dest = Self.folder.appendingPathComponent("photo-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).\(ext)")   // two photos chosen in the same second clashed, and the second failed
            let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            var ok = size < 150_000_000 && Self.downsampled(source, maxPixels: 64) != nil   // really an image, and sensible
            if ok {
                // Copy first, then remove the old one, so a failed copy never leaves you with neither.
                ok = (try? FileManager.default.copyItem(at: source, to: dest)) != nil
                if ok {
                    for old in (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil)) ?? []
                    where old.lastPathComponent.hasPrefix("photo-") && old.lastPathComponent != dest.lastPathComponent {
                        try? FileManager.default.removeItem(at: old)
                    }
                }
            }
            DispatchQueue.main.async {
                if ok {
                    UserDefaults.standard.set(dest.path, forKey: Prefs.startPhoto)
                    UserDefaults.standard.set(StartBackground.photo.rawValue, forKey: Prefs.startBackground)
                    self.refresh()
                }
                completion(ok)
            }
        }
    }

    private static var today: String { LocalDay.today }

    /// The largest the picture ever needs to be: the biggest screen, in pixels.
    private static var screenPixels: Int {
        let biggest = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 2880
        return Int(min(biggest, 2880))   // sharp behind the shade, at a fraction of the memory
    }

    /// Decodes an image straight to the size needed, never the full original.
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

/// Bing's photo of the day: a public feed that needs no account. Fetched without cookies,
/// kept on disk for the day, and only ever when you've chosen it.
enum DailyPhoto {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    static func today() async -> (URL?, String?) {
        let day = LocalDay.today
        let file = BackgroundStore.folder.appendingPathComponent("daily-\(day).jpg")
        let creditFile = BackgroundStore.folder.appendingPathComponent("daily-\(day).txt")
        if FileManager.default.fileExists(atPath: file.path) {
            return (file, try? String(contentsOf: creditFile, encoding: .utf8))
        }
        guard let feed = URL(string: "https://www.bing.com/HPImageArchive.aspx?format=js&idx=0&n=1"),
              let (data, _) = try? await session.data(from: feed),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (json["images"] as? [[String: Any]])?.first,
              let base = first["urlbase"] as? String,
              // Only ever a picture from Bing itself.
              let imageURL = URL(string: "https://www.bing.com" + base + "_UHD.jpg"), imageURL.host == "www.bing.com",
              let (imageData, response) = try? await session.data(from: imageURL),
              (response as? HTTPURLResponse)?.statusCode == 200, imageData.count < 30_000_000 else { return (nil, nil) }
        // Keep only today's.
        for old in (try? FileManager.default.contentsOfDirectory(at: BackgroundStore.folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent.hasPrefix("daily-") { try? FileManager.default.removeItem(at: old) }
        try? imageData.write(to: file, options: .atomic)
        let credit = (first["copyright"] as? String).map { String($0.prefix(160)) }
        try? credit?.write(to: creditFile, atomically: true, encoding: .utf8)
        return (file, credit)
    }
}

/// The start page's backdrop: frosted glass, or a picture with a gentle shade so the page reads well.
struct StartBackdrop: View {
    @ObservedObject private var store = BackgroundStore.shared
    @AppStorage(Prefs.startBackground) private var choice = StartBackground.frosted.rawValue
    @Environment(\.colorScheme) private var scheme

    @AppStorage(Prefs.theme) private var theme = "classic"

    var body: some View {
        ZStack {
            if choice == StartBackground.sky.rawValue {
                LiveSky()
            } else {
            // Always frosted: your desktop shows softly through (there's no solid version).
            VisualEffect(material: .underWindowBackground, blending: .behindWindow)
            // The Area 51 theme: a faint green aurora over the frosted glass.
            if store.image == nil, AlienTheme.isActive(theme) {
                AlienTheme.aurora
            }
            if let image = store.image, StartBackground.current != .frosted {
                // Fills whatever space the page has, and never asks for more: a large picture
                // must not change the window's size or push the tab column aside.
                Color.clear
                    .overlay {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    }
                    .clipped()
                    .transition(.opacity)
                // A soft shade, deeper at the bottom where the cards are.
                LinearGradient(colors: [.black.opacity(0.18), .black.opacity(0.42)], startPoint: .top, endPoint: .bottom)
            }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .onAppear { store.refresh() }
        .onChange(of: choice) { _, _ in store.refresh() }
    }
}

// MARK: - Settings › Appearance › Start page

/// Pick the start page's background: tiles for each kind, then Apple's wallpapers as thumbnails.
struct BackgroundPicker: View {
    @AppStorage(Prefs.startBackground) private var choice = StartBackground.frosted.rawValue
    @AppStorage(Prefs.startAlien) private var alien = "cosmic-cliffs"
    @ObservedObject private var pack = WallpaperPack.shared
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                // A globe in NASA-style blue (NASA's own insignia can't be used without its permission).
                kindTile(.alien, symbol: "globe.americas.fill", colors: [Color(red: 0.2, green: 0.45, blue: 0.95), Color(red: 0.04, green: 0.17, blue: 0.55)])
                kindTile(.frosted, symbol: "square.on.square.dashed", colors: [Color(white: 0.75), Color(white: 0.55)])
                kindTile(.daily, symbol: "sun.horizon.fill", colors: [Color(red: 1, green: 0.62, blue: 0.3), Color(red: 0.95, green: 0.38, blue: 0.3)])
                kindTile(.sky, symbol: "moon.stars.fill", colors: [Color(red: 0.25, green: 0.3, blue: 0.75), Color(red: 0.08, green: 0.1, blue: 0.3)])
                Button {
                    // Back to the photo you already chose; the file picker only when there isn't
                    // one (it used to ask for a photo again every time).
                    let saved = Prefs.string(Prefs.startPhoto)
                    if choice != StartBackground.photo.rawValue, !saved.isEmpty, FileManager.default.fileExists(atPath: saved) {
                        message = nil
                        choice = StartBackground.photo.rawValue
                        BackgroundStore.shared.refresh()
                    } else {
                        choosePhoto()
                    }
                } label: {
                    tileLabel(title: StartBackground.photo.label, symbol: "photo.on.rectangle.angled",
                              colors: [Color(red: 0.6, green: 0.45, blue: 1), Color(red: 0.42, green: 0.3, blue: 0.9)],
                              selected: choice == StartBackground.photo.rawValue)
                }
                .buttonStyle(.plain)
            }
            if choice == StartBackground.photo.rawValue {
                Button("Choose a Different Photo…", action: choosePhoto)
            }
            if choice == StartBackground.daily.rawValue {
                Footnote("A new photo every day from Bing’s public photo of the day, fetched without cookies.")
            }
            if choice == StartBackground.sky.rawValue {
                Footnote("The sky outside, more or less: dawn, day, sunset and a starry night, following your Mac’s clock. Watch for the odd shooting star.")
            }
            if let message {
                Label(message, systemImage: "exclamationmark.circle").font(.system(size: 11.5)).foregroundStyle(.orange)
            }
            if StartBackground.current == .alien {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128, maximum: 140), spacing: 10)], spacing: 12) {
                    ForEach(pack.ready) { wallpaper in
                        RemoteWallpaperThumb(wallpaper: wallpaper, selected: pack.shownID == wallpaper.id) {
                            alien = wallpaper.id
                            BackgroundStore.shared.refresh()
                        }
                    }
                }
                Footnote(pack.ready.isEmpty
                         ? "Downloading the NASA wallpapers… they’ll appear here in a moment."
                         : "Photographs from NASA’s Webb and Hubble telescopes and Apollo and Artemis missions. New ones arrive by themselves.")
            }
        }
        .padding(.vertical, 4)
    }

    private func kindTile(_ kind: StartBackground, symbol: String, colors: [Color]) -> some View {
        Button {
            message = nil   // a problem with a photo no longer applies once something else is chosen
            choice = kind.rawValue
            BackgroundStore.shared.refresh()
        } label: {
            tileLabel(title: kind.label, symbol: symbol, colors: colors, selected: choice == kind.rawValue)
        }
        .buttonStyle(.plain)
    }

    private func tileLabel(title: String, symbol: String, colors: [Color], selected: Bool) -> some View {
        VStack(spacing: 7) {
            IconTile(symbol: symbol, colors: colors, size: 34)
            Text(title).font(.system(size: 11, weight: selected ? .semibold : .regular)).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(selected ? 0.08 : 0.03)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
    }

    private func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = false
        panel.message = "Choose a photo for the start page."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        BackgroundStore.shared.usePhoto(from: url) { ok in
            message = ok ? nil : "That file couldn’t be used as a picture."
        }
    }
}


/// A wallpaper pushed from GitHub, as a thumbnail in Settings.
private struct RemoteWallpaperThumb: View {
    let wallpaper: WallpaperPack.Wallpaper
    let selected: Bool
    let choose: () -> Void

    /// Decoded once (Appearance redraws often, and each thumbnail used to be read from disk and
    /// decoded every time).
    @MainActor private static var cache: [String: NSImage] = [:]
    @MainActor static func thumbnail(_ w: WallpaperPack.Wallpaper) -> NSImage? {
        if let known = cache[w.thumbSHA256] { return known }
        let image = NSImage(contentsOf: WallpaperPack.shared.thumbnailURL(w))
        if let image { cache[w.thumbSHA256] = image }
        return image
    }

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 5) {
                Group {
                    if let image = Self.thumbnail(wallpaper) {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Color.primary.opacity(0.06)
                    }
                }
                .frame(width: 128, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: selected ? 2.5 : 1))
                Text(wallpaper.title).font(.system(size: 11, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(wallpaper.credit ?? wallpaper.title)
        .accessibilityLabel(wallpaper.title)
    }
}
