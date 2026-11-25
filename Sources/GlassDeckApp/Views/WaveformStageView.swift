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

    public init(
        deckAName: String, deckBName: String,
        historyA: [WaveformSlice], historyB: [WaveformSlice],
        localOverviewA: LocalTrackOverview?, localOverviewB: LocalTrackOverview?,
        currentTimeA: Double, durationA: Double, isPlayingA: Bool, hotCuesA: [Int: HotCue], isTapActiveA: Bool,
        currentTimeB: Double, durationB: Double, isPlayingB: Bool, hotCuesB: [Int: HotCue], isTapActiveB: Bool,
        crossfader: Float,
        onSeekA: @escaping (Double) -> Void, onSeekB: @escaping (Double) -> Void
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
    }

    public var body: some View {
        VStack(spacing: 8) {
            DeckWaveformLane(
                deckLabel: "DECK A", name: deckAName, history: historyA, overview: localOverviewA,
                currentTime: currentTimeA, duration: durationA, isPlaying: isPlayingA,
                hotCues: hotCuesA, isTapActive: isTapActiveA,
                lowColor: Color(red: 0.16, green: 0.32, blue: 0.95),
                midColor: GlassPalette.deckA,
                emphasis: 1 - Double(max(crossfader, 0)) * 0.32,
                onSeek: onSeekA
            )
            Divider().overlay(Color.white.opacity(0.08))
            DeckWaveformLane(
                deckLabel: "DECK B", name: deckBName, history: historyB, overview: localOverviewB,
                currentTime: currentTimeB, duration: durationB, isPlaying: isPlayingB,
                hotCues: hotCuesB, isTapActive: isTapActiveB,
                lowColor: Color(red: 0.98, green: 0.58, blue: 0.18),
                midColor: Color(red: 0.72, green: 0.38, blue: 0.98),
                emphasis: 1 - Double(max(-crossfader, 0)) * 0.32,
                onSeek: onSeekB
            )
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: 24)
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
        VStack(spacing: 5) {
            header
            waveformCanvas
                .frame(height: 68)
                .opacity(0.55 + emphasis * 0.45)
            scrubber
                .frame(height: 30)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle().fill(midColor).frame(width: 6, height: 6)
                .shadow(color: midColor.opacity(isPlaying ? 0.9 : 0.3), radius: isPlaying ? 5 : 2)
            Text(deckLabel).font(.system(size: 9, weight: .black)).tracking(1.1).foregroundStyle(midColor)
            Text(name.isEmpty ? "No track loaded" : name)
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                .lineLimit(1).truncationMode(.tail)
            Spacer()
            if isTapActive {
                Text("TAP").font(.system(size: 7, weight: .black)).tracking(0.8)
                    .foregroundStyle(GlassPalette.amber)
            }
            Text(isLocal ? "LOCAL HI-RES" : "LIVE STREAM TAP")
                .font(.system(size: 7, weight: .black)).tracking(0.8)
                .foregroundStyle(isLocal ? GlassPalette.emerald : GlassPalette.amber)
                .padding(.horizontal, 6).padding(.vertical, 2.5)
                .liquidGlassPill(tint: isLocal ? GlassPalette.emerald : GlassPalette.amber, interactive: false)
            Text(timeString(currentTime)).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.75))
            Text("/").font(.system(size: 9)).foregroundStyle(.white.opacity(0.35))
            Text(timeString(effectiveDuration)).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(.white.opacity(0.55))
            Text("-\(timeString(max(effectiveDuration - currentTime, 0)))")
                .font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(midColor)
        }
    }

    private var waveformCanvas: some View {
        Canvas { context, size in
            drawWaveform(context: context, size: size)
        }
        .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75).allowsHitTesting(false)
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
        context.stroke(baseline, with: .color(.white.opacity(0.14)), lineWidth: 0.75)

        let columnWidth = size.width / CGFloat(slices.count)
        let barWidth = max(columnWidth * 0.72, 1)
        for (index, slice) in slices.enumerated() {
            let x = CGFloat(index) * columnWidth + (columnWidth - barWidth) / 2
            let low = CGFloat(min(max(slice.low, 0), 1))
            let mid = CGFloat(min(max(slice.mid, 0), 1))
            let high = CGFloat(min(max(slice.high, 0), 1))
            let glow = CGFloat(min(max(slice.peak, 0), 1))
            // Mirrored layers: low shell, mid body, high core in crisp white.
            drawBar(context: context, x: x, width: barWidth, midY: midY, halfHeight: low * size.height * 0.48, color: lowColor.opacity(0.78))
            drawBar(context: context, x: x, width: barWidth, midY: midY, halfHeight: mid * size.height * 0.40, color: midColor.opacity(0.88))
            drawBar(context: context, x: x, width: max(barWidth * 0.55, 0.75), midY: midY, halfHeight: high * size.height * 0.30, color: .white.opacity(0.92))
            if glow > 0.82 {
                drawBar(context: context, x: x, width: barWidth, midY: midY, halfHeight: glow * size.height * 0.50, color: midColor.opacity(0.16))
            }
        }
        // Playhead: center line for the zoomed local view, progress line live.
        let playheadX = isLocal ? size.width / 2 : size.width * CGFloat(progress)
        var playhead = Path()
        playhead.move(to: CGPoint(x: playheadX, y: 3))
        playhead.addLine(to: CGPoint(x: playheadX, y: size.height - 3))
        context.stroke(playhead, with: .color(.white.opacity(0.92)), lineWidth: 1.25)
    }

    private func drawBar(context: GraphicsContext, x: CGFloat, width: CGFloat, midY: CGFloat, halfHeight: CGFloat, color: Color) {
        guard halfHeight > 0.5 else { return }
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
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.black.opacity(0.38))
                if let overview, !overview.slices.isEmpty {
                    Canvas { context, size in drawOverview(context: context, size: size, slices: overview.slices) }
                        .opacity(0.9)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(LinearGradient(colors: [midColor.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing))
                }
                Rectangle().fill(midColor.opacity(0.30)).frame(width: width * CGFloat(progress), height: proxy.size.height)
                Rectangle().fill(.white.opacity(0.95)).frame(width: 1.5, height: proxy.size.height)
                    .offset(x: width * CGFloat(progress))
                    .shadow(color: midColor.opacity(0.9), radius: 3)
                ForEach(hotCues.values.sorted(by: { $0.slot < $1.slot })) { cue in
                    if effectiveDuration > 0 {
                        HotCuePin(cue: cue)
                            .position(x: width * CGFloat(min(max(cue.positionSeconds / effectiveDuration, 0), 1)), y: 7)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75).allowsHitTesting(false)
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
            context.fill(Path(CGRect(x: x, y: midY - lowH, width: barWidth, height: lowH * 2)), with: .color(lowColor.opacity(0.75)))
            context.fill(Path(CGRect(x: x, y: midY - midH, width: barWidth, height: midH * 2)), with: .color(midColor.opacity(0.85)))
            context.fill(Path(CGRect(x: x, y: midY - highH, width: max(barWidth * 0.5, 0.75), height: highH * 2)), with: .color(.white.opacity(0.85)))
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
        VStack(spacing: 0) {
            Text("\(cue.slot + 1)")
                .font(.system(size: 6, weight: .black, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 11, height: 9)
                .background(Color(hexString: cue.colorHex), in: RoundedRectangle(cornerRadius: 2.5, style: .continuous))
                .shadow(color: Color(hexString: cue.colorHex).opacity(0.85), radius: 3)
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 6, y: 0))
                path.addLine(to: CGPoint(x: 3, y: 4))
                path.closeSubpath()
            }
            .fill(Color(hexString: cue.colorHex))
            .frame(width: 6, height: 4)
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
            red = 0.22; green = 0.78; blue = 0.98
        }
        self.init(red: red, green: green, blue: blue)
    }
}
