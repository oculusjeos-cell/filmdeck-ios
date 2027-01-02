import Foundation
import Security
import UIKit
import WebKit

// Every FilmDeck request goes through one transport, so tests can answer
// from fixtures without the network.
protocol Transport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct APIError: Error, Equatable {
    var status: Int
    var code = ""
    var message = ""
    var retryAfter: Int?
    var failure: String?
    // When the service answered, by its own clock.
    var date: Date?

    // A signed-in request that the service no longer accepts for this account.
    var sessionEnded: Bool { status == 401 || (status == 409 && code == "account_changed") }
    // The account is signed in on as many devices as it can be. Nothing was signed out.
    var sessionLimit: Bool { status == 409 && code == "session_limit" }

    init(status: Int, code: String = "", message: String = "", retryAfter: Int? = nil, failure: String? = nil,
         date: Date? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
        self.failure = failure
        self.date = date
    }

    // Reads the Date an answer carries, such as Tue, 29 Dec 2026 18:00:00 GMT.
    static func stamp(_ text: String) -> Date? {
        let reader = DateFormatter()
        reader.locale = Locale(identifier: "en_US_POSIX")
        reader.timeZone = TimeZone(secondsFromGMT: 0)
        reader.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return reader.date(from: text)
    }

    init(data: Data, response: HTTPURLResponse) {
        struct Body: Decodable {
            struct Detail: Decodable { let code: String?; let message: String? }
            let error: Detail?
        }
        let detail = (try? JSONDecoder().decode(Body.self, from: data))?.error
        self.init(status: response.statusCode,
                  code: detail?.code ?? "",
                  message: detail?.message ?? "",
                  retryAfter: response.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init),
                  failure: response.value(forHTTPHeaderField: "X-FilmDeck-Direct-Failure"),
                  date: response.value(forHTTPHeaderField: "Date").flatMap(Self.stamp))
    }

    // Plain words for a person. Server wording is used when it has some.
    var summary: String {
        if status == 429 {
            if let retryAfter, retryAfter > 0 {
                return "Too many tries. Wait \(retryAfter) seconds and try again."
            }
            return "Too many tries. Wait a moment and try again."
        }
        if !message.isEmpty { return message }
        if status == 503 { return "FilmDeck is unavailable right now. Try again soon." }
        return "Something went wrong. Try again."
    }
}

struct NetworkTransport: Transport {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    // No cookie storage and no redirects. The session cookie is attached per
    // request from WebKit's store and is never written anywhere else.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.httpAdditionalHeaders = ["User-Agent": "FilmDeck/1.0 (iPhone; iOS)"]
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, Site.firstParty(url) else { throw URLError(.badURL) }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

@MainActor
protocol CookieJar: AnyObject {
    func header() async -> String?
    func accept(_ response: HTTPURLResponse) async
    // The service answered a request made with this session and sent the
    // cookie again. It is taken only if that session is still the one here.
    func renew(_ response: HTTPURLResponse, sent: String?) async
    func clear() async
    // The saved session cannot be read yet, as before the first unlock after
    // a restart. Nothing about the account is decided while this is true.
    var pending: Bool { get }
    // Whose session this is, once the service has said.
    var owner: Account? { get }
    // What the service says about the session: whose it is, whether it lasts
    // until it is signed out or revoked, and when it ends if it does not.
    func note(owner: Account, persistent: Bool?, expiresAt: Double?) async
}

enum SessionCookie {
    static let name = "__Host-filmdeck-session"

    static func find(in response: HTTPURLResponse) -> HTTPCookie? {
        guard let url = response.url, Site.firstParty(url) else { return nil }
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { fields[key] = value }
        }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).first(where: accepted)
    }

    static func accepted(_ cookie: HTTPCookie) -> Bool {
        cookie.name == name && cookie.domain == Site.host && cookie.isSecure && cookie.isHTTPOnly && !cookie.value.isEmpty
    }

    // A value that can be written back into a cookie exactly as it came.
    static func plain(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 4_096
            && value.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F && !"\";,\\".unicodeScalars.contains($0) }
    }

    // The same cookie the service set, with the restrictions it set: this
    // host only, the whole site, secure connections only, never readable by
    // a page, and gone at the moment the service said.
    static func rebuilt(_ value: String, expires: Date) -> HTTPCookie? {
        guard plain(value) else { return nil }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "GMT")
        stamp.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let line = "\(name)=\(value); Path=/; Secure; HttpOnly; SameSite=Lax; Expires=\(stamp.string(from: expires))"
        return HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": line], for: Site.home).first(where: accepted)
    }
}

// What the Keychain holds for a signed-in account: the session FilmDeck's
// service issued, how long it lasts, and whose it is. Never a password, and
// never anything the service did not hand out itself.
struct SavedSession: Codable, Equatable {
    var value: String
    // When the cookie itself runs out, in seconds since 1970. Nil when it has no end date.
    var ends: Double?
    // The service has said this session lasts until it is signed out or
    // revoked. Only such a session is kept past its cookie's own end date.
    var persistent = false
    var user: Account?

    var line: String { SessionCookie.name + "=" + value }
    // Worth keeping between launches: a session for one launch only is not.
    var lasting: Bool { persistent || ends != nil }
    func alive(at moment: Double) -> Bool { persistent || (ends.map { $0 > moment } ?? true) }
}

enum VaultAnswer: Equatable {
    case found(Data)
    case empty
    // Locked, or not reachable right now. Whatever is saved is still there.
    case unavailable
}

// Where the session is kept between launches.
protocol SessionVault: Sendable {
    func read() -> VaultAnswer
    func write(_ data: Data) -> Bool
    func erase() -> Bool
}

// The iPhone's Keychain. The item stays on this device: it is not synced to
// iCloud and is not part of a backup moved to another phone. It can be read
// once the phone has been unlocked after a restart, so a launch in the
// background still finds it.
struct KeychainVault: SessionVault {
    var service = "com.filmdeck.app.session"
    private static let item = "current"

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: Self.item,
         kSecAttrSynchronizable: false]
    }

    func read() -> VaultAnswer {
        var ask = query
        ask[kSecReturnData] = true
        ask[kSecMatchLimit] = kSecMatchLimitOne
        var found: CFTypeRef?
        switch SecItemCopyMatching(ask as CFDictionary, &found) {
        case errSecSuccess: return (found as? Data).map(VaultAnswer.found) ?? .empty
        case errSecItemNotFound: return .empty
        default: return .unavailable
        }
    }

    func write(_ data: Data) -> Bool {
        let fresh: [CFString: Any] = [kSecValueData: data,
                                      kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let changed = SecItemUpdate(query as CFDictionary, fresh as CFDictionary)
        if changed == errSecSuccess { return true }
        guard changed == errSecItemNotFound else { return false }
        return SecItemAdd(query.merging(fresh) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    func erase() -> Bool {
        let gone = SecItemDelete(query as CFDictionary)
        return gone == errSecSuccess || gone == errSecItemNotFound
    }
}

// The account session. It is kept in the Keychain, which is what brings it
// back after the app is closed, and copied into WebKit's cookie store for the
// video surface. Requests read a copy held in memory, so no request ever
// waits on WebKit: its cookie calls can answer late, or not at all.
//
// A session leaves this iPhone only when the viewer signs out or the service
// says it has ended. A session the service calls persistent has no end date
// here at all. A slow answer, a failed request, a locked Keychain, time away
// or the app going to the background never ends one.
@MainActor
final class WebCookieJar: CookieJar {
    // What the settings remember about the saved session. Never the session.
    enum Mark: String {
        // One is saved in the Keychain.
        case held
        // There is none, and anything still found anywhere is left over.
        case gone
    }
    static let markKey = "sessionMark"

    let store: WKWebsiteDataStore
    // Keeps WebKit's cookie store awake before any video has loaded.
    private let anchor: WKWebView
    private let vault: (any SessionVault)?
    private let marks: UserDefaults?
    // A file made at the first launch of an install. While it is missing,
    // anything in the Keychain was left by an earlier install.
    private let installed: URL?
    // Whether a new install is told from the one before it at all.
    private let tracked: Bool
    // This launch has already settled whose session the Keychain holds.
    private var known = false
    private var held: SavedSession?
    // The session the Keychain is known to hold right now.
    private var stored: String?
    private(set) var pending = false
    // True once the saved session has been read, or replaced or cleared here.
    private var settled: Bool
    // The session in memory still has to reach the Keychain.
    private var unsaved = false
    // What the Keychain holds still has to be removed.
    private var unerased = false
    // The session came from an earlier version's cookie and is not proven yet.
    private var carried = false
    private var asked: ContinuousClock.Instant?
    private var looked: ContinuousClock.Instant?
    // How many times WebKit has answered with nothing.
    private var blanks = 0
    // A request already went out without waiting any longer for the saved session.
    private var missed = false
    // Counts sign-ins and sign-outs, so late answers cannot undo a newer one.
    private var changes = 0
    private var watcher: NSObjectProtocol?
    // Called when the saved session arrives after a request went without it.
    var onLateRestore: (() -> Void)?
    var now: () -> Date = { Date() }
    // False while the phone is locked and its protected files cannot be read.
    var unlockedNow: @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }

    var owner: Account? { held?.user }

    init(store chosen: WKWebsiteDataStore? = nil, vault: (any SessionVault)? = nil, marks: UserDefaults? = nil,
         installed: URL? = nil, tracksInstall: Bool? = nil) {
        let store = chosen ?? .default()
        self.store = store
        self.vault = vault
        self.marks = vault == nil ? nil : marks
        self.installed = vault == nil ? nil : installed
        tracked = vault != nil && (tracksInstall ?? (installed != nil))
        // With no vault, only a cookie store kept between launches has anything to read.
        settled = vault == nil && !store.isPersistent
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        anchor = WKWebView(frame: .zero, configuration: config)
        if vault != nil {
            watcher = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.unlocked() }
            }
        }
    }

    func header() async -> String? {
        await restore()
        finish()
        if let held, !held.alive(at: now().timeIntervalSince1970) {
            // Not a persistent session, and the end date the service gave it has passed.
            await clear()
        }
        return held?.line
    }

    func accept(_ response: HTTPURLResponse) async {
        guard let cookie = SessionCookie.find(in: response) else { return }
        held = SavedSession(value: cookie.value, ends: cookie.expiresDate?.timeIntervalSince1970)
        carried = false
        settled = true
        pending = false
        unerased = false
        changes += 1
        save()
        store.httpCookieStore.setCookie(cookie, completionHandler: nil)
    }

    func renew(_ response: HTTPURLResponse, sent: String?) async {
        // Only the session that asked is renewed. An answer to one that has
        // since been signed out or replaced changes nothing.
        guard let current = held, let sent, sent == current.line,
              let cookie = SessionCookie.find(in: response) else { return }
        var next = current
        next.value = cookie.value
        next.ends = cookie.expiresDate?.timeIntervalSince1970
        guard next != current else { return }
        held = next
        if !carried { save() }
        store.httpCookieStore.setCookie(cookie, completionHandler: nil)
    }

    func note(owner user: Account, persistent: Bool?, expiresAt: Double?) async {
        guard let current = held else { return }
        var next = current
        next.user = user
        if let persistent { next.persistent = persistent }
        if !next.persistent, let expiresAt, expiresAt > 0 {
            // A session that is not persistent ends when the service said.
            next.ends = min(next.ends ?? expiresAt / 1000, expiresAt / 1000)
        }
        guard next != current || carried || unsaved else { return }
        held = next
        carried = false
        save()
    }

    func clear() async {
        held = nil
        stored = nil
        carried = false
        settled = true
        pending = false
        unsaved = false
        changes += 1
        // Said first, so a session that could not be removed now is removed
        // at the next launch and never comes back.
        marks?.set(Mark.gone.rawValue, forKey: Self.markKey)
        unerased = vault.map { !$0.erase() } ?? false
        sweepLater()
    }

    // MARK: The Keychain

    // Writes the session in memory to the Keychain. One with no end date
    // that the service has not called persistent is for this launch only.
    private func save() {
        guard let vault else { return }
        guard let held, held.lasting, SessionCookie.plain(held.value),
              let bytes = try? JSONEncoder().encode(held) else {
            unsaved = false
            stored = nil
            marks?.set(Mark.gone.rawValue, forKey: Self.markKey)
            unerased = !vault.erase()
            return
        }
        // Until this session is in the Keychain, whatever is there is another
        // one, and the mark must not vouch for it: a write that never lands
        // leaves nothing a later launch would read back as current.
        if stored != held.value { marks?.set(Mark.gone.rawValue, forKey: Self.markKey) }
        unsaved = !vault.write(bytes)
        if !unsaved {
            stored = held.value
            marks?.set(Mark.held.rawValue, forKey: Self.markKey)
        }
    }

    // Anything the Keychain refused earlier is tried again.
    private func finish() {
        guard let vault else { return }
        if unsaved { save() }
        if unerased { unerased = !vault.erase() }
    }

    private func unlocked() {
        finish()
        guard !settled, pending else { return }
        read()
        if settled, held != nil { onLateRestore?() }
    }

    // Reads what an earlier launch saved. Returns false when the Keychain has
    // nothing and an earlier version's cookie may still be in WebKit.
    //
    // The Keychain is what decides. The mark in the settings only ever says
    // that the viewer signed out here, so a session a sign-out could not
    // remove is never used again. A missing mark ends nothing: settings can
    // read as empty before the phone is first unlocked.
    @discardableResult
    private func read() -> Bool {
        guard let vault, !settled else { return true }
        guard fresh(vault) else {
            pending = true
            return true
        }
        let mark = marks?.string(forKey: Self.markKey).flatMap(Mark.init(rawValue:))
        if mark == .gone {
            unerased = !vault.erase()
            pending = false
            settled = true
            sweepLater()
            return true
        }
        switch vault.read() {
        case .unavailable:
            pending = true
        case .empty:
            pending = false
            if store.isPersistent { return false }
            settled = true
        case .found(let bytes):
            pending = false
            settled = true
            let moment = now().timeIntervalSince1970
            guard let saved = try? JSONDecoder().decode(SavedSession.self, from: bytes),
                  saved.lasting, saved.alive(at: moment), SessionCookie.plain(saved.value) else {
                // Unreadable, or not persistent and past the end date the service gave it.
                marks?.set(Mark.gone.rawValue, forKey: Self.markKey)
                unerased = !vault.erase()
                sweepLater()
                return true
            }
            held = saved
            stored = saved.value
            // The video surface reads WebKit's copy, while the cookie's own date allows one.
            if let ends = saved.ends, ends > moment,
               let cookie = SessionCookie.rebuilt(saved.value, expires: Date(timeIntervalSince1970: ends)) {
                store.httpCookieStore.setCookie(cookie, completionHandler: nil)
            }
        }
        return true
    }

    // The Keychain outlives the app. The first launch of an install removes
    // whatever an earlier install left there, so deleting the app signs it
    // out. Returns false while that cannot be decided or done yet.
    private func fresh(_ vault: any SessionVault) -> Bool {
        guard tracked, !known else { return true }
        let files = FileManager.default
        if let installed, files.fileExists(atPath: installed.path) {
            known = true
            return true
        }
        // While the phone is locked nothing is certain, and nothing is erased.
        guard unlockedNow() else { return false }
        // The settings are removed with the app. A mark there saying a session
        // was saved can only come from this install, so the session is its own
        // even when the install itself could not be recorded.
        let own = marks?.string(forKey: Self.markKey) == Mark.held.rawValue
        // Erased before the install is recorded: a launch cut short in between,
        // or an erase that fails, leaves no record and is decided again.
        if !own, !vault.erase() { return false }
        known = true
        if let installed {
            try? files.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = files.createFile(atPath: installed.path, contents: nil,
                                 attributes: [.protectionKey: FileProtectionType.none])
        }
        return true
    }

    // MARK: Restoring

    // Brings back the session an earlier launch saved. The Keychain answers
    // at once. Only an earlier version's cookie, still in WebKit, is waited
    // for: if WebKit is slow the request goes without a session, and a late
    // answer is still taken.
    private func restore() async {
        guard !settled else { return }
        let moment = ContinuousClock.now
        if vault != nil {
            // A locked Keychain is asked again, at most twice a second.
            if looked.map({ moment - $0 > .milliseconds(500) }) ?? true {
                looked = moment
                guard !read() else { return }
            } else if pending {
                return
            }
        }
        guard !settled, !pending else { return }
        if asked.map({ moment - $0 > .seconds(6) }) ?? true { ask() }
        guard !missed else { return }
        let limit = moment + .seconds(4)
        while !settled, !missed, ContinuousClock.now < limit, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if !settled { missed = true }
    }

    private func ask() {
        asked = ContinuousClock.now
        let mark = changes
        store.httpCookieStore.getAllCookies { [weak self] found in
            Task { @MainActor [weak self] in self?.land(found, mark: mark) }
        }
    }

    private func land(_ found: [HTTPCookie], mark: Int) {
        // A sign-in or sign-out since the question was asked has the last word.
        guard !settled, mark == changes else { return }
        guard let cookie = found.first(where: SessionCookie.accepted) else {
            // WebKit can answer with nothing before it has read its own
            // store. One empty answer decides nothing: it is asked again,
            // and only several in a row mean there is no session.
            blanks += 1
            guard blanks < 5 else {
                settled = true
                missed = false
                // The Keychain had none either, so later launches need not look again.
                if vault != nil { marks?.set(Mark.gone.rawValue, forKey: Self.markKey) }
                return
            }
            // Requests stop waiting after the first answer. If a later one
            // has the session, whoever went without it is told.
            missed = true
            let wait = Duration.milliseconds(300 * blanks * blanks)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: wait)
                guard let self, !self.settled, mark == self.changes else { return }
                self.ask()
            }
            return
        }
        held = SavedSession(value: cookie.value, ends: cookie.expiresDate?.timeIntervalSince1970)
        // Kept in the Keychain once the service has confirmed it.
        carried = vault != nil
        settled = true
        if missed { onLateRestore?() }
        missed = false
    }

    // Removes every copy of the session WebKit still has.
    private func sweepLater() {
        let mark = changes
        store.httpCookieStore.getAllCookies { [weak self] found in
            Task { @MainActor [weak self] in self?.sweep(found, mark: mark) }
        }
    }

    private func sweep(_ found: [HTTPCookie], mark: Int) {
        // A sign-in since then has already replaced what was saved.
        guard mark == changes, held == nil else { return }
        for cookie in found where cookie.name == SessionCookie.name && cookie.domain == Site.host {
            store.httpCookieStore.delete(cookie, completionHandler: nil)
        }
    }
}

// Holds the session in memory only. Used by tests.
@MainActor
final class MemoryJar: CookieJar {
    private(set) var cookie: HTTPCookie?
    private(set) var owner: Account?
    private(set) var persistent = false
    let pending = false
    init() {}
    func header() async -> String? {
        cookie.flatMap { HTTPCookie.requestHeaderFields(with: [$0])["Cookie"] }
    }
    func accept(_ response: HTTPURLResponse) async {
        if let found = SessionCookie.find(in: response) {
            cookie = found
            owner = nil
            persistent = false
        }
    }
    func renew(_ response: HTTPURLResponse, sent: String?) async {
        guard let sent, let found = SessionCookie.find(in: response) else { return }
        let mine = await header()
        if mine == sent { cookie = found }
    }
    func note(owner user: Account, persistent lasting: Bool?, expiresAt: Double?) async {
        guard cookie != nil else { return }
        owner = user
        if let lasting { persistent = lasting }
    }
    func clear() async {
        cookie = nil
        owner = nil
        persistent = false
    }
}

@MainActor
final class API {
    let transport: any Transport
    let jar: any CookieJar
    // Read-only runs refuse every request that could change the service.
    var readOnly = false

    init(transport: any Transport = NetworkTransport(), jar: any CookieJar) {
        self.transport = transport
        self.jar = jar
    }

    func request(_ path: String, method: String = "GET", body: Data? = nil,
                 account: String? = nil, extra: [String: String] = [:]) async throws -> URLRequest {
        guard let url = URL(string: Site.base + "/api/v1/" + path), Site.firstParty(url) else {
            throw URLError(.badURL)
        }
        if readOnly && method != "GET" {
            throw APIError(status: 0, code: "read_only", message: "Changes are turned off in this run.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("web-v1", forHTTPHeaderField: "X-FilmDeck-Client")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let account { request.setValue(account, forHTTPHeaderField: "X-FilmDeck-Account") }
        if method != "GET" {
            request.setValue(Site.base, forHTTPHeaderField: "Origin")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body ?? Data("{}".utf8)
        }
        for (name, value) in extra { request.setValue(value, forHTTPHeaderField: name) }
        if let cookie = await jar.header() { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        return request
    }

    @discardableResult
    func send(_ request: URLRequest, accept: Set<Int> = [200]) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await transport.send(request)
        guard accept.contains(response.statusCode) else {
            let failure = APIError(data: data, response: response)
            // Only an answer about the session this phone has now can end it.
            // One about a session replaced since by a sign-in or a new
            // password, or about a request that went with none because the
            // saved one had not been read yet, says nothing about it.
            if failure.sessionEnded {
                let sent = request.value(forHTTPHeaderField: "Cookie")
                let current = await jar.header()
                if sent != current || (sent == nil && jar.pending) {
                    throw APIError(status: 0, code: "session_replaced", message: "Try that again.")
                }
            }
            throw failure
        }
        return (data, response)
    }

    func json<T: Decodable>(_ request: URLRequest, accept: Set<Int> = [200]) async throws -> T {
        let (data, _) = try await send(request, accept: accept)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
