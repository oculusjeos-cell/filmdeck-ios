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

struct LiveView: View {
    @Environment(Deck.self) private var deck
    @State private var guide: Guide?
    @State private var scores: Scores?
    @State private var failed = false
    @State private var scoreError = false
    @State private var category = "sports"
    @State private var search = ""
    @State private var retry = 0

    private var channels: [Channel] {
        guard let guide else { return [] }
        if search.isEmpty { return guide.channels.filter { category == "all" || $0.category == category } }
        return guide.channels.filter {
            $0.name.localizedStandardContains(search) || ($0.now?.title.localizedStandardContains(search) == true)
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if search.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 10) {
                            filter("all", "All")
                            filter("sports", "Sports")
                            ForEach(guide?.categories.filter { $0.id != "sports" } ?? []) { group in
                                filter(group.id, group.label)
                            }
                        }.padding(.horizontal, Palette.gutter)
                    }.scrollIndicators(.hidden)
                    if category == "sports" { scoreboard }
                }
                Text("Channels").font(.title2.bold()).padding(.horizontal, Palette.gutter)
                if failed {
                    RetryNotice(text: "Channel guide unavailable.") { retry += 1 }
                } else if guide == nil {
                    ProgressView().frame(maxWidth: .infinity)
                } else if channels.isEmpty {
                    ContentUnavailableView("No channels found", systemImage: "tv")
                }
                ForEach(channels) { channel in
                    Button { deck.destination = .live(channel) } label: {
                        HStack(spacing: 12) {
                            if let logo = Site.image(channel.logoUrl) {
                                Art(url: logo, mode: .fit).frame(width: 76, height: 50)
                                    .clipShape(.rect(cornerRadius: Palette.corner))
                            } else {
                                Text(String(channel.name.prefix(2)).uppercased()).font(.title3.bold())
                                    .frame(width: 76, height: 50).background(Palette.panel, in: .rect(cornerRadius: Palette.corner))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(channel.name).font(.headline)
                                Text(channel.now?.title ?? [channel.country, channel.quality].compactMap { $0 }
                                    .filter { !$0.isEmpty }.joined(separator: " • "))
                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Image(systemName: "play.circle").font(.title2)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, Palette.gutter)
                }
            }
        }
        .navigationTitle("Live")
        .background(Palette.canvas)
        .searchable(text: $search, prompt: "Channel or program")
        .task(id: retry) {
            await reload()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                await loadScores()
            }
        }
        .refreshable { await reload() }
    }

    private func filter(_ id: String, _ name: String) -> some View {
        Button(name) { category = id }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .foregroundStyle(category == id ? .black : .white)
            .background(category == id ? Color.white : Palette.panel, in: Capsule())
            .accessibilityAddTraits(category == id ? .isSelected : [])
    }

    @ViewBuilder private var scoreboard: some View {
        if scoreError {
            RetryNotice(text: "Scores unavailable.") { retry += 1 }
        }
        if let scores, !scores.games.isEmpty {
            Text(scores.stale ? "Recent Scores" : "Scoreboard").font(.title2.bold()).padding(.horizontal, Palette.gutter)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(scores.games) { game in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(game.league.uppercased())
                                Spacer()
                                if game.state == "pre" {
                                    Text(Date(timeIntervalSince1970: game.start / 1000), format: .dateTime.weekday().hour().minute())
                                } else {
                                    Text(game.detail).foregroundStyle(game.state == "in" ? Palette.accent : Color.secondary)
                                }
                            }.font(.caption.bold())
                            team(game.away)
                            team(game.home)
                        }
                        .padding(16).frame(width: 244)
                        .background(Palette.panel, in: .rect(cornerRadius: 16))
                    }
                }.padding(.horizontal, Palette.gutter)
            }.scrollIndicators(.hidden)
        }
    }

    private func team(_ team: Scores.Team) -> some View {
        HStack {
            if let url = Site.image(team.logo) { Art(url: url, mode: .fit).frame(width: 24, height: 24) }
            Text(team.short).lineLimit(1)
            Spacer()
            Text(team.score ?? "").monospacedDigit().bold()
        }
        .fontWeight(team.winner == true ? .bold : .regular)
    }
    private func reload() async {
        failed = false
        async let scoreboard: Void = loadScores()
        do { guide = try await Site.get("/live-guide") }
        catch { failed = !Task.isCancelled }
        await scoreboard
    }
    private func loadScores() async {
        do { scores = try await Site.get("/sports"); scoreError = false }
        catch { scoreError = !Task.isCancelled }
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
            HStack {
                Text(channel.name).font(.headline)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                }.accessibilityLabel("Done")
            }.padding(.horizontal, 16)
            ZStack {
                if failed {
                    ContentUnavailableView {
                        Label("Channel unavailable", systemImage: "tv.slash")
                    } actions: { Button("Try again") { retry += 1 } }
                } else if let player {
                    VideoPlayer(player: player)
                } else {
                    ProgressView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .foregroundStyle(.white)
        .onDisappear { player?.pause() }
        .task(id: retry) {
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
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    if live.status == .failed || live.currentItem?.status == .failed { throw URLError(.cannotDecodeContentData) }
                }
            } catch {
                if !Task.isCancelled { failed = true; player?.pause() }
            }
        }
    }
}
