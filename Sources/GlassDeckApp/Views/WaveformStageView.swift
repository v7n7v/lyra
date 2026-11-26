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
    public var expandedMode: Bool

    public init(
        deckAName: String, deckBName: String,
        historyA: [WaveformSlice], historyB: [WaveformSlice],
        localOverviewA: LocalTrackOverview?, localOverviewB: LocalTrackOverview?,
        currentTimeA: Double, durationA: Double, isPlayingA: Bool, hotCuesA: [Int: HotCue], isTapActiveA: Bool,
        currentTimeB: Double, durationB: Double, isPlayingB: Bool, hotCuesB: [Int: HotCue], isTapActiveB: Bool,
        crossfader: Float,
        onSeekA: @escaping (Double) -> Void, onSeekB: @escaping (Double) -> Void,
        theme: StudioColorTheme = .prismNeon,
        expandedMode: Bool = false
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
        self.expandedMode = expandedMode
    }

    public var body: some View {
        VStack(spacing: expandedMode ? 6 : 4) {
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
                emphasis: 1 - Double(max(crossfader, 0)) * 0.24,
                expandedMode: expandedMode,
                onSeek: onSeekA
            )
            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(height: 0.75)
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
                emphasis: 1 - Double(max(-crossfader, 0)) * 0.24,
                expandedMode: expandedMode,
                onSeek: onSeekB
            )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, expandedMode ? 8 : 5)
        .liquidGlassCard(tint: nil, cornerRadius: 22)
        .animation(.spring(response: 0.35, dampingFraction: 0.86), value: expandedMode)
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
    var expandedMode: Bool
    var onSeek: (Double) -> Void

    private var isLocal: Bool { overview != nil }
    private var effectiveDuration: Double { max(duration, overview?.duration ?? 0) }
    private var progress: Double {
        guard effectiveDuration > 0 else { return 0 }
        return min(max(currentTime / effectiveDuration, 0), 1)
    }

    var body: some View {
        VStack(spacing: expandedMode ? 3 : 2) {
            header
                .frame(height: 16)
            waveformCanvas
                .frame(height: expandedMode ? 74 : 28)
                .opacity(0.68 + emphasis * 0.32)
            scrubber
                .frame(height: expandedMode ? 20 : 11)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(midColor.opacity(isPlaying ? 0.95 : 0.65))
                .frame(width: 6, height: 6)
            Text(deckLabel)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(midColor)
            Text(name.isEmpty ? "No track loaded" : name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if isTapActive {
                Text("TAP")
                    .font(.system(size: 8.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.82))
            }
            Text(isLocal ? "HI-RES" : "STREAM")
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .liquidGlassPill(interactive: false)
            HStack(spacing: 3) {
                Text(timeString(currentTime))
                    .foregroundStyle(.white.opacity(0.86))
                Text("/")
                    .foregroundStyle(.white.opacity(0.35))
                Text(timeString(effectiveDuration))
                    .foregroundStyle(.white.opacity(0.55))
                Text("-\(timeString(max(effectiveDuration - currentTime, 0)))")
                    .fontWeight(.semibold)
                    .foregroundStyle(midColor)
                    .padding(.leading, 4)
            }
            .font(.system(size: 11, weight: .medium, design: .monospaced))
        }
    }

    private var waveformCanvas: some View {
        Canvas { context, size in
            drawWaveform(context: context, size: size)
        }
        .drawingGroup(opaque: false)
        .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .clipped()
    }

    private func drawWaveform(context: GraphicsContext, size: CGSize) {
        let slices = displayedSlices()
        guard !slices.isEmpty, size.width > 0, size.height > 0 else { return }

        let midY = size.height / 2
        if expandedMode {
            var guide = Path()
            for factor in [CGFloat(0.25), CGFloat(0.75)] {
                let y = size.height * factor
                guide.move(to: CGPoint(x: 0, y: y))
                guide.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(guide, with: .color(.white.opacity(0.05)), lineWidth: 0.75)
        }

        var baseline = Path()
        baseline.move(to: CGPoint(x: 0, y: midY))
        baseline.addLine(to: CGPoint(x: size.width, y: midY))
        context.stroke(baseline, with: .color(.white.opacity(0.12)), lineWidth: 0.75)

        // High-density 240-column ultra-smooth mirrored waveform with neighbor averaging.
        let count = slices.count
        let columnWidth = size.width / CGFloat(count)
        let barWidth = max(columnWidth * 0.68, 1.0)
        let coreWidth = max(barWidth * 0.48, 0.75)

        for index in 0..<count {
            let prev = slices[max(0, index - 1)]
            let curr = slices[index]
            let next = slices[min(count - 1, index + 1)]

            let low = CGFloat(min(max(0.2 * prev.low + 0.6 * curr.low + 0.2 * next.low, 0), 1))
            let mid = CGFloat(min(max(0.2 * prev.mid + 0.6 * curr.mid + 0.2 * next.mid, 0), 1))
            let high = CGFloat(min(max(0.2 * prev.high + 0.6 * curr.high + 0.2 * next.high, 0), 1))

            let x = CGFloat(index) * columnWidth + (columnWidth - barWidth) * 0.5
            let coreX = CGFloat(index) * columnWidth + (columnWidth - coreWidth) * 0.5

            let lowH = low * size.height * 0.48
            if lowH > 0.4 {
                let glowRect = CGRect(x: x - 0.35, y: midY - lowH * 1.05, width: barWidth + 0.7, height: lowH * 2.1)
                context.fill(
                    Path(roundedRect: glowRect, cornerRadius: (barWidth + 0.7) * 0.5),
                    with: .linearGradient(
                        Gradient(colors: [lowColor.opacity(0.14), lowColor.opacity(0.42), lowColor.opacity(0.14)]),
                        startPoint: CGPoint(x: x, y: midY - lowH),
                        endPoint: CGPoint(x: x, y: midY + lowH)
                    )
                )
                drawBar(context: context, x: x, width: barWidth, midY: midY, halfHeight: lowH, color: lowColor.opacity(0.66))
            }

            let midH = mid * size.height * 0.42
            if midH > 0.4 {
                drawBar(context: context, x: x, width: barWidth, midY: midY, halfHeight: midH, color: midColor.opacity(0.84))
            }

            let highH = high * size.height * 0.29
            if highH > 0.4 {
                drawBar(context: context, x: coreX, width: coreWidth, midY: midY, halfHeight: highH, color: .white.opacity(0.90))
            }
        }

        // Precision hairline playhead.
        let playheadX = isLocal ? size.width / 2 : size.width * CGFloat(progress)
        var playhead = Path()
        playhead.move(to: CGPoint(x: playheadX, y: 1.5))
        playhead.addLine(to: CGPoint(x: playheadX, y: size.height - 1.5))
        context.stroke(playhead, with: .color(.white.opacity(0.95)), lineWidth: 1.5)
    }

    private func drawBar(context: GraphicsContext, x: CGFloat, width: CGFloat, midY: CGFloat, halfHeight: CGFloat, color: Color) {
        let rect = CGRect(x: x, y: midY - halfHeight, width: width, height: halfHeight * 2)
        context.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(color))
    }

    private func displayedSlices() -> [WaveformSlice] {
        if let overview, !overview.slices.isEmpty {
            let total = overview.slices.count
            let targetWindow = expandedMode ? max(240, total / 6) : max(240, total / 8)
            let windowCount = min(total, targetWindow)
            let center = Int(progress * Double(total))
            let start = min(max(center - windowCount / 2, 0), max(total - windowCount, 0))
            return Array(overview.slices[start..<min(start + windowCount, total)])
        }
        return Array(history.suffix(240))
    }

    private var scrubber: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.black.opacity(0.32))
                if let overview, !overview.slices.isEmpty {
                    Canvas { context, size in drawOverview(context: context, size: size, slices: overview.slices) }
                        .opacity(0.90)
                } else {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(LinearGradient(colors: [midColor.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing))
                }
                Rectangle()
                    .fill(midColor.opacity(0.22))
                    .frame(width: width * CGFloat(progress), height: proxy.size.height)
                Rectangle()
                    .fill(.white.opacity(0.95))
                    .frame(width: 1.5, height: proxy.size.height)
                    .offset(x: max(0, min(width - 1.5, width * CGFloat(progress))))
                ForEach(hotCues.values.sorted(by: { $0.slot < $1.slot })) { cue in
                    if effectiveDuration > 0 {
                        HotCuePin(cue: cue)
                            .position(x: width * CGFloat(min(max(cue.positionSeconds / effectiveDuration, 0), 1)), y: 5.5)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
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
            context.fill(Path(CGRect(x: x, y: midY - lowH, width: barWidth, height: lowH * 2)), with: .color(lowColor.opacity(0.70)))
            context.fill(Path(CGRect(x: x, y: midY - midH, width: barWidth, height: midH * 2)), with: .color(midColor.opacity(0.80)))
            context.fill(Path(CGRect(x: x, y: midY - highH, width: max(barWidth * 0.5, 0.75), height: highH * 2)), with: .color(.white.opacity(0.84)))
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
                .font(.system(size: 5.5, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 9, height: 7.5)
                .background(pinColor, in: RoundedRectangle(cornerRadius: 2, style: .continuous))
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 5, y: 0))
                path.addLine(to: CGPoint(x: 2.5, y: 2.5))
                path.closeSubpath()
            }
            .fill(pinColor)
            .frame(width: 5, height: 2.5)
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
            red = 0.48; green = 0.72; blue = 0.98
        }
        self.init(red: red, green: green, blue: blue)
    }
}
