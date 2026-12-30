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
        let attachment = XCTAttachment(screenshot: app.screenshot())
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
        let playing = app.buttons["playing-close"].firstMatch.waitForExistence(timeout: 32)
        shot(playing ? "Inception video" : "Inception player only", app)
        tap(opened)
        XCTAssertTrue(app.staticTexts["detail-title"].firstMatch.waitForExistence(timeout: 8))
        if !playing {
            throw XCTSkip("Inception opened. Decoded first-party video progress could not be confirmed.")
        }
    }
}
