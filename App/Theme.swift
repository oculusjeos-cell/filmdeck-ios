import SwiftUI

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// FilmDeck's default surface and text tokens. The accent is a cue only: the
// active tab line, progress, checks and focus. It never fills a main button.
enum Palette {
    static let canvas = Color(hex: 0x0B0B12)
    static let panel = Color(hex: 0x14141D)
    static let raised = Color(hex: 0x1C1C2A)
    static let lifted = Color(hex: 0x26263A)
    static let text = Color(hex: 0xF5F5FA)
    static let dim = Color(hex: 0xB4B4C4)
    static let mute = Color(hex: 0x8A8A9E)
    static let line = Color.white.opacity(0.07)
    static let strongLine = Color.white.opacity(0.14)
    static let lamp = Color(hex: 0xF5F5FA)
    static let onLamp = Color(hex: 0x0B0B12)
    static let live = Color(hex: 0xF44F5D)
    static let scrim = Color(hex: 0x0B0B12, opacity: 0.78)
    static let gutter: CGFloat = 20
    static let gap: CGFloat = 12
    static let section: CGFloat = 36
    static let corner: CGFloat = 10
    static let small: CGFloat = 8
    static let large: CGFloat = 14
}

struct Accent: Identifiable, Equatable {
    let id: String
    let name: String
    let hex: UInt32
    var color: Color { Color(hex: hex) }

    static let all: [Accent] = [
        Accent(id: "violet", name: "Violet", hex: 0xA78BFA),
        Accent(id: "red", name: "Red", hex: 0xE50914),
        Accent(id: "blue", name: "Blue", hex: 0x1A98FF),
        Accent(id: "green", name: "Green", hex: 0x1CE783),
        Accent(id: "gold", name: "Gold", hex: 0xFACC15),
        Accent(id: "magenta", name: "Magenta", hex: 0xD946EF),
        Accent(id: "cyan", name: "Cyan", hex: 0x22D3EE),
        Accent(id: "orange", name: "Orange", hex: 0xF97316),
        Accent(id: "rose", name: "Rose", hex: 0xF43F5E),
        Accent(id: "lime", name: "Lime", hex: 0xA3E635)
    ]
    static func named(_ id: String?) -> Accent { all.first { $0.id == id } ?? all[0] }
}

private struct AccentKey: EnvironmentKey {
    static let defaultValue = Accent.all[0].color
}

extension EnvironmentValues {
    var accent: Color {
        get { self[AccentKey.self] }
        set { self[AccentKey.self] = newValue }
    }
}

enum Face: String {
    case regular = "Manrope-Regular"
    case medium = "Manrope-Medium"
    case semibold = "Manrope-SemiBold"
    case bold = "Manrope-Bold"
    case heavy = "Manrope-ExtraBold"
}

extension Font {
    // Manrope ships in the bundle. Sizes follow Dynamic Type through the style.
    static func deck(_ size: CGFloat, _ face: Face = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(face.rawValue, size: size, relativeTo: style)
    }
    static let deckBody = Font.deck(16)
    static let deckControl = Font.deck(16, .semibold)
    static let deckSecondary = Font.deck(13, .medium, relativeTo: .footnote)
    static let deckSection = Font.deck(22, .bold, relativeTo: .title2)
    static let deckPage = Font.deck(32, .bold, relativeTo: .largeTitle)
}

// The main action: near white with dark text, 52 points tall.
struct LampButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.deckControl)
            .foregroundStyle(Palette.onLamp)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Palette.lamp.opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.45),
                        in: .rect(cornerRadius: Palette.corner))
            .contentShape(.rect(cornerRadius: Palette.corner))
    }
}

struct QuietButtonStyle: ButtonStyle {
    var fill = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.deckControl)
            .foregroundStyle(Palette.text.opacity(enabled ? 1 : 0.5))
            .frame(maxWidth: fill ? .infinity : nil, minHeight: 52)
            .padding(.horizontal, fill ? 0 : 18)
            .background(Color.white.opacity(configuration.isPressed ? 0.2 : 0.12), in: .rect(cornerRadius: Palette.corner))
            .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(Palette.strongLine))
            .contentShape(.rect(cornerRadius: Palette.corner))
    }
}

struct Chip: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.deck(14, .semibold, relativeTo: .subheadline))
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .foregroundStyle(selected ? Palette.onLamp : Palette.text)
                .background(selected ? Palette.lamp : Palette.raised, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.deckSection)
            .foregroundStyle(Palette.text)
            .accessibilityAddTraits(.isHeader)
    }
}

// One plain block for empty and failed states, with an optional action.
struct StateNotice: View {
    let title: String
    var detail: String?
    var symbol = "film.stack"
    var actionTitle: String?
    var action: (() -> Void)?
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(Palette.mute)
                .accessibilityHidden(true)
            Text(title).font(.deck(18, .semibold, relativeTo: .headline)).foregroundStyle(Palette.text)
            if let detail, !detail.isEmpty {
                Text(detail).font(.deck(14, relativeTo: .subheadline)).foregroundStyle(Palette.dim)
                    .multilineTextAlignment(.center)
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(QuietButtonStyle(fill: false))
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.vertical, 40)
    }
}

struct RetryNotice: View {
    let text: String
    let retry: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Palette.mute).accessibilityHidden(true)
            Text(text).font(.deck(14, relativeTo: .subheadline)).foregroundStyle(Palette.dim)
            Spacer(minLength: 8)
            Button("Retry", action: retry)
                .font(.deck(15, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Palette.text)
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal, 14)
        .background(Palette.panel, in: .rect(cornerRadius: Palette.corner))
        .padding(.horizontal, Palette.gutter)
    }
}

struct DeckProgress: View {
    let value: Double
    @Environment(\.accent) private var accent
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.white.opacity(0.22))
                Rectangle().fill(accent).frame(width: geo.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
