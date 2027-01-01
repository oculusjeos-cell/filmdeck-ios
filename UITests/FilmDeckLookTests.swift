import XCTest

// The three looks, the profile button and its full-height sheet, the glass
// tab bar, and Report a problem.
// Everything here runs on test data. No report leaves the simulator.
final class FilmDeckLookTests: DeckCase {

    // MARK: Looks

    // Walks every main screen in one look and keeps a picture of each.
    private func tour(_ look: String, id: String, flags: [String]) {
        launch(flags + ["--seed-library"])
        Thread.sleep(forTimeInterval: 2)
        shot(look + " Home")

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

        // A title in progress opens its page, with where it stands.
        press("library-tt1375666")
        says("detail-title", "Inception")
        shows(saying("Leonardo DiCaprio"), "Cast")
        shows(el("continue-remove"), "Remove from Continue Watching")
        Thread.sleep(forTimeInterval: 1.5)
        shot(look + " Details")

        // Video stays on black with light controls in every look.
        press("play")
        says("player-state", "simulated playing")
        shot(look + " Player")
        press("player-report")
        says("report-subject", "Inception")
        shot(look + " Report over the player")
        press("report-close")
        leaves(el("report-subject"), "Report sheet")
        press("player-close")
        says("detail-title", "Inception")
        back()

        tab("Search")
        type("dune\n", into: "search-field")
        shows(el("poster-tt1160419"), "Search result")
        shot(look + " Search")

        onlyProfileButton("Search")
        openProfile()
        XCTAssertTrue(wait(4) { self.el("theme-" + id).isSelected }, look + " is not marked as the current look.")
        profileOpensFull("Search in " + look)
        Thread.sleep(forTimeInterval: 0.8)
        shot(look + " Profile")
        reach(el("profile-storage"))
        press("profile-storage")
        shows(el("storage-free"), "Storage")
        Thread.sleep(forTimeInterval: 0.6)
        shot(look + " Storage")
        back()
        press("profile-report")
        says("report-subject", "FilmDeck for iPhone")
        shot(look + " Report")
        back()
        press("profile-account")
        says("auth-heading", "Your films, on every device")
        Thread.sleep(forTimeInterval: 0.8)
        shot(look + " Account")
        press("profile-done")
        leaves(el("auth-heading"), "Profile sheet")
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

    // Profile opens at its full height every time, from a fresh start, after
    // Done, after a drag and after a page inside it.
    func testProfileOpensFullEveryTimeAndDragsAway() {
        launch()
        let screen = app.windows.firstMatch.frame.height
        openProfile()
        profileOpensFull("Home, first time")
        Thread.sleep(forTimeInterval: 0.8)
        shot("Profile full height")
        dragSheetAway("Profile")
        leaves(el("profile-account"), "Profile after dragging it down")
        shot("Home after dragging Profile away")

        // Quick opens and closes leave nothing stuck on screen.
        openProfile()
        profileOpensFull("Home, after a drag")
        press("profile-done")
        leaves(el("profile-account"), "Profile")
        openProfile()
        press("profile-account")
        says("auth-heading", "Your films, on every device")
        let account = app.navigationBars["Account"].firstMatch
        shows(account, "Account title bar")
        XCTAssertTrue(wait(4) { account.frame.minY < screen * 0.2 }, "Account is not at full height.")
        shot("Account full height")
        press("profile-done")
        leaves(el("auth-heading"), "Account")
        openProfile()
        profileOpensFull("Home, after Account")
        press("profile-done")
        leaves(el("profile-account"), "Profile")
        shows(el("feature-tt1375666"), "Home")
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing.")
    }

    func testPlainTransitionsWhenMotionIsReduced() {
        launch(["--reduce-motion"])
        onlyProfileButton("Home")
        let button = el("profile")
        let rest = button.frame
        openProfile()
        shot("Reduced motion Profile")
        press("profile-done")
        leaves(el("profile-account"), "Profile")
        resting(button, at: rest, after: "Done with motion reduced")
        openProfile()
        dragSheetAway("Profile")
        leaves(el("profile-account"), "Profile after dragging it down")
        resting(button, at: rest, after: "a drag with motion reduced")
        openAccount()
        says("auth-heading", "Your films, on every device")
        shot("Reduced motion Account")
        press("profile-done")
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
        shows(el("feature-play"), "Home after the player")
    }

    // MARK: Profile

    // Once its sheet is gone the button is back where it was and can be pressed.
    private func resting(_ button: XCUIElement, at place: CGRect, after way: String,
                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(wait(5) { button.exists && button.isHittable },
                      "The profile button is out of reach after \(way).", file: file, line: line)
        let now = button.frame
        note("Profile button after " + way, "\(now), was \(place)")
        XCTAssertTrue(abs(now.midX - place.midX) < 1 && abs(now.midY - place.midY) < 1 && abs(now.width - place.width) < 1,
                      "The profile button moved after \(way): \(now), was \(place).", file: file, line: line)
    }

    // One short run for the eye: Profile grows out of its button, Done sends
    // it back into the button, and so does a drag down. Nothing else happens.
    func testProfileShrinksBackIntoItsButton() {
        launch()
        onlyProfileButton("Home")
        let button = el("profile")
        let rest = button.frame
        shot("Profile button at rest")

        button.tap()
        shot("Profile growing out of its button")
        shows(el("profile-account"), "Profile")
        Thread.sleep(forTimeInterval: 1)
        shot("Profile open")
        press("profile-done")
        shot("Profile shrinking after Done")
        leaves(el("profile-account"), "Profile after Done")
        resting(button, at: rest, after: "Done")
        Thread.sleep(forTimeInterval: 0.6)
        shot("Profile closed by Done")

        button.tap()
        shows(el("profile-account"), "Profile the second time")
        Thread.sleep(forTimeInterval: 1)
        dragSheetAway("Profile")
        leaves(el("profile-account"), "Profile after the drag")
        resting(button, at: rest, after: "the drag")
        Thread.sleep(forTimeInterval: 0.6)
        shot("Profile closed by the drag")

        // A title does the same: its sheet grows out of what was tapped and
        // goes back into it, by Close and by a drag. Test data only.
        let feature = el("feature-tt1375666")
        let place = feature.frame
        feature.tap()
        shot("Title sheet growing out of its card")
        says("detail-title", "Inception")
        detailOpensFull("the feature")
        Thread.sleep(forTimeInterval: 1)
        shot("Title sheet open")
        el("detail-close").tap()
        shot("Title sheet shrinking after Close")
        leaves(el("detail-title"), "The title's sheet after Close")
        rests(feature, at: place, after: "Close")
        Thread.sleep(forTimeInterval: 0.6)
        shot("Title sheet closed by Close")

        feature.tap()
        says("detail-title", "Inception")
        Thread.sleep(forTimeInterval: 1)
        dragDetailAway()
        rests(feature, at: place, after: "the drag")
        shot("Title sheet closed by the drag")
    }

    // Every tab has the one button. Its sheet shows who is using the app and
    // closes back by Done on one tab and by a drag on the next.
    private func profileOnEveryTab(_ who: String, label: String, row: String) {
        for (step, name) in (Self.tabNames + ["Home"]).enumerated() {
            tab(name)
            onlyProfileButton(name)
            says("profile", label)
            let button = el("profile")
            let rest = button.frame
            button.tap()
            shows(el("profile-account"), "Profile on " + name)
            says("profile-account", row)
            profileOpensFull(name)
            XCTAssertEqual(app.navigationBars.matching(identifier: "Profile").count, 1, "Profile is not the one sheet on \(name).")
            XCTAssertEqual(app.webViews.count, 0, "Profile shows a web page on \(name).")
            Thread.sleep(forTimeInterval: 0.8)
            shot("\(who) Profile on \(name), step \(step + 1)")
            let way = step % 2 == 0 ? "Done" : "a drag"
            if step % 2 == 0 { press("profile-done") } else { dragSheetAway("Profile") }
            leaves(el("profile-account"), "Profile on \(name) after \(way)")
            resting(button, at: rest, after: "\(way) on \(name)")
            Thread.sleep(forTimeInterval: 0.6)
            shot("\(who) \(name) after \(way), step \(step + 1)")
        }
    }

    func testOneProfileButtonOnEveryTabAsGuest() {
        launch()
        profileOnEveryTab("Guest", label: "Profile, signed out", row: "Sign in")
    }

    func testOneProfileButtonOnEveryTabSignedIn() {
        launch(["--signed-in"])
        says("profile", "Profile, mara")
        profileOnEveryTab("Signed in", label: "Profile, mara", row: "Account, mara")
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
        shows(el("feature-play"), "Home after the player")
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
        shows(el("feature-play"), "Home after the player")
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

    func testProfileReportIsAboutTheApp() {
        launch()
        openProfile()
        press("profile-report")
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
        shows(el("profile-account"), "Profile after the report")
        press("profile-done")
        leaves(el("profile-account"), "Profile sheet")
    }

    func testOfflineReportSaysSoAndKeepsWords() {
        launch(["--offline"])
        openProfile()
        press("profile-report")
        type("Nothing loads", into: "report-notes")
        hideKeyboard()
        press("report-submit")
        says("report-error", "Check your connection and try again.")
        XCTAssertTrue(notes.contains("Nothing loads"), "The words were lost after a failure: \"\(notes)\"")
        XCTAssertFalse(el("report-sent").exists, "A failed report was shown as sent.")
        shot("App report offline")
    }
}
