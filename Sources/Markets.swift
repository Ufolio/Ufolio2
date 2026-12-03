import Foundation

/// Prices for the start page's Markets card: a few indices, the pound and Bitcoin, with today's
/// movement. Fetched without cookies, only while a start page shows the card, and at most every
/// five minutes.
@MainActor
final class MarketStore: ObservableObject {
    static let shared = MarketStore()

    struct Quote: Identifiable, Equatable {
        let id: String          // the ticker, e.g. "^FTSE"
        let name: String        // "FTSE 100"
        var price: Double
        var change: Double      // percent since the previous close
        var points: [Double]    // today's prices, for the little chart
        var decimals: Int
    }

    /// What the card shows, in order.
    static let watched: [(symbol: String, name: String, decimals: Int)] = [
        ("^FTSE", "FTSE 100", 0), ("^GSPC", "S&P 500", 0), ("GBPUSD=X", "£ / $", 4), ("BTC-GBP", "Bitcoin", 0),
    ]

    @Published private(set) var quotes: [Quote] = []
    @Published private(set) var failed = false
    private var lastUpdate = Date.distantPast
    private var loading = false

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        return URLSession(configuration: config)
    }()

    func refreshIfNeeded() {
        // (A little under five minutes: the card asks every five, and just short used to mean ten.)
        guard !loading, Date().timeIntervalSince(lastUpdate) > 280 else { return }
        loading = true
        Task {
            let found = await withTaskGroup(of: (Int, Quote?).self) { group in
                for (index, item) in Self.watched.enumerated() {
                    group.addTask { (index, await Self.fetch(item.symbol, name: item.name, decimals: item.decimals)) }
                }
                var results: [(Int, Quote)] = []
                for await (index, quote) in group { if let quote { results.append((index, quote)) } }
                return results.sorted { $0.0 < $1.0 }.map(\.1)
            }
            loading = false
            // Nothing came back (offline, say): try again in a minute, and keep any older prices.
            if found.isEmpty {
                failed = quotes.isEmpty
                lastUpdate = Date().addingTimeInterval(-240)
                return
            }
            failed = false
            lastUpdate = Date()
            // One price that didn't come back keeps its last value, rather than vanishing from
            // the card for five minutes.
            let merged = Self.watched.compactMap { item in
                found.first { $0.id == item.symbol } ?? quotes.first { $0.id == item.symbol }
            }
            if merged != quotes { quotes = merged }
        }
    }

    private nonisolated static func fetch(_ symbol: String, name: String, decimals: Int) async -> Quote? {
        guard let encoded = symbol.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "^="))),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(encoded)?range=1d&interval=15m") else { return nil }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = ((json["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first,
              let meta = result["meta"] as? [String: Any],
              let price = meta["regularMarketPrice"] as? Double, price.isFinite, price > 0 else { return nil }
        let previous = (meta["chartPreviousClose"] as? Double) ?? (meta["previousClose"] as? Double) ?? price
        let closes = (((result["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first?["close"] as? [Any])?
            .compactMap { $0 as? Double }.filter(\.isFinite) ?? []
        let change = previous > 0 ? (price - previous) / previous * 100 : 0
        return Quote(id: symbol, name: name, price: price, change: change.isFinite ? change : 0,
                     points: closes.count > 1 ? closes : [previous, price], decimals: decimals)
    }
}
