import SwiftUI

// The editorial lean of a news channel, as FilmDeck's guide gives it. A
// rating is a named rater's view of a news brand's online coverage. It is
// never FilmDeck's own judgement, never a rating of the live channel and
// never a score for accuracy, and it is always shown with its rater, its
// scope and its source. A channel with no usable rating says why instead.
struct Lean: Decodable, Equatable {
    struct Other: Decodable, Equatable {
        let label: String
        let what: String
    }

    let position: Double
    let label: String
    let sourceUrl: String
    let scope: String
    let attribution: String
    let method: String
    var outlet: String?
    var confidence: String?
    var reviewed: String?
    var range: [Double]?
    var marker: Bool?
    var disputed: Bool?
    var summary: String?
    var dissent: [Other]?
    var caveat: String?
    var quote: String?
    var checkedOn: String?

    static let steps: [(position: Double, label: String)] = [
        (-1, "Left"), (-0.5, "Lean Left"), (0, "Center"), (0.5, "Lean Right"), (1, "Right")
    ]

    // A rating is shown whole or not at all: with a rater FilmDeck knows, a
    // place on the scale, what it covers, who to credit and where it came from.
    var usable: Bool {
        guard method == "allsides" || method == "self", position.isFinite, (-1...1).contains(position),
              Self.plain(label, 80), Self.plain(scope, 200), Self.plain(attribution, 200), source != nil else { return false }
        if let range, !(range.count == 2 && range.allSatisfy({ $0.isFinite && (-1...1).contains($0) }) && range[0] <= range[1]) {
            return false
        }
        return method == "self" || Self.plain(outlet ?? "", 120)
    }

    private static func plain(_ text: String, _ most: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= most
    }

    var source: URL? { Lean.link(sourceUrl) }
    var rated: Bool { method == "allsides" }
    // Only a side of the scale is known for a channel's own description.
    var pointed: Bool { marker ?? rated }
    var disagreed: Bool { disputed ?? false }
    var span: ClosedRange<Double> {
        guard let range, range.count == 2 else { return position...position }
        return range[0]...range[1]
    }

    // The short line under a channel's name.
    var line: String {
        if !rated { return label }
        return label + " \u{00B7} AllSides brand rating" + (disagreed ? " \u{00B7} reviews disagree" : "")
    }

    // What a viewer who cannot see the meter hears.
    var spoken: String {
        if !pointed { return label + ", side of the scale only" }
        if disagreed { return label + ", reviews ranged " + Self.step(span.lowerBound) + " to " + Self.step(span.upperBound) }
        return label
    }

    var scopeLine: String { rated ? "Scope: brand rating of \(scope)." : "Scope: \(scope)." }
    var sourceName: String { rated ? "AllSides: " + (outlet ?? "") : "Channel's official site" }
    var sourceFacts: String {
        var out: [String] = []
        if let reviewed, !reviewed.isEmpty { out.append("Latest review \(reviewed)") }
        if let checkedOn, !checkedOn.isEmpty { out.append(out.isEmpty ? "Checked \(checkedOn)" : "checked \(checkedOn)") }
        return out.joined(separator: ", ")
    }
    var others: String? {
        guard let dissent, !dissent.isEmpty else { return nil }
        return "Other AllSides results: " + dissent.map { "\($0.label) (\($0.what))" }.joined(separator: "; ") + "."
    }

    static func step(_ position: Double) -> String {
        steps.first { $0.position == position }?.label ?? ""
    }

    // A source is a plain secure address, or it is not shown.
    static func link(_ text: String?) -> URL? {
        guard let text, text.count <= 300,
              text.range(of: #"^https://[a-z0-9.-]+\.[a-z]{2,}(/[^\s"<>]*)?\z"#, options: [.regularExpression, .caseInsensitive]) != nil,
              let url = URL(string: text), Site.https(url), url.host != nil else { return nil }
        return url
    }

    // The rater's terms ask for this credit wherever its ratings are shown.
    static let credit = "AllSides Media Bias Ratings by AllSides.com are licensed under a Creative Commons "
        + "Attribution-NonCommercial 4.0 International License."
    static let license = URL(string: "https://creativecommons.org/licenses/by-nc/4.0/")!
    static let methods = URL(string: "https://www.allsides.com/about/media-bias-rating-methods")!
    // FilmDeck's own page with the scale, the raters and every source.
    static func explained(_ path: String?) -> URL? {
        guard path == "/news-bias", let url = URL(string: Site.base + "/news-bias"), Site.firstParty(url) else { return nil }
        return url
    }
}

// Why a news channel has no rating.
struct LeanNote: Decodable, Equatable {
    let kind: String
    let title: String
    let text: String
    var sourceUrl: String?

    var usable: Bool {
        ["parent", "declined", "format", "none"].contains(kind) && !title.isEmpty && title.count <= 80
            && !text.isEmpty && text.count <= 400
    }
    var source: URL? { Lean.link(sourceUrl) }
}

// Where a rating sits between Left and Right: five marks, the range its
// rater's own results covered, and a point when the rating is one.
struct LeanMeter: View {
    let lean: Lean?

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { box in
                let inset: CGFloat = 9
                let width = max(box.size.width - inset * 2, 1)
                let place: (Double) -> CGFloat = { inset + CGFloat(($0 + 1) / 2) * width }
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Palette.line)
                        .frame(width: width, height: 4)
                        .offset(x: inset, y: 9)
                    ForEach(Lean.steps, id: \.position) { step in
                        Rectangle().fill(Palette.mute.opacity(0.7))
                            .frame(width: 2, height: 12)
                            .offset(x: place(step.position) - 1, y: 5)
                    }
                    if let lean {
                        let low = place(lean.span.lowerBound)
                        let high = place(lean.span.upperBound)
                        if high > low {
                            Capsule().fill(Palette.text.opacity(0.28))
                                .overlay(Capsule().strokeBorder(Palette.text.opacity(0.5)))
                                .frame(width: high - low + 10, height: 10)
                                .offset(x: low - 5, y: 6)
                        }
                        if lean.pointed {
                            Circle().fill(Palette.text)
                                .overlay(Circle().strokeBorder(Palette.canvas, lineWidth: 3))
                                .frame(width: 18, height: 18)
                                .offset(x: place(lean.position) - 9, y: 2)
                        }
                    }
                }
            }
            .frame(height: 22)
            HStack {
                Text("Left")
                Spacer()
                Text("Center")
                Spacer()
                Text("Right")
            }
            .font(.deck(11, .medium, relativeTo: .caption2))
            .foregroundStyle(Palette.mute)
        }
        .opacity(lean == nil ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(lean?.spoken ?? "No rating")
    }
}

// Every news channel's rating, or why it has none, with its rater, scope,
// source and the credit the rater asks for. Links open only when pressed.
struct LeanPage: View {
    let channels: [Channel]
    let explained: URL?

    private var rated: [Channel] { channels.filter { $0.lean?.rated == true } }
    private var described: [Channel] { channels.filter { $0.lean != nil && $0.lean?.rated == false } }
    private var unrated: [Channel] { channels.filter { $0.lean == nil && $0.leanNote != nil } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Each rating is a named rater's view of a news brand's online coverage. It is not FilmDeck's "
                         + "judgement, not a rating of the live channel and not a score for accuracy.")
                        .accessibilityIdentifier("lean-intro")
                    Text("Center means little predictable lean or a balance of views. It does not mean neutral or accurate.")
                }
                .font(.deck(15, relativeTo: .subheadline))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
                group("AllSides brand ratings", "A rating of the brand's online news, not of the channel.", rated, id: "rated")
                group("Self-described stance", "The channel's own words, not an independent rating.", described, id: "self")
                group("Not rated", "No rating FilmDeck may show was found. Each row gives the reason.", unrated, id: "unrated")
                credit
            }
            .padding(.horizontal, Palette.gutter)
            .padding(.top, 12)
            .padding(.bottom, 40)
        }
        .background(Palette.canvas)
        .navigationTitle("News lean")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func group(_ title: String, _ note: String, _ rows: [Channel], id: String) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.deck(20, .bold, relativeTo: .title3))
                        .foregroundStyle(Palette.text)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("lean-group-" + id)
                    Text(note)
                        .font(.deck(13, .medium, relativeTo: .footnote))
                        .foregroundStyle(Palette.mute)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(rows) { channel in row(channel) }
            }
        }
    }

    private func row(_ channel: Channel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(channel.name)
                .font(.deck(16, .semibold, relativeTo: .headline))
                .foregroundStyle(Palette.text)
            if let lean = channel.lean {
                LeanMeter(lean: lean)
                HStack(spacing: 8) {
                    Text(lean.label)
                        .font(.deck(15, .bold, relativeTo: .subheadline))
                        .foregroundStyle(Palette.text)
                        .accessibilityIdentifier("lean-label-" + channel.id)
                    if lean.disagreed { pill("Reviews disagree") }
                    if lean.rated, let confidence = lean.confidence, !confidence.isEmpty {
                        pill(confidence + " confidence")
                    } else if !lean.rated {
                        pill("Self-described")
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    if let summary = lean.summary, !summary.isEmpty { Text(summary) }
                    Text(lean.scopeLine).accessibilityIdentifier("lean-scope-" + channel.id)
                    if let quote = lean.quote, !quote.isEmpty { Text("In its words: \u{201C}\(quote)\u{201D}.") }
                    if let others = lean.others { Text(others) }
                    if let caveat = lean.caveat, !caveat.isEmpty { Text(caveat) }
                    if !lean.sourceFacts.isEmpty { Text(lean.sourceFacts + ".") }
                    Text(lean.attribution).accessibilityIdentifier("lean-credit-" + channel.id)
                }
                .font(.deck(14, relativeTo: .footnote))
                .foregroundStyle(Palette.dim)
                .fixedSize(horizontal: false, vertical: true)
                if let source = lean.source { link("Source, " + lean.sourceName, source, id: "lean-source-" + channel.id) }
            } else if let note = channel.leanNote {
                LeanMeter(lean: nil)
                Text(note.title)
                    .font(.deck(15, .bold, relativeTo: .subheadline))
                    .foregroundStyle(Palette.text)
                    .accessibilityIdentifier("lean-label-" + channel.id)
                Text(note.text)
                    .font(.deck(14, relativeTo: .footnote))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                if let source = note.source { link("Source", source, id: "lean-source-" + channel.id) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.raised, in: .rect(cornerRadius: Palette.corner))
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.deck(12, .medium, relativeTo: .caption))
            .foregroundStyle(Palette.dim)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(Palette.line))
    }

    private func link(_ title: String, _ url: URL, id: String) -> some View {
        Link(destination: url) {
            Label(title, systemImage: "arrow.up.right")
                .font(.deck(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Palette.text)
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityHint("Opens in the browser")
        .accessibilityValue(url.absoluteString)
        .accessibilityIdentifier(id)
    }

    private var credit: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Credit")
                .font(.deck(20, .bold, relativeTo: .title3))
                .foregroundStyle(Palette.text)
                .accessibilityAddTraits(.isHeader)
            if !rated.isEmpty {
                Text(Lean.credit)
                    .font(.deck(14, relativeTo: .footnote))
                    .foregroundStyle(Palette.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lean-credit")
                link("Creative Commons BY-NC 4.0 license", Lean.license, id: "lean-license")
                link("How AllSides rates", Lean.methods, id: "lean-methods")
            }
            if let explained { link("The full table on FilmDeck", explained, id: "lean-explained") }
        }
    }
}
