import XCTest
@testable import FilmDeck

final class FilmDeckTests: XCTestCase {
    private let series = Film(imdb: "tt0903747", title: "Breaking Bad", year: 2008, kind: "tv")

    func testBundledCatalogMatchesFilmDeck() throws {
        let catalog = try Catalog.bundled()
        let all = catalog.rows.flatMap(\.movies)
        XCTAssertEqual(catalog.rows.count, 30)
        XCTAssertEqual(catalog.unique(all).count, 381)
        XCTAssertTrue(catalog.excluded.isDisjoint(with: all.map(\.id)))
        XCTAssertTrue(all.allSatisfy { $0.valid && Site.image($0.poster) != nil })
        XCTAssertEqual(Set(catalog.rows.map(\.group)), Set(SectionKind.allCases.map(\.id)))
        for row in catalog.rows {
            XCTAssertFalse(row.movies.isEmpty)
            XCTAssertEqual(row.movies.count, Set(row.movies.map(\.id)).count)
        }
        let results = catalog.results(for: "breaking BAD", including: [series])
        XCTAssertEqual(results.first?.id, series.id)
        XCTAssertEqual(results.filter { $0.id == series.id }.count, 1)
        XCTAssertEqual(results.first?.seasons?.first?.entries.count, 7)
    }

    func testEpisodeIdentityAndSpecialsNeverBecomeMovies() {
        let item = Selection(series, season: 0, episode: 0)
        XCTAssertEqual(item.id, "tt0903747|tv|S0E0")
        XCTAssertEqual(item.url?.absoluteString, Site.base + "/t/tt0903747?s=0&e=0")
        XCTAssertNil(Selection(series, season: -1, episode: 1).url)
        XCTAssertNil(Selection(series, season: 2, episode: 10000).url)
        XCTAssertNil(Selection(Film(imdb: "tt123456?extra", title: "Invalid")).url)
        let movie = Selection(Film(imdb: "tt1375666", title: "Inception"), season: 7, episode: 2)
        XCTAssertEqual(movie.id, "tt1375666|movie")
        XCTAssertEqual(movie.url?.absoluteString, Site.base + "/t/tt1375666")
    }

    func testRemoteResultsHonorTVClassification() throws {
        let data = Data(#"""
        {"d":[
            {"id":"tt0903747","l":"Series","kind":"documentary","qid":"tvSeries","i":{"imageUrl":"https://m.media-amazon.com/cover.jpg"}},
            {"id":"tt1234567","l":"Single","kind":"tv","qid":"tvSpecial","i":{"imageUrl":"https://image.tmdb.org/poster.png"}},
            {"id":"tt1234568","l":"Episode","qid":"tvEpisode","i":{"imageUrl":"https://image.tmdb.org/p.jpg"}},
            {"id":"tt1234569","l":"Bad link","i":{"imageUrl":"https://m.media-amazon.com.bad.invalid/image.jpg"}}
        ]}
        """#.utf8)
        let entries = try JSONDecoder().decode(Suggestions.self, from: data).d.compactMap(\.film)
        XCTAssertEqual(entries.map(\.isSeries), [true, false])
    }

    func testSpecificEpisodeMetadataOverridesCount() throws {
        let data = Data(#"{"imdb":"tt0903747","seasons":[{"n":0,"eps":3,"episodes":[{"n":5,"title":"Short"},{"n":0,"title":"Premiere"}]}]}"#.utf8)
        let info = try JSONDecoder().decode(Details.self, from: data)
        let first = try XCTUnwrap(info.seasons?.first)
        XCTAssertEqual(first.entries.map(\.n), [0, 5])
        XCTAssertEqual(first.entries.first?.title, "Premiere")
        XCTAssertTrue(Season(n: 1, eps: 0).entries.isEmpty)
    }

    @MainActor
    func testGuestSaveLoadResumeAndRemoval() async throws {
        let suite = "FilmDeckTests." + UUID().uuidString
        let storage = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        let library = Library(defaults: storage)
        let data = Data(#"""
        {"watchLater":[],"history":[],"continueWatching":[
            {"imdb":"tt0903747","title":"Breaking Bad","year":2008,"kind":"tv","season":2,"episode":3,"progress":0.25},
            {"imdb":"tt0903747","title":"Breaking Bad","year":"2008","kind":"tv","season":0,"episode":0,"progress":0}
        ]}
        """#.utf8)
        library.storeGuest(try JSONDecoder().decode(LibraryData.self, from: data))
        let choice = library.resume(series)
        XCTAssertEqual(choice.label, "S2 E3")
        XCTAssertEqual(library.progress(choice), 0.25)
        XCTAssertEqual(library.progress(Selection(series, season: 0, episode: 0)), 0)
        await library.toggle(choice)
        let restored = Library(defaults: storage)
        XCTAssertTrue(restored.saved(series))
        XCTAssertEqual(restored.data.watchLater.first?.id, choice.id)
        await restored.toggle(choice)
        XCTAssertFalse(restored.saved(series))
        XCTAssertEqual(restored.data.continueWatching.count, 2)
    }

    func testRemovalSendsExplicitNull() throws {
        let patch = SavedChange(key: series.id, entry: nil)
        let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(patch)) as? [String: Any]
        XCTAssertEqual(payload?["key"] as? String, series.id)
        XCTAssertEqual(payload?["collection"] as? String, "watchLater")
        XCTAssertTrue(payload?["entry"] is NSNull)
    }

    func testNavigationRejectsPopupsAndForeignDocuments() throws {
        let initial = try XCTUnwrap(Selection(series).url)
        XCTAssertTrue(FramePolicy.allows(initial, top: true, initial: initial, firstLoad: true))
        XCTAssertFalse(FramePolicy.allows(initial, top: true, initial: initial, firstLoad: false))
        let provider = try XCTUnwrap(URL(string: "https://cinesrc.st/embed/tv/1/1/1"))
        XCTAssertFalse(FramePolicy.allows(provider, top: true, initial: initial, firstLoad: false))
        XCTAssertTrue(FramePolicy.allows(provider, top: false, initial: initial, firstLoad: false))
        for url in ["javascript:alert(1)", "https://example.org/", "https://cinesrc.st/ads",
                    "https://movies.navideck.xyz.evil.invalid/player", "http://movies.navideck.xyz/player",
                    "https://someone@movies.navideck.xyz/player", "https://movies.navideck.xyz:8443/player",
                    "https://movies.navideck.xyz/api/v1/auth/me"] {
            XCTAssertFalse(FramePolicy.allows(try XCTUnwrap(URL(string: url)), top: false, initial: initial, firstLoad: false))
        }
    }

    func testHLSUsesOnlySameChannelAndProxy() throws {
        let channel = Channel(id: "sports-1", name: "Sports", category: "sports", country: nil,
                              quality: nil, logoUrl: nil, now: nil)
        XCTAssertEqual(channel.route, "/live/sports-1?format=json")
        let url = try XCTUnwrap(URL(string: Site.base + "/hls/example?src=live"))
        XCTAssertEqual(LiveStream(id: channel.id, url: url, live: true, streamFormat: "hls").verified(for: channel), url)
        XCTAssertNil(LiveStream(id: "other", url: url, live: true, streamFormat: "hls").verified(for: channel))
        XCTAssertNil(LiveStream(id: channel.id, url: Site.home, live: true, streamFormat: "hls").verified(for: channel))
    }
}
