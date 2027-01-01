import SwiftUI
import AVFAudio
import WebKit

enum Destination: Identifiable {
    case play(Selection), live(Channel)
    var id: String {
        switch self {
        case .play(let item): return "play-" + item.id
        case .live(let channel): return "live-" + channel.id
        }
    }
}

// A title's sheet, and the control it grew from. Each opening is its own,
// so the same title can open again from another card.
struct Opened: Identifiable {
    let id = UUID()
    let item: Selection
    let origin: Origin?
}

// One page deeper inside a title's sheet.
struct Step: Hashable {
    let item: Selection
    let origin: Origin
}

struct ShelfRoute: Hashable {
    let title: String
    let films: [Film]
    // The list these titles are the first page of, when the page can read on.
    var feed: FeedKey?
    var dated = false
}

@MainActor @Observable
final class Deck {
    // Fixture runs answer every request from bundled test data. Live runs use
    // the real service as a guest, keep nothing, and cannot change anything.
    enum Mode { case normal, fixture, live }

    let mode: Mode
    let catalog: Catalog
    let titles: [String: Film]
    // The tab each built-in title belongs to.
    let groups: [String: String]
    // Genres looked up for watched titles that no list on this phone describes.
    private(set) var learned: [String: [String]] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    let feeds: Feeds
    let library: Library
    let downloads: Downloads
    let store: WKWebsiteDataStore
    let watchTime: WatchTime
    var destination: Destination?
    // The title whose sheet is open. One sheet at a time, on every tab.
    var detail: Opened?
    // The player over a title's sheet. The sheet shows it, so it has its own place.
    var inner: Destination?
    // The control that opened the player, so it shrinks back to it.
    private(set) var origin: Origin?
    // The sheet's player has finished rising over the sheet.
    var risen = false
    // The sheet's player is being taken away, by Close or by a drag.
    var leaving = false
    // The sheet is whole under its player, where nothing of it can be seen.
    // Its pages leave out their words and controls for as long as this holds,
    // and have them back the moment the player starts to go.
    var sealed: Bool { inner != nil && risen && !leaving }
    private let preferences: UserDefaults?
    var theme: Theme { Palette.theme }

    init() {
        var chosen = Mode.normal
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-test") {
            chosen = .fixture
        } else if arguments.contains("--ui-live") {
            chosen = .live
        }
        #endif
        mode = chosen
        let loaded = (try? Catalog.bundled()) ?? Catalog(excluded: [], rows: [])
        catalog = loaded
        titles = Dictionary(loaded.rows.flatMap(\.movies).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        groups = Dictionary(loaded.rows.flatMap { row in row.movies.map { ($0.id, row.group) } },
                            uniquingKeysWith: { first, _ in first })
        let persistent = chosen == .normal
        // The last lists the service sent stay on the phone. Test runs keep nothing.
        let lists = persistent
            ? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
                .appendingPathComponent("feeds-v1.json")
            : nil
        feeds = Feeds(file: lists)
        let data: WKWebsiteDataStore = persistent ? .default() : .nonPersistent()
        store = data
        preferences = persistent ? UserDefaults.standard : nil
        var transport: any Transport = NetworkTransport()
        #if DEBUG
        if chosen == .fixture { transport = FixtureTransport(arguments: arguments, catalog: loaded) }
        #endif
        Site.transport = transport
        // The session is kept in the Keychain, so closing the app never signs
        // anyone out. Test runs keep none, unless one asks to be closed and
        // opened again: that run has a Keychain item and a settings file of its own.
        var vault: (any SessionVault)? = persistent ? KeychainVault() : nil
        var marks: UserDefaults? = persistent ? UserDefaults.standard : nil
        #if DEBUG
        if chosen == .fixture, arguments.contains("--keep-session") {
            let kept = KeychainVault(service: "com.filmdeck.app.session.fixture")
            let suite = UserDefaults(suiteName: "com.filmdeck.app.session.fixture")
            if arguments.contains("--forget-session") {
                _ = kept.erase()
                suite?.removeObject(forKey: WebCookieJar.markKey)
            }
            vault = kept
            marks = suite
        }
        #endif
        let jar = WebCookieJar(store: data, vault: vault, marks: marks,
                               installed: persistent ? Disk.support("session-install") : nil,
                               tracksInstall: persistent)
        #if DEBUG
        // A test run can open the app as if it had been left closed for a number of days.
        if chosen == .fixture,
           let days = arguments.first(where: { $0.hasPrefix("--idle-days=") }).flatMap({ Double($0.dropFirst(12)) }) {
            jar.now = { Date().addingTimeInterval(days * 86_400) }
        }
        #endif
        let api = API(transport: transport, jar: jar)
        api.readOnly = chosen == .live
        let shelf = Library(defaults: persistent ? UserDefaults.standard : nil, api: api)
        library = shelf
        // Measured watch time waits on this iPhone until the service has it.
        // Test runs keep none, and a read-only run measures nothing.
        let meter = WatchTime(api: api, file: persistent ? Disk.support("watch-v1.json") : nil)
        watchTime = meter
        shelf.onAccount = { [weak meter] account in meter?.follow(account) }
        shelf.onDeleted = { [weak meter] id in meter?.forget(id) }
        shelf.beforeSignOut = { [weak meter] in await meter?.settle() }
        #if DEBUG
        if chosen == .fixture {
            // Test runs cut a receipt every two seconds, so none waits on the clock.
            meter.cut = 2_000
            meter.pace = .seconds(2)
        }
        #endif
        jar.onLateRestore = { [weak shelf] in Task { [weak shelf] in await shelf?.refresh() } }
        // Downloads live on this iPhone only. Read-only runs keep none.
        var folder = persistent ? Disk.home("Downloads") : nil
        #if DEBUG
        if chosen == .fixture {
            folder = Disk.home("FixtureDownloads")
            if let folder, !arguments.contains("--keep-downloads") { Disk.empty(folder) }
        }
        #endif
        let kept = Downloads(folder: folder, api: api)
        kept.announce = { [weak shelf] notice in shelf?.notice = notice }
        #if DEBUG
        if chosen == .fixture {
            // Test runs see the same room on every machine.
            let full = arguments.contains("--drive-full")
            kept.space = { full ? 1_048_576 : 64_000_000_000 }
            kept.pause = .milliseconds(200)
        }
        #endif
        downloads = kept
        var look = Theme.named(persistent ? UserDefaults.standard.string(forKey: "theme") : nil)
        #if DEBUG
        if chosen == .fixture, arguments.contains("--seed-library") { shelf.storeGuest(Fixtures.guestLibrary(loaded)) }
        // Drive lists belong to a phone that has asked for a title before.
        if chosen == .fixture, !Set(arguments).isDisjoint(with: ["--drive", "--drive-down", "--offline"]) {
            shelf.adoptDevice()
        }
        if chosen != .normal {
            if arguments.contains("--theme-light") { look = .light }
            if arguments.contains("--theme-dark") { look = .dark }
            Palette.box.still = arguments.contains("--reduce-motion")
        }
        #endif
        Palette.box.theme = look
        learned = (preferences?.dictionary(forKey: Self.learnedKey) as? [String: [String]]) ?? [:]
    }

    private static let learnedKey = "tasteGenres"

    // Asks the service what kind of title each watched one is, when no list
    // here says. A few at a time, each title once, and the answers are kept.
    func learnTastes() async {
        let wanted = Taste.unknown(library.data, known: described, learned: learned)
            .filter { !asked.contains($0.imdb) }.prefix(8)
        guard !wanted.isEmpty else { return }
        for record in wanted {
            asked.insert(record.imdb)
            guard let details = try? await Site.info(record.film),
                  let genres = details.genre, !genres.isEmpty else { continue }
            learned[record.imdb] = Array(genres.prefix(8))
        }
        if learned.count > 400 { learned = [:] }
        preferences?.set(learned, forKey: Self.learnedKey)
    }

    func choose(_ theme: Theme) {
        Palette.box.theme = theme
        preferences?.set(theme.id, forKey: "theme")
    }

    func play(_ item: Selection, from origin: Origin? = nil) {
        self.origin = origin
        if detail != nil {
            // A new player has not risen over the sheet yet.
            risen = false
            leaving = false
            inner = .play(item)
        } else {
            destination = .play(item)
        }
    }

    // Opens a title's sheet. Nothing here starts the player.
    func open(_ item: Selection, from origin: Origin? = nil) {
        guard detail == nil else { return }
        detail = Opened(item: item, origin: origin)
    }

    // What the service is told is playing: the exact title or episode, and
    // the tab it belongs to when a list on this phone says.
    func watchMedia(_ item: Selection) -> WatchMedia {
        let tab = groups[item.film.id]
        let group = ["movies": "movies", "tv": "shows", "anime": "anime", "documentaries": "docs"][tab ?? ""]
        return WatchMedia(item, group: group)
    }

    func watch(_ channel: Channel, from origin: Origin? = nil) {
        self.origin = origin
        destination = .live(channel)
    }

    func selection(_ record: Record) -> Selection {
        Selection(titles[record.imdb] ?? record.film, season: record.season ?? 1, episode: record.episode ?? 1)
    }

    func film(_ film: Film) -> Film { titles[film.id] ?? film }

    // A title in the Drive, with what this phone knows about it.
    func selection(_ entry: DriveEntry) -> Selection {
        entry.selection(known: titles[entry.imdb] ?? feeds.known.first { $0.id == entry.imdb })
    }

    // The Drive copy of a title, when the shared Drive or a finished request has one.
    func driveEntry(for item: Selection) -> DriveEntry? {
        guard let key = item.importKey, let parts = DriveKey.parts(key) else { return nil }
        if let found = downloads.listed(key) {
            return DriveEntry(key: key, imdb: found.imdb, season: found.season, episode: found.episode,
                              title: item.film.title, year: item.film.year ?? found.year, size: found.size)
        }
        if library.driveItem(for: item)?.ready == true {
            return DriveEntry(key: key, imdb: parts.imdb, season: parts.season, episode: parts.episode,
                              title: item.film.title, year: item.film.year)
        }
        return nil
    }

    // Clears pictures, pages and temporary files. Sign-in, the library and
    // downloads are not cache and stay.
    func clearCache() async {
        let pages = store
        await downloads.clearCache {
            pages.removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache,
                                       WKWebsiteDataTypeFetchCache, WKWebsiteDataTypeOfflineWebApplicationCache],
                             modifiedSince: .distantPast, completionHandler: {})
        }
    }

    // Restores the saved session. Fixture runs can start signed in instead.
    func prepare() async {
        downloads.wake()
        Task { await downloads.fetchShared() }
        #if DEBUG
        if mode == .fixture, ProcessInfo.processInfo.arguments.contains("--signed-in") {
            do {
                try await library.signIn(username: "mara", password: "fixture")
            } catch {
                library.notice = Notice(text: "Test sign-in failed: " + AccountWords.text(error), error: true)
            }
            return
        }
        #endif
        await library.refresh()
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @State private var deck = Deck()

    var body: some View {
        @Bindable var state = deck
        TabView {
            Tab("Home", systemImage: "house.fill") { Root { HomeView() } }
            Tab("Browse", systemImage: "square.grid.2x2.fill") { Root { BrowseView() } }
            Tab("My Stuff", systemImage: "bookmark.fill") { Root { LibraryView() } }
            Tab("Search", systemImage: "magnifyingglass") { Root { SearchView() } }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        // A title's sheet covers the page whole. Nothing under it, a search
        // field or a tab, is left for VoiceOver or a switch to land on.
        .accessibilityHidden(deck.detail != nil)
        .overlay(alignment: .bottom) {
            // A title's sheet shows its own notices.
            if deck.detail == nil { NoticeBar().padding(.bottom, 62) }
        }
        .modifier(PlayerCover(destination: $state.destination))
        .sheet(item: $state.detail) { opened in
            DetailSheet(opened: opened)
                .modifier(Zoom(origin: opened.origin))
        }
        .environment(deck)
        .environment(\.theme, deck.theme)
        .tint(Palette.text)
        .preferredColorScheme(deck.theme.scheme)
        .task {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            await deck.prepare()
        }
        .onChange(of: phase) { _, new in
            if new == .active && deck.destination == nil && deck.inner == nil {
                Task { await deck.library.refresh() }
            }
            if new == .active {
                deck.downloads.wake()
                deck.watchTime.wake()
            } else {
                deck.watchTime.rest()
            }
        }
    }
}

// The player, over whatever asked for it. It grows out of the control that
// was pressed and shrinks back into it.
struct PlayerCover: ViewModifier {
    @Environment(Deck.self) private var deck
    @Binding var destination: Destination?
    // True for the player of a title's sheet, which says when it starts to leave.
    var overSheet = false

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $destination, onDismiss: { Task { await deck.library.refreshLibrary() } }) { destination in
            Group {
                switch destination {
                case .play(let item): PlayerView(item: item)
                case .live(let channel): LivePlayer(channel: channel)
                }
            }
            // Video is always shown on black with light controls.
            .environment(\.theme, .midnight)
            .environment(\.colorScheme, .dark)
            .tint(Palette.onArt)
            .background { if overSheet { PlayerWatch(deck: deck) } }
            .modifier(Zoom(origin: deck.origin))
        }
    }
}

// Where a title's sheet grows from. Every link has its own space, so two
// cards for one title on a page are two sources, and the sheet closes back
// into the one that was tapped.
struct TitleSource {
    static let id = "title"
    let space: Namespace.ID
}

extension View {
    func titleSource(_ source: TitleSource, corner: CGFloat = Palette.corner) -> some View {
        matchedTransitionSource(id: TitleSource.id, in: source.space) { shape in
            shape.clipShape(RoundedRectangle(cornerRadius: corner))
        }
    }
}

// Opens a title from the thing that was tapped: its sheet on a main page, the
// next page of the sheet inside one. It never starts the player.
struct TitleLink<Label: View>: View {
    @Environment(Deck.self) private var deck
    @Environment(\.openTitle) private var openTitle
    @Namespace private var space
    let item: Selection
    @ViewBuilder var label: (TitleSource) -> Label

    var body: some View {
        Button {
            let origin = Origin(id: TitleSource.id, space: space)
            if let openTitle { openTitle(item, origin) } else { deck.open(item, from: origin) }
        } label: {
            label(TitleSource(space: space))
        }
    }
}

struct Root<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        NavigationStack {
            content()
                .modifier(Covered())
                .navigationDestination(for: ShelfRoute.self) { route in
                    ShelfPage(route: route).modifier(Covered())
                }
                .navigationDestination(for: FindRoute.self) { route in
                    FindView(route: route).modifier(Covered())
                }
        }
        .tint(Palette.text)
    }
}

// A page under a title's sheet is out of reach: its fields, cards and
// buttons are not there for VoiceOver, a switch or a keyboard until the
// sheet is gone. Every page a title can open from carries this.
struct Covered: ViewModifier {
    @Environment(Deck.self) private var deck
    func body(content: Content) -> some View {
        content.accessibilityHidden(deck.detail != nil)
    }
}

extension Deck {
    // True while a title's sheet or a player is over the main pages.
    var covered: Bool { detail != nil || destination != nil || inner != nil }
}

// A text field is on its page only while the page is on top. Under a title's
// sheet or a player the page shows the same words as plain text: a field that
// is not there cannot take a tap, a keyboard or a focus from under a cover.
struct OnTop<Field: View>: View {
    @Environment(Deck.self) private var deck
    let text: String
    let prompt: String
    @ViewBuilder let field: () -> Field

    var body: some View {
        if deck.covered {
            Text(text.isEmpty ? prompt : text)
                .font(.deckBody)
                .foregroundStyle(text.isEmpty ? Palette.mute : Palette.text)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
        } else {
            field()
        }
    }
}

// The top of every main page: the wordmark or a page name, and the one
// profile control. Each tab has its own header, so the sheet is presented by
// the button on the page that is showing and closes back into that button.
struct DeckHeader: View {
    @Environment(Deck.self) private var deck
    @Namespace private var space
    @State private var open = false
    var title: String?
    private static let source = "profile"

    var body: some View {
        let account = deck.library.account
        HStack(spacing: 8) {
            if let title {
                Text(title).font(.deck(28, .bold, relativeTo: .title)).foregroundStyle(Palette.text)
                    .accessibilityAddTraits(.isHeader)
            } else {
                Text("FilmDeck")
                    .font(.deck(22, .bold, relativeTo: .title2))
                    .foregroundStyle(Palette.text)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("wordmark")
            }
            Spacer(minLength: 8)
            Button { open = true } label: {
                ProfileMark(name: account?.username)
                    // Profile grows out of this circle and shrinks back into it.
                    .matchedTransitionSource(id: Self.source, in: space) { source in
                        source.clipShape(RoundedRectangle(cornerRadius: 20))
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(account.map { "Profile, " + $0.username } ?? "Profile, signed out")
            .accessibilityIdentifier("profile")
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .padding(.horizontal, Palette.gutter)
        .frame(minHeight: 52)
        .background(Palette.canvas)
        .sheet(isPresented: $open) {
            ProfileSheet()
                .modifier(Zoom(origin: Origin(id: Self.source, space: space)))
        }
    }
}

// Who is using the app, in one glass circle: an initial once signed in.
struct ProfileMark: View {
    let name: String?

    var body: some View {
        Group {
            if let name {
                Text(AccountWords.initial(name))
                    .font(.deck(15, .bold, relativeTo: .subheadline))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(Palette.onLamp)
                    .frame(width: 30, height: 30)
                    .background(Palette.lamp, in: Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Palette.text)
            }
        }
        .frame(width: 40, height: 40)
        .glassEffect(.regular.interactive(), in: .circle)
    }
}

// Short confirmations and errors, with Undo after a removal.
struct NoticeBar: View {
    @Environment(Deck.self) private var deck
    var body: some View {
        let library = deck.library
        VStack(spacing: 8) {
            if let undo = library.undo {
                HStack(spacing: 12) {
                    Text(undo.label).font(.deck(14, .medium, relativeTo: .subheadline)).lineLimit(1)
                    Spacer(minLength: 8)
                    Button("Undo") { Task { await library.undoRemoval() } }
                        .font(.deck(15, .bold, relativeTo: .subheadline))
                        .foregroundStyle(Palette.text)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("undo")
                }
                .padding(.leading, 16).padding(.trailing, 8)
                .glassEffect(.regular, in: .rect(cornerRadius: Palette.large))
                .task(id: undo.label) {
                    try? await Task.sleep(for: .seconds(7))
                    if !Task.isCancelled { library.dismissUndo() }
                }
            }
            if let notice = library.notice {
                HStack(spacing: 10) {
                    Image(systemName: notice.error ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(notice.error ? Palette.alert : Palette.text)
                        .accessibilityHidden(true)
                    Text(notice.text).font(.deck(14, .medium, relativeTo: .subheadline))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 13)
                .glassEffect(.regular, in: .rect(cornerRadius: Palette.large))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("notice")
                .onTapGesture { library.notice = nil }
                .task(id: notice.text) {
                    try? await Task.sleep(for: .seconds(notice.error ? 6 : 4))
                    if !Task.isCancelled, library.notice == notice { library.notice = nil }
                }
            }
        }
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 12)
        .animation(.easeOut(duration: 0.22), value: library.notice)
        .animation(.easeOut(duration: 0.22), value: library.undo)
    }
}

struct Art: View {
    let url: URL?
    var fallback: URL?
    var label = ""
    var mode: ContentMode = .fill
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Palette.panel
                AsyncImage(url: url ?? fallback) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().aspectRatio(contentMode: mode)
                    case .failure:
                        if let fallback, fallback != url {
                            Art(url: fallback, label: label, mode: mode)
                        } else {
                            placeholder
                        }
                    default:
                        if url == nil && fallback == nil { placeholder } else { Palette.panel }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            // A filled picture is wider or taller than its frame. Clipping only
            // hides the rest, so touches are held to the frame as well.
            .contentShape(Rectangle())
        }
        .accessibilityHidden(true)
    }
    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "film").foregroundStyle(Palette.mute)
            if !label.isEmpty {
                Text(label).font(.deck(12, .semibold, relativeTo: .caption)).multilineTextAlignment(.center).lineLimit(3)
                    .foregroundStyle(Palette.dim)
            }
        }
        .padding(8)
    }
}

struct SaveButton: View {
    @Environment(Deck.self) private var deck
    let item: Selection
    var compact = false
    var body: some View {
        let saved = deck.library.saved(item.film)
        Group {
            if compact {
                Button(action: toggle) {
                    Image(systemName: saved ? "checkmark" : "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 52, height: 52)
                        .background(Palette.text.opacity(0.1), in: .rect(cornerRadius: Palette.corner))
                        .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(Palette.strongLine))
                }
                .buttonStyle(.plain)
            } else {
                Button(action: toggle) {
                    Label {
                        Text(saved ? "Saved" : "Save")
                    } icon: {
                        Image(systemName: saved ? "checkmark" : "plus")
                    }
                }
                .buttonStyle(QuietButtonStyle())
            }
        }
        .accessibilityLabel(saved ? "Remove from Saved" : "Save")
        .accessibilityIdentifier("save")
    }

    private func toggle() {
        Task { await deck.library.toggle(item) }
    }
}

struct PlayButton: View {
    @Environment(Deck.self) private var deck
    @Namespace private var space
    let item: Selection
    var id = "play"
    var body: some View {
        let progress = deck.library.progress(item) ?? 0
        let label = (progress > 0 ? "Resume" : "Play") + (item.film.isSeries ? " " + item.label : "")
        Button { deck.play(item, from: Origin(id: "play", space: space)) } label: {
            Label(label, systemImage: "play.fill")
        }
        .buttonStyle(LampButtonStyle())
        .accessibilityIdentifier(id)
        // Under the sheet's player the button is gone and its place is kept,
        // so the player still closes back into it.
        .modifier(Hollow())
        .matchedTransitionSource(id: "play", in: space)
    }
}

struct Poster: View {
    let item: Selection
    var subtitle: String?
    var body: some View {
        TitleLink(item: item) { source in
            VStack(alignment: .leading, spacing: 4) {
                Art(url: item.film.artwork(width: 360), fallback: item.film.alternatePoster, label: item.film.title)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: Palette.corner))
                    .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(Palette.line))
                    .titleSource(source)
                    .padding(.bottom, 4)
                Text(item.film.title)
                    .font(.deck(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                Text(subtitle ?? item.film.caption)
                    .font(.deck(12, .medium, relativeTo: .caption))
                    .foregroundStyle(Palette.mute)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.film.title + ", " + (subtitle ?? item.film.caption))
        .accessibilityIdentifier("poster-" + item.film.id)
    }
}

struct FilmGrid: View {
    @Environment(Deck.self) private var deck
    let films: [Film]
    // Shows each title's release day, for a list ordered by it.
    var dated = false
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 172), spacing: Palette.gap)],
                  alignment: .leading, spacing: 20) {
            ForEach(films) { film in
                Poster(item: deck.library.resume(film), subtitle: dated ? film.releaseLabel : nil)
            }
        }
        .padding(.horizontal, Palette.gutter)
    }
}

struct ShelfView: View {
    @Environment(Deck.self) private var deck
    let title: String
    let films: [Film]
    var feed: FeedKey?
    var dated = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(text: title)
                Spacer(minLength: 8)
                if films.count > 3 {
                    NavigationLink(value: ShelfRoute(title: title, films: films, feed: feed, dated: dated)) {
                        Text("See all")
                            .font(.deck(14, .semibold, relativeTo: .subheadline))
                            .foregroundStyle(Palette.dim)
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("See all \(title)")
                }
            }
            .padding(.horizontal, Palette.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Palette.gap) {
                    ForEach(films.prefix(24)) { film in
                        Poster(item: deck.library.resume(film), subtitle: dated ? film.releaseLabel : nil)
                            .frame(width: 152)
                    }
                }
                .padding(.horizontal, Palette.gutter)
            }
            .scrollIndicators(.hidden)
        }
    }
}

struct ShelfPage: View {
    let route: ShelfRoute
    var body: some View {
        Group {
            if let feed = route.feed {
                FeedGrid(key: feed, lead: route.films, dated: route.dated)
            } else {
                ScrollView {
                    FilmGrid(films: route.films, dated: route.dated).padding(.vertical, 16)
                }
            }
        }
        .background(Palette.canvas)
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

// A wide card with a progress line, for a title in progress. All of it, the
// picture, the progress line and the words, opens the title's sheet at the
// episode it stopped on. Nothing on the card starts the player: Resume is on
// the page. Holding the card offers only to take it out of the row.
struct ContinueCard: View {
    @Environment(Deck.self) private var deck
    let record: Record
    var body: some View {
        let item = deck.selection(record)
        let fresh = deck.library.fresh(record)
        let caption = Self.caption(record, label: item.label, fresh: fresh)
        TitleLink(item: item) { source in
            VStack(alignment: .leading, spacing: 6) {
                Art(url: item.film.backdrop, fallback: item.film.artwork(width: 720), label: item.film.title)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay(alignment: .bottom) { DeckProgress(value: record.progress ?? 0, onArt: true) }
                    .overlay(alignment: .topLeading) {
                        // An episode that aired since the viewer caught up.
                        if fresh {
                            Text("New episode")
                                .font(.deck(11, .heavy, relativeTo: .caption2))
                                .foregroundStyle(Palette.onLamp)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(Palette.lamp, in: Capsule())
                                .padding(8)
                                .accessibilityHidden(true)
                        }
                    }
                    .clipShape(.rect(cornerRadius: Palette.corner))
                    .titleSource(source)
                Text(item.film.title)
                    .font(.deck(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.text).lineLimit(1)
                Text(caption)
                    .font(.deck(12, .medium, relativeTo: .caption))
                    .foregroundStyle(Palette.mute).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .contentShape(.contextMenuPreview, .rect(cornerRadius: Palette.corner))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Remove from Continue Watching", systemImage: "minus.circle", role: .destructive) {
                Task { await deck.library.stopWatching(item.film) }
            }
        }
        .accessibilityLabel([item.film.title, caption].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityIdentifier("continue-" + item.film.id)
    }

    static func caption(_ record: Record, label: String, fresh: Bool = false) -> String {
        var parts: [String] = []
        if !label.isEmpty { parts.append(label) }
        if fresh {
            parts.append("New episode")
        } else if (record.progress ?? 0) <= 0, (record.elapsedSec ?? 0) <= 0, record.durationSec != nil || record.progress != nil {
            // Queued and not started: there is no progress to tell.
            parts.append("Up next")
        } else if let total = record.durationSec, let seen = record.elapsedSec, total > seen {
            let minutes = max(Int((total - seen) / 60), 1)
            parts.append(minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m left" : "\(minutes)m left")
        } else if let progress = record.progress {
            parts.append("\(Int((progress * 100).rounded()))% watched")
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}
