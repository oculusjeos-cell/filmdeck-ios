import XCTest

// Every screen and state, answered from fixtures. No network account, no
// real sign-in and no real request to save anything.
final class FilmDeckUITests: DeckCase {

    // MARK: Home, Browse, Search

    func testHomeCategoriesShelvesAndLive() {
        launch()
        let brand = el("wordmark")
        shows(brand, "FilmDeck wordmark")
        XCTAssertGreaterThan(brand.frame.width, 60)
        says("profile", "signed out")
        onlyProfileButton("Home")
        shows(el("feature-play"), "Featured Play")
        // Give remote art a moment to paint. Nothing below depends on it.
        Thread.sleep(forTimeInterval: 2)
        shot("Home")

        // Just Added is its own row under New Releases, so it is scrolled to.
        let all = button("See all Just Added")
        reach(all)
        if all.waitForExistence(timeout: 8) {
            shot("Home rows")
            all.tap()
            shows(app.navigationBars["Just Added"], "Just Added page")
            shot("Shelf page")
            back()
        } else {
            XCTFail("Just Added did not load.")
        }

        press("category-documentaries")
        shows(el("feature-tt9253866"), "Docs feature")
        shot("Home docs")
        press("category-tv")
        shows(el("feature-tt0903747"), "Shows feature")
        shot("Home shows")
        press("category-anime")
        shows(el("feature-tt0245429"), "Anime feature")
        shot("Home anime")

        press("category-live")
        shows(el("channel-court-one"), "Court One")
        shows(saying("Scoreboard"), "Scoreboard")
        shows(saying("Harbor"), "Score card")
        shot("Live")
        press("live-news")
        shows(el("channel-world-desk"), "World Desk")
        leaves(el("channel-court-one"), "Court One under News")
        type("zzz\n", into: "live-search")
        shows(saying("No channels found"), "No channels state")
        shot("Live no channels")
        press(button("Clear search"), "Clear search")
        press("live-all")
        press("channel-court-one")
        says("live-title", "Court One")
        shows(saying("Channel unavailable"), "Channel unavailable state", within: 15)
        shot("Live channel unavailable")
        press("live-close")
        shows(el("channel-court-one"), "Live list after closing")
    }

    func testBrowseGroups() {
        launch()
        tab("Browse")
        let poster = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "poster-")).firstMatch
        shows(poster, "Browse titles")
        Thread.sleep(forTimeInterval: 1.5)
        shot("Browse movies")
        press("group-tv")
        shows(el("poster-tt0903747"), "Breaking Bad in Browse")
        shot("Browse shows")
        press("group-anime")
        shows(poster, "Anime titles")
        shot("Browse anime")
        press("group-documentaries")
        shows(poster, "Documentary titles")
        shot("Browse documentaries")
        press("group-movies")
        shows(poster, "Movie titles")
        app.swipeUp()
        app.swipeUp()
        shows(poster, "More movie titles")
        shot("Browse more")
    }

    func testSearchResultsEmptyAndUnavailable() {
        launch()
        tab("Search")
        shows(saying("Popular Picks"), "Popular Picks")
        shows(el("poster-tt1375666"), "The top of the movie chart in Popular Picks")
        shot("Search start")
        type("Breaking Bad", into: "search-field")
        shows(el("poster-tt0903747"), "Breaking Bad result")
        shot("Search results")
        press("search-clear")
        shows(saying("Popular Picks"), "Popular Picks after clearing")
        type("zzqx", into: "search-field")
        shows(saying("No results for"), "No results state")
        shot("Search no results")
        press("search-clear")
        type("fail", into: "search-field")
        shows(saying("Online search is unavailable."), "Search unavailable state")
        shot("Search unavailable")
        press(button("Retry"), "Retry search")
        shows(saying("Online search is unavailable."), "Search unavailable after retry")
    }

    // MARK: Charts

    func testHomeRowsAreTheServicesChartsInOrder() {
        launch()
        says("home-rows", "thriller=", within: 20)
        let rows = homeRows()
        note("Home rows", words("home-rows"))
        note("Home lists", words("home-lists"))
        XCTAssertEqual(rows.map { $0.id }, ["new", "added", "top", "popular", "rated", "action", "comedy", "horror",
                                        "scifi", "anim", "drama", "thriller"])
        let top = rows.first { $0.id == "top" }?.titles ?? []
        XCTAssertEqual(Array(top.prefix(5)), ["tt1375666", "tt1160419", "tt0816692", "tt1877830", "tt1745960"],
                       "Trending Now is not in the order the service sent.")
        let days = rows.first { $0.id == "new" }?.days ?? []
        XCTAssertEqual(days.count, 12, "New Releases does not carry a release day for each title.")
        XCTAssertEqual(days.first, "2026-12-18")
        XCTAssertEqual(days, days.sorted(by: >), "New Releases is not in release order.")
        says("home-lists", "current")
        let lists = words("home-lists")
        XCTAssertTrue(lists.contains("movies:new held 20 freshness=live basis=release-date"), lists)
        // An entry that is not a title is counted and left out, never shown.
        XCTAssertTrue(lists.contains("movies:rated held 9 freshness=live basis=rating asOf=1798637000000 rejected=1"),
                      lists)
        XCTAssertFalse(el("feed-status").exists, "A notice shows though every chart is current.")

        let newest = button("See all New Releases")
        shows(newest, "See all New Releases")
        shows(saying("Dec 18, 2026"), "The release day under the newest title")
        shot("Home new releases")
        press(newest, "See all New Releases")
        shows(app.navigationBars["New Releases"], "New Releases page")
        shows(saying("Dec 18, 2026"), "The release day on the New Releases page")
        shot("New Releases page")
        back()

        let trending = button("See all Trending Now")
        reach(trending)
        press(trending, "See all Trending Now")
        shows(app.navigationBars["Trending Now"], "Trending Now page")
        // The page reads on past the titles Home already had.
        let later = el("poster-tt32642706")
        reach(later, tries: 16)
        shows(later, "A title from the next page of the chart")
        shot("Trending Now page reading on")
        back()
    }

    func testPullBringsNewChartsAndDropsWhatLeft() {
        launch(["--feeds-shift"])
        says("home-rows", "top=tt1375666", within: 20)
        says("home-rows", "new=tt32333324@2026-12-15")
        shot("Home before pulling")
        pull()
        says("home-rows", "top=tt1160419", within: 20)
        says("home-rows", "new=tt34564059@2026-12-18")
        note("Home rows after pulling", words("home-rows"))
        let top = homeRows().first { $0.id == "top" }?.titles ?? []
        XCTAssertFalse(top.contains("tt1375666"), "A title the chart dropped is still in Trending Now.")
        shows(el("feature-tt1160419"), "The new first title in the feature")
        leaves(el("feature-tt1375666"), "The dropped title in the feature")
        XCTAssertFalse(el("feed-status").exists, "A notice shows though the charts are current.")
        shot("Home after pulling")
    }

    func testChartsBehindAndUnreachedServiceSaySo() {
        launch(["--feeds-stale"])
        says("feed-status", "Charts are behind")
        says("feed-status", "FilmDeck last updated them")
        says("home-lists", "behind")
        shot("Home charts behind")
        tab("Search")
        shows(saying("Popular Picks"), "Popular Picks")
        says("feed-status", "Charts are behind")
        shot("Search charts behind")
        app.terminate()

        // Every list answers once, fails on the pull, and answers again after.
        launch(["--feeds-cut"])
        says("home-rows", "thriller=", within: 20)
        XCTAssertFalse(el("feed-status").exists, "A notice shows before anything went wrong.")
        pull()
        says("feed-status", "Could not reach FilmDeck", within: 20)
        says("feed-status", "Showing titles saved")
        says("home-lists", "saved")
        says("home-rows", "top=tt1375666")
        shows(el("feature-tt1375666"), "The saved feature")
        shot("Home saved copy")
        press("feed-retry")
        leaves(el("feed-status"), "The notice after the service answered", within: 20)
        says("home-lists", "current")
        shot("Home current again")
    }

    func testServiceWithOnlyItsFirstListsShowsNoMadeUpRows() {
        launch(["--feeds-bare"])
        says("home-rows", "thriller=", within: 20)
        let rows = homeRows().map { $0.id }
        XCTAssertEqual(Array(rows.prefix(3)), ["new", "added", "top"])
        XCTAssertFalse(rows.contains("popular") || rows.contains("rated"),
                       "A chart the service does not have was filled in by the app: \(rows)")
        let lists = words("home-lists")
        note("Home lists", lists)
        XCTAssertTrue(lists.hasPrefix("current"), lists)
        XCTAssertTrue(lists.contains("movies:popular absent") && lists.contains("movies:rated absent"), lists)
        XCTAssertTrue(lists.contains("movies:top held 20 freshness=none basis=none asOf=none"), lists)
        XCTAssertFalse(el("feed-status").exists, "A notice shows though the service answered.")
        shot("Home first lists only")
        press("category-documentaries")
        says("home-lists", "documentaries held", within: 20)
        XCTAssertFalse(homeRows().contains { $0.id == "top" }, "Docs shows a chart the service does not have.")
        shows(el("feature-play"), "Docs feature")
        shot("Docs without a chart")
    }

    // MARK: What Home features

    // The feature leaves room for the first row of posters under it.
    func testHomeFeatureIsShortAndTheFirstRowShows() {
        launch()
        let screen = app.windows.firstMatch.frame
        let play = el("feature-play")
        let info = el("feature-info")
        let poster = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "poster-")).firstMatch
        shows(poster, "The first row under the feature")
        Thread.sleep(forTimeInterval: 2)
        note("Home feature", "Play \(play.frame), first poster \(poster.frame), screen \(screen.size).")
        XCTAssertLessThan(play.frame.maxY, screen.height * 0.62, "The feature takes too much of the screen.")
        XCTAssertLessThan(poster.frame.minY, screen.height * 0.72, "The first row of posters starts too low.")
        XCTAssertTrue(play.isHittable && info.isHittable, "The feature's controls are out of reach.")
        XCTAssertGreaterThanOrEqual(play.frame.height, 44, "Play is too small to press.")
        XCTAssertGreaterThanOrEqual(info.frame.height, 44, "More info is too small to press.")
        shows(el("feature-tt1375666"), "The featured title")
        says("feature-pager", "Featured title 1 of 6")
        shot("Home feature")
    }

    // With no history the feature is the head of the chart. A library with
    // history gets titles like what it holds and none it already has, and
    // another profile gets its own the moment it is showing.
    func testHomeFeaturesTitlesForWhoIsWatching() {
        launch()
        says("home-rows", "thriller=", within: 20)
        let chart = featured()
        note("Featured with no history", chart.joined(separator: ","))
        XCTAssertEqual(chart.count, 6)
        XCTAssertEqual(Array(chart.prefix(5)), ["tt1375666", "tt1160419", "tt0816692", "tt1877830", "tt1745960"],
                       "With no history the feature is not the head of the chart.")
        app.terminate()

        launch(["--seed-library"])
        says("home-rows", "thriller=", within: 20)
        XCTAssertTrue(wait(10) { self.featured().count == 6 }, "Home features \(featured().count) titles.")
        let mine = featured()
        note("Featured for the history on the phone", mine.joined(separator: ","))
        XCTAssertEqual(Set(mine).count, mine.count, "A title is featured twice.")
        let held = ["tt1375666", "tt0903747", "tt0816692", "tt1160419", "tt0245429"]
        XCTAssertTrue(Set(mine).isDisjoint(with: held), "A title the library already holds is featured: \(mine)")
        XCTAssertNotEqual(mine, chart, "History changed nothing about the feature.")
        if let first = mine.first { shows(el("feature-" + first), "The first featured title") }
        Thread.sleep(forTimeInterval: 2)
        shot("Home for a library with history")

        signIn()
        shows(el("guest-keep"), "Guest history offer")
        press("guest-keep")
        leaves(el("guest-keep"), "Guest history offer")
        press("profile-done")
        leaves(el("account-name"), "Account sheet")
        says("profile", "Profile, mara")
        let changed = wait(15) {
            let now = self.featured()
            return now.count == 6 && now != mine
        }
        let theirs = featured()
        note("Featured for the account", theirs.joined(separator: ","))
        XCTAssertTrue(changed, "The feature did not change with the profile.")
        XCTAssertTrue(Set(theirs).isDisjoint(with: ["tt1877830", "tt15398776", "tt0816692", "tt0944947"]),
                      "A title the account already holds is featured: \(theirs)")
        if let first = theirs.first { shows(el("feature-" + first), "The account's first featured title") }
        Thread.sleep(forTimeInterval: 2)
        shot("Home after switching profile")
    }

    // MARK: Continue Watching

    // A card opens the title's page and never the player. The page says where
    // the title stands and takes it out of Continue Watching, every episode
    // of a show with it. History and Saved stay, and watching again brings it back.
    func testContinueWatchingOpensTheTitleAndCanBeCleared() {
        launch(["--seed-library"])
        let show = el("continue-tt0903747")
        reach(show)
        shows(show, "Breaking Bad in Continue Watching")
        says("continue-tt0903747", "S2 E3")
        press(show, "Breaking Bad card")
        says("detail-title", "Breaking Bad")
        XCTAssertFalse(el("player-title").exists, "The card started the player by itself.")
        says("play", "Resume S2 E3")
        says("continue-status", "Continue Watching")
        says("continue-status", "S2 E3")
        says("continue-remove", "Remove from Continue Watching")
        XCTAssertGreaterThanOrEqual(el("continue-remove").frame.height, 44, "Remove is too small to press.")
        Thread.sleep(forTimeInterval: 1.5)
        shot("Details from Continue Watching")

        press("continue-remove")
        leaves(el("continue-remove"), "Remove control")
        shows(saying("Removed Breaking Bad"), "Removal words")
        says("play", "Play S2 E3")
        shot("Details after leaving Continue Watching")
        press("undo")
        shows(el("continue-remove"), "Remove control after Undo")
        says("play", "Resume S2 E3")
        press("continue-remove")
        leaves(el("continue-remove"), "Remove control the second time")
        back()

        leaves(el("continue-tt0903747"), "The Breaking Bad card")
        shows(el("continue-tt1375666"), "Inception still in Continue Watching")
        tab("My Stuff")
        press("stuff-watching")
        shows(el("library-tt1375666"), "Inception in Continue")
        XCTAssertFalse(el("library-tt0903747").exists, "The show is still in Continue.")
        press("stuff-history")
        shows(el("library-tt0816692"), "History")
        shot("History after leaving Continue Watching")

        // Watching it again puts it back.
        tab("Search")
        type("Breaking Bad", into: "search-field")
        press("poster-tt0903747")
        says("detail-title", "Breaking Bad")
        XCTAssertFalse(el("continue-remove").exists, "The title came back by itself.")
        press("play")
        says("player-state", "simulated playing")
        let start = playerSeconds
        XCTAssertTrue(wait(20) { self.playerSeconds >= start + 8 }, "The clock reached \(playerSeconds) seconds from \(start).")
        press("player-close")
        shows(el("continue-remove"), "Continue Watching after watching again")
        says("play", "Resume")

        // A movie leaves the same way.
        tab("Home")
        press("continue-tt1375666")
        says("detail-title", "Inception")
        says("play", "Resume")
        press("continue-remove")
        leaves(el("continue-remove"), "Remove control for the movie")
        XCTAssertTrue(wait(6) { self.words("play") == "Play" }, "The movie still reads \"\(words("play"))\".")
        back()
        leaves(el("continue-tt1375666"), "The Inception card")
    }

    // Where a finger can land on a Continue Watching card: the picture takes
    // about the top three quarters, the progress line is its foot, and the
    // title and caption sit under it.
    private static let cardSpots: [(name: String, x: CGFloat, y: CGFloat)] = [
        ("the middle of the picture", 0.5, 0.38), ("the top left of the picture", 0.05, 0.04),
        ("the top right of the picture", 0.95, 0.04), ("the bottom right of the picture", 0.94, 0.7),
        ("the foot of the picture", 0.5, 0.772), ("the title", 0.12, 0.855), ("right of the title", 0.93, 0.855),
        ("between the title and the caption", 0.5, 0.905), ("the caption", 0.12, 0.955),
        ("right of the caption", 0.93, 0.955)
    ]

    // The line under Home's header and tab chips. Above it a tap is not on the page.
    private var homeCeiling: CGFloat {
        let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "category-")).firstMatch
        return (chip.exists ? chip.frame.maxY : 160) + 8
    }

    // Brings a card of the Continue Watching row whole onto the screen, by a
    // drag along its row and a drag of the page when it needs one.
    private func bringCardIntoReach(_ id: String) {
        let card = el(id)
        let screen = app.windows.firstMatch.frame
        var tries = 3
        while tries > 0, card.exists {
            let frame = card.frame
            let y = min(max(frame.midY, homeCeiling + 20), reachFloor - 20)
            if frame.maxX > screen.maxX - 8 {
                let far = min(frame.maxX - screen.maxX + 40, screen.width * 0.7)
                dragScreen(from: CGPoint(x: screen.maxX - 24, y: y), to: CGPoint(x: screen.maxX - 24 - far, y: y))
            } else if frame.minX < 8 {
                let far = min(8 - frame.minX + 32, screen.width * 0.7)
                dragScreen(from: CGPoint(x: 24, y: y), to: CGPoint(x: 24 + far, y: y))
            } else if frame.maxY > reachFloor {
                let far = min(frame.maxY - reachFloor + 24, 260)
                dragScreen(from: CGPoint(x: 10, y: reachFloor - 40), to: CGPoint(x: 10, y: reachFloor - 40 - far))
            } else {
                return
            }
            tries -= 1
        }
    }

    // Home with a seeded library, its pictures loaded, and the Continue
    // Watching row in reach.
    private func homeWithContinueCards() {
        launch(["--seed-library"])
        shows(el("continue-tt1375666"), "Inception in Continue Watching")
        // Give the pictures time to load: a filled picture is larger than its frame.
        Thread.sleep(forTimeInterval: 4)
    }

    // The exact repro on the phone: Home, then a finger on a Continue Watching
    // card. Every tap in these tests is a point of the screen, on the
    // picture, the progress line, the words and the gaps between them, with
    // the art loaded. Each has to open the title's page, never the player.
    func testContinueMovieCardOpensTheTitleWhereverItIsTapped() {
        homeWithContinueCards()
        let movie = "continue-tt1375666"
        bringCardIntoReach(movie)
        let cards = "Movie card \(el(movie).frame), show card \(el("continue-tt0903747").frame)."
        let page = "Page from \(homeCeiling) to \(reachFloor), screen \(app.windows.firstMatch.frame.size)."
        note("Home layout", cards + " Featured Play \(el("feature-play").frame). " + page)
        shot("Continue Watching on Home with pictures loaded")
        // Featured Play is the one control on Home that plays. It ends above the row.
        XCTAssertLessThan(el("feature-play").frame.maxY, el(movie).frame.minY - 8,
                          "Featured Play reaches into the Continue Watching row.")
        XCTAssertLessThan(el("feature-info").frame.maxY, el(movie).frame.minY - 8,
                          "More info reaches into the Continue Watching row.")
        let count = spotsOpenDetails(movie, title: "Inception", spots: Self.cardSpots, below: homeCeiling) {
            self.bringCardIntoReach(movie)
        }
        XCTAssertGreaterThanOrEqual(count, 8, "Too few spots of the movie card were in reach to be tapped.")
    }

    // The show is further along the row, so the row is moved first.
    func testContinueShowCardOpensTheTitleWhereverItIsTapped() {
        homeWithContinueCards()
        let show = "continue-tt0903747"
        bringCardIntoReach(show)
        note("Home layout along the row", "Show card \(el(show).frame), movie card \(el("continue-tt1375666").frame).")
        shot("Continue Watching row moved along to the show")
        let count = spotsOpenDetails(show, title: "Breaking Bad", spots: Self.cardSpots, below: homeCeiling) {
            self.bringCardIntoReach(show)
        }
        XCTAssertGreaterThanOrEqual(count, 8, "Too few spots of the show card were in reach to be tapped.")
    }

    // After the page has scrolled, with the tab bar small.
    func testContinueCardsOpenTheTitleAfterThePageScrolls() {
        homeWithContinueCards()
        let movie = "continue-tt1375666"
        let show = "continue-tt0903747"
        let screen = app.windows.firstMatch.frame
        dragScreen(from: CGPoint(x: 10, y: screen.height * 0.62), to: CGPoint(x: 10, y: screen.height * 0.62 - 110))
        note("Home layout after scrolling", "Movie card \(el(movie).frame), tab bar \(app.tabBars.firstMatch.frame).")
        shot("Continue Watching after the page scrolled")
        let spots = [Self.cardSpots[0], Self.cardSpots[4], Self.cardSpots[6], Self.cardSpots[8]]
        var count = spotsOpenDetails(movie, title: "Inception", spots: spots, below: homeCeiling)
        XCTAssertGreaterThanOrEqual(count, 3, "Too few spots of the movie card were in reach after scrolling.")
        bringCardIntoReach(show)
        count = spotsOpenDetails(show, title: "Breaking Bad", spots: spots, below: homeCeiling) {
            self.bringCardIntoReach(show)
        }
        XCTAssertGreaterThanOrEqual(count, 3, "Too few spots of the show card were in reach after scrolling.")
    }

    // A tap on a card's picture, by screen position, and what the page then
    // gives: the episode it stopped on, Download, any other episode, the
    // show's information, and the player only from a control on the page.
    func testContinueShowCardLeadsToItsPageAndPlaysOnlyWhenAsked() {
        homeWithContinueCards()
        let show = "continue-tt0903747"
        bringCardIntoReach(show)
        var frame = el(show).frame
        tapScreen(CGPoint(x: frame.minX + frame.width * 0.5, y: frame.minY + frame.height * 0.3))
        says("detail-title", "Breaking Bad")
        XCTAssertFalse(el("player-state").exists, "The card started the player by itself.")
        says("play", "Resume S2 E3")
        says("continue-status", "S2 E3")
        shows(el("download"), "Download")
        shows(el("save"), "Save")
        shows(el("continue-remove"), "Remove from Continue Watching")
        Thread.sleep(forTimeInterval: 1.5)
        shot("Show page opened from its Continue Watching card")

        // Another episode is chosen first, and nothing plays until it is pressed.
        let other = el("episode-more-2-4")
        reach(other)
        shows(other, "Episode 4 of season 2")
        press("episode-more-2-4")
        press(button("Select S2 E4"), "Select S2 E4")
        says("play", "S2 E4")
        XCTAssertFalse(el("player-state").exists, "Choosing an episode started the player.")
        shot("Another episode chosen before playing")
        reach(el("episode-2-4"))
        press("episode-2-4")
        says("player-title", "Breaking Bad \u{00B7} S2 E4")
        says("player-state", "simulated playing")
        press("player-close")
        leaves(el("player-state"), "The player")
        shows(el("episode-2-4"), "The episode list after the player")

        // The show's information is under its episodes.
        let cast = saying("Bryan Cranston")
        reach(cast, tries: 14)
        shows(cast, "Cast")
        shot("Show information under the episodes")
        back()

        // Closed and opened again, it is still the page and not the player.
        shows(el(show), "The show card after the player")
        bringCardIntoReach(show)
        frame = el(show).frame
        tapScreen(CGPoint(x: frame.minX + frame.width * 0.5, y: frame.minY + frame.height * 0.86))
        says("detail-title", "Breaking Bad")
        XCTAssertFalse(el("player-state").waitForExistence(timeout: 1), "The card started the player after the player had been used.")
    }

    // The movie: its page from a tap on the picture, then Resume at the exact
    // spot, only when asked. Holding a card offers nothing that plays.
    func testContinueMovieCardLeadsToItsPageAndResumesOnlyWhenAsked() {
        homeWithContinueCards()
        let movie = "continue-tt1375666"
        bringCardIntoReach(movie)
        let frame = el(movie).frame
        tapScreen(CGPoint(x: frame.minX + frame.width * 0.5, y: frame.minY + frame.height * 0.3))
        says("detail-title", "Inception")
        XCTAssertFalse(el("player-state").exists, "The card started the player by itself.")
        XCTAssertTrue(wait(6) { self.words("play") == "Resume" }, "The movie's button reads \"\(words("play"))\".")
        shows(el("download"), "Download")
        shows(el("continue-remove"), "Remove from Continue Watching")
        shows(saying("Leonardo DiCaprio"), "Cast")
        shot("Movie page opened from its Continue Watching card")
        press("play")
        says("player-title", "Inception")
        says("player-state", "simulated playing")
        // The seeded guest left Inception at 51:48.
        let start = playerSeconds
        XCTAssertTrue((3_108...3_180).contains(start), "Resumed at \(start) seconds.")
        press("player-close")
        says("detail-title", "Inception")
        back()

        shows(el(movie), "The movie card at the end")
        bringCardIntoReach(movie)
        el(movie).press(forDuration: 1.3)
        let out = button("Remove from Continue Watching")
        let offered = out.waitForExistence(timeout: 5)
        note("Held card", "Menu showed \(offered).")
        XCTAssertFalse(app.buttons["Resume"].exists, "Holding a card still offers to play it straight away.")
        XCTAssertFalse(el("player-state").exists, "Holding a card started the player.")
        if offered { shot("Held Continue Watching card") }
    }

    // MARK: Continue in My Stuff

    private static let rowSpots: [(name: String, x: CGFloat, y: CGFloat)] = [
        ("the picture", 0.08, 0.5), ("the title", 0.38, 0.3), ("the caption", 0.38, 0.55),
        ("the empty middle", 0.7, 0.5), ("just before the chevron", 0.86, 0.5), ("the chevron", 0.955, 0.5),
        ("the very end of the row", 0.99, 0.5), ("the top right corner", 0.97, 0.06),
        ("the bottom right corner", 0.97, 0.94), ("the bottom left corner", 0.02, 0.95)
    ]

    private func continueList() {
        launch(["--seed-library"])
        tab("My Stuff")
        press("stuff-watching")
        shows(el("library-tt1375666"), "Inception in Continue")
        shows(el("library-tt0903747"), "Breaking Bad in Continue")
        Thread.sleep(forTimeInterval: 2.5)
    }

    // My Stuff, Continue: the whole row is one way into the title's page,
    // out to the chevron at its end, with More its own control beside it.
    func testLibraryContinueShowRowOpensTheTitleWhereverItIsTapped() {
        continueList()
        let show = "library-tt0903747"
        for id in ["tt1375666", "tt0903747"] {
            XCTAssertFalse(el("library-play-" + id).exists, "The Continue list still has a Play for \(id).")
            shows(el("library-more-" + id), "More for " + id)
        }
        let more = el("library-more-tt0903747").frame
        let row = el(show).frame
        note("Continue rows", "Show row \(row), its More \(more), movie row \(el("library-tt1375666").frame).")
        XCTAssertGreaterThanOrEqual(row.height, 88, "The row is not a generous target.")
        XCTAssertLessThanOrEqual(row.maxX, more.minX + 1, "The row and More overlap.")
        XCTAssertLessThan(more.minX - row.maxX, 6, "There is dead space between the row and More.")
        shot("Continue list with one way in per row")
        let count = spotsOpenDetails(show, title: "Breaking Bad", spots: Self.rowSpots,
                                     below: el("stuff-watching").frame.maxY + 8)
        XCTAssertGreaterThanOrEqual(count, 9, "Too few spots of the show's row were in reach to be tapped.")
    }

    func testLibraryContinueMovieRowOpensTheTitleWhereverItIsTapped() {
        continueList()
        let count = spotsOpenDetails("library-tt1375666", title: "Inception", spots: Self.rowSpots,
                                     below: el("stuff-watching").frame.maxY + 8)
        XCTAssertGreaterThanOrEqual(count, 9, "Too few spots of the movie's row were in reach to be tapped.")
    }

    // The page from the end of a row: the exact episode, and Resume only when
    // asked. More still removes, and Saved and History keep their Play.
    func testLibraryContinueRowLeadsToItsPageAndKeepsMoreApart() {
        continueList()
        let show = "library-tt0903747"
        let frame = el(show).frame
        tapScreen(CGPoint(x: frame.maxX - 14, y: frame.midY))
        says("detail-title", "Breaking Bad")
        XCTAssertFalse(el("player-state").exists, "The end of the row started the player.")
        says("play", "Resume S2 E3")
        shows(el("download"), "Download")
        shot("Show page opened from the end of its Continue row")
        press("play")
        says("player-title", "Breaking Bad \u{00B7} S2 E3")
        says("player-state", "simulated playing")
        press("player-close")
        says("detail-title", "Breaking Bad")
        back()

        // More is still its own control and still removes.
        press("library-more-tt0903747")
        let remove = button("Remove from Continue")
        shows(remove, "Remove from Continue")
        XCTAssertFalse(el("detail-title").exists, "More opened the title's page.")
        remove.tap()
        leaves(el(show), "Breaking Bad in Continue")
        press("undo")
        shows(el(show), "Breaking Bad after Undo")

        // Saved and History are not Continue: their Play stays.
        press("stuff-saved")
        shows(el("library-play-tt1160419"), "Play in Saved")
        press("stuff-history")
        shows(el("library-play-tt0816692"), "Play in History")
        press("library-play-tt0816692")
        says("player-title", "Interstellar")
        says("player-state", "simulated playing")
        press("player-close")
    }

    // MARK: Details

    func testMovieDetailsSaveAndDownloadChoices() {
        launch()
        press("feature-tt1375666")
        says("detail-title", "Inception")
        says("play", "Play")
        shows(saying("Leonardo DiCaprio"), "Cast")
        press("save")
        says("save", "Remove from Saved")
        Thread.sleep(forTimeInterval: 1.5)
        shot("Movie details")

        // One Download button opens the two places a title can be kept.
        XCTAssertEqual(words("download"), "Download")
        press("download")
        let device = choice("This Device")
        let cloud = choice("Google Drive")
        shows(device, "This Device choice")
        shows(cloud, "Google Drive choice")
        let offered = app.buttons.allElementsBoundByIndex.map(\.label).filter {
            $0.contains("This Device") || $0.contains("Google Drive") || $0.contains("offline") || $0.contains("internet")
        }
        note("Download menu", offered.joined(separator: " | "))
        Thread.sleep(forTimeInterval: 0.8)
        shot("Download menu")

        // This title is not in Google Drive yet, so This Device says what it
        // needs first. Nothing is asked of the Drive until the viewer agrees.
        device.tap()
        let agree = app.alerts.buttons["Save to Google Drive"]
        shows(agree, "Google Drive first question")
        shows(app.alerts.staticTexts["Save to Google Drive first?"], "The question")
        shows(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Inception is not in Google Drive yet")).firstMatch,
              "The exact title in the question")
        shot("Download needs Google Drive first")
        app.alerts.buttons["Cancel"].tap()
        leaves(agree, "Google Drive first question")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(words("download"), "Download")
        XCTAssertFalse(el("drive-status").exists, "Google Drive was asked for a copy without the viewer agreeing.")
        XCTAssertFalse(el("device-status").exists, "A download started with nothing to download.")

        press("download")
        press(device, "This Device choice")
        press(agree, "Save to Google Drive")
        shows(saying("Saving Inception to Drive."), "Drive request notice")
        says("drive-status", "Queued")
        says("download", "Requested")
        shows(el("drive-cancel-tt1375666"), "Cancel request")
        shot("Movie requested")

        // The menu now offers to stop the request, and the row under it still does too.
        press("download")
        let stop = choice("Cancel Google Drive")
        shows(stop, "Cancel Google Drive choice")
        shows(device, "This Device choice while a request waits")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Download menu while requested")
        stop.tap()
        shows(saying("Request cancelled."), "Cancel notice")
        leaves(el("drive-status"), "Drive status")
        XCTAssertTrue(wait(8) { self.words("download") == "Download" }, "The button still reads \"\(words("download"))\".")

        // Google Drive asks for the cloud copy directly.
        press("download")
        press(cloud, "Google Drive choice")
        says("drive-status", "Queued")
        says("download", "Requested")
        press("drive-cancel-tt1375666")
        leaves(el("drive-status"), "Drive status after cancelling")

        tab("My Stuff")
        shows(el("library-tt1375666"), "Inception in Saved")
        says("stuff-scope", "On this iPhone")
        shot("Saved after saving")
    }

    func testEpisodesSeasonsAndEpisodePlayerOffline() {
        launch()
        press("category-tv")
        press("feature-tt0903747")
        says("detail-title", "Breaking Bad")
        shows(saying("Bryan Cranston"), "Cast")
        press("season-menu")
        shows(button("Season 2"), "Season choices")
        shot("Season menu")
        button("Season 2").tap()
        shows(el("episode-2-1"), "Season 2 episodes")
        says("play", "S2 E1")
        reach(el("episode-2-3"))
        shows(saying("Bit by a Dead Bee"), "Episode name")
        shot("Episodes")

        press("episode-more-2-3")
        press(button("Select S2 E3"), "Select episode")
        says("play", "S2 E3")
        reach(el("episode-more-2-3"))
        press("episode-more-2-3")
        // Each episode has the same two places to keep it.
        shows(choice("This Device"), "This Device for the episode")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Episode download choices")
        press(choice("Google Drive"), "Google Drive for the episode")
        shows(saying("Saving Breaking Bad \u{00B7} S2 E3 to Drive."), "Episode request notice")

        reach(el("episode-2-3"))
        press("episode-2-3")
        says("player-title", "Breaking Bad \u{00B7} S2 E3")
        says("player-state", "simulated playing")
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing in the player.")
        shot("Episode player")
        press("player-close")
        says("detail-title", "Breaking Bad")
    }

    // MARK: Player

    func testPlayerControlsCaptionsResumeAndRotation() {
        launch(["--seed-library"])
        let card = el("continue-tt1375666")
        reach(card)
        shows(card, "Continue Watching card")
        Thread.sleep(forTimeInterval: 1.5)
        shot("Home with Continue Watching")
        card.tap()

        // The card opens the title's page. Resume there picks up the exact spot.
        says("detail-title", "Inception")
        XCTAssertFalse(el("player-title").exists, "The card started the player by itself.")
        says("play", "Resume")
        says("continue-status", "Continue Watching")
        press("play")
        says("player-title", "Inception")
        says("player-state", "simulated playing")
        // The seeded guest left Inception at 51:48.
        let start = playerSeconds
        XCTAssertTrue((3_108...3_180).contains(start), "Resumed at \(start) seconds.")
        XCTAssertTrue(wait(6) { self.playerSeconds > start }, "The clock is not moving.")
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing in the player.")
        shot("Player portrait")

        press("player-toggle")
        says("player-state", "simulated paused")
        says("player-toggle", "Play")
        let paused = playerSeconds
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(playerSeconds, paused, "The clock moved while paused.")
        press("player-forward")
        XCTAssertTrue(wait(4) { self.playerSeconds == paused + 10 }, "Forward did not move 10 seconds.")
        press("player-back")
        press("player-back")
        XCTAssertTrue(wait(4) { self.playerSeconds == paused - 10 }, "Back did not move 10 seconds.")

        says("player-mute", "Mute")
        press("player-mute")
        says("player-mute", "Turn sound on")
        press("player-mute")
        says("player-mute", "Mute")

        press("player-captions")
        press(button("English"), "English subtitles")
        says("player-caption", "dream a little bigger")
        shot("Player subtitles")
        press("player-captions")
        press(button("Off"), "Subtitles off")
        leaves(el("player-caption"), "Subtitle line")

        shows(el("player-scrubber"), "Scrubber")
        // Three quarters of 2:28:00 is 1:51:00, or 6,660 seconds.
        let landing = 5_800...7_500
        let method = scrub(to: 0.75, landing: landing)
        note("Scrubber", "Moved by \(method) to \(playerSeconds) seconds.")
        if !landing.contains(playerSeconds) { shot("Scrubber did not move") }
        XCTAssertTrue(landing.contains(playerSeconds), "Scrubbing landed at \(playerSeconds) seconds, not near 6,660.")
        says("player-state", "simulated paused")
        shot("Player after scrubbing")

        press("player-toggle")
        says("player-state", "simulated playing")
        rotate(.landscapeLeft)
        says("player-title", "Inception")
        shot("Player landscape")
        rotate(.portrait)
        shot("Player portrait after rotating")
        press("player-close")
        says("detail-title", "Inception")
        back()
        shows(el("feature-play"), "Home after closing")

        // The Continue list has no Play of its own: a row opens the title's
        // page, and Resume there plays the exact episode.
        tab("My Stuff")
        press("stuff-watching")
        shows(el("library-tt0903747"), "Breaking Bad in the Continue list")
        XCTAssertFalse(el("library-play-tt0903747").exists, "The Continue list still starts the player from a row.")
        press("library-tt0903747")
        says("detail-title", "Breaking Bad")
        XCTAssertFalse(el("player-title").exists, "The row started the player by itself.")
        says("play", "Resume S2 E3")
        press("play")
        says("player-title", "Breaking Bad \u{00B7} S2 E3")
        says("player-state", "simulated playing")
        press("player-close")
        says("detail-title", "Breaking Bad")
        back()
        shows(el("library-tt0903747"), "Continue list after closing")
    }

    // The centre control keeps its size, and every press of it reaches the
    // player: twelve presses, twelve changes, none lost.
    func testEveryPressOfPlayAndPauseCounts() {
        launch()
        press("feature-play")
        says("player-title", "Inception")
        says("player-state", "simulated playing")
        let control = el("player-toggle").frame.size
        note("Play and pause control", "\(control.width) by \(control.height) points.")
        XCTAssertEqual(control.width, 84, accuracy: 1, "The centre control changed width.")
        XCTAssertEqual(control.height, 84, accuracy: 1, "The centre control changed height.")
        XCTAssertEqual(words("player-presses"), "0")
        for turn in 1...12 {
            press("player-toggle")
            let want = turn % 2 == 1 ? "simulated paused" : "simulated playing"
            let took = wait(6) { self.playerState == want }
            let counted = words("player-presses")
            if !took {
                shot("Press \(turn) was lost")
                XCTFail("Press \(turn) left the player at \"\(playerState)\". Presses the player received: \(counted).")
                return
            }
            XCTAssertEqual(counted, String(turn), "The player counted a different number of presses.")
        }
        says("player-toggle", "Pause")
        shot("Player after twelve presses")
        press("player-close")
        shows(el("feature-play"), "Home after closing")
    }

    // MARK: Outside source recovery

    // Opens the featured film on a scripted outside source. Each load of the
    // source follows the next word of the script, and later loads play.
    private func openOutside(_ script: String) {
        launch(["--player-outside=" + script])
        press("feature-play")
        says("player-title", "Inception")
    }

    // Broken, broken, working: the player gets there with no one touching it.
    func testOutsideSourceRecoversWithoutTheViewer() {
        openOutside("stuck,stuck,plays")
        var seen: [String] = []
        let played = wait(40) {
            let now = self.playerState
            if now != seen.last { seen.append(now) }
            return now == "web playing"
        }
        note("Recovery states", seen.joined(separator: " > ") + " | loads: " + words("player-attempts"))
        if !played { shot("Outside source did not recover") }
        XCTAssertTrue(played, "The player did not recover by itself: \(playerState)")
        XCTAssertFalse(seen.contains { $0.contains(" failed ") }, "The failure screen showed during recovery.")
        XCTAssertEqual(words("player-attempts"), "auto remote no-progress > aurora remote no-progress > aurora=aurora")
        XCTAssertFalse(el("player-error").exists, "A failure is showing over a playing picture.")
        let first = playerSeconds
        XCTAssertTrue(wait(8) { self.playerSeconds > first }, "The clock is not moving after recovery.")
        // Both files are open for this title, so the server pick is offered.
        XCTAssertEqual(words("player-sources"), "open")
        shows(el("player-server"), "Server pick")
        shot("Outside source recovered")

        // The recovered picture answers the same controls.
        press("player-toggle")
        says("player-state", "web paused")
        let held = playerSeconds
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(playerSeconds, held, "The clock moved while paused.")
        press("player-toggle")
        says("player-state", "web playing")
        XCTAssertEqual(words("player-attempts"), "auto remote no-progress > aurora remote no-progress > aurora=aurora",
                       "Pause and play started another load.")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
    }

    // Every load fails: the failure shows once and stays, and Other server
    // asks for the file that was not the last one tried.
    func testOutsideSourceEndsWithTheViewersChoice() {
        openOutside("stuck,stuck,stuck,plays")
        says("player-state", "web failed remote no-progress", within: 40)
        let loads = "auto remote no-progress > aurora remote no-progress > aurora remote no-progress"
        XCTAssertEqual(words("player-attempts"), loads)
        says("player-error", "This source stopped responding.")
        shows(el("player-retry"), "Try again")
        shows(el("player-other-server"), "Other server")
        shows(el("player-report"), "Report a problem")
        shot("Outside source gave up")
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(words("player-attempts"), loads, "The player loaded again after giving up.")
        says("player-state", "web failed remote no-progress")

        press("player-other-server")
        says("player-state", "web playing", within: 20)
        XCTAssertEqual(words("player-attempts"), loads + " > picked auto=nebula")
        let first = playerSeconds
        XCTAssertTrue(wait(8) { self.playerSeconds > first }, "The clock is not moving on the other server.")
        shot("Outside source after Other server")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
    }

    // A picture that stops moving is replaced from the same spot.
    func testStalledOutsideSourceMovesOnFromTheSameSpot() {
        openOutside("stalls,plays")
        says("player-state", "web playing", within: 20)
        let moved = wait(40) { self.words("player-attempts") == "auto=nebula remote stalled > aurora=aurora" }
        note("Stall recovery", words("player-attempts") + " | " + playerState)
        if !moved { shot("Stall was not recovered") }
        XCTAssertTrue(moved, "The stalled picture was not replaced: \(words("player-attempts"))")
        says("player-state", "web playing", within: 20)
        let after = playerSeconds
        XCTAssertGreaterThanOrEqual(after, 6, "The picture did not keep its spot.")
        XCTAssertTrue(wait(8) { self.playerSeconds > after }, "The clock is not moving after the stall.")
        shot("Outside source after a stall")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
    }

    // Once the viewer has paused, or FilmDeck has ruled a file out, nothing
    // loads again by itself.
    func testPausedOrRuledOutSourceIsLeftAlone() {
        openOutside("wilts")
        says("player-state", "web playing", within: 20)
        press("player-toggle")
        says("player-state", "web failed remote stalled", within: 15)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(words("player-attempts"), "auto=nebula remote stalled", "A paused picture was loaded again.")
        shot("Paused source failed and stayed")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
        app.terminate()

        openOutside("dub")
        says("player-state", "web failed remote wrong-language", within: 15)
        says("player-error", "This source has the wrong language.")
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(words("player-attempts"), "auto=nebula remote wrong-language",
                       "A file ruled out for its language was loaded again.")
        shot("Wrong language is final")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
    }

    // MARK: A title FilmDeck plays from one server

    // Opens the featured film on a scripted outside source whose page says,
    // in FilmDeck's own headers, that Aurora is ruled out and Nebula is used.
    private func openOneServer(_ script: String) {
        launch(["--player-outside=" + script, "--player-excluded=aurora", "--player-preferred=nebula"])
        press("feature-play")
        says("player-title", "Inception")
    }

    // The one allowed file fails once: the player loads it fresh, never asks
    // for the other file, and offers no server pick. A page that moves to the
    // ruled out file by itself is cut off and replaced the same way.
    func testTitleWithOneServerRecoversOnThatServer() {
        openOneServer("stuck,plays")
        var seen: [String] = []
        let played = wait(40) {
            let now = self.playerState
            if now != seen.last { seen.append(now) }
            return now == "web playing"
        }
        note("One server recovery", seen.joined(separator: " > ") + " | loads: " + words("player-attempts")
             + " | servers: " + words("player-sources"))
        if !played { shot("One server title did not recover") }
        XCTAssertTrue(played, "The player did not recover on its one server: \(playerState)")
        XCTAssertFalse(seen.contains { $0.contains(" failed ") }, "The failure screen showed during recovery.")
        XCTAssertEqual(words("player-attempts"), "auto remote no-progress > auto=nebula",
                       "The recovered picture is not the allowed file.")
        XCTAssertEqual(words("player-sources"), "excluded aurora, preferred nebula")
        XCTAssertFalse(el("player-server").exists, "A server pick is offered though the title has one file.")
        XCTAssertFalse(el("player-error").exists, "A failure is showing over a playing picture.")
        let first = playerSeconds
        XCTAssertTrue(wait(8) { self.playerSeconds > first }, "The clock is not moving on the one server.")
        shot("One server title recovered")

        // The recovered picture answers the same controls and stays on its file.
        press("player-toggle")
        says("player-state", "web paused")
        press("player-toggle")
        says("player-state", "web playing")
        XCTAssertEqual(words("player-attempts"), "auto remote no-progress > auto=nebula",
                       "Pause and play started another load.")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
        app.terminate()

        openOneServer("strays,plays")
        let replaced = wait(40) { self.words("player-attempts") == "auto=aurora remote excluded-server > auto=nebula" }
        note("Stray page", words("player-attempts") + " | " + playerState)
        if !replaced { shot("Ruled out file was not replaced") }
        XCTAssertTrue(replaced, "A page on the ruled out file was not replaced: \(words("player-attempts"))")
        says("player-state", "web playing", within: 20)
        XCTAssertFalse(el("player-server").exists, "A server pick is offered though the title has one file.")
        let after = playerSeconds
        XCTAssertTrue(wait(8) { self.playerSeconds > after }, "The clock is not moving after the page was replaced.")
        shot("Ruled out file replaced")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
    }

    // The one allowed file fails twice: the failure shows after two loads
    // with no Other server, stays, and Try again asks for the same file.
    func testTitleWithOneServerOffersNoOtherServer() {
        openOneServer("stuck,stuck,plays")
        says("player-state", "web failed remote no-progress", within: 40)
        let loads = "auto remote no-progress > auto remote no-progress"
        XCTAssertEqual(words("player-attempts"), loads)
        XCTAssertEqual(words("player-sources"), "excluded aurora, preferred nebula")
        says("player-title", "Inception")
        says("player-error", "This source stopped responding.")
        shows(el("player-retry"), "Try again")
        shows(el("player-report"), "Report a problem")
        XCTAssertFalse(el("player-other-server").exists, "Other server is offered though the title has one file.")
        shot("One server title gave up")
        Thread.sleep(forTimeInterval: 4)
        XCTAssertEqual(words("player-attempts"), loads, "The player loaded again after giving up.")
        says("player-state", "web failed remote no-progress")

        press("player-retry")
        says("player-state", "web playing", within: 20)
        XCTAssertEqual(words("player-attempts"), loads + " > auto=nebula", "Try again did not play the allowed file.")
        XCTAssertFalse(el("player-server").exists, "A server pick is offered though the title has one file.")
        let first = playerSeconds
        XCTAssertTrue(wait(8) { self.playerSeconds > first }, "The clock is not moving after Try again.")
        shot("One server title after Try again")
        press("player-close")
        shows(el("feature-play"), "Home after the player")
    }

    // MARK: My Stuff

    func testEmptyLibraryStates() {
        launch()
        tab("My Stuff")
        says("stuff-scope", "On this iPhone")
        shows(saying("No saved titles"), "Empty Saved")
        XCTAssertFalse(el("stuff-clear").exists)
        shot("Saved empty")
        press("stuff-watching")
        shows(saying("Nothing to resume"), "Empty Continue")
        shot("Continue empty")
        press("stuff-history")
        shows(saying("No watch history"), "Empty History")
        shot("History empty")
        press("stuff-drive")
        shows(saying("Nothing in Drive"), "Empty Drive")
        shot("Drive empty")
    }

    func testLibraryRemoveUndoAndClear() {
        launch(["--seed-library"])
        tab("My Stuff")
        shows(el("library-tt1160419"), "Dune in Saved")
        shows(el("library-tt0245429"), "Spirited Away in Saved")
        shot("Saved")
        press("library-more-tt1160419")
        press(button("Remove from Saved"), "Remove from Saved")
        leaves(el("library-tt1160419"), "Dune")
        shows(el("undo"), "Undo")
        shows(saying("Removed Dune"), "Removal words")
        shot("Removed with Undo")
        press("undo")
        shows(el("library-tt1160419"), "Dune after Undo")

        press("stuff-watching")
        shows(el("library-tt1375666"), "Inception in Continue")
        shows(el("library-tt0903747"), "Breaking Bad in Continue")
        shows(saying("S2 E3"), "Episode on the Continue row")
        shot("Continue")
        press("library-more-tt0903747")
        press(button("Remove from Continue"), "Remove from Continue")
        leaves(el("library-tt0903747"), "Breaking Bad in Continue")
        shows(el("library-tt1375666"), "Inception still in Continue")

        press("stuff-history")
        shows(el("library-tt0816692"), "Interstellar in History")
        shot("History")
        press("library-more-tt0816692")
        press(button("Remove from History"), "Remove from History")
        leaves(el("library-tt0816692"), "Interstellar in History")
        press("undo")
        shows(el("library-tt0816692"), "Interstellar after Undo")
        press("stuff-clear")
        let clear = button("Clear History", not: ["stuff-clear"])
        shows(clear, "Clear History choice")
        shot("Clear History")
        clear.tap()
        shows(saying("No watch history"), "Empty History")
        shows(saying("Removed 3 titles"), "Clear words")
        shot("History cleared")
        press("undo")
        shows(el("library-tt0816692"), "History after Undo")

        press("library-tt0816692")
        says("detail-title", "Interstellar")
        back()
        shows(el("stuff-history"), "My Stuff after going back")
    }

    func testDriveCancelRetryDismissAndPlay() {
        launch(["--drive"])
        tab("My Stuff")
        press("stuff-drive")
        says("stuff-scope", "FilmDeck Drive")
        // What can be played comes first, then this phone's requests.
        says("drive-tt1375666", "Ready to play")
        shows(el("drive-play-tt1375666"), "Play for a ready title")
        shows(el("drive-tt1160419"), "Dune request")
        says("drive-tt1160419", "Queued")
        says("drive-tt0816692", "Saving 42%")
        says("drive-tt15398776", "No source found")
        says("drive-tt1877830", "Format not supported")
        shows(el("drive-cancel-tt1160419"), "Cancel for a queued request")
        shows(el("drive-cancel-tt0816692"), "Cancel for a working request")
        shows(el("drive-retry-tt15398776"), "Retry for a failed request")
        shows(el("drive-dismiss-tt15398776"), "Dismiss for a failed request")
        Thread.sleep(forTimeInterval: 1)
        shot("Drive")

        press("drive-play-tt1375666")
        says("player-title", "Inception")
        says("player-state", "simulated playing")
        press("player-close")
        shows(el("drive-tt1375666"), "Drive after the player")

        // An older listing names no exact request, so it offers no Cancel.
        let old = el("drive-tt0903747:2:3")
        reach(old)
        shows(old, "Older episode request")
        says("drive-tt0903747:2:3", "Queued")
        XCTAssertFalse(el("drive-cancel-tt0903747:2:3").exists)
        shot("Drive lower rows")
        app.swipeDown()
        app.swipeDown()

        press("drive-cancel-tt1160419")
        leaves(el("drive-tt1160419"), "Cancelled request")
        shows(saying("Request cancelled."), "Cancel notice")
        press("drive-dismiss-tt15398776")
        leaves(el("drive-tt15398776"), "Dismissed request")
        press("drive-retry-tt1877830")
        shows(saying("Trying The Batman again."), "Retry notice")
        says("drive-tt1877830", "Queued")
        shows(el("drive-cancel-tt1877830"), "Cancel after retrying")
        shot("Drive after actions")

        press("drive-tt0816692")
        says("detail-title", "Interstellar")
        says("drive-status", "Saving 42%")
        says("download", "Requested")
        shot("Details while saving")
        press("drive-cancel-tt0816692")
        leaves(el("drive-status"), "Drive status after cancelling")
        XCTAssertTrue(wait(8) { self.words("download") == "Download" }, "The button still reads \"\(words("download"))\".")
    }

    // MARK: Shared Drive and downloads

    private func openDrive() {
        tab("My Stuff")
        press("stuff-drive")
    }

    // The Drive page lists what FilmDeck's Drive holds, whoever is using the app.
    func testDriveSharedListIsTheSameSignedOutAndSignedIn() {
        launch(["--drive-shared"])
        openDrive()
        says("stuff-scope", "FilmDeck Drive")
        for (id, name) in [("tt1375666", "Inception"), ("tt0903747:2:3", "Breaking Bad \u{00B7} S2 E3"),
                           ("tt0816692", "Interstellar")] {
            says("drive-" + id, name)
            shows(el("drive-play-" + id), "Play for " + name)
            shows(el("device-get-" + id), "Download for " + name)
        }
        XCTAssertFalse(saying("Nothing in Drive").exists, "The shared Drive reads as empty.")
        Thread.sleep(forTimeInterval: 1)
        shot("Drive shared list")

        signIn()
        leaves(el("auth-heading"), "Account sheet after signing in")
        says("profile", "Profile, mara")
        says("stuff-scope", "FilmDeck Drive")
        for id in ["tt1375666", "tt0903747:2:3", "tt0816692"] {
            shows(el("drive-" + id), id + " for an account")
        }
        shot("Drive shared list signed in")

        // A title from the list opens its page, where the menu knows it is there.
        press("drive-tt0816692")
        says("detail-title", "Interstellar")
        press("download")
        shows(choice("This Device"), "This Device choice")
        shows(choice("In Google Drive"), "In Google Drive")
        XCTAssertFalse(choice("Google Drive").exists, "Google Drive is offered for a title it already holds.")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Download menu for a title in Google Drive")
    }

    // A download plays from the phone, and is still there with no network
    // after the app starts again.
    func testDriveDownloadPlaysOfflineAfterRelaunch() {
        launch(["--drive-shared"])
        openDrive()
        press("device-get-tt1375666")
        says("drive-tt1375666", "Downloaded", within: 40)
        shows(el("device-kept-tt1375666"), "Downloaded mark")
        XCTAssertFalse(el("device-get-tt1375666").exists, "Download is still offered for a downloaded title.")
        shows(el("device-get-tt0816692"), "Download for a title that is not on the phone")
        Thread.sleep(forTimeInterval: 1)
        shot("Drive with a download")
        app.terminate()

        launch(["--offline", "--keep-downloads"])
        openDrive()
        says("drive-tt1375666", "Downloaded", within: 20)
        says("stuff-scope", "On this iPhone")
        shows(saying("Drive is unavailable."), "Drive unavailable words")
        XCTAssertFalse(el("drive-tt0816692").exists, "A title that is not on the phone shows with no network.")
        Thread.sleep(forTimeInterval: 1)
        shot("Drive offline with a download")

        press("drive-play-tt1375666")
        says("player-title", "Inception")
        says("player-state", "device playing", within: 40)
        let start = playerSeconds
        XCTAssertTrue(wait(8) { self.playerSeconds > start }, "The downloaded film is not moving: \(playerState)")
        // The test file is ten seconds long, so it is paused before it ends.
        press("player-toggle")
        says("player-state", "device paused")
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing over a downloaded film.")
        note("Offline playback", "\(playerState) at \(playerSeconds) seconds, from \(start).")
        shot("Offline playback from this iPhone")
        press("player-close")
        shows(el("drive-tt1375666"), "Drive after the player")

        // Removing it takes the copy off the phone and nothing else.
        press("device-kept-tt1375666")
        press(button("Remove from This Device"), "Remove from This Device")
        leaves(el("drive-tt1375666"), "The removed download")
        shot("Drive offline after removing the download")
        app.terminate()

        // The Drive still has it.
        launch(["--drive-shared", "--keep-downloads"])
        openDrive()
        shows(el("drive-tt1375666"), "Inception still in the shared Drive")
        shows(el("device-get-tt1375666"), "Download offered again")
        XCTAssertFalse(words("drive-tt1375666").contains("Downloaded"), "The removed download is still listed as kept.")
    }

    func testDriveDownloadCancelLowSpaceAndRetry() {
        launch(["--drive-shared", "--drive-slow"])
        openDrive()
        press("device-get-tt0816692")
        shows(el("device-cancel-tt0816692"), "Cancel while downloading")
        says("drive-tt0816692", "Downloading")
        shot("Drive downloading")
        press("device-cancel-tt0816692")
        shows(el("device-get-tt0816692"), "Download offered again after cancelling")
        XCTAssertFalse(words("drive-tt0816692").contains("Download"), "A cancelled download still shows: \(words("drive-tt0816692"))")
        XCTAssertFalse(el("device-kept-tt0816692").exists)
        app.terminate()

        launch(["--drive-shared", "--drive-full"])
        openDrive()
        press("device-get-tt1375666")
        says("drive-tt1375666", "Not enough space on this iPhone", within: 20)
        shows(el("device-retry-tt1375666"), "Retry")
        shows(el("drive-play-tt1375666"), "Play from the Drive while the download waits")
        shot("Drive download without room")
        press("device-retry-tt1375666")
        says("drive-tt1375666", "Not enough space on this iPhone", within: 20)
        press("device-cancel-tt1375666")
        shows(el("device-get-tt1375666"), "Download offered again")
    }

    // A service from before the shared list still shows, plays and downloads
    // what this phone's own requests made ready.
    func testDriveOlderServiceKeepsThisPhonesReadyTitles() {
        launch(["--drive", "--drive-old"])
        openDrive()
        says("stuff-scope", "FilmDeck Drive")
        says("drive-tt1375666", "Ready to play")
        shows(el("drive-tt1160419"), "A request")
        XCTAssertFalse(saying("Drive is unavailable.").exists, "An older service reads as an outage.")
        press("device-get-tt1375666")
        says("drive-tt1375666", "Downloaded", within: 40)
        shot("Drive on an older service")
    }

    // The Download menu on a title the Drive holds: this iPhone keeps it,
    // Play uses that copy, and the menu takes it off again.
    func testDriveTitleDownloadsFromItsPageAndPlaysFromThePhone() {
        launch(["--drive-shared"])
        press("feature-tt1375666")
        says("detail-title", "Inception")
        XCTAssertEqual(words("download"), "Download")
        press("download")
        press(choice("This Device"), "This Device choice")
        XCTAssertTrue(wait(40) { self.words("download") == "Downloaded" }, "The button reads \"\(words("download"))\".")
        XCTAssertFalse(app.alerts.firstMatch.exists, "A question showed for a title the Drive already holds.")
        XCTAssertFalse(el("drive-status").exists, "A Drive request was made for a title the Drive already holds.")
        leaves(el("device-status"), "Download progress")
        Thread.sleep(forTimeInterval: 1)
        shot("Movie downloaded")

        press("play")
        says("player-title", "Inception")
        says("player-state", "device playing", within: 40)
        press("player-toggle")
        says("player-state", "device paused")
        shot("Downloaded film playing from its page")
        press("player-close")
        says("detail-title", "Inception")

        press("download")
        let remove = choice("Remove from This Device")
        shows(remove, "Remove from This Device")
        shows(choice("In Google Drive"), "In Google Drive")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Download menu for a downloaded title")
        remove.tap()
        shows(saying("Removed Inception from this iPhone."), "Removal notice")
        XCTAssertTrue(wait(8) { self.words("download") == "Download" }, "The button reads \"\(words("download"))\".")
    }

    // An episode's own menu keeps that episode, and no other.
    func testDriveEpisodeDownloadKeepsTheExactEpisode() {
        launch(["--drive-shared"])
        press("category-tv")
        press("feature-tt0903747")
        says("detail-title", "Breaking Bad")
        press("season-menu")
        press(button("Season 2"), "Season 2")
        shows(el("episode-2-1"), "Season 2 episodes")
        reach(el("episode-more-2-3"))
        press("episode-more-2-3")
        press(choice("This Device"), "This Device for S2 E3")
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2), "A question showed for an episode the Drive holds.")

        press("episode-more-2-3")
        press(button("Select S2 E3"), "Select S2 E3")
        says("play", "S2 E3")
        XCTAssertTrue(wait(40) { self.words("download") == "Downloaded" }, "The button reads \"\(words("download"))\".")
        reach(el("episode-more-2-3"))
        press("episode-more-2-3")
        shows(choice("Remove from This Device"), "Remove for the downloaded episode")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Episode menu for a downloaded episode")
        // The next episode is not on the phone and not in the Drive.
        press(button("Select S2 E3"), "Close the menu")
        reach(el("episode-more-2-4"))
        press("episode-more-2-4")
        shows(choice("This Device"), "This Device for S2 E4")
        shows(choice("Google Drive"), "Google Drive for S2 E4")
        XCTAssertFalse(choice("Remove from This Device").exists, "Another episode reads as downloaded.")
        press(button("Select S2 E4"), "Select S2 E4")
        says("play", "S2 E4")
        XCTAssertTrue(wait(8) { self.words("download") == "Download" }, "The button reads \"\(words("download"))\".")

        tab("My Stuff")
        press("stuff-drive")
        says("drive-tt0903747:2:3", "Downloaded")
        shot("Drive with a downloaded episode")
    }

    // Storage in Profile: what is kept, how much room is left, and a cache
    // that clears without touching a download.
    func testDriveStorageShowsWhatIsKeptAndClearsOnlyCache() {
        launch(["--drive-shared"])
        openProfile()
        reach(el("profile-storage"))
        press("profile-storage")
        shows(app.navigationBars["Storage"], "Storage page")
        shows(el("storage-used"), "Total used")
        says("storage-downloads", "Downloads")
        says("storage-cache", "Cache")
        says("storage-free", "64")
        says("storage-free", "GB")
        says("storage-drive", "3 titles")
        shows(el("storage-empty"), "No Downloads")
        XCTAssertFalse(el("storage-remove-all").exists, "Remove All shows with nothing to remove.")
        note("Storage with no downloads", [words("storage-used"), words("storage-downloads"), words("storage-cache"),
                                           words("storage-free")].joined(separator: " | "))
        Thread.sleep(forTimeInterval: 0.8)
        shot("Storage with no downloads")
        press("profile-done")
        leaves(el("storage-free"), "Storage")

        openDrive()
        press("device-get-tt1375666")
        says("drive-tt1375666", "Downloaded", within: 40)
        press("device-get-tt0903747:2:3")
        says("drive-tt0903747:2:3", "Downloaded", within: 40)

        openProfile()
        reach(el("profile-storage"))
        press("profile-storage")
        says("storage-item-tt1375666", "Inception")
        says("storage-item-tt1375666", "Downloaded")
        says("storage-item-tt0903747:2:3", "Breaking Bad \u{00B7} S2 E3")
        XCTAssertFalse(el("storage-empty").exists, "No Downloads shows beside two downloads.")
        note("Storage with downloads", [words("storage-used"), words("storage-downloads"), words("storage-cache"),
                                        words("storage-free")].joined(separator: " | "))
        Thread.sleep(forTimeInterval: 0.8)
        shot("Storage with downloads")

        press("storage-clear")
        shows(saying("Cache cleared."), "Cache cleared notice")
        shows(el("storage-item-tt1375666"), "Inception after clearing the cache")
        shows(el("storage-item-tt0903747:2:3"), "The episode after clearing the cache")
        shot("Storage after clearing the cache")

        press("storage-remove-tt1375666")
        leaves(el("storage-item-tt1375666"), "The removed download")
        shows(el("storage-item-tt0903747:2:3"), "The other download")
        press("storage-remove-all")
        let all = button("Remove All Downloads", not: ["storage-remove-all"])
        shows(all, "Remove All confirmation")
        shot("Remove all downloads")
        all.tap()
        shows(el("storage-empty"), "No Downloads after removing all")
        shot("Storage after removing all")
        press("profile-done")

        // The Drive was not touched.
        shows(el("drive-tt1375666"), "Inception still in the shared Drive")
        shows(el("device-get-tt1375666"), "Download offered again")
    }

    // MARK: Account

    func testSignInErrorsAndReset() {
        launch()
        openAccount()
        says("auth-heading", "Your films, on every device")
        shows(el("auth-register"), "Create account link")
        shows(el("auth-forgot"), "Forgot password link")
        XCTAssertEqual(app.webViews.count, 0, "The account sheet shows a web page.")
        shot("Sign in")

        press("auth-submit")
        says("auth-error", "Enter your username and password.")
        type("mara", into: "auth-username")
        type("wrong\n", into: "auth-password")
        says("auth-error", "That username or password is not right.")
        shot("Sign in rejected")

        type("limited", into: "auth-username")
        type("x\n", into: "auth-password")
        says("auth-error", "Too many tries. Wait 30 seconds and try again.")
        shot("Sign in rate limited")

        press("auth-forgot")
        says("auth-heading", "Reset your password")
        shot("Reset password")
        type("\n", into: "auth-identifier")
        says("auth-sent", "reset link")
        shot("Reset sent")
        press("auth-signin")
        says("auth-heading", "Your films, on every device")
        press("profile-done")
        leaves(el("auth-heading"), "Account sheet")
        says("profile", "signed out")
    }

    func testCreateAccount() {
        launch()
        openAccount()
        press("auth-register")
        says("auth-heading", "Make an account")
        shot("Create account")
        type("taken", into: "auth-username")
        type("abc", into: "auth-password")
        type("\n", into: "auth-email")
        says("auth-error", "Passwords need 4 to 128 characters.")
        type("1234", into: "auth-password")
        type("\n", into: "auth-email")
        says("auth-error", "That username is taken.")
        shot("Username taken")

        type("2", into: "auth-username")
        type("mara@example.com\n", into: "auth-email")
        leaves(el("auth-heading"), "Account sheet after creating")
        XCTAssertTrue(wait(10) { self.words("profile").hasPrefix("Profile, ") && !self.words("profile").contains("signed out") },
                      "The profile button still reads as signed out: \"\(words("profile"))\"")
        XCTAssertTrue(words("profile").contains("2"))
        shot("Account created")

        openAccount()
        shows(el("account-name"), "Account name")
        says("account-email", "mara@example.com")
        says("account-sync", "Your library is synced.")
        press("profile-done")
        tab("My Stuff")
        says("stuff-scope", "Synced with")
        shows(saying("No saved titles"), "New account library")
    }

    func testSignInSyncProfileAndSignOut() {
        launch()
        signIn()
        leaves(el("auth-heading"), "Account sheet after signing in")
        says("profile", "Profile, mara")
        shot("Signed in")

        tab("My Stuff")
        says("stuff-scope", "Synced with mara")
        shows(el("library-tt0816692"), "Interstellar from the account")
        shows(el("library-tt0944947"), "Game of Thrones from the account")
        shot("Account library")
        press("library-more-tt0944947")
        press(button("Remove from Saved"), "Remove from Saved")
        leaves(el("library-tt0944947"), "Game of Thrones")
        press("undo")
        shows(el("library-tt0944947"), "Game of Thrones after Undo")

        openAccount()
        says("account-name", "mara")
        says("account-email", "No email added")
        says("account-sync", "Your library is synced.")
        XCTAssertEqual(app.webViews.count, 0, "The account sheet shows a web page.")
        shot("Account")

        press("account-edit-email")
        type("not an email\n", into: "email-field")
        says("email-error", "Enter a valid email, or leave it empty.")
        back()
        press("account-edit-email")
        type("mara@example.com\n", into: "email-field")
        shows(el("email-saved"), "Email saved")
        shot("Email saved")
        back()
        says("account-email", "mara@example.com")

        press("account-edit-password")
        type("newpass1", into: "password-new")
        type("different\n", into: "password-again")
        says("password-error", "The passwords do not match.")
        shot("Password mismatch")
        back()
        press("account-edit-password")
        type("newpass1", into: "password-new")
        type("newpass1\n", into: "password-again")
        shows(el("password-saved"), "Password changed")
        shot("Password changed")
        back()

        press("account-signout")
        says("auth-heading", "Your films, on every device")
        shows(saying("Signed out. Your guest history stays on this iPhone."), "Sign out notice")
        shot("Signed out")
        press("profile-done")
        says("profile", "signed out")
        says("stuff-scope", "On this iPhone")
        shows(saying("No saved titles"), "Guest library after signing out")
    }

    func testGuestHistoryAddsOnlyWhenAsked() {
        launch(["--seed-library", "--signed-in"])
        says("profile", "Profile, mara")
        tab("My Stuff")
        shows(saying("Add this iPhone"), "Guest history offer")
        shows(el("library-tt0816692"), "Account title")
        XCTAssertFalse(el("library-tt1160419").exists, "Guest titles joined the account without asking.")
        shot("Guest history offer")
        press("guest-add")
        shows(saying("Device history added to your account."), "Added notice")
        shows(el("library-tt1160419"), "Guest title in the account")
        shows(el("library-tt0816692"), "Account title after adding")
        leaves(el("guest-add"), "Guest history offer")
        shot("Guest history added")
    }

    func testGuestHistoryKeptSeparateSurvivesSignOut() {
        launch(["--seed-library"])
        signIn()
        // With guest history on the phone the sheet stays to ask about it.
        shows(el("guest-keep"), "Guest history offer in the account sheet")
        says("account-name", "mara")
        shot("Signed in with guest history")
        press("guest-keep")
        shows(saying("Using your account library."), "Kept separate notice")
        leaves(el("guest-keep"), "Guest history offer")
        press("profile-done")
        leaves(el("account-name"), "Account sheet")

        tab("My Stuff")
        says("stuff-scope", "Synced with mara")
        shows(el("library-tt0816692"), "Account title")
        XCTAssertFalse(el("library-tt1160419").exists, "Guest titles joined the account.")
        shot("Account library kept separate")

        openAccount()
        press("account-signout")
        says("auth-heading", "Your films, on every device")
        press("profile-done")
        says("stuff-scope", "On this iPhone")
        shows(el("library-tt1160419"), "Guest title after signing out")
        XCTAssertFalse(el("library-tt0816692").exists, "An account title stayed after signing out.")
        shot("Guest library after signing out")
    }

    func testDeleteAccount() {
        launch(["--signed-in"])
        says("profile", "Profile, mara")
        openAccount()
        press("account-delete")
        shows(saying("It cannot be undone."), "Deletion warning")
        shot("Delete account")
        press("delete-submit")
        says("delete-error", "Enter your current password.")

        let confirm = button("Delete account", not: ["delete-submit", "account-delete"])
        type("wrong\n", into: "delete-password")
        press("delete-submit")
        shows(confirm, "Delete confirmation")
        shot("Delete confirmation")
        confirm.tap()
        says("delete-error", "That password is not right.")
        shot("Delete wrong password")

        type("right\n", into: "delete-password")
        press("delete-submit")
        press(confirm, "Delete confirmation")
        leaves(el("delete-submit"), "Account sheet after deleting")
        says("profile", "signed out")
        shows(saying("Account deleted."), "Deleted notice")
        shot("Account deleted")
    }

    func testProfileAppearanceAndVersion() {
        launch()
        openProfile()
        says("profile-account", "Sign in")
        XCTAssertTrue(wait(4) { self.el("theme-midnight").isSelected }, "Midnight is not the starting look.")
        let looks = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "theme-"))
        XCTAssertEqual(looks.count, 3, "Appearance should offer exactly Midnight, Dark and Light.")
        let colors = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "accent-"))
        XCTAssertEqual(colors.count, 0, "A color picker is still showing.")
        profileOpensFull("Home")
        shot("Profile Midnight")

        press("theme-dark")
        XCTAssertTrue(wait(4) { self.el("theme-dark").isSelected }, "Dark was not selected.")
        XCTAssertFalse(el("theme-midnight").isSelected)
        Thread.sleep(forTimeInterval: 0.6)
        shot("Profile Dark")
        press("theme-light")
        XCTAssertTrue(wait(4) { self.el("theme-light").isSelected }, "Light was not selected.")
        XCTAssertFalse(el("theme-dark").isSelected)
        Thread.sleep(forTimeInterval: 0.6)
        shot("Profile Light")
        says("profile-version", "Version")

        press("profile-account")
        says("auth-heading", "Your films, on every device")
        shot("Account Light")
        press("profile-done")
        leaves(el("auth-heading"), "Profile sheet")
        Thread.sleep(forTimeInterval: 1)
        shot("Home Light")

        openProfile()
        press("theme-midnight")
        XCTAssertTrue(wait(4) { self.el("theme-midnight").isSelected }, "Midnight was not selected again.")
        press("profile-done")
        leaves(el("profile-account"), "Profile sheet")
        Thread.sleep(forTimeInterval: 1)
        shot("Home Midnight again")
    }

    // MARK: Service states

    func testOfflineStatesAndRecoveryActions() {
        launch(["--offline"])
        says("feed-status", "Could not reach FilmDeck")
        says("feed-status", "Showing the built-in collections.")
        // With no answer and nothing saved, no row claims to be new or trending.
        let rows = homeRows().map { $0.id }
        XCTAssertTrue(rows.contains("action"), "The built-in collections are missing: \(rows)")
        for ranked in ["new", "added", "top", "popular", "rated"] {
            XCTAssertFalse(rows.contains(ranked), "The app filled in the \(ranked) chart by itself.")
        }
        shot("Home offline")
        press("feature-info")
        shows(saying("Could not load full details."), "Details unavailable")
        shows(el("play"), "Play while offline")
        shot("Details offline")
        back()

        press("category-live")
        shows(saying("Channel guide unavailable"), "Guide unavailable")
        shows(saying("Scores are unavailable."), "Scores unavailable")
        shot("Live offline")
        press(button("Try again"), "Try again")
        shows(saying("Channel guide unavailable"), "Guide unavailable after retrying")

        tab("Browse")
        shows(saying("Browse is unavailable"), "Browse unavailable")
        shows(button("Try again"), "Browse retry")
        shot("Browse offline")

        tab("Search")
        type("dune\n", into: "search-field")
        shows(saying("Online search is unavailable."), "Search unavailable")
        shows(el("poster-tt1160419"), "Dune from the bundled catalog")
        shot("Search offline")

        tab("My Stuff")
        press("stuff-drive")
        shows(saying("Drive is unavailable."), "Drive unavailable")
        shot("Drive offline")

        signIn()
        says("auth-error", "Check your connection and try again.")
        shot("Sign in offline")
    }

    func testAccountsUnavailable() {
        launch(["--accounts-down"])
        openAccount()
        shows(el("auth-unavailable"), "Accounts unavailable words")
        XCTAssertFalse(el("auth-submit").isEnabled, "Sign in stayed available.")
        shot("Accounts unavailable")
        press("profile-done")
        // Watching as a guest still works.
        press("feature-tt1375666")
        press("play")
        says("player-state", "simulated playing")
        press("player-close")
    }

    func testDriveUnavailable() {
        launch(["--drive-down"])
        tab("My Stuff")
        press("stuff-drive")
        shows(saying("Drive is unavailable."), "Drive unavailable")
        XCTAssertFalse(saying("Nothing in Drive").exists, "An outage reads as an empty Drive.")
        says("stuff-scope", "On this iPhone")
        shot("Drive unavailable")
        press(button("Retry"), "Retry Drive")
        shows(saying("Drive is unavailable."), "Drive unavailable after retrying")
    }

    func testEndedSessionReturnsToGuest() {
        launch(["--signed-in", "--expire-session"])
        says("profile", "Profile, mara")
        press("feature-info")
        press("save")
        shows(saying("Your session ended."), "Session ended notice")
        shot("Session ended")
        XCTAssertTrue(wait(8) { self.words("save") == "Save" }, "The title still reads as saved.")
        back()
        says("profile", "signed out")
    }
}
