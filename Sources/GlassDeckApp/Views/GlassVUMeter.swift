import SwiftUI

@MainActor
public struct GlassVUMeter: View {
    public let leftLevel: Float
    public let rightLevel: Float
    public var segmentCount: Int = 18
    public var accentColor: Color = GlassPalette.amber
    public var isHorizontal: Bool = false

    @State private var peakLeft: Float = 0
    @State private var peakRight: Float = 0

    public init(
        leftLevel: Float,
        rightLevel: Float,
        segmentCount: Int = 18,
        accentColor: Color = GlassPalette.amber,
        isHorizontal: Bool = false
    ) {
        self.leftLevel = leftLevel
        self.rightLevel = rightLevel
        self.segmentCount = max(segmentCount, 1)
        self.accentColor = accentColor
        self.isHorizontal = isHorizontal
    }

    private var hasActivePeak: Bool {
        peakLeft > 0.01 || peakRight > 0.01
    }

    public var body: some View {
        Group {
            if isHorizontal {
                VStack(spacing: 2.5) {
                    horizontalChannel(level: leftLevel, peak: peakLeft)
                    horizontalChannel(level: rightLevel, peak: peakRight)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
            } else {
                HStack(spacing: 3) {
                    verticalChannel(level: leftLevel, peak: peakLeft)
                    verticalChannel(level: rightLevel, peak: peakRight)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 5)
            }
        }
        .glassEffect(.regular.tint(accentColor.opacity(0.18)), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.55), accentColor.opacity(0.28), .white.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
        }
        .animation(.linear(duration: 0.045), value: leftLevel)
        .animation(.linear(duration: 0.045), value: rightLevel)
        .onChange(of: leftLevel) { _, newValue in
            let clamped = min(max(newValue, 0), 1.2)
            if clamped >= peakLeft { peakLeft = clamped }
        }
        .onChange(of: rightLevel) { _, newValue in
            let clamped = min(max(newValue, 0), 1.2)
            if clamped >= peakRight { peakRight = clamped }
        }
        .task(id: hasActivePeak) {
            guard hasActivePeak else { return }
            while !Task.isCancelled && (peakLeft > 0.005 || peakRight > 0.005) {
                try? await Task.sleep(for: .milliseconds(55))
                guard !Task.isCancelled else { break }
                peakLeft = max(min(max(leftLevel, 0), 1.2), peakLeft - 0.032)
                peakRight = max(min(max(rightLevel, 0), 1.2), peakRight - 0.032)
            }
        }
        .accessibilityLabel("Level meter")
        .accessibilityValue("Left \(Int(min(max(leftLevel, 0), 1) * 100)) percent, right \(Int(min(max(rightLevel, 0), 1) * 100)) percent")
    }

    private func verticalChannel(level: Float, peak: Float) -> some View {
        let clampedLevel = Double(min(max(level, 0), 1.2))
        let peakIdx = peakSegmentIndex(peak: peak)
        return VStack(spacing: 2) {
            ForEach((0..<segmentCount).reversed(), id: \.self) { index in
                segmentView(index: index, clampedLevel: clampedLevel, rawLevel: level, peakIndex: peakIdx)
                    .frame(width: 7, height: 5)
            }
        }
    }

    private func horizontalChannel(level: Float, peak: Float) -> some View {
        let clampedLevel = Double(min(max(level, 0), 1.2))
        let peakIdx = peakSegmentIndex(peak: peak)
        return HStack(spacing: 2) {
            ForEach(0..<segmentCount, id: \.self) { index in
                segmentView(index: index, clampedLevel: clampedLevel, rawLevel: level, peakIndex: peakIdx)
                    .frame(maxWidth: .infinity, minHeight: 4, maxHeight: 5)
            }
        }
    }

    private func segmentView(index: Int, clampedLevel: Double, rawLevel: Float, peakIndex: Int?) -> some View {
        let fraction = Double(index) / Double(segmentCount)
        let active = clampedLevel > fraction
        let isPeak = peakIndex == index && peakIndex != nil
        let clipping = rawLevel > 1 && index >= segmentCount - 1
        let baseColor = segmentColor(fraction: fraction)
        let fillColor = isPeak && !active ? Color.white.opacity(0.92) : baseColor
        let opacity: Double = active ? 1.0 : (isPeak ? 0.95 : 0.16)

        return RoundedRectangle(cornerRadius: 1.5, style: .continuous)
            .fill(fillColor.opacity(opacity))
            .overlay {
                if active || isPeak {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Color.white.opacity(isPeak ? 0.45 : 0.18))
                }
            }
            .shadow(
                color: baseColor.opacity((active || isPeak) ? (clipping ? 1.0 : 0.72) : 0),
                radius: clipping ? 5.5 : (isPeak ? 4.5 : 3)
            )
    }

    private func peakSegmentIndex(peak: Float) -> Int? {
        let normalized = Double(min(max(peak, 0), 1))
        guard normalized > 0.03 else { return nil }
        return min(segmentCount - 1, max(0, Int(normalized * Double(segmentCount)) - 1))
    }

    private func segmentColor(fraction: Double) -> Color {
        switch fraction {
        case ..<0.55: return GlassPalette.emerald
        case ..<0.74: return accentColor == GlassPalette.amber ? GlassPalette.deckA : accentColor
        case ..<0.88: return GlassPalette.amber
        default: return GlassPalette.crimson
        }
    }
}
