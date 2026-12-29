import SwiftUI
import AppKit

// The Mac's one button family. A key is a slim, flat plate: what has a plate can be pressed, what has none only tells you
// something. A key that is on is filled with its colour, so it reads from across the room.
//
// COLOUR RULE: the colour stays inside the key. No glow, no halo, no wash on the panel, no raised caps or side walls. A key
// is drawn once per state; nothing here animates frame by frame.

// MARK: - Numbers

enum KeyLook {
    /// Corners: a key, a small key (tabs, the keys on a song's row), and the panels they sit on.
    static let radius: CGFloat = 6
    static let smallRadius: CGFloat = 5
    static let panelRadius: CGFloat = 12
    /// Between two keys.
    static let gap: CGFloat = 6
    /// The keys beside a deck's song strip, and the keys in its drawer.
    static let deckKeyHeight: CGFloat = 46
    static let drawerKeyHeight: CGFloat = 42

    /// The plate at rest, under the pointer and pressed.
    static let face = Color(red: 0.180, green: 0.192, blue: 0.224)
    static let faceHover = Color(red: 0.232, green: 0.246, blue: 0.288)
    static let facePressed = Color(red: 0.122, green: 0.130, blue: 0.153)
    /// A chosen tab, or a key whose panel is open.
    static let faceChosen = Color(red: 0.290, green: 0.308, blue: 0.360)

    static let ink = Color.white.opacity(0.94)
    static let secondInk = Color.white.opacity(0.60)
    static let disabledOpacity = 0.38

    /// What fills a key that is on. The red is darker than the red of a text, so white reads well on it.
    static let green = Color(red: 0.22, green: 0.80, blue: 0.51)
    static let blue = Color(red: 0.33, green: 0.65, blue: 0.98)
    static let amber = Color(red: 0.98, green: 0.68, blue: 0.23)
    static let red = Color(red: 0.85, green: 0.22, blue: 0.27)

    /// Black or white, whichever reads better on `color`.
    static func ink(on color: Color) -> Color {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return .black }
        func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let luminance = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent) + 0.0722 * linear(c.blueComponent)
        return luminance > 0.2 ? Color.black.opacity(0.88) : .white
    }
}

// MARK: - The plate

/// What is under a key's label.
enum KeyFill {
    /// The usual plate.
    case plate
    /// Only a soft field: a drawer's bar, a readout that opens something.
    case soft
    /// A thin wash of the key's own colour: A and B on every row of a list.
    case tinted
    /// Nothing until the pointer is on it: tabs, and small signs that repeat on many rows.
    case none
}

/// Draws a key around its label. The label's name uses the usual ink, its second line `.secondary`; both turn dark on a
/// bright key.
struct KeyPlate: ViewModifier {
    var fill = KeyFill.plate
    /// Fills the key while it is on; nil: the key only looks chosen.
    var color: Color? = KeyLook.green
    var isOn = false
    var isPressed = false
    var radius = KeyLook.radius
    /// False for a plate with two buttons on it: each reacts by itself.
    var reactsToPointer = true

    @State private var isUnderPointer = false
    @Environment(\.isEnabled) private var isEnabled

    private var isLit: Bool { isOn && color != nil }

    func body(content: Content) -> some View {
        let ink = isLit ? KeyLook.ink(on: color ?? .black) : fill == .tinted ? color ?? KeyLook.ink : KeyLook.ink
        content
            .foregroundStyle(ink, isLit ? ink.opacity(0.74) : KeyLook.secondInk)
            .environment(\.isKeyLit, isLit)
            .background { plate.allowsHitTesting(false) }
            .opacity(isEnabled ? 1 : KeyLook.disabledOpacity)
            .onHover { isUnderPointer = $0 }
    }

    private var plate: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isHovered = isUnderPointer && isEnabled && reactsToPointer
        return ZStack {
            if isOn {
                shape.fill(color ?? KeyLook.faceChosen)
                if isPressed { shape.fill(Color.black.opacity(0.18)) } else if isHovered { shape.fill(Color.white.opacity(0.14)) }
            } else {
                switch fill {
                case .plate:
                    shape.fill(isPressed ? KeyLook.facePressed : isHovered ? KeyLook.faceHover : KeyLook.face)
                    // One hairline, a touch brighter at the top: the plate's edge against the panel.
                    shape.strokeBorder(LinearGradient(colors: [Color.white.opacity(0.11), Color.white.opacity(0.04)],
                                                      startPoint: .top, endPoint: .bottom), lineWidth: 1)
                case .soft: shape.fill(Color.white.opacity(isPressed ? 0.03 : isHovered ? 0.10 : 0.05))
                case .tinted: shape.fill((color ?? .white).opacity(isPressed ? 0.10 : isHovered ? 0.34 : 0.16))
                case .none: shape.fill(Color.white.opacity(isPressed ? 0.05 : isHovered ? 0.09 : 0))
                }
            }
        }
    }
}

extension View {
    /// Puts a key's plate under this label. A plain button uses `KeyButtonStyle` instead; this is for menus, and for keys
    /// that are more than one button (two halves, press and hold).
    func keyPlate(_ fill: KeyFill = .plate, color: Color? = KeyLook.green, isOn: Bool = false, isPressed: Bool = false,
                  radius: CGFloat = KeyLook.radius, reactsToPointer: Bool = true) -> some View {
        modifier(KeyPlate(fill: fill, color: color, isOn: isOn, isPressed: isPressed, radius: radius, reactsToPointer: reactsToPointer))
    }

    /// The ink of one part of a key: its own colour (a green Play sign, a changed value) as long as the key is not filled
    /// with one, else the key's ink. `isSecond`: the ink of the second line.
    func keyInk(_ tint: Color?, isSecond: Bool = false) -> some View { modifier(KeyInk(tint: tint, isSecond: isSecond)) }
}

private struct KeyInk: ViewModifier {
    let tint: Color?
    let isSecond: Bool
    @Environment(\.isKeyLit) private var isLit

    func body(content: Content) -> some View {
        if let tint, !isLit { content.foregroundStyle(tint) } else if isSecond { content.foregroundStyle(.secondary) } else { content }
    }
}

extension EnvironmentValues {
    /// The key around this view is filled with its colour.
    @Entry var isKeyLit = false
}

// MARK: - Buttons

/// A button drawn as a key; `color` fills it while `isOn`.
struct KeyButtonStyle: ButtonStyle {
    var fill = KeyFill.plate
    var color: Color? = KeyLook.green
    var isOn = false
    var radius = KeyLook.radius

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // The whole plate takes the click, not only the letters on it.
            .contentShape(Rectangle())
            .keyPlate(fill, color: color, isOn: isOn, isPressed: configuration.isPressed, radius: radius)
    }
}

/// One of two buttons on a shared plate: only its own part answers to the pointer.
struct KeyHalfStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Half(configuration: configuration) }

    private struct Half: View {
        let configuration: ButtonStyleConfiguration
        @State private var isUnderPointer = false

        var body: some View {
            configuration.label
                .contentShape(Rectangle())
                .background {
                    if configuration.isPressed { Color.black.opacity(0.2) } else if isUnderPointer { Color.white.opacity(0.09) }
                }
                .onHover { isUnderPointer = $0 }
        }
    }
}

// MARK: - What stands on a key

/// A deck key's face: a picture and the word for it.
struct KeyPicture: View {
    let title: String
    let symbol: String
    /// The picture's own colour while the key is off.
    var tint: Color?

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(height: 15)
                .keyInk(tint)
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
    }
}

/// A key's face in two lines: its name, and under it what a press does or where it stands.
struct KeyLines: View {
    let title: String
    let detail: String?
    /// The second line's own colour (a value you changed).
    var detailTint: Color?
    var alignment = HorizontalAlignment.center

    var body: some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title).font(.system(size: 12.5, weight: .semibold))
            if let detail {
                Text(detail)
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .minimumScaleFactor(0.8)
                    .keyInk(detailTint, isSecond: true)
            }
        }
        .lineLimit(1)
    }
}

/// A key's face in one line: a small sign and a name.
struct KeyLine: View {
    let title: String
    var symbol: String?
    var tint: Color?
    /// A menu, or a drawer: "there is more here".
    var arrow: String?
    @Environment(\.controlSize) private var size

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: size == .large ? 11 : 10.5, weight: .semibold)).keyInk(tint)
            }
            Text(title)
                .font(.system(size: size == .large ? 12.5 : size == .small ? 11 : 12, weight: .semibold).monospacedDigit())
                .lineLimit(1)
            if let arrow {
                Image(systemName: arrow).font(.system(size: 8.5, weight: .bold)).foregroundStyle(.secondary)
            }
        }
    }
}

extension ControlSize {
    /// The height of a one-line key: `.large` in the top bar and over the song list, `.small` between other things.
    var keyHeight: CGFloat {
        switch self {
        case .large, .extraLarge: return 32
        case .small, .mini: return 22
        default: return 26
        }
    }

    var keyPadding: CGFloat { self == .large ? 11 : self == .small ? 8 : 10 }
}
