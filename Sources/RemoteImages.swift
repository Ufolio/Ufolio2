import AppKit
import ImageIO

/// Loads pictures (Reader Mode's) without cookies, shrunk to the size shown and kept in memory.
actor RemoteImages {
    static let shared = RemoteImages()
    /// No cookies, nothing stored: a picture fetched for you tells its site nothing about you.
    nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()
    private let cache = NSCache<NSURL, NSImage>()
    private var inFlight: [URL: Task<NSImage?, Never>] = [:]

    init() {
        cache.countLimit = 80
        cache.totalCostLimit = 48_000_000   // about 48 MB of decoded pictures at most
    }

    func purgeMemory() { cache.removeAllObjects() }

    func image(_ url: URL, maxPixels: Int) async -> NSImage? {
        // Kept per size: a small thumbnail cached first used to be stretched, blurry, over a big card.
        let key = (URL(string: url.absoluteString + "#ufolio-\(maxPixels)") ?? url) as NSURL
        if let hit = cache.object(forKey: key) { return hit }
        if let running = inFlight[key as URL] { return await running.value }
        // Detached: a task made here would run on this actor, so pictures were decoded one at a
        // time; now they're fetched and decoded side by side.
        let task = Task<NSImage?, Never>.detached(priority: .userInitiated) {
            guard let (data, response) = try? await RemoteImages.session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count < 15_000_000,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            // Decode now, here in the background, not on first draw (mid-scroll).
                                            kCGImageSourceShouldCacheImmediately: true]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        inFlight[key as URL] = task
        let image = await task.value
        inFlight[key as URL] = nil
        if let image {
            let cost = image.representations.first.map { $0.pixelsWide * $0.pixelsHigh * 4 } ?? 1_000_000
            cache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }
}
