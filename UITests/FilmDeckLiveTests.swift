import XCTest

// Real media from the real service, as a guest. These runs cannot sign in,
// save, import or send a report: every change is refused inside the app.
// When a remote source fails, the state is captured and logged, never hidden.
final class FilmDeckLiveTests: DeckCase {

    override func setUp() {
        super.setUp()
        // Real sources can take a while, and a failed one gets a second server.
        executionTimeAllowance = 600
    }

    // Waits until the player is playing or has given up, and returns its state.
    private func settle(_ name: String, within seconds: TimeInterval) -> String {
        var seen: [String] = []
        _ = wait(seconds) {
            let now = self.playerState
            if now != seen.last { seen.append(now) }
            return now.hasSuffix(" playing") || now.contains(" failed ")
        }
        note(name + " states", seen.joined(separator: " > ") + " | direct: " + words("player-direct"))
        return playerState
    }

    // A remote failure is captured, logged and given one other server.
    private func recover(_ name: String, from state: String) throws -> String {
        guard state.contains(" failed ") else { return state }
        shot(name + " failed")
        note(name + " failure", state + " | shown as: " + words("player-error"))
        if state.contains(" failed local ") {
            XCTFail("The player itself failed for \(name): \(state)")
            return state
        }
        let other = el("player-other-server")
        if other.exists {
            other.tap()
            let next = settle(name + " other server", within: 90)
            if next.hasSuffix(" playing") { return next }
            shot(name + " failed on another server")
            note(name + " second failure", next + " | shown as: " + words("player-error"))
        }
        throw XCTSkip("The remote source did not play \(name): \(state)")
    }

    // Checks the controls every player shares: moving clock, pause, a jump
    // forward, sound, landscape and close. No page from the site may show.
    private func exercise(_ name: String, engine: String) {
        XCTAssertEqual(app.links.count, 0, "A web link is showing in the player.")
        XCTAssertEqual(app.textFields.count, 0, "A web form is showing in the player.")
        checkPicture(name, engine: engine, when: "upright")
        let first = playerSeconds
        let moving = wait(30) { self.playerSeconds > first + 1 }
        note(name + " clock", "From \(first) to \(playerSeconds) seconds.")
        shot(name + " playing")
        XCTAssertTrue(moving, "The clock is not moving for \(name).")

        // Pause is pressed while the player says it is playing, so the press
        // can only mean pause.
        says("player-state", engine + " playing", within: 15)
        press("player-toggle")
        says("player-state", engine + " paused", within: 15)
        // An outside source can take a moment, or a second request, to stop.
        // The clock has to come to rest in time, and then it must stay put.
        let pressed = Date()
        var rested = false
        while !rested && Date().timeIntervalSince(pressed) < 12 {
            let before = playerSeconds
            Thread.sleep(forTimeInterval: 2)
            rested = playerSeconds == before
        }
        note(name + " pause", "Clock at rest \(rested) after \(Int(Date().timeIntervalSince(pressed))) seconds, "
             + "requests sent again: \(words("player-repeats")).")
        XCTAssertTrue(rested, "The clock kept moving after pause for \(name).")
        says("player-state", engine + " paused", within: 5)
        let held = playerSeconds
        Thread.sleep(forTimeInterval: 3)
        XCTAssertLessThanOrEqual(abs(playerSeconds - held), 1, "The clock moved while paused.")
        shot(name + " paused")

        let forward = el("player-forward")
        if forward.exists, forward.isEnabled {
            forward.tap()
            XCTAssertTrue(wait(12) { self.playerSeconds >= held + 8 }, "Forward did not move ahead for \(name).")
        } else {
            note(name + " seeking", "This source did not offer seeking.")
        }
        says("player-mute", "Mute")
        press("player-mute")
        says("player-mute", "Turn sound on")
        press("player-mute")

        press("player-toggle")
        says("player-state", engine + " playing", within: 30)
        note(name + " play again", "Requests sent again so far: \(words("player-repeats")).")
        rotate(.landscapeLeft)
        shot(name + " landscape")
        rotate(.portrait)
        shot(name + " portrait")
        checkPicture(name, engine: engine, when: "upright again")
    }

    // An outside source is framed wider than tall even with the phone upright,
    // so it has no reason to ask for the phone to be turned. Whether its own
    // prompt shows can only be seen in the screenshots.
    private func checkPicture(_ name: String, engine: String, when: String) {
        guard engine == "web" else { return }
        let frame = words("player-surface")
        let sides = frame.components(separatedBy: " by ").compactMap { Int($0) }
        note(name + " picture " + when, frame)
        XCTAssertTrue(sides.count == 2 && sides[0] > sides[1],
                      "The picture for \(name) is not wider than tall when \(when): \(frame)")
    }

    // FilmDeck's own copy of Inception plays in the native player.
    func testIsolatedGuestPlayback() throws {
        launch(live: true)
        says("account", "Sign in")
        press("feature-tt1375666")
        says("detail-title", "Inception")
        press("play")
        says("player-title", "Inception")
        var state = settle("Inception", within: 100)
        shot("Inception first state")
        state = try recover("Inception", from: state)
        if !state.hasSuffix(" playing") {
            shot("Inception never settled")
            XCTFail("Inception neither played nor failed in time: \(state)")
            return
        }
        if state.hasPrefix("web") {
            let why = words("player-direct")
            if why.hasPrefix("native-") {
                XCTFail("FilmDeck's own copy of Inception was offered but did not play: \(why)")
                return
            }
            throw XCTSkip("FilmDeck's own copy of Inception was not offered (\(why)), so the outside source played.")
        }
        XCTAssertEqual(state, "native playing")
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing in the native player.")
        exercise("Inception", engine: "native")
        press("player-close")
        says("detail-title", "Inception")
        // The account button lives on Home.
        back()
        says("account", "Sign in")
    }

    private func openFromSearch(_ title: String, id: String) {
        tab("Search")
        type(title + "\n", into: "search-field")
        shows(el("poster-" + id), title + " in Search", within: 30)
        press("poster-" + id)
    }

    // Plays one exact episode and checks it in whichever player it lands in.
    private func watchEpisode(_ name: String, heading: String) throws {
        says("player-title", heading)
        var state = settle(name, within: 100)
        shot(name + " first state")
        state = try recover(name, from: state)
        if !state.hasSuffix(" playing") {
            shot(name + " never settled")
            XCTFail("\(name) neither played nor failed in time: \(state)")
            return
        }
        let engine = String(state.dropLast(" playing".count))
        note(name + " engine", engine)
        exercise(name, engine: engine)
        says("player-title", heading)
        press("player-close")
    }

    // Breaking Bad season 2 episode 3 opens the exact episode.
    func testEpisodeOpensExactPlayer() throws {
        launch(live: true)
        press("category-tv")
        if el("feature-tt0903747").waitForExistence(timeout: 8) {
            press("feature-tt0903747")
        } else {
            openFromSearch("Breaking Bad", id: "tt0903747")
        }
        says("detail-title", "Breaking Bad")
        shows(el("season-menu"), "Seasons", within: 30)
        press("season-menu")
        press(button("Season 2"), "Season 2")
        reach(el("episode-2-3"))
        press("episode-2-3")
        try watchEpisode("Breaking Bad S2 E3", heading: "Breaking Bad \u{00B7} S2 E3")
        shows(el("episode-2-3"), "Episode list after closing")
    }

    // King of the Hill has no copy of its own, so it plays from the outside source.
    func testProtectedSourceEpisode() throws {
        launch(live: true)
        openFromSearch("King of the Hill", id: "tt0118375")
        says("detail-title", "King of the Hill")
        says("play", "S1 E1", within: 30)
        press("play")
        try watchEpisode("King of the Hill S1 E1", heading: "King of the Hill \u{00B7} S1 E1")
        shows(el("play"), "Details after closing")
    }

    // A live run can open the report form but never sends one.
    func testLiveRunNeverSendsAReport() {
        launch(live: true)
        press("settings")
        shows(el("settings-account"), "Settings")
        expandSheet("Settings")
        press("settings-report")
        says("report-subject", "FilmDeck for iPhone")
        press("report-submit")
        says("report-error", "Reports are turned off in this run.")
        XCTAssertFalse(el("report-sent").exists, "A live run sent a report.")
        shot("Live report refused")
    }
}
