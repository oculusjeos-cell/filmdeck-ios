#if DEBUG
import AVFoundation
import Foundation

// Test data for --ui-test runs. Nothing here is compiled into a release build.

// A small real MP4 for the shared Drive in test runs: ten seconds of a quiet
// tone, made when it is first asked for, so no media is stored in the project.
enum FixtureMedia {
    static func clip() -> Data {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fixture-" + UUID().uuidString + ".m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try write(to: url)
            return try Data(contentsOf: url)
        } catch {
            return Data()
        }
    }

    // The file is finished when the writer goes away, at the end of this call.
    private static func write(to url: URL) throws {
        let rate = 44_100.0
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: rate, AVNumberOfChannelsKey: 1
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(rate * 10)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0] else { throw CocoaError(.fileWriteUnknown) }
        buffer.frameLength = frames
        for index in 0..<Int(frames) {
            channel[index] = Float(sin(2 * Double.pi * 440 * Double(index) / rate)) * 0.05
        }
        try file.write(from: buffer)
    }
}
enum Fixtures {
    static func film(_ id: String, in catalog: Catalog) -> Film? {
        for row in catalog.rows {
            if let match = row.movies.first(where: { $0.id == id }) { return match }
        }
        return nil
    }

    private static func record(_ catalog: Catalog, _ id: String, season: Int = 1, episode: Int = 1,
                               progress: Double? = nil, length: Double = 0, daysAgo: Double) -> Record? {
        guard let film = film(id, in: catalog) else { return nil }
        var entry = Record(Selection(film, season: season, episode: episode))
        let stamp = floor(Date().timeIntervalSince1970 * 1000) - daysAgo * 86_400_000
        entry.ts = stamp
        if let progress {
            entry.progress = progress
            entry.durationSec = length
            entry.elapsedSec = floor(length * progress)
            entry.posAt = stamp
        }
        return entry
    }

    // An episode watched to the end some days ago.
    static func finished(_ catalog: Catalog, _ id: String, season: Int, episode: Int, daysAgo: Double) -> Record? {
        record(catalog, id, season: season, episode: episode, progress: 1, length: 2_820, daysAgo: daysAgo)
    }

    // What a guest has on the phone before signing in.
    static func guestLibrary(_ catalog: Catalog) -> LibraryData {
        var data = LibraryData()
        data.watchLater = [
            record(catalog, "tt1160419", daysAgo: 1),
            record(catalog, "tt0245429", daysAgo: 3)
        ].compactMap { $0 }
        data.continueWatching = [
            record(catalog, "tt1375666", progress: 0.35, length: 8_880, daysAgo: 0),
            record(catalog, "tt0903747", season: 2, episode: 3, progress: 0.62, length: 2_820, daysAgo: 1)
        ].compactMap { $0 }
        data.history = [
            record(catalog, "tt1375666", progress: 0.35, length: 8_880, daysAgo: 0),
            record(catalog, "tt0903747", season: 2, episode: 3, progress: 0.62, length: 2_820, daysAgo: 1),
            record(catalog, "tt0816692", progress: 1, length: 10_140, daysAgo: 6)
        ].compactMap { $0 }
        return data
    }

    // What the fixture account already holds on the service.
    static func accountLibrary(_ catalog: Catalog) -> LibraryData {
        var data = LibraryData()
        data.watchLater = [
            record(catalog, "tt0816692", daysAgo: 2),
            record(catalog, "tt0944947", daysAgo: 9)
        ].compactMap { $0 }
        data.continueWatching = [
            record(catalog, "tt1877830", progress: 0.2, length: 10_560, daysAgo: 0)
        ].compactMap { $0 }
        data.history = [
            record(catalog, "tt1877830", progress: 0.2, length: 10_560, daysAgo: 0),
            record(catalog, "tt15398776", progress: 1, length: 10_800, daysAgo: 4)
        ].compactMap { $0 }
        return data
    }
}

// Answers every FilmDeck request from test data, so screens, account states
// and failures can be shown without the service.
final class FixtureTransport: Transport, @unchecked Sendable {
    private struct Patch: Decodable {
        struct Change: Decodable {
            let change: LibraryChange
            private enum Keys: String, CodingKey { case collection, key, entry }

            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: Keys.self)
                let key = try box.decode(String.self, forKey: .key)
                let name = try box.decode(String.self, forKey: .collection)
                if name == "preferences" {
                    // A synced choice: "playback", or one title's own.
                    guard key == Preference.playback || Site.validID(key) else { throw URLError(.cannotParseResponse) }
                    let choice = try box.decode(Preference.self, forKey: .entry)
                    guard choice.ts > 0 else { throw URLError(.cannotParseResponse) }
                    change = LibraryChange(preference: choice, key: key)
                } else {
                    guard let stack = Stack(rawValue: name) else { throw URLError(.cannotParseResponse) }
                    change = LibraryChange(collection: stack, key: key,
                                           entry: try box.decodeIfPresent(Record.self, forKey: .entry))
                }
            }
        }
        let changes: [Change]
    }

    // One watch session as the service keeps it.
    private struct Lease {
        let mediaKey: String
        let group: String
        let issuedAt: Int
        var lastSequence = 0
        var lastEnd = 0
        var closed = false
        // When a newer session took the count from this one.
        var cutoff: Int?
        var receipts: [Int: String] = [:]
        var credits: [Int: Int] = [:]
    }

    // Public film credits for the in-depth search and the title pages.
    private static let people: [String: (cast: [String], director: [String])] = [
        "tt1375666": (["Leonardo DiCaprio", "Joseph Gordon-Levitt", "Elliot Page"], ["Christopher Nolan"]),
        "tt0816692": (["Matthew McConaughey", "Anne Hathaway"], ["Christopher Nolan"]),
        "tt15398776": (["Cillian Murphy", "Emily Blunt"], ["Christopher Nolan"]),
        "tt1877830": (["Robert Pattinson", "Zo\u{00EB} Kravitz"], ["Matt Reeves"]),
        "tt1160419": (["Timoth\u{00E9}e Chalamet", "Zendaya"], ["Denis Villeneuve"]),
        "tt0903747": (["Bryan Cranston", "Aaron Paul", "Anna Gunn"], [])
    ]

    // The Loserboard's other accounts. None of them is a real person.
    private static let viewers: [(name: String, total: Int)] = {
        var out = [("cinephile_kay", 151_920_000), ("slowburn", 64_800_000), ("reel.nomad", 3_000_000)]
        for number in 1...26 { out.append((String(format: "viewer%02d", number), 60_000_000 - number * 2_000_000)) }
        return out
    }()
    private static let ownBase = ["movies": 30_000_000, "shows": 15_000_000]
    private static let channels: Set<String> = ["court-one", "world-desk", "cinema-classics", "pitch-side"]
    private static let groups = [("movies", "Movies"), ("docs", "Docs"), ("shows", "Shows"), ("anime", "Anime"),
                                 ("sports", "Sports"), ("live", "Live TV")]

    private static let guide = #"""
    {"categories":[{"id":"sports","label":"Sports"},{"id":"news","label":"News"},{"id":"movies","label":"Movies"}],
     "channels":[
      {"id":"court-one","name":"Court One","category":"sports","country":"US","quality":"HD","now":{"title":"Championship Replay"}},
      {"id":"world-desk","name":"World Desk","category":"news","country":"UK","quality":"HD","now":{"title":"Evening Report"},
       "bias":{"position":-0.5,"label":"Lean Left","sourceUrl":"https://www.allsides.com/news-source/world-desk-example",
               "scope":"World Desk online coverage, not this channel",
               "attribution":"AllSides Media Bias Rating, CC BY-NC 4.0, checked 2026-10-20","method":"allsides","rater":"AllSides",
               "basis":"brand","outlet":"World Desk (Online)","confidence":"medium","reviewed":"2026-03","stale":false,
               "range":[-0.5,0],"marker":true,"disputed":true,
               "summary":"AllSides rates World Desk (Online) Lean Left, but its own reviews since 2024 ranged Lean Left to Center.",
               "dissent":[{"label":"Center","what":"April 2024 blind survey"}],
               "caveat":"AllSides rates World Desk online content only, not its television.","quote":"","checkedOn":"2026-10-20"},
       "biasNote":null},
      {"id":"town-hall","name":"Town Hall","category":"news","country":"US","quality":"HD",
       "bias":null,"biasNote":{"kind":"none","title":"Not rated",
                               "text":"AllSides had no rating on 2026-10-20. No other usable rating was found.","sourceUrl":""}},
      {"id":"open-mic","name":"Open Mic","category":"news","country":"US","quality":"SD",
       "bias":{"position":3,"label":"Far out","sourceUrl":"http://plain.example/","scope":"x","attribution":"x","method":"guess"},
       "biasNote":null},
      {"id":"cinema-classics","name":"Cinema Classics","category":"movies","country":"US","quality":"SD"},
      {"id":"pitch-side","name":"Pitch Side","category":"sports","country":"UK","quality":"HD","now":{"title":"Matchday Live"}}
     ],"biasExplainPath":"/news-bias"}
    """#
    private static let scores = #"""
    {"stale":false,"generatedAt":1766000400000,
     "leagues":[{"id":"nfl","name":"NFL","sport":"football"},{"id":"mlb","name":"MLB","sport":"baseball","available":false},
                {"id":"nba","name":"NBA","sport":"basketball"},{"id":"nhl","name":"NHL","sport":"hockey"}],
     "games":[
      {"id":"nba-1","league":"nba","detail":"Q3 4:12","state":"in","start":1766000000000,"broadcasts":["Court One"],
       "home":{"short":"Harbor","score":"78"},"away":{"short":"Rivers","score":"74"}},
      {"id":"nfl-1","league":"nfl","detail":"Final","state":"post","start":1765990000000,"broadcasts":["Pitch Side"],
       "home":{"short":"North","score":"27","winner":true},"away":{"short":"South","score":"24","winner":false}},
      {"id":"nfl-2","league":"nfl","detail":"","state":"pre","start":1766090000000,"broadcasts":[],
       "home":{"short":"Lakes"},"away":{"short":"Pines"}},
      {"id":"nhl-1","league":"nhl","detail":"","state":"pre","start":1766050000000,
       "home":{"short":"Frost"},"away":{"short":"Gale"}}
    ]}
    """#
    // The session names its account, as the service's own does, so a launch
    // that starts with a saved session is answered as that account.
    // A session lasts until it is signed out or revoked, and its cookie is
    // dated as far ahead as a browser allows. An older service ended each
    // session thirty days after the sign-in.
    private static func cookie(_ name: String, legacy: Bool) -> String {
        "__Host-filmdeck-session=fixture-session.\(name); Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age="
            + (legacy ? "2592000" : "34560000")
    }
    private static let forever: Double = 253_402_300_799_000
    private static func person(_ name: String) -> [String: Any] {
        ["id": name == "mara" ? "u_fixture" : "u_" + name, "username": name]
    }
    private let lock = NSLock()
    private let films: [String: Film]
    private let catalog: Catalog
    private let offline: Bool
    private let accountsDown: Bool
    private let driveDown: Bool
    // The shared Drive holds titles, whoever is asking.
    private let driveShared: Bool
    // A service from before the shared list.
    private let driveOld: Bool
    // Drive media answers slowly, so a download can be seen and stopped.
    private let driveSlow: Bool
    private lazy var clip = FixtureMedia.clip()
    // Test media answers ranges far smaller than the service's, so even a
    // small file takes several requests.
    private static let mediaStep = 8_192
    private static let sharedTitles: [(key: String, title: String, year: Int)] = [
        ("tt1375666", "Inception", 2010), ("tt0903747:2:3", "Breaking Bad", 2008), ("tt0816692", "Interstellar", 2014)
    ]
    private let expireSession: Bool
    // The service no longer knows any session, as after its end date.
    private let sessionExpired: Bool
    // The account check fails on the service's side. No session has ended.
    private let authTrouble: Bool
    // A service from before sessions lasted: each ends thirty days after the sign-in.
    private let legacy: Bool
    // The account is signed in on as many devices as it can be.
    private let sessionLimit: Bool
    private let reportDown: Bool
    private let newEpisode: Bool
    // The service says its charts are old.
    private let feedsStale: Bool
    // Every list fails the second time it is asked for, then answers again.
    private let feedsCut: Bool
    // Every chart changes after its first answer.
    private let feedsShift: Bool
    // The service has only its first lists, and says nothing about their age.
    private let feedsBare: Bool
    // The Loserboard has nobody on it, or cannot be reached.
    private let boardEmpty: Bool
    private let boardDown: Bool
    // A shared history changes while its second page is being read.
    private let boardChanged: Bool
    // The third read of a profile fails, and the ones after it work again.
    private let boardBlink: Bool
    private var profileReads = 0
    // Watch sessions cannot be opened, or another device has the count.
    private let watchDown: Bool
    private let watchElsewhere: Bool
    private let findDown: Bool
    // Another device changes the sharing choice before this one saves its own.
    private var sharingStale: Bool
    private var sharing: Bool
    private var sharingRevision = 3
    private var leases: [String: Lease] = [:]
    private var holder: String?
    private var credited: [String: Int] = [:]
    private var asks: [String: Int] = [:]
    private var reports = 0
    private var library: LibraryData
    private var revision = 7
    private var imports: [DriveItem] = []
    private var user: [String: Any] = ["id": "u_fixture", "username": "mara"]
    private var stamp = 1_766_000_000_000

    init(arguments: [String], catalog: Catalog) {
        self.catalog = catalog
        films = Dictionary(catalog.rows.flatMap(\.movies).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        offline = arguments.contains("--offline")
        accountsDown = arguments.contains("--accounts-down")
        driveDown = arguments.contains("--drive-down")
        driveShared = arguments.contains("--drive-shared")
        driveOld = arguments.contains("--drive-old")
        driveSlow = arguments.contains("--drive-slow")
        expireSession = arguments.contains("--expire-session")
        sessionExpired = arguments.contains("--session-expired")
        legacy = arguments.contains("--legacy-session")
        sessionLimit = arguments.contains("--session-limit")
        authTrouble = arguments.contains("--auth-trouble")
        reportDown = arguments.contains("--report-down")
        feedsStale = arguments.contains("--feeds-stale")
        feedsCut = arguments.contains("--feeds-cut")
        feedsShift = arguments.contains("--feeds-shift")
        feedsBare = arguments.contains("--feeds-bare")
        boardEmpty = arguments.contains("--board-empty")
        boardDown = arguments.contains("--board-down")
        boardChanged = arguments.contains("--board-changed")
        boardBlink = arguments.contains("--board-blink")
        watchDown = arguments.contains("--watch-down")
        watchElsewhere = arguments.contains("--watch-elsewhere")
        findDown = arguments.contains("--find-down")
        sharingStale = arguments.contains("--privacy-stale")
        sharing = arguments.contains("--share-history")
        library = Fixtures.accountLibrary(catalog)
        newEpisode = arguments.contains("--new-episode")
        if newEpisode, let caught = Fixtures.finished(catalog, "tt0903747", season: 2, episode: 3, daysAgo: 1) {
            // The account finished an episode yesterday, and the next one has aired since.
            library.history.insert(caught, at: 0)
        }
        if arguments.contains("--drive") {
            imports = [
                DriveItem(imdb: "tt1160419", mediaKey: "tt1160419", title: "Dune", year: 2021,
                          updatedAt: stamp + 1, generation: stamp + 1, status: "queued"),
                DriveItem(imdb: "tt0816692", mediaKey: "tt0816692", title: "Interstellar", year: 2014,
                          updatedAt: stamp + 2, generation: stamp + 2, status: "working", attempt: 1,
                          progress: DriveItem.Amount(phase: "download", loaded: 42, total: 100)),
                DriveItem(imdb: "tt15398776", mediaKey: "tt15398776", title: "Oppenheimer", year: 2023,
                          updatedAt: stamp + 3, generation: stamp + 3, status: "failed", attempt: 3,
                          reason: "sources-exhausted"),
                DriveItem(imdb: "tt1877830", mediaKey: "tt1877830", title: "The Batman", year: 2022,
                          updatedAt: stamp + 6, generation: stamp + 6, status: "failed", attempt: 2,
                          reason: "incompatible-format"),
                DriveItem(imdb: "tt1375666", mediaKey: "tt1375666", title: "Inception", year: 2010,
                          updatedAt: stamp + 4, generation: stamp + 4, status: "ready"),
                // An older listing with no generation: it cannot be cancelled.
                DriveItem(imdb: "tt0903747", kind: "tv", season: 2, episode: 3, mediaKey: "tt0903747:2:3",
                          title: "Breaking Bad", year: 2008, updatedAt: stamp + 5, status: "queued")
            ]
            stamp += 10
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if offline { throw URLError(.notConnectedToInternet) }
        try? await Task.sleep(for: .milliseconds(150))
        if driveSlow, request.url?.path.hasPrefix("/api/v1/shared-media/") == true {
            try await Task.sleep(for: .milliseconds(2_000))
        }
        return try lock.withLock { try answer(request) }
    }

    // What the shared Drive lists. Every title is the same small file.
    private func sharedItems() -> [[String: Any]] {
        guard driveShared, !clip.isEmpty else { return [] }
        return Self.sharedTitles.map { entry in
            var out: [String: Any] = [
                "imdb": entry.key, "kind": "movie", "title": entry.title, "year": entry.year,
                "mimeType": "video/mp4", "size": clip.count, "playbackPath": "/api/v1/shared-media/\(entry.key)?v=7"
            ]
            let parts = entry.key.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 {
                out["kind"] = "tv"
                out["season"] = parts[0]
                out["episode"] = parts[1]
            }
            return out
        }
    }

    // Drive media the way the service answers it: a length for HEAD, bounded
    // ranges for GET, and nothing for a request with no range.
    private func media(_ request: URLRequest, _ url: URL) throws -> (Data, HTTPURLResponse) {
        func respond(_ status: Int, _ data: Data, _ headers: [String: String]) throws -> (Data, HTTPURLResponse) {
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                 headerFields: headers) else { throw URLError(.badServerResponse) }
            return (data, response)
        }
        let file = clip
        let size = file.count
        guard url.query == "v=7", size > 0 else { return try respond(404, Data(), [:]) }
        var headers = ["Content-Type": "video/mp4", "Accept-Ranges": "bytes"]
        if request.httpMethod == "HEAD" {
            headers["Content-Length"] = String(size)
            return try respond(200, Data(), headers)
        }
        let wanted = request.value(forHTTPHeaderField: "Range") ?? ""
        let numbers: [Int] = wanted.range(of: #"^bytes=\d+-\d+\z"#, options: .regularExpression) == nil
            ? [] : wanted.dropFirst(6).split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 2, numbers[0] <= numbers[1], numbers[0] < size else {
            return try respond(416, Data(), ["Content-Range": "bytes */\(size)", "Accept-Ranges": "bytes"])
        }
        let last = min(numbers[1], numbers[0] + Self.mediaStep - 1, size - 1)
        let piece = file.subdata(in: numbers[0]..<(last + 1))
        headers["Content-Range"] = "bytes \(numbers[0])-\(last)/\(size)"
        headers["Content-Length"] = String(piece.count)
        return try respond(206, piece, headers)
    }

    private func plain<T: Encodable>(_ value: T) -> Any {
        guard let data = try? JSONEncoder().encode(value),
              let object = try? JSONSerialization.jsonObject(with: data) else { return [String: Any]() }
        return object
    }

    private func listing(_ item: DriveItem) -> [String: Any] {
        var out: [String: Any] = [
            "imdb": item.imdb, "kind": item.kind ?? "movie", "mediaKey": item.mediaKey, "title": item.title,
            "year": item.year ?? 0, "poster": "", "status": item.status
        ]
        if let value = item.season { out["season"] = value }
        if let value = item.episode { out["episode"] = value }
        if let value = item.updatedAt { out["updatedAt"] = value }
        if let value = item.generation { out["generation"] = value }
        if let value = item.attempt { out["attempt"] = value }
        if let value = item.waitingFor { out["waitingFor"] = value }
        if let value = item.reason { out["reason"] = value }
        if let amount = item.progress {
            let progress: [String: Any] = [
                "phase": amount.phase ?? "", "loaded": amount.loaded ?? 0, "total": amount.total ?? 0
            ]
            out["progress"] = progress
        }
        return out
    }

    // Gives each title a release day, the first the newest, a few days apart.
    private static func dated(_ films: [Film], from day: Int, every step: Int) -> [Film] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard let first = calendar.date(from: DateComponents(year: 2026, month: 12, day: day)) else { return films }
        return films.enumerated().map { index, film in
            var copy = film
            if let date = calendar.date(byAdding: .day, value: -index * step, to: first) {
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                copy.released = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            }
            return copy
        }
    }

    // One of the service's charts, in its order. Nil for a list it does not have.
    private func chart(_ group: String, _ list: String, later: Bool) -> (films: [Film], basis: String, window: Int)? {
        if feedsBare, list == "popular" || list == "rated" || group == "anime" || group == "documentaries" {
            return nil
        }
        func row(_ id: String) -> [Film] { catalog.collection(id) }
        func lead(_ ids: [String]) -> [Film] { ids.compactMap { films[$0] } }
        let all = catalog.rows.filter { $0.group == group }.flatMap(\.movies)
        switch (group, list) {
        case ("movies", "top"):
            // With --feeds-shift the first title leaves the chart after its first answer.
            let pinned = lead(["tt1375666", "tt1160419", "tt0816692", "tt1877830", "tt1745960"])
            return ((feedsShift && later ? Array(pinned.dropFirst()) : pinned) + row("trending"), "chart+activity", 2)
        case ("movies", "new"):
            // With --feeds-shift the newest title is not out yet on the first answer.
            let newest = Self.dated(catalog.unique(row("newest2026")), from: 18, every: 3)
            return (feedsShift && !later ? Array(newest.dropFirst()) : newest, "release-date", 0)
        case ("movies", "popular"):
            return (row("popular"), "chart+activity", 30)
        case ("movies", "rated"):
            return (row("toprated"), "rating", 0)
        case ("tv", "top"):
            return (lead(["tt0903747", "tt0944947"]) + row("tv-trending"), "chart+activity", 2)
        case ("tv", "new"):
            return (Self.dated(catalog.unique(row("tv-crime") + row("tv-comedy")), from: 10, every: 5), "release-date", 0)
        case ("tv", "popular"):
            return (row("tv-drama") + row("tv-scifi"), "chart+activity", 30)
        case ("tv", "rated"):
            let ranked = all.sorted { one, two in
                let (first, second) = (one.rating ?? 0, two.rating ?? 0)
                return first == second ? one.imdb < two.imdb : first > second
            }
            return (ranked, "rating", 0)
        case ("anime", "top"):
            return (lead(["tt0245429", "tt5311514"]) + all, "chart", 2)
        case ("documentaries", "top"):
            return (lead(["tt9253866"]) + all, "chart", 2)
        default:
            break
        }
        guard group == "movies" || group == "tv", list.hasPrefix("genre:") else { return nil }
        let genre = String(list.dropFirst("genre:".count))
        let named = [
            "movies:Action": "action", "movies:Comedy": "comedy", "movies:Horror": "horror", "movies:Sci-Fi": "scifi",
            "movies:Animation": "anim", "movies:Drama": "drama", "movies:Thriller": "thriller",
            "tv:Drama": "tv-drama", "tv:Crime": "tv-crime", "tv:Comedy": "tv-comedy", "tv:Sci-Fi": "tv-scifi"
        ]
        if let id = named[group + ":" + genre] { return (row(id), "genre", 0) }
        return (all.filter { $0.genres?.contains(genre) == true }, "genre", 0)
    }

    // One list, or one mixed page of a tab, in the shape the service sends.
    private func discover(_ url: URL) -> (Int, [String: Any]) {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let group = query.first { $0.name == "group" }?.value ?? "movies"
        let list = query.first { $0.name == "list" }?.value
        let page = max(Int(query.first { $0.name == "page" }?.value ?? "0") ?? 0, 0)
        let name = group + ":" + (list ?? "") + "#\(page)"
        let turn = (asks[name] ?? 0) + 1
        asks[name] = turn

        func envelope(_ films: [Film], size: Int) -> [String: Any] {
            let all = catalog.unique(films)
            let pages = max(1, (all.count + size - 1) / size)
            let start = min(page * size, all.count)
            let stop = min(start + size, all.count)
            return ["group": group, "page": page, "pages": pages, "end": page + 1 >= pages,
                    "items": plain(Array(all[start..<stop]))]
        }

        guard let list else {
            return (200, envelope(catalog.rows.filter { $0.group == group }.flatMap(\.movies), size: 18))
        }
        if feedsCut && page == 0 && turn == 2 { return (503, ["error": "list unavailable"]) }
        guard let found = chart(group, list, later: turn > 1) else { return (400, ["error": "unknown list"]) }
        var out = envelope(found.films, size: 20)
        out["list"] = list
        if page == 0, var items = out["items"] as? [[String: Any]] {
            // The newest titles are still in cinemas. That is a fact about them, and they stay listed.
            if list == "new" {
                for index in items.indices.prefix(2) { items[index]["recent"] = true }
            }
            // One entry that is not a title, which the app has to count and leave out.
            if group == "movies" && list == "rated" { items.append(["imdb": "unlisted", "title": "Not a title"]) }
            out["items"] = items
        }
        if !feedsBare {
            out["asOf"] = feedsStale ? 1_798_400_000_000 : 1_798_637_000_000
            out["freshness"] = feedsStale ? "stale" : "live"
            out["basis"] = found.basis
            out["activityWindowDays"] = found.window
        }
        return (200, out)
    }

    // A calendar day in UTC, as the service writes air dates.
    private static func day(daysAgo: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: Date().addingTimeInterval(-86_400 * Double(daysAgo)))
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func seasons(_ film: Film) -> [[String: Any]] {
        let named = ["Seven Thirty-Seven", "Grilled", "Bit by a Dead Bee", "Down", "Breakage", "Peekaboo",
                     "Negro y Azul", "Better Call Saul", "4 Days Out", "Over", "Mandala", "Phoenix", "ABQ"]
        let source = film.seasons ?? [Season(n: 1, eps: 8), Season(n: 2, eps: 8)]
        return source.map { season -> [String: Any] in
            if film.id == "tt0903747" && season.n == 2 {
                let episodes: [[String: Any]] = named.enumerated().map { offset, title -> [String: Any] in
                    var out: [String: Any] = ["n": offset + 1, "title": title, "runtime": "47 min"]
                    // With --new-episode the fourth episode aired today and the rest have no date yet.
                    if newEpisode, offset < 4 { out["released"] = Self.day(daysAgo: offset == 3 ? 0 : 30) }
                    return out
                }
                return ["n": 2, "episodes": episodes]
            }
            return ["n": season.n, "eps": season.eps ?? season.entries.count]
        }
    }

    // MARK: Watch time and the Loserboard

    private var ownName: String { user["username"] as? String ?? "mara" }
    private var ownTotal: Int {
        Self.ownBase.values.reduce(0, +) + credited.values.reduce(0, +)
    }

    private func standings() -> [(name: String, total: Int)] {
        guard !boardEmpty else { return [] }
        let all = Self.viewers + [(ownName, ownTotal)]
        return all.sorted { $0.total == $1.total ? $0.name < $1.name : $0.total > $1.total }
    }

    private func shares(_ totals: [String: Int]) -> [[String: Any]] {
        Self.groups.map { ["id": $0.0, "label": $0.1, "totalMs": totals[$0.0] ?? 0] }
    }

    // A history with every kind of position: stopped part way, finished,
    // only marked watched, a share with no clock, and a start with neither.
    private static func sharedHistory() -> [[String: Any]] {
        let stamp = 1_798_600_000_000
        var out: [[String: Any]] = [
            ["mediaKey": "tt1375666|movie", "imdb": "tt1375666", "kind": "movie", "title": "Inception", "year": "2010",
             "ts": stamp, "status": "in_progress", "elapsedSec": 3_108, "durationSec": 8_880, "progress": 0.35],
            ["mediaKey": "tt0903747|tv|S2E3", "imdb": "tt0903747", "kind": "tv", "title": "Breaking Bad", "year": "2008",
             "season": 2, "episode": 3, "ts": stamp - 1, "status": "finished", "elapsedSec": 2_790,
             "durationSec": 2_820, "progress": 0.99],
            ["mediaKey": "tt0816692|movie", "imdb": "tt0816692", "kind": "movie", "title": "Interstellar",
             "year": "2014", "ts": stamp - 2, "status": "watched"],
            ["mediaKey": "tt1160419|movie", "imdb": "tt1160419", "kind": "movie", "title": "Dune", "year": "2021",
             "ts": stamp - 3, "status": "in_progress", "progress": 0.5],
            ["mediaKey": "tt15398776|movie", "imdb": "tt15398776", "kind": "movie", "title": "Oppenheimer",
             "year": "2023", "ts": stamp - 4, "status": "in_progress", "elapsedSec": 3_725, "durationSec": 10_800,
             "progress": 0.345],
            ["mediaKey": "tt1877830|movie", "imdb": "tt1877830", "kind": "movie", "title": "The Batman",
             "year": "2022", "ts": stamp - 5, "status": "in_progress"]
        ]
        for number in 1...54 {
            out.append(["mediaKey": "tt90000\(String(format: "%02d", number))|movie",
                        "imdb": "tt90000\(String(format: "%02d", number))", "kind": "movie",
                        "title": "Late Show \(number)", "year": "2019", "ts": stamp - 5 - number,
                        "status": "finished", "elapsedSec": 5_400, "durationSec": 5_400, "progress": 1])
        }
        return out
    }

    // The fixture account's own history, as the service would share it.
    private func ownHistory() -> [[String: Any]] {
        library.history.map { record in
            var out: [String: Any] = ["mediaKey": record.id, "imdb": record.imdb, "kind": record.kind ?? "movie",
                                      "title": record.title, "ts": record.posAt ?? record.ts ?? 0]
            if let year = record.year { out["year"] = year }
            if record.kind == "tv" {
                out["season"] = record.season ?? 1
                out["episode"] = record.episode ?? 1
            }
            let started = (record.progress ?? 0) > 0 || (record.elapsedSec ?? 0) > 0
            out["status"] = started ? (record.completed ? "finished" : "in_progress") : "watched"
            if started {
                if let value = record.elapsedSec { out["elapsedSec"] = value }
                if let value = record.durationSec { out["durationSec"] = value }
                if let value = record.progress { out["progress"] = value }
            }
            return out
        }
    }

    // One account's page. Nil for a name the board does not know.
    private func boardProfile(_ name: String, cursor: String?) -> (Int, [String: Any])? {
        guard let found = standings().first(where: { $0.name.lowercased() == name.lowercased() }) else { return nil }
        var out: [String: Any] = ["ok": true, "username": found.name, "totalMs": found.total]
        var history: [[String: Any]]?
        switch found.name {
        case "cinephile_kay":
            out["groups"] = shares(["movies": 90_000_000, "shows": 48_000_000, "anime": 9_000_000,
                                    "docs": 3_600_000, "live": 1_320_000])
            out["categories"] = [
                ["id": "action", "label": "Action", "group": "movies", "totalMs": 41_000_000],
                ["id": "sci-fi", "label": "Sci-Fi", "group": "movies", "totalMs": 38_000_000],
                ["id": "drama", "label": "Drama", "group": "movies", "totalMs": 30_000_000],
                ["id": "crime-shows", "label": "Crime", "group": "shows", "totalMs": 31_000_000],
                ["id": "drama-shows", "label": "Drama", "group": "shows", "totalMs": 29_000_000],
                ["id": "anime-fantasy", "label": "Fantasy", "group": "anime", "totalMs": 9_000_000],
                ["id": "nature", "label": "Nature", "group": "docs", "totalMs": 3_600_000],
                ["id": "news", "label": "News", "group": "live", "totalMs": 1_320_000]
            ]
            history = Self.sharedHistory()
        case "reel.nomad":
            out["groups"] = shares(["movies": found.total])
            out["categories"] = [["id": "comedy", "label": "Comedy", "group": "movies", "totalMs": found.total]]
            history = []
        case ownName:
            var totals = Self.ownBase
            for (group, amount) in credited { totals[group, default: 0] += amount }
            out["groups"] = shares(totals)
            out["categories"] = [
                ["id": "sci-fi", "label": "Sci-Fi", "group": "movies", "totalMs": totals["movies"] ?? 0],
                ["id": "crime-shows", "label": "Crime", "group": "shows", "totalMs": totals["shows"] ?? 0]
            ]
            if sharing { history = ownHistory() }
        default:
            out["groups"] = shares(["movies": found.total])
            out["categories"] = [["id": "drama", "label": "Drama", "group": "movies", "totalMs": found.total]]
        }
        guard let history else {
            out["historyShared"] = false
            // A private history never leaves the service. This one answer carries
            // a title anyway, so a test can show the app does not keep it.
            if found.name == "slowburn" {
                out["history"] = [["mediaKey": "tt0468569|movie", "imdb": "tt0468569", "kind": "movie",
                                   "title": "Private Title", "ts": 1, "status": "finished"]]
            }
            return (200, out)
        }
        let start = min(max(Int(cursor ?? "0") ?? 0, 0), history.count)
        if start > 0, boardChanged {
            return (409, ["ok": false, "error": ["code": "history_changed", "message": "History changed."]])
        }
        let stop = min(start + 50, history.count)
        out["historyShared"] = true
        out["history"] = Array(history[start..<stop])
        if stop < history.count { out["nextHistoryCursor"] = String(stop) }
        return (200, out)
    }

    // The same checks the service makes on a watch session's title.
    private func watchGroup(_ media: [String: Any]) -> (key: String, group: String)? {
        let allowed: Set<String> = ["type", "imdb", "title", "group", "season", "episode", "channelId"]
        guard Set(media.keys).isSubset(of: allowed), let type = media["type"] as? String else { return nil }
        if type == "live" {
            guard Set(media.keys) == ["type", "channelId"], let channel = media["channelId"] as? String,
                  Self.channels.contains(channel) else { return nil }
            return ("live|" + channel, "live")
        }
        guard type == "movie" || type == "series", media["channelId"] == nil, let imdb = media["imdb"] as? String,
              imdb.range(of: #"^tt\d{5,12}\z"#, options: .regularExpression) != nil else { return nil }
        if let title = media["title"] {
            guard let text = title as? String, text.utf16.count <= 240,
                  text.unicodeScalars.allSatisfy({ $0.value >= 0x20 }) else { return nil }
        }
        var group = type == "series" ? "shows" : "movies"
        if let named = media["group"] {
            guard let text = named as? String, ["movies", "docs", "shows", "anime"].contains(text) else { return nil }
            group = text
        }
        if type == "series" {
            guard let season = media["season"] as? Int, let episode = media["episode"] as? Int,
                  (0...999).contains(season), (0...9_999).contains(episode) else { return nil }
            return ("\(imdb)|tv|S\(season)E\(episode)", group)
        }
        guard media["season"] == nil, media["episode"] == nil else { return nil }
        return (imdb + "|movie", group)
    }

    private func lease(_ id: String, _ held: Lease, now: Int) -> [String: Any] {
        ["id": id, "mediaKey": held.mediaKey, "issuedAt": held.issuedAt, "expiresAt": held.issuedAt + 14_400_000,
         "submitUntil": held.issuedAt + 14_400_000 + 172_800_000, "serverNow": now,
         "lastSequence": held.lastSequence, "lastEndMs": held.lastEnd,
         "active": holder == id && !held.closed, "closed": held.closed]
    }

    // The in-depth search over the bundled titles, with the service's rules.
    private func find(_ url: URL) -> (Int, [String: Any]) {
        let invalid: (Int, [String: Any]) = (400, ["ok": false, "error": "invalid_filters"])
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let known: Set<String> = ["q", "actor", "director", "genre", "from", "to", "type", "minRating", "sort", "page"]
        guard items.allSatisfy({ known.contains($0.name) }), Set(items.map(\.name)).count == items.count else {
            return invalid
        }
        func value(_ name: String) -> String {
            (items.first { $0.name == name }?.value ?? "").trimmingCharacters(in: .whitespaces)
        }
        func fold(_ text: String) -> String {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        }
        let year = Calendar(identifier: .gregorian).component(.year, from: Date())
        for name in ["from", "to"] where !value(name).isEmpty {
            guard let number = Int(value(name)), value(name).count == 4, (1_900...year).contains(number) else {
                return invalid
            }
        }
        let from = Int(value("from")) ?? 1_900
        let to = Int(value("to")) ?? year
        let type = value("type")
        let sort = value("sort").isEmpty ? "relevance" : value("sort")
        let least = value("minRating").isEmpty ? 0 : Double(value("minRating")) ?? -1
        let page = value("page").isEmpty ? 1 : Int(value("page")) ?? 0
        guard ["", "movie", "tv"].contains(type), from <= to, (0...10).contains(least), page >= 1,
              ["relevance", "newest", "oldest", "rating", "title"].contains(sort) else { return invalid }
        let (title, actor, director, genre) = (fold(value("q")), fold(value("actor")), fold(value("director")),
                                               fold(value("genre")))
        let all = catalog.unique(catalog.rows.flatMap(\.movies))
        var found = all.filter { film in
            let credits = Self.people[film.id] ?? ([], [])
            let made = film.year ?? 0
            if made < from || made > to || (film.rating ?? 0) < least { return false }
            if !type.isEmpty, (type == "tv") != film.isSeries { return false }
            if !title.isEmpty, !fold(film.title).contains(title) { return false }
            if !actor.isEmpty, !credits.cast.contains(where: { fold($0).contains(actor) }) { return false }
            if !director.isEmpty, !credits.director.contains(where: { fold($0).contains(director) }) { return false }
            if !genre.isEmpty, !(film.genres ?? []).contains(where: { fold($0) == genre }) { return false }
            return true
        }
        switch sort {
        case "newest": found.sort { ($0.year ?? 0, $1.imdb) > ($1.year ?? 0, $0.imdb) }
        case "oldest": found.sort { ($0.year ?? 0, $0.imdb) < ($1.year ?? 0, $1.imdb) }
        case "rating": found.sort { ($0.rating ?? 0, $1.imdb) > ($1.rating ?? 0, $0.imdb) }
        case "title": found.sort { fold($0.title) < fold($1.title) }
        default: break
        }
        let start = min((page - 1) * 30, found.count)
        let stop = min(start + 30, found.count)
        let shown: [[String: Any]] = found[start..<stop].map { film in
            var out = (plain(film) as? [String: Any]) ?? [:]
            let credits = Self.people[film.id] ?? ([], [])
            out["cast"] = credits.cast
            out["director"] = credits.director
            return out
        }
        return (200, ["ok": true, "items": shown, "total": found.count, "indexed": all.count, "page": page,
                      "nextPage": stop < found.count ? page + 1 : NSNull(), "partial": false])
    }

    private func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let path = url.path
        let method = request.httpMethod ?? "GET"
        let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let sent = request.value(forHTTPHeaderField: "Cookie") ?? ""
        // The service has ended every session: each one is answered as unknown.
        let signedIn = sent.contains("fixture-session") && !sessionExpired
        if signedIn, let mark = sent.range(of: "fixture-session.") {
            let name = String(sent[mark.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" })
            if !name.isEmpty, user["username"] as? String != name { user = Self.person(name) }
        }

        func raw(_ status: Int, _ data: Data, headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
            var fields = headers
            fields["Content-Type"] = "application/json"
            guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)
            else { throw URLError(.badServerResponse) }
            return (data, response)
        }
        func reply(_ status: Int, _ object: [String: Any],
                   headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
            try raw(status, try JSONSerialization.data(withJSONObject: object), headers: headers)
        }
        func fail(_ status: Int, _ code: String, _ message: String,
                  headers: [String: String] = [:]) throws -> (Data, HTTPURLResponse) {
            try reply(status, ["ok": false, "error": ["code": code, "message": message]], headers: headers)
        }
        // What the service says about a session, and the cookie it sends with it.
        func terms() -> [String: Any] {
            if legacy {
                return ["ok": true, "user": user,
                        "expiresAt": (Date().timeIntervalSince1970 * 1000).rounded() + 2_592_000_000]
            }
            return ["ok": true, "user": user, "expiresAt": Self.forever, "persistent": true]
        }
        func session(_ status: Int = 200) throws -> (Data, HTTPURLResponse) {
            try reply(status, terms(),
                      headers: ["Set-Cookie": Self.cookie(user["username"] as? String ?? "mara", legacy: legacy)])
        }
        func signIn() throws -> (Data, HTTPURLResponse) {
            try fail(401, "sign_in_required", "Sign in to continue.")
        }

        switch (method, path) {
        case ("GET", "/api/v1/status"):
            return try reply(200, ["ok": true, "accounts": ["available": !accountsDown, "emailDelivery": true]])
        case ("GET", "/api/v1/auth/me"):
            if authTrouble { return try fail(503, "unavailable", "Accounts are unavailable right now.") }
            guard signedIn else { return try signIn() }
            // A session that checks out is sent again with a later date. The older service sent none.
            if legacy { return try reply(200, terms()) }
            return try session()
        case ("POST", "/api/v1/auth/login"):
            let name = body["username"] as? String ?? ""
            if name.contains("limited") {
                return try fail(429, "rate_limited", "Too many tries.", headers: ["Retry-After": "30"])
            }
            if name.isEmpty || (body["password"] as? String) == "wrong" {
                return try fail(401, "invalid_login", "That username or password is not right.")
            }
            // The account is signed in on as many devices as it can be. Only
            // a request that says so signs the oldest one out.
            if sessionLimit, body["replaceOldest"] as? Bool != true {
                return try fail(409, "session_limit", "This account is signed in on too many devices.")
            }
            user = Self.person(name)
            return try session()
        case ("POST", "/api/v1/auth/register"):
            let name = body["username"] as? String ?? ""
            if name == "taken" { return try fail(409, "account_exists", "That username is taken.") }
            user = Self.person(name)
            if let email = body["email"] as? String, !email.isEmpty { user["email"] = email }
            library = LibraryData()
            return try session(201)
        case ("POST", "/api/v1/auth/reset-request"):
            return try reply(200, ["ok": true, "message": "If that account has an email, a reset link is on its way."])
        case ("POST", "/api/v1/auth/logout"):
            return try reply(200, ["ok": true])
        case ("PATCH", "/api/v1/auth/email"):
            guard signedIn else { return try signIn() }
            let email = (body["email"] as? String) ?? ""
            if email.isEmpty { user["email"] = nil } else { user["email"] = email }
            return try reply(200, ["ok": true, "user": user])
        case ("POST", "/api/v1/auth/password"):
            guard signedIn else { return try signIn() }
            return try session()
        case ("POST", "/api/v1/auth/delete"):
            guard signedIn else { return try signIn() }
            if (body["password"] as? String) == "wrong" {
                return try fail(403, "wrong_password", "That password is not right.")
            }
            return try reply(200, ["ok": true, "deleted": true])
        case ("GET", "/api/v1/library"):
            guard signedIn else { return try signIn() }
            return try reply(200, ["ok": true, "revision": revision, "library": plain(library)])
        case ("PATCH", "/api/v1/library"):
            guard signedIn, !expireSession else { return try signIn() }
            guard request.value(forHTTPHeaderField: "If-Match") == "\"\(revision)\"" else {
                return try fail(412, "revision_conflict", "The library changed on another device.")
            }
            guard let bytes = request.httpBody, let patch = try? JSONDecoder().decode(Patch.self, from: bytes) else {
                return try fail(400, "invalid_changes", "Those changes could not be read.")
            }
            for change in patch.changes { library.apply(change.change) }
            revision += 1
            return try reply(200, ["ok": true, "revision": revision, "library": plain(library)])
        case ("GET", "/api/v1/shared-library"):
            if driveDown {
                return try fail(503, "library_unavailable", "The shared Drive library is temporarily unavailable.")
            }
            if driveOld { return try fail(404, "not_found", "This endpoint does not exist.") }
            return try reply(200, ["ok": true, "items": sharedItems()])
        case ("GET", "/api/v1/my-imports"):
            if driveDown { return try fail(503, "service_unavailable", "Drive is unavailable right now.") }
            return try reply(200, ["ok": true, "imports": imports.map(listing)])
        case ("POST", "/api/v1/my-imports/link"):
            return try reply(200, ["ok": true])
        case ("POST", "/api/v1/my-imports/cancel"):
            let key = body["imdb"] as? String
            let generation = (body["generation"] as? NSNumber)?.intValue
            let before = imports.count
            imports.removeAll { $0.mediaKey == key && $0.active && $0.generation != nil && $0.generation == generation }
            return try reply(200, ["ok": true, "cancelled": imports.count < before])
        case ("POST", "/api/v1/my-imports/ack"):
            let key = body["imdb"] as? String
            let generation = (body["generation"] as? NSNumber)?.intValue
            let failedAt = (body["failedAt"] as? NSNumber)?.intValue
            let before = imports.count
            imports.removeAll {
                $0.mediaKey == key && $0.failed && $0.generation == generation && $0.updatedAt == failedAt
            }
            return try reply(200, ["ok": true, "acknowledged": imports.count < before])
        case ("POST", "/report"):
            // The same checks the service makes, plus one of the app's own
            // rules: a report never carries the session cookie.
            guard request.value(forHTTPHeaderField: "Origin") == Site.base else {
                return try reply(403, ["error": "origin-not-allowed"])
            }
            guard request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true else {
                return try reply(415, ["error": "unsupported-media-type"])
            }
            guard request.value(forHTTPHeaderField: "Cookie") == nil, !request.httpShouldHandleCookies else {
                return try reply(400, ["error": "cookie-sent"])
            }
            let type = body["type"] as? String
            guard type == "broken" || type == "request" else { return try reply(400, ["error": "invalid-type"]) }
            if type == "request" {
                // A request names a title and nothing about playback.
                let allowed: Set<String> = ["type", "title", "year", "kind", "details", "ua", "ts"]
                guard Set(body.keys).isSubset(of: allowed),
                      ["movie", "tv", "documentary", "anime"].contains(body["kind"] as? String ?? ""),
                      ((body["details"] as? String) ?? "").count <= 1_000,
                      body["year"] == nil || body["year"] is NSNull || body["year"] is NSNumber else {
                    return try reply(400, ["error": "invalid-report"])
                }
            }
            guard let title = body["title"] as? String, !title.isEmpty, title.count <= 240,
                  ((body["notes"] as? String) ?? "").count <= 1_000 else {
                return try reply(400, ["error": "invalid-report"])
            }
            reports += 1
            // With --report-down the first try fails, so a retry can be shown.
            if reportDown && reports == 1 { return try reply(503, ["error": "report-storage-unavailable"]) }
            return try reply(200, ["ok": true, "id": "2026-12-29T18:00:00.000Z-fixture\(String(format: "%05d", reports))"])
        case ("GET", "/fresh"):
            // Its own row on Home, never part of a chart.
            let checked = Array(catalog.collection("popular").prefix(6)) + Array(catalog.collection("tv-crime").prefix(4))
            return try reply(200, ["generatedAt": 1_798_637_000_000, "sweepActive": false, "items": plain(checked)])
        case ("GET", "/discover"):
            let (status, object) = discover(url)
            return try reply(status, object)
        case ("GET", "/find"):
            if findDown { return try fail(503, "service_unavailable", "Search is unavailable right now.") }
            let (status, object) = find(url)
            return try reply(status, object)
        case ("GET", "/api/v1/loserboard"):
            // The list is public. It answers only the app's own client, and a
            // request that carries the session is refused, so none ever does.
            guard request.value(forHTTPHeaderField: "X-FilmDeck-Client") == "web-v1" else {
                return try fail(403, "forbidden", "This client is not allowed.")
            }
            guard request.value(forHTTPHeaderField: "Cookie") == nil, !request.httpShouldHandleCookies,
                  request.value(forHTTPHeaderField: "X-FilmDeck-Account") == nil else {
                return try fail(400, "cookie_sent", "A public request carried the session.")
            }
            if boardDown { return try fail(503, "watch_unavailable", "Watch time is unavailable right now.") }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let limit = Int(query.first { $0.name == "limit" }?.value ?? "25") ?? 0
            guard (1...50).contains(limit) else { return try fail(400, "invalid_request", "Invalid limit.") }
            let all = standings()
            let start = min(max(Int(query.first { $0.name == "cursor" }?.value ?? "0") ?? 0, 0), all.count)
            let stop = min(start + limit, all.count)
            var out: [String: Any] = ["ok": true, "users": all[start..<stop].map { ["username": $0.name, "totalMs": $0.total] }]
            if stop < all.count { out["nextCursor"] = String(stop) }
            return try reply(200, out)
        case ("GET", "/api/v1/me/watch-privacy"):
            guard signedIn else { return try signIn() }
            return try reply(200, ["ok": true, "historyPublic": sharing, "revision": sharingRevision])
        case ("PATCH", "/api/v1/me/watch-privacy"):
            guard signedIn, !expireSession else { return try signIn() }
            guard request.value(forHTTPHeaderField: "X-FilmDeck-Account") == user["id"] as? String else {
                return try fail(409, "account_changed", "The account changed.")
            }
            guard let match = request.value(forHTTPHeaderField: "If-Match") else {
                return try fail(428, "precondition_required", "If-Match is required.")
            }
            if sharingStale {
                // Another device turned sharing on and off again in the meantime.
                sharingStale = false
                sharingRevision += 2
                sharing = false
            }
            guard match == "\"\(sharingRevision)\"" else {
                return try fail(412, "revision_conflict", "Sharing changed on another device.")
            }
            guard body.count == 1, let wanted = body["historyPublic"] as? Bool else {
                return try fail(400, "invalid_request", "That choice could not be read.")
            }
            sharing = wanted
            sharingRevision += 1
            return try reply(200, ["ok": true, "historyPublic": sharing, "revision": sharingRevision])
        case ("POST", "/api/v1/watch/sessions"):
            guard signedIn, !expireSession else { return try signIn() }
            guard request.value(forHTTPHeaderField: "X-FilmDeck-Account") == user["id"] as? String else {
                return try fail(409, "account_changed", "The account changed.")
            }
            if watchDown { return try fail(503, "watch_unavailable", "Watch time is unavailable right now.") }
            let now = Int(Date().timeIntervalSince1970 * 1000)
            let needed: Set<String> = ["schema", "sessionId", "startedAt", "media"]
            let taken: Set<String> = needed.union(["previousSessionId"])
            let given = Set(body.keys)
            guard given.isSuperset(of: needed), given.isSubset(of: taken), body["schema"] as? Int == 1,
                  let id = (body["sessionId"] as? String)?.lowercased(),
                  id.range(of: #"^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\z"#, options: .regularExpression) != nil,
                  let started = body["startedAt"] as? Int, abs(started - now) <= 300_000 else {
                return try fail(400, "invalid_watch", "Invalid watch request.")
            }
            guard let media = body["media"] as? [String: Any], let title = watchGroup(media) else {
                return try fail(400, "invalid_watch_media", "Invalid title identity.")
            }
            if let held = leases[id] {
                guard held.mediaKey == title.key else { return try fail(409, "watch_session_conflict", "Session in use.") }
                return try reply(200, ["ok": true, "session": lease(id, held, now: now)])
            }
            // A session that carries on by itself never takes the count from a newer start.
            if body["previousSessionId"] != nil {
                guard let previous = (body["previousSessionId"] as? String)?.lowercased(), previous != id else {
                    return try fail(400, "invalid_watch", "Invalid watch request.")
                }
                guard holder == previous, let old = leases[previous], old.cutoff == nil, old.mediaKey == title.key else {
                    return try fail(409, "watch_session_superseded",
                                    "Watch time is active on another device. Pause and play here to resume tracking.")
                }
            }
            // One session counts at a time. The newer one takes it from the older.
            if let old = holder, leases[old]?.closed == false { leases[old]?.cutoff = now }
            let fresh = Lease(mediaKey: title.key, group: title.group, issuedAt: now)
            leases[id] = fresh
            holder = id
            return try reply(201, ["ok": true, "session": lease(id, fresh, now: now)])
        case ("GET", "/live-guide"):
            return try raw(200, Data(Self.guide.utf8))
        case ("GET", "/sports"):
            return try raw(200, Data(Self.scores.utf8))
        default:
            break
        }

        if method == "GET", path.hasPrefix("/api/v1/loserboard/users/") {
            guard request.value(forHTTPHeaderField: "X-FilmDeck-Client") == "web-v1" else {
                return try fail(403, "forbidden", "This client is not allowed.")
            }
            guard request.value(forHTTPHeaderField: "Cookie") == nil, !request.httpShouldHandleCookies,
                  request.value(forHTTPHeaderField: "X-FilmDeck-Account") == nil else {
                return try fail(400, "cookie_sent", "A public request carried the session.")
            }
            if boardDown { return try fail(503, "watch_unavailable", "Watch time is unavailable right now.") }
            if boardBlink {
                profileReads += 1
                if profileReads == 3 {
                    return try fail(503, "watch_unavailable", "Watch time is unavailable right now.")
                }
            }
            let name = String(path.dropFirst("/api/v1/loserboard/users/".count))
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let (status, object) = boardProfile(name, cursor: query.first { $0.name == "historyCursor" }?.value) else {
                return try fail(404, "not_found", "That profile was not found.")
            }
            return try reply(status, object)
        }
        if method == "PUT", path.hasPrefix("/api/v1/watch/sessions/"), path.hasSuffix("/chunks") {
            guard signedIn, !expireSession else { return try signIn() }
            guard request.value(forHTTPHeaderField: "X-FilmDeck-Account") == user["id"] as? String else {
                return try fail(409, "account_changed", "The account changed.")
            }
            let id = String(path.dropFirst("/api/v1/watch/sessions/".count).dropLast("/chunks".count))
            guard var held = leases[id] else { return try fail(410, "watch_session_unavailable", "Session unavailable.") }
            guard Set(body.keys) == ["schema", "sequence", "intervals", "ended"], body["schema"] as? Int == 1,
                  let sequence = body["sequence"] as? Int, (1...1_024).contains(sequence),
                  let spans = body["intervals"] as? [[Int]], let ended = body["ended"] as? Bool,
                  spans.count <= 32, !spans.isEmpty || ended else {
                return try fail(400, "invalid_watch", "Invalid watch request.")
            }
            let now = Int(Date().timeIntervalSince1970 * 1000)
            let mark = "\(sequence)|\(spans)|\(ended)"
            func credit(_ amount: Int, replay: Bool) throws -> (Data, HTTPURLResponse) {
                try reply(200, ["ok": true, "creditedMs": amount, "replay": replay,
                                "active": holder == id && !held.closed && !watchElsewhere, "closed": held.closed,
                                "nextSequence": held.lastSequence + 1, "totalMs": ownTotal])
            }
            // The same receipt again is answered the same way and counts once.
            if let sent = held.receipts[sequence] {
                guard sent == mark else { return try fail(409, "watch_chunk_conflict", "That receipt was already sent.") }
                return try credit(held.credits[sequence] ?? 0, replay: true)
            }
            guard !held.closed else { return try fail(410, "watch_session_closed", "Session closed.") }
            guard sequence == held.lastSequence + 1 else { return try fail(409, "watch_sequence", "Out of order.") }
            var last = held.lastEnd
            var whole = 0
            var earned = 0
            let limit = max(min(held.issuedAt + 14_400_000, held.cutoff ?? Int.max, now) - held.issuedAt, 0)
            for span in spans {
                guard span.count == 2, span[0] >= 0, (1...30_000).contains(span[1] - span[0]) else {
                    return try fail(400, "invalid_watch", "Invalid watch request.")
                }
                guard span[0] >= last else { return try fail(409, "watch_interval_overlap", "Overlapping time.") }
                last = span[1]
                whole += span[1] - span[0]
                earned += max(min(span[1], limit) - min(span[0], limit), 0)
            }
            guard whole <= 30_000 else { return try fail(400, "invalid_watch", "Invalid watch request.") }
            held.lastSequence = sequence
            held.lastEnd = last
            held.closed = ended
            held.receipts[sequence] = mark
            held.credits[sequence] = earned
            leases[id] = held
            credited[held.group, default: 0] += earned
            return try credit(earned, replay: false)
        }
        if path.hasPrefix("/api/v1/my-imports/play/") {
            let key = String(path.dropFirst("/api/v1/my-imports/play/".count))
            let listed = driveShared && Self.sharedTitles.contains { $0.key == key }
            let requested = imports.contains { $0.mediaKey == key && $0.ready }
            guard !driveDown, listed || requested else {
                return try fail(404, "not_found", "There is no saved Drive copy for this title.")
            }
            return try reply(200, ["ok": true, "playbackPath": "/api/v1/shared-media/\(key)?v=7", "mimeType": "video/mp4"])
        }
        if path.hasPrefix("/api/v1/shared-media/") { return try media(request, url) }
        if path.hasPrefix("/api/v1/import-queue/") {
            let key = String(path.dropFirst("/api/v1/import-queue/".count))
            let imdb = String(key.split(separator: ":").first ?? "")
            guard let film = films[imdb] else { return try fail(404, "not_found", "That title was not found.") }
            let existing = imports.first { $0.mediaKey == key }
            if method == "GET" {
                return try reply(200, ["ok": true, "eligible": true, "job": ["status": existing?.status ?? "none"]])
            }
            if existing?.ready == true { return try reply(200, ["ok": true, "job": ["status": "ready"]]) }
            imports.removeAll { $0.mediaKey == key }
            stamp += 1
            let parts = key.split(separator: ":").compactMap { Int($0) }
            imports.insert(DriveItem(imdb: imdb, kind: film.isSeries ? "tv" : "movie",
                                     season: parts.count == 2 ? parts[0] : nil, episode: parts.count == 2 ? parts[1] : nil,
                                     mediaKey: key, title: film.title, year: film.year, updatedAt: stamp,
                                     generation: stamp, status: "queued"), at: 0)
            return try reply(200, ["ok": true, "job": ["status": "queued"]])
        }
        if method == "GET", path == "/" {
            // The site's own page, cut down to the part the app reads.
            let page = """
            <!doctype html><html><body><section class="legalPicker__pane" data-legal-pane="about"><p>About.</p></section>
            <section class="legalPicker__pane" data-legal-pane="contact" hidden><p>Write to
            <a href="mailto:hello@filmdeck.example">hello@filmdeck.example</a>.</p></section>
            <section class="legalPicker__pane" data-legal-pane="dmca" hidden>
            <a href="mailto:other@filmdeck.example">other@filmdeck.example</a></section></body></html>
            """
            return try raw(200, Data(page.utf8), headers: ["Content-Type": "text/html; charset=utf-8"])
        }
        if path.hasPrefix("/info/") {
            let id = String(path.dropFirst("/info/".count))
            guard let film = films[id] else { return try fail(404, "not_found", "That title was not found.") }
            var out: [String: Any] = [
                "imdb": id,
                "description": film.description ?? "",
                "duration": film.isSeries ? "47 min" : "2h 28m",
                "contentRating": film.isSeries ? "TV-MA" : "PG-13",
                "genre": film.genres ?? []
            ]
            if id == "tt1375666" {
                out["actor"] = "Leonardo DiCaprio, Joseph Gordon-Levitt, Elliot Page"
                out["director"] = "Christopher Nolan"
                out["description"] = "A thief who steals secrets through dreams is offered one last job: planting an idea."
                out["trailer"] = "https://www.youtube.com/embed/fixture_0001"
            }
            if id == "tt0903747" {
                out["actor"] = "Bryan Cranston, Aaron Paul, Anna Gunn"
                out["creator"] = "Vince Gilligan"
                out["description"] = "A chemistry teacher with a diagnosis turns to making drugs to provide for his family."
            }
            // Not the address the service promises, so never offered.
            if id == "tt0816692" { out["trailer"] = "https://www.youtube.com/embed/fixture_0002?autoplay=1" }
            if let credits = Self.people[id] {
                if out["actor"] == nil, !credits.cast.isEmpty { out["actor"] = credits.cast.joined(separator: ", ") }
                if out["director"] == nil, !credits.director.isEmpty {
                    out["director"] = credits.director.joined(separator: ", ")
                }
            }
            if film.isSeries { out["seasons"] = seasons(film) }
            return try reply(200, out)
        }
        if path.hasPrefix("/suggest/") {
            let term = String(path.dropFirst("/suggest/".count)).lowercased()
            if term == "fail" { return try fail(503, "service_unavailable", "Search is unavailable right now.") }
            let found = catalog.unique(catalog.rows.flatMap(\.movies)).filter { $0.title.lowercased().contains(term) }
            let matches: [[String: Any]] = found.prefix(8).map { film in
                var match: [String: Any] = ["id": film.id, "l": film.title, "qid": film.isSeries ? "tvSeries" : "movie"]
                if let year = film.year { match["y"] = year }
                if let poster = film.poster { match["i"] = ["imageUrl": poster] }
                return match
            }
            return try reply(200, ["d": matches])
        }
        if path.hasPrefix("/subtitles/") {
            return try reply(200, ["tracks": [["code": "eng", "label": "English", "tag": "en"]]])
        }
        if path.hasPrefix("/live/") {
            return try fail(503, "service_unavailable", "This channel is not available in test runs.")
        }
        if path.hasPrefix("/p/direct/") {
            return try fail(424, "no_direct_copy", "No direct copy.", headers: ["X-FilmDeck-Direct-Failure": "fixture"])
        }
        return try fail(404, "not_found", "This endpoint does not exist.")
    }
}

// What one load of the scripted outside source does.
enum OutsideStep: String {
    // Names its file and plays from the spot it was given.
    case plays
    // The page says no picture came in its window.
    case stuck
    // The page is here and never says anything.
    case quiet
    // The page never gets here.
    case absent
    // Plays for six seconds, then stops moving.
    case stalls
    // Plays, and fails a moment after it is paused.
    case wilts
    // The file is in the wrong language.
    case dub
    // The page stops on this phone.
    case drops
    // The page moves by itself to a file FilmDeck ruled out for the title.
    case strays
}

// The outside source for scripted test runs. Each load takes the next step
// of the script, and loads after the last step play.
@MainActor
final class OutsideStage {
    private var steps: [OutsideStep]
    private let beat: Duration
    // What FilmDeck's page says about the title's servers on every load.
    private let rule: ServerRule
    private(set) var made: [ScriptedSurface] = []

    init(_ steps: [OutsideStep], beat: Duration = .milliseconds(500), rule: ServerRule = .open) {
        self.steps = steps
        self.beat = beat
        self.rule = rule
    }

    // The ruling in flags such as --player-excluded=aurora --player-preferred=nebula,
    // in the words FilmDeck's headers use.
    static func rule(in arguments: [String]) -> ServerRule {
        func value(_ flag: String) -> String? {
            arguments.first { $0.hasPrefix(flag) }.map { String($0.dropFirst(flag.count)) }
        }
        return ServerRule(excluded: value("--player-excluded="), preferred: value("--player-preferred="))
    }

    // The script in a flag such as --player-outside=stuck,plays.
    static func steps(in arguments: [String]) -> [OutsideStep]? {
        let flag = "--player-outside="
        guard let found = arguments.first(where: { $0.hasPrefix(flag) }) else { return nil }
        return found.dropFirst(flag.count).split(separator: ",").compactMap { OutsideStep(rawValue: String($0)) }
    }

    func surface(_ url: URL, _ server: WebServer, _ start: Double) -> any OutsideSurface {
        let step = steps.isEmpty ? OutsideStep.plays : steps.removeFirst()
        let fresh = ScriptedSurface(step: step, url: url, server: server, start: start, beat: beat, rule: rule)
        made.append(fresh)
        return fresh
    }
}

// One scripted load. It speaks the same messages as FilmDeck's page, on a
// later turn like the page does, and goes quiet once it is torn down.
@MainActor
final class ScriptedSurface: OutsideSurface {
    var onEvent: ((ShellEvent) -> Void)?
    var onFailure: ((String, Bool) -> Void)?
    var onRule: ((ServerRule) -> Void)?
    private(set) var arrived = false
    private(set) var ended = false
    private(set) var commands: [String] = []
    let step: OutsideStep
    let url: URL
    let server: WebServer
    // The file this load answers with. Like FilmDeck, it answers a request
    // for a ruled out file with the one it plays instead.
    let file: WebServer
    private let rule: ServerRule
    private let length = 2_820.0
    private let first: Double
    private var time: Double
    private var paused = false
    private var muted: Bool
    private var rest = 0
    private var work: Task<Void, Never>?

    init(step: OutsideStep, url: URL, server: WebServer, start: Double, beat: Duration, rule: ServerRule = .open) {
        self.step = step
        self.url = url
        self.server = server
        self.rule = rule
        let answer = rule.stand(in: server).file
        // A page that strays ends up on a file the ruling left out.
        file = step == .strays ? (WebServer.files.first { rule.excluded.contains($0) } ?? answer) : answer
        // Like the page, it resumes only from five seconds in.
        first = start >= 5 ? start.rounded(.down) : 0
        time = first
        muted = url.absoluteString.contains("fd-muted=1")
        work = Task { [weak self] in
            var beats = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: beat)
                guard !Task.isCancelled, let self, !self.ended else { return }
                beats += 1
                self.turn(beats)
            }
        }
    }

    private func turn(_ beat: Int) {
        if step != .absent { arrived = true }
        // The ruling comes with the page's first answer, ahead of anything it says.
        if beat == 1, step != .absent { onRule?(rule) }
        switch step {
        case .absent, .quiet:
            break
        case .stuck:
            if beat == 2 { onEvent?(.failed("no-progress")) }
        case .dub:
            if beat == 1 {
                onEvent?(.server(file.rawValue))
                onEvent?(.failed("wrong-language"))
            }
        case .drops:
            if beat == 1 { onFailure?("page-stopped", false) }
        case .plays, .stalls, .wilts, .strays:
            if beat == 1 {
                onEvent?(.server(file.rawValue))
                onEvent?(.state(time: time, duration: length, paused: false, muted: muted))
                return
            }
            if step == .stalls, time >= first + 6 { return }
            if paused {
                rest += 1
                if step == .wilts, rest == 2 { onEvent?(.failed("stalled")) }
                return
            }
            time = min(time + 0.5, length)
            onEvent?(.progress(time: time, duration: length, ended: false))
            if beat == 4 { onEvent?(.good) }
        }
    }

    func tap() {
        commands.append("tap")
    }

    func command(_ name: String, time target: Double?, value: Any?) {
        guard !ended else { return }
        commands.append(name)
        switch name {
        case "pause":
            paused = true
            rest = 0
        case "play":
            paused = false
        case "seek":
            if let target { time = min(max(target, 0), length) }
        case "setMuted":
            if let quiet = value as? Bool { muted = quiet }
        default:
            return
        }
        let event = ShellEvent.state(time: time, duration: length, paused: paused, muted: muted)
        Task { [weak self] in
            guard let self, !self.ended else { return }
            self.onEvent?(event)
        }
    }

    func hush() {
        commands.append("hush")
    }

    func teardown() {
        ended = true
        work?.cancel()
        work = nil
        onEvent = nil
        onFailure = nil
        onRule = nil
    }
}
#endif
