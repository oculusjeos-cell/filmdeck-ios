import SwiftUI

// What a report is about: one movie, one exact episode, or the app itself.
// Nothing here names the person, the account or the phone.
struct ReportSubject: Identifiable, Equatable {
    var item: Selection?
    // Where the picture came from, when the player knows.
    var provider: String?
    // Short player facts such as its state. Never an address.
    var context: String?

    var id: String { item?.id ?? "app" }
    var title: String { item?.film.title ?? "FilmDeck for iPhone" }
    var heading: String { item?.heading ?? "FilmDeck for iPhone" }
    var reasons: [String] {
        item == nil
            ? ["Something looks wrong", "Account or sync", "Drive", "Search or browse", "Live channels", "Something else"]
            : ["Will not play", "Stops or keeps loading", "Wrong movie or episode", "Sound or picture problem",
               "Subtitles problem", "Something else"]
    }

    static let app = ReportSubject()
}

struct Report: Equatable {
    struct Fact: Identifiable, Equatable {
        let name: String
        let value: String
        var id: String { name }
    }

    static let noteLimit = 1_000

    let subject: ReportSubject
    var reason: String
    var notes: String

    static var client: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "FilmDeck iOS \(version) (\(build))"
    }

    // Keeps letters, numbers and plain marks. Slashes are dropped, so no
    // address can ride along in the player facts.
    static func tidy(_ text: String, limit: Int) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 _.,:=-")
        return String(text.filter { allowed.contains($0) }.prefix(limit))
    }

    static func provider(_ text: String?) -> String? {
        guard let text else { return nil }
        let name = text.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return name.isEmpty ? nil : String(name.prefix(48))
    }

    // A short state name such as "source-down". Anything else, an address
    // above all, is reported only as "other".
    static func code(_ text: String) -> String {
        let name = text.lowercased()
        return name.range(of: #"^[a-z0-9_.:-]{1,48}\z"#, options: .regularExpression) == nil ? "other" : name
    }

    var trimmedNotes: String {
        String(notes.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.noteLimit))
    }

    // Exactly what leaves the phone, and nothing else.
    var fields: [String: Any] {
        var out: [String: Any] = [
            "type": "broken",
            "title": String(subject.title.prefix(240)),
            "reason": String(reason.prefix(80)),
            "notes": trimmedNotes,
            "ua": Self.client
        ]
        if let item = subject.item, item.valid, Site.validID(item.film.imdb) {
            out["imdb"] = item.film.imdb
            out["kind"] = item.film.isSeries ? "tv" : "movie"
            if let year = item.film.year { out["year"] = year }
            if item.film.isSeries, (1...999).contains(item.season), (1...9999).contains(item.episode) {
                out["season"] = item.season
                out["episode"] = item.episode
            }
        }
        if let provider = Self.provider(subject.provider) { out["provider"] = provider }
        if let context = subject.context {
            let facts = Self.tidy(context, limit: 400)
            if !facts.isEmpty { out["details"] = facts }
        }
        return out
    }

    // The same facts in plain words, shown before sending.
    var summary: [Fact] {
        var rows = [Fact(name: "About", value: subject.heading), Fact(name: "Problem", value: reason)]
        if let provider = Self.provider(subject.provider) { rows.append(Fact(name: "Source", value: provider)) }
        if let context = subject.context {
            let facts = Self.tidy(context, limit: 400)
            if !facts.isEmpty { rows.append(Fact(name: "Player", value: facts)) }
        }
        rows.append(Fact(name: "App", value: Self.client))
        return rows
    }
}

enum ReportFailure: Error, Equatable {
    case busy, unavailable, offline, refused, readOnly

    var words: String {
        switch self {
        case .busy: return "Too many reports from this network. Wait a few minutes and try again."
        case .unavailable: return "Reports cannot be saved right now. Try again soon."
        case .offline: return "Check your connection and try again."
        case .refused: return "This report was not accepted. Try again later."
        case .readOnly: return "Reports are turned off in this run."
        }
    }
}

enum Reports {
    // A plain request to FilmDeck's report address. It carries no cookie,
    // no account and no device ID.
    static func request(_ report: Report) throws -> URLRequest {
        guard let url = URL(string: Site.base + "/report"), Site.firstParty(url) else { throw ReportFailure.refused }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue(Site.base, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: report.fields, options: [.sortedKeys])
        return request
    }

    // Sends one report and returns its receipt. A report counts as sent only
    // when the service says it was stored.
    static func send(_ report: Report, transport: any Transport, readOnly: Bool) async throws -> String {
        struct Answer: Decodable { let ok: Bool?; let id: String? }
        if readOnly { throw ReportFailure.readOnly }
        let outgoing = try request(report)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(outgoing)
        } catch {
            throw ReportFailure.offline
        }
        switch response.statusCode {
        case 200:
            guard let answer = try? JSONDecoder().decode(Answer.self, from: data), answer.ok == true,
                  let id = answer.id else { throw ReportFailure.unavailable }
            let receipt = tidy(id)
            guard !receipt.isEmpty else { throw ReportFailure.unavailable }
            return receipt
        case 429:
            throw ReportFailure.busy
        case 500...599:
            throw ReportFailure.unavailable
        default:
            throw ReportFailure.refused
        }
    }

    private static func tidy(_ id: String) -> String {
        Report.tidy(id, limit: 80).replacingOccurrences(of: " ", with: "")
    }
}

// The report form. It sends only when the person presses Send, shows what
// will be sent, and keeps their words if sending fails.
struct ReportView: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss
    @Environment(\.grow) private var grow
    let subject: ReportSubject
    @State private var reason: String
    @State private var notes = ""
    @State private var busy = false
    @State private var problem: String?
    @State private var receipt: String?
    @FocusState private var writing: Bool

    init(subject: ReportSubject) {
        self.subject = subject
        _reason = State(initialValue: subject.reasons.first ?? "Something else")
    }

    private var report: Report { Report(subject: subject, reason: reason, notes: notes) }

    var body: some View {
        ScrollView {
            if let receipt {
                sent(receipt)
            } else {
                form
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Report a problem")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { writing = false }
                    .font(.deck(16, .semibold))
                    .accessibilityIdentifier("report-keyboard-done")
            }
        }
        // Typing needs room: a compact sheet grows to its tall size.
        .onChange(of: writing) { _, new in
            if new { grow?() }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(subject.heading)
                .font(.deck(22, .bold, relativeTo: .title2))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("report-subject")
            VStack(spacing: 0) {
                ForEach(Array(subject.reasons.enumerated()), id: \.element) { offset, choice in
                    Button { reason = choice } label: {
                        HStack(spacing: 12) {
                            Text(choice).font(.deckBody).foregroundStyle(Palette.text)
                            Spacer(minLength: 8)
                            if reason == choice {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(Palette.text)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(reason == choice ? .isSelected : [])
                    .accessibilityIdentifier("report-reason-\(offset)")
                    if offset < subject.reasons.count - 1 {
                        Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 14)
                    }
                }
            }
            .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
            VStack(alignment: .trailing, spacing: 6) {
                TextEditor(text: $notes)
                    .font(.deckBody)
                    .foregroundStyle(Palette.text)
                    .scrollContentBackground(.hidden)
                    .focused($writing)
                    .frame(minHeight: 110)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                    .overlay(alignment: .topLeading) {
                        if notes.isEmpty {
                            Text("What happened? Optional.")
                                .font(.deckBody)
                                .foregroundStyle(Palette.mute)
                                .padding(.horizontal, 15).padding(.vertical, 14)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: Palette.corner)
                        .strokeBorder(writing ? Palette.text : Palette.strongLine, lineWidth: writing ? 1.5 : 1))
                    .accessibilityLabel("What happened")
                    .accessibilityIdentifier("report-notes")
                    .onChange(of: notes) { _, new in
                        if new.count > Report.noteLimit { notes = String(new.prefix(Report.noteLimit)) }
                    }
                Text("\(notes.count) of \(Report.noteLimit)")
                    .font(.deck(12, .medium, relativeTo: .caption).monospacedDigit())
                    .foregroundStyle(Palette.mute)
            }
            contents
            if let problem {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true)
                    Text(problem).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("report-error")
                }
                .font(.deck(14, .medium, relativeTo: .subheadline))
                .foregroundStyle(Palette.alert)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(action: send) {
                if busy { ProgressView().tint(Palette.onLamp) } else { Text("Send report") }
            }
            .buttonStyle(LampButtonStyle())
            .disabled(busy)
            .accessibilityLabel("Send report")
            .accessibilityIdentifier("report-submit")
        }
        .padding(.horizontal, Palette.gutter)
        .padding(.top, 12)
        .padding(.bottom, 40)
    }

    // Every fact that will be sent, in plain words.
    private var contents: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What is sent")
                .font(.deck(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(Palette.mute)
                .accessibilityAddTraits(.isHeader)
            ForEach(report.summary) { row in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(row.name).foregroundStyle(Palette.mute).frame(width: 64, alignment: .leading)
                    Text(row.value).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.deck(14, relativeTo: .subheadline))
                .accessibilityElement(children: .combine)
            }
            Text("Your words above are sent too. No account name or device ID is included. FilmDeck sees your network address, as with any request.")
                .font(.deck(13, relativeTo: .footnote))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
        .accessibilityIdentifier("report-contents")
    }

    private func sent(_ receipt: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(Palette.text)
                .accessibilityHidden(true)
            Text("Report sent")
                .font(.deck(22, .bold, relativeTo: .title2))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("report-sent")
            Text("Receipt")
                .font(.deck(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(Palette.mute)
            Text(receipt)
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(Palette.text)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(Palette.tile, in: .rect(cornerRadius: Palette.corner))
                .accessibilityIdentifier("report-receipt")
            Button("Done") { dismiss() }
                .buttonStyle(LampButtonStyle())
                .padding(.top, 6)
                .accessibilityIdentifier("report-done")
        }
        .padding(.horizontal, Palette.gutter)
        .padding(.top, 36)
        .padding(.bottom, 40)
    }

    private func send() {
        guard !busy else { return }
        busy = true
        problem = nil
        writing = false
        let outgoing = report
        let transport = deck.library.api.transport
        let readOnly = deck.library.api.readOnly
        Task {
            do {
                receipt = try await Reports.send(outgoing, transport: transport, readOnly: readOnly)
            } catch let failure as ReportFailure {
                problem = failure.words
            } catch {
                problem = ReportFailure.refused.words
            }
            busy = false
        }
    }
}

// The form in its own sheet, for the player and a title's page.
struct ReportSheet: View {
    @Environment(Deck.self) private var deck
    @Environment(\.dismiss) private var dismiss
    let subject: ReportSubject
    var origin: Origin?
    @State private var detent = PresentationDetent.medium

    var body: some View {
        NavigationStack {
            ReportView(subject: subject)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Close") { dismiss() }
                            .font(.deck(16, .semibold))
                            .accessibilityIdentifier("report-close")
                    }
                }
        }
        // The player is always dark. Its report sheet still follows the app's theme.
        .environment(\.theme, deck.theme)
        .environment(\.colorScheme, deck.theme.scheme)
        .environment(\.grow, { detent = .large })
        .tint(Palette.text)
        .preferredColorScheme(deck.theme.scheme)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .modifier(Zoom(origin: origin))
    }
}
