import SwiftUI

@MainActor
public struct GlassVUMeter: View {
    public let leftLevel: Float
    public let rightLevel: Float
    public var segmentCount: Int = 18
    public var accentColor: Color = GlassPalette.amber

    public init(
        leftLevel: Float,
        rightLevel: Float,
        segmentCount: Int = 18,
        accentColor: Color = GlassPalette.amber
    ) {
        self.leftLevel = leftLevel
        self.rightLevel = rightLevel
        self.segmentCount = max(segmentCount, 1)
        self.accentColor = accentColor
    }

    public var body: some View {
        HStack(spacing: 3) {
            channel(level: leftLevel)
            channel(level: rightLevel)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [.white.opacity(0.45), .white.opacity(0.08), .clear], startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .animation(.linear(duration: 0.05), value: leftLevel)
        .animation(.linear(duration: 0.05), value: rightLevel)
        .accessibilityLabel("Level meter")
        .accessibilityValue("Left \(Int(min(max(leftLevel, 0), 1) * 100)) percent, right \(Int(min(max(rightLevel, 0), 1) * 100)) percent")
    }

    private func channel(level: Float) -> some View {
        VStack(spacing: 2) {
            ForEach((0..<segmentCount).reversed(), id: \.self) { index in
                let fraction = Double(index) / Double(segmentCount)
                let active = Double(min(max(level, 0), 1)) > fraction
                let clipping = level > 1 && index >= segmentCount - 1
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(segmentColor(fraction: fraction).opacity(active ? 1 : 0.13))
                    .frame(width: 7, height: 6)
                    .shadow(color: segmentColor(fraction: fraction).opacity(active ? (clipping ? 0.95 : 0.45) : 0), radius: clipping ? 5 : 2.5)
            }
        }
    }

    private func segmentColor(fraction: Double) -> Color {
        switch fraction {
        case ..<0.58: return GlassPalette.emerald
        case ..<0.76: return accentColor == GlassPalette.amber ? GlassPalette.deckA : accentColor
        case ..<0.89: return GlassPalette.amber
        default: return GlassPalette.crimson
        }
    }
}
