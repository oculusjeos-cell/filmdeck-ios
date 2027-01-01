import Foundation
import Observation
import CryptoKit

// FilmDeck's guest library has numeric years. Its account wire format uses text.
struct Record: Codable, Identifiable, Equatable {
    let imdb: String
    let title: String
    let kind: String?
    var year: String?
    var poster: String?
    var season: Int?
    var episode: Int?
    var progress: Double?
    var ts: Double?
    var elapsedSec: Double?
    var durationSec: Double?
    var posAt: Double?

    var id: String { selection.id }
    var film: Film {
        Film(imdb: imdb, title: title, year: year.flatMap(Int.init), kind: kind, poster: poster)
    }
    var selection: Selection { Selection(film, season: season ?? 1, episode: episode ?? 1) }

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
        elapsedSec = try box.decodeIfPresent(Double.self, forKey: .elapsedSec)
        durationSec = try box.decodeIfPresent(Double.self, forKey: .durationSec)
        posAt = try box.decodeIfPresent(Double.self, forKey: .posAt)
        guard selection.valid else { throw URLError(.cannotParseResponse) }
    }

    // A title this far along counts as watched and leaves Continue Watching.
    static let finished = 0.95

    // Watched to the end, as the site counts it: a mark with no position, or
    // a position near the end. A title stopped half way is not watched.
    var completed: Bool {
        let fraction = progress ?? ((durationSec ?? 0) > 0 ? (elapsedSec ?? 0) / (durationSec ?? 1) : 0)
        if fraction <= 0 && (elapsedSec ?? 0) <= 0 { return progress == nil && elapsedSec == nil }
        if fraction >= 0.9 { return true }
        guard let durationSec, let elapsedSec, durationSec > 0 else { return false }
        return fraction >= 0.5 && durationSec - elapsedSec <= 120
    }

    // Seconds to resume from, when the record has a measured position.
    var resumeSeconds: Double? {
        if let progress, progress >= Self.finished { return nil }
        if let elapsedSec, elapsedSec > 5 { return elapsedSec }
        if let progress, let durationSec, progress > 0, durationSec > 0 {
            let seconds = progress * durationSec
            return seconds > 5 ? seconds : nil
        }
        return nil
    }
}

enum Stack: String, CaseIterable, Codable {
    case watchLater, continueWatching, history

    var limit: Int {
        switch self {
        case .watchLater: return 200
        case .continueWatching: return 20
        case .history: return 1000
        }
    }
    // Saved titles are keyed by title. Progress and history are per episode.
    func key(_ record: Record) -> String { self == .watchLater ? record.imdb : record.id }
}

private struct LossyRecord: Decodable {
    let value: Record?
    init(from decoder: Decoder) throws { value = try? Record(from: decoder) }
}

// A choice that follows the account to its other devices: how titles play
// under "playback", and one title's own choices under its IMDb id. Each part
// of a title's entry carries the moment it was chosen, so the newest wins.
struct Preference: Codable, Equatable {
    var ts: Int
    var audio: String?
    var captions: String?
    var captionsAt: Int?
    var edition: String?
    var editionAt: Int?
    var alert: String?
    var alertAt: Int?

    static let playback = "playback"

    // Takes the parts of a newer choice and keeps the rest.
    func merged(with next: Preference, title: Bool) -> Preference {
        var out = self
        out.ts = max(ts, next.ts)
        guard title else {
            if next.ts >= ts {
                out.audio = next.audio ?? audio
                out.captions = next.captions ?? captions
            }
            return out
        }
        if let value = next.captions, let at = next.captionsAt, at >= captionsAt ?? 0 {
            out.captions = value
            out.captionsAt = at
        }
        if let value = next.edition, let at = next.editionAt, at >= editionAt ?? 0 {
            out.edition = value
            out.editionAt = at
        }
        if let value = next.alert, let at = next.alertAt, at >= alertAt ?? 0 {
            out.alert = value
            out.alertAt = at
        }
        return out
    }
}

private struct LossyPreference: Decodable {
    let value: Preference?
    init(from decoder: Decoder) throws { value = try? Preference(from: decoder) }
}

struct LibraryData: Codable, Equatable {
    var watchLater: [Record] = []
    var continueWatching: [Record] = []
    var history: [Record] = []
    var preferences: [String: Preference] = [:]
    // Records the service or the phone held that this app could not read.
    var rejected = 0

    enum CodingKeys: String, CodingKey { case watchLater, continueWatching, history, preferences }

    init() {}

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        var unreadable = 0
        var lists: [Stack: [Record]] = [:]
        for (stack, key) in [(Stack.watchLater, CodingKeys.watchLater),
                             (Stack.continueWatching, CodingKeys.continueWatching),
                             (Stack.history, CodingKeys.history)] {
            let items = try box.decodeIfPresent([LossyRecord].self, forKey: key) ?? []
            unreadable += items.filter { $0.value == nil }.count
            lists[stack] = items.compactMap(\.value)
        }
        watchLater = lists[.watchLater] ?? []
        continueWatching = lists[.continueWatching] ?? []
        history = lists[.history] ?? []
        let choices = (try? box.decodeIfPresent([String: LossyPreference].self, forKey: .preferences)) ?? [:]
        for (key, choice) in choices {
            if let value = choice.value, key == Preference.playback || Site.validID(key) {
                preferences[key] = value
            } else {
                unreadable += 1
            }
        }
        rejected = unreadable
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(watchLater, forKey: .watchLater)
        try box.encode(continueWatching, forKey: .continueWatching)
        try box.encode(history, forKey: .history)
        if !preferences.isEmpty { try box.encode(preferences, forKey: .preferences) }
    }

    subscript(stack: Stack) -> [Record] {
        get {
            switch stack {
            case .watchLater: return watchLater
            case .continueWatching: return continueWatching
            case .history: return history
            }
        }
        set {
            switch stack {
            case .watchLater: watchLater = newValue
            case .continueWatching: continueWatching = newValue
            case .history: history = newValue
            }
        }
    }

    var isEmpty: Bool { watchLater.isEmpty && continueWatching.isEmpty && history.isEmpty }

    mutating func apply(_ change: LibraryChange) {
        if let choice = change.preference {
            let title = change.key != Preference.playback
            preferences[change.key] = preferences[change.key]?.merged(with: choice, title: title) ?? choice
            return
        }
        var list = self[change.collection]
        let existing = list.firstIndex { change.collection.key($0) == change.key }
        list.removeAll { change.collection.key($0) == change.key }
        if let entry = change.entry {
            let slot = change.index ?? 0
            list.insert(entry, at: min(max(slot, 0), list.count))
            if list.count > change.collection.limit { list.removeLast(list.count - change.collection.limit) }
        } else if existing == nil {
            return
        }
        self[change.collection] = list
    }
}

struct LibraryChange: Encodable, Equatable {
    let collection: Stack
    let key: String
    let entry: Record?
    // Where a restored record returns on this phone. Never sent.
    var index: Int?
    // A synced choice instead of a record. It carries only the parts that
    // changed, and the service keeps the rest.
    var preference: Preference?

    init(collection: Stack, key: String, entry: Record?, index: Int? = nil) {
        self.collection = collection
        self.key = key
        self.entry = entry
        self.index = index
    }

    init(preference: Preference, key: String) {
        collection = .history
        self.key = key
        entry = nil
        self.preference = preference
    }

    enum CodingKeys: String, CodingKey { case collection, key, entry }
    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        if let preference {
            try box.encode("preferences", forKey: .collection)
            try box.encode(key, forKey: .key)
            try box.encode(preference, forKey: .entry)
            return
        }
        try box.encode(collection.rawValue, forKey: .collection)
        try box.encode(key, forKey: .key)
        // Omitting the entry and sending an explicit null have different meanings.
        try box.encode(entry, forKey: .entry)
    }
}

// Works out a change from the library as it stands when the change is sent.
typealias Plan = @MainActor (LibraryData) -> [LibraryChange]

// Whether a planned change found room for what it adds.
@MainActor
final class Room {
    var full = false
}

// What a planned removal took, with each record's place, for Undo.
@MainActor
final class Taken {
    var records: [(Int, Record)] = []
}

struct Account: Codable, Equatable {
    let id: String
    let username: String
    var email: String?
}

struct Notice: Equatable {
    let text: String
    var error = false
}

struct Undo: Equatable {
    let stack: Stack
    let records: [(Int, Record)]
    static func == (a: Undo, b: Undo) -> Bool {
        a.stack == b.stack && a.records.map(\.1) == b.records.map(\.1)
    }
    // Several episodes of one show are still one title.
    var label: String {
        Set(records.map(\.1.imdb)).count == 1 ? "Removed \(records[0].1.title)" : "Removed \(records.count) titles"
    }
}

// One Drive request as the service lists it.
struct DriveItem: Decodable, Identifiable, Equatable {
    struct Amount: Decodable, Equatable {
        var phase: String?
        var loaded: Double?
        var total: Double?
    }
    let imdb: String
    var kind: String?
    var season: Int?
    var episode: Int?
    let mediaKey: String
    var title: String
    var year: Int?
    var updatedAt: Int?
    var generation: Int?
    var status: String
    var attempt: Int?
    var progress: Amount?
    var waitingFor: String?
    var reason: String?

    var id: String { mediaKey }

    enum CodingKeys: String, CodingKey {
        case imdb, kind, season, episode, mediaKey, title, year, updatedAt, generation, status, attempt, progress, waitingFor, reason
    }

    init(imdb: String, kind: String? = "movie", season: Int? = nil, episode: Int? = nil, mediaKey: String,
         title: String, year: Int? = nil, updatedAt: Int? = nil, generation: Int? = nil, status: String,
         attempt: Int? = nil, progress: Amount? = nil, waitingFor: String? = nil, reason: String? = nil) {
        self.imdb = imdb
        self.kind = kind
        self.season = season
        self.episode = episode
        self.mediaKey = mediaKey
        self.title = title
        self.year = year
        self.updatedAt = updatedAt
        self.generation = generation
        self.status = status
        self.attempt = attempt
        self.progress = progress
        self.waitingFor = waitingFor
        self.reason = reason
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        // A whole number the service must get back exactly. Anything else is unknown.
        func whole(_ key: CodingKeys) -> Int? {
            if let value = try? box.decode(Int.self, forKey: key) { return value }
            return nil
        }
        imdb = try box.decode(String.self, forKey: .imdb)
        mediaKey = try box.decode(String.self, forKey: .mediaKey)
        title = (try? box.decode(String.self, forKey: .title)) ?? ""
        status = try box.decode(String.self, forKey: .status)
        kind = try? box.decode(String.self, forKey: .kind)
        season = whole(.season)
        episode = whole(.episode)
        year = whole(.year).flatMap { $0 > 0 ? $0 : nil }
        updatedAt = whole(.updatedAt)
        generation = whole(.generation)
        attempt = whole(.attempt)
        progress = try? box.decode(Amount.self, forKey: .progress)
        waitingFor = try? box.decode(String.self, forKey: .waitingFor)
        reason = try? box.decode(String.self, forKey: .reason)
        guard Site.validID(imdb), mediaKey.hasPrefix(imdb) else { throw URLError(.cannotParseResponse) }
    }

    var isSeries: Bool { kind == "tv" }
    var ready: Bool { status == "ready" }
    var failed: Bool { status == "failed" }
    var active: Bool { status == "queued" || status == "working" }
    // The service accepts a cancel or a dismissal only for the exact request it listed.
    var canCancel: Bool { active && generation != nil }
    var canDismiss: Bool { failed && generation != nil && updatedAt != nil }

    var fraction: Double? {
        guard status == "working", let loaded = progress?.loaded, let total = progress?.total, total > 0 else { return nil }
        return min(max(loaded / total, 0), 1)
    }

    var stateLabel: String {
        switch status {
        case "ready": return "Ready to play"
        case "queued": return waitingFor == "retry" ? "Retrying soon" : "Queued"
        case "working":
            if waitingFor == "retry" { return "Retrying" }
            if let fraction { return "Saving \(Int((fraction * 100).rounded()))%" }
            return "Saving to Drive"
        case "failed":
            switch reason {
            case "incompatible-format": return "Format not supported"
            case "sources-exhausted": return "No source found"
            default: return "Could not save"
            }
        default: return "Unknown"
        }
    }

    func selection(known: [String: Film]) -> Selection {
        let base = known[imdb]
        let film = Film(imdb: imdb, title: title.isEmpty ? (base?.title ?? "Untitled") : title,
                        year: year ?? base?.year, kind: isSeries ? "tv" : "movie", poster: base?.poster,
                        genres: base?.genres, rating: base?.rating, description: base?.description, seasons: base?.seasons)
        return Selection(film, season: season ?? 1, episode: episode ?? 1)
    }
}

enum DriveOutcome: Equatable {
    case queued, ready
    case unavailable(String)
    case failed(String)
}

// What the service says after a sign-in or a session check. A session it
// calls persistent lasts until it is signed out or revoked.
private struct SessionResponse: Decodable {
    let user: Account
    var persistent: Bool?
    // Milliseconds since 1970.
    var expiresAt: Double?

    private enum CodingKeys: String, CodingKey { case user, persistent, expiresAt }

    init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        user = try box.decode(Account.self, forKey: .user)
        persistent = try? box.decodeIfPresent(Bool.self, forKey: .persistent)
        if let number = try? box.decodeIfPresent(Double.self, forKey: .expiresAt) {
            expiresAt = number
        } else if let text = try? box.decodeIfPresent(String.self, forKey: .expiresAt) {
            expiresAt = Double(text)
        }
    }
}
private struct LibraryResponse: Decodable { let revision: Int; let library: LibraryData }
private struct ImportList: Decodable { let imports: [DriveItem] }
private struct Receipt: Decodable { var cancelled: Bool?; var acknowledged: Bool? }
private struct ResetResponse: Decodable { let message: String? }
private struct StatusResponse: Decodable {
    struct Accounts: Decodable { let available: Bool?; let emailDelivery: Bool? }
    let accounts: Accounts?
}
private struct QueueStatus: Decodable {
    struct Job: Decodable { let status: String? }
    let eligible: Bool?
    let torrent: Bool?
    let job: Job?
}

@MainActor @Observable
final class Library {
    private(set) var account: Account?
    private(set) var data = LibraryData()
    private(set) var imports: [DriveItem] = []
    private(set) var restoring = false
    private(set) var syncing = false
    private(set) var accountsAvailable = true
    private(set) var emailDelivery = true
    private(set) var guestOffer = false
    private(set) var importsFailed = false
    private(set) var busyImports: Set<String> = []
    private(set) var undo: Undo?
    var notice: Notice?

    let api: API
    private let defaults: UserDefaults?
    @ObservationIgnored private var guest = LibraryData()
    @ObservationIgnored private var revision: Int?
    @ObservationIgnored private var epoch = 0
    @ObservationIgnored private var writer: Task<Bool, Never>?
    @ObservationIgnored private var device: UUID?
    @ObservationIgnored private var checking = false
    // The account came back from the saved session and the service has not confirmed it yet.
    @ObservationIgnored private var unconfirmed = false
    // Told whenever the account on this phone changes, and before a sign-out
    // while the account can still be reached.
    @ObservationIgnored var onAccount: ((Account?) -> Void)?
    // The account is gone for good: nothing kept for it on this iPhone stays.
    @ObservationIgnored var onDeleted: ((String) -> Void)?
    @ObservationIgnored var beforeSignOut: (() async -> Void)?
    private let guestKey = "guestLibrary"
    private let deviceKey = "importDevice"

    init(defaults: UserDefaults? = .standard, api: API? = nil) {
        self.defaults = defaults
        self.api = api ?? API(jar: WebCookieJar())
        if let bytes = defaults?.data(forKey: guestKey) {
            do {
                guest = try JSONDecoder().decode(LibraryData.self, from: bytes)
                if guest.rejected > 0 { notice = Notice(text: Self.unreadable(guest.rejected), error: true) }
            } catch {
                notice = Notice(text: "Could not read this iPhone's library.", error: true)
            }
        }
        data = guest
        device = defaults?.string(forKey: deviceKey).flatMap(UUID.init(uuidString:))
    }

    private static func unreadable(_ count: Int) -> String {
        count == 1 ? "1 library item could not be read." : "\(count) library items could not be read."
    }

    // MARK: Reading

    func saved(_ film: Film) -> Bool { data.watchLater.contains { $0.imdb == film.id } }

    func resume(_ film: Film) -> Selection {
        guard let latest = data.continueWatching.first(where: { $0.imdb == film.id }) else { return Selection(film) }
        return Selection(film, season: latest.season ?? 1, episode: latest.episode ?? 1)
    }

    func progress(_ item: Selection) -> Double? {
        data.continueWatching.first { $0.id == item.id }?.progress
    }

    func position(_ item: Selection) -> Double? {
        data.continueWatching.first { $0.id == item.id }?.resumeSeconds
    }

    // Every record a title has in Continue Watching: a movie's one, or each episode in progress.
    func watching(_ film: Film) -> [Record] { data.continueWatching.filter { $0.imdb == film.id } }

    var guestData: LibraryData { guest }

    // MARK: Guest storage

    func storeGuest(_ updated: LibraryData) {
        do {
            let bytes = try JSONEncoder().encode(updated)
            defaults?.set(bytes, forKey: guestKey)
            guest = updated
            if account == nil { data = guest }
        } catch {
            notice = Notice(text: "Could not save changes on this iPhone.", error: true)
        }
    }

    // MARK: Changes

    func toggle(_ item: Selection) async {
        guard item.valid else { return }
        let removing = saved(item.film)
        guard removing || data.watchLater.count < Stack.watchLater.limit else {
            notice = Notice(text: "Your list is full. Remove a title to add another.", error: true)
            return
        }
        await commit([LibraryChange(collection: .watchLater, key: item.film.id, entry: removing ? nil : Record(item))])
    }

    func remove(_ record: Record, from stack: Stack) async {
        guard let index = data[stack].firstIndex(where: { stack.key($0) == stack.key(record) }) else { return }
        let removed = Undo(stack: stack, records: [(index, record)])
        if await commit([LibraryChange(collection: stack, key: stack.key(record), entry: nil)]) { undo = removed }
    }

    func clear(_ stack: Stack) async {
        let all = data[stack]
        guard !all.isEmpty else { return }
        let removed = Undo(stack: stack, records: Array(all.enumerated()).map { ($0.offset, $0.element) })
        if await commit(all.map { LibraryChange(collection: stack, key: stack.key($0), entry: nil) }) { undo = removed }
    }

    func undoRemoval() async {
        guard let last = undo else { return }
        undo = nil
        await commit(last.records.map {
            LibraryChange(collection: last.stack, key: last.stack.key($0.1), entry: $0.1, index: $0.0)
        })
    }

    func dismissUndo() { undo = nil }

    // Takes a title out of Continue Watching, every episode of a show with it.
    // History, the saved list and Drive are left alone, and watching it again
    // brings it back. Another device may have moved on meanwhile, so the keys
    // are read from the newest copy of the library each time the change is sent.
    @discardableResult
    func stopWatching(_ film: Film) async -> Bool {
        let imdb = film.id
        guard data.continueWatching.contains(where: { $0.imdb == imdb }) else { return true }
        let taken = Taken()
        let done = await commit { library in
            taken.records = library.continueWatching.enumerated()
                .filter { $0.element.imdb == imdb }
                .map { ($0.offset, $0.element) }
            return taken.records.map {
                LibraryChange(collection: .continueWatching, key: Stack.continueWatching.key($0.1), entry: nil)
            }
        }
        if done, !taken.records.isEmpty { undo = Undo(stack: .continueWatching, records: taken.records) }
        return done
    }

    // Saves the playhead. Finished titles leave Continue Watching and stay in History.
    func record(_ item: Selection, elapsed: Double, duration: Double, ended: Bool = false) async {
        guard item.valid, elapsed.isFinite, duration.isFinite, duration > 0, ended || elapsed >= 5 else { return }
        let length = min(duration, 86_400)
        let seconds = min(max(elapsed, 0), length)
        let fraction = min(seconds / length, 1)
        let now = floor(Date().timeIntervalSince1970 * 1000)
        var entry = Record(item)
        entry.ts = now
        entry.posAt = now
        entry.progress = ended ? 1 : fraction
        entry.elapsedSec = floor(seconds)
        entry.durationSec = floor(length)
        let done = ended || fraction >= Record.finished
        await commit([
            LibraryChange(collection: .continueWatching, key: entry.id, entry: done ? nil : entry),
            LibraryChange(collection: .history, key: entry.id, entry: entry)
        ], quiet: true)
    }

    // MARK: Choices that follow the account

    // Captions on by default, off, or never chosen.
    var captionChoice: String? {
        let value = data.preferences[Preference.playback]?.captions
        return value == "en" || value == "off" ? value : nil
    }

    // The viewer turned captions on or off. A guest's choice stays on this
    // iPhone, and an account's goes to its other devices.
    func choseCaptions(_ value: String) async {
        guard value == "en" || value == "off" else { return }
        let moment = Int(Date().timeIntervalSince1970 * 1000)
        await commit(quiet: true) { library in
            let held = library.preferences[Preference.playback]
            guard held?.captions != value else { return [] }
            return [LibraryChange(preference: Preference(ts: max(moment, (held?.ts ?? 0) + 1), audio: held?.audio ?? "",
                                                         captions: value),
                                  key: Preference.playback)]
        }
    }

    // The captions one title starts with: its own choice when it has one,
    // then what its edition means (a subbed edition is read in English), then
    // the account's default. "off", a language, or nil for never chosen.
    func captionChoice(for film: Film) -> String? {
        let own = data.preferences[film.id]
        if let value = own?.captions, own?.captionsAt != nil,
           value.range(of: #"^[a-z0-9-]{1,16}\z"#, options: .regularExpression) != nil {
            return value
        }
        if own?.edition == "sub" { return "en" }
        return captionChoice
    }

    // The audio language one title asks for: English for a dubbed edition,
    // the original for a subbed one, else the account's default. Nil means
    // whatever the file plays first.
    func audioChoice(for film: Film) -> String? {
        switch data.preferences[film.id]?.edition {
        case "dub": return "en"
        case "sub": return nil
        default: return data.preferences[Preference.playback]?.audio == "en" ? "en" : nil
        }
    }

    // The viewer turned captions on or off while watching one title. The
    // title remembers it, and it becomes the default for the rest.
    func choseCaptions(_ value: String, for film: Film) async {
        guard value == "en" || value == "off", film.valid else { return }
        let moment = Int(Date().timeIntervalSince1970 * 1000)
        await commit(quiet: true) { library in
            var changes: [LibraryChange] = []
            let own = library.preferences[film.id]
            if own?.captions != value || own?.captionsAt == nil {
                let at = max(moment, (own?.captionsAt ?? 0) + 1)
                changes.append(LibraryChange(preference: Preference(ts: max(at, own?.ts ?? 0), captions: value, captionsAt: at),
                                             key: film.id))
            }
            let held = library.preferences[Preference.playback]
            if held?.captions != value {
                changes.append(LibraryChange(preference: Preference(ts: max(moment, (held?.ts ?? 0) + 1),
                                                                    audio: held?.audio ?? "", captions: value),
                                             key: Preference.playback))
            }
            return changes
        }
    }

    // The edition one title was last set to, here or on the site: "sub" for
    // the original sound read in English, "dub" for English sound.
    func editionChoice(for film: Film) -> String? {
        let own = data.preferences[film.id]
        guard let value = own?.edition, own?.editionAt != nil, value == "sub" || value == "dub" else { return nil }
        return value
    }

    // The viewer chose an edition of one title. It follows the account, and
    // the site reads the same choice.
    func choseEdition(_ value: String, for film: Film) async {
        guard value == "sub" || value == "dub", film.valid else { return }
        let moment = Int(Date().timeIntervalSince1970 * 1000)
        await commit(quiet: true) { library in
            let own = library.preferences[film.id]
            guard own?.edition != value || own?.editionAt == nil else { return [] }
            let at = max(moment, (own?.editionAt ?? 0) + 1)
            return [LibraryChange(preference: Preference(ts: max(at, own?.ts ?? 0), edition: value, editionAt: at),
                                  key: film.id)]
        }
    }

    // The viewer picked an audio language. English is kept as the account's
    // default. Any other pick clears it, so titles play their first track.
    func choseAudio(_ value: String) async {
        guard value == "en" || value.isEmpty else { return }
        let moment = Int(Date().timeIntervalSince1970 * 1000)
        await commit(quiet: true) { library in
            let held = library.preferences[Preference.playback]
            guard (held?.audio ?? "") != value else { return [] }
            return [LibraryChange(preference: Preference(ts: max(moment, (held?.ts ?? 0) + 1), audio: value,
                                                         captions: held?.captions ?? ""),
                                  key: Preference.playback)]
        }
    }

    // MARK: New episodes

    // Asks about at most six shows a run, each at most every twelve hours on
    // this iPhone, one after another. Nothing is written unless an episode is new.
    func checkNewEpisodes(now: @escaping () -> Double = { Date().timeIntervalSince1970 * 1000 },
                          seasons lookup: (Film) async -> [Season]?) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let owner = account?.id
        let key = checksKey(owner)
        let started = now()
        var seen: [String: Double] = [:]
        for (imdb, at) in defaults?.dictionary(forKey: key) ?? [:] {
            if let at = at as? Double, at > started - NewEpisodes.recheck { seen[imdb] = at }
        }
        for frontier in NewEpisodes.candidates(data, now: started, checks: seen) {
            let found = await lookup(frontier.film)
            // The account changed while waiting: its checks are not this one's.
            guard account?.id == owner else { return }
            seen[frontier.imdb] = now()
            guard let found, !found.isEmpty else { continue }
            let imdb = frontier.imdb
            let moment = now()
            await commit(quiet: true) { library in
                // The library may have moved on while waiting (a sync, a finish).
                guard let held = NewEpisodes.frontiers(library.history)[imdb], held.id == frontier.id, held.ts == frontier.ts,
                      NewEpisodes.candidates(library, now: moment).contains(where: { $0.imdb == imdb }),
                      let item = NewEpisodes.target(held, seasons: found, library: library, now: moment) else { return [] }
                return NewEpisodes.raise(item, poster: held.poster, now: moment)
            }
            guard account?.id == owner else { return }
        }
        defaults?.set(seen, forKey: key)
    }

    // What came of marking titles watched or not.
    enum Marked: Equatable {
        case done
        // The change did not reach the account. Nothing was marked.
        case failed
        // More titles than one change may carry. Nothing was marked.
        case tooMany
        // History has no room left without dropping other titles. Nothing was marked.
        case full
    }

    // The most titles one mark may carry, the same as on the site.
    static let markLimit = 100

    // Marks one movie or episode as watched, or takes the mark away. A mark
    // carries no position, so it never claims how far the title was played.
    @discardableResult
    func setWatched(_ item: Selection, _ watched: Bool) async -> Marked {
        await setWatched([item], watched)
    }

    // Marks every given episode of a show watched in one change, or clears
    // them. A watched title leaves Continue Watching, as it does on the site.
    // It is all or nothing: a request too large to send whole is refused, and
    // history never pushes another title's records out to make room. When
    // history is full, this show's own oldest records go first, and if that is
    // not enough nothing changes.
    @discardableResult
    func setWatched(_ items: [Selection], _ watched: Bool) async -> Marked {
        var seen = Set<String>()
        let wanted = items.filter { $0.valid && seen.insert($0.id).inserted }
        guard !wanted.isEmpty else { return .done }
        guard wanted.count <= Self.markLimit else { return .tooMany }
        let room = Room()
        let saved = await commit { library in
            room.full = false
            var held: [String: Record] = [:]
            for record in library.history { held[Stack.history.key(record)] = record }
            let going = Set(library.continueWatching.map { Stack.continueWatching.key($0) })
            let keys = Set(wanted.map { Stack.history.key(Record($0)) })
            var changes: [LibraryChange] = []
            var added = 0
            // The list is newest first, so the last episode is written last and lands on top.
            for item in wanted {
                let entry = Record(item)
                let key = Stack.history.key(entry)
                if watched {
                    if held[key]?.completed != true {
                        changes.append(LibraryChange(collection: .history, key: key, entry: entry))
                        if held[key] == nil { added += 1 }
                    }
                } else if held[key] != nil {
                    changes.append(LibraryChange(collection: .history, key: key, entry: nil))
                }
                if going.contains(key) {
                    changes.append(LibraryChange(collection: .continueWatching, key: key, entry: nil))
                }
            }
            var over = library.history.count + added - Stack.history.limit
            if over > 0 {
                let titles = Set(wanted.map(\.film.id))
                var making: [LibraryChange] = []
                for record in library.history.reversed() where over > 0 {
                    let key = Stack.history.key(record)
                    guard titles.contains(record.imdb), !keys.contains(key) else { continue }
                    making.append(LibraryChange(collection: .history, key: key, entry: nil))
                    over -= 1
                }
                guard over <= 0 else {
                    room.full = true
                    return []
                }
                changes = making + changes
            }
            return changes
        }
        if room.full { return .full }
        return saved ? .done : .failed
    }

    // Watched to the end, or marked so. A title stopped part way is not.
    func watched(_ item: Selection) -> Bool {
        data.history.contains { $0.id == item.id && $0.completed }
    }

    // Changes run one at a time so a later answer never replaces a newer one.
    @discardableResult
    func commit(_ changes: [LibraryChange], quiet: Bool = false) async -> Bool {
        guard !changes.isEmpty else { return true }
        return await commit(quiet: quiet) { _ in changes }
    }

    // A change that depends on what the library holds is worked out when its
    // turn comes, and again from the service's copy after a conflict.
    @discardableResult
    func commit(quiet: Bool = false, plan: @escaping Plan) async -> Bool {
        let previous = writer
        let task = Task { @MainActor [weak self] () -> Bool in
            _ = await previous?.value
            guard let self else { return false }
            return await self.write(plan, quiet: quiet)
        }
        writer = task
        return await task.value
    }

    private func write(_ plan: Plan, quiet: Bool) async -> Bool {
        guard let account else {
            let changes = plan(guest)
            guard !changes.isEmpty else { return true }
            var updated = guest
            for change in changes { updated.apply(change) }
            storeGuest(updated)
            return true
        }
        let current = epoch
        let before = data
        var changes = plan(data)
        guard !changes.isEmpty else { return true }
        for change in changes { data.apply(change) }
        syncing = true
        defer { if current == epoch { syncing = false } }
        do {
            for attempt in 0..<3 {
                let base: Int
                if let revision {
                    base = revision
                } else {
                    let snapshot: LibraryResponse = try await api.json(api.request("library", account: account.id))
                    guard current == epoch else { return false }
                    base = snapshot.revision
                    changes = plan(snapshot.library)
                    if changes.isEmpty {
                        // The service already holds what this change asked for.
                        revision = snapshot.revision
                        data = snapshot.library
                        return true
                    }
                }
                do {
                    let body = try JSONEncoder().encode(["changes": changes])
                    let patch = try await api.request("library", method: "PATCH", body: body, account: account.id,
                                                      extra: ["If-Match": "\"\(base)\""])
                    let result: LibraryResponse = try await api.json(patch)
                    guard current == epoch else { return false }
                    revision = result.revision
                    data = result.library
                    return true
                } catch let error as APIError where error.status == 412 && attempt < 2 {
                    // Another device changed the library first. Read it again and retry.
                    revision = nil
                }
            }
            throw APIError(status: 412, code: "library_conflict")
        } catch {
            guard current == epoch else { return false }
            if let failure = error as? APIError, failure.sessionEnded {
                await sessionEnded(failure)
                return false
            }
            data = before
            revision = nil
            if !quiet { notice = Notice(text: "Could not save that change. Try again.", error: true) }
            return false
        }
    }

    // MARK: Account

    func refresh() async {
        guard !restoring else { return }
        restoring = true
        defer { restoring = false }
        let current = epoch
        if let request = try? await api.request("status"),
           let status: StatusResponse = try? await api.json(request) {
            accountsAvailable = status.accounts?.available ?? true
            emailDelivery = status.accounts?.emailDelivery ?? true
        }
        guard current == epoch else { return }
        let held = await api.jar.header()
        // A sign-in that finished meanwhile owns the account now.
        guard current == epoch else { return }
        guard held != nil else {
            // A session that cannot be read yet, as before the first unlock,
            // decides nothing: the account stays as it is until it can.
            if api.jar.pending { return }
            if account != nil {
                // Its own end date passed.
                await leave()
                notice = Notice(text: "Your session ended. Sign in to sync again.", error: true)
            }
            await fetchImports()
            return
        }
        // The account the saved session belongs to shows at once, before the
        // service has answered. Only the service's own word ends it: a slow
        // or failed answer leaves it signed in.
        if account == nil, let owner = api.jar.owner {
            begin(owner)
            unconfirmed = true
        }
        let shown = epoch
        do {
            let request = try await api.request("auth/me")
            let (bytes, response) = try await api.send(request)
            let session = try JSONDecoder().decode(SessionResponse.self, from: bytes)
            // A sign-in, a sign-out or another account since the question was
            // asked owns the session now, and this answer is not about it.
            guard shown == epoch else { return }
            if api.jar.owner.map({ $0.id == session.user.id }) ?? true {
                // The service sends the same session again with a later date.
                await api.jar.renew(response, sent: request.value(forHTTPHeaderField: "Cookie"))
            }
            await note(session)
            if account?.id == session.user.id {
                account = session.user
                if unconfirmed {
                    await settle(session.user)
                } else {
                    await refreshLibrary()
                    await fetchImports()
                }
            } else {
                await enter(session.user)
            }
        } catch let error as APIError where error.status == 401 {
            guard shown == epoch else { return }
            let signedIn = account != nil
            await leave()
            if signedIn { notice = Notice(text: "Your session ended. Sign in to sync again.", error: true) }
            await fetchImports()
        } catch {
            // A network failure never blocks the guest library, and never signs anyone out.
            if shown == epoch, account != nil, !Task.isCancelled {
                notice = Notice(text: "Sync unavailable. Pull down to retry.", error: true)
            }
        }
    }

    func refreshLibrary() async {
        guard let account else { data = guest; return }
        let current = epoch
        _ = await writer?.value
        guard current == epoch else { return }
        do {
            let snapshot: LibraryResponse = try await api.json(api.request("library", account: account.id))
            guard current == epoch else { return }
            revision = snapshot.revision
            data = snapshot.library
            if snapshot.library.rejected > 0 {
                notice = Notice(text: Self.unreadable(snapshot.library.rejected), error: true)
            } else if notice?.text.hasPrefix("Sync") == true {
                notice = nil
            }
        } catch let error as APIError where error.sessionEnded {
            if current == epoch { await sessionEnded(error) }
        } catch {
            if current == epoch, !Task.isCancelled {
                notice = Notice(text: "Sync unavailable. Pull down to retry.", error: true)
            }
        }
    }

    // When the account is already signed in on as many devices as it can be,
    // the service refuses and signs nothing out. Only a viewer who then says
    // so signs in by signing out the device that has been signed in longest.
    func signIn(username: String, password: String, replaceOldest: Bool = false) async throws {
        struct Entry: Encodable {
            let username: String
            let password: String
            var replaceOldest: Bool?
        }
        let entry = Entry(username: Self.trimmed(username), password: password,
                          replaceOldest: replaceOldest ? true : nil)
        try await authenticate("auth/login", body: JSONEncoder().encode(entry))
    }

    func register(username: String, password: String, email: String) async throws {
        var fields = ["username": Self.trimmed(username), "password": password]
        let address = Self.trimmed(email)
        if !address.isEmpty { fields["email"] = address }
        try await authenticate("auth/register", body: JSONEncoder().encode(fields))
    }

    // The service answers the same way whether or not the account exists.
    func requestReset(_ identifier: String) async throws -> String {
        let body = try JSONEncoder().encode(["identifier": Self.trimmed(identifier)])
        let answer: ResetResponse = try await api.json(api.request("auth/reset-request", method: "POST", body: body))
        return answer.message ?? "If that account has an email, a reset link is on its way."
    }

    func signOut() async {
        guard let account else { return }
        _ = await writer?.value
        await beforeSignOut?()
        guard self.account?.id == account.id else { return }
        if let request = try? await api.request("auth/logout", method: "POST", account: account.id) {
            _ = try? await api.send(request)
        }
        await leave()
        notice = Notice(text: "Signed out. Your guest history stays on this iPhone.")
        await fetchImports()
    }

    func updateEmail(_ email: String) async throws {
        guard let account else { return }
        let current = epoch
        do {
            let body = try JSONEncoder().encode(["email": Self.trimmed(email)])
            let request = try await api.request("auth/email", method: "PATCH", body: body, account: account.id)
            let answer: SessionResponse = try await api.json(request)
            guard current == epoch else { return }
            self.account = answer.user
            await note(answer)
        } catch let error as APIError where error.sessionEnded {
            if current == epoch { await sessionEnded(error) }
            throw error
        }
    }

    // A new password ends every older session. The answer carries this
    // phone's new one, which replaces the cookie at once.
    func changePassword(_ password: String) async throws {
        guard let account else { return }
        _ = await writer?.value
        let current = epoch
        do {
            let body = try JSONEncoder().encode(["password": password])
            let request = try await api.request("auth/password", method: "POST", body: body, account: account.id)
            let (bytes, response) = try await api.send(request)
            let session = try JSONDecoder().decode(SessionResponse.self, from: bytes)
            guard current == epoch else { return }
            await api.jar.accept(response)
            await note(session)
            self.account = session.user
            revision = nil
        } catch let error as APIError where error.sessionEnded {
            if current == epoch { await sessionEnded(error) }
            throw error
        }
    }

    // Needs the current password. The guest library on this phone is kept.
    func deleteAccount(password: String) async throws {
        guard let account else { return }
        _ = await writer?.value
        let current = epoch
        do {
            let body = try JSONEncoder().encode(["password": password])
            let request = try await api.request("auth/delete", method: "POST", body: body, account: account.id)
            try await api.send(request)
        } catch let error as APIError where error.sessionEnded {
            if current == epoch { await sessionEnded(error) }
            throw error
        }
        guard current == epoch else { return }
        defaults?.removeObject(forKey: choiceKey(account.id))
        await leave()
        onDeleted?(account.id)
        notice = Notice(text: "Account deleted. Your guest history stays on this iPhone.")
        await fetchImports()
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func authenticate(_ path: String, body: Data) async throws {
        let request = try await api.request(path, method: "POST", body: body)
        let (bytes, response) = try await api.send(request, accept: [200, 201])
        let session = try JSONDecoder().decode(SessionResponse.self, from: bytes)
        await api.jar.accept(response)
        guard await api.jar.header() != nil else {
            throw APIError(status: 0, code: "no_session", message: "Sign in did not finish. Try again.")
        }
        await note(session)
        await enter(session.user)
    }

    // Tells the jar what the service said about the session it just answered for.
    private func note(_ session: SessionResponse) async {
        await api.jar.note(owner: session.user, persistent: session.persistent, expiresAt: session.expiresAt)
    }

    private func enter(_ user: Account) async {
        begin(user)
        await settle(user)
    }

    // The account is on this phone: everything shown belongs to it from now.
    private func begin(_ user: Account) {
        epoch += 1
        account = user
        onAccount?(user)
        revision = nil
        data = LibraryData()
        imports = []
        importsFailed = false
        busyImports = []
        undo = nil
        notice = nil
        guestOffer = false
        unconfirmed = false
    }

    // What follows once the service has the account: its library, its Drive
    // list, and the offer to bring the guest library in.
    private func settle(_ user: Account) async {
        let current = epoch
        unconfirmed = false
        await refreshLibrary()
        guard current == epoch else { return }
        await linkImports()
        await fetchImports()
        guard current == epoch else { return }
        guestOffer = !guest.isEmpty && defaults?.string(forKey: choiceKey(user.id)) != guestSignature
    }

    // Forgets the account on this phone: the cookie, the identity, its library
    // and its Drive list. The guest library is untouched.
    private func leave() async {
        epoch += 1
        await api.jar.clear()
        // Which shows were asked about is the account's, and leaves with it.
        if let account { defaults?.removeObject(forKey: checksKey(account.id)) }
        account = nil
        unconfirmed = false
        onAccount?(nil)
        revision = nil
        data = guest
        imports = []
        importsFailed = false
        busyImports = []
        guestOffer = false
        undo = nil
        syncing = false
    }

    private func sessionEnded(_ error: APIError) async {
        await leave()
        notice = Notice(text: error.status == 409
            ? "The account changed on another device. Sign in again to sync."
            : "Your session ended. Sign in to sync again.", error: true)
    }

    // MARK: Guest history and the account

    private var guestSignature: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        // Only what was watched and saved. A caption choice is not history.
        var watched = guest
        watched.preferences = [:]
        return Self.digest((try? encoder.encode(watched)) ?? Data())
    }
    // Named by a digest, so the phone's settings never hold an account id.
    private func checksKey(_ id: String?) -> String {
        guard let id else { return "episodeChecks.guest" }
        return "episodeChecks." + String(Self.digest(Data(id.utf8)).prefix(24))
    }
    private func choiceKey(_ id: String) -> String { "guestChoice." + String(Self.digest(Data(id.utf8)).prefix(24)) }
    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func keepGuestSeparate() {
        guard let account else { return }
        defaults?.set(guestSignature, forKey: choiceKey(account.id))
        guestOffer = false
        notice = Notice(text: "Using your account library. Your guest history stays on this iPhone.")
    }

    // Adds what the account does not have yet. Nothing in the account is replaced.
    func addGuestToAccount() async {
        guard let account else { return }
        var changes: [LibraryChange] = []
        for stack in Stack.allCases {
            let present = Set(data[stack].map { stack.key($0) })
            let room = max(stack.limit - data[stack].count, 0)
            let missing = guest[stack].filter { !present.contains(stack.key($0)) }.prefix(room)
            changes += missing.reversed().map { LibraryChange(collection: stack, key: stack.key($0), entry: $0) }
        }
        // A new episode card keeps its alert, so the account reads it as new
        // and never raises the same episode a second time.
        let showing = Set(data.continueWatching.map(\.id))
        for record in guest.continueWatching where !showing.contains(record.id) {
            guard let held = guest.preferences[record.imdb], let mark = held.alert, let at = held.alertAt,
                  let season = record.season, let episode = record.episode, mark == NewEpisodes.mark(season, episode),
                  (data.preferences[record.imdb]?.alertAt ?? 0) < at else { continue }
            changes.append(LibraryChange(preference: Preference(ts: at, alert: mark, alertAt: at), key: record.imdb))
        }
        let added = await commit(changes)
        guard added, self.account?.id == account.id else { return }
        defaults?.set(guestSignature, forKey: choiceKey(account.id))
        guestOffer = false
        notice = Notice(text: "Device history added to your account.")
    }

    // MARK: Drive

    private var deviceHeaders: [String: String] {
        device.map { ["X-FilmDeck-Device": $0.uuidString.lowercased()] } ?? [:]
    }

    private func ensureDevice() {
        guard device == nil else { return }
        let fresh = UUID()
        device = fresh
        defaults?.set(fresh.uuidString, forKey: deviceKey)
    }

    // Gives this phone its Drive identity before the first request, as a
    // phone that has asked for a title already has. Test data starts this way.
    func adoptDevice() { ensureDevice() }

    func fetchImports() async {
        guard account != nil || device != nil else {
            imports = []
            importsFailed = false
            return
        }
        let current = epoch
        do {
            let list: ImportList = try await api.json(api.request("my-imports", account: account?.id, extra: deviceHeaders))
            guard current == epoch else { return }
            imports = list.imports
            importsFailed = false
        } catch let error as APIError where error.sessionEnded && account != nil {
            if current == epoch { await sessionEnded(error) }
        } catch {
            if current == epoch, !Task.isCancelled { importsFailed = true }
        }
    }

    private func linkImports() async {
        guard let account, device != nil else { return }
        if let request = try? await api.request("my-imports/link", method: "POST", account: account.id, extra: deviceHeaders) {
            _ = try? await api.send(request)
        }
    }

    func driveItem(for item: Selection) -> DriveItem? {
        guard let key = item.importKey else { return nil }
        return imports.first { $0.mediaKey == key }
    }

    func requestImport(_ item: Selection) async -> DriveOutcome {
        guard let key = item.importKey else { return .unavailable("Specials cannot be saved to Drive.") }
        return await requestImport(key: key)
    }

    func requestImport(key: String) async -> DriveOutcome {
        ensureDevice()
        let current = epoch
        busyImports.insert(key)
        defer { busyImports.remove(key) }
        do {
            let path = "import-queue/" + key
            let status: QueueStatus = try await api.json(api.request(path, account: account?.id, extra: deviceHeaders))
            guard current == epoch else { return .failed("Your account changed. Try again.") }
            if status.job?.status == "ready" {
                await fetchImports()
                return .ready
            }
            if status.eligible == false { return .unavailable("This title cannot be saved to Drive.") }
            let body = Data((status.torrent == true ? #"{"transport":"torrent"}"# : "{}").utf8)
            let post = try await api.request(path, method: "POST", body: body, account: account?.id, extra: deviceHeaders)
            try await api.send(post, accept: [200, 201, 202])
            await fetchImports()
            return .queued
        } catch let error as APIError {
            if error.sessionEnded, account != nil, current == epoch {
                await sessionEnded(error)
                return .failed("Your session ended. Sign in and try again.")
            }
            return .failed(error.summary)
        } catch {
            return .failed("Drive is unavailable. Check your connection and try again.")
        }
    }

    func cancelImport(_ item: DriveItem) async {
        guard item.canCancel, let generation = item.generation else { return }
        await settle(item, path: "my-imports/cancel",
                     body: ["imdb": item.mediaKey, "generation": generation],
                     done: "Request cancelled.", stale: "That request already changed.")
    }

    func dismissImport(_ item: DriveItem) async {
        guard item.canDismiss, let generation = item.generation, let failedAt = item.updatedAt else { return }
        await settle(item, path: "my-imports/ack",
                     body: ["imdb": item.mediaKey, "failedAt": failedAt, "generation": generation],
                     done: nil, stale: "That request already changed.")
    }

    func retryImport(_ item: DriveItem) async {
        switch await requestImport(key: item.mediaKey) {
        case .queued: notice = Notice(text: "Trying \(item.title) again.")
        case .ready: notice = Notice(text: "\(item.title) is ready in Drive.")
        case .unavailable(let text), .failed(let text): notice = Notice(text: text, error: true)
        }
    }

    private func settle(_ item: DriveItem, path: String, body: [String: Any], done: String?, stale: String) async {
        guard !busyImports.contains(item.mediaKey) else { return }
        let current = epoch
        busyImports.insert(item.mediaKey)
        defer { busyImports.remove(item.mediaKey) }
        do {
            let bytes = try JSONSerialization.data(withJSONObject: body)
            let request = try await api.request(path, method: "POST", body: bytes, account: account?.id, extra: deviceHeaders)
            let receipt: Receipt = try await api.json(request)
            guard current == epoch else { return }
            if receipt.cancelled == true || receipt.acknowledged == true {
                imports.removeAll { $0.mediaKey == item.mediaKey }
                if let done { notice = Notice(text: done) }
            } else {
                notice = Notice(text: stale, error: true)
            }
        } catch let error as APIError {
            guard current == epoch else { return }
            if error.sessionEnded, account != nil {
                await sessionEnded(error)
                return
            }
            notice = Notice(text: error.summary, error: true)
        } catch {
            if current == epoch { notice = Notice(text: "Drive is unavailable. Try again.", error: true) }
        }
        // The list is the source of truth, also after a stale answer.
        if current == epoch { await fetchImports() }
    }
}
