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

// One of FilmDeck's three looks. All are monochrome: emphasis comes from
// weight and contrast, never from a brand color.
struct Theme: Identifiable, Equatable {
    let id: String
    let name: String
    let bright: Bool
    let canvas: Color
    let panel: Color
    let raised: Color
    let lifted: Color
    let text: Color
    let dim: Color
    let mute: Color
    let line: Color
    let strongLine: Color
    let lamp: Color
    let onLamp: Color
    let alert: Color

    var scheme: ColorScheme { bright ? .light : .dark }
    static func == (first: Theme, second: Theme) -> Bool { first.id == second.id }

    // Pure black for OLED screens.
    static let midnight = Theme(
        id: "midnight", name: "Midnight", bright: false,
        canvas: Color(hex: 0x000000), panel: Color(hex: 0x0F0F0F), raised: Color(hex: 0x181818),
        lifted: Color(hex: 0x222222), text: Color(hex: 0xF5F5F5), dim: Color(hex: 0xB8B8B8),
        mute: Color(hex: 0x8C8C8C), line: Color.white.opacity(0.08), strongLine: Color.white.opacity(0.16),
        lamp: Color(hex: 0xF5F5F5), onLamp: Color(hex: 0x000000), alert: Color(hex: 0xF44F5D))
    // Neutral charcoal.
    static let dark = Theme(
        id: "dark", name: "Dark", bright: false,
        canvas: Color(hex: 0x1C1C1E), panel: Color(hex: 0x262628), raised: Color(hex: 0x303032),
        lifted: Color(hex: 0x3A3A3C), text: Color(hex: 0xF5F5F5), dim: Color(hex: 0xBDBDC0),
        mute: Color(hex: 0x98989D), line: Color.white.opacity(0.08), strongLine: Color.white.opacity(0.16),
        lamp: Color(hex: 0xF5F5F5), onLamp: Color(hex: 0x1C1C1E), alert: Color(hex: 0xF4606C))
    static let light = Theme(
        id: "light", name: "Light", bright: true,
        canvas: Color(hex: 0xFFFFFF), panel: Color(hex: 0xF2F2F4), raised: Color(hex: 0xE8E8EB),
        lifted: Color(hex: 0xDEDEE2), text: Color(hex: 0x111113), dim: Color(hex: 0x48484D),
        mute: Color(hex: 0x68686E), line: Color.black.opacity(0.08), strongLine: Color.black.opacity(0.18),
        lamp: Color(hex: 0x111113), onLamp: Color(hex: 0xFFFFFF), alert: Color(hex: 0xC62536))

    static let all: [Theme] = [midnight, dark, light]
    static func named(_ id: String?) -> Theme { all.first { $0.id == id } ?? midnight }
}

// Holds the chosen theme. Screens that read a Palette color follow it.
@Observable
final class ThemeBox: @unchecked Sendable {
    var theme = Theme.midnight
    // Test runs can ask for plain transitions, as Reduce Motion does.
    var still = false
}

enum Palette {
    static let box = ThemeBox()
    static var theme: Theme { box.theme }

    static var canvas: Color { theme.canvas }
    static var panel: Color { theme.panel }
    static var raised: Color { theme.raised }
    static var lifted: Color { theme.lifted }
    static var text: Color { theme.text }
    static var dim: Color { theme.dim }
    static var mute: Color { theme.mute }
    static var line: Color { theme.line }
    static var strongLine: Color { theme.strongLine }
    static var lamp: Color { theme.lamp }
    static var onLamp: Color { theme.onLamp }
    // Errors and failed states. The only color besides the live mark.
    static var alert: Color { theme.alert }
    // Rows and fields inside a sheet: a soft fill that lets the system glass show.
    static var tile: Color { theme.text.opacity(0.07) }
    // Where a picture fades out. Light pages keep the picture's own dark edge.
    static var artFade: Color { theme.bright ? Color(hex: 0x0A0A0A) : theme.canvas }

    // Words and marks that sit on a picture or on video stay light in every theme.
    static let onArt = Color(hex: 0xF5F5F5)
    static let onArtDim = Color(hex: 0xF5F5F5, opacity: 0.72)
    static let live = Color(hex: 0xF44F5D)
    static let scrim = Color.black.opacity(0.62)

    static let gutter: CGFloat = 20
    static let gap: CGFloat = 12
    static let section: CGFloat = 36
    static let corner: CGFloat = 10
    static let small: CGFloat = 8
    static let large: CGFloat = 14
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme.midnight
}

extension EnvironmentValues {
    // Button styles read the theme here. A dark surface such as the player
    // sets Midnight for its own controls whatever the app's theme is.
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

private struct GrowKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

private struct ShutKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    // Lets a form inside a sheet ask for the tall size when typing starts.
    var grow: (() -> Void)? {
        get { self[GrowKey.self] }
        set { self[GrowKey.self] = newValue }
    }

    // Closes the whole sheet from any page inside it.
    var shut: (() -> Void)? {
        get { self[ShutKey.self] }
        set { self[ShutKey.self] = newValue }
    }
}

// Where a sheet or the player grew from, so it can shrink back there.
struct Origin: Hashable {
    let id: String
    let space: Namespace.ID
}

private struct OpenTitleKey: EnvironmentKey {
    static let defaultValue: ((Selection, Origin) -> Void)? = nil
}

extension EnvironmentValues {
    // Inside a title's sheet, another title opens as the next page of that
    // sheet. Nil on a main page, where a title opens the sheet itself.
    var openTitle: ((Selection, Origin) -> Void)? {
        get { self[OpenTitleKey.self] }
        set { self[OpenTitleKey.self] = newValue }
    }
}

struct Zoom: ViewModifier {
    let origin: Origin?
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        if let origin, !still, !Palette.box.still {
            content.navigationTransition(.zoom(sourceID: origin.id, in: origin.space))
        } else {
            content
        }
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
    @Environment(\.theme) private var theme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.deckControl)
            .foregroundStyle(theme.onLamp)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(theme.lamp.opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.45),
                        in: .rect(cornerRadius: Palette.corner))
            .contentShape(.rect(cornerRadius: Palette.corner))
    }
}

struct QuietButtonStyle: ButtonStyle {
    var fill = true
    @Environment(\.isEnabled) private var enabled
    @Environment(\.theme) private var theme
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.deckControl)
            .foregroundStyle(theme.text.opacity(enabled ? 1 : 0.5))
            .frame(maxWidth: fill ? .infinity : nil, minHeight: 52)
            .padding(.horizontal, fill ? 0 : 18)
            .background(theme.text.opacity(configuration.isPressed ? 0.2 : 0.1), in: .rect(cornerRadius: Palette.corner))
            .overlay(RoundedRectangle(cornerRadius: Palette.corner).strokeBorder(theme.strongLine))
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
    // Read from the surroundings, so the same block is right on a dark player.
    @Environment(\.theme) private var theme
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(theme.mute)
                .accessibilityHidden(true)
            Text(title).font(.deck(18, .semibold, relativeTo: .headline)).foregroundStyle(theme.text)
            if let detail, !detail.isEmpty {
                Text(detail).font(.deck(14, relativeTo: .subheadline)).foregroundStyle(theme.dim)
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
    // On a picture the bar stays light in every theme.
    var onArt = false
    var body: some View {
        let fill = onArt ? Palette.onArt : Palette.text
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(fill.opacity(0.26))
                Rectangle().fill(fill).frame(width: geo.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
