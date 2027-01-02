import AVFoundation
import SwiftUI
import WebKit
import XCTest
@testable import FilmDeck

// Records every request and answers from a closure. Nothing reaches the network.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var count: Int { lock.withLock { total } }
    func add() -> Int {
        lock.withLock {
            total += 1
            return total
        }
    }
}

private final class StubTransport: Transport, @unchecked Sendable {
    struct Call {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data?
        // What follows the question mark, when there is one.
        var query: String?
        // Header names compare without case, as they do on the wire.
        func header(_ name: String) -> String? { headers[name.lowercased()] }
        var json: [String: Any] {
            (body.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        }
    }
    struct Answer {
        var status = 200
        var json: String
        var headers: [String: String] = [:]
    }

    private let lock = NSLock()
    private var calls: [Call] = []
    private let handler: (Call) -> Answer?

    init(_ handler: @escaping (Call) -> Answer?) { self.handler = handler }

    var log: [Call] { lock.withLock { calls } }
    func sent(_ method: String, _ path: String) -> [Call] { log.filter { $0.method == method && $0.path == path } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        var fields: [String: String] = [:]
        for (name, value) in request.allHTTPHeaderFields ?? [:] { fields[name.lowercased()] = value }
        let call = Call(method: request.httpMethod ?? "GET", path: url.path, headers: fields, body: request.httpBody,
                        query: url.query)
        let answer: Answer? = lock.withLock {
            calls.append(call)
            return handler(call)
        }
        guard let answer else { throw URLError(.notConnectedToInternet) }
        guard let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
                                             headerFields: answer.headers) else { throw URLError(.badServerResponse) }
        return (Data(answer.json.utf8), response)
    }
}

// Answers list requests from a table and remembers what was asked. A list
// with no answer is refused the way the service refuses one it does not have.
private final class ListDesk: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: String] = [:]
    private var asked: [String] = []
    private var cut = false

    var paths: [String] { lock.withLock { asked } }
    // Nothing can be reached while this is on.
    var down: Bool {
        get { lock.withLock { cut } }
        set { lock.withLock { cut = newValue } }
    }
    func set(_ key: FeedKey, _ json: String) { lock.withLock { answers[key.path()] = json } }
    func set(path: String, _ json: String) { lock.withLock { answers[path] = json } }
    func drop(_ key: FeedKey) { lock.withLock { answers[key.path()] = nil } }

    func load(_ path: String) throws -> Data {
        try lock.withLock {
            asked.append(path)
            if cut { throw URLError(.notConnectedToInternet) }
            guard let json = answers[path] else { throw APIError(status: 400) }
            return Data(json.utf8)
        }
    }
}

// A clock the test moves by hand.
private final class Hands: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_798_640_000)
}

// The clocks the watch-time tests move by hand: this iPhone's, and the
// service's beside it.
private final class WatchHand: @unchecked Sendable {
    private let lock = NSLock()
    private var wall = 1_798_640_000_000
    private var tick = ContinuousClock.now
    // How far the service's clock is ahead of this iPhone's.
    private let lead: Int

    init(lead: Int = 0) { self.lead = lead }

    var phone: Int { lock.withLock { wall } }
    var service: Int { lock.withLock { wall + lead } }
    var instant: ContinuousClock.Instant { lock.withLock { tick } }
    func pass(_ seconds: Int) {
        lock.withLock {
            wall += seconds * 1_000
            tick = tick + .seconds(seconds)
        }
    }
}

// A stand-in for the watch service. One session has the count at a time,
// receipts are taken in order and once, and each is credited only up to the
// service's own clock and the moment another start took the count.
private final class WatchDesk: @unchecked Sendable {
    enum Say {
        case usual
        case unreachable
        case answer(StubTransport.Answer)
    }

    private struct Held {
        let issued: Int
        var last = 0
        var end = 0
        var closed = false
        var cutAt: Int?
        var credited = 0
        var receipts: [Int: String] = [:]
        var credits: [Int: Int] = [:]
    }

    static let starts = "/api/v1/watch/sessions"

    private let lock = NSLock()
    private let hand: WatchHand
    private var held: [String: Held] = [:]
    private var opened: [String] = []
    private var counting: String?
    private var sum = 0
    private var span = 14_400_000
    private var first: ((StubTransport.Call) -> Say)?

    init(_ hand: WatchHand) { self.hand = hand }

    var sessions: [String] { lock.withLock { opened } }
    var total: Int { lock.withLock { sum } }
    func credited(_ id: String) -> Int { lock.withLock { held[id]?.credited ?? 0 } }
    // How long a session runs before it has to be carried on in another.
    func length(_ milliseconds: Int) { lock.withLock { span = milliseconds } }
    // What a call is answered with before the service's own rules are asked.
    func rule(_ rule: ((StubTransport.Call) -> Say)?) { lock.withLock { first = rule } }
    // Another device starts watching. It has the count from now on.
    func takeOver() {
        let now = hand.service
        lock.withLock {
            if let id = counting { held[id]?.cutAt = now }
            counting = "another-device"
        }
    }

    // The Date an answer carries, to the second, as the service writes it.
    static func date(_ milliseconds: Int) -> String {
        let writer = DateFormatter()
        writer.locale = Locale(identifier: "en_US_POSIX")
        writer.timeZone = TimeZone(secondsFromGMT: 0)
        writer.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return writer.string(from: Date(timeIntervalSince1970: Double(milliseconds) / 1_000))
    }

    static func refusal(_ status: Int, _ code: String, headers: [String: String] = [:]) -> StubTransport.Answer {
        StubTransport.Answer(status: status,
                             json: #"{"ok":false,"error":{"code":"\#(code)","message":"Refused."}}"#,
                             headers: headers)
    }

    func answer(_ call: StubTransport.Call) -> StubTransport.Answer? {
        let now = hand.service
        return lock.withLock { () -> StubTransport.Answer? in
            if let first {
                switch first(call) {
                case .usual: break
                case .unreachable: return nil
                case .answer(let given): return given
                }
            }
            if call.method == "POST", call.path == Self.starts { return start(call.json, now: now) }
            let prefix = Self.starts + "/"
            if call.method == "PUT", call.path.hasPrefix(prefix), call.path.hasSuffix("/chunks") {
                let id = String(call.path.dropFirst(prefix.count).dropLast("/chunks".count))
                return receipt(id, call.json, now: now)
            }
            return Self.refusal(404, "not_found")
        }
    }

    private func start(_ body: [String: Any], now: Int) -> StubTransport.Answer {
        let needed: Set<String> = ["schema", "sessionId", "startedAt", "media"]
        let taken: Set<String> = needed.union(["previousSessionId"])
        let given = Set(body.keys)
        guard given.isSuperset(of: needed), given.isSubset(of: taken),
              let id = body["sessionId"] as? String, let started = body["startedAt"] as? Int, held[id] == nil else {
            return Self.refusal(400, "invalid_watch")
        }
        guard abs(started - now) <= 300_000 else {
            return Self.refusal(410, "watch_start_expired", headers: ["Date": Self.date(now)])
        }
        if body["previousSessionId"] != nil {
            // A session that carries on by itself never takes the count from a newer start.
            guard let previous = body["previousSessionId"] as? String, counting == previous,
                  let old = held[previous], old.cutAt == nil else {
                return Self.refusal(409, "watch_session_superseded")
            }
        }
        if let old = counting, held[old]?.cutAt == nil { held[old]?.cutAt = now }
        held[id] = Held(issued: now)
        opened.append(id)
        counting = id
        let until = now + span
        let parts: [String] = [
            #"{"ok":true,"schema":1,"session":{"id":"\#(id)","mediaKey":"title","issuedAt":\#(now),"#,
            #""expiresAt":\#(until),"submitUntil":\#(until + 172_800_000),"serverNow":\#(now),"#,
            #""lastSequence":0,"lastEndMs":0,"active":true,"closed":false}}"#
        ]
        return StubTransport.Answer(status: 201, json: parts.joined())
    }

    private func receipt(_ id: String, _ body: [String: Any], now: Int) -> StubTransport.Answer {
        guard var session = held[id] else { return Self.refusal(410, "watch_session_unavailable") }
        let needed: Set<String> = ["schema", "sequence", "intervals", "ended"]
        guard Set(body.keys) == needed, let sequence = body["sequence"] as? Int,
              let spans = body["intervals"] as? [[Int]], let ended = body["ended"] as? Bool,
              spans.count <= 32, !spans.isEmpty || ended else {
            return Self.refusal(400, "invalid_watch")
        }
        func acknowledgement(_ amount: Int, replay: Bool) -> StubTransport.Answer {
            let active = counting == id && !session.closed && session.cutAt == nil
            let parts: [String] = [
                #"{"ok":true,"schema":1,"sessionId":"\#(id)","sequence":\#(sequence),"acknowledged":true,"#,
                #""replay":\#(replay),"creditedMs":\#(amount),"partial":false,"active":\#(active),"#,
                #""closed":\#(session.closed),"nextSequence":\#(session.last + 1),"totalMs":\#(sum)}"#
            ]
            return StubTransport.Answer(json: parts.joined())
        }
        let mark = "\(spans)|\(ended)"
        // The same receipt again is answered the same way and counts once.
        if let sent = session.receipts[sequence] {
            guard sent == mark else { return Self.refusal(409, "watch_chunk_conflict") }
            return acknowledgement(session.credits[sequence] ?? 0, replay: true)
        }
        guard !session.closed else { return Self.refusal(410, "watch_session_closed") }
        guard sequence == session.last + 1 else { return Self.refusal(409, "watch_sequence") }
        let ceiling = max(min(session.issued + span, session.cutAt ?? Int.max, now) - session.issued, 0)
        var end = session.end
        var measured = 0
        var earned = 0
        for pair in spans {
            guard pair.count == 2, pair[1] > pair[0], pair[1] - pair[0] <= 30_000 else {
                return Self.refusal(400, "invalid_watch")
            }
            guard pair[0] >= end else { return Self.refusal(409, "watch_interval_overlap") }
            end = pair[1]
            measured += pair[1] - pair[0]
            earned += max(min(pair[1], ceiling) - min(pair[0], ceiling), 0)
        }
        guard measured <= 30_000 else { return Self.refusal(400, "invalid_watch") }
        session.last = sequence
        session.end = end
        session.closed = ended
        session.receipts[sequence] = mark
        session.credits[sequence] = earned
        session.credited += earned
        held[id] = session
        sum += earned
        return acknowledgement(earned, replay: false)
    }
}

// A small stand-in for the account service, with switches for each denial.
private final class FakeService: @unchecked Sendable {
    typealias Answer = StubTransport.Answer
    static let cookie = "__Host-filmdeck-session=secret-session; Path=/; Secure; HttpOnly; SameSite=Lax"
    var revision = 3
    var library = LibraryData()
    var conflicts = 0
    var loginStatus = 200
    var patchStatus = 200
    var logoutFails = false
    var cancelled = true
    var acknowledged = true
    var imports = "[]"
    var email: String?

    private func user() -> String {
        let mail = email.map { #","email":"\#($0)""# } ?? ""
        return #"{"ok":true,"user":{"id":"u1","username":"mara"\#(mail)},"expiresAt":1900000000000}"#
    }
    private func denial(_ status: Int, _ code: String, _ message: String,
                        headers: [String: String] = [:]) -> Answer {
        Answer(status: status, json: #"{"ok":false,"error":{"code":"\#(code)","message":"\#(message)"}}"#,
                             headers: headers)
    }
    private func snapshot() -> String {
        let body = (try? JSONEncoder().encode(library)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return #"{"ok":true,"revision":\#(revision),"library":\#(body)}"#
    }
    private func apply(_ call: StubTransport.Call) {
        for change in call.json["changes"] as? [[String: Any]] ?? [] {
            // A synced choice, kept the way the service keeps it.
            if change["collection"] as? String == "preferences", let key = change["key"] as? String,
               let fields = change["entry"] as? [String: Any],
               let bytes = try? JSONSerialization.data(withJSONObject: fields),
               let choice = try? JSONDecoder().decode(Preference.self, from: bytes) {
                library.apply(LibraryChange(preference: choice, key: key))
                continue
            }
            guard let stack = (change["collection"] as? String).flatMap(Stack.init(rawValue:)),
                  let key = change["key"] as? String else { continue }
            var entry: Record?
            if let fields = change["entry"] as? [String: Any],
               let bytes = try? JSONSerialization.data(withJSONObject: fields) {
                entry = try? JSONDecoder().decode(Record.self, from: bytes)
            }
            library.apply(LibraryChange(collection: stack, key: key, entry: entry))
        }
    }

    func answer(_ call: StubTransport.Call) -> Answer? {
        let signedIn = call.header("Cookie")?.contains("secret-session") == true
        if call.method == "GET", call.path.hasPrefix("/api/v1/import-queue/") {
            return Answer(json: #"{"ok":true,"eligible":true}"#)
        }
        switch (call.method, call.path) {
        case ("GET", "/api/v1/status"):
            return Answer(json: #"{"ok":true,"accounts":{"available":true,"emailDelivery":true}}"#)
        case ("POST", "/api/v1/auth/login"), ("POST", "/api/v1/auth/register"):
            switch loginStatus {
            case 200:
                return Answer(status: call.path.hasSuffix("register") ? 201 : 200, json: user(),
                             headers: ["Set-Cookie": Self.cookie])
            case 401: return denial(401, "invalid_login", "That username or password is not right.")
            case 409: return denial(409, "account_exists", "That username is taken.")
            case 429: return denial(429, "rate_limited", "Slow down.", headers: ["Retry-After": "30"])
            default: return denial(503, "accounts_unavailable", "Accounts are unavailable.")
            }
        case ("GET", "/api/v1/auth/me"):
            return signedIn ? Answer(json: user()) : denial(401, "sign_in_required", "Sign in to continue.")
        case ("POST", "/api/v1/auth/logout"):
            return logoutFails ? nil : Answer(json: #"{"ok":true}"#)
        case ("POST", "/api/v1/auth/reset-request"):
            return Answer(json: #"{"ok":true,"message":"If that account has an email, a reset link is on its way."}"#)
        case ("PATCH", "/api/v1/auth/email"):
            email = call.json["email"] as? String
            if email?.isEmpty == true { email = nil }
            return Answer(json: user())
        case ("POST", "/api/v1/auth/password"):
            return Answer(json: user(), headers: ["Set-Cookie": Self.cookie])
        case ("POST", "/api/v1/auth/delete"):
            if call.json["password"] as? String != "right-password" {
                return denial(403, "wrong_password", "That password is not right.")
            }
            return Answer(json: #"{"ok":true,"deleted":true}"#)
        case ("GET", "/api/v1/library"):
            return signedIn ? Answer(json: snapshot()) : denial(401, "sign_in_required", "Sign in to continue.")
        case ("PATCH", "/api/v1/library"):
            if patchStatus == 401 { return denial(401, "sign_in_required", "Sign in to continue.") }
            if patchStatus != 200 { return denial(patchStatus, "service_unavailable", "Unavailable.") }
            if conflicts > 0 {
                conflicts -= 1
                revision += 1
                return denial(412, "revision_conflict", "The library changed.")
            }
            guard call.header("If-Match") == "\"\(revision)\"" else {
                return denial(412, "revision_conflict", "The library changed.")
            }
            apply(call)
            revision += 1
            return Answer(json: snapshot())
        case ("GET", "/api/v1/my-imports"):
            return Answer(json: #"{"ok":true,"imports":\#(imports)}"#)
        case ("POST", "/api/v1/my-imports/cancel"):
            return Answer(json: #"{"ok":true,"cancelled":\#(cancelled)}"#)
        case ("POST", "/api/v1/my-imports/ack"):
            return Answer(json: #"{"ok":true,"acknowledged":\#(acknowledged)}"#)
        case ("POST", "/api/v1/my-imports/link"):
            return Answer(json: #"{"ok":true}"#)
        default:
            return denial(404, "not_found", "Not found.")
        }
    }
}

// Stands in for FilmDeck's shared Drive: its list, where a file is now, and
// the file itself in the short ranges the service answers.
private final class DriveDesk: @unchecked Sendable {
    typealias Answer = StubTransport.Answer
    // Nil is a service from before the shared list.
    var list: String? = #"{"ok":true,"items":[]}"#
    var files: [String: String] = [:]
    var version = 7
    // Nothing can be reached while this is on.
    var down = false
    // Ranges that start at or past this byte cannot be reached.
    var cut: Int?
    // The most bytes one answer holds.
    var limit = 8

    private static let missing = Answer(status: 404, json: #"{"ok":false,"error":{"code":"not_found","message":"Not found."}}"#)

    func answer(_ call: StubTransport.Call) -> Answer? {
        if down { return nil }
        let play = "/api/v1/my-imports/play/"
        let media = "/api/v1/shared-media/"
        if call.path == "/api/v1/shared-library" {
            return list.map { Answer(json: $0) } ?? Self.missing
        }
        if call.path.hasPrefix(play) {
            let key = String(call.path.dropFirst(play.count))
            guard files[key] != nil else { return Self.missing }
            return Answer(json: #"{"ok":true,"playbackPath":"\#(media)\#(key)?v=\#(version)","mimeType":"video/mp4"}"#)
        }
        guard call.path.hasPrefix(media) else { return Self.missing }
        let key = String(call.path.dropFirst(media.count))
        guard let body = files[key], call.query == "v=\(version)" else { return Self.missing }
        let bytes = Array(body.utf8)
        let refused = Answer(status: 416, json: "", headers: ["Content-Range": "bytes */\(bytes.count)"])
        guard let asked = call.header("Range"), asked.hasPrefix("bytes=") else { return refused }
        let ends: [Int] = asked.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        guard ends.count == 2, ends[0] <= ends[1], ends[0] < bytes.count else { return refused }
        if let cut, ends[0] >= cut { return nil }
        let last = min(ends[1], ends[0] + limit - 1, bytes.count - 1)
        let piece = String(decoding: bytes[ends[0]...last], as: UTF8.self)
        return Answer(status: 206, json: piece, headers: [
            "Content-Type": "video/mp4", "Content-Range": "bytes \(ends[0])-\(last)/\(bytes.count)"
        ])
    }
}

final class FilmDeckTests: XCTestCase {
    private let series = Film(imdb: "tt0903747", title: "Breaking Bad", year: 2008, kind: "tv")
    private let inception = Film(imdb: "tt1375666", title: "Inception", year: 2010, kind: "movie")
    private let dune = Film(imdb: "tt1160419", title: "Dune", year: 2021, kind: "movie")
    private let batman = Film(imdb: "tt1877830", title: "The Batman", year: 2022, kind: "movie")

    private func storage() throws -> (UserDefaults, String) {
        let suite = "FilmDeckTests." + UUID().uuidString
        return (try XCTUnwrap(UserDefaults(suiteName: suite)), suite)
    }

    @MainActor
    private func account(_ service: FakeService, defaults: UserDefaults? = nil) -> (Library, MemoryJar, StubTransport) {
        let stub = StubTransport { service.answer($0) }
        let jar = MemoryJar()
        return (Library(defaults: defaults, api: API(transport: stub, jar: jar)), jar, stub)
    }

    // MARK: Catalog and identity

    func testBundledCatalogMatchesFilmDeck() throws {
        let catalog = try Catalog.bundled()
        let all = catalog.rows.flatMap(\.movies)
        XCTAssertEqual(catalog.rows.count, 30)
        XCTAssertEqual(catalog.unique(all).count, 381)
        XCTAssertTrue(catalog.excluded.isDisjoint(with: all.map(\.id)))
        XCTAssertTrue(all.allSatisfy { $0.valid && Site.image($0.poster) != nil })
        XCTAssertEqual(Set(catalog.rows.map(\.group)), Set(SectionKind.allCases.map(\.id)))
        for row in catalog.rows {
            XCTAssertFalse(row.movies.isEmpty)
            XCTAssertEqual(row.movies.count, Set(row.movies.map(\.id)).count)
        }
        let results = catalog.results(for: "breaking BAD", including: [series])
        XCTAssertEqual(results.first?.id, series.id)
        XCTAssertEqual(results.filter { $0.id == series.id }.count, 1)
        XCTAssertEqual(results.first?.seasons?.first?.entries.count, 7)
    }

    func testEpisodeIdentityAndSpecialsNeverBecomeMovies() {
        let item = Selection(series, season: 0, episode: 0)
        XCTAssertEqual(item.id, "tt0903747|tv|S0E0")
        XCTAssertEqual(item.url?.absoluteString, Site.base + "/t/tt0903747?s=0&e=0")
        XCTAssertNil(item.importKey)
        XCTAssertNil(Selection(series, season: -1, episode: 1).url)
        XCTAssertNil(Selection(series, season: 2, episode: 10000).url)
        XCTAssertNil(Selection(Film(imdb: "tt123456?extra", title: "Invalid")).url)
        let movie = Selection(Film(imdb: "tt1375666", title: "Inception"), season: 7, episode: 2)
        XCTAssertEqual(movie.id, "tt1375666|movie")
        XCTAssertEqual(movie.url?.absoluteString, Site.base + "/t/tt1375666")
        XCTAssertEqual(movie.importKey, "tt1375666")
        XCTAssertEqual(Selection(series, season: 2, episode: 3).importKey, "tt0903747:2:3")
        XCTAssertEqual(Selection(series, season: 2, episode: 3).heading, "Breaking Bad \u{00B7} S2 E3")
    }

    func testRemoteResultsHonorTVClassification() throws {
        let data = Data(#"""
        {"d":[
            {"id":"tt0903747","l":"Series","kind":"documentary","qid":"tvSeries","i":{"imageUrl":"https://m.media-amazon.com/cover.jpg"}},
            {"id":"tt1234567","l":"Single","kind":"tv","qid":"tvSpecial","i":{"imageUrl":"https://image.tmdb.org/poster.png"}},
            {"id":"tt1234568","l":"Episode","qid":"tvEpisode","i":{"imageUrl":"https://image.tmdb.org/p.jpg"}},
            {"id":"tt1234569","l":"Bad link","i":{"imageUrl":"https://m.media-amazon.com.bad.invalid/image.jpg"}}
        ]}
        """#.utf8)
        let entries = try JSONDecoder().decode(Suggestions.self, from: data).d.compactMap(\.film)
        XCTAssertEqual(entries.map(\.isSeries), [true, false])
    }

    func testSpecificEpisodeMetadataOverridesCount() throws {
        let data = Data(#"{"imdb":"tt0903747","seasons":[{"n":0,"eps":3,"episodes":[{"n":5,"title":"Short"},{"n":0,"title":"Premiere"}]}]}"#.utf8)
        let info = try JSONDecoder().decode(Details.self, from: data)
        let first = try XCTUnwrap(info.seasons?.first)
        XCTAssertEqual(first.entries.map(\.n), [0, 5])
        XCTAssertEqual(first.entries.first?.title, "Premiere")
        XCTAssertTrue(Season(n: 1, eps: 0).entries.isEmpty)
    }

    func testFactsLineMatchesFilmDeck() {
        let film = Film(imdb: "tt1375666", title: "Inception", year: 2010, kind: "movie",
                        genres: ["Action", "Sci-Fi", "Thriller"], rating: 8.8)
        XCTAssertEqual(film.meta, "2010 \u{00B7} \u{2605} 8.8 \u{00B7} Action \u{00B7} Sci-Fi")
        XCTAssertEqual(film.caption, "2010 \u{00B7} Movie")
        XCTAssertEqual(series.caption, "2008 \u{00B7} Series")
        XCTAssertEqual(film.logo?.absoluteString, "https://images.metahub.space/logo/medium/tt1375666/img")
    }

    // MARK: Playback

    func testPlaybackAddressesNameExactTitleAndToken() throws {
        let movie = Selection(inception)
        let episode = Selection(series, season: 2, episode: 3)
        XCTAssertEqual(Playback.direct(movie, token: "tok")?.absoluteString,
                       "https://movies.navideck.xyz/p/direct/tt1375666?fd-session=1&fd-load=tok")
        XCTAssertEqual(Playback.direct(episode, token: "tok")?.absoluteString,
                       "https://movies.navideck.xyz/p/direct/tt0903747?fd-session=1&fd-load=tok&kind=tv&s=2&e=3")
        XCTAssertEqual(Playback.shell(episode, token: "tok")?.absoluteString,
                       "https://movies.navideck.xyz/p/cinesrc/tt0903747?fd-load=tok&kind=tv&s=2&e=3")
        XCTAssertEqual(
            Playback.shell(movie, token: "tok", resume: 3108.7, server: .aurora, caption: "en", muted: true)?.absoluteString,
            "https://movies.navideck.xyz/p/cinesrc/tt1375666?fd-load=tok&resume=3108&fd-cinesrc-server=aurora&fd-caption=en&fd-muted=1")
        XCTAssertEqual(Playback.shell(movie, token: "tok", resume: 3)?.absoluteString,
                       "https://movies.navideck.xyz/p/cinesrc/tt1375666?fd-load=tok")
        XCTAssertNil(Playback.shell(Selection(series, season: 0, episode: 1), token: "tok"))
        XCTAssertNil(Playback.shell(movie, token: "bad token"))
        XCTAssertNil(Playback.direct(movie, token: ""))
        XCTAssertNil(Playback.direct(Selection(Film(imdb: "tt1?x", title: "Bad")), token: "tok"))
        XCTAssertTrue(Playback.validToken(Playback.token()))
        XCTAssertNotEqual(Playback.token(), Playback.token())

        let config = PlayConfig(imdb: "tt1375666", playbackUrls: ["//evil.example/x", "https://evil.example/x",
                                                                  "/api/v1/shared-media/tt1375666?v=1"],
                                mediaKey: "tt1375666|movie", loadToken: "tok")
        XCTAssertEqual(Playback.media(config, for: movie, token: "tok")?.absoluteString,
                       "https://movies.navideck.xyz/api/v1/shared-media/tt1375666?v=1")
        XCTAssertNil(Playback.media(config, for: movie, token: "other"))
        XCTAssertNil(Playback.media(config, for: episode, token: "tok"))
        var wrong = config
        wrong.mediaKey = "tt1375666|tv|S1E1"
        XCTAssertNil(Playback.media(wrong, for: movie, token: "tok"))
        wrong = config
        wrong.playbackUrls = ["https://evil.example/x"]
        XCTAssertNil(Playback.media(wrong, for: movie, token: "tok"))

        XCTAssertEqual(Playback.subtitles(episode, language: nil), "/subtitles/tt0903747?list=1&kind=tv&s=2&e=3")
        XCTAssertEqual(Playback.subtitles(movie, language: "spa"), "/subtitles/tt1375666?lang=spa")
        XCTAssertNil(Playback.subtitles(movie, language: "en&x=1"))
        XCTAssertEqual(Playback.clock(3725), "1:02:05")
        XCTAssertEqual(Playback.clock(65), "1:05")
        // Only the two real servers can be asked for by name.
        XCTAssertEqual(Playback.shell(movie, token: "tok", server: .nebula)?.absoluteString,
                       "https://movies.navideck.xyz/p/cinesrc/tt1375666?fd-load=tok&fd-cinesrc-server=nebula")
    }

    func testShellEventsNeedMatchingIdentity() {
        let key = "tt0903747|tv|S2E3"
        func event(_ fields: [String: Any], token: String = "tok", media: String? = nil) -> ShellEvent? {
            var body = fields
            body["loadToken"] = token
            body["mediaKey"] = media ?? key
            return ShellEvent.parse(body, token: "tok", mediaKey: key)
        }
        XCTAssertEqual(event(["type": "filmdeck-source-good"]), .good)
        XCTAssertEqual(event(["type": "filmdeck-source-waiting"]), .waiting)
        XCTAssertNil(event(["type": "filmdeck-source-good"], token: "stale"))
        XCTAssertNil(event(["type": "filmdeck-source-good"], media: "tt0903747|tv|S2E4"))
        XCTAssertNil(event(["type": "something-else"]))
        XCTAssertEqual(event(["type": "filmdeck-source-failed", "reason": "source-down"]), .failed("source-down"))
        XCTAssertEqual(event(["type": "filmdeck-source-failed", "reason": "<script>"]), .failed("unknown"))
        XCTAssertEqual(event(["type": "fd-progress", "currentTime": 12.5, "duration": 2820, "ended": false]),
                       .progress(time: 12.5, duration: 2820, ended: false))
        XCTAssertEqual(event(["type": "fd-progress", "currentTime": -4, "duration": "x"]),
                       .progress(time: 0, duration: 0, ended: false))
        XCTAssertEqual(event(["type": "filmdeck-outside-state", "currentTime": 30, "duration": 2820,
                              "paused": true, "muted": true]),
                       .state(time: 30, duration: 2820, paused: true, muted: true))
        XCTAssertEqual(event(["type": "filmdeck-playback-state", "paused": true]), .playback(paused: true))
        XCTAssertEqual(ShellEvent.words(for: "source-down"), "This title is not available right now.")
        // "silent" means the source never answered, not that it has no sound.
        XCTAssertEqual(ShellEvent.words(for: "silent"), "This source stopped responding.")
        XCTAssertEqual(event(["type": "filmdeck-outside-server", "server": "aurora"]), .server("aurora"))
        XCTAssertNil(event(["type": "filmdeck-outside-server", "server": "Aurora <b>"]))
        XCTAssertNil(event(["type": "filmdeck-outside-server", "server": ""]))
    }

    // MARK: Outside source recovery

    func testOutsideServersAreTheTwoRealFiles() {
        XCTAssertEqual(WebServer.allCases, [.auto, .nebula, .aurora])
        XCTAssertEqual(WebServer.auto.file, .nebula)
        XCTAssertEqual(WebServer.nebula.file, .nebula)
        XCTAssertEqual(WebServer.aurora.file, .aurora)
        XCTAssertEqual(WebServer.file(named: "aurora"), .aurora)
        // Orbit and Wave are names for Nebula's file.
        for name in ["nebula", "orbit", "wave"] { XCTAssertEqual(WebServer.file(named: name), .nebula, name) }
        XCTAssertNil(WebServer.file(named: "auto"))
        XCTAssertNil(WebServer.file(named: "elsewhere"))

        // Other server always asks for the file that is not the current one.
        XCTAssertEqual(Recovery.manual(after: .auto, playing: nil), .aurora)
        XCTAssertEqual(Recovery.manual(after: .nebula, playing: .nebula), .aurora)
        XCTAssertEqual(Recovery.manual(after: .aurora, playing: nil), .auto)
        // Aurora was asked for and Nebula's file came back: asking again would be the same request.
        XCTAssertEqual(Recovery.manual(after: .aurora, playing: .nebula), .auto)
        XCTAssertEqual(Recovery.manual(after: .auto, playing: .aurora), .nebula)

        XCTAssertEqual(Attempt(server: .auto).words, "auto")
        XCTAssertEqual(Attempt(server: .aurora, picked: true, file: "aurora").words, "picked aurora=aurora")
        XCTAssertEqual(Attempt(server: .auto, file: "nebula", reason: "stalled", remote: true).words,
                       "auto=nebula remote stalled")
        XCTAssertEqual(Attempt(server: .auto, reason: "no-response").words, "auto local no-response")
        // The start bound leaves the page's own 22 second window whole.
        XCTAssertGreaterThanOrEqual(Pace.live.start, 30)
    }

    func testRecoveryPlanIsBoundedDistinctAndNeverLoops() {
        // The page ran out of time: the other file, then one fresh load, then the viewer.
        var late = Recovery()
        late.began(.auto)
        XCTAssertEqual(late.next(after: "no-progress", on: .auto, playing: nil), .aurora)
        late.began(.aurora)
        XCTAssertEqual(late.next(after: "no-progress", on: .aurora, playing: nil), .aurora)
        late.began(.aurora)
        XCTAssertNil(late.next(after: "no-progress", on: .aurora, playing: nil))
        XCTAssertEqual(late.loads, Recovery.limit)

        // The page never reached the phone: one fresh load of the same server first.
        for reason in ["no-response", "page-load-1001", "page-status-503", "page-stopped"] {
            var absent = Recovery()
            absent.began(.auto)
            XCTAssertEqual(absent.next(after: reason, on: .auto, playing: nil), .auto, reason)
            absent.began(.auto)
            XCTAssertEqual(absent.next(after: reason, on: .auto, playing: nil), .aurora, reason)
            absent.began(.aurora)
            XCTAssertNil(absent.next(after: reason, on: .aurora, playing: nil), reason)
        }

        // A file that is bad gets no second load. Each real file is asked once.
        for reason in ["stalled", "no-stream", "slow-start", "stalled-start", "runtime-mismatch"] {
            var bad = Recovery()
            bad.began(.auto)
            bad.heard("nebula")
            XCTAssertEqual(bad.next(after: reason, on: .auto, playing: .nebula), .aurora, reason)
            bad.began(.aurora)
            bad.heard("aurora")
            XCTAssertNil(bad.next(after: reason, on: .aurora, playing: .aurora), reason)
            XCTAssertEqual(bad.loads, 2)
        }

        // A language or identity ruling is final.
        for reason in ["wrong-language", "source-identity-mismatch", "not-in-library", "special"] {
            var ruled = Recovery()
            ruled.began(.auto)
            XCTAssertNil(ruled.next(after: reason, on: .auto, playing: nil), reason)
        }

        // FilmDeck moved an automatic start to Aurora. The player does not go back to Nebula.
        var moved = Recovery()
        moved.began(.auto)
        moved.heard("aurora")
        XCTAssertNil(moved.next(after: "stalled", on: .auto, playing: .aurora))
        XCTAssertEqual(moved.next(after: "no-progress", on: .auto, playing: .aurora), .auto)
        moved.began(.auto)
        XCTAssertNil(moved.next(after: "no-progress", on: .auto, playing: .aurora))

        // Aurora was asked for and the source answered with Nebula's file: both are used up.
        var fell = Recovery()
        fell.began(.aurora)
        fell.heard("nebula")
        XCTAssertNil(fell.next(after: "no-stream", on: .aurora, playing: .nebula))

        // The viewer's own Aurora pick falls back to the automatic file.
        var picked = Recovery()
        picked.began(.aurora)
        XCTAssertEqual(picked.next(after: "no-stream", on: .aurora, playing: nil), .auto)
    }

    // MARK: Servers FilmDeck rules out for a title

    func testServerRulingIsReadFromFilmDecksOwnHeaders() throws {
        XCTAssertEqual(WebServer.files, [.nebula, .aurora])
        XCTAssertEqual(ServerRule.open, ServerRule())
        XCTAssertEqual(ServerRule.open.allowed, [.nebula, .aurora])
        XCTAssertEqual(ServerRule.open.choices, [.auto, .nebula, .aurora])
        XCTAssertEqual(ServerRule.open.words, "open")
        XCTAssertEqual(ServerRule.open.stand(in: .aurora), .aurora)

        // One file ruled out: the other is the only one, so there is nothing to pick.
        let pinned = ServerRule(excluded: "aurora", preferred: "nebula")
        XCTAssertEqual(pinned.excluded, [.aurora])
        XCTAssertEqual(pinned.preferred, .nebula)
        XCTAssertEqual(pinned.allowed, [.nebula])
        XCTAssertTrue(pinned.choices.isEmpty)
        XCTAssertEqual(pinned.stand(in: .aurora), .nebula)
        XCTAssertEqual(pinned.stand(in: .auto), .auto)
        XCTAssertEqual(pinned.stand(in: .nebula), .nebula)
        XCTAssertEqual(pinned.words, "excluded aurora, preferred nebula")
        XCTAssertEqual(pinned.unread, 0)
        XCTAssertNotEqual(pinned, .open)

        // The other way round, with no preference named: Automatic stands in.
        let flipped = ServerRule(excluded: "nebula")
        XCTAssertEqual(flipped.allowed, [.aurora])
        XCTAssertNil(flipped.preferred)
        XCTAssertEqual(flipped.stand(in: .nebula), .auto)
        XCTAssertEqual(flipped.stand(in: .aurora), .aurora)
        XCTAssertEqual(flipped.words, "excluded nebula")

        // A list with spaces, an empty entry and a name that is not one of the
        // two files. The odd name is counted, and a preferred file that is
        // also ruled out is no preference.
        let loose = ServerRule(excluded: " aurora , orbit,,NEBULA", preferred: "nebula")
        XCTAssertEqual(loose.excluded, [.aurora, .nebula])
        XCTAssertNil(loose.preferred)
        XCTAssertEqual(loose.unread, 1)
        XCTAssertTrue(loose.allowed.isEmpty)
        XCTAssertTrue(loose.choices.isEmpty)
        XCTAssertEqual(loose.stand(in: .aurora), .auto)
        XCTAssertEqual(loose.words, "excluded nebula aurora")
        // Automatic is not a file, so it cannot be ruled out or preferred.
        let odd = ServerRule(excluded: "auto", preferred: "auto, elsewhere")
        XCTAssertTrue(odd.excluded.isEmpty)
        XCTAssertNil(odd.preferred)
        XCTAssertEqual(odd.unread, 3)
        XCTAssertEqual(odd.choices, [.auto, .nebula, .aurora])
        // A preference alone rules nothing out.
        XCTAssertEqual(ServerRule(preferred: "nebula").choices, [.auto, .nebula, .aurora])
        XCTAssertEqual(ServerRule(preferred: "nebula").words, "open")

        // The headers of FilmDeck's own answer, whatever case their names arrive in.
        let url = try XCTUnwrap(URL(string: "https://movies.navideck.xyz/p/cinesrc/tt0903747?fd-load=tok&kind=tv&s=2&e=3"))
        for names in [["x-filmdeck-cine-excluded", "x-filmdeck-cine-preferred"],
                      ["X-FilmDeck-Cine-Excluded", "X-FilmDeck-Cine-Preferred"]] {
            let answer = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                names[0]: "aurora", names[1]: "nebula", "Content-Type": "text/html; charset=utf-8"
            ]))
            XCTAssertEqual(ServerRule(answer), pinned, names[0])
        }
        // An answer with no such headers leaves both files open.
        let plain = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                  headerFields: ["Content-Type": "text/html; charset=utf-8"]))
        XCTAssertEqual(ServerRule(plain), .open)
        XCTAssertEqual(ServerRule.excludedHeader, "X-FilmDeck-Cine-Excluded")
        XCTAssertEqual(ServerRule.preferredHeader, "X-FilmDeck-Cine-Preferred")
    }

    func testRecoveryNeverAsksForAFileFilmDeckRuledOut() {
        // The one file ran out of time: one fresh load of it, then the viewer.
        var late = Recovery()
        late.barred = [.aurora]
        late.began(.auto)
        XCTAssertEqual(late.next(after: "no-progress", on: .auto, playing: nil), .auto)
        late.began(.auto)
        XCTAssertNil(late.next(after: "no-progress", on: .auto, playing: nil))
        XCTAssertEqual(late.loads, 2)

        // The page never reached the phone: the same single fresh load.
        for reason in ["no-response", "page-load-1001", "page-status-503", "page-stopped"] {
            var absent = Recovery()
            absent.barred = [.aurora]
            absent.began(.auto)
            XCTAssertEqual(absent.next(after: reason, on: .auto, playing: nil), .auto, reason)
            absent.began(.auto)
            XCTAssertNil(absent.next(after: reason, on: .auto, playing: nil), reason)
        }

        // A picture that stopped has no other file to move to, so it gets the fresh load.
        for reason in ["stalled", "slow-start", "stalled-start", "silent", "source-down"] {
            var still = Recovery()
            still.barred = [.aurora]
            still.began(.auto)
            still.heard("nebula")
            XCTAssertEqual(still.next(after: reason, on: .auto, playing: .nebula), .auto, reason)
            still.began(.auto)
            still.heard("nebula")
            XCTAssertNil(still.next(after: reason, on: .auto, playing: .nebula), reason)
            XCTAssertEqual(still.loads, 2)
        }

        // A file that is no good is not loaded again, and the ruled out one is not a way out.
        for reason in ["no-stream", "runtime-mismatch"] {
            var bad = Recovery()
            bad.barred = [.aurora]
            bad.began(.auto)
            bad.heard("nebula")
            XCTAssertNil(bad.next(after: reason, on: .auto, playing: .nebula), reason)
            XCTAssertEqual(bad.loads, 1)
        }

        // A language or identity ruling is still final.
        for reason in ["wrong-language", "source-identity-mismatch", "not-in-library", "special"] {
            var ruled = Recovery()
            ruled.barred = [.aurora]
            ruled.began(.auto)
            XCTAssertNil(ruled.next(after: reason, on: .auto, playing: nil), reason)
        }

        // The page came up on the ruled out file: one fresh load of the allowed one.
        XCTAssertEqual(Recovery.remedy(for: "excluded-server"), .reload)
        XCTAssertEqual(ShellEvent.words(for: "excluded-server"), "This source did not match the title.")
        for server in [WebServer.auto, .nebula] {
            var strayed = Recovery()
            strayed.barred = [.aurora]
            strayed.began(server)
            strayed.heard("aurora")
            XCTAssertEqual(strayed.next(after: "excluded-server", on: server, playing: .aurora), server)
            strayed.began(server)
            strayed.heard("aurora")
            XCTAssertNil(strayed.next(after: "excluded-server", on: server, playing: .aurora))
        }

        // Only Aurora allowed: the same bounds on the other file.
        var flipped = Recovery()
        flipped.barred = [.nebula]
        flipped.began(.aurora)
        XCTAssertEqual(flipped.next(after: "no-progress", on: .aurora, playing: nil), .aurora)
        flipped.began(.aurora)
        XCTAssertNil(flipped.next(after: "no-progress", on: .aurora, playing: nil))

        // With one file there is no other server to offer.
        XCTAssertNil(Recovery.manual(after: .auto, playing: nil, barred: [.aurora]))
        XCTAssertNil(Recovery.manual(after: .nebula, playing: .nebula, barred: [.aurora]))
        XCTAssertNil(Recovery.manual(after: .auto, playing: .aurora, barred: [.aurora]))
        XCTAssertNil(Recovery.manual(after: .aurora, playing: .aurora, barred: [.nebula]))
        XCTAssertNil(Recovery.manual(after: .auto, playing: nil, barred: [.nebula, .aurora]))
        XCTAssertEqual(Recovery.manual(after: .auto, playing: nil, barred: []), .aurora)
    }

    #if DEBUG
    @MainActor
    private func staged(_ steps: [OutsideStep], rule: ServerRule = .open) -> (PlayerModel, OutsideStage) {
        let library = Library(defaults: nil, api: API(transport: StubTransport { _ in nil }, jar: MemoryJar()))
        let model = PlayerModel(item: Selection(series, season: 2, episode: 3), library: library,
                                store: WKWebsiteDataStore.nonPersistent(), simulated: true)
        let stage = OutsideStage(steps, beat: .milliseconds(40), rule: rule)
        model.pace = Pace(start: 2, stall: 2, buffer: 0.4)
        model.stage = { url, server, start in stage.surface(url, server, start) }
        return (model, stage)
    }

    @MainActor
    private func until(_ seconds: Double = 12, _ check: () -> Bool) async -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < end {
            if check() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return check()
    }

    // Broken, broken, working: the player gets there with no one touching it.
    @MainActor
    func testOutsideSourceRecoversByItself() async {
        let (model, stage) = staged([.stuck, .stuck])
        await model.start()
        XCTAssertEqual(model.status, "web loading")
        let stale = stage.made.first?.onEvent
        var failureShown = false
        let played = await until {
            if model.failureWords != nil { failureShown = true }
            return model.status == "web playing"
        }
        XCTAssertTrue(played, model.status + " | " + model.trail)
        XCTAssertFalse(failureShown, "The failure screen showed while the player was recovering.")
        XCTAssertEqual(model.trail, "auto remote no-progress > aurora remote no-progress > aurora=aurora")
        XCTAssertEqual(model.server, .aurora)
        XCTAssertEqual(model.source, "aurora")
        XCTAssertEqual(stage.made.count, 3)
        XCTAssertEqual(stage.made.map { $0.server }, [.auto, .aurora, .aurora])
        XCTAssertFalse(stage.made[0].url.absoluteString.contains("fd-cinesrc-server"))
        XCTAssertTrue(stage.made[1].url.absoluteString.contains("fd-cinesrc-server=aurora"))
        // Every load has its own token, and the earlier loads are shut.
        XCTAssertEqual(Set(stage.made.map { $0.url.absoluteString }).count, 3)
        XCTAssertEqual(stage.made.map { $0.ended }, [true, true, false])

        // A late word from the first load changes nothing.
        stale?(.failed("no-stream"))
        stale?(.progress(time: 2_000, duration: 2_820, ended: false))
        XCTAssertEqual(model.status, "web playing")
        XCTAssertLessThan(model.elapsed, 100)
        let before = model.elapsed
        let moving = await until { model.elapsed > before }
        XCTAssertTrue(moving, "The clock is not moving after recovery.")
        model.close()
        XCTAssertEqual(stage.made.map { $0.ended }, [true, true, true])
    }

    // Every load fails: the failure shows once, with the viewer's choices, and stays.
    @MainActor
    func testOutsideSourceEndsWithTheViewersChoice() async {
        let (model, stage) = staged([.stuck, .stuck, .stuck])
        await model.start()
        let gaveUp = await until { model.status == "web failed remote no-progress" }
        XCTAssertTrue(gaveUp, model.status + " | " + model.trail)
        XCTAssertEqual(model.trail, "auto remote no-progress > aurora remote no-progress > aurora remote no-progress")
        XCTAssertEqual(model.failureWords, "This source stopped responding.")
        XCTAssertTrue(model.canSwitch)
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(stage.made.count, Recovery.limit, "The player loaded again after giving up.")
        XCTAssertEqual(model.status, "web failed remote no-progress")

        // Other server asks for the file that was not the last one tried.
        model.otherServer()
        let played = await until { model.status == "web playing" }
        XCTAssertTrue(played, model.status + " | " + model.trail)
        XCTAssertEqual(stage.made.count, 4)
        XCTAssertEqual(stage.made[3].server, .auto)
        XCTAssertTrue(model.trail.hasSuffix(" > picked auto=nebula"), model.trail)
        XCTAssertFalse(model.canSwitch)
        model.close()
    }

    // A picture that stops moving is replaced from the same spot.
    @MainActor
    func testStalledOutsideSourceMovesOnFromTheSameSpot() async {
        let (model, stage) = staged([.stalls])
        await model.start()
        let recovered = await until { stage.made.count == 2 && model.status == "web playing" }
        XCTAssertTrue(recovered, model.status + " | " + model.trail)
        XCTAssertEqual(model.trail, "auto=nebula remote stalled > aurora=aurora")
        XCTAssertTrue(stage.made[1].url.absoluteString.contains("resume=6"), stage.made[1].url.absoluteString)
        XCTAssertGreaterThanOrEqual(model.elapsed, 6)
        let before = model.elapsed
        let moving = await until { model.elapsed > before }
        XCTAssertTrue(moving, "The clock is not moving after the stall.")
        XCTAssertFalse(model.buffering)
        model.close()
    }

    // The page did not reach the phone, said nothing, or stopped: each has its own answer.
    @MainActor
    func testOutsidePageThatNeverAnswersIsReplaced() async {
        let cases: [(OutsideStep, String)] = [
            (.absent, "auto local no-response > auto=nebula"),
            (.quiet, "auto remote no-progress > aurora=aurora"),
            (.drops, "auto local page-stopped > auto=nebula")
        ]
        for (step, trail) in cases {
            let (model, stage) = staged([step])
            await model.start()
            let played = await until { model.status == "web playing" }
            XCTAssertTrue(played, "\(step): " + model.status + " | " + model.trail)
            XCTAssertEqual(model.trail, trail)
            XCTAssertEqual(stage.made.count, 2)
            model.close()
        }
    }

    // Nothing starts again once the viewer has paused or closed, or FilmDeck has ruled.
    @MainActor
    func testOutsideSourceIsLeftAloneWhenPausedClosedOrRuledOut() async {
        let (paused, pausedStage) = staged([.wilts])
        await paused.start()
        let playing = await until { paused.status == "web playing" }
        XCTAssertTrue(playing, paused.status)
        paused.toggle()
        XCTAssertEqual(paused.status, "web paused")
        let failed = await until { paused.status == "web failed remote stalled" }
        XCTAssertTrue(failed, paused.status + " | " + paused.trail)
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(pausedStage.made.count, 1, "A paused source was loaded again.")
        XCTAssertEqual(paused.trail, "auto=nebula remote stalled")
        paused.close()

        let (closed, closedStage) = staged([.stuck, .stuck, .stuck])
        await closed.start()
        let moved = await until { closedStage.made.count == 2 }
        XCTAssertTrue(moved, closed.trail)
        closed.close()
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(closedStage.made.count, 2, "A closed player loaded again.")
        XCTAssertTrue(closedStage.made.allSatisfy { $0.ended })
        closed.retry()
        closed.otherServer()
        closed.choose(.nebula)
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(closedStage.made.count, 2, "A closed player started again.")

        let (ruled, ruledStage) = staged([.dub])
        await ruled.start()
        let refused = await until { ruled.status == "web failed remote wrong-language" }
        XCTAssertTrue(refused, ruled.status + " | " + ruled.trail)
        XCTAssertEqual(ruled.failureWords, "This source has the wrong language.")
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(ruledStage.made.count, 1, "A ruled out title was loaded again.")
        XCTAssertEqual(ruled.trail, "auto=nebula remote wrong-language")
        ruled.close()
    }

    // FilmDeck plays one file for the title. The player recovers on that
    // file with one fresh load, never asks for the other, and offers no pick.
    @MainActor
    func testTitleWithOneServerRecoversOnThatServer() async {
        let pinned = ServerRule(excluded: "aurora", preferred: "nebula")
        let (model, stage) = staged([.stuck], rule: pinned)
        await model.start()
        // Nothing is offered before FilmDeck's page has answered.
        XCTAssertEqual(model.sources, "unknown")
        XCTAssertTrue(model.choices.isEmpty)
        let played = await until { model.status == "web playing" }
        XCTAssertTrue(played, model.status + " | " + model.trail)
        XCTAssertEqual(model.trail, "auto remote no-progress > auto=nebula")
        XCTAssertEqual(model.server, .auto)
        XCTAssertEqual(model.source, "nebula")
        XCTAssertEqual(model.sources, "excluded aurora, preferred nebula")
        XCTAssertEqual(model.limits, pinned)
        XCTAssertTrue(model.choices.isEmpty, "A title with one file still offers a server pick.")
        XCTAssertEqual(stage.made.count, 2)
        XCTAssertEqual(stage.made.map { $0.server }, [.auto, .auto])
        XCTAssertEqual(stage.made.map { $0.file }, [.nebula, .nebula])
        XCTAssertFalse(stage.made.contains { $0.url.absoluteString.contains("aurora") }, "The ruled out file was asked for.")
        // The fresh load is a new page with its own token, and the first is shut.
        XCTAssertEqual(Set(stage.made.map { $0.url.absoluteString }).count, 2)
        XCTAssertEqual(stage.made.map { $0.ended }, [true, false])
        let facts = model.reportSubject.context ?? ""
        XCTAssertTrue(facts.contains("server=auto, file=nebula, only=nebula, loads=2"), facts)

        // Neither way of asking for the other file does anything.
        model.choose(.aurora)
        model.choose(.nebula)
        model.otherServer()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(stage.made.count, 2, "A title with one file was loaded on another.")
        XCTAssertEqual(model.status, "web playing")
        XCTAssertEqual(model.source, "nebula")
        model.close()

        // A title with both files open keeps every pick, and a pick is honoured.
        let (open, openStage) = staged([])
        await open.start()
        let started = await until { open.status == "web playing" }
        XCTAssertTrue(started, open.status + " | " + open.trail)
        XCTAssertEqual(open.sources, "open")
        XCTAssertEqual(open.choices, [.auto, .nebula, .aurora])
        XCTAssertFalse((open.reportSubject.context ?? "").contains("only="))
        open.choose(.aurora)
        let moved = await until { open.status == "web playing" && open.source == "aurora" }
        XCTAssertTrue(moved, open.status + " | " + open.trail)
        XCTAssertEqual(open.trail, "auto=nebula > picked aurora=aurora")
        XCTAssertEqual(open.server, .aurora)
        XCTAssertEqual(openStage.made.map { $0.file }, [.nebula, .aurora])
        open.close()
    }

    // Every load of the one file fails: two loads, then the failure with no
    // Other server, and Try again asks for the same one file.
    @MainActor
    func testTitleWithOneServerEndsWithoutAnOtherServer() async {
        let (model, stage) = staged([.stuck, .stuck], rule: ServerRule(excluded: "aurora", preferred: "nebula"))
        await model.start()
        let gaveUp = await until { model.status == "web failed remote no-progress" }
        XCTAssertTrue(gaveUp, model.status + " | " + model.trail)
        XCTAssertEqual(model.trail, "auto remote no-progress > auto remote no-progress")
        XCTAssertEqual(model.failureWords, "This source stopped responding.")
        XCTAssertFalse(model.canSwitch, "Other server is offered though the title has one file.")
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(stage.made.count, 2, "The player loaded again after giving up.")
        model.otherServer()
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(stage.made.count, 2, "Other server loaded a title that has one file.")
        XCTAssertEqual(model.status, "web failed remote no-progress")

        model.retry()
        let played = await until { model.status == "web playing" }
        XCTAssertTrue(played, model.status + " | " + model.trail)
        XCTAssertEqual(model.trail, "auto remote no-progress > auto remote no-progress > auto=nebula")
        XCTAssertEqual(model.source, "nebula")
        XCTAssertEqual(stage.made.count, 3)
        XCTAssertEqual(stage.made.map { $0.file }, [.nebula, .nebula, .nebula])
        XCTAssertFalse(stage.made.contains { $0.url.absoluteString.contains("aurora") }, "The ruled out file was asked for.")
        model.close()
    }

    // The ruling is not known until a page answers. A load that had already
    // asked for the other file is answered with the allowed one, and the
    // player then says what is really playing.
    @MainActor
    func testRequestForARuledOutServerEndsOnTheAllowedFile() async {
        let (model, stage) = staged([.absent, .absent], rule: ServerRule(excluded: "aurora", preferred: "nebula"))
        await model.start()
        let played = await until(20) { model.status == "web playing" }
        XCTAssertTrue(played, model.status + " | " + model.trail)
        // The trail keeps what was asked for and what came back.
        XCTAssertEqual(model.trail, "auto local no-response > auto local no-response > aurora=nebula")
        XCTAssertEqual(stage.made.map { $0.server }, [.auto, .auto, .aurora])
        XCTAssertEqual(stage.made[2].file, .nebula)
        XCTAssertEqual(model.server, .nebula, "The player still says it is on the ruled out server.")
        XCTAssertEqual(model.source, "nebula")
        XCTAssertEqual(model.sources, "excluded aurora, preferred nebula")
        XCTAssertTrue(model.choices.isEmpty)
        let facts = model.reportSubject.context ?? ""
        XCTAssertTrue(facts.contains("server=nebula, file=nebula, only=nebula, loads=3"), facts)
        XCTAssertFalse(facts.contains("aurora"), facts)
        let before = model.elapsed
        let moving = await until { model.elapsed > before }
        XCTAssertTrue(moving, "The clock is not moving on the allowed file.")
        model.close()
    }

    // A page that moves by itself to the ruled out file is cut off and
    // loaded fresh on the allowed one. If it does so again the player stops.
    @MainActor
    func testPageThatMovesToARuledOutFileIsReplaced() async {
        let pinned = ServerRule(excluded: "aurora", preferred: "nebula")
        let (model, stage) = staged([.strays], rule: pinned)
        await model.start()
        var shown = false
        let played = await until {
            if model.status == "web playing", model.source == "aurora" { shown = true }
            return model.status == "web playing" && model.source == "nebula"
        }
        XCTAssertTrue(played, model.status + " | " + model.trail)
        XCTAssertFalse(shown, "The ruled out file was shown as playing.")
        XCTAssertEqual(model.trail, "auto=aurora remote excluded-server > auto=nebula")
        XCTAssertEqual(stage.made.map { $0.file }, [.aurora, .nebula])
        XCTAssertTrue(stage.made[0].commands.contains("hush"), "The ruled out file was not silenced.")
        XCTAssertEqual(stage.made.map { $0.ended }, [true, false])
        XCTAssertFalse(stage.made.contains { $0.url.absoluteString.contains("aurora") })
        model.close()

        let (lost, lostStage) = staged([.strays, .strays], rule: pinned)
        await lost.start()
        let gaveUp = await until { lost.status == "web failed remote excluded-server" }
        XCTAssertTrue(gaveUp, lost.status + " | " + lost.trail)
        XCTAssertEqual(lost.trail, "auto=aurora remote excluded-server > auto=aurora remote excluded-server")
        XCTAssertEqual(lost.failureWords, "This source did not match the title.")
        XCTAssertFalse(lost.canSwitch)
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(lostStage.made.count, 2, "The player loaded again after giving up.")
        lost.close()
    }
    #endif

    func testCaptionsParseWebVTT() {
        let cues = Captions.parse("WEBVTT\r\n\r\n1\r\n00:00:01.000 --> 00:00:03.500 align:center\r\n<i>Hello</i> there\r\n\r\n"
            + "01:00:00,250 --> 01:00:02,000\nSecond line\nwrapped\n\nNOTE skipped\n\n00:05.000 --> 00:04.000\nBackwards\n")
        XCTAssertEqual(cues, [Cue(start: 1, end: 3.5, text: "Hello there"),
                              Cue(start: 3600.25, end: 3602, text: "Second line\nwrapped")])
        XCTAssertEqual(Captions.text(at: 2, in: cues), "Hello there")
        XCTAssertNil(Captions.text(at: 3.5, in: cues))
        XCTAssertNil(Captions.seconds("abc"))
    }

    func testNavigationRejectsPopupsAndForeignDocuments() throws {
        let initial = try XCTUnwrap(Playback.shell(Selection(series, season: 2, episode: 3), token: "tok"))
        XCTAssertTrue(FramePolicy.allows(initial, top: true, initial: initial, firstLoad: true))
        XCTAssertFalse(FramePolicy.allows(initial, top: true, initial: initial, firstLoad: false))
        XCTAssertFalse(FramePolicy.allows(Site.home, top: true, initial: initial, firstLoad: true))
        let provider = try XCTUnwrap(URL(string: "https://cinesrc.st/embed/tv/1/1/1"))
        XCTAssertFalse(FramePolicy.allows(provider, top: true, initial: initial, firstLoad: false))
        XCTAssertTrue(FramePolicy.allows(provider, top: false, initial: initial, firstLoad: false))
        for url in ["javascript:alert(1)", "https://example.org/", "https://cinesrc.st/ads",
                    "https://movies.navideck.xyz.evil.invalid/player", "http://movies.navideck.xyz/player",
                    "https://someone@movies.navideck.xyz/player", "https://movies.navideck.xyz:8443/player",
                    "https://movies.navideck.xyz/api/v1/auth/me"] {
            XCTAssertFalse(FramePolicy.allows(try XCTUnwrap(URL(string: url)), top: false, initial: initial, firstLoad: false))
        }
    }

    func testHLSUsesOnlySameChannelAndProxy() throws {
        let channel = Channel(id: "sports-1", name: "Sports", category: "sports", country: nil,
                              quality: nil, logoUrl: nil, now: nil)
        XCTAssertEqual(channel.route, "/live/sports-1?format=json")
        let url = try XCTUnwrap(URL(string: Site.base + "/hls/example?src=live"))
        XCTAssertEqual(LiveStream(id: channel.id, url: url, live: true, streamFormat: "hls").verified(for: channel), url)
        XCTAssertNil(LiveStream(id: "other", url: url, live: true, streamFormat: "hls").verified(for: channel))
        XCTAssertNil(LiveStream(id: channel.id, url: Site.home, live: true, streamFormat: "hls").verified(for: channel))
    }

    // MARK: Guest library

    @MainActor
    func testGuestSaveLoadResumeAndRemoval() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        let offline = StubTransport { _ in nil }
        let library = Library(defaults: store, api: API(transport: offline, jar: MemoryJar()))
        let data = Data(#"""
        {"watchLater":[],"history":[],"continueWatching":[
            {"imdb":"tt0903747","title":"Breaking Bad","year":2008,"kind":"tv","season":2,"episode":3,"progress":0.25},
            {"imdb":"tt0903747","title":"Breaking Bad","year":"2008","kind":"tv","season":0,"episode":0,"progress":0},
            {"imdb":"not-a-title","title":"Broken"}
        ]}
        """#.utf8)
        let decoded = try JSONDecoder().decode(LibraryData.self, from: data)
        XCTAssertEqual(decoded.rejected, 1)
        library.storeGuest(decoded)
        let choice = library.resume(series)
        XCTAssertEqual(choice.label, "S2 E3")
        XCTAssertEqual(library.progress(choice), 0.25)
        XCTAssertEqual(library.progress(Selection(series, season: 0, episode: 0)), 0)
        await library.toggle(choice)
        let restored = Library(defaults: store, api: API(transport: offline, jar: MemoryJar()))
        XCTAssertTrue(restored.saved(series))
        XCTAssertEqual(restored.data.watchLater.first?.id, choice.id)
        await restored.toggle(choice)
        XCTAssertFalse(restored.saved(series))
        XCTAssertEqual(restored.data.continueWatching.count, 2)
        XCTAssertTrue(offline.log.isEmpty)
    }

    func testRemovalSendsExplicitNull() throws {
        let patch = LibraryChange(collection: .watchLater, key: series.id, entry: nil, index: 4)
        let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any]
        XCTAssertEqual(payload?["key"] as? String, series.id)
        XCTAssertEqual(payload?["collection"] as? String, "watchLater")
        XCTAssertTrue(payload?["entry"] is NSNull)
        XCTAssertNil(payload?["index"])
    }

    @MainActor
    func testProgressResumeAndFinish() async {
        let library = Library(defaults: nil, api: API(transport: StubTransport { _ in nil }, jar: MemoryJar()))
        let item = Selection(inception)
        await library.record(item, elapsed: 3, duration: 6000)
        XCTAssertTrue(library.data.continueWatching.isEmpty)
        await library.record(item, elapsed: 1200, duration: 6000)
        XCTAssertEqual(library.progress(item), 0.2)
        XCTAssertEqual(library.position(item), 1200)
        XCTAssertEqual(library.data.history.count, 1)
        let episode = Selection(series, season: 2, episode: 3)
        await library.record(episode, elapsed: 600, duration: 2820)
        XCTAssertEqual(library.resume(series).label, "S2 E3")
        XCTAssertNil(library.position(Selection(series, season: 2, episode: 4)))
        await library.record(item, elapsed: 5990, duration: 6000)
        XCTAssertNil(library.position(item))
        XCTAssertFalse(library.data.continueWatching.contains { $0.imdb == inception.id })
        XCTAssertEqual(library.data.history.count, 2)
        await library.record(episode, elapsed: 10, duration: 2820, ended: true)
        XCTAssertTrue(library.data.continueWatching.isEmpty)
        XCTAssertEqual(library.data.history.first { $0.imdb == series.id }?.progress, 1)
    }

    @MainActor
    func testRemoveClearAndUndo() async {
        let library = Library(defaults: nil, api: API(transport: StubTransport { _ in nil }, jar: MemoryJar()))
        var data = LibraryData()
        data.history = [Record(Selection(inception)), Record(Selection(dune)), Record(Selection(batman))]
        library.storeGuest(data)
        await library.remove(data.history[1], from: .history)
        XCTAssertEqual(library.data.history.map(\.imdb), [inception.id, batman.id])
        XCTAssertEqual(library.undo?.label, "Removed Dune")
        await library.undoRemoval()
        XCTAssertNil(library.undo)
        XCTAssertEqual(library.data.history.map(\.imdb), [inception.id, dune.id, batman.id])
        await library.clear(.history)
        XCTAssertTrue(library.data.history.isEmpty)
        XCTAssertEqual(library.undo?.label, "Removed 3 titles")
        await library.undoRemoval()
        XCTAssertEqual(library.data.history.map(\.imdb), [inception.id, dune.id, batman.id])
        await library.clear(.watchLater)
        XCTAssertNil(library.undo)
    }

    // MARK: Account

    @MainActor
    func testSignInKeepsSessionOutOfStorage() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        let service = FakeService()
        service.library.watchLater = [Record(Selection(batman))]
        let (library, jar, stub) = account(service, defaults: store)
        try await library.signIn(username: "  mara ", password: " hunter2 ")
        XCTAssertEqual(library.account?.username, "mara")
        XCTAssertEqual(jar.cookie?.value, "secret-session")
        XCTAssertTrue(library.saved(batman))
        XCTAssertFalse(library.guestOffer)

        let login = try XCTUnwrap(stub.sent("POST", "/api/v1/auth/login").first)
        XCTAssertEqual(login.json["username"] as? String, "mara")
        XCTAssertEqual(login.json["password"] as? String, " hunter2 ")
        XCTAssertEqual(login.header("X-FilmDeck-Client"), "web-v1")
        XCTAssertEqual(login.header("Origin"), "https://movies.navideck.xyz")
        XCTAssertEqual(login.header("Content-Type"), "application/json")
        XCTAssertNil(login.header("Cookie"))
        let read = try XCTUnwrap(stub.sent("GET", "/api/v1/library").first)
        XCTAssertEqual(read.header("Cookie"), "__Host-filmdeck-session=secret-session")
        XCTAssertEqual(read.header("X-FilmDeck-Account"), "u1")
        XCTAssertNil(read.header("Origin"))

        await library.toggle(Selection(dune))
        XCTAssertTrue(library.saved(dune))
        let kept = String(describing: store.persistentDomain(forName: suite) ?? [:])
        XCTAssertFalse(kept.contains("hunter2"))
        XCTAssertFalse(kept.contains("secret-session"))
        XCTAssertFalse(kept.contains("Dune"))
    }

    @MainActor
    func testDeniedSignInSaysWhy() async {
        let service = FakeService()
        let (library, jar, _) = account(service)
        func attempt(register: Bool = false) async -> Error? {
            do {
                if register {
                    try await library.register(username: "mara", password: "pass1234", email: "")
                } else {
                    try await library.signIn(username: "mara", password: "pass1234")
                }
                return nil
            } catch { return error }
        }
        service.loginStatus = 401
        var failure = await attempt()
        XCTAssertEqual((failure as? APIError)?.code, "invalid_login")
        XCTAssertEqual(failure.map(AccountWords.text), "That username or password is not right.")
        service.loginStatus = 409
        failure = await attempt(register: true)
        XCTAssertEqual(failure.map(AccountWords.text), "That username is taken.")
        service.loginStatus = 429
        failure = await attempt()
        XCTAssertEqual((failure as? APIError)?.retryAfter, 30)
        XCTAssertEqual(failure.map(AccountWords.text), "Too many tries. Wait 30 seconds and try again.")
        service.loginStatus = 503
        failure = await attempt()
        XCTAssertEqual(failure.map(AccountWords.text), AccountWords.unavailable)
        XCTAssertEqual(AccountWords.text(URLError(.notConnectedToInternet)), "Check your connection and try again.")
        XCTAssertNil(library.account)
        XCTAssertNil(jar.cookie)
    }

    func testAccountFormRules() {
        XCTAssertNil(AccountWords.usernameProblem("mara_k.2-x"))
        XCTAssertNotNil(AccountWords.usernameProblem("mara k"))
        XCTAssertNotNil(AccountWords.usernameProblem(""))
        XCTAssertNotNil(AccountWords.usernameProblem(String(repeating: "a", count: 33)))
        XCTAssertNil(AccountWords.passwordProblem("abcd"))
        XCTAssertNotNil(AccountWords.passwordProblem("abc"))
        XCTAssertNotNil(AccountWords.passwordProblem(String(repeating: "a", count: 129)))
        XCTAssertNil(AccountWords.emailProblem("  "))
        XCTAssertNil(AccountWords.emailProblem("mara@example.com"))
        XCTAssertNotNil(AccountWords.emailProblem("mara@example"))
    }

    func testProfileMarkIsTheFirstLetterOrNumber() {
        XCTAssertEqual(AccountWords.initial("mara"), "M")
        XCTAssertEqual(AccountWords.initial("_zed.9"), "Z")
        XCTAssertEqual(AccountWords.initial("7up"), "7")
        XCTAssertEqual(AccountWords.initial("--"), "-")
        XCTAssertEqual(AccountWords.initial(""), "")
    }

    @MainActor
    func testSignOutAlwaysClearsThisPhoneAndKeepsGuestData() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        let service = FakeService()
        service.library.watchLater = [Record(Selection(batman))]
        let (library, jar, _) = account(service, defaults: store)
        var guest = LibraryData()
        guest.watchLater = [Record(Selection(dune))]
        library.storeGuest(guest)
        try await library.signIn(username: "mara", password: "pass1234")
        XCTAssertTrue(library.guestOffer)
        XCTAssertEqual(library.data.watchLater.map(\.imdb), [batman.id])
        service.logoutFails = true
        await library.signOut()
        XCTAssertNil(library.account)
        XCTAssertNil(jar.cookie)
        XCTAssertFalse(library.guestOffer)
        XCTAssertEqual(library.data.watchLater.map(\.imdb), [dune.id])
        XCTAssertEqual(library.notice?.error, false)
    }

    @MainActor
    func testEndedSessionReturnsToGuestWithoutLosingAnything() async throws {
        let service = FakeService()
        let (library, jar, _) = account(service)
        try await library.signIn(username: "mara", password: "pass1234")
        service.patchStatus = 401
        await library.toggle(Selection(dune))
        XCTAssertNil(library.account)
        XCTAssertNil(jar.cookie)
        XCTAssertEqual(library.notice, Notice(text: "Your session ended. Sign in to sync again.", error: true))
        XCTAssertFalse(library.saved(dune))
        XCTAssertTrue(service.library.watchLater.isEmpty)
    }

    @MainActor
    func testConflictReadsAgainAndFailureRollsBack() async throws {
        let service = FakeService()
        let (library, _, stub) = account(service)
        try await library.signIn(username: "mara", password: "pass1234")
        service.conflicts = 1
        await library.toggle(Selection(dune))
        XCTAssertTrue(library.saved(dune))
        XCTAssertEqual(service.library.watchLater.map(\.imdb), [dune.id])
        let patches = stub.sent("PATCH", "/api/v1/library")
        XCTAssertEqual(patches.map { $0.header("If-Match") }, ["\"3\"", "\"4\""])

        service.patchStatus = 503
        await library.toggle(Selection(batman))
        XCTAssertFalse(library.saved(batman))
        XCTAssertTrue(library.saved(dune))
        XCTAssertEqual(library.notice?.error, true)
        XCTAssertNotNil(library.account)
    }

    @MainActor
    func testGuestHistoryJoinsOnlyWhenAskedAndNeverReplaces() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        let service = FakeService()
        service.library.watchLater = [Record(Selection(inception))]
        let (library, _, stub) = account(service, defaults: store)
        var guest = LibraryData()
        guest.watchLater = [Record(Selection(dune)), Record(Selection(inception))]
        library.storeGuest(guest)
        try await library.signIn(username: "mara", password: "pass1234")
        XCTAssertTrue(library.guestOffer)
        XCTAssertTrue(stub.sent("PATCH", "/api/v1/library").isEmpty)
        XCTAssertEqual(library.data.watchLater.map(\.imdb), [inception.id])

        await library.addGuestToAccount()
        XCTAssertFalse(library.guestOffer)
        let changes = try XCTUnwrap(stub.sent("PATCH", "/api/v1/library").last?.json["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.compactMap { $0["key"] as? String }, [dune.id])
        XCTAssertEqual(Set(library.data.watchLater.map(\.imdb)), [dune.id, inception.id])
        XCTAssertEqual(library.guestData.watchLater.count, 2)

        // The answer is remembered for this account and this guest library.
        await library.signOut()
        try await library.signIn(username: "mara", password: "pass1234")
        XCTAssertFalse(library.guestOffer)
    }

    @MainActor
    func testKeepSeparateLeavesBothLibrariesAlone() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        let service = FakeService()
        let (library, _, stub) = account(service, defaults: store)
        var guest = LibraryData()
        guest.history = [Record(Selection(dune))]
        library.storeGuest(guest)
        try await library.signIn(username: "mara", password: "pass1234")
        XCTAssertTrue(library.guestOffer)
        library.keepGuestSeparate()
        XCTAssertFalse(library.guestOffer)
        XCTAssertTrue(stub.sent("PATCH", "/api/v1/library").isEmpty)
        XCTAssertTrue(library.data.history.isEmpty)
        XCTAssertEqual(library.guestData.history.count, 1)
    }

    @MainActor
    func testEmailPasswordAndDeletion() async throws {
        let service = FakeService()
        let (library, jar, stub) = account(service)
        try await library.signIn(username: "mara", password: "pass1234")
        try await library.updateEmail(" mara@example.com ")
        XCTAssertEqual(library.account?.email, "mara@example.com")
        XCTAssertEqual(stub.sent("PATCH", "/api/v1/auth/email").first?.json["email"] as? String, "mara@example.com")
        try await library.changePassword("new-pass")
        XCTAssertEqual(stub.sent("POST", "/api/v1/auth/password").first?.json["password"] as? String, "new-pass")
        XCTAssertNotNil(jar.cookie)
        do {
            try await library.deleteAccount(password: "guess")
            XCTFail("A wrong password must not delete the account.")
        } catch {
            XCTAssertEqual(AccountWords.text(error), "That password is not right.")
        }
        XCTAssertNotNil(library.account)
        try await library.deleteAccount(password: "right-password")
        XCTAssertNil(library.account)
        XCTAssertNil(jar.cookie)
    }

    @MainActor
    func testReadOnlyRunsRefuseEveryChange() async {
        let service = FakeService()
        let (library, _, stub) = account(service)
        library.api.readOnly = true
        do {
            try await library.signIn(username: "mara", password: "pass1234")
            XCTFail("A read-only run must not sign in.")
        } catch {
            XCTAssertEqual((error as? APIError)?.code, "read_only")
        }
        let outcome = await library.requestImport(Selection(inception))
        XCTAssertEqual(outcome, .failed("Changes are turned off in this run."))
        XCTAssertTrue(stub.log.allSatisfy { $0.method == "GET" })
    }

    // MARK: Drive

    func testDriveItemStates() throws {
        let data = Data(#"""
        [{"imdb":"tt1160419","kind":"movie","mediaKey":"tt1160419","title":"Dune","year":2021,"updatedAt":10,"generation":7,"status":"queued"},
         {"imdb":"tt0903747","kind":"tv","season":2,"episode":3,"mediaKey":"tt0903747:2:3","title":"Breaking Bad","year":0,"status":"working","progress":{"phase":"download","loaded":42,"total":100}},
         {"imdb":"tt1877830","mediaKey":"tt1877830","title":"The Batman","updatedAt":12,"generation":9,"status":"failed","reason":"sources-exhausted"},
         {"imdb":"tt1375666","mediaKey":"tt1375666","title":"Inception","status":"ready","generation":"7"}]
        """#.utf8)
        let items = try JSONDecoder().decode([DriveItem].self, from: data)
        XCTAssertEqual(items.map(\.stateLabel), ["Queued", "Saving 42%", "No source found", "Ready to play"])
        XCTAssertEqual(items.map(\.canCancel), [true, false, false, false])
        XCTAssertEqual(items.map(\.canDismiss), [false, false, true, false])
        XCTAssertNil(items[1].year)
        XCTAssertNil(items[3].generation)
        XCTAssertEqual(items[1].selection(known: [:]).id, "tt0903747|tv|S2E3")
        XCTAssertEqual(items[1].selection(known: [:]).importKey, items[1].mediaKey)
        XCTAssertThrowsError(try JSONDecoder().decode(DriveItem.self, from: Data(
            #"{"imdb":"tt1160419","mediaKey":"tt9999999","title":"Mismatch","status":"queued"}"#.utf8)))
    }

    @MainActor
    func testCancelAndDismissNameTheExactRequest() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        store.set("0B2F6C1E-58A1-4B8E-9A55-2C0E5D0F7A11", forKey: "importDevice")
        let service = FakeService()
        service.imports = #"""
        [{"imdb":"tt1160419","kind":"movie","mediaKey":"tt1160419","title":"Dune","updatedAt":10,"generation":7,"status":"queued"},
         {"imdb":"tt0903747","kind":"tv","season":2,"episode":3,"mediaKey":"tt0903747:2:3","title":"Breaking Bad","updatedAt":11,"status":"queued"},
         {"imdb":"tt1877830","kind":"movie","mediaKey":"tt1877830","title":"The Batman","updatedAt":12,"generation":9,"status":"failed"}]
        """#
        let (library, _, stub) = account(service, defaults: store)
        await library.fetchImports()
        XCTAssertEqual(library.imports.count, 3)
        XCTAssertEqual(library.driveItem(for: Selection(series, season: 2, episode: 3))?.mediaKey, "tt0903747:2:3")

        // No generation means the service cannot tell which request to cancel.
        await library.cancelImport(library.imports[1])
        XCTAssertTrue(stub.sent("POST", "/api/v1/my-imports/cancel").isEmpty)

        let queued = library.imports[0]
        let failed = library.imports[2]
        service.imports = "[]"
        await library.cancelImport(queued)
        let cancel = try XCTUnwrap(stub.sent("POST", "/api/v1/my-imports/cancel").first)
        XCTAssertEqual(cancel.json["imdb"] as? String, "tt1160419")
        XCTAssertEqual(cancel.json["generation"] as? Int, 7)
        XCTAssertEqual(cancel.header("X-FilmDeck-Device"), "0b2f6c1e-58a1-4b8e-9a55-2c0e5d0f7a11")
        XCTAssertEqual(library.notice, Notice(text: "Request cancelled."))
        XCTAssertTrue(library.imports.isEmpty)

        await library.dismissImport(failed)
        let ack = try XCTUnwrap(stub.sent("POST", "/api/v1/my-imports/ack").first)
        XCTAssertEqual(ack.json["imdb"] as? String, "tt1877830")
        XCTAssertEqual(ack.json["failedAt"] as? Int, 12)
        XCTAssertEqual(ack.json["generation"] as? Int, 9)
    }

    @MainActor
    func testStaleCancelRefreshesInsteadOfGuessing() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        store.set(UUID().uuidString, forKey: "importDevice")
        let service = FakeService()
        service.imports = #"[{"imdb":"tt1160419","mediaKey":"tt1160419","title":"Dune","updatedAt":10,"generation":7,"status":"queued"}]"#
        let (library, _, stub) = account(service, defaults: store)
        await library.fetchImports()
        let stale = library.imports[0]
        service.cancelled = false
        service.imports = #"[{"imdb":"tt1160419","mediaKey":"tt1160419","title":"Dune","updatedAt":20,"generation":8,"status":"working"}]"#
        await library.cancelImport(stale)
        XCTAssertEqual(library.notice, Notice(text: "That request already changed.", error: true))
        XCTAssertEqual(library.imports.first?.generation, 8)
        XCTAssertEqual(stub.sent("GET", "/api/v1/my-imports").count, 2)
    }

    // MARK: Reports

    func testReportNamesTheExactTitleEpisodeOrApp() {
        let movie = Report(subject: ReportSubject(item: Selection(inception), provider: "drive",
                                                  context: "player=native, state=playing, position=42s"),
                           reason: "Will not play", notes: "  Black screen.  ")
        XCTAssertEqual(movie.fields["type"] as? String, "broken")
        XCTAssertEqual(movie.fields["title"] as? String, "Inception")
        XCTAssertEqual(movie.fields["imdb"] as? String, "tt1375666")
        XCTAssertEqual(movie.fields["kind"] as? String, "movie")
        XCTAssertEqual(movie.fields["year"] as? Int, 2010)
        XCTAssertEqual(movie.fields["reason"] as? String, "Will not play")
        XCTAssertEqual(movie.fields["notes"] as? String, "Black screen.")
        XCTAssertEqual(movie.fields["provider"] as? String, "drive")
        XCTAssertEqual(movie.fields["details"] as? String, "player=native, state=playing, position=42s")
        XCTAssertNil(movie.fields["season"])
        XCTAssertNil(movie.fields["episode"])
        let client = movie.fields["ua"] as? String ?? ""
        XCTAssertNotNil(client.range(of: #"^FilmDeck iOS \S+ \(\S+\)$"#, options: .regularExpression), client)

        let episode = Report(subject: ReportSubject(item: Selection(series, season: 2, episode: 3)),
                             reason: "Wrong movie or episode", notes: "")
        XCTAssertEqual(episode.fields["title"] as? String, "Breaking Bad")
        XCTAssertEqual(episode.fields["kind"] as? String, "tv")
        XCTAssertEqual(episode.fields["season"] as? Int, 2)
        XCTAssertEqual(episode.fields["episode"] as? Int, 3)
        XCTAssertNil(episode.fields["provider"])
        XCTAssertNil(episode.fields["details"])

        let app = Report(subject: .app, reason: "Something looks wrong", notes: "Search is empty.")
        XCTAssertEqual(app.fields["title"] as? String, "FilmDeck for iPhone")
        XCTAssertNil(app.fields["imdb"])
        XCTAssertNil(app.fields["kind"])
        XCTAssertNil(app.fields["season"])
        XCTAssertEqual(app.summary.map(\.name), ["About", "Problem", "App"])
    }

    func testReportSendsNoCookieAccountOrAddress() throws {
        let long = String(repeating: "n", count: 1_400)
        let subject = ReportSubject(item: Selection(inception), provider: "Cine/Src?x=1",
                                    context: "direct=https://media.example/secret/file.mp4?token=abc")
        let report = Report(subject: subject, reason: String(repeating: "r", count: 200), notes: long)
        let request = try Reports.request(report)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, Site.base + "/report")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), Site.base)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-FilmDeck-Client"))
        let body = try XCTUnwrap(request.httpBody)
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let allowed: Set<String> = ["type", "title", "reason", "notes", "ua", "imdb", "kind", "year", "season",
                                    "episode", "provider", "details"]
        XCTAssertTrue(Set(sent.keys).isSubset(of: allowed), "\(sent.keys.sorted())")
        XCTAssertEqual((sent["notes"] as? String)?.count, Report.noteLimit)
        XCTAssertEqual((sent["reason"] as? String)?.count, 80)
        XCTAssertEqual(sent["provider"] as? String, "cinesrcx1")
        let details = try XCTUnwrap(sent["details"] as? String)
        XCTAssertFalse(details.contains("/"))
        XCTAssertFalse(details.contains("?"))
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertFalse(text.contains("://"))
        XCTAssertFalse(text.contains("session"))
        // Player states are sent as short names. An address never passes.
        XCTAssertEqual(Report.code("source-down"), "source-down")
        XCTAssertEqual(Report.code("page-load--1009"), "page-load--1009")
        XCTAssertEqual(Report.code("Status-424"), "status-424")
        XCTAssertEqual(Report.code("https://media.example/secret/file.mp4?token=abc"), "other")
        XCTAssertEqual(Report.code("media.example/secret"), "other")
        XCTAssertEqual(Report.code("token=abc"), "other")
        XCTAssertEqual(Report.code(""), "other")
        XCTAssertEqual(Report.code(String(repeating: "a", count: 49)), "other")
    }

    func testReportReceiptAndEveryFailure() async {
        let report = Report(subject: ReportSubject(item: Selection(inception)), reason: "Will not play", notes: "")
        func outcome(_ answer: StubTransport.Answer?, readOnly: Bool = false) async -> (Result<String, ReportFailure>, StubTransport) {
            let stub = StubTransport { _ in answer }
            do {
                return (.success(try await Reports.send(report, transport: stub, readOnly: readOnly)), stub)
            } catch let failure as ReportFailure {
                return (.failure(failure), stub)
            } catch {
                return (.failure(.refused), stub)
            }
        }
        let (stored, stub) = await outcome(StubTransport.Answer(json: #"{"ok":true,"id":"2026-12-29T18:00:00.000Z-ab12cd34ef56"}"#))
        XCTAssertEqual(stored, .success("2026-12-29T18:00:00.000Z-ab12cd34ef56"))
        let call = stub.sent("POST", "/report").first
        XCTAssertEqual(stub.log.count, 1)
        XCTAssertEqual(call?.header("Origin"), Site.base)
        XCTAssertNil(call?.header("Cookie"))
        XCTAssertEqual(call?.json["type"] as? String, "broken")
        XCTAssertEqual(call?.json["imdb"] as? String, "tt1375666")

        let (repeated, _) = await outcome(StubTransport.Answer(json: #"{"ok":true,"id":"r-1","duplicate":true}"#))
        XCTAssertEqual(repeated, .success("r-1"))
        let (unstored, _) = await outcome(StubTransport.Answer(json: #"{"ok":false}"#))
        XCTAssertEqual(unstored, .failure(.unavailable))
        let (busy, _) = await outcome(StubTransport.Answer(status: 429, json: #"{"error":"rate-limit"}"#))
        XCTAssertEqual(busy, .failure(.busy))
        let (down, _) = await outcome(StubTransport.Answer(status: 503, json: #"{"error":"report-storage-unavailable"}"#))
        XCTAssertEqual(down, .failure(.unavailable))
        let (refused, _) = await outcome(StubTransport.Answer(status: 403, json: #"{"error":"origin-not-allowed"}"#))
        XCTAssertEqual(refused, .failure(.refused))
        let (offline, _) = await outcome(nil)
        XCTAssertEqual(offline, .failure(.offline))
        let (held, quiet) = await outcome(StubTransport.Answer(json: #"{"ok":true,"id":"r-2"}"#), readOnly: true)
        XCTAssertEqual(held, .failure(.readOnly))
        XCTAssertTrue(quiet.log.isEmpty, "A read-only run must not send a report.")
    }

    // MARK: Appearance

    func testExactlyThreeThemesWithMidnightFirst() {
        XCTAssertEqual(Theme.all.map(\.id), ["midnight", "dark", "light"])
        XCTAssertEqual(Theme.all.map(\.name), ["Midnight", "Dark", "Light"])
        XCTAssertEqual(Theme.all.map(\.scheme), [.dark, .dark, .light])
        XCTAssertEqual(Theme.named(nil), .midnight)
        XCTAssertEqual(Theme.named("violet"), .midnight)
        XCTAssertEqual(Theme.named("light"), .light)
    }

    // MARK: Session cookie

    // Requests read the session from memory. They never wait on WebKit.
    @MainActor
    func testSessionCookieNeverWaitsOnWebKit() async throws {
        let jar = WebCookieJar(store: .nonPersistent())
        let started = ContinuousClock.now
        let before = await jar.header()
        XCTAssertNil(before)
        let url = try XCTUnwrap(URL(string: Site.base + "/api/v1/auth/login"))
        let answer = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                    headerFields: ["Set-Cookie": FakeService.cookie]))
        await jar.accept(answer)
        let held = await jar.header()
        XCTAssertEqual(held, "__Host-filmdeck-session=secret-session")
        await jar.clear()
        let after = await jar.header()
        XCTAssertNil(after)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2), "The session waited on WebKit.")
    }

    // MARK: Drive media

    func testMediaRangeReadsOnlyExactAnswers() {
        XCTAssertEqual(MediaRange.parse("bytes 0-1/1991346871"), MediaSpan(first: 0, last: 1, total: 1_991_346_871))
        XCTAssertEqual(MediaRange.parse("bytes 2097152-4194303/1991346871")?.count, 2_097_152)
        for bad in ["", "bytes 0-1/*", "bytes */100", "bytes 5-2/100", "bytes 0-100/100", "items 0-1/100",
                    "bytes 0-1/100 ", "bytes=0-1/100", "bytes -1-2/100"] {
            XCTAssertNil(MediaRange.parse(bad), bad)
        }
        XCTAssertNil(MediaRange.parse(nil))
        XCTAssertEqual(MediaRange.kind("Video/MP4; codecs=avc1"), "video/mp4")
    }

    func testMediaRangeAsksInSmallSteps() {
        let size: Int64 = 1_991_346_871
        XCTAssertEqual(MediaRange.next(from: 0, to: 2), 0...1)
        XCTAssertEqual(MediaRange.next(from: 0, to: size), 0...(MediaRange.step - 1))
        XCTAssertEqual(MediaRange.next(from: size - 10, to: size), (size - 10)...(size - 1))
        XCTAssertNil(MediaRange.next(from: size, to: size))
        XCTAssertNil(MediaRange.next(from: -1, to: size))
        XCTAssertLessThanOrEqual(MediaRange.step, 8 * 1_048_576, "A step must fit inside what the service answers.")
        // A request for everything stops at the end of the file, and a sized one at its own end.
        XCTAssertEqual(MediaRange.end(offset: 100, length: 0, toEnd: true, total: size), size)
        XCTAssertEqual(MediaRange.end(offset: 100, length: 50, toEnd: false, total: size), 150)
        XCTAssertEqual(MediaRange.end(offset: size - 5, length: 50, toEnd: false, total: size), size)
        // Walking a whole request covers every byte once, in order.
        var offset: Int64 = 0
        var steps = 0
        let end: Int64 = 5 * 1_048_576 + 7
        while let range = MediaRange.next(from: offset, to: end) {
            XCTAssertEqual(range.lowerBound, offset)
            offset = range.upperBound + 1
            steps += 1
        }
        XCTAssertEqual(offset, end)
        XCTAssertEqual(steps, 3)
    }

    func testDriveAddressKeepsItsExactForm() throws {
        let text = Site.base + "/api/v1/shared-media/tt1375666?v=12345678901234567890"
        let url = try XCTUnwrap(URL(string: text))
        XCTAssertTrue(MediaRange.handles(url))
        XCTAssertFalse(MediaRange.needsSession(url))
        let stand = try XCTUnwrap(MediaRange.stand(for: url))
        XCTAssertEqual(stand.scheme, "filmdeck-media")
        XCTAssertEqual(MediaRange.source(for: stand)?.absoluteString, text)
        let episode = try XCTUnwrap(URL(string: Site.base + "/api/v1/shared-media/tt0903747:2:3?v=7"))
        XCTAssertEqual(MediaRange.stand(for: episode).flatMap(MediaRange.source)?.absoluteString, episode.absoluteString)
        let own = try XCTUnwrap(URL(string: Site.base + "/api/v1/private-media/tt1375666?v=7"))
        XCTAssertTrue(MediaRange.needsSession(own))
        // Nothing else is fetched this way.
        for other in [Site.base + "/hls/abc", "https://example.com/api/v1/shared-media/tt1375666?v=1",
                      "http://movies.navideck.xyz/api/v1/shared-media/tt1375666?v=1"] {
            let address = try XCTUnwrap(URL(string: other))
            XCTAssertFalse(MediaRange.handles(address), other)
            XCTAssertNil(DriveLoader(transport: StubTransport { _ in nil }, cookie: nil).asset(for: address), other)
        }
        let outside = try XCTUnwrap(URL(string: "filmdeck-media://example.com/api/v1/shared-media/tt1375666?v=1"))
        XCTAssertNil(MediaRange.source(for: outside))
    }

    func testDriveLoaderWaitsOnlyWhilePlentyIsLoaded() async throws {
        let asked = Tally()
        let quiet = StubTransport { _ in nil }
        let loader = DriveLoader(transport: quiet, cookie: nil, ahead: {
            asked.add() <= 2 ? MediaRange.enough + 60 : MediaRange.enough
        })
        let start = ContinuousClock.now
        try await loader.rest()
        XCTAssertEqual(asked.count, 3, "It waits twice, then goes on once the loaded film is no longer plenty.")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10))
        // With nothing to measure against it never waits.
        try await DriveLoader(transport: quiet, cookie: nil).rest()
        XCTAssertTrue(quiet.log.isEmpty)
    }

    func testDriveLoaderChecksEveryRange() async throws {
        let url = try XCTUnwrap(URL(string: Site.base + "/api/v1/shared-media/tt1375666?v=12345678901234567890"))
        let video = ["Content-Type": "video/mp4"]
        let good = StubTransport { call in
            call.header("Range") == "bytes=0-1"
                ? StubTransport.Answer(status: 206, json: "ab", headers: video.merging(["Content-Range": "bytes 0-1/10"]) { $1 })
                : StubTransport.Answer(status: 206, json: "cdef", headers: video.merging(["Content-Range": "bytes 2-5/10"]) { $1 })
        }
        let loader = DriveLoader(transport: good, cookie: "__Host-filmdeck-session=secret-session")
        let head = try await loader.fetch(url, 0...1)
        XCTAssertEqual(head.span, MediaSpan(first: 0, last: 1, total: 10))
        XCTAssertEqual(head.data, Data("ab".utf8))
        let next = try await loader.fetch(url, 2...5)
        XCTAssertEqual(next.data, Data("cdef".utf8))
        let call = try XCTUnwrap(good.log.last)
        XCTAssertEqual(call.method, "GET")
        XCTAssertEqual(call.path, "/api/v1/shared-media/tt1375666")
        XCTAssertEqual(call.header("Range"), "bytes=2-5")
        XCTAssertNil(call.header("Cookie"), "The shared copy is fetched without the account session.")
        XCTAssertNil(call.header("Origin"))
        XCTAssertNil(loader.failure)

        func fault(_ answer: StubTransport.Answer?, range: ClosedRange<Int64> = 0...1) async -> String? {
            let loader = DriveLoader(transport: StubTransport { _ in answer }, cookie: nil)
            do {
                _ = try await loader.fetch(url, range)
                return nil
            } catch {
                return (error as? MediaFault)?.code ?? "unexpected"
            }
        }
        let range = ["Content-Range": "bytes 0-1/10"]
        let refused = await fault(StubTransport.Answer(status: 416, json: ""))
        XCTAssertEqual(refused, "status-416")
        let whole = await fault(StubTransport.Answer(status: 200, json: "ab", headers: video))
        XCTAssertEqual(whole, "status-200")
        let page = await fault(StubTransport.Answer(status: 206, json: "ab",
                                                   headers: range.merging(["Content-Type": "text/html"]) { $1 }))
        XCTAssertEqual(page, "type")
        let short = await fault(StubTransport.Answer(status: 206, json: "a", headers: video.merging(range) { $1 }))
        XCTAssertEqual(short, "range")
        let shifted = await fault(StubTransport.Answer(status: 206, json: "ab",
                                                      headers: video.merging(["Content-Range": "bytes 4-5/10"]) { $1 }))
        XCTAssertEqual(shifted, "range")
        let unmarked = await fault(StubTransport.Answer(status: 206, json: "ab", headers: video))
        XCTAssertEqual(unmarked, "range")
        let offline = await fault(nil)
        XCTAssertEqual(offline, "network\(URLError.Code.notConnectedToInternet.rawValue)")

        // A file that changes length part way through is not played.
        let moving = StubTransport { call in
            call.header("Range") == "bytes=0-1"
                ? StubTransport.Answer(status: 206, json: "ab", headers: video.merging(["Content-Range": "bytes 0-1/10"]) { $1 })
                : StubTransport.Answer(status: 206, json: "cd", headers: video.merging(["Content-Range": "bytes 2-3/99"]) { $1 })
        }
        let unsure = DriveLoader(transport: moving, cookie: nil)
        _ = try await unsure.fetch(url, 0...1)
        do {
            _ = try await unsure.fetch(url, 2...3)
            XCTFail("A changed file was accepted.")
        } catch {
            XCTAssertEqual((error as? MediaFault)?.code, "changed")
        }

        // The private copy carries the session. The shared copy never does.
        let own = try XCTUnwrap(URL(string: Site.base + "/api/v1/private-media/tt1375666?v=7"))
        let signed = StubTransport { _ in
            StubTransport.Answer(status: 206, json: "ab", headers: video.merging(range) { $1 })
        }
        _ = try await DriveLoader(transport: signed, cookie: "__Host-filmdeck-session=secret-session").fetch(own, 0...1)
        XCTAssertEqual(signed.log.last?.header("Cookie"), "__Host-filmdeck-session=secret-session")
    }

    func testNativeFailureCodeNamesTheSourceAndNumberOnly() {
        XCTAssertEqual(Playback.failureCode(nil), "native-playback-failed")
        let inner = NSError(domain: NSOSStatusErrorDomain, code: -12645)
        let outer = NSError(domain: AVFoundationErrorDomain, code: -11800,
                            userInfo: [NSUnderlyingErrorKey: inner,
                                       NSLocalizedDescriptionKey: "https://example.com/secret?token=abc"])
        let code = Playback.failureCode(outer)
        XCTAssertEqual(code, "native-playback-failed:avf-11800:os-12645")
        XCTAssertEqual(Report.code(code), code)
        let odd = NSError(domain: "https://example.com/secret", code: 7)
        XCTAssertEqual(Playback.failureCode(odd), "native-playback-failed:x7")
        XCTAssertLessThanOrEqual(Playback.failureCode(NSError(domain: NSURLErrorDomain, code: Int.min,
                                                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: Int.min)])).count, 48)
    }

    // MARK: Picture

    func testOutsidePictureIsAlwaysWiderThanTall() {
        let upright = Playback.picture(in: CGSize(width: 402, height: 874))
        XCTAssertEqual(upright, CGSize(width: 402, height: 226))
        XCTAssertGreaterThan(upright.width, upright.height)
        XCTAssertEqual(Playback.picture(in: CGSize(width: 874, height: 402)), CGSize(width: 874, height: 402))
        XCTAssertEqual(Playback.picture(in: .zero), .zero)
    }

    // MARK: Lists from the service

    private func tt(_ id: Int) -> String { "tt" + String(format: "%07d", id) }

    private func film(_ id: Int, _ kind: String = "movie", genres: [String] = [], day: String? = nil) -> Film {
        Film(imdb: tt(id), title: "Title \(id)", year: 2026, kind: kind, genres: genres, rating: 7.5, released: day)
    }

    private func chart(_ list: String) -> FeedKey { FeedKey(group: "movies", list: list) }

    // One page of a list in the shape the service sends.
    private func listing(_ group: String, _ list: String?, _ films: [Film], freshness: String? = "live",
                         asOf: Int? = 1_798_640_000_000, basis: String = "chart", end: Bool = true) -> String {
        let items = String(data: (try? JSONEncoder().encode(films)) ?? Data("[]".utf8), encoding: .utf8) ?? "[]"
        var text = "{\"group\":\"\(group)\",\"page\":0,\"pages\":\(end ? 1 : 3),\"end\":\(end),\"items\":\(items)"
        text += list.map { ",\"list\":\"\($0)\"" } ?? ",\"list\":null"
        if let freshness { text += ",\"freshness\":\"\(freshness)\"" }
        if let asOf { text += ",\"asOf\":\(asOf)" }
        return text + ",\"basis\":\"\(basis)\",\"activityWindowDays\":2}"
    }

    func testListAddressesAndLooseReading() throws {
        XCTAssertEqual(FeedKey(group: "movies", list: "genre:Sci-Fi").path(),
                       "/discover?group=movies&list=genre%3ASci%2DFi&page=0")
        XCTAssertEqual(FeedKey(group: "anime").path(page: 2), "/discover?group=anime&page=2")
        XCTAssertEqual(FeedKey(group: "anime", list: "top", page: 1).name, "anime:top#1")
        XCTAssertEqual(FeedKey(group: "anime", list: "top", page: 1).path(), "/discover?group=anime&list=top&page=1")
        XCTAssertEqual(FeedKey(group: "tv", list: "new").name, "tv:new")

        let json = #"""
        {"group":"movies","list":"new","page":0,"pages":3,"end":false,"asOf":1798647529461,"freshness":"live",
         "basis":"release-date","activityWindowDays":0,"items":[
          {"imdb":"tt0000001","kind":"movie","title":"First","year":2026,"released":"2026-12-25","rating":0,"recent":true},
          {"imdb":"tt0000002","kind":"movie","title":"Second","year":2026,"released":"2026-12-23","rating":7.7},
          {"imdb":"tt0000001","kind":"movie","title":"First again"},
          {"imdb":"nope","title":"No real id"},
          {"title":"No id at all"},
          17
         ]}
        """#
        let page = try JSONDecoder().decode(FeedPage.self, from: Data(json.utf8))
        // A title still in cinemas stays listed, in the place the service gave it.
        XCTAssertEqual(page.films.map(\.id), ["tt0000001", "tt0000002"])
        // What is not a title is counted, never dropped without a trace.
        XCTAssertEqual(page.rejected, 4)
        XCTAssertEqual(page.asOf, 1_798_647_529_461)
        XCTAssertEqual(page.freshness, "live")
        XCTAssertEqual(page.basis, "release-date")
        XCTAssertEqual(page.window, 0)
        XCTAssertEqual(page.pages, 3)
        XCTAssertFalse(page.end)
        XCTAssertTrue(page.answers(FeedKey(group: "movies", list: "new")))
        XCTAssertFalse(page.answers(FeedKey(group: "movies", list: "top")))
        XCTAssertFalse(page.answers(FeedKey(group: "tv", list: "new")))
        // A rating of zero means not rated yet, so no score is shown.
        XCTAssertFalse(page.films[0].meta.contains("\u{2605}"))
        XCTAssertTrue(page.films[1].meta.contains("\u{2605} 7.7"))
        XCTAssertNotNil(page.films[0].releaseLabel)
        XCTAssertNil(Film(imdb: "tt0000003", title: "Odd", released: "2026-13-40").releaseDate)
        XCTAssertNil(Film(imdb: "tt0000003", title: "Odd", released: "soon").releaseLabel)

        // A mixed page names no list and an older service says nothing about age.
        let bare = try JSONDecoder().decode(FeedPage.self, from: Data(#"{"group":"anime","list":null,"items":[],"end":true}"#.utf8))
        XCTAssertTrue(bare.answers(FeedKey(group: "anime", page: 2)))
        XCTAssertFalse(bare.answers(FeedKey(group: "anime", list: "top")))
        // The service leaves the list out of a mixed page altogether, which reads the same.
        let mixed = try JSONDecoder().decode(FeedPage.self, from: Data(#"{"group":"anime","page":0,"pages":101,"end":false,"items":[]}"#.utf8))
        XCTAssertNil(mixed.list)
        XCTAssertTrue(mixed.answers(FeedKey(group: "anime")))
        XCTAssertFalse(mixed.answers(FeedKey(group: "anime", list: "top")))
        XCTAssertFalse(mixed.answers(FeedKey(group: "documentaries")))
        // A chart is no answer for a mixed page, and a genre list answers only its own name.
        XCTAssertFalse(page.answers(FeedKey(group: "movies")))
        let genre = try JSONDecoder().decode(FeedPage.self, from: Data(#"{"group":"movies","list":"genre:Sci-Fi","page":1,"items":[]}"#.utf8))
        XCTAssertTrue(genre.answers(FeedKey(group: "movies", list: "genre:Sci-Fi", page: 1)))
        XCTAssertFalse(genre.answers(FeedKey(group: "movies", list: "genre:Action")))
        XCTAssertNil(bare.asOf)
        XCTAssertNil(bare.freshness)
        XCTAssertTrue(bare.end)
    }

    @MainActor
    func testRowsAreTheServicesListsInItsOrder() async {
        let desk = ListDesk()
        let hands = Hands()
        // The built-in list once left out title 3. The service ranks it, so it shows.
        let catalog = Catalog(excluded: [tt(3)], rows: [
            Shelf(id: "popular", title: "Popular Favorites", group: "movies", movies: [film(90)]),
            Shelf(id: "action", title: "Action & Adventure", group: "movies", movies: [film(91)])
        ])
        desk.set(chart("new"), listing("movies", "new", [film(1, day: "2026-12-25"), film(2, day: "2026-12-23")],
                                       basis: "release-date"))
        desk.set(chart("top"), listing("movies", "top", [3, 4, 5, 6, 7, 8, 9].map { film($0) }, end: false))
        desk.set(chart("genre:Action"), listing("movies", "genre:Action", [film(4), film(10)], basis: "genre"))
        desk.set(path: "/fresh", "{\"generatedAt\":1,\"sweepActive\":false,\"items\":"
                 + (String(data: (try? JSONEncoder().encode([film(20), film(21, "tv")])) ?? Data(), encoding: .utf8) ?? "[]") + "}")
        let feeds = Feeds(load: { try desk.load($0) }, now: { hands.now })
        XCTAssertEqual(feeds.standing(for: .movies), .waiting)
        await feeds.refresh(section: .movies)
        XCTAssertEqual(feeds.standing(for: .movies), .current)

        let rows = feeds.rows(.movies, catalog: catalog)
        // Popular Favorites and Top Rated have no list here, so they have no
        // row: the built-in Popular Favorites is never put in their place.
        XCTAssertEqual(rows.map(\.id), ["new", "added", "top", "action"])
        XCTAssertTrue(feeds.absent.contains("movies:popular") && feeds.absent.contains("movies:rated"))
        XCTAssertEqual(rows[0].films.map(\.id), [tt(1), tt(2)])
        XCTAssertTrue(rows[0].dated)
        XCTAssertNil(rows[0].feed)
        // Newly checked titles are their own row and never part of a chart.
        XCTAssertEqual(rows[1].films.map(\.id), [tt(20)])
        XCTAssertEqual(rows[2].films.map(\.id), [3, 4, 5, 6, 7, 8, 9].map { tt($0) })
        XCTAssertEqual(rows[2].feed, chart("top"))
        XCTAssertEqual(rows[3].films.map(\.id), [tt(4), tt(10)])
        XCTAssertEqual(feeds.spotlight(.movies, catalog: catalog).map(\.id), [3, 4, 5, 6, 7, 8].map { tt($0) })
        XCTAssertEqual(feeds.outline(.movies, catalog: catalog).components(separatedBy: ";").first,
                       "new=\(tt(1))@2026-12-25,\(tt(2))@2026-12-23")
        XCTAssertTrue(feeds.report(.movies).hasPrefix("current | movies:new held 2 freshness=live basis=release-date"))

        // Inside the window nothing is asked for again.
        let asked = desk.paths.count
        XCTAssertEqual(asked, 12)
        await feeds.refresh(section: .movies)
        XCTAssertEqual(desk.paths.count, asked)
        // Coming back to the app asks again for anything older than a minute.
        hands.now += 61
        await feeds.refresh(section: .movies, olderThan: Feeds.again)
        XCTAssertEqual(desk.paths.count, asked * 2)

        // The service moves on: a title leaves the chart, a newer one is out,
        // and one list is gone. The rows are exactly the new answer.
        desk.set(chart("top"), listing("movies", "top", [film(9), film(4), film(5)]))
        desk.set(chart("new"), listing("movies", "new", [film(11, day: "2026-12-30"), film(1, day: "2026-12-25")],
                                       basis: "release-date"))
        desk.drop(chart("genre:Action"))
        hands.now += 16 * 60
        await feeds.refresh(section: .movies)
        let later = feeds.rows(.movies, catalog: catalog)
        XCTAssertEqual(later.map(\.id), ["new", "added", "top"])
        XCTAssertEqual(later[0].films.map(\.id), [tt(11), tt(1)])
        XCTAssertEqual(later[2].films.map(\.id), [tt(9), tt(4), tt(5)])
        XCTAssertNil(later[2].feed)
        XCTAssertFalse(feeds.known.contains { $0.id == tt(3) || $0.id == tt(10) })
        XCTAssertEqual(feeds.spotlight(.movies, catalog: catalog).first?.id, tt(9))
        XCTAssertEqual(feeds.standing(for: .movies), .current)
    }

    @MainActor
    func testDocsSortOneChartIntoTheirRows() async {
        let desk = ListDesk()
        let hands = Hands()
        let catalog = Catalog(excluded: [], rows: [
            Shelf(id: "doc-crime", title: "True Crime", group: "documentaries", movies: [film(95)])
        ])
        let top = FeedKey(group: "documentaries", list: "top")
        // A service with no chart for the tab: its mixed pages are sorted instead.
        desk.set(FeedKey(group: "documentaries"),
                 listing("documentaries", nil, [film(41, genres: ["Crime"]), film(42, genres: ["Music"])], basis: "genre"))
        let feeds = Feeds(load: { try desk.load($0) }, now: { hands.now })
        await feeds.refresh(section: .documentaries)
        XCTAssertEqual(feeds.watched(.documentaries).map(\.name), ["documentaries", "documentaries#1", "documentaries#2"])
        XCTAssertEqual(feeds.standing(for: .documentaries), .current)
        let first = feeds.rows(.documentaries, catalog: catalog)
        XCTAssertEqual(first.map(\.id), ["doc-crime", "doc-music"])
        // The built-in True Crime title is not added while the service answers.
        XCTAssertEqual(first[0].films.map(\.id), [tt(41)])
        XCTAssertEqual(feeds.spotlight(.documentaries, catalog: catalog).map(\.id), [tt(41), tt(42)])

        // The chart arrives. It leads the page and the rows are sorted from it.
        desk.set(top, listing("documentaries", "top",
                              [film(43, genres: ["Music"]), film(44, "tv", genres: ["Crime"]), film(45)], end: false))
        desk.set(FeedKey(group: "documentaries", list: "top", page: 1),
                 listing("documentaries", "top", [film(46, genres: ["Crime"])]))
        hands.now += 16 * 60
        await feeds.refresh(section: .documentaries)
        XCTAssertEqual(feeds.watched(.documentaries).map(\.name),
                       ["documentaries:top", "documentaries:top#1", "documentaries:top#2"])
        let rows = feeds.rows(.documentaries, catalog: catalog)
        XCTAssertEqual(rows.map(\.id), ["top", "doc-crime", "doc-music"])
        XCTAssertEqual(rows[0].title, "Trending Now")
        XCTAssertEqual(rows[0].films.map(\.id), [tt(43), tt(44), tt(45)])
        XCTAssertEqual(rows[0].feed, top)
        XCTAssertEqual(rows[1].films.map(\.id), [tt(44), tt(46)])
        XCTAssertEqual(rows[2].films.map(\.id), [tt(43)])
        XCTAssertEqual(feeds.spotlight(.documentaries, catalog: catalog).first?.id, tt(43))
    }

    @MainActor
    func testUnreachedServiceShowsTheSavedCopyThenTheBuiltInOnes() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("feeds-" + UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let desk = ListDesk()
        let hands = Hands()
        let catalog = Catalog(excluded: [], rows: [
            Shelf(id: "popular", title: "Popular Favorites", group: "movies", movies: [film(90)]),
            Shelf(id: "action", title: "Action & Adventure", group: "movies", movies: [film(91)])
        ])
        desk.set(chart("top"), listing("movies", "top", [film(1), film(2)]))
        desk.set(chart("genre:Action"), listing("movies", "genre:Action", [film(4)], basis: "genre"))
        let first = Feeds(file: file, load: { try desk.load($0) }, now: { hands.now })
        await first.refresh(section: .movies)
        await first.settle()
        let saved = hands.now

        // The next launch has no connection. The saved lists show, and once
        // the service has failed to answer the page says whose they are.
        desk.down = true
        hands.now += 3_600
        let second = Feeds(file: file, load: { try desk.load($0) }, now: { hands.now })
        XCTAssertEqual(second.rows(.movies, catalog: catalog).map(\.id), ["top", "action"])
        await second.refresh(section: .movies)
        guard case .saved(let date) = second.standing(for: .movies) else {
            return XCTFail("The page does not say it is showing a saved copy: \(second.standing(for: .movies))")
        }
        XCTAssertEqual(date.timeIntervalSince1970, saved.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(second.standing(for: .movies).words?.title, "Could not reach FilmDeck")
        XCTAssertEqual(second.standing(for: .movies).words?.detail.hasPrefix("Showing titles saved "), true)
        let kept = second.rows(.movies, catalog: catalog)
        XCTAssertEqual(kept.map(\.id), ["top", "action"])
        XCTAssertEqual(kept[0].films.map(\.id), [tt(1), tt(2)])
        XCTAssertEqual(kept[1].films.map(\.id), [tt(4)])
        XCTAssertTrue(second.report(.movies).contains("movies:top saved 2"))

        // A failed list is tried again after a minute, not before.
        let asked = desk.paths.count
        hands.now += 30
        await second.refresh(section: .movies)
        XCTAssertEqual(desk.paths.count, asked)
        hands.now += 31
        desk.down = false
        await second.refresh(section: .movies)
        XCTAssertGreaterThan(desk.paths.count, asked)
        XCTAssertEqual(second.standing(for: .movies), .current)
        await second.settle()

        // No connection and nothing saved: only the built-in collections, and
        // no row that claims to be new, trending, popular or top rated.
        desk.down = true
        let third = Feeds(load: { try desk.load($0) }, now: { hands.now })
        await third.refresh(section: .movies)
        XCTAssertEqual(third.standing(for: .movies), .builtIn)
        XCTAssertEqual(third.standing(for: .movies).words?.detail, "Showing the built-in collections.")
        let builtIn = third.rows(.movies, catalog: catalog)
        XCTAssertEqual(builtIn.map(\.id), ["action"])
        XCTAssertEqual(builtIn[0].films.map(\.id), [tt(91)])
        XCTAssertEqual(third.spotlight(.movies, catalog: catalog).map(\.id), [tt(91)])
        await third.refreshPicks()
        XCTAssertEqual(third.pickStanding, .builtIn)
        XCTAssertEqual(third.picks(catalog: catalog).map(\.id), [tt(90)])

        // A copy saved more than thirty days ago is not shown.
        hands.now += 31 * 24 * 3_600
        let fourth = Feeds(file: file, load: { try desk.load($0) }, now: { hands.now })
        XCTAssertTrue(fourth.entries.isEmpty)
    }

    @MainActor
    func testStaleChartsAndWrongAnswersAreNamed() async {
        let desk = ListDesk()
        let hands = Hands()
        desk.set(chart("top"), listing("movies", "top", [film(1)], freshness: "stale", asOf: 1_798_400_000_000))
        let feeds = Feeds(load: { try desk.load($0) }, now: { hands.now })
        await feeds.refresh([chart("top")])
        XCTAssertEqual(feeds.standing([chart("top")]), .behind(Date(timeIntervalSince1970: 1_798_400_000)))
        XCTAssertEqual(feeds.standing([chart("top")]).words?.title, "Charts are behind")
        XCTAssertTrue(feeds.report(.movies).contains("movies:top held 1 freshness=stale basis=chart asOf=1798400000000 rejected=0"))

        // Partly refreshed is still the service's current answer.
        desk.set(chart("popular"), listing("movies", "popular", [film(2)], freshness: "partial"))
        await feeds.refresh([chart("popular")])
        XCTAssertEqual(feeds.standing([chart("popular")]), .current)

        // An answer for some other list is not taken as this one.
        desk.set(chart("new"), listing("movies", "top", [film(3)]))
        await feeds.refresh([chart("new")])
        XCTAssertNil(feeds.entries["movies:new"])
        XCTAssertTrue(feeds.unreached.contains("movies:new"))
        do {
            _ = try await feeds.page(chart("new"), 0)
            XCTFail("A page of another list was accepted.")
        } catch {}

        // A list the service stops keeping is dropped, with nothing left of it.
        desk.drop(chart("top"))
        hands.now += 16 * 60
        await feeds.refresh([chart("top")])
        XCTAssertNil(feeds.entries["movies:top"])
        XCTAssertTrue(feeds.absent.contains("movies:top"))
        XCTAssertFalse(feeds.known.contains { $0.id == tt(1) })
    }

    func testHomePlansMatchTheBuiltInCollections() throws {
        let catalog = try Catalog.bundled()
        for kind in SectionKind.allCases {
            let plans = Lineup.plans(kind)
            XCTAssertEqual(plans.count, Set(plans.map(\.id)).count)
            for plan in plans {
                switch plan.source {
                case .chart:
                    break
                case .list(let name) where !name.hasPrefix("genre:"):
                    break
                default:
                    // Each themed row has a built-in collection of the same name for when nothing can be reached.
                    let row = catalog.rows.first { $0.id == plan.id }
                    XCTAssertEqual(row?.title, plan.title, plan.id)
                    XCTAssertEqual(row?.group, kind.rawValue, plan.id)
                }
            }
        }
        for kind in [SectionKind.movies, .tv] {
            XCTAssertEqual(Lineup.plans(kind).prefix(4).map(\.title),
                           ["New Releases", "Trending Now", "Popular Favorites", "Top Rated"])
            XCTAssertEqual(Lineup.keys(kind).prefix(4).map(\.name), ["new", "top", "popular", "rated"].map { kind.rawValue + ":" + $0 })
        }
        XCTAssertEqual(Lineup.plans(.movies).first?.dated, true)
        XCTAssertEqual(Lineup.keys(.anime).map(\.name), ["anime:top", "anime:top#1", "anime:top#2"])
        XCTAssertEqual(Lineup.plans(.documentaries).first?.title, "Trending Now")

        // A title the service lists can be found by name, built in or not.
        XCTAssertEqual(catalog.results(for: "Title 77", including: [], known: [film(77)]).map(\.id), [tt(77)])
        // The built-in list once left some titles out. The service decides now.
        let left = try XCTUnwrap(catalog.excluded.sorted().first)
        XCTAssertEqual(catalog.distinct([Film(imdb: left, title: "Listed", kind: "movie")]).count, 1)
        XCTAssertEqual(catalog.unique([Film(imdb: left, title: "Listed", kind: "movie")]).count, 0)
    }

    // MARK: Continue Watching

    @MainActor
    func testLeavingContinueWatchingTakesEveryEpisodeAndNothingElse() async throws {
        let (store, suite) = try storage()
        defer { store.removePersistentDomain(forName: suite) }
        let offline = StubTransport { _ in nil }
        let library = Library(defaults: store, api: API(transport: offline, jar: MemoryJar()))
        let early = Selection(series, season: 2, episode: 3)
        let late = Selection(series, season: 2, episode: 4)
        await library.record(early, elapsed: 600, duration: 2820)
        await library.record(late, elapsed: 300, duration: 2820)
        await library.record(Selection(inception), elapsed: 1200, duration: 6000)
        await library.toggle(early)
        XCTAssertEqual(library.watching(series).count, 2)
        let before = library.data.continueWatching.map(\.id)

        let gone = await library.stopWatching(series)
        XCTAssertTrue(gone)
        XCTAssertTrue(library.watching(series).isEmpty)
        XCTAssertEqual(library.data.continueWatching.map(\.imdb), [inception.id])
        XCTAssertEqual(library.data.history.count, 3, "History is left alone.")
        XCTAssertTrue(library.saved(series), "The saved list is left alone.")
        XCTAssertNil(library.position(early))
        XCTAssertEqual(library.position(Selection(inception)), 1200)
        XCTAssertEqual(library.undo?.label, "Removed Breaking Bad")
        XCTAssertEqual(library.undo?.records.count, 2)

        // It is still gone after the app starts again.
        let restored = Library(defaults: store, api: API(transport: offline, jar: MemoryJar()))
        XCTAssertTrue(restored.watching(series).isEmpty)
        XCTAssertEqual(restored.data.history.count, 3)
        XCTAssertTrue(restored.saved(series))

        // Undo puts both episodes back where they were.
        await library.undoRemoval()
        XCTAssertEqual(library.data.continueWatching.map(\.id), before)
        XCTAssertNil(library.undo)

        // Watching it again brings it back.
        await library.stopWatching(series)
        await library.record(early, elapsed: 700, duration: 2820)
        XCTAssertEqual(library.watching(series).map(\.id), [early.id])
        XCTAssertEqual(library.position(early), 700)

        // A title that is not there is already done, and nothing is offered to undo.
        await library.stopWatching(inception)
        let nothing = await library.stopWatching(dune)
        XCTAssertTrue(nothing)
        XCTAssertEqual(library.undo?.label, "Removed Inception")
        XCTAssertTrue(offline.log.isEmpty, "A guest library never leaves the phone.")
    }

    @MainActor
    func testLeavingContinueWatchingSendsExactKeysAndFollowsOtherDevices() async throws {
        func progress(_ item: Selection, _ amount: Double) -> Record {
            var entry = Record(item)
            entry.progress = amount
            return entry
        }
        func keys(_ call: StubTransport.Call) -> [String] {
            (call.json["changes"] as? [[String: Any]] ?? []).compactMap { $0["key"] as? String }
        }
        let first = progress(Selection(series, season: 2, episode: 3), 0.4)
        let second = progress(Selection(series, season: 2, episode: 4), 0.1)
        let movie = progress(Selection(inception), 0.35)
        let other = progress(Selection(dune), 0.5)
        let last = progress(Selection(batman), 0.2)
        let service = FakeService()
        service.library.continueWatching = [first, movie, other, last]
        service.library.history = [first, movie]
        service.library.watchLater = [Record(Selection(series))]
        let (library, _, stub) = account(service)
        try await library.signIn(username: "mara", password: "pass1234")
        XCTAssertEqual(library.watching(series).count, 1)

        // Another device moved on to the next episode before this phone heard of it.
        service.library.continueWatching.insert(second, at: 0)
        service.revision = 4
        let gone = await library.stopWatching(series)
        XCTAssertTrue(gone)
        var patches = stub.sent("PATCH", "/api/v1/library")
        XCTAssertEqual(patches.map { $0.header("If-Match") }, ["\"3\"", "\"4\""])
        XCTAssertEqual(keys(patches[0]), ["tt0903747|tv|S2E3"])
        XCTAssertEqual(Set(keys(patches[1])), ["tt0903747|tv|S2E3", "tt0903747|tv|S2E4"])
        for patch in patches {
            for change in patch.json["changes"] as? [[String: Any]] ?? [] {
                XCTAssertEqual(change["collection"] as? String, "continueWatching")
                XCTAssertTrue(change["entry"] is NSNull, "A removal is an explicit null.")
            }
        }
        XCTAssertFalse(service.library.continueWatching.contains { $0.imdb == series.id })
        XCTAssertEqual(service.library.continueWatching.count, 3)
        XCTAssertEqual(service.library.history.count, 2)
        XCTAssertEqual(service.library.watchLater.map(\.imdb), [series.id])
        XCTAssertTrue(library.watching(series).isEmpty)
        XCTAssertEqual(library.undo?.label, "Removed Breaking Bad")
        XCTAssertEqual(library.undo?.records.count, 2)

        // Undo gives the service both episodes back.
        await library.undoRemoval()
        XCTAssertEqual(service.library.continueWatching.filter { $0.imdb == series.id }.count, 2)
        XCTAssertEqual(library.watching(series).count, 2)

        // A movie is one key.
        await library.stopWatching(inception)
        patches = stub.sent("PATCH", "/api/v1/library")
        XCTAssertEqual(patches.last.map(keys), ["tt1375666|movie"])
        XCTAssertEqual(patches.last?.header("If-Match"), "\"6\"")
        XCTAssertEqual(library.undo?.label, "Removed Inception")

        // Another device already took it out: nothing is left to send.
        service.library.continueWatching.removeAll { $0.imdb == dune.id }
        service.revision = 8
        let already = await library.stopWatching(dune)
        XCTAssertTrue(already)
        XCTAssertTrue(library.watching(dune).isEmpty)
        XCTAssertEqual(stub.sent("PATCH", "/api/v1/library").count, patches.count + 1)
        XCTAssertEqual(library.undo?.label, "Removed Inception")

        // A change the service refuses is put back and said.
        service.patchStatus = 503
        let failed = await library.stopWatching(batman)
        XCTAssertFalse(failed)
        XCTAssertEqual(library.watching(batman).count, 1)
        XCTAssertEqual(library.notice?.error, true)
        XCTAssertEqual(library.undo?.label, "Removed Inception")
        XCTAssertNotNil(library.account)
    }

    // MARK: What Home features

    private let today = Date(timeIntervalSince1970: 1_798_640_000)

    private func played(_ film: Film, progress: Double? = 1, daysAgo: Double? = 0, season: Int = 1,
                        episode: Int = 1) -> Record {
        var entry = Record(Selection(film, season: season, episode: episode))
        entry.ts = daysAgo.map { today.timeIntervalSince1970 * 1000 - $0 * 86_400_000 }
        entry.progress = progress
        return entry
    }

    private func known(_ films: [Film]) -> [String: Film] {
        var all: [String: Film] = [:]
        for film in films { all[film.imdb] = film }
        return all
    }

    func testFeaturedTitlesAreTheChartUntilThereIsHistory() {
        var chart = (1...9).map { film($0, genres: ["Action"]) }
        chart[1] = film(2, genres: ["Action"], day: "2027-06-01")
        let picks = Taste.picks(chart: chart, group: "movies", seeds: [], seen: [tt(3)], now: today)
        XCTAssertEqual(picks.map(\.imdb), [1, 4, 5, 6, 7, 8].map(tt), "Seen and unreleased titles are passed over.")
        XCTAssertTrue(Taste.picks(chart: [], group: "movies", seeds: [], now: today).isEmpty)
        XCTAssertEqual(Taste.daily(tt(1), day: 20_800), Taste.daily(tt(1), day: 20_800))
        XCTAssertNotEqual(Taste.daily(tt(1), day: 20_800), Taste.daily(tt(1), day: 20_801))
    }

    func testWhatWasWatchedCountsByHowMuchHowLongAgoAndHowOften() {
        XCTAssertEqual(Taste.strength(played(film(1)), watched: true), 1)
        XCTAssertEqual(Taste.strength(played(film(1), progress: 0.5), watched: false), 0.8, accuracy: 0.0001)
        XCTAssertEqual(Taste.strength(played(film(1), progress: 0.1), watched: false), 0.4, accuracy: 0.0001)
        XCTAssertEqual(Taste.strength(played(film(1), progress: 0.02), watched: false), 0.24, accuracy: 0.0001,
                       "A title dropped in its first minutes says little.")
        XCTAssertEqual(Taste.strength(played(film(1), progress: nil), watched: true), 1)
        XCTAssertEqual(Taste.strength(played(film(1), progress: nil), watched: false), 0.8, accuracy: 0.0001)

        let drama = ["Drama"]
        let show = film(20, "tv", genres: drama)
        let films = (1...6).map { film($0, genres: drama) } + [show]
        var data = LibraryData()
        data.history = [
            played(films[0]), played(films[1], daysAgo: 60), played(films[2], daysAgo: 400),
            played(films[3], daysAgo: nil)
        ] + (1...32).map { played(show, episode: $0) }
        data.continueWatching = [played(films[4], progress: 0.5)]
        data.watchLater = [played(films[5], progress: nil), played(film(7), progress: nil)]
        let seeds = Taste.seeds(data, known: known(films), groups: [tt(20): "anime"], now: today)
        var weight: [String: Double] = [:]
        for seed in seeds { weight[seed.imdb] = seed.weight }
        XCTAssertEqual(weight[tt(1)] ?? 0, 1, accuracy: 0.0001)
        XCTAssertEqual(weight[tt(2)] ?? 0, 0.5, accuracy: 0.0001, "Sixty days is half way to the floor.")
        XCTAssertEqual(weight[tt(3)] ?? 0, 0.25, accuracy: 0.0001, "It never fades past a quarter.")
        XCTAssertEqual(weight[tt(4)] ?? 0, 0.75, accuracy: 0.0001, "No date counts as a month ago.")
        XCTAssertEqual(weight[tt(5)] ?? 0, 0.8, accuracy: 0.0001)
        XCTAssertEqual(weight[tt(6)] ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertEqual(weight[tt(20)] ?? 0, 2, accuracy: 0.0001, "Many episodes count twice at most.")
        XCTAssertEqual(seeds.first?.imdb, tt(20))
        XCTAssertEqual(seeds.first?.traits.group, "anime")
        XCTAssertEqual(seeds.first?.traits.series, true)

        // A title nothing is known about says nothing until its genres are looked up.
        XCTAssertNil(weight[tt(7)])
        XCTAssertEqual(Taste.unknown(data, known: known(films), learned: [:]).map(\.imdb), [tt(7)])
        let taught = Taste.seeds(data, known: known(films), learned: [tt(7): ["Horror"]], now: today)
        XCTAssertEqual(taught.first { $0.imdb == tt(7) }?.traits.genres, ["horror"])
        XCTAssertTrue(Taste.unknown(data, known: known(films), learned: [tt(7): ["Horror"]]).isEmpty)
        XCTAssertEqual(Taste.seen(data).count, 8)

        var more = data
        more.watchLater.removeLast()
        XCTAssertNotEqual(Taste.signature(data), Taste.signature(more))
    }

    func testFeaturedTitlesFollowTheLibraryThatIsShowing() {
        let scary = [film(101, genres: ["Horror", "Mystery"]), film(102, genres: ["Horror"])]
        let funny = [film(201, genres: ["Comedy"])]
        let chart = (1...10).map { film($0, genres: ["Western"]) }
            + [film(11, genres: ["Horror", "Thriller"]), film(12, genres: ["Horror", "Mystery"]),
               film(13, genres: ["Comedy"]), film(14, genres: ["Horror"], day: "2027-06-01")]
            + scary + funny
        var one = LibraryData()
        one.history = scary.map { played($0, daysAgo: 2) }
        var two = LibraryData()
        two.watchLater = funny.map { played($0, progress: nil, daysAgo: 1) }
        let everything = known(scary + funny)

        let mine = Taste.picks(chart: chart, group: "movies", seeds: Taste.seeds(one, known: everything, now: today),
                               seen: Taste.seen(one), now: today)
        XCTAssertEqual(mine.count, Taste.seats)
        XCTAssertEqual(Set(mine.prefix(2).map(\.imdb)), [tt(11), tt(12)], "What fits the history comes first.")
        XCTAssertEqual(mine.dropFirst(2).map(\.imdb), [1, 2, 3, 4].map(tt), "The chart fills the other seats in its order.")
        XCTAssertEqual(Set(mine.map(\.imdb)).count, mine.count)
        XCTAssertFalse(mine.contains { $0.imdb == tt(101) || $0.imdb == tt(102) }, "Nothing already watched is featured.")
        XCTAssertFalse(mine.contains { $0.imdb == tt(14) }, "Nothing that is not out yet is featured.")
        let again = Taste.picks(chart: chart, group: "movies", seeds: Taste.seeds(one, known: everything, now: today),
                                seen: Taste.seen(one), now: today)
        XCTAssertEqual(mine, again, "The picks hold still through the day.")

        // Another profile's library gives another hero from the same chart.
        let theirs = Taste.picks(chart: chart, group: "movies", seeds: Taste.seeds(two, known: everything, now: today),
                                 seen: Taste.seen(two), now: today)
        XCTAssertEqual(theirs.first?.imdb, tt(13))
        XCTAssertFalse(theirs.contains { $0.imdb == tt(201) })
        XCTAssertEqual(theirs.dropFirst().map(\.imdb), [1, 2, 3, 4, 5].map(tt))
    }

    func testFeaturedTitlesAreSpreadAcrossTastes() {
        let liked = [film(101, genres: ["Horror"]), film(201, genres: ["Comedy"])]
        var data = LibraryData()
        data.history = liked.map { played($0) }
        let seeds = Taste.seeds(data, known: known(liked), now: today)
        XCTAssertEqual(seeds.count, 2)
        // Five horror titles head the chart and the one comedy is last.
        let chart = (1...5).map { film($0, genres: ["Horror"]) } + [film(6, genres: ["Comedy"])]
        let picks = Taste.picks(chart: chart, group: "movies", seeds: seeds, seen: Taste.seen(data), seats: 2, now: today)
        XCTAssertEqual(picks.map(\.imdb), [tt(1), tt(6)], "The second pick is unlike the first.")

        let weights = Taste.genreWeights(chart.map { Taste.traits($0, group: "movies") })
        XCTAssertGreaterThan(weights["comedy"] ?? 0, weights["horror"] ?? 0, "A rare genre says more.")
        let horror = Taste.traits(chart[0], group: "movies")
        let comedy = Taste.traits(chart[5], group: "movies")
        XCTAssertEqual(Taste.similarity(horror, comedy, weights: weights), 0, "Tab and era alone tie nothing together.")
        XCTAssertEqual(Taste.similarity(horror, horror, weights: weights), 1.55, accuracy: 0.0001)
        let old = Traits(genres: ["horror"], group: "tv", series: true, year: 1990)
        XCTAssertEqual(Taste.similarity(horror, old, weights: weights), 1, accuracy: 0.0001)
    }

    // MARK: Shared Drive and downloads

    private func scratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("FilmDeckTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    @MainActor
    private func shelf(_ desk: DriveDesk, in folder: URL) -> (Downloads, StubTransport) {
        let stub = StubTransport { desk.answer($0) }
        let downloads = Downloads(folder: folder, api: API(transport: stub, jar: MemoryJar()))
        downloads.step = 8
        downloads.pause = .milliseconds(5)
        downloads.space = { 64_000_000_000 }
        return (downloads, stub)
    }

    private func ranges(_ stub: StubTransport, _ key: String) -> [StubTransport.Call] {
        stub.log.filter { $0.path == "/api/v1/shared-media/" + key }
    }

    private let movieEntry = DriveEntry(key: "tt1375666", imdb: "tt1375666", title: "Inception", year: 2010)
    private let episodeEntry = DriveEntry(key: "tt0903747:2:3", imdb: "tt0903747", season: 2, episode: 3,
                                          title: "Breaking Bad", year: 2008)
    private let reel = String(repeating: "FilmDeck offline copy. ", count: 9)

    @MainActor
    func testSharedDriveListIsTheSameForEveryone() async throws {
        let desk = DriveDesk()
        desk.list = #"""
        {"ok":true,"items":[
         {"imdb":"tt1375666","kind":"movie","title":"Inception","year":2010,"mimeType":"video/mp4","size":1991346871,"playbackPath":"/api/v1/shared-media/tt1375666?v=7"},
         {"imdb":"tt0903747:2:3","kind":"tv","season":2,"episode":3,"title":"Breaking Bad","year":2008,"mimeType":"video/mp4; codecs=avc1","size":12345,"playbackPath":"/api/v1/shared-media/tt0903747:2:3?v=7"},
         {"imdb":"tt1375666","kind":"movie","title":"Inception again","mimeType":"video/mp4","size":5},
         {"imdb":"tt0816692","kind":"movie","title":"Interstellar","mimeType":"video/x-matroska","size":5},
         {"imdb":"tt1160419:0:1","kind":"tv","title":"A special","mimeType":"video/mp4"},
         {"imdb":"not-a-key","title":"Broken","mimeType":"video/mp4"},
         7
        ]}
        """#
        let (downloads, stub) = shelf(desk, in: try scratchFolder())
        XCTAssertEqual(downloads.listing, .unknown)
        await downloads.fetchShared()
        XCTAssertEqual(downloads.listing, .ready)
        XCTAssertEqual(downloads.shared.map(\.key), ["tt1375666", "tt0903747:2:3"])
        XCTAssertEqual(downloads.rejected, 5, "Entries that cannot be read are counted, never dropped quietly.")
        XCTAssertEqual(downloads.shared.first?.size, 1_991_346_871)
        XCTAssertEqual(downloads.listed("tt0903747:2:3")?.season, 2)
        XCTAssertNil(downloads.listed("tt0816692"))
        let asked = try XCTUnwrap(stub.log.first)
        XCTAssertEqual(asked.method, "GET")
        XCTAssertEqual(asked.path, "/api/v1/shared-library")
        XCTAssertEqual(asked.header("X-FilmDeck-Client"), "web-v1")
        XCTAssertNil(asked.header("X-FilmDeck-Account"), "The shared Drive does not depend on who is signed in.")
        XCTAssertNil(asked.header("Cookie"))

        let rows = downloads.library(imports: [])
        XCTAssertEqual(rows.map(\.key), ["tt1375666", "tt0903747:2:3"])
        XCTAssertEqual(rows.map(\.inDrive), [true, true])
        let episode = rows[1].selection(known: series)
        XCTAssertEqual(episode.id, "tt0903747|tv|S2E3")
        XCTAssertEqual(episode.importKey, "tt0903747:2:3")
        XCTAssertEqual(rows[0].selection(known: nil).id, "tt1375666|movie")

        // A service that cannot be reached keeps the last list, and says so.
        desk.down = true
        await downloads.fetchShared()
        XCTAssertEqual(downloads.listing, .failed)
        XCTAssertEqual(downloads.shared.count, 2)

        // A service from before the shared list: this phone's ready requests stand in.
        desk.down = false
        desk.list = nil
        await downloads.fetchShared()
        XCTAssertEqual(downloads.listing, .legacy)
        XCTAssertTrue(downloads.shared.isEmpty)
        let requests = try JSONDecoder().decode([DriveItem].self, from: Data(#"""
        [{"imdb":"tt1160419","kind":"movie","mediaKey":"tt1160419","title":"Dune","year":2021,"status":"ready"},
         {"imdb":"tt1877830","kind":"movie","mediaKey":"tt1877830","title":"The Batman","status":"queued"}]
        """#.utf8))
        let stood = downloads.library(imports: requests)
        XCTAssertEqual(stood.map(\.key), ["tt1160419"])
        XCTAssertEqual(stood.first?.title, "Dune")
        XCTAssertTrue(stub.log.allSatisfy { $0.method == "GET" })
    }

    @MainActor
    func testDownloadCopiesTheFileInShortRangesAndNeedsNoNetworkAfter() async throws {
        let desk = DriveDesk()
        desk.files = ["tt1375666": reel, "tt0903747:2:3": "An episode."]
        let folder = try scratchFolder()
        let (downloads, stub) = shelf(desk, in: folder)
        var said: [Notice] = []
        downloads.announce = { said.append($0) }
        XCTAssertNil(downloads.file(for: Selection(inception)))
        downloads.start(movieEntry)
        downloads.start(episodeEntry)
        downloads.start(movieEntry)
        XCTAssertEqual(downloads.entries.map(\.key), ["tt1375666", "tt0903747:2:3"])
        XCTAssertEqual(downloads.entry("tt0903747:2:3")?.label, "Waiting to download")
        await downloads.settle()

        let size = Int64(reel.utf8.count)
        let kept = try XCTUnwrap(downloads.entry("tt1375666"))
        XCTAssertEqual(kept.stage, .done)
        XCTAssertEqual(kept.size, size)
        XCTAssertEqual(kept.loaded, size)
        XCTAssertNil(kept.fraction)
        XCTAssertEqual(kept.label, "Downloaded \u{00B7} " + Bytes.text(size))
        let file = try XCTUnwrap(downloads.file(for: Selection(inception)))
        XCTAssertEqual(file.lastPathComponent, "tt1375666.mp4")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), reel)
        let asked = ranges(stub, "tt1375666")
        XCTAssertEqual(asked.count, 26, "Every request is one short range.")
        XCTAssertEqual(asked.first?.header("Range"), "bytes=0-7")
        XCTAssertEqual(asked.last?.header("Range"), "bytes=200-206")
        XCTAssertTrue(asked.allSatisfy { $0.method == "GET" && $0.query == "v=7" && $0.header("Cookie") == nil })
        XCTAssertEqual(stub.sent("GET", "/api/v1/my-imports/play/tt1375666").count, 1)

        // The exact episode, and only that one.
        let episode = try XCTUnwrap(downloads.file(for: Selection(series, season: 2, episode: 3)))
        XCTAssertEqual(episode.lastPathComponent, "tt0903747_2_3.mp4")
        XCTAssertEqual(try String(contentsOf: episode, encoding: .utf8), "An episode.")
        XCTAssertNil(downloads.file(for: Selection(series, season: 2, episode: 4)))
        XCTAssertEqual(said, [Notice(text: "Downloaded Inception."), Notice(text: "Downloaded Breaking Bad \u{00B7} S2 E3.")])
        XCTAssertTrue(stub.log.allSatisfy { $0.method == "GET" }, "Downloading changes nothing on the service.")

        // The address is used and forgotten. Only a mark of it is kept.
        let list = try String(contentsOf: folder.appendingPathComponent("downloads.json"), encoding: .utf8)
        XCTAssertFalse(list.contains("shared-media"))
        XCTAssertFalse(list.contains("http"))
        XCTAssertFalse(list.contains("v=7"))
        let address = try XCTUnwrap(URL(string: Site.base + "/api/v1/shared-media/tt1375666?v=7"))
        XCTAssertEqual(kept.mark, Downloads.mark(address))
        XCTAssertEqual(kept.mark?.count, 64)

        // The app starts again with no network at all.
        let dead = StubTransport { _ in nil }
        let later = Downloads(folder: folder, api: API(transport: dead, jar: MemoryJar()))
        XCTAssertEqual(later.entries.map(\.stage), [.done, .done])
        XCTAssertEqual(later.file(for: Selection(inception)), file)
        later.wake()
        await later.settle()
        XCTAssertTrue(dead.log.isEmpty, "A finished download asks the service for nothing.")
        await later.fetchShared()
        XCTAssertEqual(later.listing, .failed)
        let rows = later.library(imports: [])
        XCTAssertEqual(rows.map(\.key), ["tt1375666", "tt0903747:2:3"])
        XCTAssertEqual(rows.map(\.inDrive), [false, false])
        XCTAssertEqual(rows[1].selection(known: nil).heading, "Breaking Bad \u{00B7} S2 E3")

        // A download whose file is gone is forgotten.
        try FileManager.default.removeItem(at: file)
        let after = Downloads(folder: folder, api: API(transport: dead, jar: MemoryJar()))
        XCTAssertEqual(after.entries.map(\.key), ["tt0903747:2:3"])
    }

    @MainActor
    func testDroppedDownloadKeepsWhatItHasAndGoesOn() async throws {
        let desk = DriveDesk()
        desk.files = ["tt1375666": reel]
        desk.cut = 24
        let folder = try scratchFolder()
        let (downloads, stub) = shelf(desk, in: folder)
        var said: [Notice] = []
        downloads.announce = { said.append($0) }
        downloads.start(movieEntry)
        await downloads.settle()
        var kept = try XCTUnwrap(downloads.entry("tt1375666"))
        XCTAssertEqual(kept.stage, .stopped)
        XCTAssertEqual(kept.problem, "offline")
        XCTAssertEqual(kept.loaded, 24)
        XCTAssertEqual(kept.label, "Download paused. Check your connection.")
        XCTAssertEqual(kept.fraction ?? 0, 24 / Double(reel.utf8.count), accuracy: 0.0001)
        XCTAssertNil(downloads.file(for: Selection(inception)), "A part of a file is never played.")
        XCTAssertEqual(ranges(stub, "tt1375666").filter { $0.header("Range") == "bytes=24-31" }.count, 3,
                       "A dropped range is asked for again a few times, then the download waits.")
        XCTAssertEqual(said, [Notice(text: "The download of Inception paused. Check your connection.", error: true)])

        // Coming back to the app goes on by itself, and a second drop stays quiet.
        desk.cut = 48
        var before = ranges(stub, "tt1375666").count
        downloads.wake()
        await downloads.settle()
        kept = try XCTUnwrap(downloads.entry("tt1375666"))
        XCTAssertEqual(kept.stage, .stopped)
        XCTAssertEqual(kept.loaded, 48)
        XCTAssertEqual(ranges(stub, "tt1375666")[before].header("Range"), "bytes=24-31", "Nothing is fetched twice.")
        XCTAssertEqual(said.count, 1)

        // A new launch reads the same state from the phone.
        let again = Downloads(folder: folder, api: API(transport: stub, jar: MemoryJar()))
        XCTAssertEqual(again.entry("tt1375666")?.loaded, 48)
        XCTAssertEqual(again.entry("tt1375666")?.stage, .stopped)

        desk.cut = nil
        before = ranges(stub, "tt1375666").count
        downloads.retry("tt1375666")
        await downloads.settle()
        XCTAssertEqual(downloads.entry("tt1375666")?.stage, .done)
        XCTAssertEqual(ranges(stub, "tt1375666")[before].header("Range"), "bytes=48-55")
        let file = try XCTUnwrap(downloads.file(for: Selection(inception)))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), reel)
        XCTAssertEqual(said.last, Notice(text: "Downloaded Inception."))
    }

    @MainActor
    func testReplacedOrMissingDriveCopyIsNeverMixedWithTheOldOne() async throws {
        let desk = DriveDesk()
        desk.files = ["tt1375666": reel, "tt0903747:2:3": reel]
        desk.cut = 24
        let (downloads, stub) = shelf(desk, in: try scratchFolder())
        var said: [Notice] = []
        downloads.announce = { said.append($0) }
        downloads.start(movieEntry)
        downloads.start(episodeEntry)
        await downloads.settle()
        XCTAssertEqual(downloads.entries.map(\.loaded), [24, 24])

        // The Drive now holds a new copy at a new address: start from its first byte.
        let fresh = String(repeating: "A newer copy of the film. ", count: 5)
        desk.files["tt1375666"] = fresh
        desk.files["tt0903747:2:3"] = nil
        desk.version = 8
        desk.cut = nil
        var before = ranges(stub, "tt1375666").count
        downloads.retry("tt1375666")
        await downloads.settle()
        XCTAssertEqual(ranges(stub, "tt1375666")[before].header("Range"), "bytes=0-7")
        XCTAssertEqual(ranges(stub, "tt1375666")[before].query, "v=8")
        var file = try XCTUnwrap(downloads.file(for: Selection(inception)))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), fresh)
        XCTAssertEqual(downloads.entry("tt1375666")?.size, Int64(fresh.utf8.count))

        // The episode is no longer there at all.
        downloads.retry("tt0903747:2:3")
        await downloads.settle()
        let lost = try XCTUnwrap(downloads.entry("tt0903747:2:3"))
        XCTAssertEqual(lost.stage, .stopped)
        XCTAssertEqual(lost.label, "No longer in Drive")
        XCTAssertEqual(said.last, Notice(text: "Breaking Bad \u{00B7} S2 E3 is no longer in Drive.", error: true))
        XCTAssertNil(downloads.file(for: Selection(series, season: 2, episode: 3)))

        // The same address with a file of another length is also a new copy.
        await downloads.remove("tt1375666")
        desk.cut = 24
        downloads.start(movieEntry)
        await downloads.settle()
        XCTAssertEqual(downloads.entry("tt1375666")?.loaded, 24)
        desk.files["tt1375666"] = reel
        desk.cut = nil
        before = ranges(stub, "tt1375666").count
        downloads.retry("tt1375666")
        await downloads.settle()
        let after = ranges(stub, "tt1375666")[before...].compactMap { $0.header("Range") }
        XCTAssertEqual(Array(after.prefix(2)), ["bytes=24-31", "bytes=0-7"])
        file = try XCTUnwrap(downloads.file(for: Selection(inception)))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), reel)
        XCTAssertTrue(stub.log.allSatisfy { $0.method == "GET" })
    }

    @MainActor
    func testDownloadNeedsRoomAndRemovingTouchesOnlyThisPhone() async throws {
        let desk = DriveDesk()
        desk.files = ["tt1375666": reel]
        let folder = try scratchFolder()
        let (downloads, stub) = shelf(desk, in: folder)
        var said: [Notice] = []
        downloads.announce = { said.append($0) }
        downloads.space = { 1_000 }
        downloads.start(movieEntry)
        await downloads.settle()
        var kept = try XCTUnwrap(downloads.entry("tt1375666"))
        XCTAssertEqual(kept.stage, .stopped)
        XCTAssertEqual(kept.problem, "space")
        XCTAssertEqual(kept.loaded, 0)
        XCTAssertEqual(kept.label, "Not enough space on this iPhone")
        XCTAssertEqual(said, [Notice(text: "Not enough space on this iPhone to download Inception.", error: true)])
        XCTAssertEqual(ranges(stub, "tt1375666").count, 1, "The size is learned from the first range and no more is fetched.")
        await downloads.measure()
        XCTAssertEqual(downloads.usage.downloads, 0)
        // Being out of room is not a lost connection: it waits to be asked.
        downloads.wake()
        await downloads.settle()
        XCTAssertEqual(ranges(stub, "tt1375666").count, 1)

        let room = Int64(reel.utf8.count) + Downloads.reserve
        downloads.space = { room }
        downloads.retry("tt1375666")
        await downloads.settle()
        kept = try XCTUnwrap(downloads.entry("tt1375666"))
        XCTAssertEqual(kept.stage, .done)
        let file = try XCTUnwrap(downloads.file(for: Selection(inception)))
        XCTAssertEqual(downloads.usage.downloads, Int64(reel.utf8.count))

        await downloads.remove("tt1375666")
        XCTAssertTrue(downloads.entries.isEmpty)
        XCTAssertNil(downloads.file(for: Selection(inception)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(downloads.usage.downloads, 0)
        XCTAssertEqual(said.last, Notice(text: "Removed Inception from this iPhone."))
        XCTAssertTrue(stub.log.allSatisfy { $0.method == "GET" }, "Removing a download never touches the Drive.")
        XCTAssertTrue(Downloads(folder: folder, api: API(transport: stub, jar: MemoryJar())).entries.isEmpty)

        // A run that keeps nothing says so instead of pretending.
        let nowhere = Downloads(folder: nil, api: API(transport: stub, jar: MemoryJar()))
        var refusal: Notice?
        nowhere.announce = { refusal = $0 }
        nowhere.start(movieEntry)
        XCTAssertEqual(refusal?.error, true)
        XCTAssertTrue(nowhere.entries.isEmpty)
    }

    @MainActor
    func testStorageCountsWhatIsKeptAndClearsOnlyTheCache() async throws {
        let desk = DriveDesk()
        desk.files = ["tt1375666": reel, "tt0903747:2:3": "An episode."]
        let folder = try scratchFolder()
        let cache = try scratchFolder()
        let temporary = try scratchFolder()
        try Data(repeating: 1, count: 1_000).write(to: cache.appendingPathComponent("pictures"))
        try Data(repeating: 2, count: 500).write(to: temporary.appendingPathComponent("leftover"))
        let (downloads, _) = shelf(desk, in: folder)
        downloads.kept = [cache]
        downloads.scratch = [temporary]
        var said: [Notice] = []
        downloads.announce = { said.append($0) }
        downloads.start(movieEntry)
        downloads.start(episodeEntry)
        await downloads.settle()
        await downloads.measure()
        let held = Int64(reel.utf8.count + "An episode.".utf8.count)
        XCTAssertEqual(downloads.usage, StorageUse(downloads: held, cache: 1_500, free: 64_000_000_000))

        var cleared = 0
        await downloads.clearCache(web: { cleared += 1 })
        XCTAssertEqual(cleared, 1)
        XCTAssertFalse(downloads.clearing)
        XCTAssertEqual(downloads.usage, StorageUse(downloads: held, cache: 1_000, free: 64_000_000_000))
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.appendingPathComponent("leftover").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
        XCTAssertNotNil(downloads.file(for: Selection(inception)), "Clearing the cache keeps every download.")
        XCTAssertEqual(downloads.entries.map(\.stage), [.done, .done])
        XCTAssertEqual(said.last, Notice(text: "Cache cleared."))

        await downloads.removeAll()
        XCTAssertTrue(downloads.entries.isEmpty)
        XCTAssertEqual(downloads.usage.downloads, 0)
        XCTAssertEqual(downloads.usage.cache, 1_000)
        XCTAssertEqual(said.last, Notice(text: "Removed all downloads from this iPhone."))
        XCTAssertTrue(Bytes.text(1_991_346_871).contains("GB"))
        XCTAssertEqual(DriveKey.file("tt0903747:2:3"), "tt0903747_2_3")
        XCTAssertNil(DriveKey.parts("tt0903747:0:1"))
        XCTAssertNil(DriveKey.parts("../tt0903747"))
    }

    #if DEBUG
    // The test film is made on the spot, then played from a file with nothing to reach.
    @MainActor
    func testDownloadedCopyPlaysFromThisPhoneWithNoNetwork() async throws {
        let clip = FixtureMedia.clip()
        XCTAssertGreaterThan(clip.count, 2_000)
        let file = try scratchFolder().appendingPathComponent("tt1375666.mp4")
        try clip.write(to: file)
        let asset = AVURLAsset(url: file)
        let length = try await asset.load(.duration).seconds
        XCTAssertGreaterThan(length, 5)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)

        let dead = StubTransport { _ in nil }
        let library = Library(defaults: nil, api: API(transport: dead, jar: MemoryJar()))
        let model = PlayerModel(item: Selection(inception), library: library,
                                store: WKWebsiteDataStore.nonPersistent(), simulated: true, local: file)
        await model.start()
        XCTAssertTrue(model.onDevice)
        XCTAssertTrue(model.status.hasPrefix("device "), model.status)
        let ready = await until(20) { model.duration > 5 }
        XCTAssertTrue(ready, model.status)
        XCTAssertTrue(model.status.hasPrefix("device "), model.status)
        let subject = model.reportSubject
        XCTAssertEqual(subject.context?.contains("copy=device"), true)
        XCTAssertEqual(subject.context?.contains(file.lastPathComponent), false)
        model.close()
        XCTAssertTrue(dead.log.isEmpty, "A download plays without asking the service for anything.")

        // With no download the same title goes to the service as before.
        let usual = PlayerModel(item: Selection(inception), library: library,
                                store: WKWebsiteDataStore.nonPersistent(), simulated: true)
        await usual.start()
        XCTAssertFalse(usual.onDevice)
        XCTAssertEqual(usual.status, "simulated playing")
        usual.close()
    }
    #endif
}

// Watch time, the choices that follow the account, new episodes, requests,
// sports and For You. Nothing here reaches the network.
final class FilmDeckSyncTests: XCTestCase {
    private let show = Film(imdb: "tt0903747", title: "Breaking Bad", year: 2008, kind: "tv")
    private let movie = Film(imdb: "tt1375666", title: "Inception", year: 2010, kind: "movie")
    private let now = 1_800_000_000_000.0

    @MainActor
    private func guest() throws -> (Library, UserDefaults, String) {
        let suite = "FilmDeckSyncTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let library = Library(defaults: defaults, api: API(transport: StubTransport { _ in nil }, jar: MemoryJar()))
        return (library, defaults, suite)
    }

    private func record(_ film: Film, season: Int = 1, episode: Int = 1, progress: Double? = nil,
                        elapsed: Double? = nil, length: Double? = nil, ts: Double) -> Record {
        var entry = Record(Selection(film, season: season, episode: episode))
        entry.ts = ts
        entry.progress = progress
        entry.elapsedSec = elapsed
        entry.durationSec = length
        return entry
    }

    // A calendar day in UTC, some days from the test's clock.
    private func day(_ offset: Double) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let date = Date(timeIntervalSince1970: now / 1000 + offset * 86_400)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func finishedShow() -> LibraryData {
        var library = LibraryData()
        library.history = [record(show, season: 2, episode: 3, progress: 1, elapsed: 2_800, length: 2_820,
                                  ts: now - NewEpisodes.day)]
        return library
    }

    private func airing(_ released: String?) -> [Season] {
        [Season(n: 1, eps: 7),
         Season(n: 2, episodes: [Episode(n: 3, released: day(-30)), Episode(n: 4, released: released), Episode(n: 5)])]
    }

    // MARK: Watched

    func testWatchedMeansPlayedToTheEndOrMarked() {
        XCTAssertTrue(record(movie, ts: 1).completed, "A mark with no position is watched.")
        XCTAssertFalse(record(movie, progress: 0.5, elapsed: 1_400, length: 2_800, ts: 1).completed)
        XCTAssertTrue(record(movie, progress: 0.95, elapsed: 2_660, length: 2_800, ts: 1).completed)
        XCTAssertTrue(record(movie, progress: 0.96, elapsed: 2_700, length: 2_800, ts: 1).completed)
        XCTAssertTrue(record(movie, progress: 0.6, elapsed: 1_700, length: 1_800, ts: 1).completed,
                      "Past half way with under two minutes left is watched.")
        XCTAssertFalse(record(movie, progress: 0, elapsed: 0, length: 0, ts: 1).completed,
                       "An episode queued and never started is not watched.")
    }

    @MainActor
    func testMarkingIsAllOrNothing() async throws {
        let (library, defaults, suite) = try guest()
        defer { defaults.removePersistentDomain(forName: suite) }
        let episodes = (1...101).map { Selection(show, season: 1, episode: $0) }
        let refused = await library.setWatched(episodes, true)
        XCTAssertEqual(refused, .tooMany)
        XCTAssertTrue(library.data.history.isEmpty, "A request that was too large marked something.")

        let marked = await library.setWatched(Array(episodes.prefix(Library.markLimit)), true)
        XCTAssertEqual(marked, .done)
        XCTAssertEqual(library.data.history.count, 100)
        XCTAssertTrue(library.watched(episodes[0]))
        XCTAssertTrue(library.watched(episodes[99]))
        XCTAssertFalse(library.watched(episodes[100]))
        let cleared = await library.setWatched([episodes[0]], false)
        XCTAssertEqual(cleared, .done)
        XCTAssertFalse(library.watched(episodes[0]))
        XCTAssertEqual(library.data.history.count, 99, "Clearing one mark dropped other records.")
    }

    @MainActor
    func testFullHistoryNeverDropsAnotherTitle() async throws {
        let (library, defaults, suite) = try guest()
        defer { defaults.removePersistentDomain(forName: suite) }
        var data = LibraryData()
        data.history = (0..<Stack.history.limit).map { index in
            record(Film(imdb: "tt" + String(format: "%07d", 2_000_000 + index), title: "Title \(index)", year: 2000,
                        kind: "movie"), ts: Double(10_000 - index))
        }
        library.storeGuest(data)
        let refused = await library.setWatched(Selection(movie), true)
        XCTAssertEqual(refused, .full)
        XCTAssertEqual(library.data.history, data.history, "A full history changed.")

        // The show's own oldest record makes the room, and nothing else goes.
        data.history[Stack.history.limit - 1] = record(show, season: 1, episode: 1, ts: 1)
        library.storeGuest(data)
        let marked = await library.setWatched(Selection(show, season: 1, episode: 2), true)
        XCTAssertEqual(marked, .done)
        XCTAssertEqual(library.data.history.count, Stack.history.limit)
        XCTAssertTrue(library.watched(Selection(show, season: 1, episode: 2)))
        XCTAssertFalse(library.data.history.contains { $0.id == Selection(show, season: 1, episode: 1).id })
        let others = library.data.history.filter { $0.imdb != self.show.imdb }.count
        XCTAssertEqual(others, Stack.history.limit - 1, "Another title's record was dropped.")
    }

    // MARK: Watch time

    func testTallyCountsOnlyWhatPlayed() {
        var tally = FilmDeck.Tally(floor: 0, cut: 15_000)
        tally.sample(at: 1_000, playing: true)
        tally.sample(at: 2_000, playing: true)
        tally.sample(at: 3_000, playing: true)
        XCTAssertEqual(tally.measured, 2_000)
        tally.sample(at: 4_000, playing: false)
        tally.sample(at: 60_000, playing: true)
        tally.sample(at: 61_000, playing: true)
        XCTAssertEqual(tally.measured, 3_000, "A pause was counted.")
        // Two looks far apart are not one stretch of watching.
        tally.sample(at: 70_000, playing: true)
        XCTAssertEqual(tally.measured, 3_000, "A gap was counted.")
        XCTAssertEqual(tally.take(), [[1_000, 3_000], [60_000, 61_000]])
        XCTAssertEqual(tally.take(), [], "The same time was handed out twice.")
    }

    func testTallyNeverHandsOutMoreThanOneReceiptHolds() {
        var tally = FilmDeck.Tally(floor: 0, cut: 15_000)
        var moment = 0
        while moment <= 100_000 {
            tally.sample(at: moment, playing: true)
            moment += 1_000
        }
        var last = 0
        var total = 0
        var rounds = 0
        while rounds < 20 {
            let spans = tally.take()
            if spans.isEmpty { break }
            XCTAssertLessThanOrEqual(spans.reduce(0) { $0 + $1[1] - $1[0] }, FilmDeck.Tally.most)
            for span in spans {
                XCTAssertGreaterThanOrEqual(span[0], last, "Stretches overlap.")
                XCTAssertGreaterThan(span[1], span[0])
                last = span[1]
                total += span[1] - span[0]
            }
            rounds += 1
        }
        XCTAssertEqual(total, 100_000, "Watched time was lost or made up.")
    }

    func testWatchBodiesAreExactlyWhatTheServiceTakes() throws {
        let media = WatchMedia(Selection(show, season: 2, episode: 3), group: "Shows")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(media)) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "series")
        XCTAssertEqual(object["imdb"] as? String, "tt0903747")
        XCTAssertEqual(object["season"] as? Int, 2)
        XCTAssertEqual(object["episode"] as? Int, 3)
        let live = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(WatchMedia(channel: "court-one")))
                                 as? [String: Any])
        XCTAssertEqual(live["type"] as? String, "live")
        XCTAssertEqual(live["channelId"] as? String, "court-one")
        XCTAssertNil(live["imdb"])
    }

    // MARK: Watch time against the service

    private let viewer = Account(id: "account-one", username: "mara")
    // Another title, for a second player.
    private let another = Film(imdb: "tt1160419", title: "Dune", year: 2021, kind: "movie")

    @MainActor
    private func watching(ahead lead: Int = 0) -> (WatchTime, WatchDesk, WatchHand, StubTransport) {
        let hand = WatchHand(lead: lead)
        let desk = WatchDesk(hand)
        let stub = StubTransport { desk.answer($0) }
        let watch = WatchTime(api: API(transport: stub, jar: MemoryJar()))
        watch.now = { hand.phone }
        watch.clock = { hand.instant }
        return (watch, desk, hand, stub)
    }

    // Lets everything the last look set off finish: a start, a send, and
    // whatever either of them led to.
    @MainActor
    private func quiet(_ watch: WatchTime, file: StaticString = #filePath, line: UInt = #line) async {
        var calm = 0
        for _ in 0..<5_000 {
            calm = watch.busy ? 0 : calm + 1
            if calm >= 3 { return }
            try? await Task.sleep(for: .milliseconds(1))
        }
        XCTFail("Watch time never came to rest: \(watch.words).", file: file, line: line)
    }

    // One look a second, the way a player looks at its picture.
    @MainActor
    private func look(_ meter: WatchMeter, _ watch: WatchTime, _ hand: WatchHand, _ seconds: Int,
                      playing: Bool = true, held: Bool = false) async {
        for _ in 0..<seconds {
            hand.pass(1)
            meter.sample(playing: playing, held: held)
            await quiet(watch)
        }
    }

    // The sign-in can arrive after a player has opened. The time played from
    // then on is counted, for that account and no other, and nothing before it.
    @MainActor
    func testAPlayerOpenedBeforeTheAccountIsKnownStillCounts() async {
        let (watch, desk, hand, stub) = watching()
        let meter = watch.meter(WatchMedia(Selection(movie), group: "movies"))
        await look(meter, watch, hand, 3)
        XCTAssertEqual(watch.starts, 0, "A guest opened a watch session.")
        XCTAssertTrue(stub.log.isEmpty, "A guest's watching reached the service.")

        watch.follow(viewer)
        await look(meter, watch, hand, 20)
        meter.finish()
        await quiet(watch)
        XCTAssertEqual(desk.sessions.count, 1)
        XCTAssertEqual(desk.total, 18_000, "Time played after the account arrived was lost or made up.")
        XCTAssertEqual(watch.credited, 18_000)
        XCTAssertEqual(watch.total, 18_000)
        XCTAssertEqual(watch.pending, 0)
        XCTAssertTrue(stub.log.allSatisfy { $0.header("X-FilmDeck-Account") == "account-one" })

        // The same player never counts for a second account.
        watch.follow(Account(id: "account-two", username: "kay"))
        await look(meter, watch, hand, 5)
        XCTAssertEqual(watch.starts, 1, "A player counted for an account it was not opened under.")
        XCTAssertFalse(stub.log.contains { $0.header("X-FilmDeck-Account") == "account-two" })
    }

    // The service can ask for the same receipt again. It is sent again, in
    // order, and nothing it measured is thrown away.
    @MainActor
    func testAReceiptTheServiceAsksForAgainIsSentAgainAndNotDropped() async {
        let (watch, desk, hand, _) = watching()
        let asked = Tally()
        desk.rule { call in
            guard call.method == "PUT" else { return .usual }
            switch asked.add() {
            case 1: return .answer(WatchDesk.refusal(408, "watch_request_timeout"))
            case 2: return .answer(WatchDesk.refusal(409, "watch_sequence"))
            default: return .usual
            }
        }
        watch.follow(viewer)
        let meter = watch.meter(WatchMedia(Selection(movie), group: "movies"))
        await look(meter, watch, hand, 17)
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(watch.pending, 15_000, "A receipt the service had not finished reading was dropped.")
        XCTAssertEqual(desk.total, 0)

        await look(meter, watch, hand, 3)
        meter.finish()
        await quiet(watch)
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(watch.pending, 18_000, "A receipt the service asked for again was dropped.")

        await watch.flush()
        XCTAssertEqual(desk.total, 18_000, "Watched time was lost or made up on the way.")
        XCTAssertEqual(watch.credited, 18_000)
        XCTAssertEqual(watch.pending, 0)
        XCTAssertEqual(desk.sessions.count, 1)
    }

    // An older session whose receipt cannot go through waits its turn. What
    // is playing now is sent past it, and the older time arrives when it can.
    @MainActor
    func testAStuckSessionNeverHoldsBackTheOnePlaying() async throws {
        let (watch, desk, hand, _) = watching()
        watch.follow(viewer)
        let one = watch.meter(WatchMedia(Selection(movie), group: "movies"))
        await look(one, watch, hand, 1)
        let old = try XCTUnwrap(desk.sessions.first)
        desk.rule { call in
            call.method == "PUT" && call.path.contains(old) ? .answer(WatchDesk.refusal(408, "watch_request_timeout"))
                                                           : .usual
        }
        await look(one, watch, hand, 16)
        one.finish()
        await quiet(watch)
        XCTAssertEqual(watch.pending, 15_000)
        XCTAssertEqual(desk.total, 0)

        let two = watch.meter(WatchMedia(Selection(another), group: "movies"))
        await look(two, watch, hand, 20)
        two.finish()
        await quiet(watch)
        XCTAssertEqual(desk.sessions.count, 2)
        XCTAssertEqual(desk.total, 18_000, "A session that could not be sent held back the one playing.")
        XCTAssertEqual(watch.credited, 18_000)
        XCTAssertEqual(watch.pending, 15_000, "The stuck session's time was thrown away.")

        desk.rule(nil)
        await watch.flush()
        XCTAssertEqual(desk.credited(old), 15_000)
        XCTAssertEqual(desk.total, 33_000)
        XCTAssertEqual(watch.pending, 0)
    }

    // When the account starts watching on another device, what this iPhone
    // measured until then is still sent. After that the other device has the
    // count until the viewer pauses and plays here.
    @MainActor
    func testTimeMeasuredBeforeAnotherDeviceTookTheCountIsStillSent() async {
        let (watch, desk, hand, stub) = watching()
        watch.follow(viewer)
        let meter = watch.meter(WatchMedia(Selection(movie), group: "movies"))
        await look(meter, watch, hand, 1)
        // Out of reach for a while: receipts wait on this iPhone.
        desk.rule { $0.method == "PUT" ? .unreachable : .usual }
        await look(meter, watch, hand, 34)
        XCTAssertEqual(watch.pending, 30_000)
        XCTAssertEqual(desk.total, 0)

        desk.takeOver()
        desk.rule(nil)
        await watch.flush()
        await quiet(watch)
        XCTAssertEqual(watch.standing, .elsewhere)
        XCTAssertEqual(watch.trouble, "Watch time is active on another device.")
        XCTAssertEqual(desk.total, 33_000, "Time measured before the other device started was thrown away.")
        XCTAssertEqual(watch.credited, 33_000)
        XCTAssertEqual(watch.pending, 0)

        // It goes on playing here, and the other device keeps the count.
        await look(meter, watch, hand, 10)
        XCTAssertEqual(watch.starts, 1, "Playing on took the count from the other device without being asked.")
        XCTAssertEqual(desk.total, 33_000)

        // The viewer pauses and plays here.
        await look(meter, watch, hand, 1, playing: false, held: true)
        await look(meter, watch, hand, 5)
        XCTAssertEqual(watch.starts, 2)
        XCTAssertEqual(watch.standing, .counting)
        let starts = stub.sent("POST", WatchDesk.starts)
        XCTAssertEqual(starts.count, 2)
        XCTAssertNil(starts.last?.json["previousSessionId"], "A start the viewer made named an earlier session.")
        meter.finish()
        await quiet(watch)
        XCTAssertEqual(desk.total, 36_000)
    }

    // A session that runs its whole length while playing carries on in a new
    // one that names it. If another device started meanwhile, the service
    // refuses that, and this iPhone waits for the viewer to play here.
    @MainActor
    func testASessionThatRunsItsLengthCarriesOnAndNeverTakesTheCountBack() async throws {
        let (watch, desk, hand, stub) = watching()
        desk.length(60_000)
        watch.follow(viewer)
        let meter = watch.meter(WatchMedia(Selection(show, season: 2, episode: 3), group: "shows"))
        await look(meter, watch, hand, 59)
        let first = try XCTUnwrap(desk.sessions.first)
        XCTAssertEqual(desk.sessions.count, 1)
        XCTAssertEqual(desk.credited(first), 56_000, "Time at the end of a session was lost or made up.")

        await look(meter, watch, hand, 1)
        var starts = stub.sent("POST", WatchDesk.starts)
        XCTAssertEqual(starts.count, 2)
        XCTAssertNil(starts[0].json["previousSessionId"], "A start the viewer made named an earlier session.")
        XCTAssertEqual(starts[1].json["previousSessionId"] as? String, first)
        XCTAssertEqual(watch.standing, .counting)
        let second = try XCTUnwrap(desk.sessions.last)

        // Receipts cannot get out, so nothing tells this iPhone that another
        // device started. Its session still runs out.
        desk.rule { $0.method == "PUT" ? .unreachable : .usual }
        await look(meter, watch, hand, 30)
        desk.takeOver()
        await look(meter, watch, hand, 29)
        starts = stub.sent("POST", WatchDesk.starts)
        XCTAssertEqual(starts.count, 3)
        XCTAssertEqual(starts[2].json["previousSessionId"] as? String, second)
        XCTAssertEqual(desk.sessions.count, 2, "A session carried on over a newer start on another device.")
        XCTAssertEqual(watch.standing, .elsewhere)

        await look(meter, watch, hand, 10)
        XCTAssertEqual(stub.sent("POST", WatchDesk.starts).count, 3, "The count was asked for again without the viewer.")

        await look(meter, watch, hand, 1, playing: false, held: true)
        await look(meter, watch, hand, 2)
        starts = stub.sent("POST", WatchDesk.starts)
        XCTAssertEqual(starts.count, 4)
        XCTAssertNil(starts[3].json["previousSessionId"], "A start the viewer made named an earlier session.")
        XCTAssertEqual(watch.standing, .counting)
    }

    // The service takes a start only near its own time. An iPhone whose clock
    // is wrong learns the service's from the refusal and starts again by it.
    @MainActor
    func testAnIPhoneWithTheWrongTimeStillStartsCounting() async throws {
        let (watch, desk, hand, stub) = watching(ahead: -1_800_000)
        watch.follow(viewer)
        let meter = watch.meter(WatchMedia(Selection(movie), group: "movies"))
        await look(meter, watch, hand, 1)
        XCTAssertTrue(desk.sessions.isEmpty)
        XCTAssertEqual(stub.sent("POST", WatchDesk.starts).count, 1)

        await look(meter, watch, hand, 2)
        let starts = stub.sent("POST", WatchDesk.starts)
        XCTAssertEqual(starts.count, 2)
        let sent = try XCTUnwrap(starts[1].json["startedAt"] as? Int)
        XCTAssertLessThanOrEqual(abs(sent - hand.service), 1_000, "The second start did not go by the service's clock.")
        XCTAssertEqual(watch.standing, .counting)

        await look(meter, watch, hand, 18)
        meter.finish()
        await quiet(watch)
        XCTAssertEqual(desk.total, 17_000)
        XCTAssertEqual(watch.pending, 0)
    }

    // A start the service could not take for a reason that is not the title
    // is asked for again later. The player is not written off.
    @MainActor
    func testAStartTheServiceCouldNotTakeIsAskedForAgain() async {
        let (watch, desk, hand, _) = watching()
        let asked = Tally()
        desk.rule { call in
            guard call.method == "POST", asked.add() == 1 else { return .usual }
            return .answer(WatchDesk.refusal(408, "watch_request_timeout"))
        }
        watch.follow(viewer)
        let meter = watch.meter(WatchMedia(Selection(movie), group: "movies"))
        await look(meter, watch, hand, 1)
        XCTAssertEqual(watch.standing, .waiting)
        XCTAssertNil(watch.trouble)

        await look(meter, watch, hand, 19)
        XCTAssertEqual(watch.starts, 1, "A start was asked for again too soon.")
        await look(meter, watch, hand, 1)
        XCTAssertEqual(watch.starts, 2)
        XCTAssertEqual(watch.standing, .counting)

        await look(meter, watch, hand, 5)
        meter.finish()
        await quiet(watch)
        // Only what played after the service opened the session is counted.
        XCTAssertEqual(desk.total, 4_000)
        XCTAssertEqual(watch.pending, 0)
    }

    // A second player that is not playing, such as one still loading, never
    // ends the session of the one that is.
    @MainActor
    func testAPlayerThatIsNotPlayingNeverTakesTheCount() async {
        let (watch, desk, hand, _) = watching()
        watch.follow(viewer)
        let one = watch.meter(WatchMedia(Selection(movie), group: "movies"))
        let two = watch.meter(WatchMedia(Selection(another), group: "movies"))
        await look(one, watch, hand, 5)
        two.sample(playing: false)
        await quiet(watch)
        await look(one, watch, hand, 5)
        one.finish()
        await quiet(watch)
        XCTAssertEqual(watch.starts, 1, "A player that was not playing took the count.")
        XCTAssertEqual(desk.sessions.count, 1)
        XCTAssertEqual(desk.total, 8_000)
    }

    // MARK: Loserboard

    func testSharedHistorySaysWhereATitleWasLeftAndNeverMakesItUp() throws {
        func read(_ json: String) throws -> BoardRecord {
            try JSONDecoder().decode(BoardRecord.self, from: Data(json.utf8))
        }
        let part = try read(#"{"imdb":"tt1375666","kind":"movie","title":"Inception","year":"2010","ts":5,"status":"in_progress","elapsedSec":4440,"durationSec":8880,"progress":0.5}"#)
        XCTAssertTrue(part.position.hasPrefix("Stopped at "), part.position)
        XCTAssertTrue(part.position.hasSuffix("50%"), part.position)
        let share = try read(#"{"imdb":"tt1375666","kind":"movie","title":"Inception","ts":5,"status":"in_progress","progress":0.5}"#)
        XCTAssertEqual(share.position, "50% watched")
        let done = try read(#"{"imdb":"tt1375666","kind":"movie","title":"Inception","ts":5,"status":"finished","progress":1}"#)
        XCTAssertEqual(done.position, "Finished")
        // No state and no position: it was watched, and nothing says how far.
        let mark = try read(#"{"imdb":"tt0903747","kind":"tv","title":"Breaking Bad","season":2,"episode":3,"ts":5}"#)
        XCTAssertEqual(mark.position, "Watched")
        XCTAssertNil(mark.share)
        XCTAssertEqual(mark.mediaKey, "tt0903747|tv|S2E3")
        let odd = try read(#"{"imdb":"tt0903747","kind":"tv","title":"Breaking Bad","ts":5,"status":"surprise","elapsedSec":-4}"#)
        XCTAssertEqual(odd.position, "Watched", "An unknown state was read as finished.")
    }

    // Watch time reads down to the second, in the same words as the site, so
    // a count that has grown is seen to have grown.
    func testWatchTimeIsShownToTheSecond() {
        XCTAssertEqual(BoardWords.time(0), "0s")
        XCTAssertEqual(BoardWords.time(42_999), "42s")
        XCTAssertEqual(BoardWords.time(1_062_000), "17m 42s")
        XCTAssertEqual(BoardWords.time(3_600_000), "1h 0m 0s")
        XCTAssertEqual(BoardWords.time(11_142_000), "3h 5m 42s")
        XCTAssertEqual(BoardWords.time(-5_000), "0s")
        XCTAssertNotEqual(BoardWords.time(1_062_000), BoardWords.time(1_063_000))
    }

    // A later look at a shared history keeps rows read further down only
    // while its first page is exactly what it was. A title whose place or
    // progress changed, a list that changed, and a history made private all
    // leave nothing of the older list showing.
    func testALaterLookNeverKeepsOlderHistoryBesideANewerList() throws {
        func record(_ imdb: String, elapsed: Int) -> String {
            #"{"mediaKey":"\#(imdb)|movie","imdb":"\#(imdb)","kind":"movie","title":"Title \#(imdb)","ts":5,"#
                + #""status":"in_progress","elapsedSec":\#(elapsed),"durationSec":6000,"progress":0.5}"#
        }
        func profile(_ rows: [String]?, next: String?) throws -> BoardProfile {
            let history = rows.map { #","history":["# + $0.joined(separator: ",") + "]" } ?? ""
            let cursor = next.map { #","nextHistoryCursor":""# + $0 + "\"" } ?? ""
            let json = #"{"ok":true,"username":"kay","totalMs":9000,"groups":[],"categories":[],"#
                + #""historyShared":\#(rows != nil)\#(history)\#(cursor)}"#
            return try JSONDecoder().decode(BoardProfile.self, from: Data(json.utf8))
        }
        let first = try profile([record("tt0000001", elapsed: 600), record("tt0000002", elapsed: 900)], next: "50")
        let head = try XCTUnwrap(first.history)
        let deeper = try XCTUnwrap(try profile([record("tt0000003", elapsed: 30)], next: nil).history)
        let was = Board.Shown(history: head + deeper, cursor: nil, head: head, first: "50")

        // Nothing changed: what was read further down still belongs to the list.
        XCTAssertEqual(Board.shown(after: first, was: was), was)

        // The first page ends where it did, but one title on it moved on.
        let moved = try profile([record("tt0000001", elapsed: 1_200), record("tt0000002", elapsed: 900)], next: "50")
        let after = Board.shown(after: moved, was: was)
        XCTAssertEqual(after.history, moved.history, "An older first page was kept.")
        XCTAssertEqual(after.history.first?.elapsedSec, 1_200)
        XCTAssertFalse(after.history.contains { $0.imdb == "tt0000003" }, "Older rows stayed beside a newer list.")
        XCTAssertEqual(after.cursor, "50")
        XCTAssertEqual(after.head, moved.history)

        // The list changed, so its first page ends somewhere else.
        let other = try profile([record("tt0000002", elapsed: 900)], next: "51")
        XCTAssertEqual(Board.shown(after: other, was: was).history, other.history)
        XCTAssertEqual(Board.shown(after: other, was: was).first, "51")

        // A history with one page is always the service's newest.
        let short = try profile([record("tt0000002", elapsed: 950)], next: nil)
        XCTAssertEqual(Board.shown(after: short, was: was).history, short.history)
        XCTAssertNil(Board.shown(after: short, was: was).cursor)

        // Made private: nothing of it stays, whatever was showing.
        let hidden = try profile(nil, next: nil)
        XCTAssertEqual(Board.shown(after: hidden, was: was), Board.Shown())

        // After a look that failed nothing is showing, and the next look
        // that works shows the current first page.
        XCTAssertEqual(Board.shown(after: first, was: Board.Shown()).history, head)
        XCTAssertEqual(Board.shown(after: first, was: Board.Shown()).cursor, "50")
    }

    // A look at the list while it is showing reads every page that was
    // showing again. Each row is the service's newest, and the request still
    // carries no session.
    @MainActor
    func testALookAtTheLoserboardTakesEveryRowFromTheService() async throws {
        func page(_ rows: [(String, Int)], next: String?) -> String {
            let users = rows.map { #"{"username":"\#($0.0)","totalMs":\#($0.1)}"# }.joined(separator: ",")
            let cursor = next.map { "\"" + $0 + "\"" } ?? "null"
            return #"{"ok":true,"users":[\#(users)],"nextCursor":\#(cursor)}"#
        }
        let top = (1...25).map { (String(format: "viewer%02d", $0), 9_000_000 - $0 * 1_000) }
        // The second page meets one account again, with a newer total.
        let rest = [("mara", 61_000), ("late_one", 59_000), ("viewer03", 58_000)]
        let head = page(top, next: "next-1")
        let tail = page(rest, next: nil)
        let stub = StubTransport { call in
            guard call.method == "GET", call.path == "/api/v1/loserboard" else { return nil }
            switch call.query {
            case "limit=25": return StubTransport.Answer(json: head)
            case "limit=25&cursor=next-1": return StubTransport.Answer(json: tail)
            default: return StubTransport.Answer(status: 400, json: "{}")
            }
        }
        let api = API(transport: stub, jar: MemoryJar())

        let board = try await Board.standings(api, showing: 27)
        XCTAssertEqual(stub.log.map(\.query), ["limit=25", "limit=25&cursor=next-1"])
        XCTAssertEqual(board.users.count, 27)
        XCTAssertEqual(board.users.first { $0.id == "mara" }?.totalMs, 61_000)
        XCTAssertEqual(board.users.first { $0.id == "viewer03" }?.totalMs, 58_000, "An older total was kept.")
        XCTAssertNil(board.nextCursor)
        XCTAssertTrue(stub.log.allSatisfy { $0.header("Cookie") == nil && $0.header("X-FilmDeck-Account") == nil },
                      "A public request carried the session.")

        // A shorter list reads only what was showing, and says there is more.
        let short = try await Board.standings(api, showing: 10)
        XCTAssertEqual(stub.log.count, 3)
        XCTAssertEqual(short.users.count, 25)
        XCTAssertEqual(short.nextCursor, "next-1")
    }

    @MainActor
    func testBoardRequestsCarryNoSessionOrAccount() throws {
        let request = try Board.request("loserboard?limit=25")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-FilmDeck-Account"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-FilmDeck-Client"), "web-v1")
        XCTAssertEqual(request.httpMethod ?? "GET", "GET")
    }

    // MARK: Choices that follow the account

    func testChoiceChangeCarriesOnlyWhatChanged() throws {
        let change = LibraryChange(preference: Preference(ts: 10, captions: "off", captionsAt: 10), key: "tt1375666")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(change)) as? [String: Any])
        XCTAssertEqual(object["collection"] as? String, "preferences")
        XCTAssertEqual(object["key"] as? String, "tt1375666")
        let entry = try XCTUnwrap(object["entry"] as? [String: Any])
        XCTAssertEqual(Set(entry.keys), ["ts", "captions", "captionsAt"])

        var data = LibraryData()
        data.apply(LibraryChange(preference: Preference(ts: 20, captions: "en", captionsAt: 20), key: "tt1375666"))
        data.apply(LibraryChange(preference: Preference(ts: 10, captions: "off", captionsAt: 10), key: "tt1375666"))
        XCTAssertEqual(data.preferences["tt1375666"]?.captions, "en", "An older choice replaced a newer one.")
        data.apply(LibraryChange(preference: Preference(ts: 30, alert: "S2E4", alertAt: 30), key: "tt1375666"))
        XCTAssertEqual(data.preferences["tt1375666"]?.captions, "en", "Another part of the choice was lost.")
        XCTAssertEqual(data.preferences["tt1375666"]?.alert, "S2E4")
        let copy = try JSONDecoder().decode(LibraryData.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(copy.preferences, data.preferences)
    }

    @MainActor
    func testCaptionAudioAndEditionChoicesDecideHowATitleStarts() async throws {
        let (library, defaults, suite) = try guest()
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(library.captionChoice(for: movie))
        XCTAssertNil(library.audioChoice(for: movie))
        await library.choseCaptions("en", for: movie)
        XCTAssertEqual(library.captionChoice(for: movie), "en")
        XCTAssertEqual(library.captionChoice(for: show), "en", "The choice did not become the default.")
        await library.choseCaptions("off", for: show)
        XCTAssertEqual(library.captionChoice(for: show), "off")
        XCTAssertEqual(library.captionChoice(for: movie), "en", "A title forgot its own choice.")
        XCTAssertEqual(library.captionChoice, "off")

        await library.choseAudio("en")
        XCTAssertEqual(library.audioChoice(for: movie), "en")
        XCTAssertEqual(library.captionChoice, "off", "Picking a language changed the captions.")
        await library.choseAudio("fr")
        XCTAssertEqual(library.audioChoice(for: movie), "en", "A value the service does not take was saved.")

        // An edition chosen on the site decides the language here too.
        var data = library.guestData
        data.preferences[show.imdb] = Preference(ts: 5, edition: "sub", editionAt: 5)
        library.storeGuest(data)
        XCTAssertNil(library.audioChoice(for: show), "A subbed edition asked for English audio.")
        XCTAssertEqual(library.captionChoice(for: show), "en", "A subbed edition started without captions.")
        data.preferences[show.imdb] = Preference(ts: 6, edition: "dub", editionAt: 6)
        library.storeGuest(data)
        XCTAssertEqual(library.audioChoice(for: show), "en")
        await library.choseAudio("")
        XCTAssertNil(library.audioChoice(for: movie))
        XCTAssertEqual(library.audioChoice(for: show), "en", "The title's edition stopped deciding.")
    }

    func testDirectRequestCarriesTheAccountsLanguageChoices() throws {
        let plain = try XCTUnwrap(Playback.direct(Selection(movie), token: "tok"))
        XCTAssertFalse(plain.absoluteString.contains("fd-audio"))
        XCTAssertFalse(plain.absoluteString.contains("fd-caption"))
        let chosen = try XCTUnwrap(Playback.direct(Selection(movie), token: "tok", audio: "en", caption: "off"))
        let items = URLComponents(url: chosen, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "fd-audio" }?.value, "en")
        XCTAssertEqual(items.first { $0.name == "fd-caption" }?.value, "off")
        let odd = try XCTUnwrap(Playback.direct(Selection(movie), token: "tok", audio: "en&x=1", caption: "a b"))
        XCTAssertFalse(odd.absoluteString.contains("fd-audio"))
        XCTAssertFalse(odd.absoluteString.contains("fd-caption"))
    }

    // MARK: New episodes

    func testOnlyARecentSingleFinishAsksAboutANewEpisode() {
        let library = finishedShow()
        XCTAssertEqual(NewEpisodes.candidates(library, now: now).map(\.id), [Selection(show, season: 2, episode: 3).id])
        XCTAssertTrue(NewEpisodes.candidates(library, now: now, checks: [show.imdb: now - 1_000]).isEmpty,
                      "A show checked a moment ago was asked about again.")

        var showing = library
        showing.continueWatching = [record(show, season: 2, episode: 4, progress: 0.3, elapsed: 800, length: 2_800, ts: now)]
        XCTAssertTrue(NewEpisodes.candidates(showing, now: now).isEmpty, "A show already in Continue Watching was asked about.")

        var bulk = library
        bulk.history.append(record(show, season: 2, episode: 2, ts: now - NewEpisodes.day + 400))
        XCTAssertTrue(NewEpisodes.candidates(bulk, now: now).isEmpty, "Episodes marked together counted as a finish.")

        var old = LibraryData()
        old.history = [record(show, season: 2, episode: 3, progress: 1, ts: now - 121 * NewEpisodes.day)]
        XCTAssertTrue(NewEpisodes.candidates(old, now: now).isEmpty, "A show finished long ago was asked about.")

        var alerted = library
        alerted.preferences[show.imdb] = Preference(ts: Int(now), alert: "S2E4", alertAt: Int(now))
        XCTAssertTrue(NewEpisodes.candidates(alerted, now: now).isEmpty, "The same finish was alerted twice.")

        var partial = LibraryData()
        partial.history = [record(show, season: 2, episode: 3, progress: 0.4, elapsed: 1_100, length: 2_820, ts: now - 1_000)]
        XCTAssertTrue(NewEpisodes.candidates(partial, now: now).isEmpty, "An episode left half way counted as finished.")

        var film = LibraryData()
        film.history = [record(movie, progress: 1, ts: now - 1_000)]
        XCTAssertTrue(NewEpisodes.candidates(film, now: now).isEmpty)
    }

    func testOnlyAnEpisodeThatAiredSinceTheFinishIsAnnounced() throws {
        let library = finishedShow()
        let frontier = try XCTUnwrap(NewEpisodes.frontiers(library.history)[show.imdb])
        let found = NewEpisodes.target(frontier, seasons: airing(day(0)), library: library, now: now)
        XCTAssertEqual(found?.id, Selection(show, season: 2, episode: 4).id)
        XCTAssertNil(NewEpisodes.target(frontier, seasons: airing(day(2)), library: library, now: now), "A future episode.")
        XCTAssertNil(NewEpisodes.target(frontier, seasons: airing(nil), library: library, now: now), "No air date.")
        XCTAssertNil(NewEpisodes.target(frontier, seasons: airing(day(-30)), library: library, now: now),
                     "An episode that was already out when the last one was finished.")
        XCTAssertNil(NewEpisodes.target(frontier, seasons: airing("soon"), library: library, now: now))

        var seen = library
        seen.history.append(record(show, season: 2, episode: 4, progress: 0.2, elapsed: 500, length: 2_800, ts: now - 3 * NewEpisodes.day))
        XCTAssertNil(NewEpisodes.target(frontier, seasons: airing(day(0)), library: seen, now: now), "An episode already in history.")

        let seasons = [Season(n: 0, eps: 2), Season(n: 1, eps: 7), Season(n: 2, episodes: [Episode(n: 1), Episode(n: 2)])]
        XCTAssertEqual(NewEpisodes.next(seasons, season: 1, episode: 3).map { [$0.season, $0.episode] }, [1, 4])
        XCTAssertEqual(NewEpisodes.next(seasons, season: 1, episode: 7).map { [$0.season, $0.episode] }, [2, 1])
        XCTAssertNil(NewEpisodes.next(seasons, season: 2, episode: 2))
        XCTAssertNil(NewEpisodes.next(seasons, season: 5, episode: 1))

        let changes = NewEpisodes.raise(Selection(show, season: 2, episode: 4), poster: nil, now: now)
        XCTAssertEqual(changes.count, 2)
        XCTAssertEqual(changes[0].collection, .continueWatching)
        XCTAssertEqual(changes[0].entry?.elapsedSec, 0)
        XCTAssertEqual(changes[0].entry?.progress, 0)
        XCTAssertEqual(changes[0].entry?.posAt, 0)
        XCTAssertEqual(changes[1].key, show.imdb)
        XCTAssertEqual(changes[1].preference?.alert, "S2E4")
        XCTAssertEqual(changes[1].preference?.alertAt, Int(now))
    }

    @MainActor
    func testNewEpisodeIsRaisedOnceAndStaysDismissed() async throws {
        let (library, defaults, suite) = try guest()
        defer { defaults.removePersistentDomain(forName: suite) }
        library.storeGuest(finishedShow())
        let seasons = airing(day(0))
        let clock = now
        var asked = 0
        await library.checkNewEpisodes(now: { clock }) { _ in
            asked += 1
            return seasons
        }
        XCTAssertEqual(asked, 1)
        let card = try XCTUnwrap(library.data.continueWatching.first)
        XCTAssertEqual(card.id, Selection(show, season: 2, episode: 4).id)
        XCTAssertTrue(library.fresh(card), "The card does not read as a new episode.")
        XCTAssertFalse(card.completed)
        XCTAssertEqual(library.data.preferences[show.imdb]?.alert, "S2E4")
        XCTAssertEqual(ContinueCard.caption(card, label: "S2 E4", fresh: true), "S2 E4 \u{00B7} New episode")

        await library.checkNewEpisodes(now: { clock }) { _ in
            asked += 1
            return seasons
        }
        XCTAssertEqual(asked, 1, "The show was asked about again at once.")

        // Removing the card dismisses the alert for this finish.
        await library.stopWatching(show)
        XCTAssertTrue(library.data.continueWatching.isEmpty)
        defaults.removeObject(forKey: "episodeChecks.guest")
        await library.checkNewEpisodes(now: { clock + 13 * 3_600_000 }) { _ in
            asked += 1
            return seasons
        }
        XCTAssertTrue(library.data.continueWatching.isEmpty, "A dismissed alert came back.")
        XCTAssertEqual(asked, 1)
    }

    // MARK: Requests, sports and For You

    func testTitleRequestSendsOnlyWhatItSays() throws {
        var wanted = TitleRequest(title: "  Heat  ", year: "1995", kind: "movie", details: " Michael Mann ")
        XCTAssertNil(wanted.problem)
        let fields = wanted.fields(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(Set(fields.keys), ["type", "title", "year", "kind", "details", "ua", "ts"])
        XCTAssertEqual(fields["type"] as? String, "request")
        XCTAssertEqual(fields["title"] as? String, "Heat")
        XCTAssertEqual(fields["year"] as? Int, 1995)
        XCTAssertEqual(fields["details"] as? String, "Michael Mann")
        let request = try Reports.request(fields: fields)
        XCTAssertEqual(request.url?.path, "/report")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-FilmDeck-Account"))

        wanted.year = ""
        XCTAssertNil(wanted.problem)
        XCTAssertTrue(wanted.fields()["year"] is NSNull)
        wanted.year = "95"
        XCTAssertNotNil(wanted.problem)
        wanted.year = "1995"
        wanted.kind = "game"
        XCTAssertEqual(wanted.fields()["kind"] as? String, "movie")
        wanted.title = "   "
        XCTAssertEqual(wanted.problem, "Enter the title you are looking for.")
    }

    func testSportsAreSplitIntoLiveNextAndFinals() throws {
        let json = #"""
        {"stale":false,"generatedAt":1766000400000,
         "leagues":[{"id":"nfl","name":"NFL"},{"id":"mlb","available":false}],
         "games":[
          {"id":"nba-1","league":"nba","detail":"Q3","state":"in","start":30,"broadcasts":["Court One"],"home":{"short":"A"},"away":{"short":"B"}},
          {"id":"nfl-1","league":"nfl","detail":"Final","state":"post","start":10,"home":{"short":"C","score":"27","winner":true},"away":{"short":"D","score":"24"}},
          {"id":"nfl-3","league":"nfl","detail":"Final","state":"post","start":20,"home":{"short":"C"},"away":{"short":"D"}},
          {"id":"nfl-2","league":"nfl","detail":"","state":"pre","start":90,"broadcasts":[],"home":{"short":"E"},"away":{"short":"F"}},
          {"id":"nhl-1","league":"nhl","detail":"","state":"pre","start":50,"home":{"short":"G"},"away":{"short":"H"}}
         ]}
        """#
        let scores = try JSONDecoder().decode(Scores.self, from: Data(json.utf8))
        XCTAssertEqual(scores.choices, ["nfl", "mlb", "nba", "nhl"])
        let all = scores.buckets("all")
        XCTAssertEqual(all.map(\.id), ["live", "upcoming", "final"])
        XCTAssertEqual(all[0].games.map(\.id), ["nba-1"])
        XCTAssertEqual(all[1].games.map(\.id), ["nhl-1", "nfl-2"], "Up next is not the soonest first.")
        XCTAssertEqual(all[2].games.map(\.id), ["nfl-3", "nfl-1"], "Finals are not the latest first.")
        XCTAssertEqual(all[0].heading, "Live now \u{00B7} 1")
        XCTAssertEqual(scores.status("all", stamp: "6:00 PM"), "5 games \u{00B7} updated 6:00 PM")
        XCTAssertEqual(scores.status("nhl", stamp: nil), "1 game")
        XCTAssertTrue(scores.buckets("mlb").allSatisfy { $0.games.isEmpty })
        XCTAssertEqual(scores.empty("mlb").title, "Nothing scheduled for MLB right now")
        XCTAssertEqual(scores.empty("mlb").detail, "The schedule for this league did not answer.")
        XCTAssertEqual(scores.games[0].channel, "Court One")
        XCTAssertNil(scores.games[3].channel)
        XCTAssertEqual(Scores.name("nba"), "NBA")
    }

    func testForYouNeverPadsFromTheCharts() {
        func film(_ id: Int, _ genres: [String]) -> Film {
            Film(imdb: "tt" + String(format: "%07d", id), title: "Title \(id)", year: 2020, kind: "movie",
                 genres: genres, rating: 7.5)
        }
        let chart = [film(1, ["Comedy"]), film(2, ["Horror"]), film(3, ["Comedy"]), film(4, ["Horror", "Thriller"]),
                     film(5, ["Romance"])]
        let seed = TasteSeed(imdb: "tt0000099", weight: 1, stamp: 0,
                             traits: Traits(genres: ["horror"], group: "movies", series: false, year: 2019))
        let date = Date(timeIntervalSince1970: now / 1000)
        let mine = Taste.picks(chart: chart, group: "movies", seeds: [seed], seats: 5, fill: false, now: date)
        XCTAssertEqual(Set(mine.map(\.imdb)), ["tt0000002", "tt0000004"], "For You holds a title taste did not choose.")
        let padded = Taste.picks(chart: chart, group: "movies", seeds: [seed], seats: 5, now: date)
        XCTAssertEqual(padded.count, 5)
        XCTAssertEqual(Array(padded.prefix(2).map(\.imdb)).sorted(), ["tt0000002", "tt0000004"])
    }

    // MARK: A mark that did not reach the account

    @MainActor
    func testAMarkThatDoesNotReachTheAccountMarksNothing() async throws {
        let service = FakeService()
        let stub = StubTransport { service.answer($0) }
        let library = Library(defaults: nil, api: API(transport: stub, jar: MemoryJar()))
        try await library.signIn(username: "mara", password: "pass1234")
        let episodes = (1...3).map { Selection(show, season: 1, episode: $0) }
        service.patchStatus = 503
        let failed = await library.setWatched(episodes, true)
        XCTAssertEqual(failed, .failed, "A mark the account refused was reported as done.")
        XCTAssertFalse(episodes.contains { library.watched($0) }, "A refused mark shows as watched.")
        XCTAssertTrue(service.library.history.isEmpty)
        XCTAssertNotNil(library.account, "A refused mark ended the session.")

        service.patchStatus = 200
        let before = stub.sent("PATCH", "/api/v1/library").count
        let marked = await library.setWatched(episodes, true)
        XCTAssertEqual(marked, .done)
        XCTAssertEqual(service.library.history.count, 3, "The account did not get every episode of one mark.")
        XCTAssertEqual(stub.sent("PATCH", "/api/v1/library").count, before + 1, "One mark was not sent as one change.")
        XCTAssertTrue(episodes.allSatisfy { library.watched($0) })
    }

    // MARK: Editions

    @MainActor
    func testEditionIsKeptForItsTitleAndSentWithItsOwnTime() async throws {
        let service = FakeService()
        let stub = StubTransport { service.answer($0) }
        let library = Library(defaults: nil, api: API(transport: stub, jar: MemoryJar()))
        try await library.signIn(username: "mara", password: "pass1234")
        XCTAssertNil(library.editionChoice(for: show))
        await library.choseEdition("dub", for: show)
        XCTAssertEqual(library.editionChoice(for: show), "dub")
        XCTAssertNil(library.editionChoice(for: movie), "Another title took the edition.")
        XCTAssertEqual(library.audioChoice(for: show), "en")
        let sent = try XCTUnwrap(stub.sent("PATCH", "/api/v1/library").last)
        let change = try XCTUnwrap((sent.json["changes"] as? [[String: Any]])?.first)
        XCTAssertEqual(change["collection"] as? String, "preferences")
        XCTAssertEqual(change["key"] as? String, show.imdb)
        let entry = try XCTUnwrap(change["entry"] as? [String: Any])
        XCTAssertEqual(Set(entry.keys), ["ts", "edition", "editionAt"], "An edition change carried other fields.")
        XCTAssertEqual(entry["edition"] as? String, "dub")
        XCTAssertEqual(service.library.preferences[show.imdb]?.edition, "dub")

        let before = stub.sent("PATCH", "/api/v1/library").count
        await library.choseEdition("dub", for: show)
        XCTAssertEqual(stub.sent("PATCH", "/api/v1/library").count, before, "The same edition was sent twice.")
        await library.choseEdition("original", for: show)
        XCTAssertEqual(library.editionChoice(for: show), "dub", "A value the service does not take was saved.")
        await library.choseEdition("sub", for: show)
        XCTAssertEqual(library.editionChoice(for: show), "sub")
        XCTAssertNil(library.audioChoice(for: show))
        XCTAssertEqual(library.captionChoice(for: show), "en")
        let first = try XCTUnwrap(entry["editionAt"] as? Int)
        XCTAssertGreaterThan(service.library.preferences[show.imdb]?.editionAt ?? 0, first, "A newer edition kept an older time.")
    }

    // MARK: Trailers

    func testATrailerIsOnlyTheAddressTheServicePromises() {
        XCTAssertEqual(Trailer.link("https://www.youtube.com/embed/abcDEF_-123")?.absoluteString,
                       "https://www.youtube.com/watch?v=abcDEF_-123")
        let refused: [String?] = [
            nil, "", "https://www.youtube.com/embed/abc", "https://www.youtube.com/embed/abcdefgh?autoplay=1",
            "https://www.youtube.com/embed/abcdefgh/extra", "http://www.youtube.com/embed/abcdefgh",
            "https://youtube.com/embed/abcdefgh", "https://www.youtube.com.evil.example/embed/abcdefgh",
            "https://evil.example/?u=https://www.youtube.com/embed/abcdefgh", "https://www.youtube.com/watch?v=abcdefgh",
            "https://www.youtube.com/embed/abcdefgh\n", "javascript:alert(1)", "https://www.youtube.com/embed/abc defgh",
            "https://user@www.youtube.com/embed/abcdefgh", "https://www.youtube.com/embed/" + String(repeating: "a", count: 21)
        ]
        for text in refused {
            XCTAssertNil(Trailer.link(text), "Took \(text ?? "nothing") for a trailer.")
        }
    }

    // MARK: Contact

    func testContactAddressIsReadOnlyFromTheContactPartOfThePage() {
        let page = """
        <section data-legal-pane="about"><a href="mailto:wrong@filmdeck.example">x</a></section>
        <section class="p" data-legal-pane="contact" hidden><p>Write to
        <a href="mailto:hello@filmdeck.example">hello@filmdeck.example</a>.</p></section>
        <section data-legal-pane="dmca"><a href="mailto:other@filmdeck.example">y</a></section>
        """
        XCTAssertEqual(SiteContact.address(in: page), "hello@filmdeck.example")
        XCTAssertNil(SiteContact.address(in: "<section data-legal-pane=\"contact\"><p>No address.</p></section>"
                                         + "<section><a href=\"mailto:late@filmdeck.example\">z</a></section>"),
                     "An address from another part of the page was used.")
        XCTAssertNil(SiteContact.address(in: "<a href=\"mailto:loose@filmdeck.example\">z</a>"))
        XCTAssertNil(SiteContact.address(in: "<section data-legal-pane=\"contact\">"
                                         + "<a href=\"mailto:bad@host\">z</a></section>"))
        XCTAssertNil(SiteContact.address(in: "<section data-legal-pane=\"contact\">"
                                         + "<a href=\"mailto:a@b.example?subject=x\">z</a></section>"),
                     "An address with more than an address was used.")
    }

    // MARK: News lean

    private func guideChannels(_ text: String) throws -> [Channel] {
        struct Box: Decodable { let channels: [Channel] }
        return try JSONDecoder().decode(Box.self, from: Data(text.utf8)).channels
    }

    func testLeanIsShownWithItsRaterScopeAndSourceOrNotAtAll() throws {
        let channels = try guideChannels(#"""
        {"channels":[
         {"id":"rated","name":"Rated","category":"news","country":"US","quality":"HD","logoUrl":null,"now":null,
          "bias":{"position":-0.5,"label":"Lean Left","sourceUrl":"https://www.allsides.com/news-source/example",
                  "scope":"Example online coverage, not this channel",
                  "attribution":"AllSides Media Bias Rating, CC BY-NC 4.0, checked 2026-10-20","method":"allsides",
                  "outlet":"Example (Online)","confidence":"high","reviewed":"2026-08","range":[-0.5,0.5],"marker":true,
                  "disputed":true,"summary":"s","dissent":[{"label":"Lean Right","what":"July 2024 blind survey"}],
                  "caveat":"","quote":"","checkedOn":"2026-10-20"},"biasNote":null},
         {"id":"self","name":"Self","category":"news",
          "bias":{"position":0.75,"label":"Self-described conservative","sourceUrl":"https://channel.example/about",
                  "scope":"The channel's own words, not an independent rating",
                  "attribution":"Channel's official site, checked 2026-10-20","method":"self","range":[0.5,1],
                  "marker":false,"disputed":false,"quote":"q"},"biasNote":null},
         {"id":"note","name":"Note","category":"news","bias":null,
          "biasNote":{"kind":"parent","title":"Not rated","text":"A local station.","sourceUrl":"https://www.allsides.com/x"}},
         {"id":"plain","name":"Plain","category":"movies"},
         {"id":"bad-place","name":"B1","category":"news",
          "bias":{"position":2,"label":"Left","sourceUrl":"https://a.example/","scope":"s","attribution":"a","method":"allsides",
                  "outlet":"o"}},
         {"id":"bad-source","name":"B2","category":"news",
          "bias":{"position":0,"label":"Center","sourceUrl":"http://a.example/","scope":"s","attribution":"a","method":"allsides",
                  "outlet":"o"},
          "biasNote":{"kind":"none","title":"Not rated","text":"No rating was found."}},
         {"id":"bad-method","name":"B3","category":"news",
          "bias":{"position":0,"label":"Center","sourceUrl":"https://a.example/","scope":"s","attribution":"a","method":"guess"}},
         {"id":"bad-shape","name":"B4","category":"news","bias":"left","biasNote":{"kind":"mood","title":"t","text":"x"}}
        ]}
        """#)
        XCTAssertEqual(channels.count, 8, "A rating that could not be read took its channel out of the guide.")
        let rated = try XCTUnwrap(channels[0].lean)
        XCTAssertEqual(channels[0].leanLine, "Lean Left \u{00B7} AllSides brand rating \u{00B7} reviews disagree")
        XCTAssertEqual(rated.spoken, "Lean Left, reviews ranged Lean Left to Lean Right")
        XCTAssertEqual(rated.scopeLine, "Scope: brand rating of Example online coverage, not this channel.")
        XCTAssertEqual(rated.sourceName, "AllSides: Example (Online)")
        XCTAssertEqual(rated.source?.host, "www.allsides.com")
        XCTAssertEqual(rated.others, "Other AllSides results: Lean Right (July 2024 blind survey).")
        XCTAssertEqual(rated.sourceFacts, "Latest review 2026-08, checked 2026-10-20")
        XCTAssertTrue(rated.attribution.contains("CC BY-NC 4.0"))

        let own = try XCTUnwrap(channels[1].lean)
        XCTAssertFalse(own.rated)
        XCTAssertFalse(own.pointed, "A channel's own words were given a point on the scale.")
        XCTAssertEqual(channels[1].leanLine, "Self-described conservative")
        XCTAssertEqual(own.spoken, "Self-described conservative, side of the scale only")
        XCTAssertEqual(own.scopeLine, "Scope: The channel's own words, not an independent rating.")

        XCTAssertNil(channels[2].lean)
        XCTAssertEqual(channels[2].leanLine, "Not rated")
        XCTAssertNotNil(channels[2].leanNote?.source)
        XCTAssertNil(channels[3].leanLine, "A channel that is not news was given a lean.")
        XCTAssertNil(channels[4].leanLine, "A place off the scale was shown.")
        XCTAssertNil(channels[5].lean, "A rating with no secure source was shown.")
        XCTAssertEqual(channels[5].leanLine, "Not rated")
        XCTAssertNil(channels[6].leanLine, "A rater FilmDeck does not know was shown.")
        XCTAssertNil(channels[7].leanLine)
        XCTAssertEqual(channels[7].route, "/live/bad-shape?format=json", "The channel stopped being playable.")

        XCTAssertNil(Lean.link("https://a.example/x y"))
        XCTAssertNil(Lean.link("https://user@a.example/"))
        XCTAssertNil(Lean.link("javascript:alert(1)"))
        XCTAssertEqual(Lean.explained("/news-bias")?.absoluteString, Site.base + "/news-bias")
        XCTAssertNil(Lean.explained("//evil.example/news-bias"))
        XCTAssertNil(Lean.explained(nil))
    }
}
