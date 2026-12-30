import SwiftUI
import AVFoundation
import WebKit

private struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer

    final class Canvas: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var screen: AVPlayerLayer? { layer as? AVPlayerLayer }
    }

    func makeUIView(context: Context) -> Canvas {
        let view = Canvas()
        view.backgroundColor = .black
        view.isUserInteractionEnabled = false
        view.screen?.videoGravity = .resizeAspect
        view.screen?.player = player
        return view
    }

    func updateUIView(_ view: Canvas, context: Context) {
        if view.screen?.player !== player { view.screen?.player = player }
    }
}

private struct WebSurface: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// The one player. FilmDeck's own media plays through AVFoundation. Outside
// sources play in a locked video-only surface. Both sit under the same native
// controls, and no web page is ever shown.
struct PlayerView: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.accent) private var accent
    let item: Selection
    @State private var model: PlayerModel?
    @State private var chrome = true
    @State private var scrub: Double?
    @State private var touched = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model {
                surface(model).ignoresSafeArea()
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .onTapGesture { reveal(toggle: true) }
                    .accessibilityHidden(true)
                captions(model)
                if let words = model.failureWords {
                    failure(model, words: words)
                } else {
                    controls(model)
                        .opacity(chrome ? 1 : 0)
                        .allowsHitTesting(chrome)
                        .animation(.easeOut(duration: 0.22), value: chrome)
                }
                Color.clear
                    .frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityLabel(model.status)
                    .accessibilityValue(String(Int(model.elapsed)))
                    .accessibilityIdentifier("player-state")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                if deck.mode != .normal {
                    // Test runs can read why FilmDeck's own media was not used.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(model.directFailure ?? "none")
                        .accessibilityIdentifier("player-direct")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .allowsHitTesting(false)
                }
            } else {
                ProgressView().tint(Palette.text)
            }
        }
        .foregroundStyle(Palette.text)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .task {
            guard model == nil else { return }
            let fresh = PlayerModel(item: item, library: deck.library, store: deck.store, simulated: deck.mode == .fixture)
            model = fresh
            await fresh.start()
        }
        .task(id: touched) {
            // Controls step back while the picture plays. Test runs keep them up.
            guard deck.mode == .normal else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, model?.phase == .playing, scrub == nil { chrome = false }
        }
        .onChange(of: model?.phase) { _, new in
            if new != .playing { chrome = true } else { touched += 1 }
        }
        .onChange(of: scene) { _, new in
            if new != .active { model?.background() }
        }
        .onDisappear { model?.close() }
    }

    private func reveal(toggle: Bool) {
        if toggle && chrome && model?.phase == .playing {
            chrome = false
        } else {
            chrome = true
            touched += 1
        }
    }

    @ViewBuilder private func surface(_ model: PlayerModel) -> some View {
        switch model.kind {
        case .native:
            if let player = model.player { VideoSurface(player: player) }
        case .web:
            if let web = model.web {
                WebSurface(view: web.view)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        case .simulated:
            Art(url: item.film.backdrop, fallback: item.film.artwork(width: 720))
                .overlay(Color.black.opacity(0.25))
        case nil:
            Color.black
        }
    }

    @ViewBuilder private func captions(_ model: PlayerModel) -> some View {
        if let text = model.captionText, !text.isEmpty {
            Text(text)
                .font(.deck(18, .semibold, relativeTo: .body))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.black.opacity(0.62), in: .rect(cornerRadius: 6))
                .padding(.horizontal, 24)
                .padding(.bottom, chrome ? 96 : 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
                .accessibilityIdentifier("player-caption")
        }
    }

    private func close() {
        model?.close()
        dismiss()
    }

    private func controls(_ model: PlayerModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
                .accessibilityIdentifier("player-close")
                Text(item.heading)
                    .font(.deck(16, .semibold, relativeTo: .headline))
                    .lineLimit(1)
                    .accessibilityIdentifier("player-title")
                Spacer(minLength: 8)
                if model.kind == .web { serverMenu(model) }
                if !model.tracks.isEmpty { captionMenu(model) }
                Button { model.toggleMute(); reveal(toggle: false) } label: {
                    Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(model.muted ? "Turn sound on" : "Mute")
                .accessibilityIdentifier("player-mute")
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            Spacer(minLength: 0)
            HStack(spacing: 36) {
                jump(model, seconds: -10, symbol: "gobackward.10", name: "Back 10 seconds", id: "player-back")
                Button { model.toggle(); reveal(toggle: false) } label: {
                    ZStack {
                        if model.phase == .loading || model.buffering {
                            ProgressView().controlSize(.large).tint(Palette.text)
                        } else {
                            Image(systemName: model.phase == .playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 38, weight: .bold))
                        }
                    }
                    .frame(width: 84, height: 84)
                    .contentShape(Rectangle())
                }
                .disabled(model.phase == .loading && model.kind != .web)
                .accessibilityLabel(model.phase == .playing ? "Pause" : "Play")
                .accessibilityIdentifier("player-toggle")
                jump(model, seconds: 10, symbol: "goforward.10", name: "Forward 10 seconds", id: "player-forward")
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Text(Playback.clock(scrub ?? model.elapsed))
                    .accessibilityIdentifier("player-elapsed")
                Slider(value: Binding(get: { scrub ?? model.elapsed }, set: { scrub = $0 }),
                       in: 0...max(model.duration, 1),
                       onEditingChanged: { editing in
                           if !editing, let target = scrub {
                               model.seek(to: target)
                               scrub = nil
                               touched += 1
                           }
                       })
                .tint(accent)
                .disabled(!model.seekable)
                .accessibilityLabel("Position")
                .accessibilityIdentifier("player-scrubber")
                Text(model.duration > 0 ? Playback.clock(model.duration) : "--:--")
            }
            .font(.deck(13, .medium, relativeTo: .footnote).monospacedDigit())
            .padding(.horizontal, 20)
            .padding(.bottom, 10)
        }
        .buttonStyle(.plain)
        .background {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.72), location: 0),
                .init(color: .black.opacity(0.1), location: 0.3),
                .init(color: .black.opacity(0.1), location: 0.68),
                .init(color: .black.opacity(0.78), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private func jump(_ model: PlayerModel, seconds: Double, symbol: String, name: String, id: String) -> some View {
        Button { model.skip(seconds); reveal(toggle: false) } label: {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
        }
        .disabled(!model.seekable)
        .opacity(model.seekable ? 1 : 0.35)
        .accessibilityLabel(name)
        .accessibilityIdentifier(id)
    }

    private func captionMenu(_ model: PlayerModel) -> some View {
        Menu {
            Button {
                model.choose(nil as CaptionTrack?)
            } label: {
                if model.caption == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
            }
            ForEach(model.tracks) { track in
                Button {
                    model.choose(track)
                } label: {
                    if model.caption == track { Label(track.label, systemImage: "checkmark") } else { Text(track.label) }
                }
            }
        } label: {
            Image(systemName: model.caption == nil ? "captions.bubble" : "captions.bubble.fill")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Subtitles")
        .accessibilityIdentifier("player-captions")
    }

    private func serverMenu(_ model: PlayerModel) -> some View {
        Menu {
            ForEach(WebServer.allCases) { choice in
                Button {
                    model.choose(choice)
                } label: {
                    if model.server == choice { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                }
            }
        } label: {
            Image(systemName: "server.rack")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Server")
        .accessibilityIdentifier("player-server")
    }

    private func failure(_ model: PlayerModel, words: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("player-close")
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            Spacer(minLength: 0)
            VStack(spacing: 14) {
                Image(systemName: "play.slash")
                    .font(.system(size: 30))
                    .foregroundStyle(Palette.mute)
                    .accessibilityHidden(true)
                Text(item.heading).font(.deck(18, .semibold, relativeTo: .headline)).multilineTextAlignment(.center)
                Text(words)
                    .font(.deck(15, relativeTo: .subheadline))
                    .foregroundStyle(Palette.dim)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("player-error")
                HStack(spacing: 12) {
                    Button("Try again") { model.retry() }
                        .buttonStyle(LampButtonStyle())
                        .accessibilityIdentifier("player-retry")
                    if model.kind == .web {
                        Button("Other server") { model.tryNextServer() }
                            .buttonStyle(QuietButtonStyle())
                            .accessibilityIdentifier("player-other-server")
                    }
                }
                .frame(maxWidth: 360)
                .padding(.top, 6)
            }
            .padding(.horizontal, 28)
            Spacer(minLength: 0)
        }
        .background(Color.black.opacity(0.82).ignoresSafeArea())
    }
}
