import SwiftUI
import LyraCore
import LyraStyle

public enum StudioColorTheme: String, CaseIterable, Identifiable, Sendable {
    case prismNeon = "Prism Neon"
    case cyberSunset = "Cyber Sunset"
    case emeraldPulse = "Emerald Pulse"

    public var id: String { rawValue }

    /// The theme's numbers (LyraStyle, shared with the Windows app).
    public var style: ThemeColorStyle {
        switch self {
        case .prismNeon: return .prismNeon
        case .cyberSunset: return .cyberSunset
        case .emeraldPulse: return .emeraldPulse
        }
    }

    public var deckA: Color { Color(style.deckA) }

    public var deckASecondary: Color { Color(style.deckASecondary) }

    public var deckB: Color { Color(style.deckB) }

    public var deckBSecondary: Color { Color(style.deckBSecondary) }

    public var fxAccent: Color { Color(style.fxAccent) }

    public func accent(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckA
        case .b: return deckB
        }
    }

    public func secondary(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckASecondary
        case .b: return deckBSecondary
        }
    }
}

public enum StudioPalette {
    public static let obsidian = Color(PaletteStyle.obsidian) // #0C0D10
    public static let deckA = Color(PaletteStyle.deckA)
    public static let deckASoft = Color(PaletteStyle.deckASoft)
    public static let deckB = Color(PaletteStyle.deckB)
    public static let deckBSoft = Color(PaletteStyle.deckBSoft)

    // The colours that say something: on or fine, chosen, changed, a problem. The keys are filled with the same ones.
    public static let green = KeyLook.green
    public static let blue = KeyLook.blue
    public static let amber = KeyLook.amber
    /// The red of a text or a mark on a dark panel (a key is filled with the darker `KeyLook.red`).
    public static let red = Color(red: 0.95, green: 0.35, blue: 0.38)

    public static func accent(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckA
        case .b: return deckB
        }
    }
}

@MainActor
public struct StudioBackdrop: View {
    public var crossfader: Float
    public var bassEnergyA: Float
    public var bassEnergyB: Float
    public var isPlayingA: Bool
    public var isPlayingB: Bool
    public var theme: StudioColorTheme

    public init(
        crossfader: Float,
        bassEnergyA: Float,
        bassEnergyB: Float,
        isPlayingA: Bool,
        isPlayingB: Bool,
        theme: StudioColorTheme = .prismNeon
    ) {
        self.crossfader = crossfader
        self.bassEnergyA = bassEnergyA
        self.bassEnergyB = bassEnergyB
        self.isPlayingA = isPlayingA
        self.isPlayingB = isPlayingB
        self.theme = theme
    }

    private var mix: Double { Double((min(max(crossfader, -1), 1) + 1) / 2) } // 0=A, 1=B
    private var energyA: Double { Double(min(max(bassEnergyA, 0), 1)) }
    private var energyB: Double { Double(min(max(bassEnergyB, 0), 1)) }

    public var body: some View {
        let baseDark = Color(BackdropStyle.baseDark)   // #0C0D10
        let baseSlate = Color(BackdropStyle.baseSlate)  // #14161B
        let studioLightA = (isPlayingA ? BackdropStyle.deckLightPlaying : BackdropStyle.deckLightIdle) + energyA * BackdropStyle.deckLightEnergy
        let studioLightB = (isPlayingB ? BackdropStyle.deckLightPlaying : BackdropStyle.deckLightIdle) + energyB * BackdropStyle.deckLightEnergy
        let centerX = Float(0.35 + mix * 0.30)

        ZStack {
            baseDark

            // Calm, architectural macOS dark frosted wallpaper MeshGradient.
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    .init(0, 0), .init(0.5, 0), .init(1, 0),
                    .init(0, 0.5), .init(centerX, 0.48), .init(1, 0.5),
                    .init(0, 1), .init(0.5, 1), .init(1, 1)
                ],
                colors: [
                    baseDark,
                    Color(BackdropStyle.meshTop),
                    baseDark,
                    theme.deckA.opacity(studioLightA),
                    baseSlate,
                    theme.deckB.opacity(studioLightB),
                    baseDark,
                    Color(BackdropStyle.meshBottom),
                    baseDark
                ]
            )

            // Ultra-subtle studio silver-white light diffusion via zero-blur RadialGradients.
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                let diffX = 0.25 + mix * 0.50

                ZStack {
                    RadialGradient(
                        colors: [Color.white.opacity(BackdropStyle.whiteDiffusion), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: w * 0.32
                    )
                    .frame(width: w * 0.64, height: w * 0.64)
                    .position(x: w * diffX, y: h * 0.28)

                    RadialGradient(
                        colors: [theme.fxAccent.opacity(BackdropStyle.accentDiffusion), .clear],
                        center: .center,
                        startRadius: 0,
                        endRadius: w * 0.28
                    )
                    .frame(width: w * 0.56, height: w * 0.56)
                    .position(x: w * (1.0 - diffX * 0.45), y: h * 0.72)
                }
            }

            // Soft vignette for crisp glass contrast and legibility.
            RadialGradient(
                colors: [.clear, Color.black.opacity(BackdropStyle.vignette)],
                center: .center,
                startRadius: BackdropStyle.vignetteStartRadius,
                endRadius: BackdropStyle.vignetteEndRadius
            )
        }
        .animation(.easeOut(duration: 0.22), value: mix)
        .animation(.easeInOut(duration: 0.30), value: theme)
        .ignoresSafeArea()
    }
}

/// The console's surfaces.
public enum HardwareSurface {
    public static let panel = Color(red: 0.090, green: 0.096, blue: 0.113)
    public static let recess = Color(SurfaceStyle.recess)
}

/// A small dot that tells a state: filled with its colour, or gray.
public struct StatusDot: View {
    public var color: Color
    public var isOn: Bool
    public var size: CGFloat

    public init(color: Color, isOn: Bool = true, size: CGFloat = 7) {
        self.color = color
        self.isOn = isOn
        self.size = size
    }

    public var body: some View {
        Circle()
            .fill(isOn ? color : Color.white.opacity(0.2))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

public extension View {
    /// The panel a group of controls sits on: one flat tone and a hairline, opaque (no backdrop blur, so moving content
    /// near it never makes the compositor blur again).
    func consolePanel() -> some View {
        let shape = RoundedRectangle(cornerRadius: KeyLook.panelRadius, style: .continuous)
        return background { shape.fill(HardwareSurface.panel).allowsHitTesting(false) }
            .overlay { shape.strokeBorder(Color.white.opacity(0.07), lineWidth: 1).allowsHitTesting(false) }
    }
}

/// The Lyra mark: a black record inside a blue → violet → amber ring (flat paint, no glow),
/// with three lyre strings (which double as level bars) on the label.
public struct LyraMark: View {
    public var size: CGFloat

    public init(size: CGFloat = 26) { self.size = size }

    private static let ring = AngularGradient(
        colors: [
            Color(MarkStyle.ringBlue),
            Color(MarkStyle.ringViolet),
            Color(MarkStyle.ringAmber)
        ],
        center: .center,
        startAngle: .degrees(0),
        endAngle: .degrees(300)
    )

    public var body: some View {
        let ringWidth = max(1.6, size * 0.085)
        ZStack {
            Circle()
                .trim(from: 0, to: 300.0 / 360.0)
                .stroke(Self.ring, style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                .rotationEffect(.degrees(-66))
            Circle()
                .fill(Color(MarkStyle.record))
                .overlay { Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.6) }
                .padding(size * 0.15)
            HStack(spacing: size * 0.07) {
                Capsule().fill(Color(MarkStyle.stringBlue)).frame(width: size * 0.055, height: size * 0.18)
                Capsule().fill(Color(MarkStyle.stringViolet)).frame(width: size * 0.055, height: size * 0.27)
                Capsule().fill(Color(MarkStyle.stringAmber)).frame(width: size * 0.055, height: size * 0.18)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

public extension Color {
    /// A LyraStyle colour (sRGB with alpha), exactly as `Color(red:green:blue:opacity:)` with its numbers.
    init(_ style: StyleColor) {
        self.init(red: style.red, green: style.green, blue: style.blue, opacity: style.alpha)
    }
}
