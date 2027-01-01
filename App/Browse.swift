import SwiftUI

enum HomeSection: String, CaseIterable, Identifiable {
    case movies, documentaries, tv, anime, live
    var id: String { rawValue }
    var label: String {
        switch self {
        case .movies: return "Movies"
        case .documentaries: return "Docs"
        case .tv: return "Shows"
        case .anime: return "Anime"
        case .live: return "Live"
        }
    }
    var kind: SectionKind? { SectionKind(rawValue: rawValue) }
}

struct HomeView: View {
    @Environment(Deck.self) private var deck
    @Environment(\.scenePhase) private var phase
    @State private var section = HomeSection.movies

    var body: some View {
        VStack(spacing: 0) {
            DeckHeader()
            CategoryBar(section: $section)
            if let kind = section.kind {
                shelves(kind)
            } else {
                LiveView()
            }
        }
        .background(Palette.canvas)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: section) { await keepCurrent() }
        .task(id: Taste.signature(deck.library.data)) {
            await deck.learnTastes()
            await deck.checkEpisodes()
        }
        .onChange(of: phase) { _, new in
            // Back in the app: anything older than a minute is asked for again.
            if new == .active, deck.destination == nil, let kind = section.kind {
                Task { await deck.feeds.refresh(section: kind, olderThan: Feeds.again) }
            }
        }
    }

    // Loads the tab that is showing, then looks once a minute for lists
    // whose answer has grown old. Nothing is fetched under the player.
    private func keepCurrent() async {
        guard let kind = section.kind else { return }
        while !Task.isCancelled {
            if deck.destination == nil { await deck.feeds.refresh(section: kind) }
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func shelves(_ kind: SectionKind) -> some View {
        let feeds = deck.feeds
        let standing = feeds.standing(for: kind)
        let waiting = standing == .waiting
        let rows = waiting ? [] : feeds.rows(kind, catalog: deck.catalog)
        let lead = waiting ? [] : deck.featured(kind)
        let watching = deck.library.data.continueWatching
        let mine = waiting ? [] : deck.forYou(kind, lead: lead)
        return VStack(spacing: 0) {
            FeedNotice(standing: standing) { Task { await feeds.refresh(section: kind, olderThan: 0) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Palette.section) {
                    if !lead.isEmpty { Spotlight(films: lead).id(lead.map(\.id).joined(separator: ",")) }
                    if !watching.isEmpty { continueRail(watching) }
                    if !mine.isEmpty { ShelfView(title: "For You", films: mine) }
                    if waiting {
                        ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 240)
                    } else if rows.isEmpty {
                        StateNotice(title: "Nothing to show yet", symbol: "film.stack", actionTitle: "Try again") {
                            Task { await feeds.refresh(section: kind, olderThan: 0) }
                        }
                    }
                    ForEach(rows) { row in
                        ShelfView(title: row.title, films: row.films, feed: row.feed, dated: row.dated)
                    }
                }
                .padding(.bottom, 32)
            }
            .refreshable {
                await feeds.refresh(section: kind, olderThan: 0)
                await deck.library.refresh()
            }
        }
        .overlay(alignment: .topLeading) {
            if deck.mode != .normal { probes(kind, lead: lead, mine: mine) }
        }
    }

    // For test runs: the rows as they stand, how each list answered, and the
    // featured titles in order.
    private func probes(_ kind: SectionKind, lead: [Film], mine: [Film]) -> some View {
        HStack(spacing: 1) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(mine.map(\.id).joined(separator: ","))
                .accessibilityIdentifier("home-foryou")
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(lead.map(\.id).joined(separator: ","))
                .accessibilityIdentifier("home-feature")
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(deck.feeds.outline(kind, catalog: deck.catalog))
                .accessibilityIdentifier("home-rows")
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(deck.feeds.report(kind))
                .accessibilityIdentifier("home-lists")
        }
        .allowsHitTesting(false)
    }

    private func continueRail(_ records: [Record]) -> some View {
        // One card a title: a show's newest episode stands for the show.
        var seen = Set<String>()
        let cards = records.filter { seen.insert($0.imdb).inserted }
        return VStack(alignment: .leading, spacing: 12) {
            SectionTitle(text: "Continue Watching").padding(.horizontal, Palette.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Palette.gap) {
                    ForEach(cards) { record in
                        ContinueCard(record: record).frame(width: 272)
                    }
                }
                .padding(.horizontal, Palette.gutter)
            }
            .scrollIndicators(.hidden)
        }
    }
}

// Says when a page is not showing the service's current lists, and why.
struct FeedNotice: View {
    let standing: Feeds.Standing
    let retry: () -> Void

    var body: some View {
        if let words = standing.words {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(Palette.mute).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(words.title)
                        .font(.deck(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(Palette.text)
                    Text(words.detail)
                        .font(.deck(13, relativeTo: .footnote))
                        .foregroundStyle(Palette.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("feed-status")
                Spacer(minLength: 8)
                Button("Try again", action: retry)
                    .font(.deck(15, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.text)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("feed-retry")
            }
            .padding(.leading, 14)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .background(Palette.panel, in: .rect(cornerRadius: Palette.corner))
            .padding(.horizontal, Palette.gutter)
            .padding(.bottom, 8)
        }
    }

    private var symbol: String {
        if case .behind = standing { return "clock.arrow.circlepath" }
        return "wifi.slash"
    }
}

private struct CategoryBar: View {
    @Binding var section: HomeSection

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 24) {
                ForEach(HomeSection.allCases) { choice in
                    let active = section == choice
                    Button { section = choice } label: {
                        Text(choice.label)
                            .font(.deck(16, active ? .bold : .medium))
                            .foregroundStyle(active ? Palette.text : Palette.dim)
                            .frame(minWidth: 44, minHeight: 44)
                            .overlay(alignment: .bottom) {
                                Capsule().fill(active ? Palette.text : Color.clear).frame(height: 3)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("category-" + choice.rawValue)
                }
            }
            .padding(.horizontal, Palette.gutter)
        }
        .scrollIndicators(.hidden)
        .background(Palette.canvas)
    }
}

// A title's logo art, with its name as the fallback. Logo art is drawn for
// dark pictures, so a light page shows the name instead.
struct LogoArt: View {
    @Environment(Deck.self) private var deck
    let film: Film
    var height: CGFloat = 96
    var size: CGFloat = 34
    var onArt = false
    // What the title is found by on its own page.
    var id: String?
    // The logo once it has loaded, with where it came from, so it can be
    // drawn again at once and never for another title.
    @State private var kept: (url: URL, image: Image)?
    @State private var room = CGSize.zero

    var body: some View {
        let logo = onArt || !Palette.theme.bright ? film.logo : nil
        let drawn = kept.flatMap { $0.url == logo ? $0.image : nil }
        if deck.sealed {
            // Under a sheet's player the title is not there to be found.
            // Its picture stays, or the room its name took.
            if let drawn {
                picture(drawn)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityHidden(true)
            } else {
                Color.clear.frame(width: room.width, height: room.height)
            }
        } else {
            named(
                AsyncImage(url: logo) { phase in
                    switch phase {
                    case .success(let image):
                        picture(image).onAppear { if let logo { kept = (url: logo, image: image) } }
                    case .failure:
                        name
                    default:
                        if logo == nil {
                            name
                        } else if let drawn {
                            picture(drawn)
                        } else {
                            Color.clear.frame(height: height * 0.6)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(film.title)
                .accessibilityAddTraits(.isHeader)
            )
            .onGeometryChange(for: CGSize.self) { $0.size } action: { room = $0 }
        }
    }

    @ViewBuilder private func named(_ title: some View) -> some View {
        if let id { title.accessibilityIdentifier(id) } else { title }
    }

    private func picture(_ image: Image) -> some View {
        image.resizable().scaledToFit()
            .frame(maxWidth: 280, maxHeight: height, alignment: .bottomLeading)
    }

    private var name: some View {
        Text(film.title)
            .font(.deck(size, .heavy, relativeTo: .largeTitle))
            .foregroundStyle(onArt ? Palette.onArt : Palette.text)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(.leading)
    }
}

// The feature at the top of a tab. It is short enough that the first row
// under it shows whole, and grows with the text size so its controls keep their room.
private struct Spotlight: View {
    @Environment(Deck.self) private var deck
    @Environment(\.verticalSizeClass) private var vertical
    @ScaledMetric(relativeTo: .title2) private var tall: CGFloat = 300
    @ScaledMetric(relativeTo: .title2) private var short: CGFloat = 212
    let films: [Film]
    @State private var index = 0

    private var low: Bool { vertical == .compact }

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(films.enumerated()), id: \.element.id) { offset, film in
                page(film).tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: low ? min(short, 300) : min(tall, 420))
        .overlay(alignment: .topTrailing) {
            Text("\(index + 1) / \(films.count)")
                .font(.deck(12, .semibold, relativeTo: .caption).monospacedDigit())
                .foregroundStyle(Palette.onArt)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Palette.scrim, in: Capsule())
                .padding(.top, 12).padding(.trailing, Palette.gutter)
                .accessibilityLabel("Featured title \(index + 1) of \(films.count)")
                .accessibilityIdentifier("feature-pager")
        }
    }

    private func page(_ film: Film) -> some View {
        let item = deck.library.resume(film)
        return VStack(alignment: .leading, spacing: 12) {
            Spacer(minLength: 0)
            TitleLink(item: item) { source in
                VStack(alignment: .leading, spacing: 8) {
                    LogoArt(film: film, height: low ? 48 : 64, size: 28, onArt: true)
                    if !film.meta.isEmpty {
                        Text(film.meta)
                            .font(.deck(14, .medium, relativeTo: .subheadline))
                            .foregroundStyle(Palette.onArtDim)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .titleSource(source)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(film.title + ", " + film.meta)
            .accessibilityIdentifier("feature-" + film.id)
            HStack(spacing: 12) {
                PlayButton(item: item, id: "feature-play")
                TitleLink(item: item) { source in
                    Label("More info", systemImage: "info.circle").titleSource(source)
                }
                .buttonStyle(QuietButtonStyle())
                .accessibilityIdentifier("feature-info")
            }
        }
        .padding(.horizontal, Palette.gutter)
        .padding(.bottom, Palette.theme.bright ? 20 : 8)
        .background {
            Art(url: film.backdrop, fallback: film.artwork(width: 720))
                .overlay {
                    LinearGradient(stops: [
                        .init(color: Palette.artFade.opacity(0.3), location: 0),
                        .init(color: Palette.artFade.opacity(0.05), location: 0.22),
                        .init(color: Palette.artFade.opacity(0.8), location: 0.62),
                        .init(color: Palette.artFade, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
        }
        .clipped()
        // The feature sits on its picture, so its controls stay light on dark.
        .environment(\.theme, .midnight)
    }
}

struct BrowseView: View {
    @State private var group = SectionKind.movies

    var body: some View {
        VStack(spacing: 0) {
            DeckHeader(title: "Browse")
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(SectionKind.allCases) { kind in
                        Chip(title: kind.label, selected: group == kind) { group = kind }
                            .accessibilityIdentifier("group-" + kind.rawValue)
                    }
                }
                .padding(.horizontal, Palette.gutter)
                .padding(.bottom, 8)
            }
            .scrollIndicators(.hidden)
            FeedGrid(key: FeedKey(group: group.rawValue)).id(group)
        }
        .background(Palette.canvas)
        .toolbar(.hidden, for: .navigationBar)
    }
}

// A list read page by page as it scrolls. Titles keep the service's order.
struct FeedGrid: View {
    @Environment(Deck.self) private var deck
    let key: FeedKey
    // Titles already on hand, shown at once. Reading goes on after them.
    let lead: [Film]
    let dated: Bool
    @State private var page: Int
    @State private var films: [Film]
    @State private var loading = false
    @State private var failed = false
    @State private var end = false
    // Goes up when the page starts over, so an answer to an earlier start is dropped.
    @State private var round = 0
    // Goes up after each load, so the next one starts while the end is in view.
    @State private var tick = 0

    init(key: FeedKey, lead: [Film] = [], dated: Bool = false) {
        self.key = key
        self.lead = lead
        self.dated = dated
        _page = State(initialValue: lead.isEmpty ? key.page : key.page + 1)
        _films = State(initialValue: lead)
    }

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                FilmGrid(films: films, dated: dated)
                if failed && films.isEmpty {
                    StateNotice(title: "Browse is unavailable", detail: "Check your connection and try again.",
                                symbol: "wifi.slash", actionTitle: "Try again") { Task { await load() } }
                } else if failed {
                    RetryNotice(text: "Could not load more titles.") { Task { await load() } }
                } else if end && films.isEmpty {
                    StateNotice(title: "Nothing here yet", symbol: "square.grid.2x2")
                } else if !end {
                    ProgressView()
                        .tint(Palette.dim)
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .task(id: tick) { await load() }
                }
            }
            .padding(.top, lead.isEmpty ? 8 : 16)
            .padding(.bottom, 32)
        }
        .refreshable { await reload() }
    }

    private func reload() async {
        round += 1
        loading = false
        page = lead.isEmpty ? key.page : key.page + 1
        end = false
        failed = false
        films = lead
        await load()
    }

    // Reads on until new titles arrive. Some pages hold none for this tab, so
    // a few are read in one go, and only the service's own end stops the list.
    private func load() async {
        guard !loading, !end else { return }
        let mine = round
        loading = true
        failed = false
        var added = 0
        var tries = 0
        while !end, added == 0, tries < 6 {
            tries += 1
            do {
                let result = try await deck.feeds.page(key, page)
                guard mine == round else { return }
                let before = films.count
                films = deck.catalog.distinct(films + result.films)
                added = films.count - before
                page += 1
                end = result.end || (result.pages.map { page >= $0 } ?? false)
            } catch {
                guard mine == round else { return }
                failed = !Task.isCancelled
                break
            }
        }
        guard mine == round else { return }
        loading = false
        if !failed, !Task.isCancelled { tick += 1 }
    }
}

struct SearchView: View {
    @Environment(Deck.self) private var deck
    @State private var query = ""
    @State private var matches: [Film] = []
    @State private var searching = false
    @State private var failed = false
    @State private var retry = 0
    @FocusState private var focused: Bool
    private var input: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            DeckHeader(title: "Search")
            bar
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if input.isEmpty {
                        let standing = deck.feeds.pickStanding
                        FeedNotice(standing: standing) { Task { await deck.feeds.refreshPicks(olderThan: 0) } }
                        SectionTitle(text: "Popular Picks").padding(.horizontal, Palette.gutter)
                        if standing == .waiting {
                            ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 120)
                        } else {
                            FilmGrid(films: deck.feeds.picks(catalog: deck.catalog))
                        }
                    } else {
                        results
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .background(Palette.canvas)
        .toolbar(.hidden, for: .navigationBar)
        .task(id: "\(input)#\(retry)") { await search() }
        .task { await deck.feeds.refreshPicks() }
    }

    private var clearMark: some View {
        Image(systemName: "xmark.circle.fill")
            .foregroundStyle(Palette.mute)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.mute).accessibilityHidden(true)
            OnTop(text: query, prompt: "Movies, shows and anime") {
                TextField("Search", text: $query, prompt: Text("Movies, shows and anime").foregroundStyle(Palette.mute))
                    .font(.deckBody)
                    .foregroundStyle(Palette.text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($focused)
                    .accessibilityIdentifier("search-field")
            }
            if !query.isEmpty {
                // Like the field, the cross is a control only while Search is
                // on top. Under a title's sheet or a player it is its picture
                // alone, so there is no button there to find or press.
                if deck.covered {
                    clearMark.accessibilityHidden(true)
                } else {
                    Button { query = "" } label: { clearMark }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                        .accessibilityIdentifier("search-clear")
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 2)
        .frame(minHeight: 48)
        .background(Palette.raised, in: .rect(cornerRadius: Palette.corner))
        .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(focused ? Palette.strongLine : Palette.line))
    }

    // The field, and the way into a search by actor, director, genre, years
    // and score. What is typed so far goes along as the title.
    private var bar: some View {
        HStack(spacing: 10) {
            field
            NavigationLink(value: FindRoute(query: FindQuery(title: input))) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.text)
                    .frame(width: 48, height: 48)
                    .background(Palette.raised, in: .rect(cornerRadius: Palette.corner))
                    .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(Palette.line))
                    .contentShape(.rect(cornerRadius: Palette.corner))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Advanced search")
            .accessibilityHint("Search by actor, director, genre, year and rating")
            .accessibilityIdentifier("search-advanced")
        }
        .padding(.horizontal, Palette.gutter)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var results: some View {
        let found = deck.catalog.results(for: input, including: matches, known: deck.feeds.known)
        if failed {
            RetryNotice(text: "Online search is unavailable.") { retry += 1 }
        }
        if found.isEmpty && searching {
            ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 120)
        } else if found.isEmpty {
            StateNotice(title: "No results for \"\(input)\"", detail: "Check the spelling or try another title.",
                        symbol: "magnifyingglass")
            // A name that is no title may still be a person.
            HStack(spacing: 12) {
                NavigationLink(value: FindRoute(query: FindQuery(actor: input))) { Text("Search actors") }
                    .accessibilityIdentifier("search-as-actor")
                NavigationLink(value: FindRoute(query: FindQuery(director: input))) { Text("Search directors") }
                    .accessibilityIdentifier("search-as-director")
            }
            .buttonStyle(QuietButtonStyle())
            .padding(.horizontal, Palette.gutter)
            // Not in FilmDeck yet: it can be asked for.
            NavigationLink { RequestView(title: input) } label: { Text("Request this title") }
                .buttonStyle(QuietButtonStyle())
                .padding(.horizontal, Palette.gutter)
                .accessibilityIdentifier("search-request")
        } else {
            FilmGrid(films: found)
        }
    }

    private func search() async {
        matches = []
        failed = false
        searching = input.count >= 2
        guard searching else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let found = try await Site.search(input)
            try Task.checkCancellation()
            matches = found
        } catch {
            if Task.isCancelled { return }
            failed = true
        }
        searching = false
    }
}
