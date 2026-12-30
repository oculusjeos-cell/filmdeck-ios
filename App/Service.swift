import Foundation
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

    // A signed-in request that the service no longer accepts for this account.
    var sessionEnded: Bool { status == 401 || (status == 409 && code == "account_changed") }

    init(status: Int, code: String = "", message: String = "", retryAfter: Int? = nil, failure: String? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
        self.failure = failure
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
                  failure: response.value(forHTTPHeaderField: "X-FilmDeck-Direct-Failure"))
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
    func clear() async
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
}

// The account session is saved only in WebKit's cookie store, which keeps it
// between launches and shares it with the video surface. Requests read a copy
// held in memory, so no request ever waits on WebKit: its cookie calls can
// answer late, or not at all, and a form must never hang on them.
@MainActor
final class WebCookieJar: CookieJar {
    let store: WKWebsiteDataStore
    // Keeps WebKit's cookie store awake before any video has loaded.
    private let anchor: WKWebView
    private var session: HTTPCookie?
    // True once the saved session has been read, or replaced or cleared here.
    private var settled: Bool
    private var asked: ContinuousClock.Instant?
    // A request already went out without waiting any longer for the saved session.
    private var missed = false
    // Counts sign-ins and sign-outs, so late WebKit answers cannot undo a newer one.
    private var changes = 0
    // Called when the saved session arrives after a request went without it.
    var onLateRestore: (() -> Void)?

    init(store chosen: WKWebsiteDataStore? = nil) {
        let store = chosen ?? .default()
        self.store = store
        // A store that is not kept between launches has nothing saved to read.
        settled = !store.isPersistent
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        anchor = WKWebView(frame: .zero, configuration: config)
    }

    func header() async -> String? {
        await restore()
        return session.flatMap { HTTPCookie.requestHeaderFields(with: [$0])["Cookie"] }
    }

    func accept(_ response: HTTPURLResponse) async {
        guard let cookie = SessionCookie.find(in: response) else { return }
        session = cookie
        settled = true
        changes += 1
        store.httpCookieStore.setCookie(cookie, completionHandler: nil)
    }

    func clear() async {
        let held = session
        session = nil
        settled = true
        changes += 1
        if let held { store.httpCookieStore.delete(held, completionHandler: nil) }
        // Anything saved by an earlier launch goes too.
        let mark = changes
        store.httpCookieStore.getAllCookies { [weak self] found in
            Task { @MainActor [weak self] in self?.sweep(found, mark: mark) }
        }
    }

    // Reads the session an earlier launch saved. WebKit normally answers at
    // once. If it does not, the request goes without a session, and a late
    // answer is still taken.
    private func restore() async {
        guard !settled else { return }
        let now = ContinuousClock.now
        if asked.map({ now - $0 > .seconds(6) }) ?? true {
            asked = now
            store.httpCookieStore.getAllCookies { [weak self] found in
                Task { @MainActor [weak self] in self?.land(found) }
            }
        }
        guard !missed else { return }
        let limit = now + .seconds(4)
        while !settled, ContinuousClock.now < limit, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(25))
        }
        if !settled { missed = true }
    }

    private func land(_ found: [HTTPCookie]) {
        guard !settled else { return }
        session = found.first(where: SessionCookie.accepted)
        settled = true
        if missed, session != nil { onLateRestore?() }
        missed = false
    }

    private func sweep(_ found: [HTTPCookie], mark: Int) {
        // A sign-in since then has already replaced what was saved.
        guard mark == changes else { return }
        for cookie in found where cookie.name == SessionCookie.name && cookie.domain == Site.host {
            store.httpCookieStore.delete(cookie, completionHandler: nil)
        }
    }
}

// Holds the session in memory only. Used by tests.
@MainActor
final class MemoryJar: CookieJar {
    private(set) var cookie: HTTPCookie?
    init() {}
    func header() async -> String? {
        cookie.flatMap { HTTPCookie.requestHeaderFields(with: [$0])["Cookie"] }
    }
    func accept(_ response: HTTPURLResponse) async {
        if let found = SessionCookie.find(in: response) { cookie = found }
    }
    func clear() async { cookie = nil }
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
        guard accept.contains(response.statusCode) else { throw APIError(data: data, response: response) }
        return (data, response)
    }

    func json<T: Decodable>(_ request: URLRequest, accept: Set<Int> = [200]) async throws -> T {
        let (data, _) = try await send(request, accept: accept)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
