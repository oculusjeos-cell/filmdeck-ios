import SwiftUI

struct DetailView: View {
    @Environment(Deck.self) private var deck
    @State private var details: Details?
    @State private var failed = false
    @State private var driveRequest: Selection?
    @State private var retry = 0
    @State private var season: Int
    @State private var episode: Int
    let item: Selection

    init(item: Selection) {
        self.item = item
        _season = State(initialValue: item.season)
        _episode = State(initialValue: item.episode)
    }

    private var film: Film { item.film }
    private var selected: Selection { Selection(film, season: season, episode: episode) }
    private var seasons: [Season] {
        let source = details?.seasons?.isEmpty == false ? details?.seasons : film.seasons
        return (source ?? []).filter { (0...999).contains($0.n) }
    }
    private var active: Season? { seasons.first { $0.n == season } }
    private var extra: String {
        let rating = film.rating.map { $0.formatted(.number.precision(.fractionLength(1))) + " / 10" }
        return [details?.contentRating, details?.duration, rating]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "   •   ")
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Art(url: Site.image(details?.background) ?? film.backdrop, fallback: film.artwork(width: 720))
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay(LinearGradient(colors: [.clear, Palette.canvas], startPoint: .center, endPoint: .bottom))
                        .padding(.bottom, -28)
                    Text(film.title)
                        .font(.largeTitle.weight(.black)).tracking(-0.8)
                        .padding(.horizontal, Palette.gutter)
                        .accessibilityIdentifier("detail-title")
                    if !film.meta.isEmpty {
                        Text(film.meta).font(.subheadline.weight(.medium)).padding(.horizontal, Palette.gutter)
                    }
                    if !extra.isEmpty {
                        Text(extra).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, Palette.gutter)
                    }
                }
                HStack(spacing: 12) {
                    PlayButton(item: selected)
                    SaveButton(item: selected)
                    Button { driveRequest = selected } label: {
                        Image(systemName: "arrow.down.to.line")
                            .font(.title3.weight(.semibold))
                            .frame(width: 48, height: 48).background(.thinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Download to Drive")
                    .accessibilityIdentifier("download")
                }
                .padding(.horizontal, Palette.gutter)
                if let warning = deck.library.warning {
                    Text(warning).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, Palette.gutter)
                }
                if failed { RetryNotice(text: "Couldn’t load full details.") { retry += 1 } }
                if film.isSeries { episodePicker }
                if details == nil && !failed { ProgressView().frame(maxWidth: .infinity) }
                if let synopsis = details?.description ?? film.description, !synopsis.isEmpty {
                    Text(synopsis).font(.body).lineSpacing(3).padding(.horizontal, Palette.gutter)
                }
                if let cast = details?.actor, !cast.isEmpty { credit("Starring", cast) }
                if let by = details?.director ?? details?.creator, !by.isEmpty {
                    credit(details?.director == nil ? "Created by" : "Directed by", by)
                }
                let similar = related
                if !similar.isEmpty { ShelfView(title: "More Like This", items: similar.map(deck.library.resume)) }
            }
            .padding(.bottom, 28)
        }
        .background(Palette.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url = selected.url {
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: url) }
            }
        }
        .alert("Save to FilmDeck Drive?", isPresented: Binding(
            get: { driveRequest != nil }, set: { if !$0 { driveRequest = nil } }
        ), presenting: driveRequest) { selection in
            Button("Save to Drive") { deck.destination = .download(selection) }
            Button("Cancel", role: .cancel) {}
        } message: { selection in
            Text(selection.film.title + (selection.film.isSeries ? " • " + selection.label : ""))
        }
        .task(id: retry) {
            failed = false
            do { details = try await Site.info(film) }
            catch { failed = !Task.isCancelled }
        }
    }

    private var related: [Film] {
        let genres = Set(details?.genre ?? film.genres ?? [])
        guard !genres.isEmpty else { return [] }
        let all = deck.catalog.unique(deck.catalog.rows.flatMap(\.movies))
        return Array(all.filter { $0.id != film.id && $0.isSeries == film.isSeries && !genres.isDisjoint(with: $0.genres ?? []) }
            .sorted { genres.intersection($0.genres ?? []).count > genres.intersection($1.genres ?? []).count }
            .prefix(10))
    }

    private func credit(_ heading: String, _ names: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.headline)
            Text(names).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.horizontal, Palette.gutter)
    }

    @ViewBuilder private var episodePicker: some View {
        HStack {
            Text("Episodes").font(.title2.bold())
            Spacer()
            if !seasons.isEmpty {
                Menu {
                    ForEach(seasons) { choice in
                        Button(choice.label) {
                            season = choice.n
                            episode = choice.entries.first?.n ?? 1
                        }
                    }
                } label: {
                    Label(active?.label ?? "Season \(season)", systemImage: "chevron.down")
                        .font(.headline).frame(minHeight: 44)
                }
                .accessibilityIdentifier("season-menu")
            }
        }
        .padding(.horizontal, Palette.gutter)
        ForEach(active?.entries ?? []) { row in
            let choice = Selection(film, season: season, episode: row.n)
            Button {
                episode = row.n
                deck.destination = .play(choice)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Art(url: Site.image(row.thumbnail), fallback: film.backdrop)
                        .frame(width: 114, height: 68)
                        .overlay { Image(systemName: "play.circle.fill").font(.title).shadow(radius: 3) }
                        .clipShape(.rect(cornerRadius: Palette.corner))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.title ?? "Episode \(row.n)").font(.headline).lineLimit(2)
                        Text([choice.label, row.runtime, row.released.map { String($0.prefix(10)) }]
                            .compactMap { $0 }.joined(separator: " • "))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(episode == row.n ? Palette.accent : Color.secondary)
                        if let overview = row.overview {
                            Text(overview).font(.footnote).lineLimit(2).foregroundStyle(.secondary)
                        }
                        if let percent = deck.library.progress(choice) { ProgressView(value: percent).tint(Palette.action) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("episode-\(season)-\(row.n)")
            .contextMenu {
                Button("Select \(choice.label)") { episode = row.n }
                Button("Save to Drive", systemImage: "arrow.down.to.line") { driveRequest = choice }
            }
            .padding(.horizontal, Palette.gutter)
        }
        DisclosureGroup("Jump to episode") {
            Stepper("Season \(season)", value: $season, in: 0...999)
            Stepper("Episode \(episode)", value: $episode, in: 0...9999)
            PlayButton(item: selected)
        }
        .font(.subheadline).padding(.horizontal, Palette.gutter)
    }
}

struct LibraryView: View {
    enum Mode: String, CaseIterable { case saved = "Saved", watching = "Continue", history = "History", drive = "Drive" }
    @Environment(Deck.self) private var deck
    @State private var mode = Mode.saved
    private var library: Library { deck.library }
    private var records: [Record] {
        switch mode {
        case .saved: return library.data.watchLater
        case .watching: return library.data.continueWatching
        case .history: return library.data.history
        case .drive: return library.downloads
        }
    }
    private var empty: String {
        switch mode {
        case .saved: return "No saved titles"
        case .watching: return "Nothing to resume"
        case .history: return "No watch history"
        case .drive: return "No Drive downloads"
        }
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                Picker("Library", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, Palette.gutter)
                if let warning = library.warning {
                    RetryNotice(text: warning) { Task { await library.refresh() } }
                }
                if mode == .drive && library.downloadError {
                    RetryNotice(text: "Drive unavailable.") { Task { await library.fetchDownloads() } }
                } else if records.isEmpty {
                    ContentUnavailableView(empty, systemImage: mode == .drive ? "externaldrive" : "film.stack")
                        .padding(.top, 48)
                }
                ForEach(records) { record in
                    row(record).padding(.horizontal, Palette.gutter)
                }
            }
        }
        .background(Palette.canvas)
        .navigationTitle("Library")
        .navigationSubtitle(library.account?.username ?? "On this iPhone")
        .refreshable { await library.refresh() }
        .task(id: mode) {
            await library.refresh()
            while !Task.isCancelled && mode == .drive && records.contains(where: { ["queued", "working"].contains($0.status ?? "") }) {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                await library.fetchDownloads()
            }
        }
    }

    private func row(_ record: Record) -> some View {
        let item = deck.selection(record)
        return HStack(spacing: 12) {
            NavigationLink(value: item) {
                HStack(spacing: 14) {
                    Art(url: item.film.artwork(width: 220), fallback: item.film.alternatePoster, label: item.film.title)
                        .frame(width: 72, height: 108).clipShape(.rect(cornerRadius: Palette.corner))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.film.title).font(.headline)
                        Text([record.year, item.label, record.statusLabel].compactMap { $0 }
                            .filter { !$0.isEmpty }.joined(separator: " • ")).font(.footnote).foregroundStyle(.secondary)
                        if mode == .watching, let progress = record.progress {
                            ProgressView(value: progress).tint(Palette.action).padding(.top, 6)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("library-" + item.film.id)
            if mode == .saved {
                SaveButton(item: item)
            } else if mode != .drive || record.ready {
                Button { deck.destination = .play(item) } label: {
                    Image(systemName: "play.circle.fill").font(.largeTitle).frame(width: 48, height: 48)
                }.accessibilityLabel("Play \(item.film.title) \(item.label)")
            }
        }
    }
}
