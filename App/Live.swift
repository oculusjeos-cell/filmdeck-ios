import SwiftUI
import AVKit

struct Channel: Decodable, Identifiable {
    struct Program: Decodable { let title: String }
    let id: String
    let name: String
    let category: String
    let country: String?
    let quality: String?
    let logoUrl: String?
    let now: Program?
    // The guide's two lean fields for a news channel: a rating, or why there
    // is none. One that is not whole is not shown.
    var bias: Lean? = nil
    var biasNote: LeanNote? = nil
    var lean: Lean? { bias?.usable == true ? bias : nil }
    var leanNote: LeanNote? { lean == nil && biasNote?.usable == true ? biasNote : nil }
    var leanLine: String? { lean?.line ?? leanNote?.title }
    var route: String? {
        guard id.range(of: #"^[a-z0-9][a-z0-9-]{0,63}\z"#, options: .regularExpression) != nil else { return nil }
        return "/live/\(id)?format=json"
    }
}

extension Channel {
    private enum CodingKeys: String, CodingKey {
        case id, name, category, country, quality, logoUrl, now, bias, biasNote
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try box.decode(String.self, forKey: .id),
                  name: try box.decode(String.self, forKey: .name),
                  category: try box.decode(String.self, forKey: .category),
                  country: try box.decodeIfPresent(String.self, forKey: .country),
                  quality: try box.decodeIfPresent(String.self, forKey: .quality),
                  logoUrl: try box.decodeIfPresent(String.self, forKey: .logoUrl),
                  now: try box.decodeIfPresent(Program.self, forKey: .now))
        // A rating that cannot be read leaves the channel playable, unrated.
        bias = (try? box.decodeIfPresent(Lean.self, forKey: .bias)) ?? nil
        biasNote = (try? box.decodeIfPresent(LeanNote.self, forKey: .biasNote)) ?? nil
    }
}

struct LiveStream: Decodable {
    let id: String
    let url: URL
    let live: Bool
    let streamFormat: String
    func verified(for channel: Channel) -> URL? {
        guard id == channel.id, live, streamFormat == "hls", Site.firstParty(url),
              url.path.hasPrefix("/hls/"), URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.contains(where: { $0.name == "src" && $0.value == "live" }) == true else { return nil }
        return url
    }
}

private struct Guide: Decodable {
    struct Category: Decodable, Identifiable { let id: String; let label: String }
    let categories: [Category]
    let channels: [Channel]
    var biasExplainPath: String?
}

struct Scores: Decodable {
    struct Team: Decodable {
        let short: String
        let score: String?
        let logo: String?
        let winner: Bool?
    }
    struct Game: Decodable, Identifiable {
        let id: String
        let league: String
        let detail: String
        let state: String
        let home: Team
        let away: Team
        let start: Double
        var broadcasts: [String]?

        // Where the game is shown, when the schedule says.
        var channel: String? {
            guard let name = broadcasts?.first?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
            return String(name.prefix(24))
        }
    }
    struct League: Decodable {
        let id: String
        var name: String?
        var available: Bool?
    }
    // One part of the schedule: what is on, what is next, what is over.
    struct Bucket: Identifiable {
        let id: String
        let title: String
        let games: [Game]
        var heading: String { games.isEmpty ? title : "\(title) \u{00B7} \(games.count)" }
    }
    let games: [Game]
    let stale: Bool
    var leagues: [League]?
    var generatedAt: Double?

    static let names = ["nfl": "NFL", "mlb": "MLB", "nba": "NBA", "nhl": "NHL"]

    static func name(_ league: String) -> String { names[league.lowercased()] ?? league.uppercased() }

    // The leagues to choose from: the ones the schedule lists, then any a game names.
    var choices: [String] {
        var order: [String] = []
        for id in (leagues ?? []).map(\.id) + games.map(\.league) where !id.isEmpty && !order.contains(id) {
            order.append(id)
        }
        return order
    }

    func games(in league: String) -> [Game] {
        league == "all" ? games : games.filter { $0.league == league }
    }

    // The order FilmDeck's page uses: live, then the soonest, then the latest finals.
    func buckets(_ league: String) -> [Bucket] {
        let mine = games(in: league)
        return [
            Bucket(id: "live", title: "Live now", games: mine.filter { $0.state == "in" }),
            Bucket(id: "upcoming", title: "Up next",
                   games: mine.filter { $0.state != "in" && $0.state != "post" }.sorted { $0.start < $1.start }),
            Bucket(id: "final", title: "Finals", games: mine.filter { $0.state == "post" }.sorted { $0.start > $1.start })
        ]
    }

    func status(_ league: String, stamp: String?) -> String {
        let count = games(in: league).count
        var words = "\(count) game" + (count == 1 ? "" : "s")
        if stale {
            words += " \u{00B7} scores may be delayed"
        } else if let stamp, !stamp.isEmpty {
            words += " \u{00B7} updated \(stamp)"
        }
        return words
    }

    // Why a league shows nothing.
    func empty(_ league: String) -> (title: String, detail: String) {
        let name = league == "all" ? "these leagues" : Self.name(league)
        let down = leagues?.first { $0.id == league }?.available == false
        return ("Nothing scheduled for \(name) right now",
                down ? "The schedule for this league did not answer." : "Games appear here a few days ahead.")
    }
}

// Live channels and scores. Shown inside Home under the Live category.
struct LiveView: View {
    @Environment(Deck.self) private var deck
    @Namespace private var space
    @State private var guide: Guide?
    @State private var scores: Scores?
    @State private var failed = false
    @State private var scoreError = false
    @State private var category = "all"
    @State private var league = "all"
    @State private var search = ""
    @State private var retry = 0
    @FocusState private var focused: Bool

    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var channels: [Channel] {
        guard let guide else { return [] }
        if term.isEmpty { return guide.channels.filter { category == "all" || $0.category == category } }
        return guide.channels.filter {
            $0.name.localizedStandardContains(term) || ($0.now?.title.localizedStandardContains(term) == true)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                field
                if term.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            filter("all", "All")
                            filter("sports", "Sports")
                            ForEach(guide?.categories.filter { $0.id != "sports" } ?? []) { group in
                                filter(group.id, group.label)
                            }
                        }
                        .padding(.horizontal, Palette.gutter)
                    }
                    .scrollIndicators(.hidden)
                    if category == "sports" { sports } else if category == "all" { scoreboard }
                    if category == "news", let guide, guide.channels.contains(where: { $0.leanLine != nil }) {
                        NavigationLink {
                            LeanPage(channels: guide.channels.filter { $0.leanLine != nil },
                                     explained: Lean.explained(guide.biasExplainPath))
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("News lean")
                                        .font(.deck(16, .semibold, relativeTo: .headline))
                                        .foregroundStyle(Palette.text)
                                    Text("Who rated each channel's brand, what it covers and the sources.")
                                        .font(.deck(13, .medium, relativeTo: .footnote))
                                        .foregroundStyle(Palette.mute)
                                        .multilineTextAlignment(.leading)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Palette.mute)
                                    .accessibilityHidden(true)
                            }
                            .padding(14)
                            .frame(minHeight: 56)
                            .background(Palette.raised, in: .rect(cornerRadius: Palette.corner))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, Palette.gutter)
                        .accessibilityIdentifier("live-lean")
                    }
                }
                SectionTitle(text: "Channels").padding(.horizontal, Palette.gutter)
                if failed {
                    StateNotice(title: "Channel guide unavailable", detail: "Check your connection and try again.",
                                symbol: "tv.slash", actionTitle: "Try again") { retry += 1 }
                } else if guide == nil {
                    ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 120)
                } else if channels.isEmpty {
                    StateNotice(title: "No channels found", symbol: "tv")
                }
                ForEach(channels) { channel in
                    row(channel)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: retry) {
            await reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                await loadScores()
            }
        }
        .refreshable { await reload() }
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.mute).accessibilityHidden(true)
            OnTop(text: search, prompt: "Channel or program") {
                TextField("Channel or program", text: $search,
                          prompt: Text("Channel or program").foregroundStyle(Palette.mute))
                    .font(.deckBody)
                    .foregroundStyle(Palette.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($focused)
                    .accessibilityIdentifier("live-search")
            }
            if !search.isEmpty {
                let mark = Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Palette.mute)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                // Under a player or a title's sheet the cross is its picture
                // alone, like the field beside it.
                if deck.covered {
                    mark.accessibilityHidden(true)
                } else {
                    Button { search = "" } label: { mark }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, search.isEmpty ? 14 : 2)
        .frame(minHeight: 48)
        .background(Palette.raised, in: .rect(cornerRadius: Palette.corner))
        .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(focused ? Palette.strongLine : Palette.line))
        .padding(.horizontal, Palette.gutter)
    }

    private func filter(_ id: String, _ name: String) -> some View {
        Chip(title: name, selected: category == id) { category = id }
            .accessibilityIdentifier("live-" + id)
    }

    private func row(_ channel: Channel) -> some View {
        let facts = channel.now?.title ?? [channel.country, channel.quality].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        return Button { deck.watch(channel, from: Origin(id: "channel-" + channel.id, space: space)) } label: {
            HStack(spacing: 14) {
                ZStack {
                    Palette.panel
                    if let logo = Site.image(channel.logoUrl) {
                        Art(url: logo, label: channel.name, mode: .fit).padding(6)
                    } else {
                        Text(String(channel.name.prefix(2)).uppercased())
                            .font(.deck(17, .bold, relativeTo: .headline))
                            .foregroundStyle(Palette.dim)
                    }
                }
                .frame(width: 80, height: 52)
                .clipShape(.rect(cornerRadius: Palette.small))
                .matchedTransitionSource(id: "channel-" + channel.id, in: space)
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.name)
                        .font(.deck(16, .semibold, relativeTo: .headline))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    if !facts.isEmpty {
                        Text(facts)
                            .font(.deck(13, .medium, relativeTo: .footnote))
                            .foregroundStyle(Palette.mute)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    // A brand's rating by a named rater, never of this channel.
                    if let lean = channel.leanLine {
                        Text(lean)
                            .font(.deck(12, .medium, relativeTo: .caption))
                            .foregroundStyle(Palette.mute)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "play.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Watch \(channel.name)")
        .accessibilityValue(channel.leanLine ?? "")
        .accessibilityIdentifier("channel-" + channel.id)
        .padding(.leading, Palette.gutter)
        .padding(.trailing, 8)
    }

    @ViewBuilder private var scoreboard: some View {
        if scoreError {
            RetryNotice(text: "Scores are unavailable.") { Task { await loadScores() } }
        }
        if let scores, !scores.games.isEmpty {
            SectionTitle(text: scores.stale ? "Recent Scores" : "Scoreboard").padding(.horizontal, Palette.gutter)
            ScrollView(.horizontal) {
                LazyHStack(spacing: Palette.gap) {
                    ForEach(scores.games) { game in
                        card(game)
                    }
                }
                .padding(.horizontal, Palette.gutter)
            }
            .scrollIndicators(.hidden)
        }
    }

    // The Sports category: every league, split into live, next and finished.
    @ViewBuilder private var sports: some View {
        if scoreError {
            RetryNotice(text: "Scores are unavailable.") { Task { await loadScores() } }
        }
        if let scores {
            let shown = scores.choices.contains(league) ? league : "all"
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    Chip(title: "All leagues", selected: shown == "all") { league = "all" }
                        .accessibilityIdentifier("league-all")
                    ForEach(scores.choices, id: \.self) { id in
                        Chip(title: Scores.name(id), selected: shown == id) { league = id }
                            .accessibilityIdentifier("league-" + id)
                    }
                }
                .padding(.horizontal, Palette.gutter)
            }
            .scrollIndicators(.hidden)
            Text(scores.status(shown, stamp: scores.generatedAt.flatMap { $0 > 0 ? $0 : nil }.map {
                Date(timeIntervalSince1970: $0 / 1000).formatted(date: .omitted, time: .shortened)
            }))
            .font(.deck(13, .medium, relativeTo: .footnote))
            .foregroundStyle(Palette.mute)
            .padding(.horizontal, Palette.gutter)
            .accessibilityIdentifier("sports-status")
            let buckets = scores.buckets(shown).filter { !$0.games.isEmpty }
            ForEach(buckets) { bucket in
                SectionTitle(text: bucket.heading)
                    .padding(.horizontal, Palette.gutter)
                    .accessibilityIdentifier("sports-" + bucket.id)
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Palette.gap) {
                        ForEach(bucket.games) { game in
                            card(game, full: true)
                        }
                    }
                    .padding(.horizontal, Palette.gutter)
                }
                .scrollIndicators(.hidden)
            }
            if buckets.isEmpty {
                let words = scores.empty(shown)
                StateNotice(title: words.title, detail: words.detail, symbol: "sportscourt")
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("sports-empty")
            }
        } else if !scoreError {
            ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    private func card(_ game: Scores.Game, full: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(Scores.name(game.league)).foregroundStyle(Palette.mute)
                Spacer(minLength: 8)
                if game.state == "pre" {
                    Text(Date(timeIntervalSince1970: game.start / 1000), format: .dateTime.weekday().hour().minute())
                        .foregroundStyle(Palette.dim)
                } else {
                    Text(game.detail).foregroundStyle(game.state == "in" ? Palette.live : Palette.dim)
                }
            }
            .font(.deck(12, .bold, relativeTo: .caption))
            .lineLimit(1)
            team(game.away)
            team(game.home)
            if full {
                // The schedule names a broadcaster. FilmDeck does not carry the game itself.
                Text(game.channel.map { (game.state == "post" ? "Aired on " : "On ") + $0 }
                     ?? (game.state == "post" ? "Final" : "No broadcast listed"))
                    .font(.deck(12, .medium, relativeTo: .caption))
                    .foregroundStyle(Palette.mute)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(width: 248)
        .background(Palette.panel, in: .rect(cornerRadius: Palette.large))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("game-" + game.id)
    }

    private func team(_ team: Scores.Team) -> some View {
        HStack(spacing: 10) {
            if let url = Site.image(team.logo) {
                Art(url: url, mode: .fit).frame(width: 24, height: 24)
            } else {
                Circle().fill(Palette.lifted).frame(width: 24, height: 24)
            }
            Text(team.short).lineLimit(1)
            Spacer(minLength: 8)
            Text(team.score ?? "").monospacedDigit()
        }
        .font(.deck(15, team.winner == true ? .bold : .medium, relativeTo: .subheadline))
        .foregroundStyle(Palette.text)
    }

    private func reload() async {
        failed = false
        async let board: Void = loadScores()
        do { guide = try await Site.get("/live-guide") }
        catch { failed = !Task.isCancelled && guide == nil }
        await board
    }

    private func loadScores() async {
        do {
            scores = try await Site.get("/sports")
            scoreError = false
        } catch {
            scoreError = !Task.isCancelled
        }
    }
}

struct LivePlayer: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss
    let channel: Channel
    @State private var player: AVPlayer?
    // Live channels count toward watch time while they are really playing.
    @State private var meter: WatchMeter?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("live-close")
                Text(channel.name)
                    .font(.deck(16, .semibold, relativeTo: .headline))
                    .lineLimit(1)
                    .accessibilityIdentifier("live-title")
                Text("LIVE")
                    .font(.deck(11, .heavy, relativeTo: .caption2))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Palette.live, in: .rect(cornerRadius: 4))
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            ZStack {
                if failed {
                    StateNotice(title: "Channel unavailable", detail: "This channel is not responding right now.",
                                symbol: "tv.slash", actionTitle: "Try again") { retry += 1 }
                } else if let player {
                    VideoPlayer(player: player)
                } else {
                    ProgressView().controlSize(.large).tint(Palette.onArt)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(Palette.onArt)
        .onDisappear {
            player?.pause()
            meter?.finish()
        }
        .task(id: retry) { await run() }
    }

    // Loading always ends: the channel starts in time or says it could not.
    private func run() async {
        player?.pause()
        player = nil
        failed = false
        do {
            guard let route = channel.route else { throw URLError(.badURL) }
            let stream: LiveStream = try await Site.get(route)
            guard let url = stream.verified(for: channel) else { throw URLError(.badServerResponse) }
            try Task.checkCancellation()
            let live = AVPlayer(url: url)
            player = live
            live.play()
            if meter == nil { meter = deck.watchTime.meter(WatchMedia(channel: channel.id)) }
            var started = false
            var waited = 0
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(1))
                if live.status == .failed || live.currentItem?.status == .failed {
                    throw URLError(.cannotDecodeContentData)
                }
                // Asked each time: what this view read when the channel opened would be out of date.
                let front = UIApplication.shared.applicationState == .active
                meter?.sample(playing: live.timeControlStatus == .playing && front,
                              held: started && front && live.timeControlStatus == .paused)
                if live.timeControlStatus == .playing {
                    started = true
                } else if !started {
                    waited += 1
                    if waited >= 30 { throw URLError(.timedOut) }
                }
            }
        } catch {
            meter?.sample(playing: false)
            if !Task.isCancelled {
                failed = true
                player?.pause()
                player = nil
            }
        }
    }
}
