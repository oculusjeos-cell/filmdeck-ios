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
    var route: String? {
        guard id.range(of: #"^[a-z0-9][a-z0-9-]{0,63}\z"#, options: .regularExpression) != nil else { return nil }
        return "/live/\(id)?format=json"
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
}

private struct Scores: Decodable {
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
    }
    let games: [Game]
    let stale: Bool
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
                    if category == "all" || category == "sports" { scoreboard }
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
            TextField("Channel or program", text: $search,
                      prompt: Text("Channel or program").foregroundStyle(Palette.mute))
                .font(.deckBody)
                .foregroundStyle(Palette.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .accessibilityIdentifier("live-search")
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.mute)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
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

    private func card(_ game: Scores.Game) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(game.league.uppercased()).foregroundStyle(Palette.mute)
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
        }
        .padding(16)
        .frame(width: 248)
        .background(Palette.panel, in: .rect(cornerRadius: Palette.large))
        .accessibilityElement(children: .combine)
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
    @Environment(\.dismiss) private var dismiss
    let channel: Channel
    @State private var player: AVPlayer?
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
        .onDisappear { player?.pause() }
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
            var started = false
            var waited = 0
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(1))
                if live.status == .failed || live.currentItem?.status == .failed {
                    throw URLError(.cannotDecodeContentData)
                }
                if live.timeControlStatus == .playing {
                    started = true
                } else if !started {
                    waited += 1
                    if waited >= 30 { throw URLError(.timedOut) }
                }
            }
        } catch {
            if !Task.isCancelled {
                failed = true
                player?.pause()
                player = nil
            }
        }
    }
}
