import Foundation

enum SectionKind: String, CaseIterable, Identifiable {
    case movies, tv, anime, documentaries
    var id: String { rawValue }
    var label: String {
        switch self {
        case .movies: return "Movies"
        case .tv: return "TV Shows"
        case .anime: return "Anime"
        case .documentaries: return "Docs"
        }
    }
}

struct Episode: Codable, Hashable, Identifiable {
    let n: Int
    var title: String?
    var overview: String?
    var thumbnail: String?
    var runtime: String?
    var released: String?
    var id: Int { n }
}

struct Season: Codable, Hashable, Identifiable {
    let n: Int
    var eps: Int?
    var episodes: [Episode]?
    var id: Int { n }
    var label: String { n == 0 ? "Specials" : "Season \(n)" }
    var entries: [Episode] {
        if let episodes, !episodes.isEmpty {
            return episodes.filter { (0...9999).contains($0.n) }.sorted { $0.n < $1.n }
        }
        guard let eps, (1...9999).contains(eps) else { return [] }
        return (1...eps).map { Episode(n: $0) }
    }
}

struct Film: Codable, Identifiable, Hashable {
    let imdb: String
    let title: String
    var year: Int?
    var kind: String?
    var poster: String?
    var genres: [String]?
    var rating: Double?
    var description: String?
    var seasons: [Season]?
    // The release day, or a show's premiere, as the service gives it: 2026-12-18.
    var released: String?

    var id: String { imdb }
    var isSeries: Bool { kind == "tv" }
    var valid: Bool { Site.validID(imdb) && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var kindLabel: String { isSeries ? "Series" : "Movie" }
    // The facts line under a title: year, score and up to two genres.
    var meta: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        if let rating, rating > 0 {
            parts.append("\u{2605} " + rating.formatted(.number.precision(.fractionLength(1))))
        }
        parts.append(contentsOf: (genres ?? []).prefix(2))
        return parts.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
    var caption: String {
        var parts: [String] = []
        if let year { parts.append(String(year)) }
        parts.append(kindLabel)
        return parts.joined(separator: " \u{00B7} ")
    }
    var releaseDate: Date? {
        let parts = (released ?? "").split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2],
              (1900...2200).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        return Calendar.current.date(from: DateComponents(year: year, month: month, day: day))
    }
    // The release day in words, for rows that are ordered by it.
    var releaseLabel: String? { releaseDate?.formatted(.dateTime.month(.abbreviated).day().year()) }
    var logo: URL? { Site.image("https://images.metahub.space/logo/medium/\(imdb)/img") }
    var backdrop: URL? { Site.image("https://images.metahub.space/background/medium/\(imdb)/img") }
    var alternatePoster: URL? { Site.image("https://images.metahub.space/poster/medium/\(imdb)/img") }
    func artwork(width: Int) -> URL? {
        guard let url = Site.image(poster) else { return alternatePoster }
        guard url.host == "m.media-amazon.com" else { return url }
        return Site.image(url.absoluteString.replacingOccurrences(of: "._V1_.jpg", with: "._V1_QL85_UX\(width)_.jpg"))
    }
}

struct Details: Decodable {
    let imdb: String
    var description: String?
    var background: String?
    var duration: String?
    var contentRating: String?
    var actor: String?
    var director: String?
    var creator: String?
    var seasons: [Season]?
    var genre: [String]?
    var trailer: String?
}

// A trailer is only ever a YouTube video the service named by its id. The
// app never opens or plays it: the viewer can copy its link, and that is all.
// Anything but the exact address the service promises is not a trailer.
enum Trailer {
    static func link(_ text: String?) -> URL? {
        guard let text, text.utf8.count <= 64,
              let match = text.range(of: #"^https://www\.youtube\.com/embed/[A-Za-z0-9_-]{6,20}\z"#, options: .regularExpression),
              match == text.startIndex..<text.endIndex else { return nil }
        let id = String(text.dropFirst("https://www.youtube.com/embed/".count))
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "www.youtube.com"
        parts.path = "/watch"
        parts.queryItems = [URLQueryItem(name: "v", value: id)]
        return parts.url
    }
}

struct Selection: Identifiable, Hashable {
    let film: Film
    let season: Int
    let episode: Int
    init(_ film: Film, season: Int = 1, episode: Int = 1) {
        self.film = film
        self.season = season
        self.episode = episode
    }
    var id: String { film.isSeries ? "\(film.imdb)|tv|S\(season)E\(episode)" : "\(film.imdb)|movie" }
    var label: String { film.isSeries ? "S\(season) E\(episode)" : "" }
    var heading: String { label.isEmpty ? film.title : film.title + " \u{00B7} " + label }
    var valid: Bool {
        film.valid && (!film.isSeries || ((0...999).contains(season) && (0...9999).contains(episode)))
    }
    // Drive keys name a movie, or one numbered episode. Specials have none.
    var importKey: String? {
        guard valid else { return nil }
        guard film.isSeries else { return film.imdb }
        guard (1...999).contains(season), (1...9999).contains(episode) else { return nil }
        return "\(film.imdb):\(season):\(episode)"
    }
    var url: URL? {
        guard valid else { return nil }
        let query = film.isSeries ? "?s=\(season)&e=\(episode)" : ""
        return URL(string: "\(Site.base)/t/\(film.imdb)\(query)")
    }
}

struct Shelf: Decodable, Identifiable {
    let id: String
    let title: String
    let group: String
    let movies: [Film]
}

struct Catalog: Decodable {
    let excluded: Set<String>
    let rows: [Shelf]
    static func bundled() throws -> Catalog {
        guard let url = Bundle.main.url(forResource: "Catalog", withExtension: "json") else {
            throw URLError(.fileDoesNotExist)
        }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func unique(_ films: [Film]) -> [Film] {
        var seen = Set<String>()
        return films.filter { $0.valid && !excluded.contains($0.imdb) && seen.insert($0.imdb).inserted }
    }

    // Titles the service sent, as it sent them: each real title once, in its
    // order. The service decides what it lists, so nothing else is left out.
    func distinct(_ films: [Film]) -> [Film] {
        var seen = Set<String>()
        return films.filter { $0.valid && seen.insert($0.imdb).inserted }
    }

    func collection(_ id: String) -> [Film] { rows.first { $0.id == id }?.movies ?? [] }

    // Titles this phone already knows come first, then what the service found.
    func results(for input: String, including remote: [Film], known: [Film] = []) -> [Film] {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let local = (rows.flatMap(\.movies) + known).filter { $0.title.localizedStandardContains(query) }
        let all = distinct(local + remote)
        return all.filter { $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame }
            + all.filter { $0.title.localizedCaseInsensitiveCompare(query) != .orderedSame }
    }
}

struct Suggestions: Decodable {
    struct Match: Decodable {
        struct Picture: Decodable { let imageUrl: String? }
        let id: String
        let l: String
        var y: Int?
        var i: Picture?
        var qid: String?
        var kind: String?
        var film: Film? {
            let type = qid?.lowercased() ?? ""
            guard type != "tvepisode", Site.image(i?.imageUrl) != nil else { return nil }
            let tv = ["tvseries", "tvminiseries"].contains(type)
                || (kind == "tv" && !["tvspecial", "tvmovie", "tvshort"].contains(type))
            return Film(imdb: id, title: l, year: y, kind: tv ? "tv" : "movie", poster: i?.imageUrl)
        }
    }
    let d: [Match]
}

enum Site {
    static let host = "movies.navideck.xyz"
    static let base = "https://" + host
    static let home = URL(string: base + "/")!

    static func validID(_ id: String) -> Bool {
        id.range(of: #"^tt[0-9]{6,10}\z"#, options: .regularExpression) != nil
    }
    static func https(_ url: URL) -> Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }
    static func firstParty(_ url: URL) -> Bool { https(url) && url.host == host }
    static func image(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), https(url), let domain = url.host else { return nil }
        if domain == host { return url.path.hasPrefix("/live-logo/") ? url : nil }
        let allowed = ["m.media-amazon.com", "images.metahub.space", "image.tmdb.org", "static.tvmaze.com", "a.espncdn.com"]
        return allowed.contains(domain) ? url : nil
    }

    // Replaced with fixtures in tests. Set once at launch, before any request.
    static var transport: any Transport = NetworkTransport()

    static func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        guard let url = request.url, firstParty(url) else { throw URLError(.badURL) }
        let (data, http) = try await transport.send(request)
        guard http.statusCode == 200 else { throw APIError(data: data, response: http) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func get<T: Decodable>(_ path: String) async throws -> T {
        guard let url = URL(string: base + path), firstParty(url) else { throw URLError(.badURL) }
        return try await send(URLRequest(url: url))
    }
    // The raw answer, for lists that are read entry by entry.
    static func data(_ path: String) async throws -> Data {
        guard let url = URL(string: base + path), firstParty(url) else { throw URLError(.badURL) }
        let (data, http) = try await transport.send(URLRequest(url: url))
        guard http.statusCode == 200 else { throw APIError(data: data, response: http) }
        return data
    }
    static func search(_ input: String) async throws -> [Film] {
        guard let text = input.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw URLError(.badURL)
        }
        let result: Suggestions = try await get("/suggest/\(text)?v=6")
        return result.d.compactMap(\.film)
    }
    static func info(_ film: Film) async throws -> Details {
        guard film.valid else { throw URLError(.badURL) }
        let result: Details = try await get("/info/\(film.imdb)?kind=\(film.isSeries ? "tv" : "movie")")
        guard result.imdb == film.imdb else { throw URLError(.cannotParseResponse) }
        return result
    }
}
