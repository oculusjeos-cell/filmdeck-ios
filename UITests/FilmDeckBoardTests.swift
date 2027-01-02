import XCTest

// The Loserboard and watch time, a title's sheet, advanced search, and what
// follows the account. Everything here runs on test data: no real viewer,
// account or report is involved.
final class FilmDeckBoardTests: DeckCase {

    // MARK: Loserboard

    private func openBoard() {
        openProfile()
        reach(el("profile-loserboard"))
        press("profile-loserboard")
        shows(el("board-intro"), "Loserboard")
    }

    private var historyRows: XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'board-history-tt'"))
    }

    // A guest sees the public list, a shared history with where each title
    // was left, and nothing of a private one.
    func testLoserboardListsViewersAndKeepsPrivateHistoryPrivate() {
        launch()
        openBoard()
        says("board-intro", "Only time spent playing counts")
        shows(el("board-row-cinephile_kay"), "The first viewer")
        shows(el("board-row-slowburn"), "The second viewer")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Loserboard signed out")

        press("board-row-cinephile_kay")
        shows(el("board-total"), "Total watch time")
        shows(el("board-group-movies"), "Movies share")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Loserboard profile")
        // The genre list is folded until it is asked for.
        reach(el("board-every"))
        XCTAssertFalse(el("board-category-action").exists, "Every category is open before it is asked for.")
        press("board-every")
        reach(el("board-category-action"))
        shows(el("board-category-action"), "A category")
        let stopped = saying("Stopped at")
        reach(stopped, tries: 14)
        shows(stopped, "A title left part way, with where it stopped")
        shot("Loserboard shared history")
        XCTAssertTrue(wait(4) { self.historyRows.count > 0 }, "No shared history rows.")
        let before = historyRows.count
        reach(el("board-history-more"), tries: 30)
        press("board-history-more")
        XCTAssertTrue(wait(10) { self.historyRows.count > before }, "More history added nothing to \(before) rows.")
        back()

        press("board-row-slowburn")
        shows(el("board-total"), "Total of the private viewer")
        reach(el("board-private"), tries: 14)
        says("board-private", "This watch history is private.")
        XCTAssertFalse(saying("Private Title").exists, "A private title is showing.")
        XCTAssertEqual(historyRows.count, 0, "A private history has rows.")
        shot("Loserboard private history")
        back()

        reach(el("board-more"), tries: 14)
        press("board-more")
        leaves(el("board-more"), "Load more after the last page")
        // The note closes the list, below the viewers the last page added.
        reach(el("board-note"), tries: 30)
        says("board-note", "Sign in to track watch time")
        shot("Loserboard end of list")
    }

    // A look at a shared history that fails takes its titles down at once.
    // The next look that works puts the list back, with nothing reopened.
    func testSharedHistoryIsTakenDownWhenALookFailsAndComesBackByItself() {
        launch(["--board-blink"])
        openBoard()
        press("board-row-cinephile_kay")
        shows(el("board-total"), "Total watch time")
        let stopped = saying("Stopped at")
        reach(stopped, tries: 14)
        XCTAssertTrue(wait(6) { self.historyRows.count > 0 }, "No shared history rows.")

        let held = el("board-history-held")
        XCTAssertTrue(wait(40) { held.exists }, "A look that failed left the shared history showing.")
        XCTAssertEqual(historyRows.count, 0, "Titles stayed up after a look that failed.")
        shot("Shared history taken down")

        XCTAssertTrue(wait(30) { self.historyRows.count > 0 }, "The shared history did not come back by itself.")
        XCTAssertFalse(held.exists, "The history still reads as held back.")
        XCTAssertFalse(el("board-problem").exists, "The trouble note stayed after the profile was read again.")
        shows(el("board-total"), "Total watch time after the profile came back")
        shot("Shared history back by itself")
    }

    func testLoserboardSaysWhenItIsDownOrEmpty() {
        launch(["--board-down"])
        openProfile()
        reach(el("profile-loserboard"))
        press("profile-loserboard")
        shows(el("board-problem"), "Loserboard trouble")
        shows(el("board-retry"), "Try again")
        shot("Loserboard unavailable")
        app.terminate()

        launch(["--board-empty"])
        openBoard()
        says("board-empty", "No watch time yet.")
        shot("Loserboard empty")
    }

    // Another device turned sharing off while this one was about to save.
    // The phone shows what is true now and shares only when asked again.
    func testSharingIsNeverTurnedBackOnByItself() {
        launch(["--signed-in", "--privacy-stale"])
        openAccount()
        let toggle = el("watch-share")
        reach(toggle)
        shows(toggle, "Share my watch history")
        XCTAssertTrue(wait(8) { toggle.isEnabled }, "Sharing never loaded.")
        XCTAssertEqual(toggle.value as? String, "0", "Sharing starts on.")
        shot("Sharing off")
        toggle.tap()
        says("watch-share-status", "Sharing changed on another device")
        XCTAssertTrue(wait(6) { toggle.isEnabled && (toggle.value as? String) == "0" },
                      "Sharing reads \(String(describing: toggle.value)) after the other device's change.")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertEqual(toggle.value as? String, "0", "Sharing was sent again without being asked.")
        shot("Sharing after a change elsewhere")

        // A new, deliberate choice is what shares.
        toggle.tap()
        says("watch-share-status", "Watch history shared.")
        XCTAssertTrue(wait(6) { (toggle.value as? String) == "1" }, "Sharing did not turn on when asked again.")
        shot("Sharing on")
        press("profile-done")
        leaves(toggle, "Account")

        // The account's own row, and what it now shows to others.
        openBoard()
        reach(el("board-row-mara"), tries: 14)
        says("board-row-mara", "You")
        press("board-row-mara")
        shows(el("board-total"), "Own total")
        let shared = saying("Oppenheimer")
        reach(shared, tries: 14)
        shows(shared, "Own shared history")
        shot("Own shared profile")
    }

    // MARK: Watch time

    // Playing while signed in is counted, from the app's own player.
    func testWatchTimeCountsWhilePlayingSignedIn() {
        launch(["--signed-in"])
        press("feature-play")
        says("player-state", "simulated playing")
        XCTAssertTrue(wait(30) { self.figure("credited", in: "watch-state") > 0 },
                      "Nothing was credited: \(words("watch-state")).")
        note("Watch time while playing", words("watch-state"))
        press("player-toggle")
        says("player-state", "simulated paused")
        Thread.sleep(forTimeInterval: 3)
        let held = figure("credited", in: "watch-state") + figure("pending", in: "watch-state")
        Thread.sleep(forTimeInterval: 5)
        let later = figure("credited", in: "watch-state") + figure("pending", in: "watch-state")
        XCTAssertEqual(later, held, "Time was counted while paused: \(words("watch-state")).")
        press("player-close")
    }

    // The outside source counts the same way, and a guest is never counted.
    func testWatchTimeCountsOnTheOutsideSourceAndNeverForAGuest() {
        launch(["--signed-in", "--player-outside=plays"])
        press("feature-play")
        shows(el("player-title"), "The playing title")
        XCTAssertTrue(wait(40) { self.playerState == "web playing" }, "The outside source reads \(playerState).")
        XCTAssertTrue(wait(30) { self.figure("credited", in: "watch-state") > 0 },
                      "Nothing was credited on the outside source: \(words("watch-state")).")
        note("Watch time on the outside source", words("watch-state"))
        press("player-close")
        app.terminate()

        launch()
        press("feature-play")
        says("player-state", "simulated playing")
        Thread.sleep(forTimeInterval: 8)
        note("Watch time as a guest", words("watch-state"))
        XCTAssertEqual(figure("credited", in: "watch-state"), 0, "A guest was credited.")
        XCTAssertEqual(figure("starts", in: "watch-state"), 0, "A guest opened a watch session.")
        press("player-close")
    }

    func testWatchTimeSaysWhenAnotherDeviceIsCounting() {
        launch(["--signed-in", "--watch-elsewhere"])
        press("feature-play")
        says("player-state", "simulated playing")
        says("watch-state", "state=elsewhere", within: 20)
        XCTAssertTrue(wait(6) { self.playerSeconds > 0 }, "Playback stopped because watch time could not count.")
        press("player-close")
        openAccount()
        reach(el("watch-trouble"))
        says("watch-trouble", "Watch time is active on another device.")
        shot("Watch time on another device")
    }

    // A few seconds of watching show on the account's own row. The total
    // reads to the second, so time that was just counted is seen to be there.
    func testWatchedSecondsShowOnTheLoserboard() {
        launch(["--signed-in"])
        openBoard()
        let row = el("board-row-mara")
        reach(row, tries: 14)
        shows(row, "Own row")
        let before = row.label
        XCTAssertTrue(before.contains("12h 30m") && before.hasSuffix("s"), "The own row reads \(before).")
        press("profile-done")
        leaves(row, "Loserboard")
        Thread.sleep(forTimeInterval: 0.6)

        press("feature-play")
        says("player-state", "simulated playing")
        XCTAssertTrue(wait(30) { self.figure("credited", in: "watch-state") >= 2_000 },
                      "Nothing was credited: \(words("watch-state")).")
        press("player-close")
        leaves(el("player-state"), "The player")
        Thread.sleep(forTimeInterval: 0.6)

        openBoard()
        reach(row, tries: 14)
        XCTAssertTrue(wait(20) { row.exists && row.label != before },
                      "The own row still reads \(before) after watching.")
        XCTAssertTrue(row.label.contains("You"), "The own row reads \(row.label).")
        shot("Own row after watching")
    }

    // MARK: Title sheet

    // A title opens as one full-height sheet and closes back to what opened
    // it, by its button and by a drag, from the feature and from a row.
    func testTitleSheetOpensFullAndClosesBackToItsCard() {
        launch()
        let feature = el("feature-tt1375666")
        let place = feature.frame
        feature.tap()
        shot("Title sheet growing out of the feature")
        says("detail-title", "Inception")
        detailOpensFull("the feature")
        XCTAssertEqual(app.buttons.matching(identifier: "detail-close").count, 1, "More than one sheet is open.")
        XCTAssertFalse(el("player-state").exists, "The title started playing by itself.")
        Thread.sleep(forTimeInterval: 1)
        shot("Title sheet open")
        // A press at the edge of Close counts, not only one at its middle.
        el("detail-close").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        shot("Title sheet closing by its button")
        leaves(el("detail-title"), "The title's sheet after Close")
        rests(feature, at: place, after: "Close")
        Thread.sleep(forTimeInterval: 0.6)
        shot("Home after Close")

        feature.tap()
        says("detail-title", "Inception")
        dragDetailAway()
        rests(feature, at: place, after: "a drag")
        shot("Home after the drag")

        // A poster in a row, which may show the same title as another row.
        guard let row = homeRows().first, let id = row.titles.first else {
            XCTFail("Home has no rows: \(words("home-rows")).")
            return
        }
        let poster = el("poster-" + id)
        reach(poster)
        shows(poster, "The first poster of the first row")
        let spot = poster.frame
        poster.tap()
        shows(el("detail-title"), "The poster's title")
        detailOpensFull("a row")
        shot("Title sheet from a row")
        closeDetail()
        rests(poster, at: spot, after: "Close from a row")
    }

    // Cast, other titles and the player stay inside the one sheet, and each
    // step back returns to the page before it.
    func testTitleSheetKeepsPeopleTitlesAndThePlayerInside() {
        launch()
        press("feature-tt1375666")
        says("detail-title", "Inception")
        let actor = el("credit-actor-0")
        reach(actor, tries: 14)
        press(actor, "The first cast name")
        says("person-name", "Leonardo DiCaprio")
        shows(el("detail-close"), "Close on a person's page")
        shot("Person inside the title sheet")
        back()
        says("detail-title", "Inception")

        let director = el("credit-director-0")
        reach(director, tries: 14)
        press(director, "The director")
        says("person-name", "Christopher Nolan")
        let other = el("poster-tt0816692")
        reach(other, tries: 14)
        press(other, "Another title by the director")
        says("detail-title", "Interstellar")
        XCTAssertEqual(app.buttons.matching(identifier: "detail-close").count, 1, "A second sheet opened over the first.")
        shot("Another title inside the same sheet")
        press("play")
        says("player-title", "Interstellar")
        says("player-state", "simulated playing")
        press("player-close")
        says("detail-title", "Interstellar")
        back()
        says("person-name", "Christopher Nolan")
        back()
        says("detail-title", "Inception")
        closeDetail()
        shows(el("feature-tt1375666"), "Home after the sheet")
    }

    func testTitleSheetIsPlainWhenMotionIsReduced() {
        launch(["--reduce-motion"])
        let feature = el("feature-tt1375666")
        let place = feature.frame
        feature.tap()
        says("detail-title", "Inception")
        detailOpensFull("the feature with motion reduced")
        shot("Reduced motion title sheet")
        closeDetail()
        rests(feature, at: place, after: "Close with motion reduced")
        feature.tap()
        says("detail-title", "Inception")
        dragDetailAway()
        rests(feature, at: place, after: "a drag with motion reduced")
    }

    // MARK: Search

    func testAdvancedSearchFindsByPersonAndSurprisesWithoutPlaying() {
        launch()
        tab("Search")
        press("search-advanced")
        shows(el("find-title"), "Advanced search")
        shot("Advanced search form")
        type("Christopher Nolan", into: "find-director")
        reach(el("find-submit"))
        press("find-submit")
        says("find-status", "matches", within: 15)
        reach(el("poster-tt1375666"))
        shows(el("poster-tt1375666"), "Inception by its director")
        shows(el("poster-tt0816692"), "Interstellar by its director")
        XCTAssertFalse(el("poster-tt0903747").exists, "A title by someone else is listed.")
        Thread.sleep(forTimeInterval: 1)
        shot("Advanced search by director")

        press("find-surprise")
        shows(el("detail-title"), "The surprise pick")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(el("player-state").exists, "Surprise me started the player.")
        detailOpensFull("Surprise me")
        shot("Surprise pick")
        closeDetail()
        shows(el("find-surprise"), "The results after the pick")
    }

    func testAdvancedSearchSaysWhenItIsDownAndChecksYears() {
        launch(["--find-down"])
        tab("Search")
        press("search-advanced")
        type("1999", into: "find-from")
        type("1990", into: "find-to")
        reach(el("find-submit"))
        press("find-submit")
        says("find-problem", "From year must be earlier than or equal to To year.")
        shot("Advanced search year check")
        press("find-clear")
        type("Nolan", into: "find-director")
        reach(el("find-submit"))
        press("find-submit")
        says("find-status", "Advanced search is unavailable", within: 15)
        shows(el("find-retry"), "Try again")
        shot("Advanced search unavailable")
    }

    // MARK: What follows the account

    // A whole season is marked in one change, the count says so, and it can be taken back.
    func testSeasonIsMarkedWatchedAndUnwatchedInOneChange() {
        launch(["--signed-in"])
        tab("Search")
        type("Breaking Bad", into: "search-field")
        press("poster-tt0903747")
        says("detail-title", "Breaking Bad")
        reach(el("season-marks"), tries: 14)
        XCTAssertFalse(el("season-watched").exists, "Episodes read as watched before any were.")
        press("season-marks")
        press(button("Mark season as watched"), "Mark season as watched")
        shows(saying("marked as watched."), "Marked words")
        says("season-watched", "watched")
        let count = words("season-watched").components(separatedBy: " ")
        XCTAssertTrue(count.count >= 3 && count[0] == count[2] && count[0] != "0",
                      "The count reads \(words("season-watched")).")
        shot("Season marked watched")
        press("season-marks")
        press(button("Mark season as unwatched"), "Mark season as unwatched")
        leaves(el("season-watched"), "The watched count")
        shot("Season marked unwatched")
    }

    // An episode that aired after the last one finished comes back to Continue
    // Watching with its badge, once, and stays away when it is removed.
    func testNewEpisodeReturnsToContinueWatchingOnce() {
        launch(["--signed-in", "--new-episode"])
        let card = el("continue-tt0903747")
        XCTAssertTrue(wait(25) { card.exists }, "No card came back for the new episode.")
        reach(card)
        says("continue-tt0903747", "S2 E4")
        says("continue-tt0903747", "New episode")
        Thread.sleep(forTimeInterval: 1)
        shot("New episode in Continue Watching")
        press(card, "The new episode's card")
        says("detail-title", "Breaking Bad")
        XCTAssertFalse(el("player-state").exists, "The new episode started by itself.")
        says("play", "S2 E4")
        press("continue-remove")
        leaves(el("continue-remove"), "Remove control")
        closeDetail()
        leaves(card, "The new episode's card")
        Thread.sleep(forTimeInterval: 4)
        XCTAssertFalse(card.exists, "The alert was raised again after it was dismissed.")
    }

    // For You is taste alone: nothing for an empty library, and never a title
    // the library already holds or one featured above it.
    func testForYouRowComesFromTheLibrary() {
        launch()
        XCTAssertEqual(words("home-foryou"), "", "For You has picks with no history.")
        XCTAssertFalse(app.staticTexts["For You"].exists, "For You shows with no history.")
        app.terminate()

        launch(["--seed-library"])
        XCTAssertTrue(wait(15) { !self.words("home-foryou").isEmpty }, "For You is empty for a library with history.")
        let mine = words("home-foryou").components(separatedBy: ",").filter { !$0.isEmpty }
        note("For You", mine.joined(separator: ","))
        XCTAssertGreaterThanOrEqual(mine.count, 3, "For You is too short to be a row.")
        XCTAssertTrue(Set(mine).isDisjoint(with: featured()), "For You repeats a featured title.")
        for held in ["tt1375666", "tt0903747", "tt0816692", "tt1160419", "tt0245429"] {
            XCTAssertFalse(mine.contains(held), "For You picked \(held), which the library already holds.")
        }
        let heading = app.staticTexts["For You"].firstMatch
        reach(heading)
        shows(heading, "For You row")
        shot("For You row")
    }

    // The audio language picked in the player becomes the account's choice.
    func testAudioLanguageChoiceFollowsTheAccount() {
        launch(["--signed-in", "--audio-tracks"])
        press("feature-play")
        says("player-state", "simulated playing")
        let menu = el("player-audio")
        shows(menu, "Audio language")
        XCTAssertEqual(menu.value as? String, "Japanese", "The first language is not playing.")
        press("player-audio")
        press(button("English"), "English")
        XCTAssertTrue(wait(6) { (menu.value as? String) == "English" }, "English was not picked.")
        shot("Audio language menu picked")
        press("player-close")
        Thread.sleep(forTimeInterval: 1.5)
        press("feature-play")
        says("player-state", "simulated playing")
        XCTAssertTrue(wait(6) { (self.el("player-audio").value as? String) == "English" },
                      "The account's language was not used the next time.")
        press("player-close")
    }

    // MARK: Help

    func testTitleRequestNeedsATitleAndSends() {
        launch()
        openProfile()
        reach(el("profile-request"))
        press("profile-request")
        shows(el("request-intro"), "Request a title")
        reach(el("request-submit"))
        press("request-submit")
        says("request-error", "Enter the title you are looking for.")
        type("The Long Way Home", into: "request-title")
        type("19", into: "request-year")
        press("request-keyboard-done")
        reach(el("request-submit"))
        press("request-submit")
        says("request-error", "Enter a four digit year")
        type("99", into: "request-year")
        press("request-keyboard-done")
        press("request-kind-documentary")
        shot("Title request")
        reach(el("request-submit"))
        press("request-submit")
        shows(el("request-sent"), "Request added")
        shows(saying("The Long Way Home"), "The requested title")
        shot("Title request sent")
        press("request-done")
        leaves(el("request-sent"), "The request page")

        reach(el("profile-about"))
        press("profile-about")
        shows(el("about-about"), "About FilmDeck")
        // The address is the one the site's own page gives, read just now.
        reach(el("about-contact-copy"))
        says("about-contact-address", "hello@filmdeck.example")
        XCTAssertFalse(saying("other@filmdeck.example").exists, "An address from another part of the page is shown.")
        press("about-contact-copy")
        XCTAssertTrue(wait(5) { self.el("about-contact-copy").label == "Copied" }, "Copying the address said nothing.")
        XCTAssertEqual(app.state, .runningForeground, "Copying the address left the app.")
        shot("About contact")
        reach(el("about-privacy"))
        shows(el("about-privacy"), "Privacy")
        reach(el("about-dmca"))
        shows(el("about-dmca"), "Rights and takedowns")
        XCTAssertEqual(app.webViews.count, 0, "About shows a web page.")
        shot("About FilmDeck")
    }

    func testSearchWithNoResultOffersARequest() {
        launch()
        tab("Search")
        type("zzzz nothing\n", into: "search-field")
        reach(el("search-request"))
        press("search-request")
        shows(el("request-title"), "Request form")
        XCTAssertEqual(el("request-title").value as? String, "zzzz nothing", "The searched words were not carried over.")
        shot("Request from search")
    }

    // MARK: Sports

    func testSportsLeaguesAndWhatIsOnNextAndOver() {
        launch()
        press("category-live")
        press("live-sports")
        says("sports-status", "4 games")
        says("sports-live", "Live now")
        says("sports-upcoming", "Up next")
        says("sports-final", "Finals")
        shows(el("game-nba-1"), "The live game")
        Thread.sleep(forTimeInterval: 1)
        shot("Sports every league")
        press("league-nfl")
        says("sports-status", "2 games")
        XCTAssertFalse(el("sports-live").exists, "A league with no live game shows Live now.")
        shows(el("game-nfl-1"), "The final")
        shows(saying("Aired on Pitch Side"), "Where the final aired")
        shot("Sports one league")
        press("league-mlb")
        says("sports-empty", "Nothing scheduled for MLB right now")
        says("sports-empty", "The schedule for this league did not answer.")
        shot("Sports empty league")
        press("live-all")
        shows(saying("Scoreboard"), "Scoreboard on All")
    }

    // MARK: Nothing under a cover

    func testNothingUnderTheTitleSheetOrItsPlayerIsExposed() {
        launch()
        tab("Search")
        type("Inception", into: "search-field")
        shows(el("poster-tt1375666"), "Inception in the results")
        XCTAssertEqual(app.textFields.count, 1, "Search should show its one field.")
        press("poster-tt1375666")
        says("detail-title", "Inception")
        XCTAssertTrue(wait(5) { self.app.textFields.count == 0 }, "A field under the title's sheet can be reached.")
        XCTAssertEqual(app.searchFields.count, 0, "A search field under the title's sheet can be reached.")
        XCTAssertFalse(el("search-field").exists, "The search field is exposed under the title's sheet.")
        XCTAssertFalse(el("search-clear").exists, "A search control is exposed under the title's sheet.")
        noTypingPlaces("under the title's sheet")
        XCTAssertEqual(app.links.count, 0, "A link is showing in the title's sheet.")
        note("Under the title sheet", "tab bars exposed: \(app.tabBars.count)")
        shot("Title sheet over search")

        press("play")
        says("player-state", "simulated playing")
        XCTAssertEqual(app.textFields.count, 0, "A field under the player can be reached.")
        XCTAssertEqual(app.searchFields.count, 0, "A search field under the player can be reached.")
        XCTAssertEqual(app.links.count, 0, "A link is showing in the player.")
        XCTAssertFalse(el("search-field").exists, "The search field is exposed under the player.")
        noTypingPlaces("under the player")
        XCTAssertFalse(el("detail-close").exists, "The sheet's close button is exposed under the player.")
        XCTAssertFalse(el("detail-title").exists, "The sheet's page is exposed under the player.")
        shot("Player over the title sheet")

        press("player-close")
        says("detail-title", "Inception")
        XCTAssertEqual(app.textFields.count, 0, "A field came back while the sheet is still up.")
        closeDetail()
        let field = el("search-field")
        XCTAssertTrue(wait(5) { field.exists && field.isHittable }, "Search did not come back after the sheet.")
        XCTAssertEqual(app.textFields.count, 1)
    }

    // MARK: Trailer

    func testTrailerLinkIsCopiedAndNothingOpens() {
        launch()
        press("feature-tt1375666")
        says("detail-title", "Inception")
        let trailer = el("detail-trailer")
        reach(trailer, tries: 14)
        shows(trailer, "Copy YouTube trailer link")
        XCTAssertEqual(trailer.value as? String, "https://www.youtube.com/watch?v=fixture_0001")
        press(trailer, "Copy YouTube trailer link")
        shows(saying("Trailer link copied"), "The copied notice")
        XCTAssertEqual(app.state, .runningForeground, "Copying the trailer link left the app.")
        XCTAssertEqual(app.webViews.count, 0, "A trailer page opened inside the app.")
        says("detail-title", "Inception")
        shot("Trailer link copied")
        closeDetail()

        // An address that is not exactly the one the service promises is never offered.
        tab("Search")
        type("Interstellar", into: "search-field")
        press("poster-tt0816692")
        says("detail-title", "Interstellar")
        reach(el("detail-report"), tries: 14)
        shows(el("detail-report"), "The end of the title's page")
        XCTAssertFalse(el("detail-trailer").exists, "A trailer that is not a plain YouTube video was offered.")
    }

    // MARK: Editions

    func testEditionChoiceFollowsTheTitleOnlyWhereTheFileHasBoth() {
        launch(["--signed-in", "--audio-tracks"])
        // One title, found by name and played from its own page each time.
        // Home's feature moves on to another title once this one has been
        // started, so pressing the feature twice plays two different titles.
        tab("Search")
        type("Inception", into: "search-field")
        press("poster-tt1375666")
        says("detail-title", "Inception")
        press("play")
        says("player-state", "simulated playing")
        says("player-title", "Inception")
        says("player-edition", "sub")
        let menu = el("player-audio")
        XCTAssertEqual(menu.value as? String, "Japanese")
        press("player-audio")
        shows(button("Sub"), "Sub in the menu")
        shot("Edition menu")
        choose(el("player-edition-dub"), "Dub")
        says("player-edition", "dub")
        XCTAssertTrue(wait(6) { (menu.value as? String) == "English" }, "Dub did not switch to English sound.")
        press("player-close")
        // Back on the title's page, and the same title is played again.
        says("detail-title", "Inception")
        Thread.sleep(forTimeInterval: 1.5)
        press("play")
        says("player-state", "simulated playing")
        says("player-title", "Inception")
        says("player-edition", "dub")
        XCTAssertTrue(wait(6) { (self.el("player-audio").value as? String) == "English" },
                      "The title's edition was not used the next time.")
        press("player-audio")
        choose(el("player-edition-sub"), "Sub")
        says("player-edition", "sub")
        XCTAssertTrue(wait(6) { (self.el("player-audio").value as? String) == "Japanese" },
                      "Sub did not switch to the original sound.")
        shot("Edition back to sub")
        press("player-close")
        app.terminate()

        // A file with one language has no editions, and none is claimed.
        launch(["--signed-in"])
        press("feature-play")
        says("player-state", "simulated playing")
        says("player-edition", "none")
        XCTAssertFalse(el("player-audio").exists, "A file with one language offers a language or edition choice.")
        press("player-close")
    }

    // MARK: News lean

    func testNewsLeanSaysWhoRatedWhatAndWhereItCameFrom() {
        launch()
        press("category-live")
        press("live-news")
        let rated = el("channel-world-desk")
        shows(rated, "World Desk")
        XCTAssertEqual(rated.value as? String, "Lean Left \u{00B7} AllSides brand rating \u{00B7} reviews disagree")
        XCTAssertEqual(el("channel-town-hall").value as? String, "Not rated")
        // A rating that is not whole is not shown at all.
        shows(el("channel-open-mic"), "Open Mic")
        XCTAssertEqual(el("channel-open-mic").value as? String ?? "", "")
        shot("News channels with lean")
        press("live-lean")
        says("lean-intro", "It is not FilmDeck's judgement, not a rating of the live channel")
        says("lean-label-world-desk", "Lean Left")
        shows(saying("Reviews disagree"), "The disagreement")
        reach(el("lean-source-world-desk"))
        says("lean-scope-world-desk", "Scope: brand rating of World Desk online coverage, not this channel.")
        says("lean-credit-world-desk", "AllSides Media Bias Rating, CC BY-NC 4.0, checked 2026-10-20")
        XCTAssertEqual(el("lean-source-world-desk").value as? String, "https://www.allsides.com/news-source/world-desk-example")
        shot("News lean rating")
        reach(el("lean-label-town-hall"))
        says("lean-label-town-hall", "Not rated")
        XCTAssertFalse(el("lean-label-open-mic").exists, "A rating that is not whole is listed.")
        reach(el("lean-explained"), tries: 10)
        says("lean-credit", "Creative Commons Attribution-NonCommercial 4.0")
        XCTAssertEqual(el("lean-license").value as? String, "https://creativecommons.org/licenses/by-nc/4.0/")
        shows(el("lean-methods"), "How AllSides rates")
        XCTAssertTrue((el("lean-explained").value as? String ?? "").hasSuffix("/news-bias"))
        XCTAssertEqual(app.state, .runningForeground, "Reading the page opened something.")
        XCTAssertEqual(app.webViews.count, 0, "The lean page shows a web page.")
        shot("News lean credit")
    }

    // MARK: Staying signed in

    // These runs keep their session the way the app does, in the Keychain,
    // and close the app for real. Only the first launch of each signs in, by
    // hand through the form. No launch after it is handed an account.
    private let kept = ["--keep-session"]

    private func firstLaunch(_ flags: [String] = [], as name: String = "mara") {
        launch(kept + ["--forget-session"] + flags)
        says("profile", "signed out")
        signIn(name)
        leaves(el("auth-heading"), "Account sheet after signing in")
        says("profile", "Profile, " + name)
    }

    // Ends the process and starts it again from nothing.
    private func reopen(_ flags: [String] = []) {
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "The app did not close.")
        launch(kept + flags)
    }

    func testClosingTheAppKeepsTheAccountSignedIn() {
        firstLaunch()
        shot("Signed in before closing")
        for round in 1...3 {
            reopen()
            says("profile", "Profile, mara")
            XCTAssertFalse(el("auth-heading").exists, "The sign-in form came up after reopening.")
            note("Reopened \(round)", words("profile"))
        }
        tab("My Stuff")
        says("stuff-scope", "Synced with mara")
        shot("Still signed in after closing three times")
        openAccount()
        says("account-name", "mara")
        XCTAssertFalse(el("auth-username").exists, "The app asked to sign in again.")
        shot("Account after reopening")
    }

    func testAFailedCheckAtLaunchKeepsTheAccount() {
        firstLaunch()
        // The account check fails on the service's side.
        reopen(["--auth-trouble"])
        says("profile", "Profile, mara")
        Thread.sleep(forTimeInterval: 3)
        says("profile", "Profile, mara")
        shot("Signed in while the account check fails")
        // Nothing can be reached at all.
        reopen(["--offline"])
        says("profile", "Profile, mara")
        Thread.sleep(forTimeInterval: 3)
        says("profile", "Profile, mara")
        shot("Signed in with no connection")
        // And the next ordinary launch is the same account, fully loaded.
        reopen()
        says("profile", "Profile, mara")
        tab("My Stuff")
        says("stuff-scope", "Synced with mara")
        openAccount()
        says("account-name", "mara")
    }

    func testSigningOutStaysSignedOutAndAnotherAccountTakesItsPlace() {
        firstLaunch()
        reopen()
        says("profile", "Profile, mara")
        openAccount()
        reach(el("account-signout"))
        press("account-signout")
        says("auth-heading", "Your films, on every device")
        press("profile-done")
        says("profile", "signed out")

        // The test service would still answer for that session, so one that
        // came back would show here as the account.
        reopen()
        says("profile", "signed out")
        Thread.sleep(forTimeInterval: 3)
        says("profile", "signed out")
        tab("My Stuff")
        says("stuff-scope", "On this iPhone")
        shot("Signed out after reopening")

        tab("Home")
        signIn("noor")
        leaves(el("auth-heading"), "Account sheet after signing in")
        says("profile", "Profile, noor")
        reopen()
        says("profile", "Profile, noor")
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(words("profile").contains("mara"), "The first account came back.")
        openAccount()
        says("account-name", "noor")
        shot("Second account after reopening")
    }

    func testASessionTheServiceEndedIsClearedAndStaysCleared() {
        firstLaunch()
        // The service no longer knows the session.
        reopen(["--session-expired"])
        says("profile", "signed out")
        shot("Signed out by the service")
        // It would take it again here, and the phone no longer has it.
        reopen()
        says("profile", "signed out")
        Thread.sleep(forTimeInterval: 3)
        says("profile", "signed out")
        openAccount()
        shows(el("auth-username"), "The sign-in form")
    }

    func testTimeAwayNeverSignsALastingSessionOut() {
        firstLaunch()
        for days in [31, 401] {
            // Opened as if it had been closed for this long.
            reopen(["--idle-days=\(days)"])
            says("profile", "Profile, mara")
            Thread.sleep(forTimeInterval: 3)
            says("profile", "Profile, mara")
            tab("My Stuff")
            says("stuff-scope", "Synced with mara")
            shot("Signed in after \(days) days away")
        }
        reopen()
        says("profile", "Profile, mara")
    }

    // An older service ended each session thirty days after the sign-in. One
    // of those is not kept past its date and does not come back.
    func testAnOlderSessionEndsOnItsDateAndNeverReturns() {
        let older = ["--legacy-session"]
        firstLaunch(older)
        reopen(older + ["--idle-days=29"])
        says("profile", "Profile, mara")
        reopen(older + ["--idle-days=31"])
        says("profile", "signed out")
        Thread.sleep(forTimeInterval: 2)
        says("profile", "signed out")
        shot("An older session after 31 days")
        reopen(older)
        says("profile", "signed out")
        Thread.sleep(forTimeInterval: 3)
        says("profile", "signed out")
    }

    // The service now keeps a session that was still good. One check with it
    // is enough: after that, time away does not end it.
    func testAnOlderSessionLastsOnceTheServiceKeepsIt() {
        firstLaunch(["--legacy-session"])
        reopen()
        says("profile", "Profile, mara")
        tab("My Stuff")
        says("stuff-scope", "Synced with mara")
        Thread.sleep(forTimeInterval: 3)
        reopen(["--idle-days=401"])
        says("profile", "Profile, mara")
        Thread.sleep(forTimeInterval: 3)
        says("profile", "Profile, mara")
        shot("An older session kept after 401 days")
    }

    // MARK: Too many devices

    func testTooManyDevicesAsksBeforeSigningOneOut() {
        launch(["--session-limit"])
        says("profile", "signed out")
        signIn()
        shows(el("auth-limit"), "The question about the oldest device")
        says("auth-limit", "as many devices as it can be")
        says("auth-limit", "Nothing is signed out unless you choose to.")
        XCTAssertFalse(el("auth-submit").exists, "Sign in can be pressed again without answering.")
        XCTAssertFalse(el("account-name").exists, "The account was signed in without asking.")
        shot("Too many devices")

        // Saying no signs in nowhere and signs no device out.
        press("auth-limit-cancel")
        leaves(el("auth-limit"), "The question after saying no")
        shows(el("auth-submit"), "Sign in")
        says("auth-heading", "Your films, on every device")
        XCTAssertFalse(el("account-name").exists, "Saying no signed in anyway.")
        shot("Too many devices, said no")

        // Asked again, and this time yes.
        type("fixture\n", into: "auth-password")
        shows(el("auth-limit"), "The question a second time")
        press("auth-limit-confirm")
        leaves(el("auth-heading"), "Account sheet after signing in")
        says("profile", "Profile, mara")
        shot("Signed in after signing the oldest device out")
    }
}
