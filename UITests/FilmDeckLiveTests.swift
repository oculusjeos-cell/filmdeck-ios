import XCTest

// Real media from the real service, as a guest. These runs cannot sign in,
// save, import or send a report: every change is refused inside the app.
// Every title here has to play with a moving clock. A source that fails is
// the player's to recover from by itself, and a run where it could not is a
// failed run: nothing is skipped.
final class FilmDeckLiveTests: DeckCase {

    override func setUp() {
        super.setUp()
        // FilmDeck's own media is tried first, then up to three loads of the
        // outside source, each with the page's full window.
        executionTimeAllowance = 600
    }

    // Counts the failed loads by where they failed: at the source or the
    // service (external), or on this phone (local).
    private func blame(_ loads: String) -> String {
        let each = loads.components(separatedBy: " > ")
        let external = each.filter { $0.contains(" remote ") }.count
        let local = each.filter { $0.contains(" local ") }.count
        return "external failures: \(external), local failures: \(local)"
    }

    // Waits until the player is playing or has given up, and returns its
    // state. Nothing is pressed here: any recovery in this time is the app's.
    private func settle(_ name: String, within seconds: TimeInterval) -> String {
        var seen: [String] = []
        _ = wait(seconds) {
            let now = self.playerState
            if now != seen.last { seen.append(now) }
            return now.hasSuffix(" playing") || now.contains(" failed ")
        }
        let loads = words("player-attempts")
        note(name + " states", seen.joined(separator: " > ") + " | direct: " + words("player-direct"))
        note(name + " loads", loads + " | " + blame(loads))
        return playerState
    }

    // The title has to play by itself. When the player gives up, the failure
    // is logged load by load, one press of Other server is logged the same
    // way to show whether the source was down for everyone, and the test
    // fails either way: a viewer should not have had to press anything.
    private func mustPlay(_ name: String) -> String {
        let state = settle(name, within: 200)
        shot(name + " first state")
        if state.hasSuffix(" playing") { return state }
        let loads = words("player-attempts")
        note(name + " did not play", state + " | shown as: " + words("player-error") + " | loads: " + loads
             + " | " + blame(loads))
        var second = "not tried"
        let other = el("player-other-server")
        if state.contains(" failed "), other.exists {
            other.tap()
            // The press has to land before the next state is read.
            _ = wait(5) { !self.playerState.contains(" failed ") }
            second = settle(name + " after Other server", within: 150)
            shot(name + " after Other server")
            let all = words("player-attempts")
            let mine = all.components(separatedBy: " > picked ").dropFirst().joined(separator: " > picked ")
            note(name + " second try", second + " | shown as: " + words("player-error") + " | loads: picked " + mine
                 + " | " + blame(mine))
        }
        XCTFail("\(name) did not play by itself: \(state). Loads: \(loads). After Other server: \(second).")
        return state
    }

    // Checks the controls every player shares: moving clock, pause, a jump
    // forward, sound, landscape and close. No page from the site may show.
    private func exercise(_ name: String, engine: String) {
        XCTAssertEqual(app.links.count, 0, "A web link is showing in the player.")
        // Named field by field first, so a failure says whether it is the
        // app's own or a page's, then counted as before.
        noTypingPlaces("in the player for " + name)
        XCTAssertEqual(app.textFields.count, 0, "A web form is showing in the player.")
        XCTAssertEqual(app.secureTextFields.count, 0, "A password field is showing in the player.")
        XCTAssertEqual(app.searchFields.count, 0, "A search field is showing in the player.")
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
        // Whether the press reached the player is logged before the check,
        // so a failure says if the press was lost or the pause was.
        _ = wait(15) { self.playerState.contains(engine + " paused") }
        let pressed = Date()
        note(name + " pause press", "State \(playerState), presses the player received: \(words("player-presses")), "
             + "requests sent again: \(words("player-repeats")).")
        says("player-state", engine + " paused", within: 1)
        // An outside source can take a moment, or a second request, to stop.
        // The clock has to come to rest in time, and then it must stay put.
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
    func testIsolatedGuestPlayback() {
        launch(live: true)
        says("profile", "signed out")
        // Home leads with whatever is on the chart today, so the title is found by name.
        openFromSearch("Inception", id: "tt1375666")
        says("detail-title", "Inception")
        press("play")
        says("player-title", "Inception")
        let state = mustPlay("Inception")
        guard state.hasSuffix(" playing") else { return }
        if state != "native playing" {
            // The outside source playing is not what this test is for.
            let why = words("player-direct")
            shot("Inception not in the native player")
            XCTFail(why.hasPrefix("native-")
                    ? "FilmDeck's own copy of Inception was offered but did not play: \(why)"
                    : "FilmDeck's own copy of Inception was not offered (\(why)), so it played as \(state).")
            return
        }
        XCTAssertEqual(app.webViews.count, 0, "A web page is showing in the native player.")
        exercise("Inception", engine: "native")
        press("player-close")
        says("detail-title", "Inception")
        // The profile button sits on the main pages.
        back()
        says("profile", "signed out")
    }

    private func openFromSearch(_ title: String, id: String) {
        tab("Search")
        type(title + "\n", into: "search-field")
        shows(el("poster-" + id), title + " in Search", within: 30)
        press("poster-" + id)
    }

    private final class Ruling: @unchecked Sendable {
        var status = 0
        var excluded: [String] = []
        var preferred = "none"
        var failure = "no answer"
    }

    // FilmDeck's ruling on one episode's servers, read by the test itself from
    // the headers of the page the player loads. Nothing is sent but the address.
    private func ruling(_ imdb: String, season: Int, episode: Int) -> Ruling {
        var address = URLComponents(string: "https://movies.navideck.xyz/p/cinesrc/" + imdb)
        address?.queryItems = [URLQueryItem(name: "kind", value: "tv"), URLQueryItem(name: "s", value: String(season)),
                               URLQueryItem(name: "e", value: String(episode))]
        let found = Ruling()
        guard let url = address?.url else { return found }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { _, response, error in
            defer { done.signal() }
            let answer = response as? HTTPURLResponse
            found.status = answer?.statusCode ?? 0
            found.failure = error.map { String(describing: $0) } ?? "status \(found.status)"
            let names = (answer?.value(forHTTPHeaderField: "X-FilmDeck-Cine-Excluded") ?? "").components(separatedBy: ",")
            found.excluded = names.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { $0 == "nebula" || $0 == "aurora" }
            found.preferred = answer?.value(forHTTPHeaderField: "X-FilmDeck-Cine-Preferred") ?? "none"
        }.resume()
        _ = done.wait(timeout: .now() + 40)
        return found
    }

    // An outside source may have a file FilmDeck rules out for the episode.
    // The service has to send the ruling this episode is known to have. When
    // the outside source is what plays, the player must have read the ruling
    // from the page it loaded, must be playing a file the ruling allows, and
    // must not offer the other one.
    private func checkServers(_ name: String, engine: String, imdb: String, season: Int, episode: Int,
                              ruledOut: [String]) {
        let sources = words("player-sources")
        let loads = words("player-attempts")
        let served = ruling(imdb, season: season, episode: episode)
        note(name + " servers in the app", sources + " | loads: " + loads)
        note(name + " servers from the service", "status \(served.status), excluded: "
             + (served.excluded.isEmpty ? "none" : served.excluded.joined(separator: " ")) + ", preferred: " + served.preferred)
        if served.status != 200 {
            // The test could not read the ruling itself. That is the service or the network.
            note(name + " ruling remote failure", served.failure)
        }
        for file in ruledOut {
            XCTAssertTrue(served.excluded.contains(file),
                          "The service did not send its ruling against \(file) for \(name): \(served.failure), "
                          + "excluded: \(served.excluded). That is the service or the network, not the app.")
        }
        guard engine == "web" else { return }
        XCTAssertNotEqual(sources, "unknown", "The page for \(name) answered and the player read no ruling from it.")
        var barred: [String] = []
        if sources.hasPrefix("excluded ") {
            let list = sources.dropFirst("excluded ".count).components(separatedBy: ",")[0]
            barred = list.components(separatedBy: " ").filter { !$0.isEmpty }
        }
        for file in served.excluded {
            XCTAssertTrue(barred.contains(file),
                          "The service rules out \(file) for \(name) and the player did not read it: \(sources)")
        }
        let last = loads.components(separatedBy: " > ").last ?? ""
        for file in barred {
            XCTAssertFalse(last.contains("=" + file), "\(name) is playing \(file), which the service ruled out: \(loads)")
        }
        if !barred.isEmpty {
            XCTAssertFalse(el("player-server").exists, "A server pick is offered for \(name) though it has one file.")
        }
    }

    // Plays one exact episode and checks it in whichever player it lands in.
    private func watchEpisode(_ name: String, heading: String, imdb: String, season: Int, episode: Int,
                              ruledOut: [String] = []) {
        says("player-title", heading)
        let state = mustPlay(name)
        guard state.hasSuffix(" playing") else { return }
        let engine = String(state.dropLast(" playing".count))
        note(name + " engine", engine)
        checkServers(name, engine: engine, imdb: imdb, season: season, episode: episode, ruledOut: ruledOut)
        exercise(name, engine: engine)
        says("player-title", heading)
        press("player-close")
    }

    // Breaking Bad season 2 episode 3 opens the exact episode.
    func testEpisodeOpensExactPlayer() {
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
        // This episode's Aurora file carries a promotion burned into the
        // picture, so FilmDeck plays it from Nebula only.
        watchEpisode("Breaking Bad S2 E3", heading: "Breaking Bad \u{00B7} S2 E3", imdb: "tt0903747", season: 2, episode: 3,
                     ruledOut: ["aurora"])
        shows(el("episode-2-3"), "Episode list after closing")
    }

    // King of the Hill has no copy of its own, so it plays from the outside source.
    func testProtectedSourceEpisode() {
        launch(live: true)
        openFromSearch("King of the Hill", id: "tt0118375")
        says("detail-title", "King of the Hill")
        says("play", "S1 E1", within: 30)
        press("play")
        watchEpisode("King of the Hill S1 E1", heading: "King of the Hill \u{00B7} S1 E1", imdb: "tt0118375", season: 1, episode: 1)
        shows(el("play"), "Details after closing")
    }

    // MARK: Charts

    // One list as the service sends it right now, read by the test itself.
    private struct Listed {
        var status = 0
        var ids: [String] = []
        var days: [String: String] = [:]
        var freshness = "none"
        var basis = "none"
        var asOf = 0.0
        var failure = "no answer"
    }

    private final class Slot: @unchecked Sendable { var value = Listed() }

    private static let charts = ["new", "top", "popular", "rated"]

    // A plain read of one public list, with nothing sent but its address.
    private func read(_ group: String, _ list: String) -> Listed {
        var address = URLComponents(string: "https://movies.navideck.xyz/discover")
        address?.queryItems = [URLQueryItem(name: "group", value: group), URLQueryItem(name: "list", value: list),
                               URLQueryItem(name: "page", value: "0")]
        let slot = Slot()
        guard let url = address?.url else { return slot.value }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            defer { done.signal() }
            var found = Listed()
            found.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            found.failure = error.map { String(describing: $0) } ?? "status \(found.status)"
            if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let items = (object["items"] as? [[String: Any]]) ?? []
                var seen = Set<String>()
                for item in items {
                    guard let id = item["imdb"] as? String, seen.insert(id).inserted else { continue }
                    found.ids.append(id)
                    if let day = item["released"] as? String { found.days[id] = day }
                }
                found.freshness = (object["freshness"] as? String) ?? "none"
                found.basis = (object["basis"] as? String) ?? "none"
                found.asOf = (object["asOf"] as? NSNumber)?.doubleValue ?? 0
            }
            slot.value = found
        }.resume()
        _ = done.wait(timeout: .now() + 40)
        return slot.value
    }

    private func day(_ offset: Int) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(identifier: "UTC")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: Date().addingTimeInterval(Double(offset) * 86_400))
    }

    // Checks the showing tab of Home against the service's own lists. The
    // lists are read once before the app's rows are read and once after, so a
    // chart that changed in between is not held against the app.
    private func checkCharts(_ group: String) {
        let ready = wait(60) {
            let lists = self.words("home-lists")
            return lists.contains(group + ":new") && !lists.hasPrefix("waiting") && !lists.contains(" waiting")
        }
        let first = Dictionary(uniqueKeysWithValues: Self.charts.map { ($0, self.read(group, $0)) })
        let lists = words("home-lists")
        let rows = homeRows()
        let second = Dictionary(uniqueKeysWithValues: Self.charts.map { ($0, self.read(group, $0)) })
        note(group + " lists in the app", lists)
        note(group + " rows in the app", words("home-rows"))
        XCTAssertTrue(ready, "Home never finished reading the \(group) lists: \(lists)")
        XCTAssertTrue(lists.hasPrefix("current") || lists.hasPrefix("behind"),
                      "Home is not showing the service's own answer for \(group): \(lists)")
        var stale = false
        for list in Self.charts {
            let name = group + " " + list
            guard let one = first[list], let two = second[list] else { continue }
            for (when, served) in [("first read", one), ("second read", two)] {
                let head = served.ids.prefix(5).map { $0 + (served.days[$0].map { " " + $0 } ?? "") }
                note(name + " from the service, " + when,
                     "status \(served.status), \(served.ids.count) titles, freshness \(served.freshness), "
                     + "basis \(served.basis), asOf \(Int(served.asOf)), first: \(head.joined(separator: ", "))")
            }
            if one.status != 200 && two.status != 200 {
                if two.status == 400 {
                    // The service does not keep this list. The app must not make one up.
                    note(name, "The service has no such list.")
                    XCTAssertFalse(rows.contains { $0.id == list }, "Home shows \(name) though the service has no such list.")
                } else {
                    note(name + " remote failure", "first: \(one.failure), second: \(two.failure)")
                    XCTFail("The service did not send \(name) to the test: \(two.failure). "
                            + "That is the service or the network, not the app.")
                }
                continue
            }
            let served = two.status == 200 ? two : one
            stale = stale || served.freshness == "stale"
            // The service's clock may run a few minutes ahead of this one.
            XCTAssertLessThanOrEqual(served.asOf, Date().timeIntervalSince1970 * 1000 + 300_000,
                                     "\(name) says it was worked out in the future.")
            if list == "new" {
                let days = served.ids.map { served.days[$0] ?? "" }
                XCTAssertFalse(days.contains { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) == nil },
                               "\(name) has titles with no release day.")
                XCTAssertEqual(days, days.sorted(by: >), "\(name) is not in release order on the service.")
                XCTAssertLessThanOrEqual(days.first ?? "", day(1), "\(name) leads with a title that is not out yet.")
                if served.freshness != "stale" {
                    XCTAssertGreaterThanOrEqual(days.first ?? "", day(-45),
                                                "\(name) has nothing from the last 45 days: newest is \(days.first ?? "none").")
                }
            }
            guard let row = rows.first(where: { $0.id == list }) else {
                XCTFail("Home has no \(name) row though the service has the list.")
                continue
            }
            XCTAssertFalse(row.titles.isEmpty, "Home's \(name) row is empty.")
            let same = [one, two].contains { answer in
                answer.status == 200 && Array(answer.ids.prefix(row.titles.count)) == row.titles
            }
            XCTAssertTrue(same, "Home's \(name) row is not the service's list in its order. App: \(row.titles). "
                          + "Service: \(Array(served.ids.prefix(row.titles.count))).")
            if list == "new" {
                let mine = [one, two].contains { answer in
                    answer.status == 200 && row.titles.map { answer.days[$0] ?? "" } == row.days
                }
                XCTAssertTrue(mine, "Home's \(name) days are not the service's: \(row.days)")
            }
        }
        if stale {
            says("feed-status", "Charts are behind")
        } else {
            note(group + " notice", el("feed-status").exists ? words("feed-status") : "none")
        }
    }

    // Home's charts are the service's own, in its order, and New Releases is
    // in release order with days that are really recent. The test only reads
    // the same public lists the app reads.
    func testHomeChartsAreTheServicesOwn() {
        launch(live: true)
        checkCharts("movies")
        shot("Live Home movies")
        reach(button("See all New Releases"))
        shot("Live New Releases")
        press("category-tv")
        checkCharts("tv")
        shot("Live Home shows")
        reach(button("See all New Releases"))
        shot("Live New Releases for shows")
    }

    // MARK: Shared Drive

    private final class Held: @unchecked Sendable {
        var status = 0
        var keys: [String] = []
    }

    // The shared Drive list as the service sends it right now, read by the
    // test itself. It is a plain read: nothing is requested, saved or changed.
    private func sharedDrive() -> Held {
        let held = Held()
        guard let url = URL(string: "https://movies.navideck.xyz/api/v1/shared-library") else { return held }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("web-v1", forHTTPHeaderField: "X-FilmDeck-Client")
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            defer { done.signal() }
            held.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                // The app lists the files it can play and download, which are MP4.
                held.keys = ((object["items"] as? [[String: Any]]) ?? []).compactMap { item in
                    (item["mimeType"] as? String) == "video/mp4" ? item["imdb"] as? String : nil
                }
            }
        }.resume()
        _ = done.wait(timeout: .now() + 40)
        return held
    }

    // The Drive page shows what the service's shared Drive holds, to a guest
    // who has asked for nothing. Nothing is downloaded here.
    func testDrivePageListsWhatTheSharedDriveHolds() {
        let service = sharedDrive()
        note("Shared Drive from the service", "Status \(service.status), \(service.keys.count) titles.")
        XCTAssertEqual(service.status, 200, "The service did not answer for its shared Drive.")
        XCTAssertEqual(Set(service.keys).count, service.keys.count, "The service lists a title twice.")

        launch(live: true)
        tab("My Stuff")
        press("stuff-drive")
        if let first = service.keys.first {
            shows(el("drive-" + first), "The first title of the shared Drive", within: 40)
            shows(el("drive-play-" + first), "Play for it")
        } else {
            shows(saying("Nothing in Drive"), "An empty shared Drive", within: 40)
        }
        says("stuff-scope", "FilmDeck Drive")
        let rows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "drive-tt"))
        let away = saying("Drive is unavailable.").exists
        note("Drive page", "\(rows.count) rows built, Drive unavailable words showing \(away).")
        Thread.sleep(forTimeInterval: 1.5)
        shot("Live shared Drive")
    }

    // A live run can open the report form but never sends one.
    func testLiveRunNeverSendsAReport() {
        launch(live: true)
        openProfile()
        press("profile-report")
        says("report-subject", "FilmDeck for iPhone")
        press("report-submit")
        says("report-error", "Reports are turned off in this run.")
        XCTAssertFalse(el("report-sent").exists, "A live run sent a report.")
        shot("Live report refused")
    }

    // One read of the service with no session and no cookie.
    private func read(_ path: String, client: Bool = true, origin: String? = nil) -> (code: Int, body: [String: Any]) {
        guard let url = URL(string: "https://movies.navideck.xyz" + path) else { return (0, [:]) }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if client { request.setValue("web-v1", forHTTPHeaderField: "X-FilmDeck-Client") }
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        var code = 0
        var body: [String: Any] = [:]
        let done = expectation(description: "read " + path)
        let task = URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, _ in
            code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let data, let found = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { body = found }
            done.fulfill()
        }
        task.resume()
        wait(for: [done], timeout: 45)
        return (code, body)
    }

    // The public list, the search index and the private routes, read only and
    // with no account. Only counts reach the log: a viewer's name never does,
    // and nothing here opens a screen that would show one.
    func testLoserboardAndSearchAnswerAReaderAndPrivateRoutesDoNot() {
        let list = read("/api/v1/loserboard?limit=2")
        XCTAssertEqual(list.code, 200, "The public list did not answer.")
        let users = list.body["users"] as? [[String: Any]]
        XCTAssertNotNil(users, "The public list has no users field.")
        XCTAssertLessThanOrEqual(users?.count ?? 0, 2, "The list gave more than it was asked for.")
        for user in users ?? [] {
            XCTAssertNotNil(user["totalMs"] as? NSNumber, "A row has no watch time.")
            let allowed: Set<String> = ["username", "totalMs", "rank", "historyShared"]
            XCTAssertTrue(Set(user.keys).isSubset(of: allowed),
                          "A row carries \(Set(user.keys).subtracting(allowed).count) fields the list should not have.")
        }
        // Reading the public list needs no marker: the marker guards changes.
        let bare = read("/api/v1/loserboard?limit=2", client: false)
        XCTAssertEqual(bare.code, 200, "The public list refused an anonymous reader.")
        XCTAssertNotNil(bare.body["users"] as? [[String: Any]], "The anonymous answer has no users field.")
        // Another site's page may not read it.
        let foreign = read("/api/v1/loserboard?limit=2", origin: "https://other.example")
        XCTAssertEqual(foreign.code, 403, "The list answered a page from another site.")
        XCTAssertNil(foreign.body["users"], "The list was told to a page from another site.")

        let privacy = read("/api/v1/me/watch-privacy")
        XCTAssertEqual(privacy.code, 401, "Sharing answered \(privacy.code) with no session.")
        XCTAssertNil(privacy.body["historyPublic"], "Sharing was told to a reader with no session.")
        let library = read("/api/v1/library")
        XCTAssertEqual(library.code, 401, "The library answered \(library.code) with no session.")
        XCTAssertNil(library.body["library"], "A library was told to a reader with no session.")

        let find = read("/find?director=Christopher%20Nolan&type=movie&sort=rating&page=1")
        XCTAssertEqual(find.code, 200, "Advanced search did not answer.")
        XCTAssertEqual(find.body["ok"] as? Bool, true, "Advanced search did not say ok.")
        let items = find.body["items"] as? [[String: Any]] ?? []
        XCTAssertFalse(items.isEmpty, "Advanced search found nothing by a well known director.")
        XCTAssertLessThanOrEqual(items.count, 30, "A page of search is at most thirty.")
        XCTAssertTrue(items.allSatisfy { String(describing: $0["director"] ?? "").localizedCaseInsensitiveContains("Nolan") },
                      "A result is not by the director asked for.")
        let total = (find.body["total"] as? NSNumber)?.intValue ?? 0
        let indexed = (find.body["indexed"] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThanOrEqual(total, items.count, "The total is smaller than the page.")
        note("Live public reads", "list rows: \(users?.count ?? -1), list without marker: \(bare.code), list from another site: \(foreign.code), "
             + "sharing without session: \(privacy.code), library without session: \(library.code), "
             + "search matches: \(total) of \(indexed) indexed, partial: \(find.body["partial"] as? Bool ?? false)")
    }
}
