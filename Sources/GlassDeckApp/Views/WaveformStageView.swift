import SwiftUI
import GlassDeckCore
import GlassDeckDSP

@MainActor
public struct WaveformStageView: View {
    public var deckAName: String
    public var deckBName: String
    public var historyA: [WaveformSlice]
    public var historyB: [WaveformSlice]
    public var localOverviewA: LocalTrackOverview?
    public var localOverviewB: LocalTrackOverview?
    public var currentTimeA: Double
    public var durationA: Double
    public var isPlayingA: Bool
    public var hotCuesA: [Int: HotCue]
    public var isTapActiveA: Bool
    public var currentTimeB: Double
    public var durationB: Double
    public var isPlayingB: Bool
    public var hotCuesB: [Int: HotCue]
    public var isTapActiveB: Bool
    public var crossfader: Float
    public var onSeekA: (Double) -> Void
    public var onSeekB: (Double) -> Void
    public var theme: StudioColorTheme

    public init(
        deckAName: String, deckBName: String,
        historyA: [WaveformSlice], historyB: [WaveformSlice],
        localOverviewA: LocalTrackOverview?, localOverviewB: LocalTrackOverview?,
        currentTimeA: Double, durationA: Double, isPlayingA: Bool, hotCuesA: [Int: HotCue], isTapActiveA: Bool,
        currentTimeB: Double, durationB: Double, isPlayingB: Bool, hotCuesB: [Int: HotCue], isTapActiveB: Bool,
        crossfader: Float,
        onSeekA: @escaping (Double) -> Void, onSeekB: @escaping (Double) -> Void,
        theme: StudioColorTheme = .prismNeon
    ) {
        self.deckAName = deckAName
        self.deckBName = deckBName
        self.historyA = historyA
        self.historyB = historyB
        self.localOverviewA = localOverviewA
        self.localOverviewB = localOverviewB
        self.currentTimeA = currentTimeA
        self.durationA = durationA
        self.isPlayingA = isPlayingA
        self.hotCuesA = hotCuesA
        self.isTapActiveA = isTapActiveA
        self.currentTimeB = currentTimeB
        self.durationB = durationB
        self.isPlayingB = isPlayingB
        self.hotCuesB = hotCuesB
        self.isTapActiveB = isTapActiveB
        self.crossfader = crossfader
        self.onSeekA = onSeekA
        self.onSeekB = onSeekB
        self.theme = theme
    }

    public var body: some View {
        VStack(spacing: 2) {
            DeckWaveformLane(
                deckLabel: "DECK A",
                name: deckAName,
                history: historyA,
                overview: localOverviewA,
                currentTime: currentTimeA,
                duration: durationA,
                isPlaying: isPlayingA,
                hotCues: hotCuesA,
                isTapActive: isTapActiveA,
                lowColor: theme.deckASecondary,
                midColor: theme.deckA,
                emphasis: 1 - Double(max(crossfader, 0)) * 0.30,
                onSeek: onSeekA
            )
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [theme.deckA.opacity(0.35), Color.white.opacity(0.14), theme.deckB.opacity(0.35)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 1)
            DeckWaveformLane(
                deckLabel: "DECK B",
                name: deckBName,
                history: historyB,
                overview: localOverviewB,
                currentTime: currentTimeB,
                duration: durationB,
                isPlaying: isPlayingB,
                hotCues: hotCuesB,
                isTapActive: isTapActiveB,
                lowColor: theme.deckBSecondary,
                midColor: theme.deckB,
                emphasis: 1 - Double(max(-crossfader, 0)) * 0.30,
                onSeek: onSeekB
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .liquidGlassCard(tint: theme.fxAccent.opacity(0.18), cornerRadius: 20, glowIntensity: 0.22)
    }
}

@MainActor
private struct DeckWaveformLane: View {
    var deckLabel: String
    var name: String
    var history: [WaveformSlice]
    var overview: LocalTrackOverview?
    var currentTime: Double
    var duration: Double
    var isPlaying: Bool
    var hotCues: [Int: HotCue]
    var isTapActive: Bool
    var lowColor: Color
    var midColor: Color
    var emphasis: Double
    var onSeek: (Double) -> Void

    private var isLocal: Bool { overview != nil }
    private var effectiveDuration: Double { max(duration, overview?.duration ?? 0) }
    private var progress: Double {
        guard effectiveDuration > 0 else { return 0 }
        return min(max(currentTime / effectiveDuration, 0), 1)
    }

    var body: some View {
        VStack(spacing: 1) {
            header
                .frame(height: 11)
            waveformCanvas
                .frame(height: 30)
                .opacity(0.62 + emphasis * 0.38)
            scrubber
                .frame(height: 14)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(midColor)
                .frame(width: 5.5, height: 5.5)
                .shadow(color: midColor.opacity(isPlaying ? 0.95 : 0.4), radius: isPlaying ? 5 : 2)
            Text(deckLabel)
                .font(.system(size: 8.5, weight: .black))
                .tracking(1.0)
                .foregroundStyle(midColor)
            Text(name.isEmpty ? "No track loaded" : name)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if isTapActive {
                Text("TAP")
                    .font(.system(size: 6.5, weight: .black))
                    .tracking(0.8)
                    .foregroundStyle(GlassPalette.amber)
            }
            Text(isLocal ? "HI-RES" : "STREAM TAP")
                .font(.system(size: 6.5, weight: .black))
                .tracking(0.7)
                .foregroundStyle(isLocal ? GlassPalette.emerald : GlassPalette.amber)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .liquidGlassPill(tint: isLocal ? GlassPalette.emerald : GlassPalette.amber, interactive: false)
            Text(timeString(currentTime))
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.78))
            Text("/")
                .font(.system(size: 8.5))
                .foregroundStyle(.white.opacity(0.35))
            Text(timeString(effectiveDuration))
                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.white.opacity(0.55))
            Text("-\(timeString(max(effectiveDuration - currentTime, 0)))")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(midColor)
        }
    }

    private var waveformCanvas: some View {
        Canvas { context, size in
            drawWaveform(context: context, size: size)
        }
        .background(
            LinearGradient(
                colors: [lowColor.opacity(0.14), Color.black.opacity(0.34), midColor.opacity(0.12)],
                startPoint: .leading,
                endPoint: .trailing
            ),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(midColor.opacity(0.28), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .clipped()
    }

    private func drawWaveform(context: GraphicsContext, size: CGSize) {
        let slices = displayedSlices()
        guard !slices.isEmpty, size.width > 0, size.height > 0 else { return }
        let midY = size.height / 2
        var baseline = Path()
        baseline.move(to: CGPoint(x: 0, y: midY))
        baseline.addLine(to: CGPoint(x: size.width, y: midY))
        context.stroke(baseline, with: .color(midColor.opacity(0.28)), lineWidth: 0.75)

        let columnWidth = size.width / CGFloat(slices.count)
        let barWidth = max(columnWidth * 0.74, 1)
        for (index, slice) in slices.enumerated() {
            let x = CGFloat(index) * columnWidth + (columnWidth - barWidth) / 2
            let low = CGFloat(min(max(slice.low, 0), 1))
            let mid = CGFloat(min(max(slice.mid, 0), 1))
            let high = CGFloat(min(max(slice.high, 0), 1))
            let peak = CGFloat(min(max(slice.peak, 0), 1))

            if peak > 0.70 {
                drawBar(
                    context: context,
                    x: x - 0.5,
                    width: barWidth + 1,
                    midY: midY,
                    halfHeight: peak * size.height * 0.50,
                    color: midColor.opacity(0.30)
                )
            }
            drawBar(context: context, x: x, width: barWidth, midY: midY, halfHeight: low * size.height * 0.48, color: lowColor.opacity(0.88))
            drawBar(context: context, x: x, width: barWidth, midY: midY, halfHeight: mid * size.height * 0.42, color: midColor.opacity(0.95))
            drawBar(context: context, x: x, width: max(barWidth * 0.52, 0.8), midY: midY, halfHeight: high * size.height * 0.30, color: .white.opacity(0.95))
        }

        // Crisp central playhead beam.
        let playheadX = isLocal ? size.width / 2 : size.width * CGFloat(progress)
        var glowBeam = Path()
        glowBeam.move(to: CGPoint(x: playheadX, y: 1))
        glowBeam.addLine(to: CGPoint(x: playheadX, y: size.height - 1))
        context.stroke(glowBeam, with: .color(midColor.opacity(0.50)), lineWidth: 4.0)

        var playhead = Path()
        playhead.move(to: CGPoint(x: playheadX, y: 1))
        playhead.addLine(to: CGPoint(x: playheadX, y: size.height - 1))
        context.stroke(playhead, with: .color(.white.opacity(0.98)), lineWidth: 1.5)
    }

    private func drawBar(context: GraphicsContext, x: CGFloat, width: CGFloat, midY: CGFloat, halfHeight: CGFloat, color: Color) {
        guard halfHeight > 0.4 else { return }
        let rect = CGRect(x: x, y: midY - halfHeight, width: width, height: halfHeight * 2)
        context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(color))
    }

    private func displayedSlices() -> [WaveformSlice] {
        if let overview, !overview.slices.isEmpty {
            let total = overview.slices.count
            let windowCount = min(total, max(72, total / 10))
            let center = Int(progress * Double(total))
            let start = min(max(center - windowCount / 2, 0), max(total - windowCount, 0))
            return Array(overview.slices[start..<min(start + windowCount, total)])
        }
        return Array(history.suffix(112))
    }

    private var scrubber: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.42))
                if let overview, !overview.slices.isEmpty {
                    Canvas { context, size in drawOverview(context: context, size: size, slices: overview.slices) }
                        .opacity(0.95)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(LinearGradient(colors: [midColor.opacity(0.18), lowColor.opacity(0.08), .clear], startPoint: .leading, endPoint: .trailing))
                }
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [lowColor.opacity(0.28), midColor.opacity(0.38)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: width * CGFloat(progress), height: proxy.size.height)
                Rectangle()
                    .fill(.white.opacity(0.98))
                    .frame(width: 2, height: proxy.size.height)
                    .offset(x: max(0, min(width - 2, width * CGFloat(progress))))
                    .shadow(color: midColor.opacity(0.95), radius: 4)
                ForEach(hotCues.values.sorted(by: { $0.slot < $1.slot })) { cue in
                    if effectiveDuration > 0 {
                        HotCuePin(cue: cue)
                            .position(x: width * CGFloat(min(max(cue.positionSeconds / effectiveDuration, 0), 1)), y: 6)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(midColor.opacity(0.22), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onEnded { gesture in
                        guard effectiveDuration > 0, width > 0 else { return }
                        onSeek(Double(min(max(gesture.location.x / width, 0), 1)) * effectiveDuration)
                    }
            )
        }
    }

    private func drawOverview(context: GraphicsContext, size: CGSize, slices: [WaveformSlice]) {
        guard size.width > 0 else { return }
        let barWidth: CGFloat = 2
        let count = max(Int(size.width / (barWidth + 1)), 1)
        let midY = size.height / 2
        for bucket in 0..<count {
            let start = bucket * slices.count / count
            let end = max(start + 1, (bucket + 1) * slices.count / count)
            let slice = slices[start..<min(end, slices.count)].max(by: { $0.peak < $1.peak }) ?? WaveformSlice()
            let x = CGFloat(bucket) * (barWidth + 1)
            let lowH = CGFloat(min(max(slice.low, 0), 1)) * size.height * 0.48
            let midH = CGFloat(min(max(slice.mid, 0), 1)) * size.height * 0.40
            let highH = CGFloat(min(max(slice.high, 0), 1)) * size.height * 0.28
            context.fill(Path(CGRect(x: x, y: midY - lowH, width: barWidth, height: lowH * 2)), with: .color(lowColor.opacity(0.85)))
            context.fill(Path(CGRect(x: x, y: midY - midH, width: barWidth, height: midH * 2)), with: .color(midColor.opacity(0.92)))
            context.fill(Path(CGRect(x: x, y: midY - highH, width: max(barWidth * 0.5, 0.75), height: highH * 2)), with: .color(.white.opacity(0.90)))
        }
    }

    private func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct HotCuePin: View {
    var cue: HotCue

    var body: some View {
        let pinColor = Color(hexString: cue.colorHex)
        VStack(spacing: 0) {
            Text("\(cue.slot + 1)")
                .font(.system(size: 5.5, weight: .black, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 10, height: 8)
                .background(pinColor, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
                .shadow(color: pinColor.opacity(0.95), radius: 4)
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 5, y: 0))
                path.addLine(to: CGPoint(x: 2.5, y: 3))
                path.closeSubpath()
            }
            .fill(pinColor)
            .frame(width: 5, height: 3)
        }
        .help(cue.label)
        .accessibilityLabel("Hot cue \(cue.slot + 1), \(cue.label)")
    }
}

private extension Color {
    init(hexString: String) {
        let hex = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).uppercased()
        var value: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&value)
        let red, green, blue: Double
        if hex.count == 6 {
            red = Double((value >> 16) & 0xFF) / 255
            green = Double((value >> 8) & 0xFF) / 255
            blue = Double(value & 0xFF) / 255
        } else {
            red = 0.0; green = 0.90; blue = 1.0
        }
        self.init(red: red, green: green, blue: blue)
    }
}
