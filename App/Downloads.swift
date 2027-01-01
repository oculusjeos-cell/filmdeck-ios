import CryptoKit
import Foundation
import Observation

// FilmDeck's shared Drive, and the copies of it kept on this iPhone.
//
// The shared Drive is the same for everyone: the service lists what it holds,
// whoever asked for it. A download copies one of those files onto the phone
// in the small exact ranges the service answers, so it plays with no network.
// Downloads stay on this iPhone only. Removing one never touches the Drive.

// A Drive key names a movie, or one numbered episode: tt1375666, tt0903747:2:3.
enum DriveKey {
    static func parts(_ key: String) -> (imdb: String, season: Int?, episode: Int?)? {
        guard key.range(of: #"^tt[0-9]{6,10}(:[1-9][0-9]{0,2}:[1-9][0-9]{0,3})?\z"#,
                        options: .regularExpression) != nil else { return nil }
        let pieces = key.split(separator: ":").map(String.init)
        if pieces.count == 1 { return (pieces[0], nil, nil) }
        guard pieces.count == 3, let season = Int(pieces[1]), let episode = Int(pieces[2]) else { return nil }
        return (pieces[0], season, episode)
    }

    // The key as a file name. A checked key holds only letters, digits and colons.
    static func file(_ key: String) -> String { key.replacingOccurrences(of: ":", with: "_") }
}

enum Bytes {
    static func text(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: max(count, 0))
    }
}

// One film or episode the shared Drive holds, as the service lists it.
struct SharedItem: Decodable, Identifiable, Equatable {
    let key: String
    let imdb: String
    var season: Int?
    var episode: Int?
    var title: String
    var year: Int?
    var size: Int64?

    var id: String { key }

    private enum CodingKeys: String, CodingKey { case imdb, title, year, size, mimeType }

    init(key: String, imdb: String, season: Int? = nil, episode: Int? = nil, title: String,
         year: Int? = nil, size: Int64? = nil) {
        self.key = key
        self.imdb = imdb
        self.season = season
        self.episode = episode
        self.title = title
        self.year = year
        self.size = size
    }

    // The service names the exact key as "imdb". Only MP4 video can be played
    // and kept, so anything else is not listed.
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let exact = try box.decode(String.self, forKey: .imdb)
        let type = try? box.decode(String.self, forKey: .mimeType)
        guard let parts = DriveKey.parts(exact), MediaRange.kind(type) == "video/mp4" else {
            throw URLError(.cannotParseResponse)
        }
        key = exact
        imdb = parts.imdb
        season = parts.season
        episode = parts.episode
        title = ((try? box.decode(String.self, forKey: .title)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let stated = try? box.decode(Int.self, forKey: .year)
        year = stated.flatMap { $0 > 0 ? $0 : nil }
        let bytes = try? box.decode(Int64.self, forKey: .size)
        size = bytes.flatMap { $0 > 0 ? $0 : nil }
    }
}

// The list as the service sends it. An entry that cannot be read is counted,
// and the rest of the list is still shown.
struct SharedList: Decodable {
    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }
    private enum CodingKeys: String, CodingKey { case items }

    let items: [SharedItem]
    let rejected: Int

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        var list = try box.nestedUnkeyedContainer(forKey: .items)
        var found: [SharedItem] = []
        var bad = 0
        var seen = Set<String>()
        while !list.isAtEnd {
            if let item = try? list.decode(SharedItem.self) {
                if seen.insert(item.key).inserted { found.append(item) } else { bad += 1 }
            } else {
                bad += 1
                guard (try? list.decode(Skipped.self)) != nil else { break }
            }
        }
        items = found
        rejected = bad
    }
}

// One row of the Drive page: something that can be played from the Drive, or
// a download whose Drive copy cannot be seen right now.
struct DriveEntry: Identifiable, Equatable {
    let key: String
    let imdb: String
    var season: Int?
    var episode: Int?
    var title: String
    var year: Int?
    var size: Int64?
    // The service lists it now.
    var inDrive = true

    var id: String { key }

    func selection(known base: Film?) -> Selection {
        let name = base?.title ?? (title.isEmpty ? "Untitled" : title)
        let film = Film(imdb: imdb, title: name, year: year ?? base?.year, kind: season == nil ? "movie" : "tv",
                        poster: base?.poster, genres: base?.genres, rating: base?.rating,
                        description: base?.description, seasons: base?.seasons)
        return Selection(film, season: season ?? 1, episode: episode ?? 1)
    }
}

// One download, as it is remembered between launches. The address it came
// from is never kept: only a mark that tells one copy of the file from the next.
struct Download: Codable, Identifiable, Equatable {
    enum Stage: String, Codable { case waiting, loading, stopped, done }

    let key: String
    var title: String
    var year: Int?
    var size: Int64
    var loaded: Int64
    var stage: Stage
    var mark: String?
    var problem: String?
    var added: Double

    var id: String { key }
    var active: Bool { stage == .waiting || stage == .loading }

    var fraction: Double? {
        guard stage != .done, size > 0 else { return nil }
        return min(max(Double(loaded) / Double(size), 0), 1)
    }

    var heading: String {
        guard let parts = DriveKey.parts(key), let season = parts.season, let episode = parts.episode else { return title }
        return title + " \u{00B7} S\(season) E\(episode)"
    }

    // The words under a title for where its download stands.
    var label: String {
        switch stage {
        case .waiting: return "Waiting to download"
        case .loading:
            if let fraction { return "Downloading \(Int((fraction * 100).rounded(.down)))%" }
            return "Downloading"
        case .stopped: return Self.words(for: problem)
        case .done: return size > 0 ? "Downloaded \u{00B7} " + Bytes.text(size) : "Downloaded"
        }
    }

    static func words(for problem: String?) -> String {
        switch problem {
        case "space": return "Not enough space on this iPhone"
        case "gone": return "No longer in Drive"
        case "offline": return "Download paused. Check your connection."
        case "format": return "This file cannot be downloaded"
        default: return "Download failed"
        }
    }
}

struct StorageUse: Equatable {
    var downloads: Int64 = 0
    var cache: Int64 = 0
    var free: Int64?
}

// File work for downloads. None of it reads or writes a file's dates.
enum Disk {
    static func size(_ url: URL) -> Int64 {
        let found = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (found?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // An empty file, replacing whatever was there.
    static func start(_ url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    // Writes at an exact place, so a range that is fetched twice lands once.
    static func write(_ data: Data, to url: URL, at offset: Int64) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(max(offset, 0)))
        try handle.seek(toOffset: UInt64(max(offset, 0)))
        try handle.write(contentsOf: data)
    }

    static func place(_ part: URL, at done: URL) throws {
        let files = FileManager.default
        if files.fileExists(atPath: done.path) { try files.removeItem(at: done) }
        try files.moveItem(at: part, to: done)
        keepLocal(done)
    }

    // Downloads can be fetched again, so they stay out of iCloud and backups.
    static func keepLocal(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = url
        try? target.setResourceValues(values)
    }

    static func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    // The bytes of every file under a folder.
    static func weight(_ folder: URL) -> Int64 {
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: []
        ) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    // Removes what is inside a folder and keeps the folder.
    static func empty(_ folder: URL) {
        let files = FileManager.default
        let found = (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])) ?? []
        for item in found { try? files.removeItem(at: item) }
    }

    // Room the phone can give an app for something the viewer asked for.
    static func free(at url: URL?) -> Int64? {
        let place = url ?? URL(fileURLWithPath: NSHomeDirectory())
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]
        guard let values = try? place.resourceValues(forKeys: keys) else { return nil }
        if let room = values.volumeAvailableCapacityForImportantUsage, room > 0 { return room }
        return values.volumeAvailableCapacity.map { Int64($0) }
    }

    // A folder under Application Support, made if it is missing.
    static func home(_ name: String) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let folder = base.appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        keepLocal(folder)
        return folder
    }

    // One small file the app keeps for itself.
    static func support(_ name: String) -> URL? {
        home("State")?.appendingPathComponent(name)
    }
}

@MainActor @Observable
final class Downloads {
    enum Listing: Equatable {
        // Not asked yet, listed, a service that has no shared list yet, or unreachable.
        case unknown, ready, legacy, failed
    }

    private struct Ticket: Decodable {
        let playbackPath: String
        let mimeType: String?
    }

    private(set) var shared: [SharedItem] = []
    private(set) var listing = Listing.unknown
    // Entries of the last list that could not be read.
    private(set) var rejected = 0
    private(set) var entries: [Download] = []
    private(set) var usage = StorageUse()
    private(set) var clearing = false

    // Where downloads are kept. Nil in runs that keep nothing.
    let folder: URL?
    private let api: API
    // Room left on the phone. Tests set their own.
    @ObservationIgnored var space: @Sendable () -> Int64?
    // How long to wait before asking again for a range the network dropped.
    @ObservationIgnored var pause = Duration.seconds(2)
    // The most one request asks for. The service answers at most 8 MiB.
    @ObservationIgnored var step: Int64 = 8 * 1_048_576
    // Folders counted as cache. The second list is also emptied on request.
    @ObservationIgnored var kept: [URL]
    @ObservationIgnored var scratch: [URL]
    @ObservationIgnored var announce: ((Notice) -> Void)?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var current: String?
    @ObservationIgnored private var asks = 0
    // Downloads started again without being asked. Their failures stay quiet.
    @ObservationIgnored private var hushed: Set<String> = []

    // Left free after a download, so the phone is never filled to the brim.
    static let reserve: Int64 = 200 * 1_048_576
    private static let manifest = "downloads.json"

    var enabled: Bool { folder != nil }

    init(folder: URL?, api: API) {
        self.folder = folder
        self.api = api
        let place = folder
        space = { Disk.free(at: place) }
        kept = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)
        scratch = [FileManager.default.temporaryDirectory]
        guard let folder else { return }
        let file = folder.appendingPathComponent(Self.manifest)
        if let bytes = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Download].self, from: bytes) {
            // A finished download whose file is gone is forgotten.
            entries = saved.filter { entry in
                guard DriveKey.parts(entry.key) != nil else { return false }
                return entry.stage != .done || FileManager.default.fileExists(atPath: Self.finished(entry.key, in: folder).path)
            }
        }
    }

    // MARK: Reading

    private static func finished(_ key: String, in folder: URL) -> URL {
        folder.appendingPathComponent(DriveKey.file(key) + ".mp4")
    }

    private static func partial(_ key: String, in folder: URL) -> URL {
        folder.appendingPathComponent(DriveKey.file(key) + ".part")
    }

    func entry(_ key: String?) -> Download? {
        guard let key else { return nil }
        return entries.first { $0.key == key }
    }

    // The file for a title that is wholly on this iPhone.
    func file(for item: Selection) -> URL? {
        guard let folder, let key = item.importKey, entry(key)?.stage == .done else { return nil }
        let file = Self.finished(key, in: folder)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    func listed(_ key: String?) -> SharedItem? {
        guard let key else { return nil }
        return shared.first { $0.key == key }
    }

    // What the Drive page shows to play: the shared Drive, then copies this
    // phone's own requests made that the list has not caught up with, then
    // downloads whose Drive copy cannot be seen.
    func library(imports: [DriveItem]) -> [DriveEntry] {
        var seen = Set<String>()
        var rows: [DriveEntry] = []
        for item in shared where seen.insert(item.key).inserted {
            rows.append(DriveEntry(key: item.key, imdb: item.imdb, season: item.season, episode: item.episode,
                                   title: item.title, year: item.year, size: item.size))
        }
        for item in imports where item.ready && DriveKey.parts(item.mediaKey) != nil {
            guard seen.insert(item.mediaKey).inserted else { continue }
            rows.append(DriveEntry(key: item.mediaKey, imdb: item.imdb, season: item.isSeries ? item.season : nil,
                                   episode: item.isSeries ? item.episode : nil, title: item.title, year: item.year))
        }
        for entry in entries {
            guard let parts = DriveKey.parts(entry.key), seen.insert(entry.key).inserted else { continue }
            rows.append(DriveEntry(key: entry.key, imdb: parts.imdb, season: parts.season, episode: parts.episode,
                                   title: entry.title, year: entry.year, size: entry.size > 0 ? entry.size : nil,
                                   inDrive: false))
        }
        return rows
    }

    // MARK: The shared Drive

    func fetchShared() async {
        asks += 1
        let mine = asks
        do {
            let list: SharedList = try await api.json(try await api.request("shared-library"))
            guard mine == asks else { return }
            shared = list.items
            rejected = list.rejected
            listing = .ready
        } catch let error as APIError where error.status == 404 {
            // A service from before the shared list. This phone's own ready requests stand in.
            guard mine == asks else { return }
            shared = []
            rejected = 0
            listing = .legacy
        } catch {
            guard mine == asks, !Task.isCancelled else { return }
            listing = .failed
        }
    }

    // MARK: Downloading

    // Starts a download, or starts a stopped one again from where it stopped.
    func start(_ item: DriveEntry) {
        guard enabled, DriveKey.parts(item.key) != nil else {
            announce?(Notice(text: "Downloads are not available here.", error: true))
            return
        }
        hushed.remove(item.key)
        if let index = entries.firstIndex(where: { $0.key == item.key }) {
            guard entries[index].stage == .stopped else { return }
            entries[index].stage = .waiting
            entries[index].problem = nil
        } else {
            entries.append(Download(key: item.key, title: item.title.isEmpty ? "Untitled" : item.title, year: item.year,
                                    size: item.size ?? 0, loaded: 0, stage: .waiting, mark: nil, problem: nil,
                                    added: Date().timeIntervalSince1970))
        }
        persist()
        pump()
    }

    func retry(_ key: String) {
        guard let index = entries.firstIndex(where: { $0.key == key }), entries[index].stage == .stopped else { return }
        hushed.remove(key)
        entries[index].stage = .waiting
        entries[index].problem = nil
        persist()
        pump()
    }

    // Stops a download and deletes what it had loaded, or deletes a finished
    // one. Only the copy on this iPhone goes. The Drive is not touched.
    func remove(_ key: String) async {
        guard let folder, let found = entry(key) else { return }
        if current == key, let running = worker {
            running.cancel()
            await running.value
        }
        Disk.delete(Self.partial(key, in: folder))
        Disk.delete(Self.finished(key, in: folder))
        entries.removeAll { $0.key == key }
        hushed.remove(key)
        persist()
        if found.stage == .done { announce?(Notice(text: "Removed \(found.heading) from this iPhone.")) }
        pump()
        await measure()
    }

    func removeAll() async {
        guard let folder else { return }
        if let running = worker {
            running.cancel()
            await running.value
        }
        let count = entries.count
        entries = []
        hushed = []
        Disk.empty(folder)
        persist()
        if count > 0 { announce?(Notice(text: "Removed all downloads from this iPhone.")) }
        await measure()
    }

    // Picks up downloads a closed app or a lost connection left unfinished.
    func wake() {
        guard enabled else { return }
        var changed = false
        for index in entries.indices {
            let entry = entries[index]
            let cut = entry.stage == .loading && current != entry.key
            let dropped = entry.stage == .stopped && entry.problem == "offline"
            guard cut || dropped else { continue }
            entries[index].stage = .waiting
            entries[index].problem = nil
            hushed.insert(entry.key)
            changed = true
        }
        if changed { persist() }
        pump()
    }

    // For tests: waits until nothing is downloading.
    func settle() async {
        while let running = worker { await running.value }
    }

    // One download runs at a time, oldest first.
    private func pump() {
        guard worker == nil, enabled, entries.contains(where: { $0.stage == .waiting }) else { return }
        worker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let next = self.entries.first(where: { $0.stage == .waiting })?.key else { break }
                self.current = next
                await self.run(next)
                self.current = nil
            }
            self?.worker = nil
        }
    }

    private func position(_ key: String) -> Int? { entries.firstIndex { $0.key == key } }

    private func run(_ key: String) async {
        guard let folder, let index = position(key) else { return }
        entries[index].stage = .loading
        entries[index].problem = nil
        persist()
        do {
            try await fetch(key, into: folder)
            try Task.checkCancellation()
            try Disk.place(Self.partial(key, in: folder), at: Self.finished(key, in: folder))
            guard let index = position(key) else { return }
            entries[index].stage = .done
            entries[index].loaded = entries[index].size
            persist()
            hushed.remove(key)
            announce?(Notice(text: "Downloaded \(entries[index].heading)."))
            await measure()
        } catch {
            // A cancelled download is cleared by whoever cancelled it.
            if Task.isCancelled || error is CancellationError { return }
            stop(key, because: (error as? MediaFault)?.code ?? "other")
        }
    }

    private func stop(_ key: String, because code: String) {
        guard let index = position(key) else { return }
        let problem: String
        switch code {
        case "space", "gone": problem = code
        case "type": problem = "format"
        default: problem = code.hasPrefix("network") ? "offline" : "failed"
        }
        entries[index].stage = .stopped
        entries[index].problem = problem
        persist()
        guard !hushed.contains(key) else { return }
        let heading = entries[index].heading
        let words: String
        switch problem {
        case "space": words = "Not enough space on this iPhone to download \(heading)."
        case "gone": words = "\(heading) is no longer in Drive."
        case "offline": words = "The download of \(heading) paused. Check your connection."
        case "format": words = "\(heading) cannot be downloaded."
        default: words = "Could not download \(heading). Try again."
        }
        announce?(Notice(text: words, error: true))
    }

    // Downloads the whole file into its partial file. A copy that is replaced
    // on the Drive while it downloads is started again from the new one, once.
    private func fetch(_ key: String, into folder: URL) async throws {
        let part = Self.partial(key, in: folder)
        var restarts = 0
        while true {
            try Task.checkCancellation()
            let address = try await resolve(key)
            try Task.checkCancellation()
            guard let index = position(key) else { throw CancellationError() }
            let mark = Self.mark(address)
            var loaded = min(entries[index].loaded, Disk.size(part))
            if entries[index].mark != mark || loaded <= 0 {
                // Nothing kept, or what was kept came from an older copy.
                loaded = 0
                if entries[index].mark != nil, entries[index].mark != mark { entries[index].size = 0 }
                try Disk.start(part)
            }
            entries[index].mark = mark
            entries[index].loaded = loaded
            persist()
            let reader = DriveLoader(transport: api.transport, cookie: nil)
            do {
                try await pull(key, from: address, with: reader, into: part, after: loaded)
                return
            } catch let fault as MediaFault {
                let replaced = ["changed", "range", "status-404", "status-416"].contains(fault.code)
                guard replaced, restarts < 1 else { throw fault }
                restarts += 1
                if let index = position(key) {
                    entries[index].loaded = 0
                    entries[index].size = 0
                    entries[index].mark = nil
                }
                try Disk.start(part)
            }
        }
    }

    private func pull(_ key: String, from address: URL, with reader: DriveLoader, into part: URL,
                      after start: Int64) async throws {
        var loaded = start
        var total = position(key).map { entries[$0].size } ?? 0
        var roomChecked = false
        while total <= 0 || loaded < total {
            try Task.checkCancellation()
            let last = total > 0 ? min(loaded + step, total) - 1 : loaded + step - 1
            let range = loaded...max(last, loaded)
            let piece = try await attempt { try await reader.fetch(address, range) }
            try Task.checkCancellation()
            if total != piece.span.total {
                // What was kept belongs to a file of another length.
                if loaded > 0 { throw MediaFault(code: "changed") }
                total = piece.span.total
            }
            if !roomChecked {
                roomChecked = true
                if let room = space(), room < (total - loaded) + Self.reserve { throw MediaFault(code: "space") }
            }
            let bytes = piece.data
            let offset = loaded
            try await Task.detached(priority: .utility) {
                try Disk.write(bytes, to: part, at: offset)
            }.value
            try Task.checkCancellation()
            loaded += Int64(bytes.count)
            guard let index = position(key) else { throw CancellationError() }
            entries[index].size = total
            entries[index].loaded = loaded
            persist()
        }
        guard Disk.size(part) == total else { throw MediaFault(code: "range") }
    }

    // A range the network dropped is asked for again, a few times.
    private func attempt(_ work: () async throws -> (data: Data, span: MediaSpan)) async throws -> (data: Data, span: MediaSpan) {
        var tries = 0
        while true {
            do {
                return try await work()
            } catch let fault as MediaFault {
                let passing = fault.code.hasPrefix("network") || fault.code == "status-502" || fault.code == "status-503"
                tries += 1
                guard passing, tries < 3 else { throw fault }
                try await Task.sleep(for: pause)
            }
        }
    }

    // Asks the service where the file is now. The answer is used for this run
    // and never written down.
    private func resolve(_ key: String) async throws -> URL {
        let ticket: Ticket
        do {
            let request = try await api.request("my-imports/play/" + key)
            ticket = try await api.json(request)
        } catch let error as APIError {
            throw MediaFault(code: error.status == 404 ? "gone" : "status-\(error.status)")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw MediaFault(code: "network")
        }
        guard MediaRange.kind(ticket.mimeType) == "video/mp4" else { throw MediaFault(code: "type") }
        guard ticket.playbackPath.hasPrefix("/api/v1/shared-media/" + key + "?v="),
              let url = URL(string: Site.base + ticket.playbackPath), MediaRange.handles(url) else {
            throw MediaFault(code: "address")
        }
        return url
    }

    // Tells one copy of a file from the next without keeping its address.
    static func mark(_ address: URL) -> String {
        let digest = SHA256.hash(data: Data(address.absoluteString.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func persist() {
        guard let folder, let bytes = try? JSONEncoder().encode(entries) else { return }
        try? bytes.write(to: folder.appendingPathComponent(Self.manifest), options: .atomic)
    }

    // MARK: Storage

    func measure() async {
        let place = folder
        let probe = space
        let caches = kept + scratch
        let name = Self.manifest
        let found = await Task.detached(priority: .utility) { () -> StorageUse in
            var use = StorageUse()
            if let place {
                // The list of downloads is not a download.
                let list = Disk.size(place.appendingPathComponent(name))
                use.downloads = max(Disk.weight(place) - list, 0)
            }
            for folder in caches { use.cache += Disk.weight(folder) }
            use.free = probe()
            return use
        }.value
        usage = found
    }

    // Clears what the app can fetch again: pictures, pages and temporary
    // files. Downloads, the library and the account are left alone.
    func clearCache(web: (() -> Void)? = nil) async {
        guard !clearing else { return }
        clearing = true
        URLCache.shared.removeAllCachedResponses()
        web?()
        let folders = scratch
        await Task.detached(priority: .utility) {
            for folder in folders { Disk.empty(folder) }
        }.value
        await measure()
        clearing = false
        announce?(Notice(text: "Cache cleared."))
    }
}
