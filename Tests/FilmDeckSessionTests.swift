import Security
import WebKit
import XCTest
@testable import FilmDeck

// Stands in for the Keychain, with switches for a phone that has not been
// unlocked yet and for an erase that does not go through.
private final class FakeVault: SessionVault, @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Data?
    private var shut = false
    private var stuck = false
    private var full = false

    var stored: Data? { lock.withLock { bytes } }
    var locked: Bool {
        get { lock.withLock { shut } }
        set { lock.withLock { shut = newValue } }
    }
    var refusesErase: Bool {
        get { lock.withLock { stuck } }
        set { lock.withLock { stuck = newValue } }
    }

    func read() -> VaultAnswer {
        lock.withLock { shut ? .unavailable : (bytes.map(VaultAnswer.found) ?? .empty) }
    }
    var refusesWrite: Bool {
        get { lock.withLock { full } }
        set { lock.withLock { full = newValue } }
    }

    func write(_ data: Data) -> Bool {
        lock.withLock {
            guard !shut, !full else { return false }
            bytes = data
            return true
        }
    }
    func erase() -> Bool {
        lock.withLock {
            guard !shut, !stuck else { return false }
            bytes = nil
            return true
        }
    }
}

// Stands in for the account service. A session names its account, and the
// service keeps answering for one until a test says it was revoked. Signing
// out here revokes nothing, so a session that came back would still work and
// the tests would see it being sent.
private final class Desk: Transport, @unchecked Sendable {
    struct Call {
        let method: String
        let path: String
        let cookie: String?
        let body: String
        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]) ?? [:]
        }
    }
    enum Trouble { case none, offline, unavailable, limited, broken }
    struct Rules {
        // Sessions last until they are signed out or revoked.
        var persistent = true
        var trouble = Trouble.none
        var revoked: Set<String> = []
        // The account is signed in on as many devices as it can be.
        var full = false
    }

    private let lock = NSLock()
    private var seen: [Call] = []
    private var rules = Rules()

    var calls: [Call] { lock.withLock { seen } }
    func sent(_ method: String, _ path: String) -> [Call] { calls.filter { $0.method == method && $0.path == path } }
    func set(_ change: (inout Rules) -> Void) { lock.withLock { change(&rules) } }

    static func header(_ name: String) -> String { "__Host-filmdeck-session=session-" + name }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw URLError(.badURL) }
        let call = Call(method: request.httpMethod ?? "GET", path: url.path,
                        cookie: request.value(forHTTPHeaderField: "Cookie"),
                        body: request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "")
        let reply: (Int, String, [String: String])? = lock.withLock {
            seen.append(call)
            return answer(call, rules)
        }
        guard let reply else { throw URLError(.notConnectedToInternet) }
        guard let response = HTTPURLResponse(url: url, statusCode: reply.0, httpVersion: "HTTP/1.1",
                                             headerFields: reply.2) else { throw URLError(.badServerResponse) }
        return (Data(reply.1.utf8), response)
    }

    private func answer(_ call: Call, _ rules: Rules) -> (Int, String, [String: String])? {
        if rules.trouble == .offline { return nil }
        let name = call.cookie.flatMap { sent in
            sent.range(of: "session-").map { String(sent[$0.upperBound...]) }
        }
        let known = name.map { !rules.revoked.contains($0) } ?? false
        func denial(_ status: Int, _ code: String) -> (Int, String, [String: String]) {
            (status, #"{"ok":false,"error":{"code":"\#(code)","message":""}}"#, [:])
        }
        func terms(_ name: String) -> String {
            let ends = rules.persistent
                ? #""expiresAt":253402300799000,"persistent":true"#
                : #""expiresAt":\#(Int(Date().timeIntervalSince1970 * 1000) + 2_592_000_000)"#
            return #"{"ok":true,"user":{"id":"u_\#(name)","username":"\#(name)"},\#(ends)}"#
        }
        func cookie(_ name: String) -> [String: String] {
            ["Set-Cookie": Self.header(name) + "; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age="
                + (rules.persistent ? "34560000" : "2592000")]
        }
        switch (call.method, call.path) {
        case ("GET", "/api/v1/status"):
            return (200, #"{"ok":true,"accounts":{"available":true,"emailDelivery":true}}"#, [:])
        case ("GET", "/api/v1/auth/me"):
            switch rules.trouble {
            case .unavailable: return denial(503, "unavailable")
            case .limited: return denial(429, "rate_limited")
            case .broken: return denial(500, "internal")
            case .none, .offline: break
            }
            guard known, let name else { return denial(401, "sign_in_required") }
            // A session that checks out is sent again with a later date. The older service sent none.
            return (200, terms(name), rules.persistent ? cookie(name) : [:])
        case ("POST", "/api/v1/auth/login"):
            let name = call.json["username"] as? String ?? ""
            if rules.full, call.json["replaceOldest"] as? Bool != true { return denial(409, "session_limit") }
            return (200, terms(name), cookie(name))
        case ("POST", "/api/v1/auth/logout"):
            return (200, #"{"ok":true}"#, [:])
        case ("GET", "/api/v1/library"):
            guard known else { return denial(401, "sign_in_required") }
            return (200, #"{"ok":true,"revision":1,"library":{}}"#, [:])
        case ("GET", "/api/v1/my-imports"):
            guard known else { return denial(401, "sign_in_required") }
            return (200, #"{"ok":true,"imports":[]}"#, [:])
        default:
            return denial(404, "not_found")
        }
    }
}

// One iPhone: its Keychain, its settings and the service it talks to. Each
// `open` is a launch of the app from nothing, as after it was closed.
@MainActor
private final class Phone {
    let vault = FakeVault()
    let desk = Desk()
    let suite = "FilmDeckSessionTests." + UUID().uuidString
    let marks: UserDefaults
    // The file an install leaves at its first launch. Nil for a phone that keeps none.
    var install: URL?
    let tracks: Bool
    var unlocked = true

    // recordsInstall false is a phone with nowhere to write that file.
    init(tracksInstall: Bool = false, recordsInstall: Bool = true) throws {
        marks = try XCTUnwrap(UserDefaults(suiteName: suite))
        tracks = tracksInstall
        if tracksInstall, recordsInstall {
            install = FileManager.default.temporaryDirectory
                .appendingPathComponent("FilmDeckSessionTests-" + UUID().uuidString)
                .appendingPathComponent("session-install")
        }
    }

    // Deleting the app takes its files and settings. The Keychain stays.
    func deleteApp() {
        if let install { try? FileManager.default.removeItem(at: install) }
        marks.removePersistentDomain(forName: suite)
    }

    func open(after days: Double = 0) -> (Library, WebCookieJar) {
        let jar = WebCookieJar(store: .nonPersistent(), vault: vault, marks: marks,
                               installed: install, tracksInstall: tracks)
        jar.now = { Date().addingTimeInterval(days * 86_400) }
        jar.unlockedNow = { [weak self] in self?.unlocked ?? true }
        return (Library(defaults: nil, api: API(transport: desk, jar: jar)), jar)
    }

    // A launch that is already signed in as this account.
    func signedIn(_ name: String = "mara") async throws {
        let (library, _) = open()
        try await library.signIn(username: name, password: "pass1234")
        XCTAssertEqual(library.account?.username, name)
    }

    var saved: SavedSession? {
        vault.stored.flatMap { try? JSONDecoder().decode(SavedSession.self, from: $0) }
    }
    var mark: String? { marks.string(forKey: WebCookieJar.markKey) }
    func forget() {
        marks.removePersistentDomain(forName: suite)
        guard let install else { return }
        try? FileManager.default.removeItem(at: install)
        try? FileManager.default.removeItem(at: install.deletingLastPathComponent())
    }
}

final class FilmDeckSessionTests: XCTestCase {
    private let ended = Notice(text: "Your session ended. Sign in to sync again.", error: true)

    // MARK: Closing the app

    @MainActor
    func testClosingTheAppKeepsTheAccountSignedIn() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        try await phone.signedIn()
        let kept = try XCTUnwrap(phone.vault.stored)
        let saved = try XCTUnwrap(phone.saved)
        XCTAssertEqual(saved.value, "session-mara")
        XCTAssertTrue(saved.persistent)
        XCTAssertEqual(saved.user, Account(id: "u_mara", username: "mara"))
        XCTAssertFalse(String(decoding: kept, as: UTF8.self).contains("pass1234"), "The password was saved.")
        let settings = String(describing: phone.marks.persistentDomain(forName: phone.suite) ?? [:])
        XCTAssertFalse(settings.contains("session-mara"), "The session was written outside the Keychain.")
        XCTAssertFalse(settings.contains("pass1234"))

        let (library, jar) = phone.open()
        let header = await jar.header()
        XCTAssertEqual(header, Desk.header("mara"))
        XCTAssertEqual(jar.owner?.username, "mara")
        await library.refresh()
        XCTAssertEqual(library.account?.username, "mara")
        XCTAssertNil(library.notice)
        XCTAssertEqual(phone.desk.sent("POST", "/api/v1/auth/login").count, 1, "The app signed in again by itself.")
        XCTAssertEqual(phone.desk.sent("GET", "/api/v1/auth/me").last?.cookie, Desk.header("mara"))
        XCTAssertEqual(phone.desk.sent("GET", "/api/v1/library").last?.cookie, Desk.header("mara"))
    }

    @MainActor
    func testAFailedCheckNeverSignsAnyoneOut() async throws {
        for trouble in [Desk.Trouble.offline, .unavailable, .limited, .broken] {
            let phone = try Phone()
            defer { phone.forget() }
            try await phone.signedIn()
            phone.desk.set { $0.trouble = trouble }
            let (library, jar) = phone.open()
            await library.refresh()
            XCTAssertEqual(library.account?.username, "mara", "\(trouble) signed the account out.")
            XCTAssertEqual(library.notice, Notice(text: "Sync unavailable. Pull down to retry.", error: true))
            let header = await jar.header()
            XCTAssertEqual(header, Desk.header("mara"))
            XCTAssertEqual(phone.saved?.value, "session-mara", "\(trouble) erased the saved session.")

            // The same launch recovers once the service answers, with no new sign-in.
            phone.desk.set { $0.trouble = .none }
            await library.refresh()
            XCTAssertEqual(library.account?.username, "mara")
            XCTAssertNil(library.notice)
            XCTAssertEqual(phone.desk.sent("POST", "/api/v1/auth/login").count, 1)

            // And so does the next launch after a failed one.
            phone.desk.set { $0.trouble = trouble }
            let (failed, _) = phone.open()
            await failed.refresh()
            phone.desk.set { $0.trouble = .none }
            let (later, _) = phone.open()
            await later.refresh()
            XCTAssertEqual(later.account?.username, "mara")
        }
    }

    // MARK: A locked Keychain

    @MainActor
    func testALockedKeychainDecidesNothing() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        try await phone.signedIn()
        phone.vault.locked = true
        let (library, jar) = phone.open()
        let none = await jar.header()
        XCTAssertNil(none)
        XCTAssertTrue(jar.pending)
        await library.refresh()
        XCTAssertNil(library.account)
        XCTAssertNil(library.notice, "A session that could not be read yet was called ended.")

        // A refusal of a request that went without the session says nothing about it.
        do {
            try await library.api.send(library.api.request("library"))
            XCTFail("The service answered a request with no session.")
        } catch let error as APIError {
            XCTAssertEqual(error.code, "session_replaced")
            XCTAssertFalse(error.sessionEnded)
        }

        phone.vault.locked = false
        XCTAssertEqual(phone.saved?.value, "session-mara", "The saved session was erased while it was locked.")
        XCTAssertEqual(phone.mark, WebCookieJar.Mark.held.rawValue)
        try await Task.sleep(for: .milliseconds(700))
        await library.refresh()
        XCTAssertFalse(jar.pending)
        XCTAssertEqual(library.account?.username, "mara")
        XCTAssertEqual(phone.desk.sent("POST", "/api/v1/auth/login").count, 1)
    }

    @MainActor
    func testUnlockingThePhoneBringsTheSessionBack() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        try await phone.signedIn()
        phone.vault.locked = true
        let (_, jar) = phone.open()
        let none = await jar.header()
        XCTAssertNil(none)
        let back = expectation(description: "The session came back")
        jar.onLateRestore = { back.fulfill() }
        phone.vault.locked = false
        NotificationCenter.default.post(name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        await fulfillment(of: [back], timeout: 5)
        let header = await jar.header()
        XCTAssertEqual(header, Desk.header("mara"))
    }

    @MainActor
    func testASignInWhileLockedIsSavedOnceItCanBe() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        phone.vault.locked = true
        let (library, jar) = phone.open()
        try await library.signIn(username: "mara", password: "pass1234")
        XCTAssertEqual(library.account?.username, "mara")
        XCTAssertNil(phone.vault.stored)
        XCTAssertNotEqual(phone.mark, WebCookieJar.Mark.held.rawValue, "A session that was never saved is marked as saved.")
        phone.vault.locked = false
        _ = await jar.header()
        XCTAssertEqual(phone.mark, WebCookieJar.Mark.held.rawValue)
        XCTAssertEqual(phone.saved?.value, "session-mara")
        XCTAssertEqual(phone.saved?.user?.username, "mara")
        let (later, _) = phone.open()
        await later.refresh()
        XCTAssertEqual(later.account?.username, "mara")
    }

    // MARK: Signing out

    @MainActor
    func testSigningOutLeavesNothingToComeBack() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        let (first, _) = phone.open()
        try await first.signIn(username: "mara", password: "pass1234")
        await first.signOut()
        XCTAssertNil(first.account)
        XCTAssertNil(phone.vault.stored)
        XCTAssertEqual(phone.mark, WebCookieJar.Mark.gone.rawValue)

        let before = phone.desk.calls.count
        let (library, jar) = phone.open()
        let header = await jar.header()
        XCTAssertNil(header)
        await library.refresh()
        XCTAssertNil(library.account)
        XCTAssertNil(library.notice)
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "A signed-out session was sent.")
    }

    // The Keychain can refuse to remove the session. It is still never used again.
    @MainActor
    func testASignOutThatCouldNotEraseStillHolds() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        let (first, jar) = phone.open()
        try await first.signIn(username: "mara", password: "pass1234")
        phone.vault.refusesErase = true
        await first.signOut()
        XCTAssertNil(first.account)
        XCTAssertNotNil(phone.vault.stored, "The test did not leave a session behind.")
        let same = await jar.header()
        XCTAssertNil(same)

        let before = phone.desk.calls.count
        let (stuck, stuckJar) = phone.open()
        let header = await stuckJar.header()
        XCTAssertNil(header)
        await stuck.refresh()
        XCTAssertNil(stuck.account)
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "A signed-out session was sent.")

        phone.vault.refusesErase = false
        let (later, laterJar) = phone.open()
        let after = await laterJar.header()
        XCTAssertNil(after)
        await later.refresh()
        XCTAssertNil(later.account)
        XCTAssertNil(phone.vault.stored, "The leftover session was never removed.")
    }

    // A sign-out that could not erase, then a sign-in that could not save:
    // the session left in the Keychain is the one that was signed out, and
    // no later launch may take it for the current one.
    @MainActor
    func testASessionThatCouldNotBeSavedNeverBringsBackAnOlderOne() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        let (first, _) = phone.open()
        try await first.signIn(username: "mara", password: "pass1234")
        phone.vault.refusesErase = true
        await first.signOut()
        phone.vault.refusesWrite = true
        try await first.signIn(username: "noor", password: "pass5678")
        XCTAssertEqual(first.account?.username, "noor")
        XCTAssertEqual(phone.saved?.value, "session-mara", "The test did not leave the signed-out session behind.")
        XCTAssertEqual(phone.mark, WebCookieJar.Mark.gone.rawValue, "The mark vouches for a session that was signed out.")

        // The app is closed before the Keychain takes the new session.
        phone.vault.refusesErase = false
        phone.vault.refusesWrite = false
        let before = phone.desk.calls.count
        let (later, jar) = phone.open()
        let header = await jar.header()
        XCTAssertNil(header, "A signed-out session came back.")
        await later.refresh()
        XCTAssertNil(later.account)
        XCTAssertNil(phone.vault.stored)
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "A signed-out session was sent.")
    }

    // MARK: Deleting the app

    // The Keychain outlives the app. A new install does not inherit the session.
    @MainActor
    func testDeletingTheAppSignsItOut() async throws {
        let phone = try Phone(tracksInstall: true)
        defer { phone.forget() }
        let marker = try XCTUnwrap(phone.install)
        try await phone.signedIn()
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "The first launch left no record of the install.")
        let (same, _) = phone.open()
        await same.refresh()
        XCTAssertEqual(same.account?.username, "mara", "Closing the app signed it out.")

        phone.deleteApp()
        XCTAssertEqual(phone.saved?.value, "session-mara", "The test did not leave a session in the Keychain.")
        let before = phone.desk.calls.count
        let (library, jar) = phone.open()
        let header = await jar.header()
        XCTAssertNil(header, "A new install took over the session of the one before it.")
        await library.refresh()
        XCTAssertNil(library.account)
        XCTAssertNil(phone.vault.stored)
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "An earlier install's session was sent.")

        // The new install keeps its own sign-in like any other.
        try await library.signIn(username: "noor", password: "pass5678")
        let (later, _) = phone.open()
        await later.refresh()
        XCTAssertEqual(later.account?.username, "noor")
    }

    // While the phone is locked a missing record proves nothing, so nothing
    // is erased and nothing is decided until it is unlocked.
    @MainActor
    func testANewInstallDecidesNothingWhileThePhoneIsLocked() async throws {
        let phone = try Phone(tracksInstall: true)
        defer { phone.forget() }
        try await phone.signedIn()
        phone.deleteApp()
        phone.unlocked = false
        let (library, jar) = phone.open()
        let none = await jar.header()
        XCTAssertNil(none)
        XCTAssertTrue(jar.pending)
        await library.refresh()
        XCTAssertNil(library.account)
        XCTAssertNotNil(phone.vault.stored, "The Keychain was erased while the phone was locked.")

        phone.unlocked = true
        try await Task.sleep(for: .milliseconds(700))
        let after = await jar.header()
        XCTAssertNil(after)
        XCTAssertFalse(jar.pending)
        XCTAssertNil(phone.vault.stored)
    }

    // The leftover session is erased before the install is recorded. An erase
    // that does not go through leaves no record, so the next launch tries
    // again, and the session is never used in between.
    @MainActor
    func testANewInstallThatCouldNotEraseTriesAgain() async throws {
        let phone = try Phone(tracksInstall: true)
        defer { phone.forget() }
        let marker = try XCTUnwrap(phone.install)
        try await phone.signedIn()
        phone.deleteApp()
        phone.vault.refusesErase = true
        let before = phone.desk.calls.count
        let (stuck, stuckJar) = phone.open()
        let none = await stuckJar.header()
        XCTAssertNil(none, "A new install took over the session of the one before it.")
        await stuck.refresh()
        XCTAssertNil(stuck.account)
        XCTAssertNotNil(phone.vault.stored, "The test did not leave a session in the Keychain.")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path),
                       "The install was recorded before the leftover session was gone.")
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "An earlier install's session was sent.")

        phone.vault.refusesErase = false
        let (later, laterJar) = phone.open()
        let after = await laterJar.header()
        XCTAssertNil(after)
        await later.refresh()
        XCTAssertNil(later.account)
        XCTAssertNil(phone.vault.stored, "The leftover session was never removed.")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "The install was never recorded.")
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "An earlier install's session was sent.")
    }

    // With nowhere to record the install, the settings say whose session it
    // is: they are removed with the app and the Keychain is not.
    @MainActor
    func testAnInstallThatCannotBeRecordedKeepsOnlyItsOwnSession() async throws {
        let phone = try Phone(tracksInstall: true, recordsInstall: false)
        defer { phone.forget() }
        try await phone.signedIn()
        let (same, _) = phone.open()
        await same.refresh()
        XCTAssertEqual(same.account?.username, "mara", "Closing the app signed it out.")

        phone.deleteApp()
        XCTAssertEqual(phone.saved?.value, "session-mara", "The test did not leave a session in the Keychain.")
        let before = phone.desk.calls.count
        let (library, jar) = phone.open()
        let header = await jar.header()
        XCTAssertNil(header, "A new install took over the session of the one before it.")
        await library.refresh()
        XCTAssertNil(library.account)
        XCTAssertNil(phone.vault.stored)
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "An earlier install's session was sent.")
    }

    @MainActor
    func testAnotherAccountLeavesOnlyItsOwnSession() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        let (first, _) = phone.open()
        try await first.signIn(username: "mara", password: "pass1234")
        await first.signOut()
        try await first.signIn(username: "noor", password: "pass5678")
        XCTAssertEqual(first.account?.username, "noor")
        XCTAssertEqual(phone.saved?.value, "session-noor")
        XCTAssertEqual(phone.saved?.user?.id, "u_noor")

        let before = phone.desk.calls.count
        let (library, _) = phone.open()
        await library.refresh()
        XCTAssertEqual(library.account, Account(id: "u_noor", username: "noor"))
        let sent = phone.desk.calls.dropFirst(before).compactMap(\.cookie)
        XCTAssertFalse(sent.isEmpty)
        XCTAssertTrue(sent.allSatisfy { $0 == Desk.header("noor") }, "The first account's session was sent.")
    }

    // MARK: The service ending a session

    @MainActor
    func testARevokedSessionIsClearedAndStaysCleared() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        try await phone.signedIn()
        phone.desk.set { $0.revoked = ["mara"] }
        let (library, jar) = phone.open()
        await library.refresh()
        XCTAssertNil(library.account)
        XCTAssertEqual(library.notice, ended)
        let header = await jar.header()
        XCTAssertNil(header)
        XCTAssertNil(phone.vault.stored)
        XCTAssertEqual(phone.mark, WebCookieJar.Mark.gone.rawValue)

        // Even if the service would take it again, the phone no longer has it.
        phone.desk.set { $0.revoked = [] }
        let before = phone.desk.calls.count
        let (later, _) = phone.open()
        await later.refresh()
        XCTAssertNil(later.account)
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "A revoked session was sent.")
    }

    @MainActor
    func testAnAnswerAboutAnOlderSessionCannotEndTheNewOne() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        let (library, jar) = phone.open()
        try await library.signIn(username: "mara", password: "pass1234")
        let old = try await library.api.request("library")
        await library.signOut()
        try await library.signIn(username: "noor", password: "pass5678")
        phone.desk.set { $0.revoked = ["mara"] }
        do {
            try await library.api.send(old)
            XCTFail("The revoked session was accepted.")
        } catch let error as APIError {
            XCTAssertEqual(error.code, "session_replaced")
            XCTAssertFalse(error.sessionEnded)
        }
        let header = await jar.header()
        XCTAssertEqual(header, Desk.header("noor"))
        XCTAssertEqual(phone.saved?.value, "session-noor")
        XCTAssertEqual(library.account?.username, "noor")
    }

    // MARK: Time away

    // A session the service calls persistent has no end date on this phone.
    @MainActor
    func testALastingSessionOutlivesItsCookie() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        try await phone.signedIn()
        for days in [31.0, 401, 4_000] {
            let (library, jar) = phone.open(after: days)
            let header = await jar.header()
            XCTAssertEqual(header, Desk.header("mara"), "Gone after \(days) days away.")
            await library.refresh()
            XCTAssertEqual(library.account?.username, "mara", "Signed out after \(days) days away.")
            XCTAssertNil(library.notice)
            XCTAssertEqual(phone.saved?.value, "session-mara")
        }
        XCTAssertEqual(phone.desk.sent("POST", "/api/v1/auth/login").count, 1, "Time away asked for a new sign-in.")
    }

    // An older service ended each session thirty days after the sign-in. One
    // of those is not kept past its date, and never comes back.
    @MainActor
    func testAnOlderSessionEndsOnItsOwnDate() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        phone.desk.set { $0.persistent = false }
        try await phone.signedIn()
        let saved = try XCTUnwrap(phone.saved)
        XCTAssertFalse(saved.persistent)
        let ends = try XCTUnwrap(saved.ends)
        XCTAssertEqual(ends, Date().timeIntervalSince1970 + 2_592_000, accuracy: 120)

        let (still, _) = phone.open(after: 29)
        await still.refresh()
        XCTAssertEqual(still.account?.username, "mara")
        XCTAssertFalse(phone.saved?.persistent ?? true, "A session the service never called persistent was kept as one.")

        let before = phone.desk.calls.count
        let (library, jar) = phone.open(after: 31)
        let header = await jar.header()
        XCTAssertNil(header)
        await library.refresh()
        XCTAssertNil(library.account)
        XCTAssertNil(phone.vault.stored)
        XCTAssertTrue(phone.desk.calls.dropFirst(before).allSatisfy { $0.cookie == nil }, "An ended session was sent.")

        let (later, laterJar) = phone.open()
        let after = await laterJar.header()
        XCTAssertNil(after, "An ended session came back.")
        await later.refresh()
        XCTAssertNil(later.account)
    }

    // The service now keeps sessions that were still good. The next check
    // says so, and from then on the session has no end date here either.
    @MainActor
    func testAnOlderSessionBecomesLastingOnceTheServiceSaysSo() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        phone.desk.set { $0.persistent = false }
        try await phone.signedIn()
        let first = try XCTUnwrap(phone.saved?.ends)
        phone.desk.set { $0.persistent = true }
        let (library, _) = phone.open(after: 20)
        await library.refresh()
        XCTAssertEqual(library.account?.username, "mara")
        let saved = try XCTUnwrap(phone.saved)
        XCTAssertTrue(saved.persistent)
        XCTAssertEqual(saved.value, "session-mara")
        XCTAssertGreaterThan(try XCTUnwrap(saved.ends), first + 30_000_000, "The later date the service sent was not kept.")

        let (later, _) = phone.open(after: 401)
        await later.refresh()
        XCTAssertEqual(later.account?.username, "mara")
        XCTAssertEqual(phone.desk.sent("POST", "/api/v1/auth/login").count, 1)
    }

    // Only the session that asked is renewed.
    @MainActor
    func testARenewalForAnotherSessionIsIgnored() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        let (library, jar) = phone.open()
        try await library.signIn(username: "mara", password: "pass1234")
        let url = try XCTUnwrap(URL(string: Site.base + "/api/v1/auth/me"))
        let line = Desk.header("noor") + "; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=34560000"
        let answer = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                                    headerFields: ["Set-Cookie": line]))
        await jar.renew(answer, sent: Desk.header("noor"))
        await jar.renew(answer, sent: nil)
        let header = await jar.header()
        XCTAssertEqual(header, Desk.header("mara"))
        XCTAssertEqual(phone.saved?.value, "session-mara")
        XCTAssertEqual(phone.saved?.user?.username, "mara")

        // A cookie from anywhere but FilmDeck's own host is not one at all.
        let elsewhere = try XCTUnwrap(URL(string: "https://example.com/api/v1/auth/me"))
        let foreign = try XCTUnwrap(HTTPURLResponse(url: elsewhere, statusCode: 200, httpVersion: "HTTP/1.1",
                                                     headerFields: ["Set-Cookie": line]))
        await jar.renew(foreign, sent: Desk.header("mara"))
        await jar.accept(foreign)
        let same = await jar.header()
        XCTAssertEqual(same, Desk.header("mara"))
    }

    // MARK: Too many devices

    @MainActor
    func testTheDeviceLimitSignsNothingOutUntilAsked() async throws {
        let phone = try Phone()
        defer { phone.forget() }
        phone.desk.set { $0.full = true }
        let (library, _) = phone.open()
        do {
            try await library.signIn(username: "mara", password: "pass1234")
            XCTFail("The sign-in went through.")
        } catch let error as APIError {
            XCTAssertTrue(error.sessionLimit)
            XCTAssertFalse(error.sessionEnded)
        }
        XCTAssertNil(library.account)
        XCTAssertNil(phone.vault.stored)
        let asked = phone.desk.sent("POST", "/api/v1/auth/login")
        XCTAssertEqual(asked.count, 1, "The app tried again by itself.")
        XCTAssertFalse(asked[0].body.contains("replaceOldest"), "The first try asked to sign a device out.")

        try await library.signIn(username: "mara", password: "pass1234", replaceOldest: true)
        XCTAssertEqual(library.account?.username, "mara")
        let again = phone.desk.sent("POST", "/api/v1/auth/login")
        XCTAssertEqual(again.count, 2)
        XCTAssertTrue(again[1].body.contains(#""replaceOldest":true"#))
        XCTAssertEqual(again[1].json["username"] as? String, "mara")
        XCTAssertEqual(again[1].json["password"] as? String, "pass1234")
        XCTAssertEqual(phone.saved?.value, "session-mara")
    }

    // MARK: The real Keychain

    func testTheKeychainItemStaysOnThisDevice() throws {
        let service = "com.filmdeck.app.session.test." + UUID().uuidString
        let vault = KeychainVault(service: service)
        defer { _ = vault.erase() }
        XCTAssertEqual(vault.read(), .empty)
        XCTAssertTrue(vault.erase(), "Erasing nothing failed.")
        XCTAssertTrue(vault.write(Data("first".utf8)), "The Keychain refused a new item.")
        XCTAssertEqual(vault.read(), .found(Data("first".utf8)))
        XCTAssertTrue(vault.write(Data("second".utf8)))
        XCTAssertEqual(vault.read(), .found(Data("second".utf8)))

        let ask: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service,
                                    kSecAttrSynchronizable: kSecAttrSynchronizableAny,
                                    kSecReturnAttributes: true, kSecMatchLimit: kSecMatchLimitAll]
        var found: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(ask as CFDictionary, &found), errSecSuccess)
        let items = try XCTUnwrap(found as? [[String: Any]])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0][kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertNotEqual(items[0][kSecAttrSynchronizable as String] as? Bool, true, "The session would sync to iCloud.")

        XCTAssertTrue(vault.erase())
        XCTAssertEqual(vault.read(), .empty)
    }

    // A whole launch against the real Keychain: saved, read back, signed out.
    @MainActor
    func testTheRealKeychainBringsASessionBack() async throws {
        let suite = "FilmDeckSessionTests." + UUID().uuidString
        let marks = try XCTUnwrap(UserDefaults(suiteName: suite))
        let vault = KeychainVault(service: "com.filmdeck.app.session.test." + UUID().uuidString)
        defer {
            _ = vault.erase()
            marks.removePersistentDomain(forName: suite)
        }
        let desk = Desk()
        func open() -> Library {
            let jar = WebCookieJar(store: .nonPersistent(), vault: vault, marks: marks)
            return Library(defaults: nil, api: API(transport: desk, jar: jar))
        }
        let first = open()
        try await first.signIn(username: "mara", password: "pass1234")
        guard case .found(let bytes) = vault.read() else { return XCTFail("Nothing reached the Keychain.") }
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).contains("pass1234"))

        let second = open()
        await second.refresh()
        XCTAssertEqual(second.account?.username, "mara")
        await second.signOut()
        XCTAssertEqual(vault.read(), .empty)

        let third = open()
        await third.refresh()
        XCTAssertNil(third.account)
        XCTAssertEqual(desk.sent("POST", "/api/v1/auth/login").count, 1)
    }

    // MARK: An earlier version

    // Earlier versions kept the session in WebKit alone. The first launch of
    // this one takes it from there and, once the service confirms it, keeps
    // it in the Keychain.
    @MainActor
    func testAnEarlierVersionsSessionMovesToTheKeychain() async throws {
        let store = WKWebsiteDataStore(forIdentifier: UUID())
        let line = Desk.header("mara") + "; Path=/; Secure; HttpOnly; SameSite=Lax; Max-Age=2592000"
        let cookie = try XCTUnwrap(HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": line], for: Site.home).first)
        let written = XCTestExpectation(description: "WebKit kept the cookie")
        let keeper = WKWebView(frame: .zero, configuration: {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = store
            return config
        }())
        store.httpCookieStore.setCookie(cookie) { written.fulfill() }
        guard await XCTWaiter().fulfillment(of: [written], timeout: 15) == .completed else {
            throw XCTSkip("WebKit's cookie store did not answer in this run, so there was nothing to move.")
        }
        _ = keeper

        // An update has no record of its install yet, and nothing in the Keychain.
        let phone = try Phone(tracksInstall: true)
        defer { phone.forget() }
        phone.desk.set { $0.persistent = false }
        let jar = WebCookieJar(store: store, vault: phone.vault, marks: phone.marks, installed: phone.install)
        let library = Library(defaults: nil, api: API(transport: phone.desk, jar: jar))
        var header: String?
        let limit = ContinuousClock.now + .seconds(40)
        while header == nil, ContinuousClock.now < limit {
            header = await jar.header()
            if header == nil { try await Task.sleep(for: .milliseconds(250)) }
        }
        XCTAssertEqual(header, Desk.header("mara"), "The earlier version's session was not found.")
        XCTAssertNil(phone.vault.stored, "A session the service had not confirmed was saved.")
        await library.refresh()
        XCTAssertEqual(library.account?.username, "mara")
        XCTAssertEqual(phone.saved?.value, "session-mara")
        XCTAssertEqual(phone.saved?.user?.username, "mara")
        XCTAssertEqual(phone.desk.sent("POST", "/api/v1/auth/login").count, 0)

        // From then on the Keychain alone brings it back.
        let (later, _) = phone.open()
        await later.refresh()
        XCTAssertEqual(later.account?.username, "mara")
    }
}
