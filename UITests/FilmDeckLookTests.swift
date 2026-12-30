import XCTest

// The three looks, the glass sheets and tab bar, and Report a problem.
// Everything here runs on test data. No report leaves the simulator.
final class FilmDeckLookTests: DeckCase {

    // MARK: Looks

    // Walks every main screen in one look and keeps a picture of each.
    private func tour(_ look: String, id: String, flags: [String]) {
        launch(flags + ["--seed-library"])
        Thread.sleep(forTimeInterval: 2)
        shot(look + " Home")

        press("feature-tt1375666")
        says("detail-title", "Inception")
        shows(saying("Leonardo DiCaprio"), "Cast")
        Thread.sleep(forTimeInterval: 1.5)
        shot(look + " Details")
        back()

        tab("Browse")
        shows(el("group-movies"), "Browse groups")
        Thread.sleep(forTimeInterval: 1)
        shot(look + " Browse")

        tab("My Stuff")
        shows(el("library-tt1160419"), "Saved titles")
        shot(look + " My Stuff")
        press("stuff-watching")
        shows(el("library-tt1375666"), "Continue list")
        shot(look + " Continue")

        tab("Search")
        type("dune\n", into: "search-field")
        shows(el("poster-tt1160419"), "Search result")
        shot(look + " Search")

        press("account")
        says("auth-heading", "Your films, on every device")
        shot(look + " Account")
        press("panel-done")
        leaves(el("auth-heading"), "Account sheet")

        press("settings")
        shows(el("settings-account"), "Settings")
        XCTAssertTrue(wait(4) { self.el("theme-" + id).isSelected }, look + " is not marked as the current look.")
        shot(look + " Settings")
        expandSheet("Settings")
        press("settings-report")
        says("report-subject", "FilmDeck for iPhone")
        shot(look + " Report")
        back()
        press("panel-done")
        leaves(el("settings-account"), "Settings sheet")

        // Video stays on black with light controls in every look.
        tab("Home")
        press("feature-play")
        says("player-state", "simulated playing")
        shot(look + " Player")
        press("player-report")
        says("report-subject", "Inception")
        shot(look + " Report over the player")
        press("report-close")
        leaves(el("report-subject"), "Report sheet")
        press("player-close")
        shows(el("feature-tt1375666"), "Home after the player")
    }

    func testMidnightLookOnEveryScreen() {
        tour("Midnight", id: "midnight", flags: [])
    }

    func testDarkLookOnEveryScreen() {
        tour("Dark", id: "dark", flags: ["--theme-dark"])
    }

    func testLightLookOnEveryScreen() {
        tour("Light", id: "light", flags: ["--theme-light"])
    }

    // MARK: Glass

    func testTabBarShrinksOnScrollAndReturns() {
        launch()
        let bar = app.tabBars.firstMatch
        shows(bar, "Tab bar")
        XCTAssertTrue(tabReachable("My Stuff"), "My Stuff is not in the tab bar.")
        let full = bar.frame
        shot("Tab bar full")

        app.swipeUp()
        app.swipeUp()
        let shrunk = wait(4) {
            !self.tabReachable("My Stuff") || self.app.tabBars.firstMatch.frame.width < full.width - 40
        }
        note("Tab bar", "Full \(full), after scrolling \(app.tabBars.firstMatch.frame), My Stuff reachable \(tabReachable("My Stuff")).")
        shot("Tab bar shrunk")
        XCTAssertTrue(shrunk, "The tab bar did not shrink while the page scrolled down.")

        // The bar comes back by scrolling up, or by one tap on what is left
        // of it. Which one worked is written down, and it has to come back.
        var scrolls = 0
        while scrolls < 4 && !allTabsReachable {
            app.swipeDown()
            scrolls += 1
            _ = wait(2) { self.allTabsReachable }
        }
        var way = "scrolling up \(scrolls) time(s)"
        if !allTabsReachable {
            shot("Tab bar still small at the top")
            way = "\(restoreTabs()), after \(scrolls) scrolls up did not open it"
        }
        note("Tab bar return", "Came back by " + way + ".")
        XCTAssertTrue(wait(5) { self.allTabsReachable }, "The tab bar did not come back by scrolling up or by a tap.")
        shot("Tab bar returned")

        // From the small bar, another tab is one easy step away: a tap on the
        // small bar opens it, and the next tap changes tab.
        app.swipeUp()
        app.swipeUp()
        XCTAssertTrue(wait(4) { !self.allTabsReachable }, "The tab bar did not shrink the second time.")
        let opened = restoreTabs()
        note("Tab bar from small", "Opened by " + opened + ".")
        XCTAssertTrue(opened.hasPrefix("a tap"), "A tap on the small tab bar did not open it: \(opened).")
        tab("Search")
        shows(el("search-field"), "Search after leaving the small tab bar")
        tab("Home")
        // Home keeps its place in the page, so its top is a scroll away.
        let home = app.tabBars.buttons["Home"].firstMatch
        let chosen = wait(3) { home.exists && home.isSelected }
        // The film at the top of Home is only on Home, so finding it proves the tab.
        let hero = el("feature-tt1375666")
        var rises = 0
        while rises < 6 && !(hero.exists && hero.isHittable) {
            app.swipeDown()
            rises += 1
        }
        note("Home after the small tab bar",
             "Marked as chosen \(chosen), search field showing \(el("search-field").exists), top back after \(rises) scroll(s) up.")
        shot("Home after the small tab bar")
        shows(hero, "Top of Home")
        XCTAssertTrue(hero.isHittable, "The top of Home did not come back after \(rises) scrolls up.")
    }

    func testSheetsOpenCompactGrowAndDragAway() {
        launch()
        let screen = app.windows.firstMatch.frame.height
        press("settings")
        shows(el("settings-account"), "Settings")
        let bar = app.navigationBars["Settings"].firstMatch
        shows(bar, "Settings title bar")
        let compact = bar.frame.minY
        XCTAssertGreaterThan(compact, screen * 0.3, "Settings did not open at its compact size.")
        shot("Settings compact")
        expandSheet("Settings")
        XCTAssertTrue(wait(4) { bar.frame.minY < compact - 100 }, "Settings did not grow to its tall size.")
        shot("Settings tall")
        dragSheetAway("Settings")
        leaves(el("settings-account"), "Settings after dragging it down")
        shot("Home after dragging Settings away")

        // Quick opens and closes leave nothing stuck on screen.
        press("settings")
        press("panel-done")
        leaves(el("settings-account"), "Settings")
        press("account")
        says("auth-heading", "Your films, on every device")
        let tall = app.navigationBars["Account"].firstMatch
        shows(tall, "Account title bar")
        XCTAssertLessThan(tall.frame.minY, screen * 0.25, "Account did not open tall for typing.")
        press("panel-done")
        leaves(el("auth-heading"), "Account")
        press("settings")
        shows(el("settings-account"), "Settings again")
        press("panel-done")
        leaves(el("settings-account"), "Settings")
        shows(el("feature-tt1375666"), "Home")
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing.")
    }

    func testPlainTransitionsWhenMotionIsReduced() {
        launch(["--reduce-motion"])
        press("settings")
        shows(el("settings-account"), "Settings")
        shot("Reduced motion Settings")
        press("panel-done")
        leaves(el("settings-account"), "Settings")
        press("account")
        says("auth-heading", "Your films, on every device")
        shot("Reduced motion Account")
        press("panel-done")
        leaves(el("auth-heading"), "Account")
        press("feature-play")
        says("player-state", "simulated playing")
        shot("Reduced motion Player")
        press("player-report")
        says("report-subject", "Inception")
        shot("Reduced motion Report")
        press("report-close")
        leaves(el("report-subject"), "Report sheet")
        press("player-close")
        shows(el("feature-tt1375666"), "Home after the player")
    }

    // MARK: Report a problem

    private func hideKeyboard() {
        let done = el("report-keyboard-done")
        if done.waitForExistence(timeout: 2), done.isHittable { done.tap() }
    }

    private var notes: String { el("report-notes").value as? String ?? "" }

    func testPlayerReportKeepsWordsAfterFailureThenSends() {
        launch(["--report-down"])
        press("feature-play")
        says("player-title", "Inception")
        says("player-state", "simulated playing")
        press("player-report")
        says("report-subject", "Inception")
        // The picture holds while the form is up.
        says("player-state", "simulated paused")
        shows(saying("state=paused"), "Player facts in What is sent")
        shows(saying("FilmDeck iOS"), "App version in What is sent")
        shot("Player report compact")
        expandSheet("Report a problem")

        press("report-reason-1")
        XCTAssertTrue(wait(4) { self.el("report-reason-1").isSelected }, "The second reason was not selected.")
        type("Stops after ten minutes", into: "report-notes")
        hideKeyboard()
        shot("Player report filled in")

        press("report-submit")
        says("report-error", "Reports cannot be saved right now. Try again soon.")
        XCTAssertFalse(el("report-sent").exists, "A failed report was shown as sent.")
        XCTAssertTrue(notes.contains("Stops after ten minutes"), "The words were lost after a failure: \"\(notes)\"")
        XCTAssertTrue(el("report-reason-1").isSelected, "The reason was lost after a failure.")
        shot("Player report failed, words kept")

        press("report-submit")
        shows(el("report-sent"), "Report sent")
        says("report-receipt", "fixture00002")
        note("Player report receipt", words("report-receipt"))
        shot("Player report sent")
        press("report-done")
        leaves(el("report-sent"), "Report sheet")
        says("player-title", "Inception")
        says("player-state", "simulated paused")
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing in the player.")
        press("player-close")
        shows(el("feature-tt1375666"), "Home after the player")
    }

    func testFailedPlayerOffersReportAndRetry() {
        launch(["--player-down"])
        press("feature-play")
        says("player-state", "simulated failed remote source-down")
        says("player-error", "This title is not available right now.")
        shows(el("player-retry"), "Try again")
        shot("Player failed")

        press("player-report")
        says("report-subject", "Inception")
        shows(saying("state=failed remote source-down"), "Failure facts in What is sent")
        shot("Report from a failed player")
        expandSheet("Report a problem")
        press("report-submit")
        shows(el("report-sent"), "Report sent")
        says("report-receipt", "fixture00001")
        press("report-done")
        leaves(el("report-sent"), "Report sheet")

        press("player-retry")
        says("player-state", "simulated playing")
        shot("Player after Try again")
        press("player-close")
        shows(el("feature-tt1375666"), "Home after the player")
    }

    func testTitleReportNamesTheExactEpisode() {
        launch()
        press("category-tv")
        press("feature-tt0903747")
        says("detail-title", "Breaking Bad")
        press("season-menu")
        press(button("Season 2"), "Season 2")
        reach(el("episode-more-2-3"))
        press("episode-more-2-3")
        press(button("Select S2 E3"), "Select episode")
        says("play", "S2 E3")

        reach(el("detail-report"), tries: 14)
        press("detail-report")
        says("report-subject", "Breaking Bad \u{00B7} S2 E3")
        shot("Episode report")
        expandSheet("Report a problem")
        press("report-reason-2")
        press("report-submit")
        shows(el("report-sent"), "Report sent")
        says("report-receipt", "fixture00001")
        shot("Episode report sent")
        press("report-done")
        leaves(el("report-sent"), "Report sheet")
        shows(el("detail-report"), "Details after the report")
    }

    func testSettingsReportIsAboutTheApp() {
        launch()
        press("settings")
        shows(el("settings-account"), "Settings")
        expandSheet("Settings")
        press("settings-report")
        says("report-subject", "FilmDeck for iPhone")
        shows(saying("Account or sync"), "App reasons")
        press("report-reason-3")
        XCTAssertTrue(wait(4) { self.el("report-reason-3").isSelected }, "The reason was not selected.")
        type("Search shows nothing", into: "report-notes")
        hideKeyboard()
        shot("App report")
        press("report-submit")
        shows(el("report-sent"), "Report sent")
        says("report-receipt", "fixture00001")
        shot("App report sent")
        press("report-done")
        shows(el("settings-account"), "Settings after the report")
        press("panel-done")
        leaves(el("settings-account"), "Settings sheet")
    }

    func testOfflineReportSaysSoAndKeepsWords() {
        launch(["--offline"])
        press("settings")
        shows(el("settings-account"), "Settings")
        expandSheet("Settings")
        press("settings-report")
        type("Nothing loads", into: "report-notes")
        hideKeyboard()
        press("report-submit")
        says("report-error", "Check your connection and try again.")
        XCTAssertTrue(notes.contains("Nothing loads"), "The words were lost after a failure: \"\(notes)\"")
        XCTAssertFalse(el("report-sent").exists, "A failed report was shown as sent.")
        shot("App report offline")
    }
}
