import UIKit
import XCTest

// Shared steps for every FilmDeck UI test. Elements are found by their
// identifier whatever their type, so a control can change shape without
// breaking a test.
class DeckCase: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        // A system sheet never belongs in these runs. Decline it and carry on.
        addUIInterruptionMonitor(withDescription: "System prompt") { prompt in
            for name in ["Not Now", "Don\u{2019}t Save", "Don't Save", "Cancel", "Close"] {
                let choice = prompt.buttons[name]
                if choice.exists {
                    choice.tap()
                    return true
                }
            }
            return false
        }
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        app?.terminate()
        super.tearDown()
    }

    // Fixture runs answer every request from test data. Live runs use the
    // real service as a guest and cannot change anything.
    func launch(_ flags: [String] = [], live: Bool = false) {
        let fresh = XCUIApplication()
        fresh.launchArguments = [live ? "--ui-live" : "--ui-test"] + flags
        fresh.launch()
        app = fresh
        XCTAssertTrue(el("feature-tt1375666").waitForExistence(timeout: 30), "Home did not appear.")
    }

    func el(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@", id)).firstMatch
    }

    func saying(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    // A button by its words, leaving out controls that share those words.
    func button(_ label: String, not ids: [String] = []) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@ AND NOT (identifier IN %@)", label, ids)).firstMatch
    }

    func wait(_ seconds: TimeInterval, until check: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if check() { return true }
            Thread.sleep(forTimeInterval: 0.3)
        }
        return check()
    }

    func shows(_ element: XCUIElement, _ what: String, within seconds: TimeInterval = 10,
               file: StaticString = #filePath, line: UInt = #line) {
        if !element.waitForExistence(timeout: seconds) {
            shot("Missing " + what)
            XCTFail(what + " did not appear.", file: file, line: line)
        }
    }

    func leaves(_ element: XCUIElement, _ what: String, within seconds: TimeInterval = 10,
                file: StaticString = #filePath, line: UInt = #line) {
        if !wait(seconds, until: { !element.exists }) {
            shot("Still showing " + what)
            XCTFail(what + " did not go away.", file: file, line: line)
        }
    }

    // Scrolls until the element can be touched.
    func reach(_ element: XCUIElement, tries: Int = 7) {
        var left = tries
        while left > 0 && !(element.exists && element.isHittable) {
            app.swipeUp(velocity: .slow)
            left -= 1
        }
    }

    func press(_ id: String, file: StaticString = #filePath, line: UInt = #line) {
        let control = el(id)
        shows(control, id, file: file, line: line)
        if !control.isHittable { reach(control) }
        control.tap()
    }

    func press(_ control: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        shows(control, what, file: file, line: line)
        if !control.isHittable { reach(control) }
        control.tap()
    }

    func type(_ text: String, into id: String, file: StaticString = #filePath, line: UInt = #line) {
        let field = el(id)
        shows(field, id, file: file, line: line)
        field.tap()
        field.typeText(text)
    }

    func tab(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        press(app.tabBars.buttons[name].firstMatch, name + " tab", file: file, line: line)
    }

    func back(file: StaticString = #filePath, line: UInt = #line) {
        press(app.navigationBars.buttons.element(boundBy: 0), "Back", file: file, line: line)
    }

    func words(_ id: String) -> String {
        let element = el(id)
        return element.exists ? element.label : ""
    }

    func says(_ id: String, _ expected: String, within seconds: TimeInterval = 10,
              file: StaticString = #filePath, line: UInt = #line) {
        if !wait(seconds, until: { self.words(id).contains(expected) }) {
            shot("Wrong words in " + id)
            XCTFail("\(id) says \"\(words(id))\", not \"\(expected)\".", file: file, line: line)
        }
    }

    // The whole screen, which stays right side up in landscape.
    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func note(_ name: String, _ text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        print("FILMDECK-TEST \(name): \(text)")
    }

    // MARK: Player

    var playerState: String { words("player-state") }

    var playerSeconds: Int {
        let element = el("player-state")
        guard element.exists, let text = element.value as? String else { return -1 }
        return Int(text) ?? -1
    }

    func rotate(_ orientation: UIDeviceOrientation, file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        let wide = orientation == .landscapeLeft || orientation == .landscapeRight
        let close = el("player-close")
        let settled = wait(12) {
            let frame = self.app.windows.firstMatch.frame
            return (frame.width > frame.height) == wide && close.exists && close.isHittable
        }
        if !settled { shot("Rotation did not settle") }
        XCTAssertTrue(close.exists && close.isHittable, "Close is out of reach after rotating.", file: file, line: line)
        Thread.sleep(forTimeInterval: 1)
    }

    func signIn(_ name: String = "mara", password: String = "fixture") {
        press("account")
        type(name, into: "auth-username")
        type(password + "\n", into: "auth-password")
    }
}
