import Foundation

// What a title is like, as far as this phone knows it.
struct Traits: Equatable {
    var genres: Set<String>
    // The tab it belongs to: movies, tv, anime or documentaries.
    var group: String
    var series: Bool
    var year: Int
}

// A title the viewer chose, and how much it says about what they like.
struct TasteSeed: Equatable {
    let imdb: String
    let weight: Double
    let stamp: Double
    let traits: Traits
}

// Chooses the titles a tab of Home features, for the library that is showing.
// The rules are the ones FilmDeck's page uses for its own picks. A finished
// title counts 1, one left unfinished 0.8 (less when it was dropped in its
// first minutes) and a saved one 0.5. Each fades over 120 days to a quarter,
// and a show watched for many episodes counts up to twice. A title is picked
// for the genres it shares with those, rare genres more than common ones,
// then for its tab, its kind and its era. Where it stands on the charts, how
// new it is and how well it is rated move it a little, and the six picks are
// spread so one taste does not fill them all. Nothing already watched, in
// progress or saved is picked, and nothing that is not out yet. With no
// history the picks are the head of the service's chart. All of it happens
// on the phone.
enum Taste {
    static let seats = 6
    // How many more picks the For You row holds, and the fewest worth a row.
    static let rail = 18
    static let railLeast = 3
    static let seedLimit = 60
    // How much a pick's own score counts against being unlike the picks before it.
    static let variety = 0.8

    // Every title the library already holds. None of them is featured.
    static func seen(_ library: LibraryData) -> Set<String> {
        Set((library.history + library.continueWatching + library.watchLater).map(\.imdb))
    }

    // Changes whenever what the library holds changes.
    static func signature(_ library: LibraryData) -> String {
        let lists = [library.history, library.continueWatching, library.watchLater]
        return lists.map { "\($0.count):" + $0.prefix(12).map(\.imdb).joined(separator: ",") }.joined(separator: "|")
    }

    // What one play says. A title with no measured spot was opened on an
    // older player: in History it counts as watched.
    static func strength(_ record: Record, watched: Bool) -> Double {
        guard let progress = record.progress else { return watched ? 1 : 0.8 }
        if progress >= 0.9 { return 1 }
        return 0.8 * min(1, max(0.3, progress / 0.2))
    }

    static func traits(_ film: Film, group: String? = nil, learned: [String]? = nil) -> Traits {
        let names = (film.genres?.isEmpty == false ? film.genres : learned) ?? []
        let genres = Set(names.map { $0.lowercased() }.filter { !$0.isEmpty })
        let place = group ?? (genres.contains("documentary") ? "documentaries" : film.isSeries ? "tv" : "movies")
        return Traits(genres: genres, group: place, series: film.isSeries, year: film.year ?? 0)
    }

    // The titles that say what this library likes, the strongest first.
    // `known` holds the titles the lists on this phone describe, `learned`
    // the genres looked up for the rest, `groups` the tab of each built-in title.
    static func seeds(_ library: LibraryData, known: [String: Film], learned: [String: [String]] = [:],
                      groups: [String: String] = [:], now: Date = Date()) -> [TasteSeed] {
        let clock = now.timeIntervalSince1970 * 1000
        var plays: [String: Int] = [:]
        for record in library.history + library.continueWatching { plays[record.imdb, default: 0] += 1 }

        var marks: [(Record, Double)] = []
        for record in library.history { marks.append((record, strength(record, watched: true))) }
        for record in library.continueWatching { marks.append((record, strength(record, watched: false))) }
        for record in library.watchLater { marks.append((record, 0.5)) }

        var weights: [String: Double] = [:]
        var stamps: [String: Double] = [:]
        var records: [String: Record] = [:]
        var order: [String] = []
        for (record, base) in marks {
            let stamp = record.ts ?? 0
            let age = stamp > 0 ? max(0, (clock - stamp) / 86_400_000) : 30
            let fade = max(0.25, 1 - age / 120)
            let again = min(2, 1 + 0.25 * log2(Double(max(plays[record.imdb] ?? 1, 1))))
            let weight = base * fade * again
            if records[record.imdb] == nil {
                records[record.imdb] = record
                order.append(record.imdb)
            }
            weights[record.imdb] = max(weights[record.imdb] ?? 0, weight)
            stamps[record.imdb] = max(stamps[record.imdb] ?? 0, stamp)
        }

        var seeds: [TasteSeed] = []
        for imdb in order {
            guard let record = records[imdb] else { continue }
            let film = known[imdb] ?? record.film
            var mine = traits(film, group: groups[imdb], learned: learned[imdb])
            if mine.year == 0 { mine.year = record.film.year ?? 0 }
            // A title nothing is known about cannot say what else fits.
            guard !mine.genres.isEmpty else { continue }
            seeds.append(TasteSeed(imdb: imdb, weight: weights[imdb] ?? 0, stamp: stamps[imdb] ?? 0, traits: mine))
        }
        seeds.sort { one, two in
            if one.weight != two.weight { return one.weight > two.weight }
            if one.stamp != two.stamp { return one.stamp > two.stamp }
            return one.imdb < two.imdb
        }
        return Array(seeds.prefix(seedLimit))
    }

    // Library titles whose genres this phone does not know yet, the newest first.
    static func unknown(_ library: LibraryData, known: [String: Film], learned: [String: [String]]) -> [Record] {
        var met = Set<String>()
        return (library.history + library.continueWatching + library.watchLater).filter { record in
            guard met.insert(record.imdb).inserted else { return false }
            return known[record.imdb]?.genres?.isEmpty != false && learned[record.imdb] == nil
        }
    }

    // Rare genres say more than common ones.
    static func genreWeights(_ all: [Traits]) -> [String: Double] {
        var counts: [String: Int] = [:]
        for item in all {
            for genre in item.genres { counts[genre, default: 0] += 1 }
        }
        let total = Double(max(all.count, 1))
        return counts.mapValues { log(1 + total / Double($0)) }
    }

    // Zero when no genre ties the two. Otherwise the shared genres, then tab, kind and era.
    static func similarity(_ one: Traits, _ two: Traits, weights: [String: Double]) -> Double {
        var shared = 0.0
        var union = 0.0
        for genre in one.genres.union(two.genres) {
            let weight = weights[genre] ?? 1
            union += weight
            if one.genres.contains(genre) && two.genres.contains(genre) { shared += weight }
        }
        guard union > 0, shared > 0 else { return 0 }
        var score = shared / union
        if one.group == two.group { score += 0.3 }
        if one.series == two.series { score += 0.1 }
        if one.year > 0, two.year > 0 {
            score += 0.15 * max(0, 1 - Double(abs(one.year - two.year)) / 25)
        }
        return score
    }

    // Out by now, as far as the service has said.
    static func released(_ film: Film, now: Date) -> Bool {
        if let day = film.releaseDate { return day <= now }
        if let year = film.year { return year <= Calendar.current.component(.year, from: now) }
        return true
    }

    // The same number for a title all day, and another the next day.
    static func daily(_ imdb: String, day: Int) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in (imdb + "#\(day)").utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }

    private struct Scored {
        let film: Film
        let traits: Traits
        let score: Double
        let tie: UInt64
    }

    // The titles to feature. `chart` is the tab's trending chart in the
    // service's order, `fresh` its new releases, `rest` its other lists.
    static func picks(chart: [Film], fresh: [Film] = [], rest: [Film] = [], group: String,
                      seeds: [TasteSeed], seen: Set<String> = [], seats: Int = Taste.seats,
                      fill: Bool = true, now: Date = Date()) -> [Film] {
        var order: [Film] = []
        var met = Set<String>()
        for film in chart + fresh + rest {
            guard film.valid, !seen.contains(film.imdb), released(film, now: now) else { continue }
            if met.insert(film.imdb).inserted { order.append(film) }
        }
        // No history yet: the head of the chart, as the service ranks it.
        guard !seeds.isEmpty, !order.isEmpty else { return Array(order.prefix(seats)) }

        var place: [String: Int] = [:]
        for (index, film) in chart.enumerated() where place[film.imdb] == nil { place[film.imdb] = index }
        let new = Set(fresh.map(\.imdb))
        let all = order.map { traits($0, group: group) }
        let weights = genreWeights(all + seeds.map(\.traits))
        var strength = 0.0
        for seed in seeds { strength += seed.weight }
        let year = Calendar.current.component(.year, from: now)
        let day = Int(now.timeIntervalSince1970 / 86_400)
        let length = Double(max(chart.count, 1))

        var scored: [Scored] = []
        for (index, film) in order.enumerated() {
            let mine = all[index]
            var near = 0.0
            for seed in seeds {
                let close = similarity(mine, seed.traits, weights: weights)
                if close > 0 { near += seed.weight * close * close }
            }
            guard near > 0, strength > 0 else { continue }
            var score = near / strength
            // What is trending and what is new move a pick up a little.
            if let spot = place[film.imdb] { score += 0.06 * (1 - Double(spot) / length) }
            if new.contains(film.imdb) { score += 0.04 }
            if let rating = film.rating, rating > 0 { score += 0.04 * min(2.5, max(-2, rating - 6.8)) }
            if let made = film.year, made >= year - 1 { score += 0.03 }
            let tie = daily(film.imdb, day: day)
            score += 0.01 * Double(tie % 1_000) / 1_000
            scored.append(Scored(film: film, traits: mine, score: score, tie: tie))
        }
        scored.sort { one, two in
            if one.score != two.score { return one.score > two.score }
            if one.tie != two.tie { return one.tie < two.tie }
            return one.film.imdb < two.film.imdb
        }

        // Each next pick gives up a little score to be unlike the picks before it.
        var pool = Array(scored.prefix(48))
        var nearness = Array(repeating: 0.0, count: pool.count)
        let top = max(pool.first?.score ?? 1, 0.000_001)
        var chosen: [Scored] = []
        while chosen.count < seats, !pool.isEmpty {
            var best = 0
            var value = -Double.infinity
            for index in pool.indices {
                let worth = variety * (pool[index].score / top) - (1 - variety) * nearness[index]
                if worth > value {
                    value = worth
                    best = index
                }
            }
            let pick = pool.remove(at: best)
            nearness.remove(at: best)
            chosen.append(pick)
            for index in pool.indices {
                let close = min(1, similarity(pool[index].traits, pick.traits, weights: weights) / 1.5)
                nearness[index] = max(nearness[index], close)
            }
        }

        // Seats taste could not fill go to the chart, in its order.
        var films = chosen.map(\.film)
        // A row that says it is for the viewer holds only what taste chose.
        guard fill else { return films }
        var used = Set(films.map(\.imdb))
        for film in order {
            if films.count >= seats { break }
            if used.insert(film.imdb).inserted { films.append(film) }
        }
        return films
    }
}

extension Deck {
    // The titles at the top of a tab of Home, chosen again whenever the
    // library that is showing, the charts or what is known about a title changes.
    func featured(_ kind: SectionKind, now: Date = Date()) -> [Film] {
        let field = feeds.field(kind)
        let usual = feeds.spotlight(kind, catalog: catalog)
        guard !field.chart.isEmpty else { return usual }
        let data = library.data
        let seeds = Taste.seeds(data, known: described, learned: learned, groups: groups, now: now)
        let picks = Taste.picks(chart: catalog.distinct(field.chart), fresh: field.fresh, rest: field.rest,
                                group: kind.rawValue, seeds: seeds, seen: Taste.seen(data), now: now)
        return picks.isEmpty ? usual : picks
    }

    // The For You row of a tab: what taste picks next, past the titles
    // featured at the top. Empty until the library says what it likes, and
    // never padded from the charts. Like the page's row, it is worked out on
    // the device from the library that is showing, so it follows the account.
    func forYou(_ kind: SectionKind, lead: [Film], now: Date = Date()) -> [Film] {
        let field = feeds.field(kind)
        guard !field.chart.isEmpty else { return [] }
        let data = library.data
        let seeds = Taste.seeds(data, known: described, learned: learned, groups: groups, now: now)
        guard !seeds.isEmpty else { return [] }
        let shown = Set(lead.map(\.id))
        let picks = Taste.picks(chart: catalog.distinct(field.chart), fresh: field.fresh, rest: field.rest,
                                group: kind.rawValue, seeds: seeds, seen: Taste.seen(data),
                                seats: Taste.seats + Taste.rail, fill: false, now: now)
        let mine = Array(picks.filter { !shown.contains($0.id) }.prefix(Taste.rail))
        return mine.count >= Taste.railLeast ? mine : []
    }

    // Every title a list on this phone describes: the built-in ones, then the service's.
    var described: [String: Film] {
        var all = titles
        for film in feeds.known where all[film.id]?.genres?.isEmpty != false && film.genres?.isEmpty == false {
            all[film.id] = film
        }
        return all
    }
}
