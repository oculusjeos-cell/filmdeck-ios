import SwiftUI

// The Loserboard: who has spent the most time playing. Totals and category
// totals are public. Titles and episodes show only for an account that chose
// to share them. Every request here goes without the session, so the list is
// the same for a guest and for an account, and it can never show more to one
// than to the other.
struct BoardUser: Decodable, Identifiable, Equatable {
    let username: String
    let totalMs: Int
    var id: String { username.lowercased() }
}

struct BoardPage: Decodable, Equatable {
    let users: [BoardUser]
    var nextCursor: String?
}

struct BoardShare: Decodable, Identifiable, Equatable {
    let id: String
    let label: String
    let totalMs: Int
    var group: String?
}

// One title or episode in a shared history, with where its owner stopped.
struct BoardRecord: Decodable, Identifiable, Equatable {
    enum Status: String { case inProgress = "in_progress", finished, watched }

    let mediaKey: String
    let imdb: String
    let kind: String?
    let title: String
    var year: String?
    var season: Int?
    var episode: Int?
    var ts: Double?
    var status = Status.watched
    var elapsedSec: Double?
    var durationSec: Double?
    var progress: Double?

    var id: String { mediaKey }

    private enum CodingKeys: String, CodingKey {
        case mediaKey, imdb, kind, title, year, season, episode, ts, status, elapsedSec, durationSec, progress
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        imdb = try box.decode(String.self, forKey: .imdb)
        title = try box.decode(String.self, forKey: .title)
        kind = try box.decodeIfPresent(String.self, forKey: .kind)
        if let number = try? box.decode(Int.self, forKey: .year) {
            year = String(number)
        } else {
            year = try? box.decodeIfPresent(String.self, forKey: .year)
        }
        season = try? box.decodeIfPresent(Int.self, forKey: .season)
        episode = try? box.decodeIfPresent(Int.self, forKey: .episode)
        ts = try? box.decodeIfPresent(Double.self, forKey: .ts)
        elapsedSec = Self.measure(try? box.decodeIfPresent(Double.self, forKey: .elapsedSec))
        durationSec = Self.measure(try? box.decodeIfPresent(Double.self, forKey: .durationSec))
        if let share = Self.measure(try? box.decodeIfPresent(Double.self, forKey: .progress)) {
            progress = min(share, 1)
        }
        // A record with no state says only that the title was watched.
        let state = try? box.decodeIfPresent(String.self, forKey: .status)
        status = state.flatMap { Status(rawValue: $0) } ?? .watched
        let given = try box.decodeIfPresent(String.self, forKey: .mediaKey)
        let series = kind == "tv"
        mediaKey = given ?? (series ? "\(imdb)|tv|S\(season ?? 0)E\(episode ?? 0)" : "\(imdb)|movie")
    }

    // A position or a length in seconds. Nothing runs longer than a day.
    private static func measure(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0, value <= 86_400 else { return nil }
        return value
    }

    // "2010 · Film", or the season and episode of a show.
    var facts: String {
        let identity = kind == "tv" ? "Season \(season ?? 0), episode \(episode ?? 0)" : "Film"
        return [year, identity].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }

    // The share of the title that was played, when it is known.
    var share: Double? {
        if let progress { return progress }
        if let elapsedSec, let durationSec, durationSec > 0 { return min(elapsedSec / durationSec, 1) }
        return nil
    }

    // Where its owner stopped. Only a finished title says so: a title that is
    // merely marked watched has no position, and none is made up for it.
    var position: String {
        switch status {
        case .finished:
            return "Finished"
        case .watched:
            return "Watched"
        case .inProgress:
            if let elapsedSec {
                var words = "Stopped at " + BoardWords.stamp(elapsedSec)
                if let durationSec, durationSec > 0 { words += " of " + BoardWords.stamp(durationSec) }
                if let share { words += " \u{00B7} \(Int((share * 100).rounded(.down)))%" }
                return words
            }
            if let share { return "\(Int((share * 100).rounded(.down)))% watched" }
            return "In progress"
        }
    }
}

struct BoardProfile: Decodable, Equatable {
    let username: String
    let totalMs: Int
    let groups: [BoardShare]
    let categories: [BoardShare]
    let historyShared: Bool
    var history: [BoardRecord]?
    var nextHistoryCursor: String?
}

enum BoardWords {
    static let intro = "Only time spent playing counts. Rewatches count too."
    static let empty = "No watch time yet."
    static let listFailed = "Could not load watch time."
    static let profileFailed = "Could not load this profile."
    static let changed = "History changed. Open it again to see the current list."
    static let signedIn = "Imported history adds no minutes."
    static let guest = "Sign in to track watch time. Watching as a guest still works."

    // 42s, 17m 42s, 3h 5m 42s: down to the second, in the words the site uses.
    static func time(_ milliseconds: Int) -> String {
        let seconds = max(milliseconds, 0) / 1000
        let minutes = seconds / 60
        var words = ""
        if minutes >= 60 { words += "\(minutes / 60)h " }
        if minutes > 0 { words += "\(minutes % 60)m " }
        return words + "\(seconds % 60)s"
    }

    // 51:48, or 2:28:00 past an hour.
    static func stamp(_ seconds: Double) -> String {
        let whole = seconds.isFinite ? Int(min(max(seconds, 0), 359_999)) : 0
        let minutes = whole / 60
        let tail = String(format: "%02d", whole % 60)
        if minutes >= 60 { return "\(minutes / 60):" + String(format: "%02d", minutes % 60) + ":" + tail }
        return "\(minutes):" + tail
    }
}

enum Board {
    static let pageSize = 25
    // How often a page that is showing looks again, and how soon after this
    // iPhone's own watch time has been acknowledged.
    static let every = Duration.seconds(12)
    static let soon = Duration.milliseconds(300)
    // The most pages one look reads again.
    static let most = 8

    // What a profile page shows of a shared history: the rows, where more of
    // them starts, and the first page as the service last gave it.
    struct Shown: Equatable {
        var history: [BoardRecord] = []
        var cursor: String?
        var head: [BoardRecord] = []
        var first: String?
    }

    // What a later look leaves showing. Rows read further down stay only
    // while the first page is exactly what it was and ends where it did.
    // Anything else shows the new first page alone, so a title that was
    // removed or moved on is never kept beside the newer list, and a history
    // made private shows nothing.
    static func shown(after answer: BoardProfile, was: Shown) -> Shown {
        guard answer.historyShared else { return Shown() }
        let fresh = answer.history ?? []
        if let mark = answer.nextHistoryCursor, mark == was.first, fresh == was.head { return was }
        return Shown(history: fresh, cursor: answer.nextHistoryCursor, head: fresh, first: answer.nextHistoryCursor)
    }

    static func validName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9_.-]{1,32}\z"#, options: .regularExpression) != nil
    }

    // A public request. It never carries the session or an account.
    @MainActor static func request(_ path: String) throws -> URLRequest {
        guard let url = URL(string: Site.base + "/api/v1/" + path), Site.firstParty(url) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("web-v1", forHTTPHeaderField: "X-FilmDeck-Client")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    @MainActor private static func encoded(_ text: String) throws -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let out = text.addingPercentEncoding(withAllowedCharacters: allowed) else { throw URLError(.badURL) }
        return out
    }

    // One page of the list. A page that is not what the service promises is
    // refused whole, never shown in part.
    @MainActor static func page(_ api: API, after cursor: String?) async throws -> BoardPage {
        var path = "loserboard?limit=\(pageSize)"
        if let cursor { path += "&cursor=" + (try encoded(cursor)) }
        let page: BoardPage = try await api.json(try request(path))
        guard page.users.count <= 50, page.users.allSatisfy({ validName($0.username) && $0.totalMs >= 0 }) else {
            throw URLError(.cannotParseResponse)
        }
        return page
    }

    // The list as the service has it now, as far down as was showing. Every
    // row is the service's own: a total is never carried over from the last
    // look, and an account the service no longer lists is not kept.
    @MainActor static func standings(_ api: API, showing count: Int) async throws -> BoardPage {
        var users: [BoardUser] = []
        var cursor: String?
        var pages = 0
        repeat {
            let next = try await Self.page(api, after: cursor)
            try Task.checkCancellation()
            for user in next.users {
                if let index = users.firstIndex(where: { $0.id == user.id }) {
                    users[index] = user
                } else {
                    users.append(user)
                }
            }
            cursor = next.nextCursor
            pages += 1
        } while cursor != nil && users.count < count && pages < most
        return BoardPage(users: users, nextCursor: cursor)
    }

    @MainActor static func profile(_ api: API, name: String, after cursor: String?) async throws -> BoardProfile {
        guard validName(name) else { throw URLError(.badURL) }
        var path = "loserboard/users/" + (try encoded(name))
        if let cursor { path += "?historyCursor=" + (try encoded(cursor)) }
        var profile: BoardProfile = try await api.json(try request(path))
        let shares = profile.groups + profile.categories
        guard validName(profile.username), profile.username.lowercased() == name.lowercased(), profile.totalMs >= 0,
              profile.groups.count <= 8, profile.categories.count <= 64,
              shares.allSatisfy({ $0.label.count <= 120 && $0.totalMs >= 0 }) else {
            throw URLError(.cannotParseResponse)
        }
        if profile.historyShared {
            guard let history = profile.history, history.count <= 50,
                  history.allSatisfy({ $0.title.count <= 240 }) else { throw URLError(.cannotParseResponse) }
        } else {
            // A private history is never kept, whatever came with the answer.
            profile.history = nil
            profile.nextHistoryCursor = nil
        }
        return profile
    }
}

// Keeps a Loserboard page current while it is showing: soon after this
// iPhone's own watch time has been acknowledged, every few seconds, and on
// coming back to the app.
private struct BoardPulse: ViewModifier {
    @Environment(Deck.self) private var deck
    @Environment(\.scenePhase) private var scene
    @State private var due = 0
    let again: @MainActor () async -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: deck.watchTime.acknowledged) { due += 1 }
            .task(id: due) {
                guard due > 0 else { return }
                try? await Task.sleep(for: Board.soon)
                if Task.isCancelled { return }
                await again()
            }
            .task(id: scene) {
                guard scene == .active else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: Board.every)
                    if Task.isCancelled { return }
                    await again()
                }
            }
    }
}

// MARK: The list

struct LoserboardView: View {
    @Environment(Deck.self) private var deck
    @State private var users: [BoardUser] = []
    @State private var cursor: String?
    @State private var loading = true
    @State private var failed = false
    @State private var turn = 0
    // Moves with every load the viewer asked for, so a quiet look that
    // started before one never lands on top of it.
    @State private var stamp = 0

    var body: some View {
        let me = deck.library.account?.username.lowercased()
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                Text(BoardWords.intro)
                    .font(.deck(15, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("board-intro")
                if !users.isEmpty {
                    header
                    let lead = max(users.first?.totalMs ?? 0, 1)
                    VStack(spacing: 0) {
                        ForEach(Array(users.enumerated()), id: \.element.id) { place, user in
                            NavigationLink { BoardProfileView(name: user.username) } label: {
                                row(user, place: place + 1, lead: lead, mine: user.id == me)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(place + 1). \(user.username)\(user.id == me ? ", You" : ""), "
                                                + BoardWords.time(user.totalMs))
                            .accessibilityIdentifier("board-row-" + user.username)
                            if place < users.count - 1 {
                                Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 58)
                            }
                        }
                    }
                    .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                }
                if loading {
                    ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 64)
                } else if failed {
                    problem(BoardWords.listFailed)
                } else if users.isEmpty {
                    Text(BoardWords.empty)
                        .font(.deck(16, .semibold, relativeTo: .headline))
                        .foregroundStyle(Palette.text)
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .accessibilityIdentifier("board-empty")
                } else if cursor != nil {
                    Button("Load more") { turn += 1 }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityIdentifier("board-more")
                }
                Text(deck.library.account == nil ? BoardWords.guest : BoardWords.signedIn)
                    .font(.deck(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(Palette.mute)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("board-note")
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .refreshable { await load(fresh: true) }
        .navigationTitle("Loserboard")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(DoneButton())
        .task(id: turn) { await load(fresh: turn == 0) }
        .modifier(BoardPulse { await renew() })
    }

    private var header: some View {
        HStack {
            Text("Username")
            Spacer(minLength: 8)
            Text("Watch time")
        }
        .font(.deck(13, .semibold, relativeTo: .footnote))
        .foregroundStyle(Palette.mute)
        .accessibilityHidden(true)
    }

    private func row(_ user: BoardUser, place: Int, lead: Int, mine: Bool) -> some View {
        HStack(spacing: 12) {
            Text("\(place)")
                .font(.deck(15, .bold, relativeTo: .subheadline).monospacedDigit())
                .foregroundStyle(place <= 3 ? Palette.text : Palette.mute)
                .frame(width: 30, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text(user.username)
                        .font(.deck(16, .semibold, relativeTo: .headline))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    if mine {
                        Text("You")
                            .font(.deck(11, .bold, relativeTo: .caption2))
                            .foregroundStyle(Palette.onLamp)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Palette.lamp, in: Capsule())
                    }
                    Spacer(minLength: 8)
                    Text(BoardWords.time(user.totalMs))
                        .font(.deck(16, .bold, relativeTo: .headline).monospacedDigit())
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                // How this account stands against the top of the list.
                DeckProgress(value: Double(user.totalMs) / Double(lead)).clipShape(Capsule())
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.mute)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }

    private func problem(_ words: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.mute).accessibilityHidden(true)
            Text(words)
                .font(.deck(14, relativeTo: .subheadline))
                .foregroundStyle(Palette.dim)
                .accessibilityIdentifier("board-problem")
            Spacer(minLength: 8)
            Button("Try again") { turn += 1 }
                .font(.deck(15, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Palette.text)
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityIdentifier("board-retry")
        }
        .padding(.horizontal, 14)
        .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
    }

    // Looks again with no spinner. What is showing stays when the service
    // cannot be read, and is replaced whole when it can.
    private func renew() async {
        guard !loading else { return }
        let ticket = stamp
        guard let fresh = try? await Board.standings(deck.library.api, showing: users.count) else { return }
        guard ticket == stamp, !loading, !Task.isCancelled else { return }
        if users != fresh.users { users = fresh.users }
        if cursor != fresh.nextCursor { cursor = fresh.nextCursor }
        if failed { failed = false }
    }

    private func load(fresh: Bool) async {
        let next = fresh || users.isEmpty ? nil : cursor
        stamp += 1
        loading = true
        failed = false
        do {
            let page = try await Board.page(deck.library.api, after: next)
            try Task.checkCancellation()
            // An account met again on a later page takes its newer place.
            var merged = next == nil ? [] : users
            for user in page.users {
                if let index = merged.firstIndex(where: { $0.id == user.id }) {
                    merged[index] = user
                } else {
                    merged.append(user)
                }
            }
            users = merged
            cursor = page.nextCursor
        } catch {
            if Task.isCancelled { return }
            failed = true
        }
        loading = false
    }
}

// MARK: One account

struct BoardProfileView: View {
    @Environment(Deck.self) private var deck
    let name: String
    @State private var profile: BoardProfile?
    @State private var history: [BoardRecord] = []
    @State private var cursor: String?
    @State private var loading = true
    @State private var problem: String?
    @State private var more = false
    @State private var open = false
    @State private var turn = 0
    // The first page of the shared history as the service last gave it, and
    // where it ended. A later look is held against both.
    @State private var head: [BoardRecord] = []
    @State private var first: String?
    // A look failed, so no title is showing until one works again.
    @State private var lost = false
    @State private var stamp = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if let profile {
                    summary(profile)
                    categories(profile)
                    shared(profile)
                }
                if loading && profile == nil {
                    ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 120)
                }
                if let problem {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.mute).accessibilityHidden(true)
                        Text(problem)
                            .font(.deck(14, relativeTo: .subheadline))
                            .foregroundStyle(Palette.dim)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("board-problem")
                        Spacer(minLength: 8)
                        Button("Try again") { turn += 1 }
                            .font(.deck(15, .semibold, relativeTo: .subheadline))
                            .foregroundStyle(Palette.text)
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("board-retry")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                }
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .refreshable { await load(more: false) }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(DoneButton())
        .task(id: turn) { await load(more: false) }
        .modifier(BoardPulse { await renew() })
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.deck(13, .semibold, relativeTo: .footnote))
            .foregroundStyle(Palette.mute)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String, id: String) -> some View {
        Text(text)
            .font(.deck(14, relativeTo: .subheadline))
            .foregroundStyle(Palette.dim)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(id)
    }

    private func summary(_ profile: BoardProfile) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(BoardWords.time(profile.totalMs))
                .font(.deck(44, .heavy, relativeTo: .largeTitle).monospacedDigit())
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityIdentifier("board-total")
            Text("Measured watch time")
                .font(.deck(14, .medium, relativeTo: .subheadline))
                .foregroundStyle(Palette.mute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("board-summary")
    }

    @ViewBuilder private func categories(_ profile: BoardProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Categories")
            let most = max(profile.groups.map(\.totalMs).max() ?? 0, 1)
            VStack(spacing: 0) {
                ForEach(Array(profile.groups.enumerated()), id: \.element.id) { place, group in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(group.label).font(.deckBody).foregroundStyle(Palette.text).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(BoardWords.time(group.totalMs))
                                .font(.deck(15, .semibold, relativeTo: .subheadline).monospacedDigit())
                                .foregroundStyle(group.totalMs > 0 ? Palette.text : Palette.mute)
                        }
                        DeckProgress(value: Double(group.totalMs) / Double(most)).clipShape(Capsule())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("board-group-" + group.id)
                    if place < profile.groups.count - 1 {
                        Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 14)
                    }
                }
            }
            .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
            VStack(spacing: 0) {
                Button { withAnimation(.easeOut(duration: 0.2)) { open.toggle() } } label: {
                    HStack {
                        Text("Every category").font(.deckBody).foregroundStyle(Palette.text)
                        Spacer(minLength: 8)
                        Text("\(profile.categories.count)")
                            .font(.deck(15, relativeTo: .subheadline))
                            .foregroundStyle(Palette.mute)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.mute)
                            .rotationEffect(.degrees(open ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Every category")
                .accessibilityValue(open ? "Open" : "Closed")
                .accessibilityIdentifier("board-every")
                if open {
                    ForEach(profile.categories) { category in
                        Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 14)
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.label)
                                    .font(.deck(15, relativeTo: .subheadline))
                                    .foregroundStyle(Palette.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                if let group = category.group, !group.isEmpty {
                                    Text(Self.groupName(group, in: profile))
                                        .font(.deck(12, .medium, relativeTo: .caption))
                                        .foregroundStyle(Palette.mute)
                                }
                            }
                            Spacer(minLength: 8)
                            Text(BoardWords.time(category.totalMs))
                                .font(.deck(15, .semibold, relativeTo: .subheadline).monospacedDigit())
                                .foregroundStyle(category.totalMs > 0 ? Palette.text : Palette.mute)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("board-category-" + category.id)
                    }
                }
            }
            .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
            Text("Titles can appear in more than one category.")
                .font(.deck(13, .medium, relativeTo: .footnote))
                .foregroundStyle(Palette.mute)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func groupName(_ id: String, in profile: BoardProfile) -> String {
        profile.groups.first { $0.id == id }?.label ?? id.capitalized
    }

    @ViewBuilder private func shared(_ profile: BoardProfile) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            heading("Watch history")
            if !profile.historyShared {
                HStack(spacing: 10) {
                    Image(systemName: "lock.fill").foregroundStyle(Palette.mute).accessibilityHidden(true)
                    note("This watch history is private.", id: "board-private")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 52)
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
            } else if lost {
                note("Watch history is not showing right now.", id: "board-history-held")
            } else if history.isEmpty {
                note("No watch history yet.", id: "board-history-empty")
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(history.enumerated()), id: \.element.id) { place, record in
                        recordRow(record)
                        if place < history.count - 1 {
                            Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 14)
                        }
                    }
                }
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                if cursor != nil {
                    Button {
                        Task { await load(more: true) }
                    } label: {
                        if more { ProgressView().tint(Palette.text) } else { Text("More history") }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(more)
                    .accessibilityLabel("More history")
                    .accessibilityIdentifier("board-history-more")
                }
            }
        }
    }

    private func recordRow(_ record: BoardRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.title.isEmpty ? record.imdb : record.title)
                .font(.deck(16, .semibold, relativeTo: .headline))
                .foregroundStyle(Palette.text)
                .lineLimit(2)
            Text(record.facts)
                .font(.deck(13, .medium, relativeTo: .footnote))
                .foregroundStyle(Palette.mute)
                .lineLimit(1)
            HStack(spacing: 6) {
                if record.status == .finished {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .accessibilityHidden(true)
                }
                Text(record.position)
                    .font(.deck(13, .semibold, relativeTo: .footnote).monospacedDigit())
                    .foregroundStyle(record.status == .watched ? Palette.mute : Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            if record.status == .inProgress, let share = record.share, share > 0, share < 1 {
                DeckProgress(value: share).clipShape(Capsule()).padding(.top, 3)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([record.title, record.facts, record.position].joined(separator: ", "))
        .accessibilityIdentifier("board-history-" + record.mediaKey)
    }

    // A look that failed says nothing about what is still shared, so no
    // title stays up after one.
    private func withhold() {
        history = []
        cursor = nil
        head = []
        first = nil
        lost = true
    }

    // Looks again with no spinner. The totals are the service's newest, a
    // history made private is gone at once, and a look that fails takes the
    // titles down. The next look that works puts the current list back by
    // itself, whatever went wrong before it.
    private func renew() async {
        guard !loading, !more else { return }
        let ticket = stamp
        do {
            let answer = try await Board.profile(deck.library.api, name: name, after: nil)
            guard ticket == stamp, !loading, !more, !Task.isCancelled else { return }
            let was = Board.Shown(history: history, cursor: cursor, head: head, first: first)
            let next = Board.shown(after: answer, was: was)
            if next != was {
                history = next.history
                cursor = next.cursor
                head = next.head
                first = next.first
            }
            if profile != answer { profile = answer }
            if lost { lost = false }
            if problem != nil { problem = nil }
        } catch {
            guard ticket == stamp, !loading, !more, !Task.isCancelled else { return }
            withhold()
            problem = BoardWords.profileFailed
        }
    }

    // The first page replaces what is showing. A later page adds to the
    // history, and if the list changed, was made private or could not be
    // read meanwhile, what was showing is thrown away, never kept beside the
    // new answer.
    private func load(more wanted: Bool) async {
        let next = wanted ? cursor : nil
        if wanted {
            guard next != nil, !more else { return }
            more = true
        } else {
            loading = true
        }
        stamp += 1
        problem = nil
        defer {
            loading = false
            more = false
        }
        do {
            let answer = try await Board.profile(deck.library.api, name: name, after: next)
            try Task.checkCancellation()
            let fresh = answer.history ?? []
            if !answer.historyShared {
                history = []
            } else if wanted {
                let seen = Set(history.map(\.id))
                history += fresh.filter { !seen.contains($0.id) }
            } else {
                history = fresh
            }
            cursor = answer.historyShared ? answer.nextHistoryCursor : nil
            if !wanted {
                head = history
                first = cursor
            }
            lost = false
            profile = answer
        } catch let error as APIError where error.status == 409 {
            // The history changed under the page being read.
            withhold()
            problem = BoardWords.changed
        } catch {
            if Task.isCancelled { return }
            if !wanted { profile = nil }
            withhold()
            problem = BoardWords.profileFailed
        }
    }
}

// MARK: Sharing

// Whether this account's watch history shows on its Loserboard page. The
// setting is read from the service, changed only by the switch, and a change
// that lost to another device is never sent again by itself: the current
// setting is shown and the choice is the viewer's to make again.
@MainActor @Observable
final class Sharing {
    private struct Answer: Decodable {
        let historyPublic: Bool
        let revision: Int
    }

    private(set) var shared: Bool?
    private(set) var busy = false
    // What the switch was just set to, shown while it is being saved.
    private(set) var wanted: Bool?
    private(set) var words = ""
    @ObservationIgnored private var revision: Int?
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private var serial = 0

    func load(_ api: API, account: Account) async {
        if owner != account.id {
            owner = account.id
            shared = nil
            revision = nil
            words = ""
            busy = false
        }
        guard !busy else { return }
        serial += 1
        let ticket = serial
        do {
            let answer: Answer = try await api.json(api.request("me/watch-privacy", account: account.id))
            guard ticket == serial, owner == account.id else { return }
            shared = answer.historyPublic
            revision = answer.revision
        } catch {
            guard ticket == serial, owner == account.id else { return }
            shared = nil
            revision = nil
            words = "Could not check sharing. Reopen Account to retry."
        }
    }

    func set(_ wanted: Bool, _ api: API, account: Account) async {
        guard !busy, owner == account.id, let revision, shared != nil, shared != wanted else { return }
        serial += 1
        let ticket = serial
        busy = true
        self.wanted = wanted
        words = "Saving..."
        defer { self.wanted = nil }
        do {
            let body = try JSONEncoder().encode(["historyPublic": wanted])
            let request = try await api.request("me/watch-privacy", method: "PATCH", body: body, account: account.id,
                                                extra: ["If-Match": "\"\(revision)\""])
            let answer: Answer = try await api.json(request)
            guard ticket == serial, owner == account.id else { return }
            busy = false
            shared = answer.historyPublic
            self.revision = answer.revision
            words = answer.historyPublic ? "Watch history shared." : "Watch history is private."
        } catch {
            guard ticket == serial, owner == account.id else { return }
            // A stale device must never publish again after a newer choice.
            // The current setting is read and shown, and nothing is sent.
            let stale = (error as? APIError)?.status == 412
            busy = false
            shared = nil
            self.revision = nil
            await load(api, account: account)
            guard owner == account.id else { return }
            if shared != nil {
                words = stale ? "Sharing changed on another device. Review the current setting."
                              : "Could not save sharing. Review the current setting."
            }
        }
    }
}

// The switch on the account page, with what it does and does not show.
struct SharingCard: View {
    @Environment(Deck.self) private var deck
    let account: Account
    @State private var model = Sharing()

    var body: some View {
        let api = deck.library.api
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Palette.dim)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text("Share my watch history")
                    .font(.deckBody)
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if model.shared == nil && model.words.isEmpty {
                    ProgressView().tint(Palette.dim)
                }
                Toggle("Share my watch history", isOn: Binding(
                    get: { model.wanted ?? (model.shared == true) },
                    set: { wanted in Task { await model.set(wanted, api, account: account) } }
                ))
                .labelsHidden()
                .tint(Palette.lamp.opacity(0.55))
                .disabled(model.shared == nil || model.busy)
                .accessibilityIdentifier("watch-share")
            }
            .frame(minHeight: 44)
            if !model.words.isEmpty {
                Text(model.words)
                    .font(.deck(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch-share-status")
            }
            Text("Your category totals are public. Titles and episodes stay private until you share them.")
                .font(.deck(13, relativeTo: .footnote))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
            Text("Watch time starts while signed in. Imported history adds no minutes.")
                .font(.deck(13, relativeTo: .footnote))
                .foregroundStyle(Palette.mute)
                .fixedSize(horizontal: false, vertical: true)
            if let trouble = deck.watchTime.trouble {
                Text(trouble)
                    .font(.deck(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("watch-trouble")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
        .task(id: account.id) { await model.load(api, account: account) }
    }
}
