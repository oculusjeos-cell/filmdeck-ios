import Foundation
import AVFoundation
import Observation
import WebKit

// What FilmDeck answers when asked for media it hosts itself.
struct PlayConfig: Decodable {
    let imdb: String
    var playbackUrls: [String]?
    var mediaKey: String?
    var loadToken: String?
}

// The outside source keeps two real files for a title, Nebula and Aurora.
// Automatic leaves the pick to FilmDeck, which starts on Nebula unless it
// has moved that title for its language or identity.
enum WebServer: String, CaseIterable, Identifiable {
    case auto, nebula, aurora
    var id: String { rawValue }
    var label: String { self == .auto ? "Automatic" : rawValue.capitalized }

    // The two real files, in the order they are tried.
    static let files: [WebServer] = [.nebula, .aurora]

    // The file this choice asks for.
    var file: WebServer { self == .aurora ? .aurora : .nebula }

    // The file behind a server name the page reports. Orbit and Wave are
    // names the source accepts and answers with Nebula's file.
    static func file(named name: String) -> WebServer? {
        switch name {
        case "aurora": return .aurora
        case "nebula", "orbit", "wave": return .nebula
        default: return nil
        }
    }
}

// What FilmDeck says about one title's servers, in the headers of its own
// page: the files it will not play for that title, and the one it plays
// instead. A title with no such headers has both files open.
struct ServerRule: Equatable {
    static let excludedHeader = "X-FilmDeck-Cine-Excluded"
    static let preferredHeader = "X-FilmDeck-Cine-Preferred"
    static let open = ServerRule()

    private(set) var excluded: Set<WebServer> = []
    private(set) var preferred: WebServer?
    // Names in the headers that are not one of the two files. Counted, not used.
    private(set) var unread = 0

    init(excluded: String? = nil, preferred: String? = nil) {
        var skipped = 0
        func files(_ text: String?) -> [WebServer] {
            (text ?? "").split(separator: ",").compactMap { part -> WebServer? in
                let name = part.trimmingCharacters(in: .whitespaces).lowercased()
                if name.isEmpty { return nil }
                if let file = WebServer.files.first(where: { $0.rawValue == name }) { return file }
                skipped += 1
                return nil
            }
        }
        let barred = Set(files(excluded))
        self.excluded = barred
        // A preferred file that is also ruled out is no preference.
        self.preferred = files(preferred).first { !barred.contains($0) }
        unread = skipped
    }

    // Reads the ruling from FilmDeck's own answer. Header names match in any case.
    init(_ answer: HTTPURLResponse) {
        self.init(excluded: answer.value(forHTTPHeaderField: Self.excludedHeader),
                  preferred: answer.value(forHTTPHeaderField: Self.preferredHeader))
    }

    // The files FilmDeck will play for the title.
    var allowed: [WebServer] { WebServer.files.filter { !excluded.contains($0) } }

    // What the viewer can pick between. One file is no choice, and Automatic
    // next to it would be the same request under another name.
    var choices: [WebServer] { allowed.count > 1 ? WebServer.allCases : [] }

    // The request that stands in for one FilmDeck will not play.
    func stand(in server: WebServer) -> WebServer {
        excluded.contains(server.file) ? (preferred ?? .auto) : server
    }

    // One line for tests and reports.
    var words: String {
        guard !excluded.isEmpty else { return "open" }
        var text = "excluded " + WebServer.files.filter { excluded.contains($0) }.map(\.rawValue).joined(separator: " ")
        if let preferred { text += ", preferred " + preferred.rawValue }
        return text
    }
}

// One load of the outside source: what was asked for, the file the page said
// it used, and how the load ended if it failed.
struct Attempt: Equatable {
    let server: WebServer
    var picked = false
    var file: String?
    var reason: String?
    var remote = false

    var words: String {
        var text = (picked ? "picked " : "") + server.rawValue
        if let file { text += "=" + file }
        if let reason { text += (remote ? " remote " : " local ") + reason }
        return text
    }
}

// What the player does by itself when the outside source fails. A start makes
// at most three loads and never asks the same file twice for the same reason,
// so it cannot loop: the page gets one fresh load when it never reached this
// phone or only ran out of time, and the other real file gets one load. A
// language or identity ruling is final. A file FilmDeck ruled out for the
// title is never asked for, and the one file left gets the fresh load instead.
// When nothing is left the viewer chooses.
struct Recovery: Equatable {
    enum Remedy: Equatable { case reload, change, settled }

    static let limit = 3
    private(set) var loads = 0
    private(set) var tried: Set<WebServer> = []
    private(set) var reloaded = false
    // The files FilmDeck will not play for this title.
    var barred: Set<WebServer> = []

    static func remedy(for reason: String) -> Remedy {
        switch reason {
        case "wrong-language", "source-identity-mismatch", "not-in-library", "special":
            // FilmDeck ruled on this title. Another server is not a way around it.
            return .settled
        case "no-response", "excluded-server":
            // The page never came, or came up on a file FilmDeck ruled out.
            return .reload
        default:
            // "page-" failures mean FilmDeck's own page did not load or stopped here.
            return reason.hasPrefix("page-") ? .reload : .change
        }
    }

    // Failures that say the load ran out of time, not that the file is bad.
    static func passing(_ reason: String) -> Bool {
        ["no-progress", "silent", "source-down", "unknown"].contains(reason)
    }

    // Failures that say the file itself is no good, however often it is loaded.
    static func spent(_ reason: String) -> Bool {
        ["no-stream", "runtime-mismatch"].contains(reason)
    }

    // The choice that asks for the other real file. Nil when FilmDeck itself
    // moved an automatic start off the usual file: that is its ruling.
    static func other(than server: WebServer, playing: WebServer?) -> WebServer? {
        if server == .auto, playing == .aurora { return nil }
        return (playing ?? server.file) == .aurora ? .auto : .aurora
    }

    // What "Other server" asks for: the file that is not the current one, and
    // never the same request again. Nil when FilmDeck plays only one file for
    // the title, because then there is no other.
    static func manual(after server: WebServer, playing: WebServer?, barred: Set<WebServer> = []) -> WebServer? {
        guard WebServer.files.filter({ !barred.contains($0) }).count > 1 else { return nil }
        let wanted: WebServer
        if (playing ?? server.file) == .aurora {
            wanted = server == .auto ? .nebula : .auto
        } else {
            wanted = .aurora
        }
        if wanted != server { return wanted }
        return server == .aurora ? .auto : .aurora
    }

    mutating func began(_ server: WebServer) {
        loads += 1
        tried.insert(server.file)
    }

    mutating func heard(_ name: String) {
        if let file = WebServer.file(named: name) { tried.insert(file) }
    }

    // The server to load next, or nil when the viewer has to choose.
    mutating func next(after reason: String, on server: WebServer, playing: WebServer?) -> WebServer? {
        guard loads < Self.limit else { return nil }
        let remedy = Self.remedy(for: reason)
        if remedy == .settled { return nil }
        if remedy == .reload, !reloaded {
            reloaded = true
            return server
        }
        let other = Self.other(than: server, playing: playing)
        if let other, !barred.contains(other.file), !tried.contains(other.file) { return other }
        // The one file FilmDeck allows has nowhere else to go, so unless the
        // file itself is no good it gets the fresh load.
        let alone = other.map { barred.contains($0.file) } ?? false
        if Self.passing(reason) || (alone && !Self.spent(reason)), !reloaded {
            reloaded = true
            return server
        }
        return nil
    }
}

// How long the outside source gets. The page gives a silent source 22 seconds
// and may load it again inside that window, so the start bound leaves that
// window whole plus the time the page needs to get here.
struct Pace: Equatable {
    var start = 35.0
    // A playing picture that has stopped moving for this long is replaced.
    var stall = 25.0
    // And shows as buffering after this long.
    var buffer = 6.0

    static let live = Pace()
    // Scripted test runs do not wait on a real page.
    static let quick = Pace(start: 4, stall: 4, buffer: 1.5)
}

struct CaptionTrack: Decodable, Identifiable, Equatable {
    let code: String
    let label: String
    var tag: String?
    var id: String { code }
}

// One audio language a file carries.
struct Voice: Identifiable, Equatable {
    let id: Int
    let label: String
    var code: String?
}

struct Cue: Equatable {
    let start: Double
    let end: Double
    let text: String
}

enum Captions {
    // Reads WebVTT cues. Markup inside a cue is dropped.
    static func parse(_ source: String) -> [Cue] {
        let text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var cues: [Cue] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let at = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let times = lines[at].components(separatedBy: "-->")
            guard times.count == 2, let start = seconds(times[0]),
                  let end = seconds(times[1].trimmingCharacters(in: .whitespaces).components(separatedBy: " ")[0]),
                  end > start else { continue }
            let body = lines[(at + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { cues.append(Cue(start: start, end: end, text: body)) }
        }
        return cues.sorted { $0.start < $1.start }
    }

    static func seconds(_ stamp: String) -> Double? {
        let parts = stamp.trimmingCharacters(in: .whitespaces).components(separatedBy: ":")
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for part in parts {
            guard let value = Double(part.replacingOccurrences(of: ",", with: ".")), value >= 0 else { return nil }
            total = total * 60 + value
        }
        return total
    }

    static func text(at time: Double, in cues: [Cue]) -> String? {
        cues.first { time >= $0.start && time < $0.end }?.text
    }
}

// Messages from FilmDeck's video-only page. Each one must carry the token and
// media identity this player asked for, or it is ignored.
enum ShellEvent: Equatable {
    case waiting
    case good
    case failed(String)
    case progress(time: Double, duration: Double, ended: Bool)
    case state(time: Double, duration: Double, paused: Bool, muted: Bool)
    case playback(paused: Bool)
    case server(String)

    static func parse(_ body: [String: Any], token: String, mediaKey: String) -> ShellEvent? {
        guard body["loadToken"] as? String == token, body["mediaKey"] as? String == mediaKey,
              let type = body["type"] as? String else { return nil }
        func number(_ key: String) -> Double {
            guard let value = (body[key] as? NSNumber)?.doubleValue, value.isFinite, value >= 0 else { return 0 }
            return value
        }
        func flag(_ key: String) -> Bool { (body[key] as? Bool) ?? false }
        switch type {
        case "filmdeck-source-waiting": return .waiting
        case "filmdeck-source-good": return .good
        case "filmdeck-source-failed":
            let reason = (body["reason"] as? String) ?? "unknown"
            let safe = reason.range(of: #"^[a-z0-9-]{1,48}\z"#, options: .regularExpression) != nil
            return .failed(safe ? reason : "unknown")
        case "fd-progress":
            return .progress(time: number("currentTime"), duration: number("duration"), ended: flag("ended"))
        case "filmdeck-outside-state":
            return .state(time: number("currentTime"), duration: number("duration"),
                          paused: flag("paused"), muted: flag("muted"))
        case "filmdeck-playback-state": return .playback(paused: flag("paused"))
        case "filmdeck-outside-server":
            guard let name = body["server"] as? String,
                  name.range(of: #"^[a-z]{2,12}\z"#, options: .regularExpression) != nil else { return nil }
            return .server(name)
        default: return nil
        }
    }

    static func words(for reason: String) -> String {
        switch reason {
        case "source-down", "no-stream", "not-in-library": return "This title is not available right now."
        case "wrong-language": return "This source has the wrong language."
        case "runtime-mismatch", "source-identity-mismatch", "excluded-server":
            return "This source did not match the title."
        default: return "This source stopped responding."
        }
    }
}

// Only the first FilmDeck document can load in the main frame. Its sandboxed
// provider frame is the one other document allowed.
enum FramePolicy {
    static func allows(_ url: URL, top: Bool, initial: URL, firstLoad: Bool) -> Bool {
        if top { return firstLoad && Site.firstParty(url) && url == initial }
        if url.absoluteString == "about:blank" { return true }
        guard Site.https(url) else { return false }
        if Site.firstParty(url) {
            return url.path == "/player" || url.path.hasPrefix("/p/") || url.path.hasPrefix("/embed/")
        }
        return url.host == "cinesrc.st" && url.path.hasPrefix("/embed/")
    }
}

enum Playback {
    static func token() -> String {
        let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789")
        return String((0..<24).map { _ in letters.randomElement() ?? "a" })
    }

    static func validToken(_ token: String) -> Bool {
        token.range(of: #"^[A-Za-z0-9_-]{1,96}\z"#, options: .regularExpression) != nil
    }

    private static func address(_ path: String, _ items: [URLQueryItem]) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = Site.host
        parts.path = path
        parts.queryItems = items
        guard let url = parts.url, Site.firstParty(url) else { return nil }
        return url
    }

    private static func identity(_ item: Selection, token: String) -> [URLQueryItem]? {
        guard item.valid, validToken(token) else { return nil }
        var items = [URLQueryItem(name: "fd-load", value: token)]
        if item.film.isSeries {
            items.append(URLQueryItem(name: "kind", value: "tv"))
            items.append(URLQueryItem(name: "s", value: String(item.season)))
            items.append(URLQueryItem(name: "e", value: String(item.episode)))
        }
        return items
    }

    // Asks for media FilmDeck hosts itself, as data. No page is loaded.
    // `audio` and `caption` are the account's choices for this title, which
    // FilmDeck uses when it picks the file.
    static func direct(_ item: Selection, token: String, audio: String? = nil, caption: String? = nil) -> URL? {
        guard var items = identity(item, token: token) else { return nil }
        if let audio, audio.range(of: #"^[a-z]{2}\z"#, options: .regularExpression) != nil {
            items.append(URLQueryItem(name: "fd-audio", value: audio))
        }
        if let caption, caption.range(of: #"^[a-z0-9-]{1,16}\z"#, options: .regularExpression) != nil {
            items.append(URLQueryItem(name: "fd-caption", value: caption))
        }
        return address("/p/direct/" + item.film.imdb, [URLQueryItem(name: "fd-session", value: "1")] + items)
    }

    // FilmDeck's video-only page for an outside source. Specials have none.
    static func shell(_ item: Selection, token: String, resume: Double = 0, server: WebServer = .auto,
                      caption: String? = nil, muted: Bool = false) -> URL? {
        guard var items = identity(item, token: token) else { return nil }
        if item.film.isSeries && (item.season < 1 || item.episode < 1) { return nil }
        if resume.isFinite, resume >= 5 {
            items.append(URLQueryItem(name: "resume", value: String(Int(min(resume, 86_400)))))
        }
        if server != .auto { items.append(URLQueryItem(name: "fd-cinesrc-server", value: server.rawValue)) }
        if let caption, caption.range(of: #"^[A-Za-z-]{2,12}\z"#, options: .regularExpression) != nil {
            items.append(URLQueryItem(name: "fd-caption", value: caption))
        }
        if muted { items.append(URLQueryItem(name: "fd-muted", value: "1")) }
        return address("/p/cinesrc/" + item.film.imdb, items)
    }

    // The answer must name the exact title and token that were asked for.
    static func media(_ config: PlayConfig, for item: Selection, token: String) -> URL? {
        guard config.imdb == item.film.imdb, config.loadToken == token, config.mediaKey == item.id else { return nil }
        for path in config.playbackUrls ?? [] where path.hasPrefix("/") && !path.hasPrefix("//") {
            if let url = URL(string: Site.base + path), Site.firstParty(url) { return url }
        }
        return nil
    }

    static func subtitles(_ item: Selection, language: String?) -> String? {
        guard item.valid else { return nil }
        if let language, language.range(of: #"^[A-Za-z-]{2,12}\z"#, options: .regularExpression) == nil { return nil }
        var path = "/subtitles/\(item.film.imdb)?" + (language.map { "lang=\($0)" } ?? "list=1")
        if item.film.isSeries { path += "&kind=tv&s=\(max(item.season, 1))&e=\(max(item.episode, 1))" }
        return path
    }

    // Why the native player gave up, as a short code that is safe to log:
    // where the error came from and its number, never an address or a message.
    static func failureCode(_ error: Error?) -> String {
        func part(_ error: NSError) -> String {
            let tag: String
            switch error.domain {
            case AVFoundationErrorDomain: tag = "avf"
            case NSURLErrorDomain: tag = "url"
            case NSOSStatusErrorDomain: tag = "os"
            case "CoreMediaErrorDomain": tag = "cm"
            case "FilmDeckMedia": tag = "media"
            default: tag = "x"
            }
            return tag + String(error.code)
        }
        guard let error else { return "native-playback-failed" }
        let top = error as NSError
        var code = "native-playback-failed:" + part(top)
        if let under = top.userInfo[NSUnderlyingErrorKey] as? NSError { code += ":" + part(under) }
        return String(code.prefix(48))
    }

    // Where the outside source's picture sits: the whole screen when the phone
    // is on its side, and a centered 16:9 frame when it is upright. The page
    // is always wider than tall, so it never asks for the phone to be turned.
    static func picture(in screen: CGSize) -> CGSize {
        guard screen.width > 0, screen.height > 0 else { return .zero }
        if screen.width >= screen.height { return screen }
        return CGSize(width: screen.width, height: (screen.width * 9 / 16).rounded())
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

// What the player needs from one load of the outside source. The real one is
// a locked web view. Test runs use one that follows a script.
@MainActor
protocol OutsideSurface: AnyObject {
    var onEvent: ((ShellEvent) -> Void)? { get set }
    // A failure the page could not report itself, and whether it was remote.
    var onFailure: ((String, Bool) -> Void)? { get set }
    // What FilmDeck's own answer said about this title's servers.
    var onRule: ((ServerRule) -> Void)? { get set }
    // FilmDeck's page reached this phone.
    var arrived: Bool { get }
    func tap()
    func command(_ name: String, time: Double?, value: Any?)
    // Stops the sound at once.
    func hush()
    // After this the surface says and does nothing more.
    func teardown()
}

// FilmDeck's video-only page in a locked web view. It shows the picture and
// nothing else. Touches never reach it, popups never open, and its script
// bridge lives in a separate world the provider frame cannot see.
@MainActor
final class WebPlayer: NSObject, OutsideSurface, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let view: WKWebView
    private let initial: URL
    private let token: String
    private let mediaKey: String
    private let world: WKContentWorld
    private var admitted = false
    private var attached = false
    private(set) var arrived = false
    var onEvent: ((ShellEvent) -> Void)?
    var onFailure: ((String, Bool) -> Void)?
    var onRule: ((ServerRule) -> Void)?

    init(url: URL, token: String, mediaKey: String, store: WKWebsiteDataStore) {
        initial = url
        self.token = token
        self.mediaKey = mediaKey
        let bridgeWorld = WKContentWorld.world(name: "FilmDeckBridge")
        world = bridgeWorld
        let config = WKWebViewConfiguration()
        config.websiteDataStore = store
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let bridge = """
        (function () {
          window.addEventListener('message', function (event) {
            if (event.origin !== location.origin) return;
            var data = event.data;
            if (!data || typeof data !== 'object' || typeof data.type !== 'string') return;
            try { window.webkit.messageHandlers.deck.postMessage(JSON.stringify(data)); } catch (_) {}
          });
        })();
        """
        config.userContentController.addUserScript(
            WKUserScript(source: bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: bridgeWorld))
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        view.configuration.userContentController.add(self, contentWorld: bridgeWorld, name: "deck")
        attached = true
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        view.isUserInteractionEnabled = false
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.accessibilityElementsHidden = true
        view.load(URLRequest(url: url))
    }

    func teardown() {
        onEvent = nil
        onFailure = nil
        onRule = nil
        view.stopLoading()
        view.pauseAllMediaPlayback(completionHandler: nil)
        if attached {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "deck", contentWorld: world)
            attached = false
        }
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.loadHTMLString("", baseURL: nil)
        view.removeFromSuperview()
    }

    func hush() {
        view.pauseAllMediaPlayback(completionHandler: nil)
    }

    // Before the source is confirmed the page only accepts its own tap target.
    func tap() {
        view.evaluateJavaScript("var c = document.getElementById('controls'); if (c) c.click();", completionHandler: nil)
    }

    func command(_ name: String, time: Double?, value: Any?) {
        var payload: [String: Any] = [
            "type": "filmdeck-outside-command", "loadToken": token, "mediaKey": mediaKey, "command": name
        ]
        if let time { payload["time"] = time }
        if let value { payload["value"] = value }
        guard let bytes = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: bytes, encoding: .utf8) else { return }
        view.evaluateJavaScript("window.postMessage(\(json), location.origin);", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "deck", message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.host == Site.host,
              let text = message.body as? String, text.utf8.count <= 4096,
              let body = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let event = ShellEvent.parse(body, token: token, mediaKey: mediaKey) else { return }
        arrived = true
        onEvent?(event)
    }

    // The first bytes of FilmDeck's page are here. Its frame may still be loading.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        arrived = true
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.targetFrame, let url = action.request.url, !action.shouldPerformDownload,
              FramePolicy.allows(url, top: target.isMainFrame, initial: initial, firstLoad: !admitted)
        else { decisionHandler(.cancel); return }
        if target.isMainFrame { admitted = true }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = response.response.url.map {
            FramePolicy.allows($0, top: response.isForMainFrame, initial: initial, firstLoad: true)
        } ?? false
        if response.isForMainFrame, let status = (response.response as? HTTPURLResponse)?.statusCode, status != 200 {
            decisionHandler(.cancel)
            onFailure?("page-status-\(status)", true)
            return
        }
        // The answer to the exact page this player asked for says which
        // servers FilmDeck plays for the title. It is read here, from the one
        // request already made, before the page runs.
        if response.isForMainFrame, allowed, let answer = response.response as? HTTPURLResponse, answer.url == initial {
            onRule?(ServerRule(answer))
        }
        decisionHandler(allowed && response.canShowMIMEType ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        report(error)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFailure?("page-stopped", false) }

    private func report(_ error: Error) {
        let code = (error as NSError).code
        // Refused navigations are this player's own policy at work.
        if code == NSURLErrorCancelled || code == 102 { return }
        onFailure?("page-load-\(code)", true)
    }
}

@MainActor @Observable
final class PlayerModel {
    enum Kind: String { case native, web, simulated }
    enum Phase: Equatable {
        case loading, playing, paused
        case failed(reason: String, remote: Bool)
    }

    let item: Selection
    private(set) var kind: Kind?
    private(set) var phase = Phase.loading
    private(set) var elapsed = 0.0
    private(set) var duration = 0.0
    private(set) var seekable = false
    private(set) var buffering = false
    private(set) var muted = false
    private(set) var tracks: [CaptionTrack] = []
    private(set) var caption: CaptionTrack?
    // The audio languages the file carries, when it has more than one.
    private(set) var voices: [Voice] = []
    private(set) var voice: Int?
    private(set) var captionText: String?
    // The outside server being loaded or played now.
    private(set) var server = WebServer.auto
    // The file the page says it is playing.
    private(set) var source: String?
    // Every load of the outside source so far, oldest first.
    private(set) var attempts: [Attempt] = []
    // What FilmDeck's page said about this title's servers. Nil until a page
    // for the title has answered.
    private(set) var limits: ServerRule?
    private(set) var player: AVPlayer?
    private(set) var surface: (any OutsideSurface)?

    private let library: Library
    private let store: WKWebsiteDataStore
    private let simulated: Bool
    // The title's file on this iPhone, when it has been downloaded.
    private let local: URL?
    // The picture is coming from that file. No network is used for it.
    private(set) var onDevice = false
    // The file would not play. The next start goes to the service instead.
    @ObservationIgnored private var spoiled = false
    @ObservationIgnored private var token = ""
    @ObservationIgnored private var confirmed = false
    @ObservationIgnored private var wantsPlay = true
    @ObservationIgnored private var everPlayed = false
    @ObservationIgnored private var nudged = false
    // The viewer paused an outside source. It stays paused until they press
    // play, even if the source starts again by itself.
    @ObservationIgnored private var held = false
    @ObservationIgnored private var holdTries = 0
    @ObservationIgnored private var lastHold: ContinuousClock.Instant?
    // The viewer pressed play and the outside source has not started yet.
    @ObservationIgnored private var urged = false
    @ObservationIgnored private var urging: Task<Void, Never>?
    // How many times pause or play had to be sent again. Test runs read it.
    @ObservationIgnored private(set) var repeats = 0
    // Presses of play and pause that reached the player, for test runs.
    private(set) var presses = 0
    @ObservationIgnored private var lastSaved = 0.0
    // The viewer picked captions in this player, so nothing picks for them.
    @ObservationIgnored private var chose = false
    @ObservationIgnored private var cues: [Cue] = []
    @ObservationIgnored private var voiceGroup: AVMediaSelectionGroup?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var stallGuard: Task<Void, Never>?
    @ObservationIgnored private var pulse: Task<Void, Never>?
    // Each start and each load gets a number. Work from an older one, or
    // after close, is dropped.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var captionLoad: Task<Void, Never>?
    @ObservationIgnored private(set) var directFailure: String?
    // Fetches FilmDeck's own Drive media for the native player. Kept here
    // because the asset does not keep it.
    @ObservationIgnored private var loader: DriveLoader?
    // The server the viewer asked for. Recovery may load another one.
    @ObservationIgnored private var choice = WebServer.auto
    @ObservationIgnored private var plan = Recovery()
    // Where the current load was asked to start.
    @ObservationIgnored private var anchor = 0.0
    @ObservationIgnored private var lastTime = -1.0
    @ObservationIgnored private var lastMove = ContinuousClock.now
    // Another app or the lock screen is in front.
    @ObservationIgnored private var away = false
    // Test runs can make the first start fail, to show the failure screen.
    @ObservationIgnored var stumbles = 0
    @ObservationIgnored var pace = Pace.live
    // Test runs can stand in for the outside source. FilmDeck's own media is
    // not asked for then.
    @ObservationIgnored var stage: (@MainActor (URL, WebServer, Double) -> any OutsideSurface)?

    // Counts the time the picture is really playing, whichever source it
    // comes from: this iPhone, FilmDeck's own media, or the outside source.
    @ObservationIgnored private let meter: WatchMeter?
    @ObservationIgnored private var gauge: Task<Void, Never>?

    init(item: Selection, library: Library, store: WKWebsiteDataStore, simulated: Bool, local: URL? = nil,
         meter: WatchMeter? = nil) {
        self.item = item
        self.library = library
        self.store = store
        self.simulated = simulated
        self.local = local
        self.meter = meter
    }

    // Looks at the picture once a second. Loading, a pause, a stall and time
    // behind another app are not watching, so none of them is counted.
    private func armGauge() {
        guard gauge == nil, let meter else { return }
        gauge = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, !self.closed else { return }
                meter.sample(playing: self.phase == .playing && !self.buffering && !self.away,
                             held: self.phase == .paused && !self.away)
            }
        }
    }

    // One line for tests and VoiceOver: which player, and what it is doing.
    // A download playing from this iPhone reads as "device".
    var status: String {
        let name = onDevice ? "device" : (kind?.rawValue ?? "resolving")
        switch phase {
        case .loading: return name + " loading"
        case .playing: return name + " playing"
        case .paused: return name + " paused"
        case .failed(let reason, let remote): return name + " failed " + (remote ? "remote " : "local ") + reason
        }
    }

    // One line for tests: every load of the outside source and how it ended.
    var trail: String {
        attempts.isEmpty ? "none" : attempts.map(\.words).joined(separator: " > ")
    }

    var failureWords: String? {
        guard case .failed(let reason, let remote) = phase else { return nil }
        if reason == "special" { return "This special is not available to play." }
        if reason.hasPrefix("page-load") { return "Check your connection and try again." }
        return remote ? ShellEvent.words(for: reason) : "The player did not start. Try again."
    }

    // The failure screen can offer the other server, when there is one.
    var canSwitch: Bool {
        guard kind == .web, case .failed(let reason, _) = phase, reason != "special" else { return false }
        return Recovery.manual(after: server, playing: playing, barred: limits?.excluded ?? []) != nil
    }

    // The servers the viewer can pick between. Empty until FilmDeck's page
    // has answered, and when it plays only one file for the title.
    var choices: [WebServer] { kind == .web ? (limits?.choices ?? []) : [] }

    // One line for tests: what FilmDeck said about this title's servers.
    var sources: String { limits?.words ?? "unknown" }

    // The file the page says it is on.
    private var playing: WebServer? { source.flatMap { WebServer.file(named: $0) } }

    // The real outside source's page, when there is one to show.
    var picture: WKWebView? { (surface as? WebPlayer)?.view }

    // What a report from this player says: the exact title or episode, where
    // the picture came from and what the player was doing. Never an address.
    var reportSubject: ReportSubject {
        var facts = ["player=" + (kind?.rawValue ?? "resolving")]
        switch phase {
        case .loading: facts.append("state=loading")
        case .playing: facts.append("state=playing")
        case .paused: facts.append("state=paused")
        case .failed(let reason, let remote):
            facts.append("state=failed " + (remote ? "remote" : "local") + " " + Report.code(reason))
        }
        if kind == .web {
            facts.append("server=" + server.rawValue)
            if let source { facts.append("file=" + Report.code(source)) }
            if let limits, !limits.excluded.isEmpty {
                facts.append("only=" + limits.allowed.map(\.rawValue).joined(separator: "+"))
            }
            facts.append("loads=\(attempts.count)")
        }
        if let directFailure { facts.append("direct=" + Report.code(directFailure)) }
        if onDevice { facts.append("copy=device") }
        facts.append("position=\(Int(elapsed))s")
        let provider: String?
        switch kind {
        case .native: provider = "drive"
        case .web: provider = "cinesrc"
        case .simulated, nil: provider = nil
        }
        return ReportSubject(item: item, provider: provider, context: facts.joined(separator: ", "))
    }

    // Holds the picture while another screen is on top.
    func pause() {
        if phase == .playing { toggle() }
    }

    // MARK: Start

    // A download on this iPhone comes first and needs no network. Then
    // FilmDeck's own media, which plays in the native player. The outside
    // source is only asked when there is none or it cannot play.
    func start() async {
        guard !closed else { return }
        armGauge()
        // A second start keeps the spot the picture had reached.
        let kept = run > 0 ? spot : 0
        reset()
        run += 1
        let mine = run
        phase = .loading
        token = Playback.token()
        let resume = kept > 0 ? kept : (library.position(item) ?? 0)
        elapsed = resume
        anchor = resume
        if let local, !spoiled, FileManager.default.fileExists(atPath: local.path) {
            onDevice = true
            startNative(local, resume: resume, session: nil)
            return
        }
        if stage == nil {
            if simulated {
                if stumbles > 0 {
                    stumbles -= 1
                    kind = .simulated
                    phase = .failed(reason: "source-down", remote: true)
                    return
                }
                startSimulated(resume)
                return
            }
            if let url = Playback.direct(item, token: token, audio: library.audioChoice(for: item.film),
                                         caption: library.captionChoice(for: item.film)) {
                do {
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 12
                    let config: PlayConfig = try await Site.send(request)
                    guard mine == run, !closed, !Task.isCancelled else { return }
                    if let media = Playback.media(config, for: item, token: token) {
                        var session: String?
                        if MediaRange.needsSession(media) { session = await library.api.jar.header() }
                        guard mine == run, !closed, !Task.isCancelled else { return }
                        startNative(media, resume: resume, session: session)
                        return
                    }
                    directFailure = "no-first-party-media"
                } catch let error as APIError {
                    directFailure = error.failure ?? "status-\(error.status)"
                } catch {
                    directFailure = "network"
                }
            }
        }
        guard mine == run, !closed, !Task.isCancelled else { return }
        begin(choice, from: resume, picked: false)
    }

    func retry() {
        guard !closed else { return }
        Task { await start() }
    }

    // The viewer asks for the other real file.
    func otherServer() {
        guard !closed, kind == .web,
              let next = Recovery.manual(after: server, playing: playing, barred: limits?.excluded ?? []) else { return }
        pick(next)
    }

    func choose(_ next: WebServer) {
        guard !closed, kind == .web, next != server, choices.contains(next) else { return }
        pick(next)
    }

    // The viewer's own pick starts a new plan from the same spot.
    private func pick(_ next: WebServer) {
        let from = spot
        choice = next
        begin(next, from: from, picked: true)
    }

    // Where the picture is, or where it was asked to start if it never moved.
    private var spot: Double {
        everPlayed ? elapsed : max(elapsed, anchor)
    }

    // FilmDeck's own media could not play. The outside source takes over
    // from the same spot.
    private func fallBack(because reason: String) {
        guard !closed else { return }
        if onDevice {
            // The copy on this iPhone could not play. The service is asked as usual.
            spoiled = true
            Task { await start() }
            return
        }
        let from = spot
        directFailure = reason
        begin(choice, from: from, picked: false)
    }

    // Loading always ends: the first picture must arrive in time, or the
    // player recovers or says why. A source that reports itself good but never
    // moves counts as not started.
    private func armWatchdog(seconds: Double) {
        watchdog?.cancel()
        let mine = run
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, mine == self.run, !self.closed, self.phase == .loading else { return }
            if self.kind == .native {
                self.fallBack(because: self.loader?.failure ?? "native-start-timeout")
            } else if self.surface?.arrived == true {
                // The page had its whole window here and no picture came.
                self.fail("no-progress", remote: true)
            } else {
                // FilmDeck's page never reached this phone.
                self.fail("no-response", remote: false)
            }
        }
    }

    // A native picture that stops and stays stopped moves to the outside source.
    private func armStallGuard() {
        guard stallGuard == nil else { return }
        let mine = run
        stallGuard = Task { [weak self] in
            try? await Task.sleep(for: .seconds(40))
            guard !Task.isCancelled, let self, mine == self.run, !self.closed else { return }
            self.stallGuard = nil
            guard self.buffering, self.kind == .native else { return }
            self.fallBack(because: "native-stalled")
        }
    }

    private func clearStall() {
        stallGuard?.cancel()
        stallGuard = nil
        buffering = false
    }

    private func startNative(_ url: URL, resume: Double, session: String?) {
        let media: AVPlayerItem
        let source = DriveLoader(transport: Site.transport, cookie: session, ahead: { [weak self] in
            await self?.loadedAhead() ?? 0
        })
        if let asset = source.asset(for: url) {
            // Drive media is read in small exact ranges, which is all it answers.
            loader = source
            media = AVPlayerItem(asset: asset)
        } else {
            media = AVPlayerItem(url: url)
        }
        let engine = AVPlayer(playerItem: media)
        engine.isMuted = muted
        kind = .native
        player = engine
        timeObserver = engine.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            let seconds = time.seconds
            Task { @MainActor [weak self] in self?.tick(seconds) }
        }
        observations = [
            engine.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.syncNative() }
            },
            media.observe(\.status, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in self?.syncNative() }
            }
        ]
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: media, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.finish() }
        }
        if resume >= 5 { engine.seek(to: CMTime(seconds: resume, preferredTimescale: 600)) }
        wantsPlay = true
        engine.play()
        armWatchdog(seconds: 30)
        loadTracks()
        loadVoices(media)
    }

    // How much of the film past the current moment is already loaded.
    private func loadedAhead() -> Double {
        guard kind == .native, let media = player?.currentItem, media.status == .readyToPlay else { return 0 }
        let now = media.currentTime()
        for value in media.loadedTimeRanges {
            let range = value.timeRangeValue
            guard range.containsTime(now) else { continue }
            let seconds = (range.end - now).seconds
            return seconds.isFinite ? max(0, seconds) : 0
        }
        return 0
    }

    private func syncNative() {
        guard kind == .native, let player, let media = player.currentItem else { return }
        if media.status == .failed || player.status == .failed {
            // Says which step failed: reading the file, or playing what was read.
            fallBack(because: loader?.failure ?? Playback.failureCode(media.error ?? player.error))
            return
        }
        let length = media.duration.seconds
        if length.isFinite, length > 0 {
            duration = length
            seekable = true
        }
        switch player.timeControlStatus {
        case .playing:
            everPlayed = true
            clearStall()
            phase = .playing
        case .waitingToPlayAtSpecifiedRate:
            if everPlayed {
                buffering = true
                armStallGuard()
            } else {
                phase = .loading
            }
        case .paused:
            clearStall()
            phase = wantsPlay && media.status != .readyToPlay ? .loading : .paused
        @unknown default:
            break
        }
    }

    // MARK: Outside source

    // The first load of a new plan.
    private func begin(_ first: WebServer, from start: Double, picked: Bool) {
        plan = Recovery()
        plan.barred = limits?.excluded ?? []
        load(first, from: start, picked: picked)
    }

    // FilmDeck's page said which servers it plays for this title. Its other
    // file is not asked for again, and a load that did ask for it is counted
    // as the one FilmDeck answers it with.
    private func admit(_ rule: ServerRule) {
        guard kind == .web, !closed else { return }
        if limits != rule { limits = rule }
        plan.barred = rule.excluded
        let stand = rule.stand(in: server)
        if stand != server { server = stand }
        choice = rule.stand(in: choice)
    }

    // One load of the outside source. Every load gets its own surface, token
    // and number, so nothing from an earlier load can reach this one.
    private func load(_ wanted: WebServer, from start: Double, picked: Bool = false) {
        guard !closed else { return }
        // A file FilmDeck ruled out for the title is never asked for.
        let next = limits?.stand(in: wanted) ?? wanted
        reset()
        run += 1
        let mine = run
        token = Playback.token()
        server = next
        anchor = start
        elapsed = start
        kind = .web
        phase = .loading
        guard let url = Playback.shell(item, token: token, resume: start, server: next,
                                       caption: caption?.tag, muted: muted) else {
            phase = .failed(reason: "special", remote: true)
            return
        }
        plan.began(next)
        attempts.append(Attempt(server: next, picked: picked))
        if attempts.count > 12 { attempts.removeFirst(attempts.count - 12) }
        let fresh: any OutsideSurface
        if let stage {
            fresh = stage(url, next, start)
        } else {
            fresh = WebPlayer(url: url, token: token, mediaKey: item.id, store: store)
        }
        fresh.onEvent = { [weak self] event in
            guard let self, mine == self.run else { return }
            self.handle(event)
        }
        fresh.onFailure = { [weak self] reason, remote in
            guard let self, mine == self.run else { return }
            self.fail(reason, remote: remote)
        }
        fresh.onRule = { [weak self] rule in
            guard let self, mine == self.run else { return }
            self.admit(rule)
        }
        surface = fresh
        if stage == nil { loadTracks() }
        armWatchdog(seconds: pace.start)
        armPulse()
    }

    // Watches a playing outside source. The page stops checking for stalls
    // once it has reported itself good, so the player does: a picture that
    // stops moving shows as buffering, and one that stays stopped is replaced.
    // It never counts while the viewer has it paused or the app is behind.
    private func armPulse() {
        pulse?.cancel()
        let mine = run
        lastMove = ContinuousClock.now
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, mine == self.run, !self.closed, self.kind == .web else { return }
                guard self.phase == .playing, self.wantsPlay, !self.held, !self.urged, !self.away else {
                    self.lastMove = ContinuousClock.now
                    if self.buffering, self.phase != .playing { self.buffering = false }
                    continue
                }
                let still = ContinuousClock.now - self.lastMove
                if still > .seconds(self.pace.stall) {
                    self.fail("stalled", remote: true)
                    return
                }
                if still > .seconds(self.pace.buffer) { self.buffering = true }
            }
        }
    }

    private func moved() {
        lastMove = ContinuousClock.now
        buffering = false
    }

    private func send(_ name: String, time: Double? = nil, value: Any? = nil) {
        surface?.command(name, time: time, value: value)
    }

    func handle(_ event: ShellEvent) {
        guard kind == .web, !closed else { return }
        if case .failed = phase { return }
        switch event {
        case .waiting:
            if everPlayed {
                buffering = true
            } else {
                phase = .loading
            }
        case .good:
            confirmed = true
            if duration > 0 { seekable = true }
        case .failed(let reason):
            fail(reason, remote: true)
        case .progress(let time, let length, let ended):
            update(time: time, length: length)
            if ended {
                finish()
            } else if wantsPlay, time > 0 {
                everPlayed = true
                phase = .playing
            }
        case .state(let time, let length, let paused, let silent):
            confirmed = true
            update(time: time, length: length)
            muted = silent
            if paused {
                holdTries = 0
                if urged {
                    // Play was asked and has not taken yet.
                } else if !everPlayed && wantsPlay && !nudged {
                    // The source is ready but did not start by itself. Ask once.
                    nudged = true
                    send("play")
                } else {
                    wantsPlay = false
                    phase = .paused
                }
            } else if keepHold() {
                // Asked to stop again. The picture still shows as paused.
            } else if time > 0 || everPlayed {
                endUrge()
                everPlayed = true
                wantsPlay = true
                phase = .playing
            }
        case .playback(let paused):
            if paused {
                holdTries = 0
                if !urged, everPlayed || !wantsPlay { phase = .paused }
            } else if keepHold() {
                // Asked to stop again.
            } else if everPlayed {
                endUrge()
                wantsPlay = true
                phase = .playing
            }
        case .server(let name):
            source = name
            plan.heard(name)
            if !attempts.isEmpty { attempts[attempts.count - 1].file = name }
            if let file = WebServer.file(named: name), limits?.excluded.contains(file) == true {
                // The page moved to a file FilmDeck ruled out for this title.
                // That picture is not shown.
                fail("excluded-server", remote: true)
            }
        }
    }

    private func update(time: Double, length: Double) {
        if length > 0 {
            duration = length
            if confirmed { seekable = true }
        }
        // A fresh load reports zero until it has gone to the kept spot.
        if !everPlayed, time + 2 < anchor { return }
        if time != lastTime {
            lastTime = time
            moved()
        }
        tick(time)
    }

    // The outside source failed. While the viewer wants the picture, the plan
    // picks the next load and it starts from the same spot. Otherwise, or
    // when nothing is left to try, the failure shows with the viewer's choices.
    private func fail(_ reason: String, remote: Bool) {
        if case .failed = phase { return }
        guard !closed else { return }
        watchdog?.cancel()
        stallGuard?.cancel()
        stallGuard = nil
        pulse?.cancel()
        pulse = nil
        endUrge()
        let from = spot
        // Nothing starts again by itself once the viewer has paused. Before
        // the first picture there is nothing to pause: a source that sat
        // there paused never started, and that is still the player's to fix.
        let wanted = !everPlayed || (wantsPlay && !held)
        held = false
        buffering = false
        save(ended: false)
        surface?.hush()
        player?.pause()
        if kind == .web {
            if !attempts.isEmpty {
                attempts[attempts.count - 1].reason = reason
                attempts[attempts.count - 1].remote = remote
            }
            if wanted, let next = plan.next(after: reason, on: server, playing: playing) {
                // The failed load is cut off now. The next one starts on a
                // fresh turn, clear of the callback that reported this one.
                run += 1
                let mine = run
                phase = .loading
                Task { [weak self] in
                    guard let self, mine == self.run, !self.closed else { return }
                    self.load(next, from: from)
                }
                return
            }
        }
        phase = .failed(reason: reason, remote: remote)
    }

    // MARK: Controls

    func toggle() {
        presses += 1
        switch kind {
        case .native:
            guard let player else { return }
            if player.timeControlStatus == .paused {
                wantsPlay = true
                player.play()
            } else {
                wantsPlay = false
                player.pause()
                save(ended: false)
            }
        case .web:
            let pausing = phase == .playing
            wantsPlay = !pausing
            held = false
            endUrge()
            if pausing {
                // Held on both paths: a source that reports playing after
                // this is asked to stop again.
                held = true
                holdTries = 1
                lastHold = ContinuousClock.now
                if confirmed { send("pause") } else { surface?.tap() }
            } else if confirmed {
                urge()
            } else {
                surface?.tap()
            }
            if pausing {
                phase = .paused
                save(ended: false)
            }
        case .simulated:
            wantsPlay = phase != .playing
            phase = wantsPlay ? .playing : .paused
            if !wantsPlay { save(ended: false) }
        case nil:
            break
        }
    }

    // The source says it is playing while the viewer has it paused: a pause
    // that was lost, or a source that changed its own server and started
    // again. It is asked to stop, at most once a second. False once it has
    // been asked enough times, and then the player shows what is really so.
    private func keepHold() -> Bool {
        guard held, kind == .web else { return false }
        if let lastHold, ContinuousClock.now - lastHold < .seconds(1) { return true }
        guard holdTries < 8 else {
            held = false
            return false
        }
        holdTries += 1
        repeats += 1
        lastHold = ContinuousClock.now
        send("pause")
        return true
    }

    // A paused source reports once and then says nothing, so a play that was
    // lost is sent again on a timer until the source starts.
    private func urge() {
        urged = true
        let mine = run
        urging = Task { [weak self] in
            var tries = 0
            while tries < 5 {
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self, mine == self.run, !self.closed, self.urged else { return }
                if tries == 4 {
                    // It never started. The control offers play again.
                    self.urged = false
                    self.urging = nil
                    if self.phase == .paused { self.wantsPlay = false }
                    return
                }
                self.send("play")
                self.repeats += 1
                tries += 1
            }
        }
        send("play")
    }

    private func endUrge() {
        urging?.cancel()
        urging = nil
        urged = false
    }

    func seek(to target: Double) {
        guard seekable, duration > 0, target.isFinite else { return }
        let goal = min(max(target, 0), max(duration - 1, 0))
        switch kind {
        case .native:
            player?.seek(to: CMTime(seconds: goal, preferredTimescale: 600),
                         toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
        case .web:
            // The stall clock starts over: a jump takes a moment to play.
            moved()
            send("seek", time: goal)
        case .simulated, nil:
            break
        }
        elapsed = goal
        captionText = Captions.text(at: goal, in: cues)
    }

    func skip(_ seconds: Double) { seek(to: elapsed + seconds) }

    func toggleMute() {
        muted.toggle()
        player?.isMuted = muted
        if kind == .web {
            if confirmed { send("setMuted", value: muted) }
        }
    }

    // The viewer's own choice. English captions and captions off follow the
    // account to its other devices. Another language stays with this player.
    func pick(_ track: CaptionTrack?) {
        chose = true
        choose(track)
        let value = track == nil ? "off" : (track?.tag == "en" ? "en" : nil)
        let film = item.film
        if let value { Task { await library.choseCaptions(value, for: film) } }
    }

    // Captions come on by themselves when this title, its edition or the
    // account's default asks for them.
    private func applyChoice() {
        guard !chose, caption == nil, let wanted = library.captionChoice(for: item.film), wanted != "off",
              let track = tracks.first(where: { $0.tag == wanted || $0.code == wanted }) else { return }
        choose(track)
    }

    // The viewer's own pick of audio language. English becomes the account's
    // default, and where the file has both editions the title remembers
    // which one this was.
    func pickVoice(_ next: Voice) {
        guard voices.contains(next) else { return }
        sound(next)
        let value = next.code == "en" ? "en" : ""
        let film = item.film
        let kept = edition
        Task {
            await library.choseAudio(value)
            if let kept { await library.choseEdition(kept, for: film) }
        }
    }

    private func sound(_ next: Voice) {
        voice = next.id
        if let group = voiceGroup, group.options.indices.contains(next.id) {
            player?.currentItem?.select(group.options[next.id], in: group)
        }
    }

    // Sub and Dub are a real choice only when this file carries English sound
    // and another language beside it. For any other file there is nothing to
    // choose, and nothing is said about editions.
    var editions: Bool { dubbed != nil && original != nil }
    private var dubbed: Voice? { voices.first { $0.code == "en" } }
    private var original: Voice? { voices.first { $0.code != nil && $0.code != "en" } }

    // The edition that is playing, read from the sound that is on. Never from
    // what was asked for.
    var edition: String? {
        guard editions, let playing = voices.first(where: { $0.id == voice }), let code = playing.code else { return nil }
        return code == "en" ? "dub" : "sub"
    }

    // The viewer chose Sub or Dub. The sound changes in place, a subbed
    // edition turns English captions on when the file has them, and the
    // choice follows the title on the account.
    func pickEdition(_ next: String) {
        guard editions, next == "sub" || next == "dub", let target = next == "dub" ? dubbed : original else { return }
        sound(target)
        if next == "sub", caption == nil, let track = tracks.first(where: { $0.tag == "en" }) {
            chose = true
            choose(track)
        }
        let film = item.film
        Task { await library.choseEdition(next, for: film) }
    }

    // The sound this title should start on: its edition when the file has
    // both, else English when the account asks for it. Nil leaves what the
    // file plays first.
    private func wantedVoice() -> Voice? {
        if editions, let kept = library.editionChoice(for: item.film) { return kept == "dub" ? dubbed : original }
        return library.audioChoice(for: item.film) == "en" ? dubbed : nil
    }

    // Reads the file's audio languages and starts on the one the account
    // asks for. A file with one language offers no choice.
    private func loadVoices(_ media: AVPlayerItem) {
        Task { [weak self] in
            guard let group = try? await media.asset.loadMediaSelectionGroup(for: .audible) else { return }
            guard let self, self.player?.currentItem === media, group.options.count > 1 else { return }
            self.voiceGroup = group
            self.voices = group.options.enumerated().map { index, option in
                Voice(id: index, label: option.displayName, code: option.locale?.language.languageCode?.identifier)
            }
            if let match = self.wantedVoice(), group.options.indices.contains(match.id) {
                media.select(group.options[match.id], in: group)
                self.voice = match.id
            } else if let playing = media.currentMediaSelection.selectedMediaOption(in: group) {
                self.voice = group.options.firstIndex(of: playing)
            }
        }
    }

    func choose(_ track: CaptionTrack?) {
        caption = track
        cues = []
        captionText = nil
        captionLoad?.cancel()
        guard let track else { return }
        if simulated {
            cues = [Cue(start: 0, end: 86_400, text: "You mustn't be afraid to dream a little bigger.")]
            captionText = Captions.text(at: elapsed, in: cues)
            return
        }
        guard let path = Playback.subtitles(item, language: track.code),
              let url = URL(string: Site.base + path) else { return }
        captionLoad = Task { [weak self] in
            guard let (data, response) = try? await Site.transport.send(URLRequest(url: url)),
                  response.statusCode == 200, !Task.isCancelled, let self,
                  self.caption == track else { return }
            self.cues = Captions.parse(String(decoding: data, as: UTF8.self))
            self.captionText = Captions.text(at: self.elapsed, in: self.cues)
        }
    }

    // After this nothing starts again: late answers and timers are dropped.
    func close() {
        guard !closed else { return }
        closed = true
        run += 1
        save(ended: false)
        reset()
        gauge?.cancel()
        gauge = nil
        meter?.finish()
    }

    func background() {
        away = true
        meter?.sample(playing: false)
        save(ended: false)
    }

    // Back in front. Time spent behind does not count as a stall.
    func foreground() {
        away = false
        lastMove = ContinuousClock.now
    }

    // MARK: Internals

    private func tick(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        elapsed = seconds
        if !cues.isEmpty { captionText = Captions.text(at: seconds, in: cues) }
        if abs(seconds - lastSaved) >= 30 { save(ended: false) }
    }

    private func finish() {
        phase = .paused
        wantsPlay = false
        save(ended: true)
    }

    private func save(ended: Bool) {
        guard duration > 0, ended || elapsed >= 5 else { return }
        lastSaved = elapsed
        let spot = elapsed
        let length = duration
        Task { await library.record(item, elapsed: spot, duration: length, ended: ended) }
    }

    private func loadTracks() {
        guard tracks.isEmpty, let path = Playback.subtitles(item, language: nil) else { return }
        struct Manifest: Decodable { let tracks: [CaptionTrack] }
        Task { [weak self] in
            guard let manifest: Manifest = try? await Site.get(path) else { return }
            self?.tracks = Array(manifest.tracks.prefix(40))
            self?.applyChoice()
        }
    }

    private func startSimulated(_ resume: Double) {
        kind = .simulated
        duration = item.film.isSeries ? 2_820 : 8_880
        elapsed = min(resume, duration - 1)
        seekable = true
        everPlayed = true
        wantsPlay = true
        phase = .playing
        tracks = [CaptionTrack(code: "eng", label: "English", tag: "en"),
                  CaptionTrack(code: "spa", label: "Spanish", tag: "es")]
        applyChoice()
        if ProcessInfo.processInfo.arguments.contains("--audio-tracks") {
            // Test runs can give the stand-in picture two languages.
            voices = [Voice(id: 0, label: "Japanese", code: "ja"), Voice(id: 1, label: "English", code: "en")]
            voice = wantedVoice()?.id ?? 0
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.phase == .playing { self.tick(min(self.elapsed + 0.5, self.duration)) }
            }
        }
    }

    // Ends whatever is playing or loading. The spot, the sound, the captions
    // and the record of loads are kept for whatever starts next.
    private func reset() {
        watchdog?.cancel()
        stallGuard?.cancel()
        pulse?.cancel()
        ticker?.cancel()
        captionLoad?.cancel()
        endUrge()
        held = false
        holdTries = 0
        lastHold = nil
        watchdog = nil
        stallGuard = nil
        pulse = nil
        ticker = nil
        captionLoad = nil
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        observations.forEach { $0.invalidate() }
        observations = []
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        loader?.cancel()
        loader = nil
        voiceGroup = nil
        voices = []
        voice = nil
        surface?.teardown()
        surface = nil
        source = nil
        kind = nil
        onDevice = false
        confirmed = false
        everPlayed = false
        nudged = false
        buffering = false
        seekable = false
        wantsPlay = true
        lastTime = -1
    }
}
