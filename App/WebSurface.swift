import SwiftUI
import WebKit

// Only the initial FilmDeck document can load in the main frame. The website's
// own player nests a sandboxed provider frame inside its first-party shell.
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

@MainActor
final class PlayerBrowser: NSObject, WKNavigationDelegate, WKUIDelegate {
    private(set) var web: WKWebView?
    private var initial: URL?
    private var admitted = false
    var failed = false

    func prepare(_ destination: Destination, library: Library, testing: Bool) throws -> WKWebView {
        let url: URL?
        switch destination {
        case .play(let item), .download(let item): url = item.url
        case .account: url = Site.home
        case .live: url = nil
        }
        guard let url, Site.firstParty(url) else { throw URLError(.badURL) }
        initial = url
        admitted = false
        failed = false
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = true
        if testing { config.websiteDataStore = .nonPersistent() }

        // Update only the guest watchlist. FilmDeck keeps the precise measured
        // playhead, history and language settings in WebKit between sessions.
        let saved = try JSONEncoder().encode(library.guestSaves).base64EncodedString()
        let setup = """
        if (location.origin === 'https://movies.navideck.xyz') {
            try {
                const key = 'reel-library-v1';
                const guest = JSON.parse(localStorage.getItem(key) || '{"continueWatching":[],"history":[]}');
                const bytes = Uint8Array.from(atob('\(saved)'), c => c.charCodeAt(0));
                guest.watchLater = JSON.parse(new TextDecoder().decode(bytes));
                localStorage.setItem(key, JSON.stringify(guest));
            } catch {}
        }
        """
        let script = WKUserScript(source: setup, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        config.userContentController.addUserScript(script)
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.backgroundColor = .black
        view.scrollView.contentInsetAdjustmentBehavior = .never
        web = view
        view.load(URLRequest(url: url))
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let target = action.targetFrame, let url = action.request.url, let initial,
              !action.shouldPerformDownload,
              FramePolicy.allows(url, top: target.isMainFrame, initial: initial, firstLoad: !admitted)
        else { decisionHandler(.cancel); return }
        if target.isMainFrame { admitted = true }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let allowed = response.response.url.map {
            FramePolicy.allows($0, top: response.isForMainFrame, initial: initial ?? Site.home, firstLoad: true)
        } ?? false
        decisionHandler(allowed && response.canShowMIMEType ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed = true }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed = true }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { failed = true }

    // These scripts execute only in the primary document. No script message
    // bridge or credentials are exposed to the embed or its nested frames.
    func open(_ destination: Destination) async throws -> Bool {
        guard let web, let current = web.url, Site.firstParty(current) else { return false }
        let script: String
        switch destination {
        case .account:
            script = """
            if (!document.documentElement.hasAttribute('data-fd-ready')) return false;
            const picker = document.querySelector('#themePicker');
            if (!picker?.classList.contains('open')) document.querySelector('.nav__accountBtn')?.click();
            return !!document.querySelector('#themePicker.open #filmdeckAccount');
            """
        case .play(let item), .download(let item):
            guard item.url != nil else { throw URLError(.badURL) }
            let play: Bool
            if case .play = destination { play = true } else { play = false }
            script = """
            const match = document.querySelector('#modal.open .modal__save');
            if (!match || match.dataset.imdb !== '\(item.film.id)') return false;
            const url = new URL(location.href);
            if (url.pathname !== '/t/\(item.film.id)') return false;
            if (\(item.film.isSeries) && (url.searchParams.get('s') !== '\(item.season)' ||
                url.searchParams.get('e') !== '\(item.episode)')) return false;
            const button = document.querySelector('#modal.open .modal__\(play ? "play" : "download")');
            if (!button || button.disabled || !button.onclick) return false;
            button.click();
            return true;
            """
        case .live: return false
        }
        return try await web.evaluateJavaScript("(() => { \(script) })()") as? Bool == true
    }

    func status(_ destination: Destination) async throws -> String {
        guard let web else { throw URLError(.cancelled) }
        let script: String
        switch destination {
        case .account: script = "return document.querySelector('#themePicker.open') ? 'ready' : 'closed'"
        case .play, .download:
            script = """
            if (document.querySelector('#player.open')) {
                try {
                    const video = document.querySelector('#player .player__frame')?.contentDocument?.querySelector('video');
                    if (video && !video.paused && video.currentTime > 0.25 && video.videoWidth > 0) return 'playing';
                } catch {}
                return 'ready';
            }
            if (document.querySelector('#modal.open .modal__downloadPanel')) return 'ready';
            return 'closed';
            """
        case .live: return "closed"
        }
        return try await web.evaluateJavaScript("(() => { \(script) })()") as? String ?? "closed"
    }

    func snapshot(into library: Library, close: Bool) async {
        guard let web, let url = web.url, Site.firstParty(url) else { return }
        let source = """
        (() => {
            if (\(close)) document.querySelector('#player.open .player__close')?.click();
            return [localStorage.getItem('reel-library-v1') || '', localStorage.getItem('filmdeck-import-device-v1') || ''];
        })()
        """
        guard let values = try? await web.evaluateJavaScript(source) as? [String], values.count == 2 else { return }
        if !values[0].isEmpty {
            do { library.storeGuest(try JSONDecoder().decode(LibraryData.self, from: Data(values[0].utf8))) }
            catch { library.warning = "Could not refresh guest history." }
        }
        library.updateDevice(values[1])
    }
}

private struct BrowserView: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct WebSurface: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    let destination: Destination
    @State private var browser = PlayerBrowser()
    @State private var view: WKWebView?
    @State private var ready = false
    @State private var playing = false
    @State private var failed = false
    @State private var closing = false
    @State private var attempt = 0
    private var title: String {
        switch destination {
        case .play(let item): return item.film.title + (item.label.isEmpty ? "" : " • " + item.label)
        case .download: return "FilmDeck Drive"
        case .account: return "Account"
        case .live(let channel): return channel.name
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.headline).lineLimit(1)
                Spacer()
                Button { Task { await close() } } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Done")
                .accessibilityIdentifier(playing ? "playing-close" : ready ? "ready-close" : "loading-close")
            }
            .padding(.horizontal, 16)
            ZStack {
                if let view {
                    BrowserView(view: view).id(attempt)
                        .opacity(ready && !failed ? 1 : 0)
                        .allowsHitTesting(ready && !failed)
                        .accessibilityHidden(!ready || failed)
                }
                if failed {
                    ContentUnavailableView {
                        Label("Couldn’t open \(title)", systemImage: "wifi.exclamationmark")
                    } actions: {
                        Button("Try again") { attempt += 1 }
                    }
                } else if !ready { ProgressView().controlSize(.large) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.black)
        .foregroundStyle(.white)
        .task(id: attempt) { await run() }
        .onChange(of: scene) { _, new in
            if new != .active { Task { await browser.snapshot(into: deck.library, close: false) } }
        }
        .onDisappear { view?.stopLoading(); view?.pauseAllMediaPlayback(completionHandler: nil) }
    }

    private func run() async {
        ready = false
        failed = false
        playing = false
        do {
            view?.stopLoading()
            view = try browser.prepare(destination, library: deck.library, testing: deck.testing)
            var clicked = false
            for _ in 0..<180 {
                try await Task.sleep(for: .milliseconds(200))
                if closing { return }
                if browser.failed { throw URLError(.cannotLoadFromNetwork) }
                if !clicked {
                    clicked = (try? await browser.open(destination)) == true
                    if !clicked { continue }
                }
                let status = try await browser.status(destination)
                if status != "closed" {
                    ready = true
                    playing = status == "playing"
                    break
                }
            }
            guard ready else { throw URLError(.timedOut) }
            var ticks = 0
            while !Task.isCancelled && !closing {
                try await Task.sleep(for: .milliseconds(700))
                if browser.failed { throw URLError(.networkConnectionLost) }
                let status = try await browser.status(destination)
                if status == "closed" { await close(); return }
                if status == "playing" { playing = true }
                ticks += 1
                if ticks % 15 == 0 { await browser.snapshot(into: deck.library, close: false) }
            }
        } catch {
            if !Task.isCancelled && !closing { failed = true }
        }
    }

    private func close() async {
        guard !closing else { return }
        closing = true
        await browser.snapshot(into: deck.library, close: true)
        dismiss()
    }
}
