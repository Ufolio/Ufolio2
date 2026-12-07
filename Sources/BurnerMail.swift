import Foundation
import Security
import AppKit

/// Burner Email: a free throwaway address for sign-ups, with its inbox right in Ufolio.
///
/// Addresses come from mail.tm (a free disposable-mail service). Ufolio talks to it directly,
/// with no cookies, and only when you create, read or burn an address; nothing else is sent.
/// The address and its inbox live on mail.tm, so it's for sign-ups you don't care about,
/// never for anything important. Burning it deletes the inbox there and forgets it here.
@MainActor
final class BurnerMail: ObservableObject {
    static let shared = BurnerMail()

    struct Account: Codable, Equatable {
        let id: String
        let address: String
        let created: Date
    }

    struct Message: Identifiable, Equatable {
        let id: String
        let fromName: String
        let fromAddress: String
        let subject: String
        let intro: String
        let date: Date
        var seen: Bool
        var sender: String { fromName.isEmpty ? fromAddress : fromName }
    }

    struct Body: Equatable {
        let text: String
        /// A verification code found in the email, if there is one.
        let code: String?
        /// A link to confirm or verify the address, if there is one.
        let link: URL?
    }

    enum Phase: Equatable { case idle, working, ready, failed(String) }

    @Published private(set) var account: Account?
    @Published private(set) var messages: [Message] = []
    @Published private(set) var bodies: [String: Body] = [:]
    @Published private(set) var phase: Phase = .idle
    /// Whether the inbox has been read once since Ufolio started (mail already there isn't new).
    private var checkedOnce = false
    /// Emails not opened yet (shown on the toolbar button).
    var unread: Int { messages.filter { !$0.seen }.count }

    static let showAgain = Notification.Name("BurnerMail.show")
    private static let accountKey = "burnerMail.account"
    private static let api = URL(string: "https://api.mail.tm")!

    private var token: String?
    private var poll: Task<Void, Never>?
    /// While the panel is open the inbox is checked every few seconds; otherwise, for a while
    /// after you last looked, now and then (so the button can show new mail), then not at all.
    private var panelOpen = false
    private var watchUntil = Date.distantPast

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.accountKey),
           let saved = try? JSONDecoder().decode(Account.self, from: data), Keychain.has(saved.address) {
            account = saved
            phase = .ready
            watchUntil = Date().addingTimeInterval(30 * 60)
            startPolling()
        }
    }

    // MARK: - What the panel asks for

    /// A new address (burning the current one first, if there is one).
    /// `name`: a name you chose for the address (a few numbers are added so it isn't taken).
    func create(name: String = "") async {
        guard phase != .working else { return }
        phase = .working
        if account != nil { await deleteRemote() }
        do {
            let domains: DomainList = try await request("domains")
            guard let domain = domains.members.first(where: { $0.isActive && !$0.isPrivate })?.domain else {
                throw BurnerError("The Cloak email service has no addresses to give out right now.")
            }
            // mail.tm turns some names down (taken, or on its own block list): try a few.
            let password = Self.randomPassword()
            var made: AccountReply?
            for attempt in 0..<4 {
                do {
                    let local = Self.cleanName(name).map { $0 + String(Int.random(in: 100...999)) } ?? Self.randomName()
                    made = try await request("accounts", method: "POST", body: ["address": local + "@" + domain, "password": password])
                    break
                } catch let error as BurnerError where error.refused && attempt < 3 {
                    continue
                }
            }
            guard let made else { throw BurnerError("Couldn't make an address just now. Try again.") }
            Keychain.save(password, for: made.address)
            let account = Account(id: made.id, address: made.address, created: Date())
            self.account = account
            UserDefaults.standard.set(try? JSONEncoder().encode(account), forKey: Self.accountKey)
            messages = []
            bodies = [:]
            token = nil
            phase = .ready
            watchUntil = Date().addingTimeInterval(30 * 60)
            startPolling()
        } catch {
            phase = .failed((error as? BurnerError)?.message ?? "Couldn't reach the Cloak email service. Check your connection and try again.")
        }
    }

    /// Deletes the inbox (on mail.tm too) and forgets the address.
    func burn() async {
        guard account != nil else { return }
        phase = .working
        await deleteRemote()
        phase = .idle
    }

    func panelOpened() {
        panelOpen = true
        watchUntil = Date().addingTimeInterval(30 * 60)
        startPolling()
        Task { await refresh() }
    }

    func panelClosed() { panelOpen = false }

    /// The email's text, its code and its confirmation link (fetched once, then kept).
    func open(_ message: Message) async {
        if let i = messages.firstIndex(where: { $0.id == message.id }), !messages[i].seen {
            messages[i].seen = true
            Task { try? await self.send("messages/\(message.id)", method: "PATCH", body: ["seen": true]) }
        }
        guard bodies[message.id] == nil else { return }
        do {
            let full: FullMessage = try await authorised("messages/\(message.id)")
            let text = full.text?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? Self.plainText(fromHTML: full.html?.joined(separator: "\n") ?? "")
            bodies[message.id] = Body(text: String(text.prefix(6000)),
                                      code: Self.code(in: message.subject + "\n" + text),
                                      link: Self.confirmLink(in: (full.html?.joined(separator: " ") ?? "") + " " + text))
        } catch {
            bodies[message.id] = Body(text: "This email couldn't be loaded. Try again in a moment.", code: nil, link: nil)
        }
    }

    // MARK: - The inbox

    func refresh() async {
        #if UFOLIO_TESTS
        if account?.id == "sample" { return }   // the made-up inbox in test pictures
        #endif
        guard account != nil else { return }
        do {
            let list: MessageList = try await authorised("messages")
            let fresh = list.members.map { m in
                Message(id: m.id, fromName: m.from.name ?? "", fromAddress: m.from.address, subject: m.subject?.nilIfEmpty ?? "(No subject)",
                        intro: m.intro ?? "", date: Self.date(m.createdAt), seen: m.seen || (messages.first { $0.id == m.id }?.seen ?? false))
            }.sorted { $0.date > $1.date }
            // Mail that's arrived since the last check (not what was there when Ufolio started):
            // a notice in the window you're using, so you needn't keep the inbox open.
            if checkedOnce, let newest = fresh.first(where: { m in !m.seen && !messages.contains { $0.id == m.id } }) {
                BrowserModel.frontmostNormal?.notices.cloakMail(from: newest.sender, subject: newest.subject)
            }
            checkedOnce = true
            if fresh != messages { messages = fresh }
            if case .failed = phase { phase = .ready }
        } catch let error as BurnerError where error.gone {
            // Expired or removed on mail.tm's side: there's nothing left to read.
            forget()
            phase = .failed("That address has expired. Make a new one whenever you need it.")
        } catch {
            // Offline for a moment: keep what's shown, and try again on the next check.
        }
    }

    private func startPolling() {
        guard poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.account != nil, self.panelOpen || Date() < self.watchUntil else { break }
                try? await Task.sleep(nanoseconds: self.panelOpen ? 4_000_000_000 : 30_000_000_000)
                await self.refresh()
            }
            self?.poll = nil
        }
    }

    private func deleteRemote() async {
        if let account { try? await send("accounts/\(account.id)", method: "DELETE") }
        forget()
    }

    private func forget() {
        if let account { Keychain.delete(for: account.address) }
        account = nil
        messages = []
        bodies = [:]
        token = nil
        poll?.cancel()
        poll = nil
        UserDefaults.standard.removeObject(forKey: Self.accountKey)
    }

    // MARK: - Talking to mail.tm

    private struct BurnerError: Error {
        let message: String
        var gone = false
        var refused = false
        init(_ message: String, gone: Bool = false, refused: Bool = false) { self.message = message; self.gone = gone; self.refused = refused }
    }

    private func authorised<T: Decodable>(_ path: String) async throws -> T {
        if token == nil { try await signIn() }
        do { return try await request(path, token: token) }
        catch let error as BurnerError where error.message == "401" {
            try await signIn()
            return try await request(path, token: token)
        }
    }

    private func signIn() async throws {
        // Read away from the main thread: if macOS asks whether Ufolio may use the Keychain (after
        // an update, say), the window kept working while it waits.
        let address = account?.address
        guard let account, let address, let password = await Task.detached(operation: { Keychain.password(for: address) }).value else { throw BurnerError("No address", gone: true) }
        do {
            let reply: TokenReply = try await request("token", method: "POST", body: ["address": account.address, "password": password])
            token = reply.token
        } catch let error as BurnerError where error.message == "401" {
            throw BurnerError("gone", gone: true)
        }
    }

    private func send(_ path: String, method: String, body: [String: Any]? = nil) async throws {
        if token == nil { try await signIn() }
        _ = try await data(path, method: method, body: body, token: token)
    }

    private func request<T: Decodable>(_ path: String, method: String = "GET", body: [String: Any]? = nil, token: String? = nil) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await data(path, method: method, body: body, token: token))
    }

    private func data(_ path: String, method: String, body: [String: Any]?, token: String?) async throws -> Data {
        var request = URLRequest(url: Self.api.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue(method == "PATCH" ? "application/merge-patch+json" : "application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw BurnerError("401") }
        if status == 404 { throw BurnerError("gone", gone: true) }
        if status == 422 || status == 400 { throw BurnerError("The Cloak email service turned that request down.", refused: true) }
        if status == 429 { throw BurnerError("The Cloak email service is busy. Try again in a few seconds.") }
        guard (200..<300).contains(status) else { throw BurnerError("The Cloak email service didn't answer properly (\(status)).") }
        return data
    }

    // Replies (only the fields used).
    /// mail.tm answers lists either as a plain array or wrapped (hydra:member), depending on Accept.
    private struct List<Item: Decodable>: Decodable {
        let members: [Item]
        private enum CodingKeys: String, CodingKey { case members = "hydra:member" }
        init(from decoder: Decoder) throws {
            if let plain = try? decoder.singleValueContainer().decode([Item].self) { members = plain; return }
            members = try decoder.container(keyedBy: CodingKeys.self).decode([Item].self, forKey: .members)
        }
    }
    private struct Domain: Decodable { let domain: String; let isActive: Bool; let isPrivate: Bool }
    private typealias DomainList = List<Domain>
    private struct AccountReply: Decodable { let id: String; let address: String }
    private struct TokenReply: Decodable { let token: String }
    private struct MessageItem: Decodable {
        struct From: Decodable { let address: String; let name: String? }
        let id: String
        let from: From
        let subject: String?
        let intro: String?
        let seen: Bool
        let createdAt: String
    }
    private typealias MessageList = List<MessageItem>
    private struct FullMessage: Decodable { let text: String?; let html: [String]? }

    // MARK: - Small helpers

    /// A friendly, hard-to-guess name: two words, a number and a letter (e.g. mistyorbit4821k).
    /// No dots: mail.tm drops them, so the address shown wouldn't match.
    static func randomName() -> String {
        let first = ["quiet", "silver", "lunar", "swift", "amber", "cosmic", "misty", "solar", "velvet", "polar", "hidden", "nova"]
        let second = ["aurora", "orbit", "saucer", "nebula", "meteor", "quasar", "pulsar", "rocket", "galaxy", "beam", "star", "moon"]
        let letter = "abcdefghjkmnpqrstuvwxyz".randomElement()!
        return "\(first.randomElement()!)\(second.randomElement()!)\(Int.random(in: 100...9999))\(letter)"
    }

    /// A name you typed, as an address can take it: lower-case letters and numbers, at most 20
    /// (no dots: mail.tm drops them). Nil when nothing usable is left.
    static func cleanName(_ name: String) -> String? {
        let kept = String(name.lowercased().unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) }.map(Character.init).prefix(20))
        return kept.count >= 3 ? kept : nil
    }

    static func randomPassword() -> String {
        let chars = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { chars[Int($0) % chars.count] })
    }

    private static func date(_ text: String) -> Date {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: text) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: text) ?? Date()
    }

    /// A verification code: 4 to 8 digits (or 6 to 8 capitals and digits) near a word like
    /// "code"; failing that, the first group of 4 to 8 digits on its own.
    static func code(in text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        let hint = ["code", "verification", "verify", "otp", "pin", "passcode", "one-time"]
        func find(_ pattern: String, in s: String) -> String? {
            guard let r = s.range(of: pattern, options: .regularExpression) else { return nil }
            return String(s[r])
        }
        let digits = #"(?<![0-9A-Za-z])[0-9]{4,8}(?![0-9A-Za-z])"#
        let mixed = #"(?<![0-9A-Za-z])(?=[A-Z0-9]*[0-9])(?=[A-Z0-9]*[A-Z])[A-Z0-9]{6,8}(?![0-9A-Za-z])"#
        for (i, line) in lines.enumerated() where hint.contains(where: { line.lowercased().contains($0) }) {
            let near = ([line] + lines.dropFirst(i + 1).prefix(2)).joined(separator: " ")
            if let c = find(digits, in: near) ?? find(mixed, in: near) { return c }
        }
        // Years and long numbers aren't codes.
        if let c = find(digits, in: text), !(c.count == 4 && (c.hasPrefix("19") || c.hasPrefix("20"))) { return c }
        return nil
    }

    /// The link to confirm or verify the address, if the email has one.
    static func confirmLink(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let words = ["verify", "verif", "confirm", "activate", "activation", "validate"]
        let links = detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap(\.url)
            .filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        return links.first { url in words.contains { url.absoluteString.lowercased().contains($0) } }
    }

    /// The email's words, without its markup. Done by hand: macOS's HTML reader runs WebKit, which
    /// fetched the email's pictures (tracking pixels telling the sender it was opened) and held
    /// the main thread while it did.
    static func plainText(fromHTML html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = String(html.prefix(400_000))
        func replace(_ pattern: String, _ with: String) {
            text = text.replacingOccurrences(of: pattern, with: with, options: [.regularExpression, .caseInsensitive])
        }
        replace("<(script|style|head)[^>]*>[\\s\\S]*?</\\1\\s*>", " ")
        replace("<!--[\\s\\S]*?-->", " ")
        replace("<(br|/p|/div|/tr|/li|/h[1-6])[^>]*>", "\n")
        // A link's address stays next to its words: the confirmation link is looked for in the text.
        replace("<a\\s[^>]*href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>", " $1 ")
        replace("<[^>]+>", " ")
        for (entity, char) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: char, options: .caseInsensitive)
        }
        replace("[ \\t]+", " ")
        replace("\\s*\n\\s*", "\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Puts the address in the email field you're typing in on the page (or the page's email
    /// field). Answers whether there was one to fill.
    func fill(in tab: BrowserTab?) async -> Bool {
        guard let account, let tab, tab.hasPageView else { return false }
        let script = """
        const pick = () => {
          const ok = el => el && el.tagName === 'INPUT' && !el.disabled && !el.readOnly && el.offsetParent !== null;
          const a = document.activeElement;
          if (ok(a) && ['email', 'text', ''].includes(a.type)) return a;
          return [...document.querySelectorAll('input[type=email], input[autocomplete~=email], input[name*=mail i], input[id*=mail i]')].find(ok);
        };
        const el = pick();
        if (!el) return false;
        const set = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
        el.focus();
        set.call(el, address);
        el.dispatchEvent(new Event('input', { bubbles: true }));
        el.dispatchEvent(new Event('change', { bubbles: true }));
        return true;
        """
        return await withCheckedContinuation { done in
            tab.webView.callAsyncJavaScript(script, arguments: ["address": account.address], in: nil, in: .defaultClient) { result in
                done.resume(returning: (try? result.get()) as? Bool ?? false)
            }
        }
    }
}

/// The inbox's password, kept in the Keychain rather than in Ufolio's settings.
#if UFOLIO_TESTS
extension BurnerMail {
    /// Testing only: a made-up inbox, so the panel can be drawn into a picture.
    func showSample() {
        account = Account(id: "sample", address: "mistyorbit4821k@euploading.com", created: Date())
        let now = Date()
        messages = [
            Message(id: "1", fromName: "Nimbus Notes", fromAddress: "hello@nimbus.example", subject: "Your verification code", intro: "Use 482913 to finish signing up. It expires in 10 minutes.", date: now.addingTimeInterval(-40), seen: false),
            Message(id: "2", fromName: "Pixel Forum", fromAddress: "no-reply@pixel.example", subject: "Confirm your email address", intro: "Thanks for joining! Tap the button below to confirm your address.", date: now.addingTimeInterval(-60 * 7), seen: true),
            Message(id: "3", fromName: "", fromAddress: "deals@shop.example", subject: "Welcome — here's 10% off", intro: "Glad you're here. Your code WELCOME10 works on your first order.", date: now.addingTimeInterval(-60 * 60 * 3), seen: true),
        ]
        let text = "Hi there,\n\nUse 482913 to finish signing up. It expires in 10 minutes.\n\nIf you didn't ask for this, you can ignore it.\n\n© 2026 Nimbus"
        bodies = ["1": Body(text: text, code: Self.code(in: text), link: Self.confirmLink(in: text))]
        phase = .ready
    }
}
#endif

private enum Keychain {
    private static let service = "Ufolio Cloak"

    static func save(_ password: String, for account: String) {
        delete(for: account)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: account, kSecValueData as String: Data(password.utf8),
                                   kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(item as CFDictionary, nil)
    }

    /// Only whether it's there (the password itself isn't read, so this never waits on a Keychain
    /// prompt): checked when Ufolio starts, as the Cloak button is first drawn.
    static func has(_ account: String) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnAttributes as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    static func password(for account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(for account: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
