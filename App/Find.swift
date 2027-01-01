import SwiftUI

// An in-depth search: by title, by who is in it or who made it, by genre,
// years, kind and score. Plain title search stays instant and separate. This
// one asks the service's index of released titles, so it is not every film
// ever made, and the page says how many titles it looked through.
struct FindQuery: Hashable {
    var title = ""
    var actor = ""
    var director = ""
    var genre = ""
    // "", "movie" or "tv".
    var kind = ""
    var from = ""
    var to = ""
    // 0 for any score, or the lowest score wanted.
    var rating = 0
    var sort = "relevance"

    static let genres = ["Action", "Adventure", "Animation", "Biography", "Comedy", "Crime", "Documentary", "Drama",
                         "Family", "Fantasy", "History", "Horror", "Music", "Musical", "Mystery", "Romance", "Sci-Fi",
                         "Sport", "Thriller", "War", "Western"]
    static let kinds = [("", "Movies and TV"), ("movie", "Movies"), ("tv", "TV shows")]
    static let ratings = [0, 5, 6, 7, 8, 9]
    static let sorts = [("relevance", "Relevance"), ("rating", "Rating"), ("newest", "Newest"), ("oldest", "Oldest"),
                        ("title", "Title A to Z")]

    // The service counts years in its own clock.
    static var thisYear: Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        return calendar.component(.year, from: Date())
    }

    static func clean(_ text: String) -> String {
        var plain = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !CharacterSet.controlCharacters.contains(scalar) {
            plain.append(scalar)
        }
        return String(String(plain).trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
    }

    private static func year(_ text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespaces)
        guard digits.count == 4, let year = Int(digits), (1900...thisYear).contains(year) else { return nil }
        return year
    }

    // Nothing has been asked for yet.
    var blank: Bool {
        [title, actor, director, genre, kind, from, to].allSatisfy { Self.clean($0).isEmpty } && rating == 0
    }

    // What is wrong with the years, in words.
    var problem: String? {
        let first = from.trimmingCharacters(in: .whitespaces)
        let last = to.trimmingCharacters(in: .whitespaces)
        if (!first.isEmpty && Self.year(first) == nil) || (!last.isEmpty && Self.year(last) == nil) {
            return "Years run from 1900 to \(Self.thisYear)."
        }
        if let a = Self.year(first), let b = Self.year(last), a > b {
            return "From year must be earlier than or equal to To year."
        }
        return nil
    }

    // The request for one page. Only what was filled in is sent.
    func path(page: Int) -> String? {
        guard problem == nil, (1...9999).contains(page) else { return nil }
        var parts: [String] = []
        func add(_ name: String, _ value: String) {
            let text = Self.clean(value)
            guard !text.isEmpty, let safe = text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return }
            parts.append(name + "=" + safe)
        }
        add("q", title)
        add("actor", actor)
        add("director", director)
        if Self.genres.contains(genre) { add("genre", genre) }
        if let year = Self.year(from) { parts.append("from=\(year)") }
        if let year = Self.year(to) { parts.append("to=\(year)") }
        if kind == "movie" || kind == "tv" { parts.append("type=" + kind) }
        if (1...9).contains(rating) { parts.append("minRating=\(rating)") }
        if sort != "relevance", Self.sorts.contains(where: { $0.0 == sort }) { parts.append("sort=" + sort) }
        parts.append("page=\(page)")
        return "/find?" + parts.joined(separator: "&")
    }
}

// One page of an in-depth search, as the service sends it.
struct FindAnswer: Decodable {
    let films: [Film]
    let skipped: Int
    let total: Int
    let indexed: Int
    let page: Int
    let nextPage: Int?
    let partial: Bool

    private enum Keys: String, CodingKey { case ok, items, total, indexed, page, nextPage, partial }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Keys.self)
        guard try box.decode(Bool.self, forKey: .ok) else { throw URLError(.cannotParseResponse) }
        let loose = try box.decode(LooseFilms.self, forKey: .items)
        films = loose.films
        skipped = loose.rejected
        total = try box.decode(Int.self, forKey: .total)
        indexed = try box.decode(Int.self, forKey: .indexed)
        page = try box.decode(Int.self, forKey: .page)
        nextPage = try? box.decodeIfPresent(Int.self, forKey: .nextPage)
        partial = (try? box.decode(Bool.self, forKey: .partial)) ?? false
        guard total >= 0, indexed >= 0, films.count <= 60 else { throw URLError(.cannotParseResponse) }
    }
}

// Holds one search and its pages.
@MainActor @Observable
final class Finder {
    enum Stage: Equatable { case idle, loading, done, failed }

    private(set) var films: [Film] = []
    private(set) var stage = Stage.idle
    private(set) var total = 0
    private(set) var indexed = 0
    private(set) var partial = false
    private(set) var skipped = 0
    private(set) var next: Int?
    private(set) var more = false
    private(set) var picking = false
    @ObservationIgnored private(set) var query: FindQuery?
    @ObservationIgnored private var round = 0

    static let pageSize = 30
    static let intro = "Combine filters to explore indexed releases. Cast and director credits vary by title."
    static let failed = "Advanced search is unavailable. Try again or use regular title search."

    // What the page says under the form.
    var words: String {
        switch stage {
        case .idle: return Self.intro
        case .loading: return "Searching titles and credits..."
        case .failed: return Self.failed
        case .done:
            var text = total == 0
                ? "No matches in \(indexed.formatted()) indexed titles. Try fewer filters or another spelling."
                : "\(total.formatted()) \(total == 1 ? "match" : "matches") in \(indexed.formatted()) indexed titles."
            if partial { text += " Some recent listings are unavailable." }
            if skipped > 0 { text += " Unverified entries were skipped." }
            return text
        }
    }

    func reset() {
        round += 1
        query = nil
        films = []
        stage = .idle
        total = 0
        indexed = 0
        partial = false
        skipped = 0
        next = nil
        more = false
        picking = false
    }

    private func fetch(_ query: FindQuery, _ page: Int) async throws -> FindAnswer {
        guard let path = query.path(page: page) else { throw URLError(.badURL) }
        let answer: FindAnswer = try await Site.get(path)
        guard answer.page == page else { throw URLError(.cannotParseResponse) }
        return answer
    }

    func run(_ wanted: FindQuery) async {
        reset()
        let mine = round
        query = wanted
        stage = .loading
        do {
            let answer = try await fetch(wanted, 1)
            guard mine == round else { return }
            films = answer.films
            total = answer.total
            indexed = answer.indexed
            partial = answer.partial
            skipped = answer.skipped
            next = answer.nextPage
            stage = .done
        } catch {
            guard mine == round else { return }
            stage = .failed
        }
    }

    func loadMore() async {
        guard let query, let page = next, !more, stage == .done else { return }
        let mine = round
        more = true
        defer { if mine == round { more = false } }
        do {
            let answer = try await fetch(query, page)
            guard mine == round else { return }
            let seen = Set(films.map(\.id))
            films += answer.films.filter { !seen.contains($0.id) }
            skipped += answer.skipped
            partial = partial || answer.partial
            next = answer.nextPage
        } catch {
            guard mine == round else { return }
            stage = .failed
        }
    }

    // One title out of everything that matched, not only the page showing.
    func pick() async -> Film? {
        guard let query, stage == .done, !films.isEmpty, !picking else { return nil }
        let index = Int.random(in: 0..<max(total, 1))
        if index < films.count { return films[index] }
        let mine = round
        picking = true
        defer { if mine == round { picking = false } }
        let found = try? await fetch(query, 1 + index / Self.pageSize)
        guard mine == round else { return nil }
        return found?.films.randomElement() ?? films.randomElement()
    }
}

// What a search found: the count, a title picked for you, the titles and the
// way to read on. Used by the search page and by a person's page in a sheet.
struct FindResults: View {
    @Environment(Deck.self) private var deck
    @Environment(\.openTitle) private var openTitle
    @Namespace private var space
    let finder: Finder
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                if finder.stage == .loading { ProgressView().tint(Palette.dim) }
                Text(finder.words)
                    .font(.deck(14, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("find-status")
                Spacer(minLength: 0)
                if finder.stage == .failed {
                    Button("Try again", action: retry)
                        .font(.deck(15, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Palette.text)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("find-retry")
                }
            }
            .padding(.horizontal, Palette.gutter)
            if !finder.films.isEmpty {
                Button {
                    Task { await surprise() }
                } label: {
                    if finder.picking {
                        ProgressView().tint(Palette.text)
                    } else {
                        Label("Surprise me", systemImage: "dice")
                    }
                }
                .buttonStyle(QuietButtonStyle())
                .matchedTransitionSource(id: "surprise", in: space) { source in
                    source.clipShape(RoundedRectangle(cornerRadius: Palette.corner))
                }
                .disabled(finder.picking)
                .padding(.horizontal, Palette.gutter)
                .accessibilityLabel("Surprise me")
                .accessibilityHint("Opens one of these titles at random. Nothing starts playing.")
                .accessibilityIdentifier("find-surprise")
                FilmGrid(films: finder.films)
                if finder.next != nil {
                    Button {
                        Task { await finder.loadMore() }
                    } label: {
                        if finder.more { ProgressView().tint(Palette.text) } else { Text("Show more") }
                    }
                    .buttonStyle(QuietButtonStyle())
                    .disabled(finder.more)
                    .padding(.horizontal, Palette.gutter)
                    .accessibilityLabel("Show more")
                    .accessibilityIdentifier("find-more")
                }
            }
        }
    }

    // Opens the title's page. It never starts the player.
    private func surprise() async {
        guard let film = await finder.pick() else { return }
        let item = deck.library.resume(deck.film(film))
        let origin = Origin(id: "surprise", space: space)
        if let openTitle { openTitle(item, origin) } else { deck.open(item, from: origin) }
    }
}

// The in-depth search page, pushed from Search.
struct FindRoute: Hashable {
    var query = FindQuery()
}

struct FindView: View {
    private enum Field: Hashable { case title, actor, director, from, to }

    @State private var query: FindQuery
    @State private var finder = Finder()
    @State private var problem: String?
    @FocusState private var focus: Field?
    private let start: Bool

    init(route: FindRoute) {
        _query = State(initialValue: route.query)
        start = !route.query.blank
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                form
                FindResults(finder: finder) { submit() }
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Palette.canvas)
        .navigationTitle("Advanced search")
        .navigationBarTitleDisplayMode(.inline)
        .task { if start, finder.stage == .idle { submit() } }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Title", "Any title", text: $query.title, .title, next: .actor, id: "find-title")
            field("Actor", "Denzel Washington", text: $query.actor, .actor, next: .director, id: "find-actor")
                .textContentType(.name)
            field("Director", "Greta Gerwig", text: $query.director, .director, next: nil, id: "find-director")
                .textContentType(.name)
            HStack(spacing: 12) {
                choice("Genre", value: query.genre.isEmpty ? "All genres" : query.genre, id: "find-genre") {
                    Picker("Genre", selection: $query.genre) {
                        Text("All genres").tag("")
                        ForEach(FindQuery.genres, id: \.self) { Text($0).tag($0) }
                    }
                }
                choice("Minimum rating", value: query.rating == 0 ? "Any rating" : "\(query.rating) and up",
                       id: "find-rating") {
                    Picker("Minimum rating", selection: $query.rating) {
                        ForEach(FindQuery.ratings, id: \.self) { score in
                            Text(score == 0 ? "Any rating" : "\(score) and up").tag(score)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                ForEach(FindQuery.kinds, id: \.0) { kind in
                    Chip(title: kind.1, selected: query.kind == kind.0) { query.kind = kind.0 }
                        .accessibilityIdentifier("find-kind-" + (kind.0.isEmpty ? "all" : kind.0))
                }
            }
            HStack(spacing: 12) {
                year("From year", "1900", text: $query.from, .from, id: "find-from")
                year("To year", String(FindQuery.thisYear), text: $query.to, .to, id: "find-to")
            }
            choice("Sort by", value: FindQuery.sorts.first { $0.0 == query.sort }?.1 ?? "Relevance", id: "find-sort") {
                Picker("Sort by", selection: $query.sort) {
                    ForEach(FindQuery.sorts, id: \.0) { Text($0.1).tag($0.0) }
                }
            }
            if let problem {
                Text(problem)
                    .font(.deck(14, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Palette.alert)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("find-problem")
            }
            HStack(spacing: 12) {
                Button("Clear") {
                    query = FindQuery()
                    problem = nil
                    finder.reset()
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("find-clear")
                Button("Find titles") { submit() }
                    .buttonStyle(LampButtonStyle())
                    .accessibilityIdentifier("find-submit")
            }
        }
        .padding(.horizontal, Palette.gutter)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.deck(12, .semibold, relativeTo: .caption))
            .foregroundStyle(Palette.mute)
    }

    private func box<Content: View>(_ lit: Bool, @ViewBuilder content: () -> Content) -> some View {
        content()
            .font(.deckBody)
            .foregroundStyle(Palette.text)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(Palette.raised, in: .rect(cornerRadius: Palette.corner))
            .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(lit ? Palette.strongLine : Palette.line))
    }

    private func field(_ name: String, _ example: String, text: Binding<String>, _ mark: Field, next: Field?,
                       id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            caption(name)
            box(focus == mark) {
                OnTop(text: text.wrappedValue, prompt: example) {
                    TextField(name, text: text, prompt: Text(example).foregroundStyle(Palette.mute))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .submitLabel(next == nil ? .search : .next)
                        .focused($focus, equals: mark)
                        .onSubmit { if let next { focus = next } else { submit() } }
                        .accessibilityIdentifier(id)
                }
            }
        }
    }

    private func year(_ name: String, _ example: String, text: Binding<String>, _ mark: Field, id: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            caption(name)
            box(focus == mark) {
                OnTop(text: text.wrappedValue, prompt: example) {
                    TextField(name, text: text, prompt: Text(example).foregroundStyle(Palette.mute))
                        .keyboardType(.numberPad)
                        .focused($focus, equals: mark)
                        .onChange(of: text.wrappedValue) { _, new in
                            let digits = String(new.filter(\.isNumber).prefix(4))
                            if digits != new { text.wrappedValue = digits }
                        }
                        .accessibilityIdentifier(id)
                }
            }
        }
    }

    private func choice<Options: View>(_ name: String, value: String, id: String,
                                       @ViewBuilder options: () -> Options) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            caption(name)
            Menu {
                options()
            } label: {
                box(false) {
                    HStack(spacing: 8) {
                        Text(value).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Palette.mute)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityLabel(name)
            .accessibilityValue(value)
            .accessibilityIdentifier(id)
        }
    }

    private func submit() {
        focus = nil
        problem = query.problem ?? (query.blank ? "Fill in at least one filter." : nil)
        guard problem == nil else {
            finder.reset()
            return
        }
        let wanted = query
        Task { await finder.run(wanted) }
    }
}

// Everything the index lists for one person, opened from a title's credits.
struct PersonRoute: Hashable {
    enum Role: String { case actor, director }
    let name: String
    let role: Role

    var query: FindQuery {
        var query = FindQuery()
        if role == .actor { query.actor = name } else { query.director = name }
        query.sort = "rating"
        return query
    }
}

struct PersonPage: View {
    let route: PersonRoute
    @State private var finder = Finder()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.name)
                        .font(.deck(28, .bold, relativeTo: .title))
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("person-name")
                    Text(route.role == .actor ? "Titles with this actor" : "Titles by this director")
                        .font(.deck(14, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Palette.mute)
                }
                .padding(.horizontal, Palette.gutter)
                FindResults(finder: finder) { load() }
            }
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .background(Palette.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(SheetClose())
        .task { if finder.stage == .idle { load() } }
    }

    private func load() {
        let wanted = route.query
        Task { await finder.run(wanted) }
    }
}
