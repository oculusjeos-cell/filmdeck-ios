import Foundation
import Observation

// One list the service keeps: a named chart, or a page of a tab's mixed titles.
struct FeedKey: Hashable, Sendable {
    let group: String
    var list: String?
    var page = 0

    var name: String {
        var text = group
        if let list { text += ":" + list }
        return page == 0 ? text : text + "#\(page)"
    }

    func path(page number: Int? = nil) -> String {
        var text = "/discover?group=" + group
        if let list {
            text += "&list=" + (list.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
        }
        return text + "&page=\(number ?? page)"
    }
}

// Reads a list of titles one by one, so one bad entry cannot hide the rest.
// Entries that are not a title, or repeat one, are counted and left out.
struct LooseFilms: Decodable {
    private struct Entry: Decodable {
        let film: Film?
        init(from decoder: Decoder) throws { film = try? Film(from: decoder) }
    }
    let films: [Film]
    let rejected: Int

    init(from decoder: Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([Entry].self)
        var seen = Set<String>()
        let good = entries.compactMap(\.film).filter { $0.valid && seen.insert($0.imdb).inserted }
        films = good
        rejected = entries.count - good.count
    }
}

// One page of a list as the service sends it. Titles keep the service's order.
struct FeedPage: Decodable, Sendable {
    let group: String
    let list: String?
    let films: [Film]
    let rejected: Int
    let end: Bool
    let pages: Int?
    // When the service last worked the list out, in milliseconds.
    let asOf: Double?
    // live, partial or stale, in the service's own words.
    let freshness: String?
    let basis: String?
    let window: Int?

    private enum Keys: String, CodingKey {
        case group, list, items, end, pages, asOf, freshness, basis, activityWindowDays
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        group = try box.decode(String.self, forKey: .group)
        list = try? box.decode(String.self, forKey: .list)
        let loose = try box.decode(LooseFilms.self, forKey: .items)
        films = loose.films
        rejected = loose.rejected
        end = (try? box.decode(Bool.self, forKey: .end)) ?? false
        pages = try? box.decode(Int.self, forKey: .pages)
        asOf = try? box.decode(Double.self, forKey: .asOf)
        freshness = try? box.decode(String.self, forKey: .freshness)
        basis = try? box.decode(String.self, forKey: .basis)
        window = try? box.decode(Int.self, forKey: .activityWindowDays)
    }

    // An answer counts only for the tab and the list it names. A mixed page names no list,
    // so it never stands in for a chart, and a chart never stands in for a mixed page.
    func answers(_ key: FeedKey) -> Bool { group == key.group && list == key.list }
}

// The service's newly checked titles.
private struct AddedPage: Decodable {
    let items: LooseFilms
}

// The first page of a list, as this phone last received it.
struct FeedEntry: Codable, Equatable {
    var films: [Film]
    var fetched: Date
    var asOf: Double?
    var freshness: String?
    var basis: String?
    var window: Int?
    // The list goes on past this page.
    var more: Bool
    var rejected: Int
}

// One row of Home: what it is called and where its titles come from.
struct RowPlan: Identifiable {
    enum Source {
        // A chart the service ranks. Shown in the service's order, with nothing added.
        case list(String)
        // The tab's own chart, as it is.
        case chart
        // The titles of the tab's chart that fit, in the chart's order.
        case pick((Film) -> Bool)
    }
    let id: String
    let title: String
    let source: Source
    // Ordered by release day, so each title shows its day.
    var dated = false
}

struct HomeRow: Identifiable {
    let id: String
    let title: String
    let films: [Film]
    // The list See all can read on from.
    var feed: FeedKey?
    var dated = false
}

// Which rows each tab of Home has, in order.
enum Lineup {
    static func chart(_ kind: SectionKind) -> FeedKey { FeedKey(group: kind.rawValue, list: "top") }

    // The lists a tab reads, the ones at the top of the page first. Docs and
    // Anime sort one chart into their rows, so they read further into it.
    static func keys(_ kind: SectionKind) -> [FeedKey] {
        if kind == .documentaries || kind == .anime {
            return (0..<3).map { FeedKey(group: kind.rawValue, list: "top", page: $0) }
        }
        var seen = Set<String>()
        let lists: [String] = plans(kind).map { plan in
            if case .list(let name) = plan.source { return name }
            return "top"
        }
        return lists.filter { seen.insert($0).inserted }.map { FeedKey(group: kind.rawValue, list: $0) }
    }

    // A tab's mixed pages, read only while the service has no chart for the tab.
    static func spare(_ kind: SectionKind) -> [FeedKey] {
        switch kind {
        case .movies, .tv: return []
        case .documentaries, .anime: return (0..<3).map { FeedKey(group: kind.rawValue, page: $0) }
        }
    }

    static func plans(_ kind: SectionKind) -> [RowPlan] {
        switch kind {
        case .movies:
            return charts + [
                genre("action", "Action & Adventure", "Action"),
                genre("comedy", "Comedies", "Comedy"),
                genre("horror", "Horror Movies", "Horror"),
                genre("scifi", "Sci-Fi & Fantasy", "Sci-Fi"),
                genre("anim", "Animation", "Animation"),
                genre("drama", "Dramas", "Drama"),
                genre("thriller", "Thrillers", "Thriller")
            ]
        case .tv:
            return charts + [
                genre("tv-drama", "TV Dramas", "Drama"),
                genre("tv-crime", "Crime & Mystery", "Crime"),
                genre("tv-comedy", "Comedies", "Comedy"),
                genre("tv-scifi", "Sci-Fi & Fantasy", "Sci-Fi")
            ]
        case .documentaries:
            return [
                RowPlan(id: "top", title: "Trending Now", source: .chart),
                pick("doc-crime", "True Crime") { has($0, "Crime") },
                pick("doc-music", "Music & Culture") { has($0, "Music") },
                pick("doc-nature", "Nature & Wildlife") {
                    about($0, #"\b(nature|wildlife|wild animals?|animals?|planet|oceans?|sea life|forests?|jungle|species|ecosystems?|climate|national park|birds?|whales?|sharks?)\b"#)
                },
                pick("doc-mind", "Tech & Society") {
                    about($0, #"\b(technology|tech|internet|online|social media|silicon valley|algorithms?|artificial intelligence|A\.I\.|data|surveillance|hackers?|hacking|crypto\w*|smartphones?|facebook|google|apple|amazon)\b"#)
                }
            ]
        case .anime:
            return [
                RowPlan(id: "top", title: "Trending Now", source: .chart),
                pick("anime-ghibli", "Studio Ghibli & Miyazaki") { feature($0) && about($0, #"\bGhibli\b"#) },
                pick("anime-modern-films", "Modern Anime Films") { feature($0) && ($0.year ?? 0) >= 2000 },
                pick("anime-classic-films", "Classic & Cult Films") { feature($0) && (1...1999).contains($0.year ?? 0) },
                pick("anime-shonen-films", "Shonen Blockbusters") { feature($0) && has($0, "Action") },
                pick("anime-shonen", "Shonen Battle Series") { $0.isSeries && has($0, "Action") },
                pick("anime-essentials", "Modern Masterpieces") { $0.isSeries && ($0.rating ?? 0) >= 8.3 },
                pick("anime-romance", "Romance & Slice of Life") { $0.isSeries && has($0, "Romance") },
                pick("anime-isekai", "Isekai & Fantasy") {
                    $0.isSeries && about($0, #"\b(another world|other world|isekai|reincarnat\w*|transported|summoned|parallel world|fantasy world|video game world|game world|trapped in)\b"#)
                },
                pick("anime-classic-series", "Retro & Classic Series") { $0.isSeries && (1...2004).contains($0.year ?? 0) },
                pick("anime-docs", "Anime Documentaries") { has($0, "Documentary") }
            ]
        }
    }

    // The four charts Movies and Shows share.
    private static let charts = [
        RowPlan(id: "new", title: "New Releases", source: .list("new"), dated: true),
        RowPlan(id: "top", title: "Trending Now", source: .list("top")),
        RowPlan(id: "popular", title: "Popular Favorites", source: .list("popular")),
        RowPlan(id: "rated", title: "Top Rated", source: .list("rated"))
    ]

    private static func genre(_ id: String, _ title: String, _ name: String) -> RowPlan {
        RowPlan(id: id, title: title, source: .list("genre:" + name))
    }

    private static func pick(_ id: String, _ title: String, _ fits: @escaping (Film) -> Bool) -> RowPlan {
        RowPlan(id: id, title: title, source: .pick(fits))
    }

    private static func has(_ film: Film, _ genre: String) -> Bool { film.genres?.contains(genre) == true }

    private static func feature(_ film: Film) -> Bool { film.kind != "tv" && film.kind != "documentary" }

    private static func about(_ film: Film, _ pattern: String) -> Bool {
        (film.title + " " + (film.description ?? ""))
            .range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

// Every ranked row comes from here. Each list is the service's own, kept in
// its order with nothing left out. A copy is saved on the phone, so the last answer still shows
// when the service cannot be reached, and the page says so.
@MainActor @Observable
final class Feeds {
    // How a page stands with the service.
    enum Standing: Equatable {
        // Nothing has answered yet and nothing is saved.
        case waiting
        // What shows is the service's current answer.
        case current
        // The service answered, and says its own charts are old.
        case behind(Date?)
        // The service could not be reached. This phone's saved copy shows.
        case saved(Date)
        // The service could not be reached and nothing is saved.
        case builtIn

        var tag: String {
            switch self {
            case .waiting: return "waiting"
            case .current: return "current"
            case .behind: return "behind"
            case .saved: return "saved"
            case .builtIn: return "built-in"
            }
        }

        // What the page says above its rows. Nothing when all is current.
        var words: (title: String, detail: String)? {
            switch self {
            case .waiting, .current:
                return nil
            case .behind(let date):
                return ("Charts are behind", date.map { "FilmDeck last updated them " + Self.stamp($0) + "." }
                        ?? "FilmDeck has not updated them lately.")
            case .saved(let date):
                return ("Could not reach FilmDeck", "Showing titles saved " + Self.stamp(date) + ".")
            case .builtIn:
                return ("Could not reach FilmDeck", "Showing the built-in collections.")
            }
        }

        static func stamp(_ date: Date) -> String {
            date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        }
    }

    private struct Saved: Codable {
        let version: Int
        let entries: [String: FeedEntry]
    }

    // A list is asked for again once its answer is this old.
    nonisolated static let window: TimeInterval = 15 * 60
    // A list that could not be reached is tried again this soon. Coming back
    // to the app also asks again for any answer older than this.
    nonisolated static let again: TimeInterval = 60
    // A saved list older than this is not shown.
    nonisolated static let keep: TimeInterval = 30 * 24 * 60 * 60

    private(set) var entries: [String: FeedEntry] = [:]
    // Lists the service says it does not have. Nothing of them is shown.
    private(set) var absent: Set<String> = []
    // Lists that could not be fetched on the last try.
    private(set) var unreached: Set<String> = []
    // When each list was last answered, or last failed.
    private(set) var asked: [String: Date] = [:]
    // Titles the service has newly checked. Their own row, never mixed into a chart.
    private(set) var added: [Film] = []
    @ObservationIgnored private var flying: Set<String> = []
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private let load: @Sendable (String) async throws -> Data
    @ObservationIgnored private let now: () -> Date

    init(file: URL? = nil,
         load: @escaping @Sendable (String) async throws -> Data = { try await Site.data($0) },
         now: @escaping () -> Date = { Date() }) {
        self.file = file
        self.load = load
        self.now = now
        guard let file, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version == 1 else { return }
        let moment = now()
        entries = saved.entries.filter {
            let age = moment.timeIntervalSince($0.value.fetched)
            return age < Self.keep && age > -60
        }
    }

    // MARK: Asking the service

    // Everything a tab of Home shows. The charts at the top of the page come
    // first, so the first screen fills in one step. An answer newer than `age`
    // is kept: zero asks for everything again.
    func refresh(section kind: SectionKind, olderThan age: TimeInterval = Feeds.window) async {
        await inTurn {
            let keys = Lineup.keys(kind)
            await self.refresh(Array(keys.prefix(4)), olderThan: age)
            await self.refresh(Array(keys.dropFirst(4)), olderThan: age)
            if self.absent.contains(Lineup.chart(kind).name) {
                await self.refresh(Lineup.spare(kind), olderThan: age)
            }
            await self.refreshAdded(olderThan: age)
        }
    }

    // The charts Search opens with.
    func refreshPicks(olderThan age: TimeInterval = Feeds.window) async {
        await inTurn {
            await self.refresh(Self.pickKinds.map(Lineup.chart), olderThan: age)
            for kind in Self.pickKinds where self.absent.contains(Lineup.chart(kind).name) {
                await self.refresh(Lineup.spare(kind), olderThan: age)
            }
        }
    }

    // One round at a time, in the order asked, so a page fills top first and
    // two rounds never fetch the same list twice.
    private func inTurn(_ work: @escaping @MainActor () async -> Void) async {
        let earlier = queue
        let mine = Task { @MainActor in
            await earlier?.value
            await work()
        }
        queue = mine
        await mine.value
    }

    // Asks for every list that is due. A list that cannot be reached keeps its
    // saved copy. A list the service no longer has is dropped, so nothing of
    // it lingers.
    func refresh(_ keys: [FeedKey], olderThan age: TimeInterval = Feeds.window) async {
        let moment = now()
        var seen = Set<String>()
        let due = keys.filter { seen.insert($0.name).inserted && self.due($0.name, olderThan: age, at: moment) }
        guard !due.isEmpty else { return }
        due.forEach { flying.insert($0.name) }
        let load = self.load
        let results = await withTaskGroup(of: (FeedKey, Result<FeedPage, Error>).self) { group in
            for key in due {
                group.addTask {
                    do {
                        let data = try await load(key.path())
                        return (key, .success(try JSONDecoder().decode(FeedPage.self, from: data)))
                    } catch {
                        return (key, .failure(error))
                    }
                }
            }
            var all: [(FeedKey, Result<FeedPage, Error>)] = []
            for await result in group { all.append(result) }
            return all
        }
        let stamp = now()
        for (key, result) in results {
            let name = key.name
            flying.remove(name)
            switch result {
            case .success(let page) where page.answers(key):
                entries[name] = FeedEntry(films: page.films, fetched: stamp, asOf: page.asOf,
                                          freshness: page.freshness, basis: page.basis, window: page.window,
                                          more: !page.end, rejected: page.rejected)
                absent.remove(name)
                unreached.remove(name)
                asked[name] = stamp
            case .success:
                // An answer for some other list is no answer.
                unreached.insert(name)
                asked[name] = stamp
            case .failure(let error):
                if Self.cancelled(error) { continue }
                if let refusal = error as? APIError, refusal.status == 400 || refusal.status == 404 {
                    absent.insert(name)
                    unreached.remove(name)
                    entries[name] = nil
                } else {
                    unreached.insert(name)
                }
                asked[name] = stamp
            }
        }
        save()
    }

    // One further page of a list, for a page that reads on. Never saved.
    func page(_ key: FeedKey, _ number: Int) async throws -> FeedPage {
        let data = try await load(key.path(page: number))
        let page = try JSONDecoder().decode(FeedPage.self, from: data)
        guard page.answers(key) else { throw URLError(.cannotParseResponse) }
        return page
    }

    private func refreshAdded(olderThan age: TimeInterval) async {
        let name = "fresh"
        guard due(name, olderThan: age, at: now()) else { return }
        flying.insert(name)
        defer { flying.remove(name) }
        do {
            let data = try await load("/fresh")
            added = try JSONDecoder().decode(AddedPage.self, from: data).items.films
            unreached.remove(name)
        } catch {
            if Self.cancelled(error) { return }
            unreached.insert(name)
        }
        asked[name] = now()
    }

    private func due(_ name: String, olderThan age: TimeInterval, at moment: Date) -> Bool {
        if flying.contains(name) { return false }
        guard let last = asked[name] else { return true }
        return moment.timeIntervalSince(last) >= (unreached.contains(name) ? min(age, Self.again) : age)
    }

    private static func cancelled(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(Saved(version: 1, entries: entries)) else { return }
        let last = writing
        writing = Task.detached(priority: .utility) {
            await last?.value
            try? data.write(to: file, options: .atomic)
        }
    }

    // Waits until the saved copy is on disk.
    func settle() async { await writing?.value }

    // MARK: Reading

    // The lists a tab's rows are reading right now.
    func watched(_ kind: SectionKind) -> [FeedKey] {
        let spare = Lineup.spare(kind)
        return !spare.isEmpty && absent.contains(Lineup.chart(kind).name) ? spare : Lineup.keys(kind)
    }

    func standing(for kind: SectionKind) -> Standing { standing(watched(kind)) }

    var pickStanding: Standing {
        standing(Self.pickKinds.flatMap { kind -> [FeedKey] in
            let chart = Lineup.chart(kind)
            return absent.contains(chart.name) ? Lineup.spare(kind) : [chart]
        })
    }

    func standing(_ keys: [FeedKey]) -> Standing {
        let names = keys.map(\.name)
        let held = names.compactMap { entries[$0] }
        let missed = names.filter { unreached.contains($0) }
        if held.isEmpty {
            if !missed.isEmpty { return .builtIn }
            return names.allSatisfy { asked[$0] != nil } ? .current : .waiting
        }
        if !missed.isEmpty {
            let stale = missed.compactMap { entries[$0]?.fetched }.min()
            return .saved(stale ?? held.map(\.fetched).min() ?? now())
        }
        let old = held.filter { $0.freshness == "stale" }
        if !old.isEmpty {
            return .behind(old.compactMap(\.asOf).min().map { Date(timeIntervalSince1970: $0 / 1000) })
        }
        return .current
    }

    // The tab's own chart, or its mixed pages while the service has no chart for it.
    func pool(_ kind: SectionKind) -> [Film] {
        let chart = Lineup.keys(kind).filter { $0.list == "top" }.flatMap { entries[$0.name]?.films ?? [] }
        if !chart.isEmpty { return chart }
        return Lineup.spare(kind).flatMap { entries[$0.name]?.films ?? [] }
    }

    // A tab's rows, top to bottom. Every row is the service's list and
    // nothing else, so a title the service dropped is gone from it. With no
    // answer and no saved copy, only the built-in collections show: a row that
    // claims to be new or trending is never filled from the app itself.
    func rows(_ kind: SectionKind, catalog: Catalog) -> [HomeRow] {
        let chart = pool(kind)
        let builtIn = standing(for: kind) == .builtIn
        var rows: [HomeRow] = Lineup.plans(kind).compactMap { plan -> HomeRow? in
            var films: [Film] = []
            var feed: FeedKey?
            switch plan.source {
            case .list(let name):
                let key = FeedKey(group: kind.rawValue, list: name)
                if let entry = entries[key.name] {
                    films = entry.films
                    feed = entry.more ? key : nil
                } else if builtIn, name.hasPrefix("genre:") {
                    films = catalog.unique(catalog.collection(plan.id))
                }
            case .chart:
                let key = Lineup.chart(kind)
                if let entry = entries[key.name] {
                    films = entry.films
                    feed = entry.more ? key : nil
                }
            case .pick(let fits):
                films = builtIn ? catalog.unique(catalog.collection(plan.id)) : chart.filter(fits)
            }
            let shown = catalog.distinct(films)
            guard !shown.isEmpty else { return nil }
            return HomeRow(id: plan.id, title: plan.title, films: shown, feed: feed, dated: plan.dated)
        }
        let fresh = catalog.distinct(added.filter { kind == .movies ? !$0.isSeries : kind == .tv && $0.isSeries })
        if !fresh.isEmpty {
            rows.insert(HomeRow(id: "added", title: "Just Added", films: fresh), at: min(1, rows.count))
        }
        return rows
    }

    // Everything a tab's lists hold, for choosing what the tab features: its
    // trending chart, its new releases, and its other lists. Only the tab's own
    // lists are read, so a pick always belongs to the tab it shows on.
    func field(_ kind: SectionKind) -> (chart: [Film], fresh: [Film], rest: [Film]) {
        var fresh: [Film] = []
        var rest: [Film] = []
        for key in Lineup.keys(kind) {
            guard key.list != "top", let films = entries[key.name]?.films else { continue }
            if key.list == "new" { fresh += films } else { rest += films }
        }
        rest += added.filter { kind == .movies ? !$0.isSeries : kind == .tv && $0.isSeries }
        return (pool(kind), fresh, rest)
    }

    // The head of a tab's chart, or of its first row: what the tab features
    // for a library with no history.
    func spotlight(_ kind: SectionKind, catalog: Catalog) -> [Film] {
        let chart = catalog.distinct(pool(kind))
        if !chart.isEmpty { return Array(chart.prefix(6)) }
        let first = rows(kind, catalog: catalog).first { $0.id != "added" }
        return Array((first?.films ?? []).prefix(6))
    }

    // What Search opens with: the head of each chart. The built-in picks show
    // only when the service could not be reached and nothing is saved.
    func picks(catalog: Catalog) -> [Film] {
        let live = Self.pickKinds.flatMap { Array(catalog.distinct(pool($0)).prefix(6)) }
        if !live.isEmpty { return catalog.distinct(live) }
        guard pickStanding == .builtIn else { return [] }
        return catalog.unique(["popular", "tv-drama", "anime-modern-films"].flatMap {
            Array(catalog.collection($0).prefix(6))
        })
    }

    // Every title the service has listed here, for search on the phone and for related titles.
    var known: [Film] { entries.keys.sorted().flatMap { entries[$0]?.films ?? [] } + added }

    private static let pickKinds: [SectionKind] = [.movies, .tv, .anime]

    // MARK: Test runs

    // A tab's rows as plain text: each row's first titles, in order. New
    // Releases carries each title's release day.
    func outline(_ kind: SectionKind, catalog: Catalog) -> String {
        rows(kind, catalog: catalog).map { row in
            row.id + "=" + row.films.prefix(12).map { row.dated ? $0.id + "@" + ($0.released ?? "") : $0.id }
                .joined(separator: ",")
        }.joined(separator: ";")
    }

    // How a tab stands, and each of its lists: titles held, the service's own
    // words about it, entries turned away.
    func report(_ kind: SectionKind) -> String {
        let lists = watched(kind).map { key -> String in
            let name = key.name
            if absent.contains(name) { return name + " absent" }
            guard let entry = entries[name] else {
                return name + (unreached.contains(name) ? " unreached" : " waiting")
            }
            let stamp = entry.asOf.map { String(Int($0)) } ?? "none"
            return name + (unreached.contains(name) ? " saved" : " held") + " \(entry.films.count)"
                + " freshness=\(entry.freshness ?? "none") basis=\(entry.basis ?? "none") asOf=\(stamp)"
                + " rejected=\(entry.rejected)"
        }
        return standing(for: kind).tag + " | " + lists.joined(separator: "; ")
    }
}
