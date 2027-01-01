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

// Shows the outside source's page. Every load has its own page, and the one
// on screen is always the one that is live: a new page takes the old one's
// place here, and the old one is taken off the screen.
private struct WebSurface: UIViewRepresentable {
    let view: WKWebView

    final class Host: UIView {
        private weak var shown: WKWebView?

        func show(_ page: WKWebView) {
            if shown === page, page.superview === self { return }
            if let shown, shown !== page, shown.superview === self { shown.removeFromSuperview() }
            page.translatesAutoresizingMaskIntoConstraints = true
            page.frame = bounds
            addSubview(page)
            shown = page
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let shown, shown.superview === self, shown.frame != bounds { shown.frame = bounds }
        }
    }

    func makeUIView(context: Context) -> Host {
        let host = Host()
        host.backgroundColor = .black
        host.clipsToBounds = true
        host.isUserInteractionEnabled = false
        host.show(view)
        return host
    }

    func updateUIView(_ host: Host, context: Context) {
        host.show(view)
    }
}

// The one player. FilmDeck's own media plays through AVFoundation. Outside
// sources play in a locked video-only surface. Both sit under the same native
// glass controls, and no web page is ever shown.
struct PlayerView: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Namespace private var space
    let item: Selection
    @State private var model: PlayerModel?
    @State private var chrome = true
    @State private var scrub: Double?
    @State private var dragging = false
    @State private var touched = 0
    @State private var reporting: ReportSubject?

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
                    // And how often pause or play had to be sent again.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(String(model.repeats))
                        .accessibilityIdentifier("player-repeats")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .allowsHitTesting(false)
                    // And every load of the outside source, with how each ended.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(model.trail)
                        .accessibilityIdentifier("player-attempts")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .allowsHitTesting(false)
                    // And how many presses of play and pause reached the player.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(String(model.presses))
                        .accessibilityIdentifier("player-presses")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                    // And the edition that is playing, when the file has both.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(model.edition ?? "none")
                        .accessibilityIdentifier("player-edition")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .allowsHitTesting(false)
                    // And where the watch-time count stands.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(deck.watchTime.words)
                        .accessibilityIdentifier("watch-state")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                    // And what FilmDeck said about this title's servers.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel(model.sources)
                        .accessibilityIdentifier("player-sources")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .allowsHitTesting(false)
                }
            } else {
                ProgressView().tint(Palette.onArt)
            }
        }
        .foregroundStyle(Palette.onArt)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .sheet(item: $reporting) { subject in
            ReportSheet(subject: subject, origin: Origin(id: "report", space: space))
        }
        .task {
            guard model == nil else { return }
            let fresh = PlayerModel(item: item, library: deck.library, store: deck.store,
                                    simulated: deck.mode == .fixture, local: deck.downloads.file(for: item),
                                    meter: deck.watchTime.meter(deck.watchMedia(item)))
            #if DEBUG
            if deck.mode == .fixture {
                let arguments = ProcessInfo.processInfo.arguments
                if arguments.contains("--player-down") { fresh.stumbles = 1 }
                // A scripted outside source: each load follows the next step.
                if let steps = OutsideStage.steps(in: arguments) {
                    let stage = OutsideStage(steps, rule: OutsideStage.rule(in: arguments))
                    fresh.pace = .quick
                    fresh.stage = { url, server, start in stage.surface(url, server, start) }
                }
            }
            #endif
            model = fresh
            await fresh.start()
        }
        .task(id: touched) {
            // Controls step back while the picture plays. Test runs keep them up.
            guard deck.mode == .normal else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled, model?.phase == .playing, scrub == nil, reporting == nil { chrome = false }
        }
        .onChange(of: model?.phase) { _, new in
            if new != .playing { chrome = true } else { touched += 1 }
        }
        .onChange(of: scene) { _, new in
            if new == .active { model?.foreground() } else { model?.background() }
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
            GeometryReader { box in
                let frame = Playback.picture(in: box.size)
                Group {
                    if let page = model.picture {
                        // The identity is the page itself, so a new load is
                        // never drawn through the last load's view.
                        WebSurface(view: page).id(ObjectIdentifier(page))
                    } else if deck.mode == .fixture, model.surface != nil {
                        // A scripted source has no page. Its picture is the title's art.
                        Art(url: item.film.backdrop, fallback: item.film.artwork(width: 720))
                            .overlay(Color.black.opacity(0.25))
                            .clipped()
                    } else {
                        Color.black
                    }
                }
                .frame(width: frame.width, height: frame.height)
                .position(x: box.size.width / 2, y: box.size.height / 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                if deck.mode != .normal {
                    // Test runs can read the shape the picture was given.
                    Color.clear
                        .frame(width: 1, height: 1)
                        .accessibilityElement()
                        .accessibilityLabel("\(Int(frame.width)) by \(Int(frame.height))")
                        .accessibilityIdentifier("player-surface")
                        .allowsHitTesting(false)
                }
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
                .padding(.bottom, chrome ? 104 : 28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .allowsHitTesting(false)
                .accessibilityIdentifier("player-caption")
        }
    }

    private func close() {
        model?.close()
        dismiss()
    }

    // The picture holds while the report form is up.
    private func report(_ model: PlayerModel) {
        model.pause()
        chrome = true
        reporting = model.reportSubject
    }

    private var closeButton: some View {
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("player-close")
    }

    private func reportButton(_ model: PlayerModel) -> some View {
        Button { report(model) } label: {
            Image(systemName: "exclamationmark.bubble")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 46, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Report a problem")
        .accessibilityIdentifier("player-report")
    }

    private func controls(_ model: PlayerModel) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                closeButton
                Spacer(minLength: 8)
                // One glass capsule holds the small choices, so the picture stays clear.
                HStack(spacing: 0) {
                    // Shown only when there is more than one server to pick.
                    if model.choices.count > 1 { serverMenu(model) }
                    if model.voices.count > 1 { voiceMenu(model) }
                    if !model.tracks.isEmpty { captionMenu(model) }
                    Button { model.toggleMute(); reveal(toggle: false) } label: {
                        Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 16, weight: .medium))
                            .frame(width: 46, height: 48)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(model.muted ? "Turn sound on" : "Mute")
                    .accessibilityIdentifier("player-mute")
                    reportButton(model)
                }
                .padding(.horizontal, 6)
                .glassEffect(.regular.interactive(), in: .capsule)
                .matchedTransitionSource(id: "report", in: space)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Text(item.heading)
                .font(.deck(16, .semibold, relativeTo: .headline))
                .lineLimit(1)
                .shadow(color: .black.opacity(0.6), radius: 6, y: 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .accessibilityIdentifier("player-title")
            Spacer(minLength: 0)
            GlassEffectContainer(spacing: 30) {
                HStack(spacing: 30) {
                    jump(model, seconds: -10, symbol: "gobackward.10", name: "Back 10 seconds", id: "player-back")
                    // The system glass button is the one thing that takes the
                    // press, so the glass that lights and the action that
                    // runs cannot part ways. The label fills the control,
                    // which keeps the glass at its full 84 points.
                    Button { model.toggle(); reveal(toggle: false) } label: {
                        ZStack {
                            if model.phase == .loading || model.buffering {
                                ProgressView().controlSize(.large).tint(Palette.onArt)
                            } else {
                                Image(systemName: model.phase == .playing ? "pause.fill" : "play.fill")
                                    .font(.system(size: 34, weight: .bold))
                                    .foregroundStyle(Palette.onArt)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    // Plain glass like the controls beside it, never tinted.
                    .tint(nil as Color?)
                    .disabled(model.phase == .loading && model.kind != .web)
                    .accessibilityLabel(model.phase == .playing ? "Pause" : "Play")
                    .accessibilityIdentifier("player-toggle")
                    .frame(width: 84, height: 84)
                    jump(model, seconds: 10, symbol: "goforward.10", name: "Forward 10 seconds", id: "player-forward")
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Text(Playback.clock(scrub ?? model.elapsed))
                    .accessibilityIdentifier("player-elapsed")
                // A drag seeks once, when the finger lifts. A change with no drag,
                // such as a VoiceOver step, seeks at once.
                Slider(value: Binding(get: { scrub ?? model.elapsed },
                                      set: { value in
                                          if dragging {
                                              scrub = value
                                          } else {
                                              model.seek(to: value)
                                              scrub = nil
                                              touched += 1
                                          }
                                      }),
                       in: 0...max(model.duration, 1),
                       onEditingChanged: { editing in
                           dragging = editing
                           if !editing, let target = scrub {
                               model.seek(to: target)
                               scrub = nil
                               touched += 1
                           }
                       })
                .tint(Palette.onArt)
                .disabled(!model.seekable)
                .accessibilityLabel("Position")
                .accessibilityIdentifier("player-scrubber")
                Text(model.duration > 0 ? Playback.clock(model.duration) : "--:--")
            }
            .font(.deck(13, .medium, relativeTo: .footnote).monospacedDigit())
            .padding(.horizontal, 18)
            .frame(minHeight: 52)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .buttonStyle(.plain)
        .background {
            LinearGradient(stops: [
                .init(color: .black.opacity(0.5), location: 0),
                .init(color: .black.opacity(0.05), location: 0.28),
                .init(color: .black.opacity(0.05), location: 0.72),
                .init(color: .black.opacity(0.5), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }

    private func jump(_ model: PlayerModel, seconds: Double, symbol: String, name: String, id: String) -> some View {
        Button { model.skip(seconds); reveal(toggle: false) } label: {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .medium))
                .frame(width: 58, height: 58)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .disabled(!model.seekable)
        .opacity(model.seekable ? 1 : 0.4)
        .accessibilityLabel(name)
        .accessibilityIdentifier(id)
    }

    private func captionMenu(_ model: PlayerModel) -> some View {
        Menu {
            Button {
                model.pick(nil)
            } label: {
                if model.caption == nil { Label("Off", systemImage: "checkmark") } else { Text("Off") }
            }
            ForEach(model.tracks) { track in
                Button {
                    model.pick(track)
                } label: {
                    if model.caption == track { Label(track.label, systemImage: "checkmark") } else { Text(track.label) }
                }
            }
        } label: {
            Image(systemName: model.caption == nil ? "captions.bubble" : "captions.bubble.fill")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 46, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Subtitles")
        .accessibilityIdentifier("player-captions")
    }

    private func voiceMenu(_ model: PlayerModel) -> some View {
        Menu {
            // Only a file with English sound and another language has editions.
            if model.editions {
                Section("Edition") {
                    Button {
                        model.pickEdition("sub")
                    } label: {
                        if model.edition == "sub" { Label("Sub", systemImage: "checkmark") } else { Text("Sub") }
                    }
                    .accessibilityIdentifier("player-edition-sub")
                    Button {
                        model.pickEdition("dub")
                    } label: {
                        if model.edition == "dub" { Label("Dub", systemImage: "checkmark") } else { Text("Dub") }
                    }
                    .accessibilityIdentifier("player-edition-dub")
                }
            }
            Section("Audio language") {
                ForEach(model.voices) { choice in
                    Button {
                        model.pickVoice(choice)
                    } label: {
                        if model.voice == choice.id { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                    }
                }
            }
        } label: {
            Image(systemName: "waveform")
                .font(.system(size: 16, weight: .medium))
                .frame(width: 46, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Audio language")
        .accessibilityValue(model.voices.first { $0.id == model.voice }?.label ?? "")
        .accessibilityIdentifier("player-audio")
    }

    private func serverMenu(_ model: PlayerModel) -> some View {
        Menu {
            ForEach(model.choices) { choice in
                Button {
                    model.choose(choice)
                } label: {
                    if model.server == choice { Label(choice.label, systemImage: "checkmark") } else { Text(choice.label) }
                }
            }
        } label: {
            Image(systemName: "server.rack")
                .font(.system(size: 15, weight: .medium))
                .frame(width: 46, height: 48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Server")
        .accessibilityIdentifier("player-server")
    }

    private func failure(_ model: PlayerModel, words: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                closeButton
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            Spacer(minLength: 0)
            VStack(spacing: 14) {
                Image(systemName: "play.slash")
                    .font(.system(size: 30))
                    .foregroundStyle(Palette.onArtDim)
                    .accessibilityHidden(true)
                Text(item.heading)
                    .font(.deck(18, .semibold, relativeTo: .headline))
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("player-title")
                Text(words)
                    .font(.deck(15, relativeTo: .subheadline))
                    .foregroundStyle(Palette.onArtDim)
                    .multilineTextAlignment(.center)
                    .accessibilityIdentifier("player-error")
                HStack(spacing: 12) {
                    Button("Try again") { model.retry() }
                        .buttonStyle(LampButtonStyle())
                        .accessibilityIdentifier("player-retry")
                    if model.canSwitch {
                        Button("Other server") { model.otherServer() }
                            .buttonStyle(QuietButtonStyle())
                            .accessibilityIdentifier("player-other-server")
                    }
                }
                .frame(maxWidth: 360)
                .padding(.top, 6)
                Button("Report a problem") { report(model) }
                    .font(.deck(15, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.onArt)
                    .frame(minHeight: 44)
                    .padding(.horizontal, 18)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .matchedTransitionSource(id: "report", in: space)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("player-report")
            }
            .padding(.horizontal, 28)
            Spacer(minLength: 0)
        }
        .background(Color.black.opacity(0.82).ignoresSafeArea())
    }
}
