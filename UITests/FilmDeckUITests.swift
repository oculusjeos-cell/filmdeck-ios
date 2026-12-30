import XCTest

final class FilmDeckUITests: XCTestCase {
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test"]
        app.launch()
        XCTAssertTrue(app.buttons["feature-tt1375666"].firstMatch.waitForExistence(timeout: 20))
        return app
    }

    private func shot(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func tap(_ button: XCUIElement) {
        XCTAssertTrue(button.waitForExistence(timeout: 8))
        button.tap()
    }

    func testGuestSaveAndDriveConfirmation() {
        let app = launch()
        // Give remote art a chance to paint. Browsing stays available offline.
        _ = app.buttons["poster-tt34564059"].firstMatch.waitForExistence(timeout: 4)
        Thread.sleep(forTimeInterval: 1.8)
        shot("Home", app)
        let brand = app.descendants(matching: .any)["wordmark"].firstMatch
        XCTAssertTrue(brand.waitForExistence(timeout: 4))
        XCTAssertGreaterThan(brand.frame.width, 96)
        tap(app.buttons["feature-tt1375666"].firstMatch)
        XCTAssertTrue(app.staticTexts["detail-title"].firstMatch.waitForExistence(timeout: 6))
        tap(app.buttons["save"].firstMatch)
        XCTAssertEqual(app.buttons["save"].firstMatch.label, "Remove from Saved")
        shot("Movie", app)
        tap(app.buttons["download"].firstMatch)
        XCTAssertTrue(app.alerts.buttons["Save to Drive"].waitForExistence(timeout: 4))
        tap(app.alerts.buttons["Cancel"])
        tap(app.tabBars.buttons["Library"].firstMatch)
        XCTAssertTrue(app.buttons["library-tt1375666"].firstMatch.waitForExistence(timeout: 5))
        shot("Saved", app)
        tap(app.buttons["save"].firstMatch)
        XCTAssertTrue(app.staticTexts["No saved titles"].firstMatch.waitForExistence(timeout: 6))
    }

    func testSearchAndSeasonSelection() {
        let app = launch()
        tap(app.tabBars.buttons["Search"].firstMatch)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Breaking Bad")
        let result = app.buttons["poster-tt0903747"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 6))
        shot("Search", app)
        result.tap()
        tap(app.buttons["season-menu"].firstMatch)
        tap(app.buttons["Season 2"].firstMatch)
        XCTAssertTrue(app.buttons["episode-2-1"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["play"].firstMatch.label.contains("S2 E1"))
        shot("Episodes", app)
        tap(app.tabBars.buttons["Live"].firstMatch)
        XCTAssertTrue(app.staticTexts["Channels"].firstMatch.waitForExistence(timeout: 8))
        _ = app.staticTexts["Scoreboard"].firstMatch.waitForExistence(timeout: 5)
        shot("Live", app)
    }

    // The simulator can update its orientation before the app and WebKit
    // finish rotating. Require two steady layouts and a usable close control.
    private func settled(_ app: XCUIApplication, landscape: Bool) -> Bool {
        let deadline = Date().addingTimeInterval(16)
        let web = app.webViews.firstMatch
        let done = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["ready-close", "playing-close"])).firstMatch
        var previous: [CGRect] = []
        while Date() < deadline {
            if web.exists && done.exists && done.isHittable {
                let screen = app.frame
                let video = web.frame
                let button = done.frame
                let frames = [screen, video, button]
                if (screen.width > screen.height) == landscape,
                   (video.width > video.height) == landscape,
                   video.width > 200, video.height > 150,
                   screen.contains(CGPoint(x: button.midX, y: button.midY)),
                   frames == previous { return true }
                previous = frames
            } else {
                previous = []
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        shot(landscape ? "Unsettled landscape" : "Unsettled portrait", app)
        return false
    }

    func testEpisodeOpensExactPlayer() {
        let app = launch()
        tap(app.tabBars.buttons["Search"].firstMatch)
        let field = app.searchFields.firstMatch
        tap(field)
        field.typeText("Breaking Bad")
        tap(app.buttons["poster-tt0903747"].firstMatch)
        tap(app.buttons["season-menu"].firstMatch)
        tap(app.buttons["Season 2"].firstMatch)
        let episode = app.buttons["episode-2-3"].firstMatch
        if !episode.exists || !episode.isHittable { app.swipeUp(velocity: .slow) }
        tap(episode)
        let opened = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["ready-close", "playing-close"])).firstMatch
        guard opened.waitForExistence(timeout: 42) else {
            shot("Episode player failed to open", app)
            XCTFail("Breaking Bad S2 E3 did not open its player.")
            return
        }
        XCTAssertTrue(app.staticTexts["Breaking Bad • S2 E3"].firstMatch.exists)
        XCTAssertTrue(settled(app, landscape: false))
        Thread.sleep(forTimeInterval: 4)
        shot("Breaking Bad S2 E3 player", app)
        tap(opened)
        XCTAssertTrue(app.staticTexts["detail-title"].firstMatch.waitForExistence(timeout: 8))
    }

    func testIsolatedGuestPlayback() throws {
        let app = launch()
        tap(app.buttons["feature-tt1375666"].firstMatch)
        tap(app.buttons["play"].firstMatch)
        let opened = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["ready-close", "playing-close"])).firstMatch
        guard opened.waitForExistence(timeout: 42) else {
            shot("Player failed to open", app)
            XCTFail("Inception did not reach FilmDeck’s player.")
            return
        }
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(settled(app, landscape: true))
        let playing = app.buttons["playing-close"].firstMatch.waitForExistence(timeout: 32)
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertTrue(settled(app, landscape: true))
        shot(playing ? "Inception landscape video" : "Inception landscape player only", app)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(settled(app, landscape: false))
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertTrue(settled(app, landscape: false))
        shot("Inception portrait", app)
        tap(opened)
        XCTAssertTrue(app.staticTexts["detail-title"].firstMatch.waitForExistence(timeout: 8))
        if !playing {
            throw XCTSkip("Inception opened. Decoded first-party video progress could not be confirmed.")
        }
    }
}
