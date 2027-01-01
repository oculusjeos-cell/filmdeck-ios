import UIKit
import XCTest

// Shared steps for every FilmDeck UI test. Elements are found by their
// identifier whatever their type, so a control can change shape without
// breaking a test.
class DeckCase: XCTestCase {
    var app: XCUIApplication!
    // Whether this simulator shows the on-screen keyboard at all. Unknown until a field is used.
    private static var keyboardShows: Bool?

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
        synthetic = !live
        passwordTyped = nil
        // With no history the fixture chart opens on Inception. A library with
        // history gets its own picks, and a live or offline run opens on
        // whatever the page has, so those wait for the feature itself.
        let own = ["--offline", "--seed-library", "--signed-in", "--keep-session"]
        let known = !live && flags.allSatisfy { !own.contains($0) }
        XCTAssertTrue(el(known ? "feature-tt1375666" : "feature-play").waitForExistence(timeout: 30),
                      "Home did not appear.")
    }

    // Home's rows as the app holds them: each row's first titles, in order.
    // A row ordered by release day gives each title's day too.
    func homeRows() -> [(id: String, titles: [String], days: [String])] {
        words("home-rows").components(separatedBy: ";").compactMap { part -> (id: String, titles: [String], days: [String])? in
            let sides = part.components(separatedBy: "=")
            guard sides.count == 2, !sides[0].isEmpty else { return nil }
            let pairs = sides[1].components(separatedBy: ",").filter { !$0.isEmpty }
                .map { $0.components(separatedBy: "@") }
            return (id: sides[0], titles: pairs.map { $0[0] }, days: pairs.compactMap { $0.count > 1 ? $0[1] : nil })
        }
    }

    // A tap at a point of the screen, the way a finger lands: it goes to
    // whatever is on top there, not to an element the test names.
    func tapScreen(_ point: CGPoint) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
            .withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }

    // A slow drag between two points of the screen, held at the end so the page stops.
    func dragScreen(from start: CGPoint, to end: CGPoint) {
        let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let from = origin.withOffset(CGVector(dx: start.x, dy: start.y))
        let to = origin.withOffset(CGVector(dx: end.x, dy: end.y))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.4)
        Thread.sleep(forTimeInterval: 0.4)
    }

    // The lowest line a finger can reach a page at: the top of the tab bar.
    var reachFloor: CGFloat {
        let bar = app.tabBars.firstMatch
        let screen = app.windows.firstMatch.frame
        return (bar.exists ? min(bar.frame.minY, screen.maxY) : screen.maxY) - 8
    }

    // Taps spots of one element by their place on the screen. Each spot is a
    // share of the element's width and height. Every tap has to open the
    // title's page and must not start the player. A spot that is off the
    // screen, above the given line or under the tab bar is passed over and
    // written down. Returns how many spots were tapped.
    @discardableResult
    func spotsOpenDetails(_ id: String, title: String, spots: [(name: String, x: CGFloat, y: CGFloat)],
                          below ceiling: CGFloat, arrange: () -> Void = {},
                          file: StaticString = #filePath, line: UInt = #line) -> Int {
        let screen = app.windows.firstMatch.frame
        let floor = reachFloor
        func place(_ spot: (name: String, x: CGFloat, y: CGFloat), in frame: CGRect) -> CGPoint {
            CGPoint(x: frame.minX + frame.width * spot.x, y: frame.minY + frame.height * spot.y)
        }
        func reachable(_ point: CGPoint) -> Bool {
            point.x > 6 && point.x < screen.maxX - 6 && point.y > ceiling && point.y < floor
        }
        let page = el("detail-title")
        let player = el("player-state")
        var tapped = 0
        for spot in spots {
            let target = el(id)
            shows(target, id, file: file, line: line)
            var frame = target.frame
            if !reachable(place(spot, in: frame)) {
                arrange()
                frame = target.frame
            }
            let point = place(spot, in: frame)
            guard reachable(point) else {
                note("Passed over \(spot.name) of \(id)", "\(point) is out of reach. Frame \(frame).")
                continue
            }
            tapScreen(point)
            tapped += 1
            let opened = page.waitForExistence(timeout: 8)
            // A player would be up within a moment of the tap.
            let playing = player.waitForExistence(timeout: 0.8)
            if !opened || playing {
                note("Tap on \(spot.name) of \(id)", "At \(point) in \(frame): page opened \(opened), player showing \(playing).")
                shot("Tap on \(spot.name) of \(id) went wrong")
            }
            XCTAssertFalse(playing, "A tap on \(spot.name) of \(id) at \(point) started the player.", file: file, line: line)
            XCTAssertTrue(opened, "A tap on \(spot.name) of \(id) at \(point) did not open the title's page.",
                          file: file, line: line)
            guard opened, !playing else { return tapped }
            XCTAssertTrue(page.label.contains(title), "A tap on \(spot.name) of \(id) opened \"\(page.label)\".",
                          file: file, line: line)
            back(file: file, line: line)
            leaves(page, "The title's page", file: file, line: line)
        }
        return tapped
    }

    // Pulls the page down from its top, the way a finger asks for a fresh copy.
    func pull() {
        let window = app.windows.firstMatch
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0.4)
    }

    // The titles Home features, in order.
    func featured() -> [String] {
        words("home-feature").components(separatedBy: ",").filter { !$0.isEmpty }
    }

    // A choice in an open menu, by the words it starts with. A choice can
    // carry a second line, which some systems read as part of its name.
    func choice(_ words: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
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
        declinePasswordSheet()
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

    // A choice in an open menu. A menu's rows settle for a moment before
    // they take a press, and a swipe to look for one would close the menu.
    func choose(_ item: XCUIElement, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        shows(item, what, file: file, line: line)
        _ = wait(4) { item.isHittable }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertTrue(item.exists, "\(what) left the menu before it could be pressed.", file: file, line: line)
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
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
        // Leaving one field for another can drop the keyboard for a moment,
        // and a tap in that moment does not hold. Typing starts once the
        // keyboard is up and steady, with one more tap if it went away.
        Thread.sleep(forTimeInterval: 0.4)
        if Self.keyboardShows != false {
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists {
                Self.keyboardShows = true
            } else {
                field.tap()
                let came = keyboard.waitForExistence(timeout: 2)
                if Self.keyboardShows == nil { Self.keyboardShows = came }
                Thread.sleep(forTimeInterval: 0.3)
            }
        }
        field.typeText(text)
        if synthetic, id.contains("password") { passwordTyped = Date() }
    }

    // MARK: Apple's Save Password sheet

    // True for a fixture run. A live run is a guest and never types a password.
    private var synthetic = false
    // When this run last typed a made-up password.
    private var passwordTyped: Date?

    // On a signed simulator build, iOS offers to keep the made-up password a
    // fixture sign-in typed. Its sheet sits over the app and takes every tap
    // under it. The run answers Not Now, which stores nothing: for that one
    // sheet only, in a fixture run only, and only just after the run typed a
    // password itself. The app's own fields and AutoFill are left as they are.
    func declinePasswordSheet(wait seconds: TimeInterval = 0) {
        guard synthetic, let typed = passwordTyped, Date().timeIntervalSince(typed) < 90 else { return }
        let named = NSPredicate(format: "label == %@", "Save Password?")
        var sheet = app.sheets.matching(named).firstMatch
        if !wait(seconds, until: { sheet.exists }) {
            // It belongs to the system, which may show it from the home screen's process.
            sheet = XCUIApplication(bundleIdentifier: "com.apple.springboard").sheets.matching(named).firstMatch
            guard sheet.exists else { return }
        }
        let decline = sheet.buttons["Not Now"]
        guard decline.waitForExistence(timeout: 3) else {
            note("Save Password sheet", "showing without Not Now")
            return
        }
        decline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let gone = wait(5, until: { !sheet.exists })
        note("Save Password sheet", gone ? "declined" : "still showing after Not Now")
        if gone { passwordTyped = nil }
        // The app takes touches again once the sheet has slid away.
        Thread.sleep(forTimeInterval: 0.4)
    }

    // The tab bar shrinks while a page scrolls down. Scrolling back up, or a
    // tap on what is left of it, brings every tab back.
    func tab(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        // A title's sheet covers the tabs. It closes first, the way a viewer would.
        if el("detail-close").exists { closeDetail(file: file, line: line) }
        let target = app.tabBars.buttons[name].firstMatch
        if !(target.exists && target.isHittable) { restoreTabs() }
        shows(target, name + " tab", file: file, line: line)
        target.tap()
    }

    func tabReachable(_ name: String) -> Bool {
        let target = app.tabBars.buttons[name].firstMatch
        return target.exists && target.isHittable
    }

    static let tabNames = ["Home", "Browse", "My Stuff", "Search"]

    var allTabsReachable: Bool { Self.tabNames.allSatisfy { tabReachable($0) } }

    // The small bar keeps the current tab as one button on the left. A tap
    // on it opens the whole bar again. Returns how the bar came back.
    @discardableResult
    func restoreTabs() -> String {
        if allTabsReachable { return "already open" }
        let left = Self.tabNames.map { app.tabBars.buttons[$0].firstMatch }.first { $0.exists && $0.isHittable }
        if let left {
            left.tap()
            if wait(3, until: { self.allTabsReachable }) { return "a tap on the small bar" }
        }
        let bar = app.tabBars.firstMatch
        if bar.exists {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.14, dy: 0.45)).tap()
            if wait(3, until: { self.allTabsReachable }) { return "a tap on the left of the bar" }
        }
        var tries = 4
        while tries > 0 && !allTabsReachable {
            app.swipeDown()
            tries -= 1
        }
        return allTabsReachable ? "scrolling to the top" : "nothing"
    }

    // Pulls a compact sheet up to its tall size by its title bar.
    func expandSheet(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title].firstMatch
        shows(bar, title + " title bar", file: file, line: line)
        let start = bar.frame.minY
        let window = app.windows.firstMatch
        let from = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.06))
        from.press(forDuration: 0.1, thenDragTo: to)
        _ = wait(3) { bar.frame.minY < start - 60 || start < window.frame.height * 0.2 }
        Thread.sleep(forTimeInterval: 0.5)
    }

    // Drags a sheet off the bottom of the screen by its title bar.
    func dragSheetAway(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars[title].firstMatch
        shows(bar, title + " title bar", file: file, line: line)
        let window = app.windows.firstMatch
        var tries = 2
        while tries > 0 && bar.exists {
            let from = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            _ = wait(2) { !bar.exists }
            tries -= 1
        }
    }

    // One step back. Inside a title's sheet that is the page before, and
    // from the sheet's first page it is the sheet's own close button.
    func back(file: StaticString = #filePath, line: UInt = #line) {
        if el("detail-close").exists {
            var pop = app.navigationBars.buttons
                .matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
            if !pop.exists {
                // A back button that carries the last page's name instead.
                let first = app.navigationBars.buttons.element(boundBy: 0)
                if first.exists, !["detail-close", "detail-share"].contains(first.identifier) { pop = first }
            }
            if pop.exists && pop.isHittable {
                pop.tap()
                Thread.sleep(forTimeInterval: 0.7)
            } else {
                closeDetail(file: file, line: line)
            }
            return
        }
        press(app.navigationBars.buttons.element(boundBy: 0), "Back", file: file, line: line)
    }

    // MARK: Title sheet

    // Closes a title's sheet with its close button and waits for it to go.
    func closeDetail(file: StaticString = #filePath, line: UInt = #line) {
        let close = el("detail-close")
        shows(close, "Close on the title's sheet", file: file, line: line)
        close.tap()
        leaves(close, "The title's sheet", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.6)
    }

    // A title's sheet opens at its full height: its close button sits at the
    // top of the screen, where a half-open sheet has it near the middle.
    func detailOpensFull(_ place: String, file: StaticString = #filePath, line: UInt = #line) {
        let close = el("detail-close")
        shows(close, "Close on the title's sheet from " + place, file: file, line: line)
        let screen = app.windows.firstMatch.frame.height
        let full = wait(4) { close.frame.minY < screen * 0.2 }
        note("Title sheet height from " + place, "Close at \(close.frame.minY) of \(screen) points.")
        if !full { shot("Title sheet not at full height from " + place) }
        XCTAssertTrue(full, "The title's sheet did not open at its full height from \(place).", file: file, line: line)
        // Close is the system's own bar button, which this iOS draws 36
        // points tall. It has to be at least that and open to a press. One
        // test also presses it at its edge.
        note("Close size from " + place, "\(close.frame.width) by \(close.frame.height) points.")
        XCTAssertTrue(close.isHittable, "Close cannot be pressed.", file: file, line: line)
        XCTAssertGreaterThanOrEqual(close.frame.height, 36, "Close is smaller than a bar button.", file: file, line: line)
        XCTAssertGreaterThanOrEqual(close.frame.width, 36, "Close is narrower than a bar button.", file: file, line: line)
    }

    // Drags a title's sheet off the bottom of the screen from its top edge.
    func dragDetailAway(file: StaticString = #filePath, line: UInt = #line) {
        let close = el("detail-close")
        shows(close, "Close on the title's sheet", file: file, line: line)
        let window = app.windows.firstMatch
        var tries = 2
        while tries > 0 && close.exists {
            let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
                .withOffset(CGVector(dx: 0, dy: close.frame.midY))
            let to = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
            _ = wait(2) { !close.exists }
            tries -= 1
        }
        leaves(close, "The title's sheet after a drag", file: file, line: line)
        Thread.sleep(forTimeInterval: 0.6)
    }

    // Once a title's sheet is gone, what opened it is back where it was.
    func rests(_ source: XCUIElement, at place: CGRect, after way: String,
               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(wait(5) { source.exists && source.isHittable },
                      "The card is out of reach after \(way).", file: file, line: line)
        let now = source.frame
        note("Card after " + way, "\(now), was \(place)")
        XCTAssertTrue(abs(now.midX - place.midX) < 1 && abs(now.midY - place.midY) < 1 && abs(now.width - place.width) < 1,
                      "The card moved after \(way): \(now), was \(place).", file: file, line: line)
    }

    // The number after a name in a probe's words, such as credited=4000.
    func figure(_ name: String, in id: String) -> Int {
        for part in words(id).components(separatedBy: " ") where part.hasPrefix(name + "=") {
            return Int(part.dropFirst(name.count + 1)) ?? -1
        }
        return -1
    }

    // Every place a viewer could type, with what it is and where it sits. A
    // player or a title's sheet has none of its own, so one showing is either
    // a form from a web page or a field of the app's left reachable under it.
    func typingPlaces() -> [String] {
        let kinds: [(String, XCUIElementQuery)] = [("text field", app.textFields),
                                                   ("secure field", app.secureTextFields),
                                                   ("search field", app.searchFields)]
        var found: [String] = []
        for (kind, query) in kinds {
            for field in query.allElementsBoundByIndex where field.exists {
                found.append("\(kind) id \"\(field.identifier)\" label \"\(field.label)\" "
                             + "prompt \"\(field.placeholderValue ?? "")\" at \(field.frame) "
                             + (field.isHittable ? "can be tapped" : "cannot be tapped"))
            }
        }
        return found
    }

    // Nothing to type into is showing: not the app's own fields, and no form
    // inside a web page. What was found is logged with a picture either way.
    func noTypingPlaces(_ place: String, file: StaticString = #filePath, line: UInt = #line) {
        let found = typingPlaces()
        let pages = app.webViews
        let inPages = pages.textFields.count + pages.secureTextFields.count + pages.searchFields.count
        note("Fields " + place, (found.isEmpty ? "none" : found.joined(separator: " | "))
             + ". Web pages showing: \(pages.count), fields inside them: \(inPages), "
             + "text areas: \(app.textViews.count), keyboards: \(app.keyboards.count).")
        if !found.isEmpty || inPages > 0 { shot("A field is showing " + place) }
        XCTAssertEqual(inPages, 0, "A web form is showing \(place).", file: file, line: line)
        XCTAssertTrue(found.isEmpty, "A place to type is showing \(place): \(found.joined(separator: " | "))",
                      file: file, line: line)
        // A keyboard takes a moment to leave once its field has gone.
        XCTAssertTrue(wait(4) { self.app.keyboards.count == 0 }, "A keyboard is showing \(place).",
                      file: file, line: line)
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

    // Moves the scrubber the way a finger does and returns how it was done.
    // The system slider adjustment is tried first, then a plain press and drag
    // from the thumb. Nothing is skipped: the caller checks where it landed.
    func scrub(to target: CGFloat, landing: ClosedRange<Int>) -> String {
        let slider = app.sliders["player-scrubber"].firstMatch
        if slider.waitForExistence(timeout: 5) {
            slider.adjust(toNormalizedSliderPosition: target)
            if wait(4, until: { landing.contains(self.playerSeconds) }) { return "slider adjustment" }
        }
        let bar = slider.exists ? slider : el("player-scrubber")
        let thumb = slider.exists ? slider.normalizedSliderPosition : 0.5
        let from = bar.coordinate(withNormalizedOffset: CGVector(dx: min(max(thumb, 0.03), 0.97), dy: 0.5))
        let to = bar.coordinate(withNormalizedOffset: CGVector(dx: target, dy: 0.5))
        from.press(forDuration: 0.3, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
        _ = wait(4, until: { landing.contains(self.playerSeconds) })
        return "press and drag"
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

    // MARK: Profile

    // The sheet behind the one profile button.
    func openProfile(file: StaticString = #filePath, line: UInt = #line) {
        press("profile", file: file, line: line)
        shows(el("profile-account"), "Profile", file: file, line: line)
    }

    // Profile opens at its full height: its title bar sits at the top of the
    // screen, where a half-open sheet has it near the middle.
    func profileOpensFull(_ place: String, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.navigationBars["Profile"].firstMatch
        shows(bar, "Profile title bar on " + place, file: file, line: line)
        let screen = app.windows.firstMatch.frame.height
        let full = wait(4) { bar.frame.minY < screen * 0.2 }
        note("Profile height on " + place, "Title bar at \(bar.frame.minY) of \(screen) points.")
        if !full { shot("Profile not at full height on " + place) }
        XCTAssertTrue(full, "Profile did not open at its full height on \(place).", file: file, line: line)
    }

    // Profile, then its first row: the sign-in form for a guest, the account otherwise.
    func openAccount(file: StaticString = #filePath, line: UInt = #line) {
        openProfile(file: file, line: line)
        // Profile is still rising when its rows first exist, and a press on a
        // row that is moving can land on nothing. The press waits for the row
        // to hold still, and is made once more if Profile is still the page
        // on top a few seconds later.
        let row = el("profile-account")
        holdsStill(row)
        press("profile-account", file: file, line: line)
        let opened = { self.el("account-name").exists || self.el("auth-heading").exists || !row.isHittable }
        if !wait(4, until: opened) {
            note("Account row", "pressed a second time")
            row.tap()
            _ = wait(4, until: opened)
        }
        // The page slides in before its fields can be used.
        Thread.sleep(forTimeInterval: 0.6)
    }

    // Waits until an element is in reach and has stopped moving.
    func holdsStill(_ element: XCUIElement, within seconds: TimeInterval = 3) {
        var last = CGRect.null
        _ = wait(seconds) {
            guard element.exists, element.isHittable else { return false }
            let now = element.frame
            defer { last = now }
            return now == last
        }
    }

    func signIn(_ name: String = "mara", password: String = "fixture") {
        openAccount()
        type(name, into: "auth-username")
        type(password + "\n", into: "auth-password")
        declinePasswordSheet(wait: 4)
    }

    // The top of a main page holds one control, in the top right. Every button
    // on its row is read from one picture of the screen, so a gear or a second
    // account button fails here by name.
    func onlyProfileButton(_ place: String, file: StaticString = #filePath, line: UInt = #line) {
        shows(el("profile"), "Profile button on " + place, file: file, line: line)
        XCTAssertEqual(app.buttons.matching(identifier: "profile").count, 1,
                       "\(place) does not have exactly one profile button.", file: file, line: line)
        for old in ["account", "settings"] {
            XCTAssertFalse(el(old).exists, "\(place) still has the old \(old) button.", file: file, line: line)
        }
        guard let tree = try? app.snapshot() else {
            XCTFail("The screen could not be read on \(place).", file: file, line: line)
            return
        }
        var buttons: [XCUIElementSnapshot] = []
        var waiting: [XCUIElementSnapshot] = [tree]
        while let node = waiting.popLast() {
            if node.elementType == .button { buttons.append(node) }
            waiting.append(contentsOf: node.children)
        }
        guard let mine = buttons.first(where: { $0.identifier == "profile" }) else {
            XCTFail("The profile button is missing from \(place).", file: file, line: line)
            return
        }
        let spot = mine.frame
        let row = buttons.filter { !$0.frame.isEmpty && $0.frame.midY > spot.minY && $0.frame.midY < spot.maxY }
        let names = row.map { $0.identifier.isEmpty ? $0.label : $0.identifier }
        note("Top row on " + place, "\(names) with the profile button at \(spot)")
        XCTAssertEqual(names, ["profile"], "\(place) has more than the profile button in its top row.",
                       file: file, line: line)
        let screen = app.windows.firstMatch.frame
        XCTAssertGreaterThan(spot.midX, screen.width * 0.75, "The profile button is not on the right on \(place).",
                             file: file, line: line)
        XCTAssertLessThan(spot.maxY, screen.height * 0.2, "The profile button is not at the top on \(place).",
                          file: file, line: line)
    }
}
