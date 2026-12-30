import SwiftUI
import AVFAudio

enum Palette {
    static let canvas = Color(white: 12 / 255)
    static let panel = Color(white: 0.105)
    static let action = Color(red: 229 / 255, green: 9 / 255, blue: 20 / 255)
    static let accent = Color(red: 1, green: 0.32, blue: 0.34)
    static let gutter: CGFloat = 20
    static let corner: CGFloat = 8
}

enum Destination: Identifiable {
    case play(Selection), download(Selection), account, live(Channel)
    var id: String {
        switch self {
        case .play(let item): return "play-" + item.id
        case .download(let item): return "drive-" + item.id
        case .account: return "account"
        case .live(let channel): return "live-" + channel.id
        }
    }
}

@MainActor @Observable
final class Deck {
    let catalog: Catalog
    let titles: [String: Film]
    let library: Library
    var destination: Destination?
    let testing: Bool

    init() {
        #if DEBUG
        testing = ProcessInfo.processInfo.arguments.contains("--ui-test")
        #else
        testing = false
        #endif
        let loaded = (try? Catalog.bundled()) ?? Catalog(excluded: [], rows: [])
        catalog = loaded
        titles = Dictionary(loaded.rows.flatMap(\.movies).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        library = Library(defaults: testing ? nil : .standard)
    }
    func selection(_ record: Record) -> Selection {
        Selection(titles[record.imdb] ?? record.film, season: record.season ?? 1, episode: record.episode ?? 1)
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var phase
    @State private var deck = Deck()

    var body: some View {
        @Bindable var state = deck
        TabView {
            Tab("Home", systemImage: "house.fill") { Root { HomeView() } }
            Tab("Live", systemImage: "tv") { Root { LiveView() } }
            Tab("Library", systemImage: "bookmark.fill") { Root { LibraryView() } }
            Tab("Search", systemImage: "magnifyingglass") { Root { SearchView() } }
        }
        .tint(Palette.accent)
        .fullScreenCover(item: $state.destination, onDismiss: { Task { await deck.library.refresh() } }) { destination in
            switch destination {
            case .live(let channel): LivePlayer(channel: channel)
            default: WebSurface(destination: destination)
            }
        }
        .environment(deck)
        .preferredColorScheme(.dark)
        .task {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            await deck.library.refresh()
        }
        .onChange(of: phase) { _, new in
            if new == .active && deck.destination == nil { Task { await deck.library.refresh() } }
        }
    }
}

private struct Root<Content: View>: View {
    @Environment(Deck.self) private var deck
    @ViewBuilder var content: () -> Content
    var body: some View {
        NavigationStack {
            content()
                .navigationDestination(for: Selection.self) { selection in
                    DetailView(item: selection).id(selection.id)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            deck.destination = .account
                        } label: {
                            Image(systemName: deck.library.account == nil ? "person.crop.circle" : "person.crop.circle.fill")
                        }
                        .accessibilityLabel(deck.library.account?.username ?? "Sign in")
                        .accessibilityIdentifier("account")
                    }
                }
        }
        .tint(.white)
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
                        if url == nil && fallback == nil { placeholder } else { ProgressView().tint(.secondary) }
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
    }
    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "film")
            if !label.isEmpty { Text(label).font(.footnote.bold()).multilineTextAlignment(.center).lineLimit(3) }
        }
        .foregroundStyle(.secondary)
        .padding(8)
    }
}

struct SaveButton: View {
    @Environment(Deck.self) private var deck
    let item: Selection
    var body: some View {
        let saved = deck.library.saved(item.film)
        Button {
            Task { await deck.library.toggle(item) }
        } label: {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(.title3.weight(.semibold))
                .frame(width: 48, height: 48)
                .background(.thinMaterial, in: Circle())
        }
        .foregroundStyle(.white)
        .disabled(deck.library.busy)
        .accessibilityLabel(saved ? "Remove from Saved" : "Save")
        .accessibilityIdentifier("save")
    }
}

struct PlayButton: View {
    @Environment(Deck.self) private var deck
    let item: Selection
    var body: some View {
        let progress = deck.library.progress(item) ?? 0
        let label = (progress > 0 ? "Resume" : "Play") + (item.film.isSeries ? " " + item.label : "")
        Button { deck.destination = .play(item) } label: {
            Label(label, systemImage: "play.fill")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(.white)
                .background(Palette.action, in: Capsule())
        }
        .accessibilityIdentifier("play")
    }
}

struct Poster: View {
    let item: Selection
    var progress: Double?
    var subtitle: String?
    var body: some View {
        NavigationLink(value: item) {
            VStack(alignment: .leading, spacing: 6) {
                Art(url: item.film.artwork(width: 360), fallback: item.film.alternatePoster, label: item.film.title)
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        if let progress {
                            ProgressView(value: min(max(progress, 0), 1))
                                .tint(Palette.action).background(.black.opacity(0.6))
                        }
                    }
                    .clipShape(.rect(cornerRadius: Palette.corner))
                Text(item.film.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.film.title + (subtitle.map { ", " + $0 } ?? ""))
        .accessibilityIdentifier("poster-" + item.film.id)
    }
}

struct FilmGrid: View {
    @Environment(Deck.self) private var deck
    let films: [Film]
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 172), spacing: 12)],
                  alignment: .leading, spacing: 20) {
            ForEach(films) { film in Poster(item: deck.library.resume(film), subtitle: film.year.map(String.init)) }
        }
        .padding(.horizontal, Palette.gutter)
    }
}

struct ShelfView: View {
    @Environment(Deck.self) private var deck
    let title: String
    let items: [Selection]
    var progress = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.bold()).padding(.horizontal, Palette.gutter)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        Poster(item: item, progress: progress ? deck.library.progress(item) : nil,
                               subtitle: progress ? item.label : nil)
                            .frame(width: 126)
                    }
                }
                .padding(.horizontal, Palette.gutter)
            }
            .scrollIndicators(.hidden)
        }
    }
}

struct RetryNotice: View {
    let text: String
    let retry: () -> Void
    var body: some View {
        HStack {
            Text(text).font(.subheadline).foregroundStyle(.secondary)
            Spacer()
            Button("Retry", action: retry).font(.headline).frame(minHeight: 44)
        }
        .padding(.horizontal, Palette.gutter)
    }
}
