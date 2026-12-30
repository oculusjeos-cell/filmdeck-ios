import Foundation
import Observation
import WebKit

// FilmDeck's guest library has numeric years. Its account wire format uses text.
struct Record: Codable, Identifiable {
    let imdb: String
    let title: String
    let kind: String?
    var year: String?
    var poster: String?
    var season: Int?
    var episode: Int?
    var progress: Double?
    var ts: Double?
    var status: String?
    var id: String { selection.id }
    var film: Film {
        Film(imdb: imdb, title: title, year: year.flatMap(Int.init), kind: kind, poster: poster)
    }
    var selection: Selection { Selection(film, season: season ?? 1, episode: episode ?? 1) }
    var ready: Bool { status == "ready" }
    var statusLabel: String? {
        switch status {
        case "ready": return "Ready to play"
        case "working": return "Saving to Drive"
        case "queued": return "Queued"
        case "failed": return "Download failed"
        default: return nil
        }
    }

    init(_ item: Selection) {
        imdb = item.film.id
        title = item.film.title
        year = item.film.year.map(String.init)
        kind = item.film.isSeries ? "tv" : "movie"
        poster = Site.image(item.film.poster)?.absoluteString
        season = item.film.isSeries ? item.season : nil
        episode = item.film.isSeries ? item.episode : nil
        ts = floor(Date().timeIntervalSince1970 * 1000)
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        imdb = try box.decode(String.self, forKey: .imdb)
        title = try box.decode(String.self, forKey: .title)
        kind = try box.decodeIfPresent(String.self, forKey: .kind)
        if let number = try? box.decode(Int.self, forKey: .year) {
            year = String(number)
        } else {
            year = try box.decodeIfPresent(String.self, forKey: .year)
        }
        poster = try box.decodeIfPresent(String.self, forKey: .poster)
        season = try box.decodeIfPresent(Int.self, forKey: .season)
        episode = try box.decodeIfPresent(Int.self, forKey: .episode)
        progress = try box.decodeIfPresent(Double.self, forKey: .progress)
        ts = try box.decodeIfPresent(Double.self, forKey: .ts)
        status = try box.decodeIfPresent(String.self, forKey: .status)
        guard selection.url != nil else { throw URLError(.cannotParseResponse) }
    }
}

struct LibraryData: Codable {
    var watchLater: [Record] = []
    var continueWatching: [Record] = []
    var history: [Record] = []
}

struct Account: Decodable { let id: String; let username: String }
private struct SessionResponse: Decodable { let user: Account }
private struct LibraryResponse: Decodable { let revision: Int; let library: LibraryData }
private struct ImportResponse: Decodable { let imports: [Record] }

struct SavedChange: Encodable {
    let key: String
    let entry: Record?
    enum CodingKeys: String, CodingKey { case key, collection, entry }
    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode("watchLater", forKey: .collection)
        try box.encode(key, forKey: .key)
        // Omitting the entry and sending an explicit null have different meanings.
        try box.encode(entry, forKey: .entry)
    }
}

@MainActor @Observable
final class Library {
    private(set) var account: Account?
    private(set) var data = LibraryData()
    private(set) var downloads: [Record] = []
    private(set) var busy = false
    var warning: String?
    var downloadError = false
    private var guest = LibraryData()
    private let defaults: UserDefaults?
    private let guestKey = "guestLibrary"
    private var generation = 0
    private var deviceID: UUID?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        if let bytes = defaults?.data(forKey: guestKey) {
            do { guest = try JSONDecoder().decode(LibraryData.self, from: bytes) }
            catch { warning = "Could not read this iPhone’s library." }
        }
        data = guest
        deviceID = defaults?.string(forKey: "importDevice").flatMap(UUID.init(uuidString:))
    }

    func saved(_ film: Film) -> Bool { data.watchLater.contains { $0.imdb == film.id } }
    func resume(_ film: Film) -> Selection {
        guard let latest = data.continueWatching.first(where: { $0.imdb == film.id }) else { return Selection(film) }
        return Selection(film, season: latest.season ?? 1, episode: latest.episode ?? 1)
    }
    func progress(_ item: Selection) -> Double? {
        data.continueWatching.first { $0.id == item.id }?.progress
    }

    func storeGuest(_ updated: LibraryData) {
        do {
            let bytes = try JSONEncoder().encode(updated)
            defaults?.set(bytes, forKey: guestKey)
            guest = updated
            if account == nil { data = guest }
        } catch { warning = "Could not save changes on this iPhone." }
    }
    func updateDevice(_ text: String) {
        guard let id = UUID(uuidString: text) else { return }
        deviceID = id
        defaults?.set(id.uuidString, forKey: "importDevice")
    }
    var guestSaves: [Record] { guest.watchLater }

    // WebKit owns sign-in, logout and password handling. Use only FilmDeck's
    // secure host cookie for same-host API calls. The session refuses redirects.
    private func request(_ path: String, accountID: String? = nil) async -> URLRequest {
        var req = URLRequest(url: Site.home.appendingPathComponent("api/v1/" + path))
        req.setValue("web-v1", forHTTPHeaderField: "X-FilmDeck-Client")
        req.setValue(accountID, forHTTPHeaderField: "X-FilmDeck-Account")
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { values in
                continuation.resume(returning: values)
            }
        }
        if let cookie = cookies.first(where: {
            $0.domain == Site.host && $0.name == "__Host-filmdeck-session" && $0.isSecure && $0.isHTTPOnly
        }) {
            req.setValue(HTTPCookie.requestHeaderFields(with: [cookie])["Cookie"], forHTTPHeaderField: "Cookie")
        }
        return req
    }

    func refresh() async {
        guard defaults != nil, !busy else { return }
        generation += 1
        let current = generation
        if warning?.hasPrefix("Sync") == true { warning = nil }
        do {
            let auth = await request("auth/me")
            guard generation == current else { return }
            if auth.value(forHTTPHeaderField: "Cookie") != nil {
                let result: SessionResponse = try await Site.send(auth)
                guard generation == current else { return }
                if account?.id != result.user.id {
                    data = LibraryData()
                    downloads = []
                    downloadError = false
                }
                account = result.user
                let snapshot: LibraryResponse = try await Site.send(await request("library", accountID: result.user.id))
                guard generation == current else { return }
                data = snapshot.library
            } else {
                if account != nil {
                    downloads = []
                    downloadError = false
                }
                account = nil
                data = guest
            }
        } catch let error as Site.HTTPError where error.status == 401 || error.status == 409 {
            guard generation == current else { return }
            account = nil
            data = guest
            downloads = []
            downloadError = false
            warning = "Sync paused. Sign in again."
            return
        } catch {
            if generation == current && !Task.isCancelled { warning = "Sync unavailable. Pull down to retry." }
            return
        }
        guard generation == current else { return }
        await fetchDownloads()
    }

    func fetchDownloads() async {
        guard defaults != nil, deviceID != nil || account != nil else { return }
        let current = generation
        downloadError = false
        do {
            var req = await request("my-imports", accountID: account?.id)
            req.setValue(deviceID?.uuidString.lowercased(), forHTTPHeaderField: "X-FilmDeck-Device")
            let result: ImportResponse = try await Site.send(req)
            if generation == current { downloads = result.imports }
        } catch {
            if generation == current && !Task.isCancelled { downloadError = true }
        }
    }

    func toggle(_ item: Selection) async {
        guard !busy, item.url != nil else { return }
        let removing = saved(item.film)
        guard removing || data.watchLater.count < 200 else {
            warning = "Your saved list is full. Remove a title to add another."
            return
        }
        generation += 1
        warning = nil
        guard let account else {
            var updated = guest
            if removing { updated.watchLater.removeAll { $0.imdb == item.film.id } }
            else { updated.watchLater.insert(Record(item), at: 0) }
            storeGuest(updated)
            return
        }
        busy = true
        defer { busy = false }
        let change = SavedChange(key: item.film.id, entry: removing ? nil : Record(item))
        do {
            let req = await request("library", accountID: account.id)
            for attempt in 0..<2 {
                let current: LibraryResponse = try await Site.send(req)
                var patch = req
                patch.httpMethod = "PATCH"
                patch.setValue(Site.base, forHTTPHeaderField: "Origin")
                patch.setValue("application/json", forHTTPHeaderField: "Content-Type")
                patch.setValue("\"\(current.revision)\"", forHTTPHeaderField: "If-Match")
                patch.httpBody = try JSONEncoder().encode(["changes": [change]])
                do {
                    let result: LibraryResponse = try await Site.send(patch)
                    data = result.library
                    return
                } catch let error as Site.HTTPError where error.status == 412 && attempt == 0 {
                    continue
                }
            }
        } catch { warning = "Could not update your saved list. Try again." }
    }
}
