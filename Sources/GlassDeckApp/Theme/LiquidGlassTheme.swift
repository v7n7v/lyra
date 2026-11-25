import SwiftUI
import GlassDeckCore

public enum StudioColorTheme: String, CaseIterable, Identifiable, Sendable {
    case prismNeon = "Prism Neon"
    case cyberSunset = "Cyber Sunset"
    case emeraldPulse = "Emerald Pulse"

    public var id: String { rawValue }

    public var deckA: Color {
        switch self {
        case .prismNeon: return Color(red: 0.48, green: 0.72, blue: 0.98)     // Frosted Apple Sky-Silver
        case .cyberSunset: return Color(red: 0.86, green: 0.76, blue: 0.58)   // Warm Champagne Silver
        case .emeraldPulse: return Color(red: 0.54, green: 0.82, blue: 0.72)  // Frosted Sage Silver
        }
    }

    public var deckASecondary: Color {
        switch self {
        case .prismNeon: return Color(red: 0.32, green: 0.50, blue: 0.76)     // Studio Slate Blue
        case .cyberSunset: return Color(red: 0.62, green: 0.52, blue: 0.38)   // Brushed Bronze
        case .emeraldPulse: return Color(red: 0.34, green: 0.58, blue: 0.52)  // Deep Slate Sage
        }
    }

    public var deckB: Color {
        switch self {
        case .prismNeon: return Color(red: 0.92, green: 0.72, blue: 0.48)     // Frosted Titanium-Sand
        case .cyberSunset: return Color(red: 0.68, green: 0.64, blue: 0.86)   // Frosted Twilight Slate
        case .emeraldPulse: return Color(red: 0.86, green: 0.64, blue: 0.62)  // Frosted Rose Titanium
        }
    }

    public var deckBSecondary: Color {
        switch self {
        case .prismNeon: return Color(red: 0.68, green: 0.52, blue: 0.36)     // Warm Brushed Sand
        case .cyberSunset: return Color(red: 0.48, green: 0.46, blue: 0.66)   // Muted Slate Violet
        case .emeraldPulse: return Color(red: 0.64, green: 0.46, blue: 0.46)  // Warm Quartz
        }
    }

    public var fxAccent: Color {
        switch self {
        case .prismNeon: return Color(red: 0.74, green: 0.76, blue: 0.88)     // Frosted Platinum-Indigo
        case .cyberSunset: return Color(red: 0.78, green: 0.78, blue: 0.84)   // Brushed Platinum
        case .emeraldPulse: return Color(red: 0.72, green: 0.78, blue: 0.84)  // Cool Silver Mist
        }
    }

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

public enum GlassPalette {
    public static let obsidian = Color(red: 0.047, green: 0.051, blue: 0.063) // #0C0D10
    public static let deckA = Color(red: 0.48, green: 0.72, blue: 0.98)
    public static let deckASoft = Color(red: 0.32, green: 0.50, blue: 0.76)
    public static let deckB = Color(red: 0.92, green: 0.72, blue: 0.48)
    public static let deckBSoft = Color(red: 0.68, green: 0.52, blue: 0.36)
    public static let amber = Color(red: 0.92, green: 0.72, blue: 0.36)
    public static let emerald = Color(red: 0.24, green: 0.82, blue: 0.56)
    public static let crimson = Color(red: 0.94, green: 0.32, blue: 0.36)
    public static let violet = Color(red: 0.66, green: 0.68, blue: 0.84)

    public static func accent(for deck: DeckID) -> Color {
        switch deck {
        case .a: return deckA
        case .b: return deckB
        }
    }
}

@MainActor
public struct AmbientGlassBackdrop: View {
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
        let baseDark = Color(red: 0.047, green: 0.051, blue: 0.063)   // #0C0D10
        let baseSlate = Color(red: 0.078, green: 0.086, blue: 0.106)  // #14161B
        let studioLightA = (isPlayingA ? 0.10 : 0.06) + energyA * 0.05
        let studioLightB = (isPlayingB ? 0.10 : 0.06) + energyB * 0.05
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
                    Color(red: 0.086, green: 0.094, blue: 0.118),
                    baseDark,
                    theme.deckA.opacity(studioLightA),
                    baseSlate,
                    theme.deckB.opacity(studioLightB),
                    baseDark,
                    Color(red: 0.065, green: 0.071, blue: 0.088),
                    baseDark
                ]
            )

            // Ultra-subtle studio silver-white light diffusion that shifts gracefully with crossfader.
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                let diffX = 0.25 + mix * 0.50

                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.08 + (energyA + energyB) * 0.03))
                        .frame(width: w * 0.52, height: w * 0.52)
                        .blur(radius: 130)
                        .position(x: w * diffX, y: h * 0.28)

                    Circle()
                        .fill(theme.fxAccent.opacity(0.07))
                        .frame(width: w * 0.44, height: w * 0.44)
                        .blur(radius: 120)
                        .position(x: w * (1.0 - diffX * 0.45), y: h * 0.72)
                }
            }

            // Soft vignette for crisp glass contrast and legibility.
            RadialGradient(
                colors: [.clear, Color.black.opacity(0.36)],
                center: .center,
                startRadius: 280,
                endRadius: 980
            )
        }
        .animation(.easeOut(duration: 0.22), value: mix)
        .animation(.easeOut(duration: 0.18), value: energyA)
        .animation(.easeOut(duration: 0.18), value: energyB)
        .animation(.easeInOut(duration: 0.30), value: theme)
        .ignoresSafeArea()
    }
}

public extension View {
    func liquidGlassCard(
        tint: Color? = nil,
        cornerRadius: CGFloat = 22,
        glowIntensity: Double = 0.24
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let whisperTint = tint.map { Glass.regular.tint($0.opacity(0.05)) } ?? .regular

        return self
            .glassEffect(whisperTint, in: shape)
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.45),
                                .white.opacity(0.14),
                                .white.opacity(0.04),
                                .white.opacity(0.10)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(max(0.26, min(0.36, glowIntensity + 0.08))),
                radius: 14,
                y: 6
            )
    }

    func liquidGlassPill(tint: Color? = nil, interactive: Bool = true) -> some View {
        let glass = (tint.map { Glass.regular.tint($0.opacity(0.16)) } ?? .regular).interactive(interactive)

        return self
            .glassEffect(glass, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.44),
                                .white.opacity(0.12),
                                .white.opacity(0.05)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
    }
}
