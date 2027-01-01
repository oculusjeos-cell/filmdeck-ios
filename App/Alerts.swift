import Foundation

// A show the viewer caught up on comes back to Continue Watching when an
// episode airs after the last one they finished. The rules are the ones
// FilmDeck's page uses, so the phone and the page raise the same alerts and
// never raise one twice: the alert is kept in the title's synced choices, and
// removing the card dismisses it on every device. Only a recent finish counts,
// never a show finished long ago or one marked watched in bulk.
enum NewEpisodes {
    static let day = 86_400_000.0
    static let finishWindow = 120 * day
    static let airWindow = 60 * day
    static let recheck = 12 * 3_600_000.0
    static let maxChecks = 6
    static let bulkGap = 1_000.0

    // How an alert names its episode in the synced choices.
    static func mark(_ season: Int, _ episode: Int) -> String { "S\(season)E\(episode)" }

    // The episode each show was last finished at. Specials sit outside the order.
    static func frontiers(_ history: [Record]) -> [String: Record] {
        var out: [String: Record] = [:]
        for record in history {
            guard record.film.isSeries, record.completed, (record.season ?? 0) > 0, (record.episode ?? 0) > 0 else { continue }
            if let held = out[record.imdb], (held.ts ?? 0) >= (record.ts ?? 0) { continue }
            out[record.imdb] = record
        }
        return out
    }

    // The finish was one of several episodes marked watched at once.
    static func bulk(_ history: [Record], _ frontier: Record) -> Bool {
        let at = frontier.ts ?? 0
        return history.contains {
            $0.film.isSeries && $0.imdb == frontier.imdb && $0.id != frontier.id && abs(($0.ts ?? 0) - at) <= bulkGap
        }
    }

    // Shows worth asking about now, the most recent finish first.
    static func candidates(_ library: LibraryData, now: Double, checks: [String: Double] = [:]) -> [Record] {
        let showing = Set(library.continueWatching.filter { $0.film.isSeries }.map(\.imdb))
        var out: [Record] = []
        for (imdb, frontier) in frontiers(library.history) {
            let at = frontier.ts ?? 0
            guard !showing.contains(imdb), at > 0, at <= now, now - at <= finishWindow else { continue }
            if let held = library.preferences[imdb], held.alert != nil, let raised = held.alertAt, Double(raised) >= at {
                continue
            }
            if let checked = checks[imdb], checked > now - recheck { continue }
            if bulk(library.history, frontier) { continue }
            out.append(frontier)
        }
        out.sort { one, two in
            if (one.ts ?? 0) != (two.ts ?? 0) { return (one.ts ?? 0) > (two.ts ?? 0) }
            return one.imdb < two.imdb
        }
        return Array(out.prefix(maxChecks))
    }

    // The episode after one, as the show's seasons list them.
    static func next(_ seasons: [Season], season: Int, episode: Int) -> (season: Int, episode: Int)? {
        let order = seasons.filter { $0.n > 0 }.sorted { $0.n < $1.n }
        guard let current = order.first(where: { $0.n == season }) else { return nil }
        let listed = (current.episodes ?? []).map(\.n).filter { $0 > 0 }
        if let later = listed.filter({ $0 > episode }).min() { return (season, later) }
        if listed.isEmpty, (current.eps ?? 0) > episode { return (season, episode + 1) }
        guard let following = order.first(where: { $0.n > season }) else { return nil }
        let first = (following.episodes ?? []).map(\.n).filter { $0 > 0 }.min()
        if let first { return (following.n, first) }
        return (following.eps ?? 0) > 0 ? (following.n, 1) : nil
    }

    // An air date is a calendar day, read as the start of that day in UTC.
    static func aired(_ text: String?) -> Double? {
        guard let text, text.count >= 10 else { return nil }
        let parts = text.prefix(10).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let year = parts[0], let month = parts[1], let day = parts[2],
              (1900...2200).contains(year), (1...12).contains(month), (1...31).contains(day) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        return date.timeIntervalSince1970 * 1000
    }

    // The next episode, when it has aired since the finish and recently.
    // Nothing without an air date, nothing in the future and nothing old.
    static func target(_ frontier: Record, seasons: [Season], library: LibraryData, now: Double) -> Selection? {
        guard let season = frontier.season, let episode = frontier.episode,
              let spot = next(seasons, season: season, episode: episode),
              let entry = seasons.first(where: { $0.n == spot.season })?.episodes?.first(where: { $0.n == spot.episode }),
              let aired = aired(entry.released) else { return nil }
        guard aired <= now, now - aired <= airWindow, aired + day > (frontier.ts ?? 0) else { return nil }
        let item = Selection(frontier.film, season: spot.season, episode: spot.episode)
        guard item.valid, !library.history.contains(where: { $0.id == item.id }),
              !library.continueWatching.contains(where: { $0.id == item.id }) else { return nil }
        return item
    }

    // The card and the alert that go with it, as one change.
    static func raise(_ item: Selection, poster: String?, now: Double) -> [LibraryChange] {
        var entry = Record(item)
        if entry.poster == nil { entry.poster = poster }
        entry.ts = floor(now)
        entry.progress = 0
        entry.elapsedSec = 0
        entry.durationSec = 0
        entry.posAt = 0
        let moment = Int(now)
        return [
            LibraryChange(collection: .continueWatching, key: entry.id, entry: entry),
            LibraryChange(preference: Preference(ts: moment, alert: mark(item.season, item.episode), alertAt: moment),
                          key: item.film.id)
        ]
    }
}

extension Library {
    // A Continue Watching card for an alerted episode that has not been started.
    func fresh(_ record: Record) -> Bool {
        guard record.film.isSeries, (record.elapsedSec ?? 0) < 1, let season = record.season, let episode = record.episode,
              season > 0, episode > 0 else { return false }
        return data.preferences[record.imdb]?.alert == NewEpisodes.mark(season, episode)
    }
}

extension Deck {
    // Looks for new episodes of shows the library caught up on. Never under
    // the player, and never in a run that may only read.
    func checkEpisodes() async {
        guard destination == nil, inner == nil, !library.api.readOnly else { return }
        await library.checkNewEpisodes { film in (try? await Site.info(film))?.seasons }
    }
}
