import SwiftUI
import GlassDeckCore

public enum GlassPalette {
    public static let obsidian = Color(red: 0.03, green: 0.04, blue: 0.07)
    public static let deckA = Color(red: 0.22, green: 0.78, blue: 0.98)
    public static let deckASoft = Color(red: 0.10, green: 0.48, blue: 0.78)
    public static let deckB = Color(red: 0.98, green: 0.42, blue: 0.58)
    public static let deckBSoft = Color(red: 0.72, green: 0.22, blue: 0.62)
    public static let amber = Color(red: 0.99, green: 0.76, blue: 0.24)
    public static let emerald = Color(red: 0.20, green: 0.88, blue: 0.60)
    public static let crimson = Color(red: 0.98, green: 0.26, blue: 0.36)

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

    public init(
        crossfader: Float,
        bassEnergyA: Float,
        bassEnergyB: Float,
        isPlayingA: Bool,
        isPlayingB: Bool
    ) {
        self.crossfader = crossfader
        self.bassEnergyA = bassEnergyA
        self.bassEnergyB = bassEnergyB
        self.isPlayingA = isPlayingA
        self.isPlayingB = isPlayingB
    }

    private var mix: Double { Double((min(max(crossfader, -1), 1) + 1) / 2) } // 0=A, 1=B
    private var energyA: Double { Double(min(max(bassEnergyA, 0), 1)) }
    private var energyB: Double { Double(min(max(bassEnergyB, 0), 1)) }

    public var body: some View {
        // Drift: A field hugs the left when the fader is left, B field the
        // right when the fader is right; both breathe with their bass.
        let aX = 0.06 + mix * 0.22
        let bX = 0.94 - (1 - mix) * 0.22
        let aGlow = (isPlayingA ? 0.34 : 0.16) + energyA * 0.30
        let bGlow = (isPlayingB ? 0.32 : 0.15) + energyB * 0.30
        ZStack {
            GlassPalette.obsidian
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    .init(0, 0), .init(0.5, 0), .init(1, 0),
                    .init(0, 0.5), .init(Float(mix), 0.46), .init(1, 0.5),
                    .init(0, 1), .init(0.5, 1), .init(1, 1)
                ],
                colors: [
                    GlassPalette.obsidian,
                    Color(red: 0.05, green: 0.10, blue: 0.18),
                    GlassPalette.obsidian,
                    GlassPalette.deckASoft.opacity(aGlow),
                    Color(red: 0.07, green: 0.09, blue: 0.16),
                    GlassPalette.deckBSoft.opacity(bGlow),
                    GlassPalette.obsidian,
                    Color(red: 0.04, green: 0.06, blue: 0.12),
                    GlassPalette.obsidian
                ]
            )
            // Focused radial light fields that follow the fader.
            GeometryReader { proxy in
                ZStack {
                    Circle()
                        .fill(GlassPalette.deckA.opacity(aGlow * 0.75))
                        .frame(width: proxy.size.width * 0.55, height: proxy.size.width * 0.55)
                        .blur(radius: 90)
                        .position(x: proxy.size.width * aX, y: proxy.size.height * 0.32)
                    Circle()
                        .fill(GlassPalette.deckB.opacity(bGlow * 0.75))
                        .frame(width: proxy.size.width * 0.55, height: proxy.size.width * 0.55)
                        .blur(radius: 90)
                        .position(x: proxy.size.width * bX, y: proxy.size.height * 0.68)
                }
            }
            // Contrast-preserving vignette so glass and text stay legible.
            LinearGradient(
                colors: [.black.opacity(0.28), .clear, .black.opacity(0.42)],
                startPoint: .top, endPoint: .bottom
            )
            RadialGradient(
                colors: [.clear, .black.opacity(0.34)],
                center: .center, startRadius: 240, endRadius: 900
            )
        }
        .ignoresSafeArea()
    }
}

public extension View {
    func liquidGlassCard(tint: Color? = nil, cornerRadius: CGFloat = 22) -> some View {
        self
            .glassEffect(
                tint.map { Glass.regular.tint($0.opacity(0.14)) } ?? .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.55), .white.opacity(0.14), .white.opacity(0.03), .clear],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
    }

    func liquidGlassPill(tint: Color? = nil, interactive: Bool = true) -> some View {
        self
            .glassEffect(
                (tint.map { Glass.regular.tint($0.opacity(0.24)) } ?? .regular).interactive(interactive),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.50), .white.opacity(0.10), .clear],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
    }
}
