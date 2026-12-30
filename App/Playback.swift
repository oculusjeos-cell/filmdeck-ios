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

enum WebServer: String, CaseIterable, Identifiable {
    case auto, nebula, aurora, orbit, wave
    var id: String { rawValue }
    var label: String { self == .auto ? "Automatic" : rawValue.capitalized }
    var next: WebServer {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
}

struct CaptionTrack: Decodable, Identifiable, Equatable {
    let code: String
    let label: String
    var tag: String?
    var id: String { code }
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
            guard let name = body["server"] as? String, !name.isEmpty, name.count <= 32 else { return nil }
            return .server(name)
        default: return nil
        }
    }

    static func words(for reason: String) -> String {
        switch reason {
        case "source-down", "no-stream", "not-in-library": return "This title is not available right now."
        case "wrong-language": return "This source has the wrong language."
        case "runtime-mismatch", "source-identity-mismatch": return "This source did not match the title."
        case "silent": return "This source has no sound."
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
    static func direct(_ item: Selection, token: String) -> URL? {
        guard let items = identity(item, token: token) else { return nil }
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

// FilmDeck's video-only page in a locked web view. It shows the picture and
// nothing else. Touches never reach it, popups never open, and its script
// bridge lives in a separate world the provider frame cannot see.
@MainActor
final class WebPlayer: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    let view: WKWebView
    private let initial: URL
    private let token: String
    private let mediaKey: String
    private let world: WKContentWorld
    private var admitted = false
    private var attached = false
    var onEvent: ((ShellEvent) -> Void)?
    var onFailure: ((String, Bool) -> Void)?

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
        view.stopLoading()
        view.pauseAllMediaPlayback(completionHandler: nil)
        if attached {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "deck", contentWorld: world)
            attached = false
        }
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.loadHTMLString("", baseURL: nil)
    }

    // Before the source is confirmed the page only accepts its own tap target.
    func tap() {
        view.evaluateJavaScript("var c = document.getElementById('controls'); if (c) c.click();", completionHandler: nil)
    }

    func command(_ name: String, time: Double? = nil, value: Any? = nil) {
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
        onEvent?(event)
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
    private(set) var captionText: String?
    private(set) var server = WebServer.auto
    private(set) var player: AVPlayer?
    private(set) var web: WebPlayer?

    private let library: Library
    private let store: WKWebsiteDataStore
    private let simulated: Bool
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
    @ObservationIgnored private var lastSaved = 0.0
    @ObservationIgnored private var cues: [Cue] = []
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var stallGuard: Task<Void, Never>?
    // Each start gets a number. Work from an older start, or after close, is dropped.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var captionLoad: Task<Void, Never>?
    @ObservationIgnored private(set) var directFailure: String?
    // Fetches FilmDeck's own Drive media for the native player. Kept here
    // because the asset does not keep it.
    @ObservationIgnored private var loader: DriveLoader?
    // Test runs can make the first start fail, to show the failure screen.
    @ObservationIgnored var stumbles = 0

    init(item: Selection, library: Library, store: WKWebsiteDataStore, simulated: Bool) {
        self.item = item
        self.library = library
        self.store = store
        self.simulated = simulated
    }

    // One line for tests and VoiceOver: which player, and what it is doing.
    var status: String {
        let name = kind?.rawValue ?? "resolving"
        switch phase {
        case .loading: return name + " loading"
        case .playing: return name + " playing"
        case .paused: return name + " paused"
        case .failed(let reason, let remote): return name + " failed " + (remote ? "remote " : "local ") + reason
        }
    }

    var failureWords: String? {
        guard case .failed(let reason, let remote) = phase else { return nil }
        if reason == "special" { return "This special is not available to play." }
        if reason.hasPrefix("page-load") { return "Check your connection and try again." }
        return remote ? ShellEvent.words(for: reason) : "The player did not start. Try again."
    }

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
        if kind == .web { facts.append("server=" + server.rawValue) }
        if let directFailure { facts.append("direct=" + Report.code(directFailure)) }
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

    func start() async {
        guard !closed else { return }
        reset()
        run += 1
        let mine = run
        phase = .loading
        token = Playback.token()
        let resume = library.position(item) ?? 0
        elapsed = resume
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
        if let url = Playback.direct(item, token: token) {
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
        guard mine == run, !closed, !Task.isCancelled else { return }
        startWeb(resume: resume)
    }

    func retry() {
        guard !closed else { return }
        Task { await start() }
    }

    func tryNextServer() {
        guard !closed else { return }
        server = server.next
        restartWeb(from: elapsed, because: nil)
    }

    // Moves to the outside source from the same spot.
    private func restartWeb(from spot: Double, because reason: String?) {
        guard !closed else { return }
        reset()
        run += 1
        if let reason { directFailure = reason }
        phase = .loading
        token = Playback.token()
        startWeb(resume: spot)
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
                self.restartWeb(from: self.elapsed, because: self.loader?.failure ?? "native-start-timeout")
            } else {
                self.fail(self.confirmed ? "no-progress" : "no-response", remote: false)
            }
        }
    }

    // A picture that stops and stays stopped also ends.
    private func armStallGuard() {
        guard stallGuard == nil else { return }
        let mine = run
        stallGuard = Task { [weak self] in
            try? await Task.sleep(for: .seconds(40))
            guard !Task.isCancelled, let self, mine == self.run, !self.closed else { return }
            self.stallGuard = nil
            guard self.buffering else { return }
            if self.kind == .native {
                self.restartWeb(from: self.elapsed, because: "native-stalled")
            } else {
                self.fail("stalled", remote: true)
            }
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
            let why = loader?.failure ?? Playback.failureCode(media.error ?? player.error)
            restartWeb(from: elapsed, because: why)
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

    private func startWeb(resume: Double) {
        guard let url = Playback.shell(item, token: token, resume: resume, server: server,
                                       caption: caption?.tag, muted: muted) else {
            kind = .web
            phase = .failed(reason: "special", remote: true)
            return
        }
        kind = .web
        confirmed = false
        let surface = WebPlayer(url: url, token: token, mediaKey: item.id, store: store)
        surface.onEvent = { [weak self] event in self?.handle(event) }
        surface.onFailure = { [weak self] reason, remote in self?.fail(reason, remote: remote) }
        web = surface
        loadTracks()
        // The page reports its own source failures. Still loading after this
        // long means the picture never started on this phone.
        armWatchdog(seconds: 75)
    }

    func handle(_ event: ShellEvent) {
        guard kind == .web else { return }
        if case .failed = phase { return }
        switch event {
        case .waiting:
            if everPlayed {
                buffering = true
                armStallGuard()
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
                clearStall()
                phase = .playing
            }
        case .state(let time, let length, let paused, let silent):
            confirmed = true
            update(time: time, length: length)
            muted = silent
            clearStall()
            if paused {
                holdTries = 0
                if urged {
                    // Play was asked and has not taken yet.
                } else if !everPlayed && wantsPlay && !nudged {
                    // The source is ready but did not start by itself. Ask once.
                    nudged = true
                    web?.command("play")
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
        case .server:
            break
        }
    }

    private func update(time: Double, length: Double) {
        if length > 0 {
            duration = length
            if confirmed { seekable = true }
        }
        tick(time)
    }

    private func fail(_ reason: String, remote: Bool) {
        if case .failed = phase { return }
        guard !closed else { return }
        watchdog?.cancel()
        stallGuard?.cancel()
        stallGuard = nil
        endUrge()
        held = false
        save(ended: false)
        web?.view.pauseAllMediaPlayback(completionHandler: nil)
        player?.pause()
        phase = .failed(reason: reason, remote: remote)
    }

    // MARK: Controls

    func toggle() {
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
                if confirmed { web?.command("pause") } else { web?.tap() }
            } else if confirmed {
                urge()
            } else {
                web?.tap()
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
        web?.command("pause")
        return true
    }

    // A paused source reports once and then says nothing, so a play that was
    // lost is sent again on a timer until the source starts.
    private func urge() {
        urged = true
        web?.command("play")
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
                self.web?.command("play")
                self.repeats += 1
                tries += 1
            }
        }
    }

    private func endUrge() {
        urging?.cancel()
        urging = nil
        urged = false
    }

    func seek(to target: Double) {
        guard seekable, duration > 0, target.isFinite else { return }
        let spot = min(max(target, 0), max(duration - 1, 0))
        switch kind {
        case .native:
            player?.seek(to: CMTime(seconds: spot, preferredTimescale: 600),
                         toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
        case .web:
            web?.command("seek", time: spot)
        case .simulated, nil:
            break
        }
        elapsed = spot
        captionText = Captions.text(at: spot, in: cues)
    }

    func skip(_ seconds: Double) { seek(to: elapsed + seconds) }

    func toggleMute() {
        muted.toggle()
        player?.isMuted = muted
        if kind == .web {
            if confirmed { web?.command("setMuted", value: muted) }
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

    func choose(_ choice: WebServer) {
        guard kind == .web, choice != server else { return }
        server = choice
        restartWeb(from: elapsed, because: nil)
    }

    // After this nothing starts again: late answers and timers are dropped.
    func close() {
        guard !closed else { return }
        closed = true
        run += 1
        save(ended: false)
        reset()
    }

    func background() {
        save(ended: false)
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
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                if self.phase == .playing { self.tick(min(self.elapsed + 0.5, self.duration)) }
            }
        }
    }

    private func reset() {
        watchdog?.cancel()
        stallGuard?.cancel()
        ticker?.cancel()
        captionLoad?.cancel()
        endUrge()
        held = false
        holdTries = 0
        lastHold = nil
        watchdog = nil
        stallGuard = nil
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
        web?.teardown()
        web = nil
        kind = nil
        confirmed = false
        everPlayed = false
        nudged = false
        buffering = false
        seekable = false
        wantsPlay = true
    }
}
