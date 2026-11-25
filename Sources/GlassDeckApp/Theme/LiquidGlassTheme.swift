import SwiftUI
import GlassDeckCore

public enum StudioColorTheme: String, CaseIterable, Identifiable, Sendable {
    case prismNeon = "Prism Neon"
    case cyberSunset = "Cyber Sunset"
    case emeraldPulse = "Emerald Pulse"

    public var id: String { rawValue }

    public var deckA: Color {
        switch self {
        case .prismNeon: return Color(red: 0.0, green: 0.898, blue: 1.0)      // Hyper Cyan #00E5FF
        case .cyberSunset: return Color(red: 1.0, green: 0.722, blue: 0.0)    // Electric Gold #FFB800
        case .emeraldPulse: return Color(red: 0.0, green: 0.961, blue: 0.627) // Acid Mint #00F5A0
        }
    }

    public var deckASecondary: Color {
        switch self {
        case .prismNeon: return Color(red: 0.145, green: 0.388, blue: 0.922)   // Cobalt #2563EB
        case .cyberSunset: return Color(red: 1.0, green: 0.420, blue: 0.0)     // Tangerine #FF6B00
        case .emeraldPulse: return Color(red: 0.055, green: 0.647, blue: 0.914) // Teal #0EA5E9
        }
    }

    public var deckB: Color {
        switch self {
        case .prismNeon: return Color(red: 1.0, green: 0.180, blue: 0.576)    // Neon Magenta #FF2E93
        case .cyberSunset: return Color(red: 0.659, green: 0.333, blue: 0.969) // Ultraviolet #A855F7
        case .emeraldPulse: return Color(red: 1.0, green: 0.200, blue: 0.400) // Crimson Rose #FF3366
        }
    }

    public var deckBSecondary: Color {
        switch self {
        case .prismNeon: return Color(red: 1.0, green: 0.420, blue: 0.173)    // Solar Coral #FF6B2C
        case .cyberSunset: return Color(red: 0.925, green: 0.282, blue: 0.600) // Hot Pink #EC4899
        case .emeraldPulse: return Color(red: 0.961, green: 0.620, blue: 0.043) // Amber #F59E0B
        }
    }

    public var fxAccent: Color {
        switch self {
        case .prismNeon: return Color(red: 0.545, green: 0.361, blue: 0.965)   // Electric Violet #8B5CF6
        case .cyberSunset: return Color(red: 0.024, green: 0.714, blue: 0.831) // Laser Cyan #06B6D4
        case .emeraldPulse: return Color(red: 0.639, green: 0.902, blue: 0.208) // Volt Lime #A3E635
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
    public static let obsidian = Color(red: 0.03, green: 0.03, blue: 0.08)
    public static let deckA = Color(red: 0.0, green: 0.90, blue: 1.0)
    public static let deckASoft = Color(red: 0.14, green: 0.40, blue: 0.94)
    public static let deckB = Color(red: 1.0, green: 0.18, blue: 0.58)
    public static let deckBSoft = Color(red: 0.82, green: 0.20, blue: 0.78)
    public static let amber = Color(red: 1.0, green: 0.74, blue: 0.14)
    public static let emerald = Color(red: 0.05, green: 0.96, blue: 0.62)
    public static let crimson = Color(red: 1.0, green: 0.20, blue: 0.36)
    public static let violet = Color(red: 0.66, green: 0.33, blue: 0.97)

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
        let aBias = 1.0 - mix * 0.55
        let bBias = 0.45 + mix * 0.55
        let aX = 0.10 + mix * 0.24
        let bX = 0.90 - (1 - mix) * 0.24
        let aGlow = ((isPlayingA ? 0.52 : 0.30) + energyA * 0.42) * aBias
        let bGlow = ((isPlayingB ? 0.52 : 0.30) + energyB * 0.42) * bBias
        let centerGlow = 0.24 + (energyA + energyB) * 0.16

        ZStack {
            Color(red: 0.03, green: 0.03, blue: 0.09)

            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    .init(0, 0), .init(0.5, 0), .init(1, 0),
                    .init(0, 0.5), .init(Float(0.25 + mix * 0.50), Float(0.46 + (energyB - energyA) * 0.08)), .init(1, 0.5),
                    .init(0, 1), .init(0.5, 1), .init(1, 1)
                ],
                colors: [
                    theme.deckASecondary.opacity(0.38 * aBias),
                    theme.fxAccent.opacity(0.28),
                    theme.deckBSecondary.opacity(0.38 * bBias),
                    theme.deckA.opacity(aGlow * 0.88),
                    theme.fxAccent.opacity(centerGlow),
                    theme.deckB.opacity(bGlow * 0.88),
                    theme.deckASecondary.opacity(0.32 + energyA * 0.26),
                    Color(red: 0.06, green: 0.05, blue: 0.16),
                    theme.deckBSecondary.opacity(0.32 + energyB * 0.26)
                ]
            )

            // Saturated aurora orbs + bass-reactive chromatic rings.
            GeometryReader { proxy in
                let w = proxy.size.width
                let h = proxy.size.height
                ZStack {
                    // Deck A primary & secondary aurora plumes
                    Circle()
                        .fill(theme.deckASecondary.opacity(0.40 * aBias + energyA * 0.20))
                        .frame(width: w * 0.56, height: w * 0.56)
                        .blur(radius: 105)
                        .position(x: w * (aX - 0.04), y: h * 0.24)
                    Circle()
                        .fill(theme.deckA.opacity(aGlow * 0.78))
                        .frame(width: w * (0.42 + energyA * 0.14), height: w * (0.42 + energyA * 0.14))
                        .blur(radius: 82)
                        .position(x: w * aX, y: h * 0.36)

                    // Deck B primary & secondary aurora plumes
                    Circle()
                        .fill(theme.deckBSecondary.opacity(0.40 * bBias + energyB * 0.20))
                        .frame(width: w * 0.56, height: w * 0.56)
                        .blur(radius: 105)
                        .position(x: w * (bX + 0.04), y: h * 0.74)
                    Circle()
                        .fill(theme.deckB.opacity(bGlow * 0.78))
                        .frame(width: w * (0.42 + energyB * 0.14), height: w * (0.42 + energyB * 0.14))
                        .blur(radius: 82)
                        .position(x: w * bX, y: h * 0.62)

                    // Center FX bridge glow
                    Circle()
                        .fill(theme.fxAccent.opacity(0.22 + (energyA + energyB) * 0.14))
                        .frame(width: w * 0.36, height: w * 0.36)
                        .blur(radius: 90)
                        .position(x: w * (0.35 + mix * 0.30), y: h * 0.50)

                    // Expanding bass-reactive chromatic glow rings
                    if isPlayingA || energyA > 0.22 {
                        let ringScaleA = 0.24 + energyA * 0.34
                        Circle()
                            .strokeBorder(
                                AngularGradient(
                                    colors: [theme.deckA, theme.deckASecondary, theme.fxAccent, theme.deckA],
                                    center: .center
                                ),
                                lineWidth: 2.5 + energyA * 3.5
                            )
                            .frame(width: w * ringScaleA, height: w * ringScaleA)
                            .opacity(min(0.18 + energyA * 0.62, 0.78))
                            .blur(radius: 10 + energyA * 8)
                            .position(x: w * aX, y: h * 0.36)
                    }

                    if isPlayingB || energyB > 0.22 {
                        let ringScaleB = 0.24 + energyB * 0.34
                        Circle()
                            .strokeBorder(
                                AngularGradient(
                                    colors: [theme.deckB, theme.deckBSecondary, theme.fxAccent, theme.deckB],
                                    center: .center
                                ),
                                lineWidth: 2.5 + energyB * 3.5
                            )
                            .frame(width: w * ringScaleB, height: w * ringScaleB)
                            .opacity(min(0.18 + energyB * 0.62, 0.78))
                            .blur(radius: 10 + energyB * 8)
                            .position(x: w * bX, y: h * 0.62)
                    }
                }
            }

            // Contrast-preserving vignette so text and controls remain crisp.
            LinearGradient(
                colors: [.black.opacity(0.24), .clear, .black.opacity(0.36)],
                startPoint: .top, endPoint: .bottom
            )
            RadialGradient(
                colors: [.clear, .black.opacity(0.32)],
                center: .center, startRadius: 280, endRadius: 960
            )
        }
        .animation(.easeOut(duration: 0.16), value: energyA)
        .animation(.easeOut(duration: 0.16), value: energyB)
        .animation(.easeOut(duration: 0.22), value: mix)
        .animation(.easeInOut(duration: 0.35), value: theme)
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
        let rimLead = tint ?? GlassPalette.deckA
        let rimTrail = tint ?? GlassPalette.deckB

        return self
            .glassEffect(
                tint.map { Glass.regular.tint($0.opacity(0.55)) } ?? .regular,
                in: shape
            )
            .overlay {
                if let tint {
                    shape
                        .fill(
                            LinearGradient(
                                colors: [tint.opacity(0.16), .clear, tint.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                shape
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.68),
                                rimLead.opacity(0.45),
                                rimTrail.opacity(0.25),
                                .white.opacity(0.14)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: (tint ?? .black).opacity(tint == nil ? 0.32 : glowIntensity),
                radius: tint == nil ? 12 : 16,
                y: 4
            )
    }

    func liquidGlassPill(tint: Color? = nil, interactive: Bool = true) -> some View {
        let rimAccent = tint ?? .white
        return self
            .glassEffect(
                (tint.map { Glass.regular.tint($0.opacity(0.58)) } ?? .regular).interactive(interactive),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.65),
                                rimAccent.opacity(0.42),
                                .white.opacity(0.14)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.9
                    )
                    .allowsHitTesting(false)
            }
            .shadow(
                color: tint?.opacity(0.30) ?? .clear,
                radius: tint == nil ? 0 : 8,
                y: 2
            )
    }
}
