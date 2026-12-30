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
    @State private var section = HomeSection.movies
    @State private var fresh: [Film] = []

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
        .task { await refreshFresh() }
    }

    private func rows(_ kind: SectionKind) -> [Shelf] {
        deck.catalog.rows.filter { $0.group == kind.rawValue }
    }

    private func featured(_ kind: SectionKind) -> [Film] {
        let picks: [String]
        switch kind {
        case .movies: picks = ["tt1375666", "tt1160419", "tt0816692", "tt1877830", "tt1745960"]
        case .tv: picks = ["tt0903747", "tt0944947"]
        case .anime: picks = ["tt0245429", "tt5311514"]
        case .documentaries: picks = ["tt9253866"]
        }
        let all = rows(kind).flatMap(\.movies)
        let curated = picks.compactMap { id in all.first { $0.id == id } }
        return Array(deck.catalog.unique(curated + all).prefix(6))
    }

    private func shelves(_ kind: SectionKind) -> some View {
        let lead = featured(kind)
        let watching = deck.library.data.continueWatching
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Palette.section) {
                if !lead.isEmpty { Spotlight(films: lead).id(kind) }
                if !watching.isEmpty { continueRail(watching) }
                if deck.catalog.rows.isEmpty {
                    StateNotice(title: "The catalog could not load", detail: "Reinstall FilmDeck to restore it.",
                                symbol: "exclamationmark.triangle")
                }
                if kind == .movies && !fresh.isEmpty {
                    ShelfView(title: "Just Added", films: fresh)
                }
                ForEach(rows(kind)) { row in
                    ShelfView(title: row.title, films: deck.catalog.unique(row.movies))
                }
            }
            .padding(.bottom, 32)
        }
        .refreshable {
            await refreshFresh()
            await deck.library.refresh()
        }
    }

    private func continueRail(_ records: [Record]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(text: "Continue Watching").padding(.horizontal, Palette.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Palette.gap) {
                    ForEach(records) { record in
                        ContinueCard(record: record).frame(width: 272)
                    }
                }
                .padding(.horizontal, Palette.gutter)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func refreshFresh() async {
        struct Feed: Decodable { let items: [Film] }
        if let feed: Feed = try? await Site.get("/fresh") {
            fresh = deck.catalog.unique(feed.items.filter { !$0.isSeries })
        }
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
    let film: Film
    var height: CGFloat = 96
    var size: CGFloat = 34
    var onArt = false

    var body: some View {
        let logo = onArt || !Palette.theme.bright ? film.logo : nil
        AsyncImage(url: logo) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
                    .frame(maxWidth: 280, maxHeight: height, alignment: .bottomLeading)
            case .failure:
                name
            default:
                if logo == nil { name } else { Color.clear.frame(height: height * 0.6) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(film.title)
        .accessibilityAddTraits(.isHeader)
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

private struct Spotlight: View {
    @Environment(Deck.self) private var deck
    @Environment(\.verticalSizeClass) private var vertical
    let films: [Film]
    @State private var index = 0

    var body: some View {
        TabView(selection: $index) {
            ForEach(Array(films.enumerated()), id: \.element.id) { offset, film in
                page(film).tag(offset)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .frame(height: vertical == .compact ? 300 : 480)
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
        return VStack(alignment: .leading, spacing: 14) {
            Spacer(minLength: 0)
            NavigationLink(value: item) {
                VStack(alignment: .leading, spacing: 10) {
                    LogoArt(film: film, onArt: true)
                    if !film.meta.isEmpty {
                        Text(film.meta)
                            .font(.deck(14, .medium, relativeTo: .subheadline))
                            .foregroundStyle(Palette.onArtDim)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(film.title + ", " + film.meta)
            .accessibilityIdentifier("feature-" + film.id)
            HStack(spacing: 12) {
                PlayButton(item: item, id: "feature-play")
                NavigationLink(value: item) {
                    Label("More info", systemImage: "info.circle")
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
                        .init(color: Palette.artFade.opacity(0.35), location: 0),
                        .init(color: Palette.artFade.opacity(0.05), location: 0.3),
                        .init(color: Palette.artFade.opacity(0.82), location: 0.7),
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
            DiscoverGrid(group: group).id(group)
        }
        .background(Palette.canvas)
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct DiscoverGrid: View {
    @Environment(Deck.self) private var deck
    let group: SectionKind
    @State private var page = 1
    @State private var films: [Film] = []
    @State private var loading = false
    @State private var failed = false
    @State private var end = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                FilmGrid(films: films)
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
                        .task(id: page) { await load() }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .refreshable { await reload() }
    }

    private func reload() async {
        page = 1
        end = false
        failed = false
        films = []
        await load()
    }

    private func load() async {
        struct Feed: Decodable { let items: [Film]; let end: Bool }
        guard !loading, !end else { return }
        failed = false
        loading = true
        defer { loading = false }
        do {
            let result: Feed = try await Site.get("/discover?group=\(group.rawValue)&page=\(page)")
            films = deck.catalog.unique(films + result.items)
            end = result.end || result.items.isEmpty
            page += 1
        } catch {
            failed = !Task.isCancelled
        }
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
            field
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if input.isEmpty {
                        SectionTitle(text: "Popular Picks").padding(.horizontal, Palette.gutter)
                        FilmGrid(films: picks)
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
    }

    private var picks: [Film] {
        deck.catalog.unique(deck.catalog.rows.filter {
            ["popular", "tv-trending", "anime-modern-films"].contains($0.id)
        }.flatMap { $0.movies.prefix(6) })
    }

    private var field: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.mute).accessibilityHidden(true)
            TextField("Search", text: $query, prompt: Text("Movies, shows and anime").foregroundStyle(Palette.mute))
                .font(.deckBody)
                .foregroundStyle(Palette.text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .accessibilityIdentifier("search-field")
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Palette.mute)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .accessibilityIdentifier("search-clear")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, query.isEmpty ? 14 : 2)
        .frame(minHeight: 48)
        .background(Palette.raised, in: .rect(cornerRadius: Palette.corner))
        .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(focused ? Palette.strongLine : Palette.line))
        .padding(.horizontal, Palette.gutter)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var results: some View {
        let found = deck.catalog.results(for: input, including: matches)
        if failed {
            RetryNotice(text: "Online search is unavailable.") { retry += 1 }
        }
        if found.isEmpty && searching {
            ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 120)
        } else if found.isEmpty {
            StateNotice(title: "No results for \"\(input)\"", detail: "Check the spelling or try another title.",
                        symbol: "magnifyingglass")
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
