import SwiftUI

struct HomeView: View {
    @Environment(Deck.self) private var deck
    @State private var group: SectionKind = .movies
    @State private var fresh: [Film] = []
    private var rows: [Shelf] { deck.catalog.rows.filter { $0.group == group.rawValue } }
    private var featured: [Film] {
        let picks: [String]
        switch group {
        case .movies: picks = ["tt1375666", "tt1160419", "tt0816692", "tt1877830", "tt1745960"]
        case .tv: picks = ["tt0903747", "tt0944947"]
        case .anime: picks = ["tt0245429", "tt5311514"]
        case .documentaries: picks = ["tt9253866"]
        }
        let all = rows.flatMap(\.movies)
        let curated = picks.compactMap { id in all.first { $0.id == id } }
        return Array(deck.catalog.unique(curated + all).prefix(6))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                VStack(spacing: 8) {
                    Picker("Browse", selection: $group) {
                        ForEach(SectionKind.allCases) { kind in Text(kind.label).tag(kind) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, Palette.gutter)
                    if !featured.isEmpty { Spotlight(films: featured).id(group) }
                }
                if !deck.library.data.continueWatching.isEmpty {
                    ShelfView(title: "Continue Watching", items: deck.library.data.continueWatching.map(deck.selection), progress: true)
                }
                if deck.catalog.rows.isEmpty {
                    Text("The bundled catalog could not load.").foregroundStyle(.secondary).padding(.horizontal, Palette.gutter)
                }
                if group == .movies && !fresh.isEmpty {
                    ShelfView(title: "Just Added", items: fresh.map(deck.library.resume))
                }
                ForEach(rows) { row in
                    ShelfView(title: row.title, items: row.movies.map(deck.library.resume))
                }
                DiscoverView(group: group).id(group)
            }
            .padding(.bottom, 24)
        }
        .background(Palette.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 6) {
                    Image(systemName: "play.rectangle.fill").foregroundStyle(Palette.action)
                    (Text("Film") + Text("Deck").foregroundColor(Palette.accent))
                        .font(.title2.weight(.black)).tracking(-0.7)
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .fixedSize()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("FilmDeck")
                .accessibilityIdentifier("wordmark")
            }
        }
        .task { await refreshFresh() }
        .refreshable { await refreshFresh(); await deck.library.refresh() }
    }

    private func refreshFresh() async {
        struct Feed: Decodable { let items: [Film] }
        if let feed: Feed = try? await Site.get("/fresh") {
            fresh = deck.catalog.unique(feed.items.filter { !$0.isSeries })
        }
    }
}

private struct Spotlight: View {
    @Environment(Deck.self) private var deck
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.dynamicTypeSize) private var textSize
    let films: [Film]
    @State private var index = 0

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $index) {
                ForEach(Array(films.enumerated()), id: \.element.id) { offset, film in
                    let item = deck.library.resume(film)
                    VStack(spacing: 6) {
                        NavigationLink(value: item) {
                            VStack(spacing: 8) {
                                Text(film.title)
                                    .font(.largeTitle.weight(.black))
                                    .tracking(-1)
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.72)
                                Text(film.meta).font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.9))
                            }
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, Palette.gutter)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("feature-" + film.id)
                        HStack(spacing: 12) {
                            NavigationLink(value: item) {
                                Image(systemName: "info.circle").font(.title2)
                                    .frame(width: 48, height: 48).background(.thinMaterial, in: Circle())
                            }.accessibilityLabel("Details for " + film.title)
                            PlayButton(item: item)
                            SaveButton(item: item)
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                    }
                    .background {
                        Art(url: film.backdrop, fallback: film.artwork(width: 720))
                            .overlay {
                                LinearGradient(stops: [
                                    .init(color: Palette.canvas.opacity(0.18), location: 0),
                                    .init(color: .clear, location: 0.27),
                                    .init(color: Palette.canvas.opacity(0.8), location: 0.72),
                                    .init(color: Palette.canvas, location: 0.98)
                                ], startPoint: .top, endPoint: .bottom)
                            }
                    }
                    .tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: textSize.isAccessibilitySize ? 520 : (vertical == .compact ? 264 : 368))
            HStack(spacing: 6) {
                ForEach(films.indices, id: \.self) { offset in
                    Capsule().fill(offset == index ? Palette.accent : Color.white.opacity(0.32))
                        .frame(width: offset == index ? 18 : 5, height: 5)
                }
            }
            .padding(.top, 12)
            .accessibilityElement()
            .accessibilityLabel("Featured title \(index + 1) of \(films.count)")
            .accessibilityAdjustableAction { direction in
                index = min(films.count - 1, max(0, index + (direction == .increment ? 1 : -1)))
            }
        }
    }
}

private struct DiscoverView: View {
    @Environment(Deck.self) private var deck
    let group: SectionKind
    @State private var page = 1
    @State private var films: [Film] = []
    @State private var loading = false
    @State private var failed = false
    @State private var end = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Explore \(group.label)").font(.title2.bold()).padding(.horizontal, Palette.gutter)
            FilmGrid(films: films)
            if failed {
                RetryNotice(text: "Couldn’t load more titles.") { Task { await load() } }
            } else if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if !end {
                Button("Show more") { Task { await load() } }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .task { if page == 1 { await load() } }
    }

    private func load() async {
        struct Feed: Decodable { let items: [Film]; let end: Bool }
        guard !loading else { return }
        failed = false
        loading = true
        defer { loading = false }
        do {
            let result: Feed = try await Site.get("/discover?group=\(group.rawValue)&page=\(page)")
            films = deck.catalog.unique(films + result.items)
            page += 1
            end = result.end
        } catch { failed = !Task.isCancelled }
    }
}

struct SearchView: View {
    @Environment(Deck.self) private var deck
    @State private var query = ""
    @State private var matches: [Film] = []
    @State private var searching = false
    @State private var failed = false
    @State private var retry = 0
    private var input: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView {
            if input.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Popular Picks").font(.title2.bold()).padding(.horizontal, Palette.gutter)
                    FilmGrid(films: deck.catalog.unique(deck.catalog.rows.filter {
                        ["popular", "tv-trending", "anime-modern-films"].contains($0.id)
                    }.flatMap { $0.movies.prefix(6) }))
                }
            } else {
                let results = deck.catalog.results(for: input, including: matches)
                if failed { RetryNotice(text: "Online search unavailable.") { retry += 1 } }
                if results.isEmpty && !searching {
                    ContentUnavailableView.search(text: input)
                } else {
                    FilmGrid(films: results)
                }
                if searching { ProgressView().padding() }
            }
        }
        .background(Palette.canvas)
        .navigationTitle("Search")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Movies, shows and anime")
        .scrollDismissesKeyboard(.immediately)
        .task(id: "\(input)#\(retry)") {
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
}
