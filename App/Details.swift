import SwiftUI

struct DetailView: View {
    @Environment(Deck.self) private var deck
    @Namespace private var space
    @State private var reporting: ReportSubject?
    @State private var details: Details?
    @State private var failed = false
    // The title someone asked to keep on this iPhone before the Drive had it.
    @State private var needsDrive: Selection?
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
        [details?.contentRating, details?.duration]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
    }
    private var drive: DriveItem? { deck.library.driveItem(for: selected) }
    // The copy of the selected title on this iPhone, finished or not.
    private var kept: Download? { deck.downloads.entry(selected.importKey) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                masthead
                actions
                if failed { RetryNotice(text: "Could not load full details.") { retry += 1 } }
                if film.isSeries { episodes }
                if details == nil && !failed {
                    ProgressView().tint(Palette.dim).frame(maxWidth: .infinity, minHeight: 44)
                }
                if let synopsis = details?.description ?? film.description, !synopsis.isEmpty {
                    Text(synopsis)
                        .font(.deckBody)
                        .foregroundStyle(Palette.dim)
                        .lineSpacing(4)
                        .padding(.horizontal, Palette.gutter)
                }
                if let cast = details?.actor, !cast.isEmpty { credit("Starring", cast) }
                if let by = details?.director ?? details?.creator, !by.isEmpty {
                    credit(details?.director == nil ? "Created by" : "Directed by", by)
                }
                reportRow
                let similar = related
                if !similar.isEmpty { ShelfView(title: "More Like This", films: similar) }
            }
            .padding(.bottom, 32)
        }
        .background(Palette.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url = selected.url {
                ToolbarItem(placement: .topBarTrailing) { ShareLink(item: url) }
            }
        }
        .alert("Save to Google Drive first?", isPresented: Binding(
            get: { needsDrive != nil }, set: { if !$0 { needsDrive = nil } }
        ), presenting: needsDrive) { selection in
            Button("Save to Google Drive") { Task { await save(selection) } }
            Button("Cancel", role: .cancel) {}
        } message: { selection in
            Text("\(selection.heading) is not in Google Drive yet. It has to be saved there before it can download to this iPhone.")
        }
        .sheet(item: $reporting) { subject in
            ReportSheet(subject: subject, origin: Origin(id: "report", space: space))
        }
        .task(id: retry) {
            failed = false
            do { details = try await Site.info(film) }
            catch { failed = !Task.isCancelled }
        }
        .task(id: drive?.active ?? false) {
            // A request in progress is checked again until it settles.
            while !Task.isCancelled, drive?.active == true {
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                await deck.library.fetchImports()
                if drive?.ready == true { await deck.downloads.fetchShared() }
            }
        }
    }

    private var masthead: some View {
        VStack(alignment: .leading, spacing: 10) {
            Art(url: Site.image(details?.background) ?? film.backdrop, fallback: film.artwork(width: 720))
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(LinearGradient(colors: [.clear, Palette.canvas], startPoint: .center, endPoint: .bottom))
                .padding(.bottom, -40)
            LogoArt(film: film, height: 84, size: 30)
                .padding(.horizontal, Palette.gutter)
                .accessibilityIdentifier("detail-title")
            if !film.meta.isEmpty {
                Text(film.meta)
                    .font(.deck(14, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .padding(.horizontal, Palette.gutter)
            }
            if !extra.isEmpty {
                Text(extra)
                    .font(.deck(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(Palette.mute)
                    .padding(.horizontal, Palette.gutter)
            }
        }
    }

    private var actions: some View {
        VStack(spacing: 12) {
            PlayButton(item: selected)
            HStack(spacing: 12) {
                SaveButton(item: selected)
                downloadMenu
            }
            if let latest = deck.library.watching(film).first { continueRow(latest) }
            if let kept, kept.stage != .done { deviceRow(kept) }
            if let drive, !drive.ready {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(drive.stateLabel)
                            .font(.deck(14, .semibold, relativeTo: .subheadline))
                            .foregroundStyle(drive.failed ? Palette.alert : Palette.text)
                            .accessibilityIdentifier("drive-status")
                        if let fraction = drive.fraction {
                            DeckProgress(value: fraction).clipShape(Capsule())
                        }
                    }
                    Spacer(minLength: 8)
                    DriveActions(item: drive, selection: selected)
                }
                .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
                .frame(minHeight: 56)
                .background(Palette.panel, in: .rect(cornerRadius: Palette.corner))
            }
        }
        .padding(.horizontal, Palette.gutter)
        .animation(.easeOut(duration: 0.2), value: deck.library.watching(film).isEmpty)
    }

    // Where the title stands in Continue Watching, and the way out of it.
    // Remove takes the whole title, every episode of a show in progress.
    private func continueRow(_ record: Record) -> some View {
        let spot = ContinueCard.caption(record, label: deck.selection(record).label)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Continue Watching")
                    .font(.deck(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.text)
                if !spot.isEmpty {
                    Text(spot)
                        .font(.deck(13, .medium, relativeTo: .footnote))
                        .foregroundStyle(Palette.mute)
                        .lineLimit(1)
                }
                DeckProgress(value: record.progress ?? 0).clipShape(Capsule())
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("continue-status")
            Button("Remove") { Task { await stopWatching() } }
                .buttonStyle(PillButtonStyle())
                .accessibilityLabel("Remove from Continue Watching")
                .accessibilityIdentifier("continue-remove")
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 10)
        .frame(minHeight: 56)
        .background(Palette.panel, in: .rect(cornerRadius: Palette.corner))
        .transition(.opacity)
    }

    private func stopWatching() async {
        if await deck.library.stopWatching(film) {
            AccessibilityNotification.Announcement("Removed from Continue Watching").post()
        }
    }

    // Where a download to this iPhone stands, with the way to stop it or try again.
    private func deviceRow(_ local: Download) -> some View {
        let entry = deck.driveEntry(for: selected)
            ?? DriveEntry(key: local.key, imdb: film.imdb, season: film.isSeries ? season : nil,
                          episode: film.isSeries ? episode : nil, title: film.title, year: film.year, inDrive: false)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(local.label)
                    .font(.deck(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(local.stage == .stopped ? Palette.alert : Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("device-status")
                if let fraction = local.fraction {
                    DeckProgress(value: fraction).clipShape(Capsule())
                }
            }
            Spacer(minLength: 8)
            DeviceActions(entry: entry)
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .frame(minHeight: 56)
        .background(Palette.panel, in: .rect(cornerRadius: Palette.corner))
    }

    // One Download button. It opens the two places a title can be kept.
    private var downloadMenu: some View {
        let local = kept
        let busy = selected.importKey.map { deck.library.busyImports.contains($0) } ?? false
        let title: String
        let symbol: String
        if let local {
            switch local.stage {
            case .done:
                title = "Downloaded"
                symbol = "checkmark.circle.fill"
            case .stopped:
                title = "Download"
                symbol = "exclamationmark.circle"
            case .waiting, .loading:
                title = local.fraction.map { "Downloading \(Int(($0 * 100).rounded(.down)))%" } ?? "Downloading"
                symbol = "arrow.down.circle"
            }
        } else if drive?.active == true {
            title = "Requested"
            symbol = "clock"
        } else {
            title = "Download"
            symbol = "arrow.down.circle"
        }
        let blocked = selected.importKey == nil
        return Menu {
            Section("Download to") { destinations(selected) }
        } label: {
            Group {
                if busy {
                    ProgressView().tint(Palette.text)
                } else {
                    Label(title, systemImage: symbol).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .font(.deckControl)
            .foregroundStyle(Palette.text.opacity(blocked ? 0.5 : 1))
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.text.opacity(0.1), in: .rect(cornerRadius: Palette.corner))
            .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(Palette.strongLine))
            .contentShape(.rect(cornerRadius: Palette.corner))
        }
        .disabled(blocked)
        .accessibilityLabel(title)
        .accessibilityIdentifier("download")
    }

    // The choices for one movie or one episode: this iPhone, which plays with
    // no network, and Google Drive, which needs one. Each shows what it
    // already holds and offers the way to stop or undo it.
    @ViewBuilder private func destinations(_ choice: Selection) -> some View {
        let downloads = deck.downloads
        let library = deck.library
        let local = downloads.entry(choice.importKey)
        let request = library.driveItem(for: choice)
        if let local {
            switch local.stage {
            case .done:
                Button(role: .destructive) {
                    Task { await downloads.remove(local.key) }
                } label: {
                    Text("Remove from This Device")
                    Text(local.label)
                    Image(systemName: "trash")
                }
            case .stopped:
                Button {
                    downloads.retry(local.key)
                } label: {
                    Text("Try This Device Again")
                    Text(local.label)
                    Image(systemName: "arrow.clockwise")
                }
                Button(role: .destructive) {
                    Task { await downloads.remove(local.key) }
                } label: {
                    Text("Cancel Download")
                    Image(systemName: "xmark.circle")
                }
            case .waiting, .loading:
                Button(role: .destructive) {
                    Task { await downloads.remove(local.key) }
                } label: {
                    Text("Cancel Download")
                    Text(local.label)
                    Image(systemName: "xmark.circle")
                }
            }
        } else {
            Button {
                Task { await keep(choice) }
            } label: {
                Text("This Device")
                Text("Plays offline")
                Image(systemName: "iphone")
            }
        }
        if deck.driveEntry(for: choice) != nil {
            Button {} label: {
                Text("In Google Drive")
                Text("Needs internet to play")
                Image(systemName: "checkmark")
            }
            .disabled(true)
        } else if let request, request.active {
            Button(role: .destructive) {
                Task { await library.cancelImport(request) }
            } label: {
                Text("Cancel Google Drive")
                Text(request.stateLabel)
                Image(systemName: "xmark.circle")
            }
            .disabled(!request.canCancel)
        } else {
            Button {
                Task { await save(choice) }
            } label: {
                Text(request?.failed == true ? "Try Google Drive Again" : "Google Drive")
                Text("Needs internet to play")
                Image(systemName: "externaldrive")
            }
        }
    }

    // Keeps a title on this iPhone. Only a copy the Drive already holds can
    // be downloaded, so a title that is not there is explained, and nothing
    // is asked of the Drive until the viewer says so.
    private func keep(_ choice: Selection) async {
        let downloads = deck.downloads
        let library = deck.library
        guard downloads.enabled else {
            library.notice = Notice(text: "Downloads are not available here.", error: true)
            return
        }
        if deck.driveEntry(for: choice) == nil, downloads.listing != .ready {
            await downloads.fetchShared()
            await library.fetchImports()
        }
        if let entry = deck.driveEntry(for: choice) {
            downloads.start(entry)
        } else if downloads.listing == .failed {
            library.notice = Notice(text: "Drive is unavailable. Check your connection and try again.", error: true)
        } else {
            needsDrive = choice
        }
    }

    // Names the exact movie or the episode picked above.
    private var reportRow: some View {
        Button { reporting = ReportSubject(item: selected) } label: {
            Label("Report a problem", systemImage: "exclamationmark.bubble")
                .font(.deck(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Palette.dim)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .matchedTransitionSource(id: "report", in: space)
        .padding(.horizontal, Palette.gutter)
        .accessibilityIdentifier("detail-report")
    }

    private func save(_ selection: Selection) async {
        let library = deck.library
        switch await library.requestImport(selection) {
        case .queued:
            library.notice = Notice(text: "Saving \(selection.heading) to Drive.")
        case .ready:
            library.notice = Notice(text: "\(selection.heading) is ready in Drive.")
        case .unavailable(let text), .failed(let text):
            library.notice = Notice(text: text, error: true)
        }
    }

    private var related: [Film] {
        let genres = Set(details?.genre ?? film.genres ?? [])
        guard !genres.isEmpty else { return [] }
        let all = deck.catalog.distinct(deck.catalog.rows.flatMap(\.movies) + deck.feeds.known)
        return Array(all.filter { $0.id != film.id && $0.isSeries == film.isSeries && !genres.isDisjoint(with: $0.genres ?? []) }
            .sorted { genres.intersection($0.genres ?? []).count > genres.intersection($1.genres ?? []).count }
            .prefix(10))
    }

    private func credit(_ heading: String, _ names: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(heading).font(.deck(14, .semibold, relativeTo: .subheadline)).foregroundStyle(Palette.text)
            Text(names).font(.deck(14, relativeTo: .subheadline)).foregroundStyle(Palette.dim)
        }
        .padding(.horizontal, Palette.gutter)
    }

    @ViewBuilder private var episodes: some View {
        HStack {
            SectionTitle(text: "Episodes")
            Spacer(minLength: 8)
            if !seasons.isEmpty {
                Menu {
                    ForEach(seasons) { choice in
                        Button(choice.label) {
                            season = choice.n
                            episode = choice.entries.first?.n ?? 1
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(active?.label ?? "Season \(season)")
                        Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold))
                    }
                    .font(.deck(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.text)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .background(Palette.raised, in: Capsule())
                }
                .accessibilityIdentifier("season-menu")
            }
        }
        .padding(.horizontal, Palette.gutter)
        ForEach(active?.entries ?? []) { row in
            episodeRow(row)
        }
        if seasons.isEmpty && (details != nil || failed) {
            VStack(spacing: 8) {
                Stepper("Season \(season)", value: $season, in: 1...999)
                Stepper("Episode \(episode)", value: $episode, in: 1...9999)
            }
            .font(.deckBody)
            .foregroundStyle(Palette.text)
            .padding(14)
            .background(Palette.panel, in: .rect(cornerRadius: Palette.corner))
            .padding(.horizontal, Palette.gutter)
        }
    }

    private func episodeRow(_ row: Episode) -> some View {
        let choice = Selection(film, season: season, episode: row.n)
        let name = row.title ?? "Episode \(row.n)"
        let facts = [choice.label, row.runtime, row.released.map { String($0.prefix(10)) }]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        let percent = deck.library.progress(choice) ?? 0
        return HStack(alignment: .top, spacing: 0) {
            Button {
                episode = row.n
                deck.play(choice, from: Origin(id: "episode-\(row.n)", space: space))
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Art(url: Site.image(row.thumbnail), fallback: film.backdrop)
                        .frame(width: 124, height: 70)
                        .overlay {
                            Image(systemName: "play.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(Palette.onArt)
                                .frame(width: 32, height: 32)
                                .background(Palette.scrim, in: Circle())
                        }
                        .overlay(alignment: .bottom) {
                            if percent > 0 { DeckProgress(value: percent, onArt: true) }
                        }
                        .clipShape(.rect(cornerRadius: Palette.small))
                        .matchedTransitionSource(id: "episode-\(row.n)", in: space)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name)
                            .font(.deck(15, .semibold, relativeTo: .subheadline))
                            .foregroundStyle(Palette.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text(facts)
                            .font(.deck(12, .medium, relativeTo: .caption))
                            .foregroundStyle(episode == row.n ? Palette.text : Palette.mute)
                        if let overview = row.overview, !overview.isEmpty {
                            Text(overview)
                                .font(.deck(13, relativeTo: .footnote))
                                .foregroundStyle(Palette.dim)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(choice.label), \(name)")
            .accessibilityIdentifier("episode-\(season)-\(row.n)")
            Menu {
                Button("Play", systemImage: "play.fill") {
                    episode = row.n
                    deck.play(choice)
                }
                Section("Download to") { destinations(choice) }
                Button("Select \(choice.label)", systemImage: "checkmark.circle") { episode = row.n }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Palette.dim)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(choice.label)")
            .accessibilityIdentifier("episode-more-\(season)-\(row.n)")
        }
        .padding(.leading, Palette.gutter)
        .padding(.trailing, 8)
    }
}
