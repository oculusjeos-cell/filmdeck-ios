import SwiftUI
import UIKit

// A title's page is one tall sheet, like Profile. It grows out of the card
// that was tapped and closes back into that card. Another title, a person's
// work or a longer list opens as the next page of the same sheet, and the
// player opens over it, so nothing stacks a second sheet on the first.
struct DetailSheet: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss
    @State private var path = NavigationPath()
    let opened: Opened

    var body: some View {
        @Bindable var state = deck
        NavigationStack(path: $path) {
            DetailView(item: opened.item)
                .navigationDestination(for: Step.self) { step in
                    DetailView(item: step.item).modifier(Zoom(origin: step.origin))
                }
                .navigationDestination(for: PersonRoute.self) { route in
                    PersonPage(route: route)
                }
                .navigationDestination(for: ShelfRoute.self) { route in
                    ShelfPage(route: route).modifier(SheetClose())
                }
        }
        .tint(Palette.text)
        .overlay(alignment: .bottom) { NoticeBar().padding(.bottom, 12) }
        // The player covers the sheet whole, so the sheet is out of reach under it.
        .accessibilityHidden(deck.inner != nil)
        .background(VeilMark(deck: deck))
        .modifier(PlayerCover(destination: $state.inner, veil: deck.veil))
        // Whether the player is over the sheet is read from the deck each
        // time, so none of these can undo the cover while it is still there.
        .onChange(of: deck.inner != nil) { _, _ in deck.veil.refresh() }
        .onAppear { deck.veil.refresh() }
        .onDisappear { deck.veil.refresh() }
        .environment(\.openTitle, { item, origin in path.append(Step(item: item, origin: origin)) })
        .environment(\.shut, { dismiss() })
        .environment(\.theme, deck.theme)
        .preferredColorScheme(deck.theme.scheme)
        // Full height every time, on every tab, with the grabber to pull it down.
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.canvas)
    }
}

// The one way out that is always in the same place: a cross at the top
// right of every page in a title's sheet. Pulling the sheet down works too.
struct SheetClose: ViewModifier {
    @Environment(Deck.self) private var deck
    @Environment(\.shut) private var shut

    func body(content: Content) -> some View {
        // Under the sheet's player, the page and its close button are out of reach.
        content.accessibilityHidden(deck.inner != nil).toolbar {
            if let shut {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { shut() } label: {
                        Image(systemName: "xmark")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Close")
                    .accessibilityHidden(deck.inner != nil)
                    .accessibilityIdentifier("detail-close")
                }
            }
        }
    }
}

// While its player covers a title's sheet whole, the sheet is hidden in the
// screen's own view tree. A hidden view is in nobody's reach: not VoiceOver's,
// not a switch's, not a keyboard's, and nothing on it can be found or
// pressed. It stays where it is, so the page, its place in the scroll and
// what it loaded are all as they were when the player goes.
//
// The sheet is hidden only between the moment the player has finished
// arriving and the moment it starts to leave, as the system reports them. A
// player being dragged away has the sheet back under it from the first
// movement, and one that is let go again hides it once more.
//
// Nothing here is remembered that can be asked: whether a player is over the
// sheet is read from the deck every time, and the view to hide is found
// again every time. Anything that cannot be confirmed shows the sheet.
@MainActor
final class SheetVeil {
    weak var deck: Deck?
    // A view inside the sheet, and one inside its player.
    weak var sheet: UIView?
    weak var player: UIView?
    private weak var hidden: UIView?
    // What the hidden view said about its own elements before it was hidden.
    private var before = false
    // The player has finished arriving and has not started to leave.
    private var shown = false

    private var covered: Bool { deck?.detail != nil && deck?.inner != nil }

    func arrived(_ view: UIView) {
        player = view
        shown = true
        refresh()
    }

    func leaving() {
        shown = false
        refresh()
    }

    // Puts the screen in line with what is true now. Safe to call at any time.
    func refresh() {
        if !covered { shown = false }
        let target = shown ? root() : nil
        if let old = hidden, old !== target {
            old.isHidden = false
            old.accessibilityElementsHidden = before
            hidden = nil
        }
        // A view something else has hidden is left to it.
        guard let target, hidden == nil, !target.isHidden else { return }
        before = target.accessibilityElementsHidden
        target.isHidden = true
        target.accessibilityElementsHidden = true
        hidden = target
    }

    // The outermost view that is the sheet's alone: the highest view above
    // the marker that a view controller owns and that does not hold the
    // player. A view that holds both, and everything above it, is left alone.
    // With the sheet or the player off the screen there is nothing to hide.
    private func root() -> UIView? {
        guard let sheet, let player, let window = sheet.window, player.window === window else { return nil }
        var top: UIView?
        var view: UIView? = sheet
        while let current = view {
            if player.isDescendant(of: current) { break }
            if current.next is UIViewController { top = current }
            view = current.superview
        }
        return top
    }
}

// Marks where a title's sheet is in the screen's view tree.
struct VeilMark: UIViewRepresentable {
    let deck: Deck

    func makeUIView(context: Context) -> Mark {
        let view = Mark()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        attach(view)
        return view
    }

    func updateUIView(_ view: Mark, context: Context) {
        attach(view)
        deck.veil.refresh()
    }

    private func attach(_ view: Mark) {
        deck.veil.deck = deck
        deck.veil.sheet = view
        view.veil = deck.veil
    }

    final class Mark: UIView {
        weak var veil: SheetVeil?

        // The sheet was taken off the screen or put back on it. Off the
        // screen nothing stays hidden, and back on it the check is made again.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            veil?.refresh()
        }
    }
}

// Sits in the sheet's player and passes on what the system says about it:
// that it has finished arriving, and that it has started to leave, which the
// system says at the first movement of a drag as well as at a press of Close.
struct PlayerArrival: UIViewControllerRepresentable {
    let veil: SheetVeil

    func makeUIViewController(context: Context) -> Watcher {
        let watcher = Watcher()
        watcher.veil = veil
        return watcher
    }

    func updateUIViewController(_ watcher: Watcher, context: Context) {
        watcher.veil = veil
    }

    final class Watcher: UIViewController {
        weak var veil: SheetVeil?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            veil?.arrived(view)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            veil?.leaving()
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            veil?.leaving()
        }
    }
}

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
                if let cast = details?.actor, !cast.isEmpty { credit("Starring", cast, role: .actor) }
                if let by = details?.director, !by.isEmpty {
                    credit("Directed by", by, role: .director)
                } else if let by = details?.creator, !by.isEmpty {
                    credit("Created by", by, role: nil)
                }
                if let link = Trailer.link(details?.trailer) { trailer(link) }
                footer
                let similar = related
                if !similar.isEmpty { ShelfView(title: "More Like This", films: similar) }
            }
            .padding(.bottom, 32)
        }
        // The picture runs to the top edge of the sheet, under the controls.
        .ignoresSafeArea(.container, edges: .top)
        .background(Palette.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if let url = selected.url {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: url).accessibilityIdentifier("detail-share")
                }
            }
        }
        .modifier(SheetClose())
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

    // Under the credits: the watched mark for a movie, and the report, which
    // names the exact movie or the episode picked above.
    // The trailer is on YouTube. Copying its link is the viewer's own step:
    // nothing is opened, embedded or played here.
    private func trailer(_ link: URL) -> some View {
        Button {
            UIPasteboard.general.url = link
            deck.library.notice = Notice(text: "Trailer link copied. It opens on YouTube.")
        } label: {
            Label("Copy YouTube trailer link", systemImage: "link")
                .font(.deck(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Palette.dim)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Palette.gutter)
        .accessibilityHint("Copies the link. Nothing opens.")
        .accessibilityValue(link.absoluteString)
        .accessibilityIdentifier("detail-trailer")
    }

    private var footer: some View {
        HStack(spacing: 18) {
            if !film.isSeries {
                let seen = deck.library.watched(selected)
                Button { mark([selected], !seen, words: film.title) } label: {
                    Label(seen ? "Watched" : "Mark as watched", systemImage: seen ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.deck(14, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(seen ? Palette.text : Palette.dim)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(seen ? "Watched. Mark as unwatched" : "Mark as watched")
                .accessibilityIdentifier("detail-watched")
            }
            Button { reporting = ReportSubject(item: selected) } label: {
                Label("Report a problem", systemImage: "exclamationmark.bubble")
                    .font(.deck(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .matchedTransitionSource(id: "report", in: space)
            .accessibilityIdentifier("detail-report")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Palette.gutter)
    }

    // Marks titles watched or not, and says what happened: the mark, or why
    // nothing was marked. A failed save has already said so itself.
    private func mark(_ items: [Selection], _ watched: Bool, words: String) {
        let library = deck.library
        Task {
            switch await library.setWatched(items, watched) {
            case .done:
                library.notice = Notice(text: words + (watched ? " marked as watched." : " marked as unwatched."))
            case .tooMany:
                library.notice = Notice(text: "That is more than \(Library.markLimit) episodes. Mark them in smaller steps.",
                                        error: true)
            case .full:
                library.notice = Notice(text: "Your history is full. Clear some of it to mark more.", error: true)
            case .failed:
                if library.notice?.error != true {
                    library.notice = Notice(text: "Could not save that change. Try again.", error: true)
                }
            }
        }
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

    // Who is in it and who made it. Each name opens what else the index has
    // with that person. Names with no search behind them are plain words.
    private func credit(_ heading: String, _ names: String, role: PersonRoute.Role?) -> some View {
        let people = names.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return VStack(alignment: .leading, spacing: 8) {
            Text(heading)
                .font(.deck(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Palette.text)
                .padding(.horizontal, Palette.gutter)
            if let role {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(people.enumerated()), id: \.offset) { place, name in
                            NavigationLink(value: PersonRoute(name: name, role: role)) {
                                Text(name)
                                    .font(.deck(14, .medium, relativeTo: .subheadline))
                                    .foregroundStyle(Palette.text)
                                    .lineLimit(1)
                                    .padding(.horizontal, 14)
                                    .frame(minHeight: 44)
                                    .background(Palette.raised, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(name)
                            .accessibilityHint("Shows titles with this person")
                            .accessibilityIdentifier("credit-\(role.rawValue)-\(place)")
                        }
                    }
                    .padding(.horizontal, Palette.gutter)
                }
                .scrollIndicators(.hidden)
            } else {
                Text(names)
                    .font(.deck(14, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .padding(.horizontal, Palette.gutter)
            }
        }
    }

    @ViewBuilder private var episodes: some View {
        let listed = (active?.entries ?? []).map { Selection(film, season: season, episode: $0.n) }
        let seen = listed.filter { deck.library.watched($0) }.count
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                SectionTitle(text: "Episodes")
                if seen > 0 {
                    Text("\(seen) of \(listed.count) watched")
                        .font(.deck(12, .medium, relativeTo: .caption))
                        .foregroundStyle(Palette.mute)
                        .accessibilityIdentifier("season-watched")
                }
            }
            Spacer(minLength: 8)
            if !listed.isEmpty {
                let name = active?.label ?? "Season \(season)"
                Menu {
                    Button("Mark season as watched", systemImage: "checkmark.circle") {
                        mark(listed, true, words: name)
                    }
                    .disabled(seen == listed.count)
                    Button("Mark season as unwatched", systemImage: "arrow.uturn.backward") {
                        mark(listed, false, words: name)
                    }
                    .disabled(seen == 0)
                } label: {
                    Image(systemName: "checklist")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Palette.text)
                        .frame(width: 44, height: 44)
                        .background(Palette.raised, in: Circle())
                }
                .accessibilityLabel("Watched episodes in \(name)")
                .accessibilityIdentifier("season-marks")
            }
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
        let seen = deck.library.watched(choice)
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
                        .overlay(alignment: .topTrailing) {
                            if seen {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Palette.onArt, Palette.scrim)
                                    .padding(5)
                                    .accessibilityHidden(true)
                            }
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
            .accessibilityLabel("Play \(choice.label), \(name)" + (seen ? ", watched" : ""))
            .accessibilityIdentifier("episode-\(season)-\(row.n)")
            Menu {
                Button("Play", systemImage: "play.fill") {
                    episode = row.n
                    deck.play(choice)
                }
                Button(seen ? "Mark as unwatched" : "Mark as watched",
                       systemImage: seen ? "arrow.uturn.backward" : "checkmark.circle") {
                    mark([choice], !seen, words: choice.label)
                }
                if row.n > 1, !seen {
                    Button("Mark E1 to E\(row.n) as watched", systemImage: "checkmark.circle.badge.plus") {
                        let earlier = (active?.entries ?? []).filter { $0.n >= 1 && $0.n <= row.n }
                            .map { Selection(film, season: season, episode: $0.n) }
                        mark(earlier, true, words: "E1 to E\(row.n)")
                    }
                }
                Section("Download to") { destinations(choice) }
                Button("Select \(choice.label)", systemImage: "scope") { episode = row.n }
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
