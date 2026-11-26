import SwiftUI
import AppKit
import QuartzCore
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
    public var telemetry: TelemetryStore?

    public init(
        deckAName: String, deckBName: String,
        historyA: [WaveformSlice], historyB: [WaveformSlice],
        localOverviewA: LocalTrackOverview?, localOverviewB: LocalTrackOverview?,
        currentTimeA: Double, durationA: Double, isPlayingA: Bool, hotCuesA: [Int: HotCue], isTapActiveA: Bool,
        currentTimeB: Double, durationB: Double, isPlayingB: Bool, hotCuesB: [Int: HotCue], isTapActiveB: Bool,
        crossfader: Float,
        onSeekA: @escaping (Double) -> Void, onSeekB: @escaping (Double) -> Void,
        theme: StudioColorTheme = .prismNeon,
        expandedMode: Bool = false,
        telemetry: TelemetryStore? = nil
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
        self.telemetry = telemetry
    }

    public var body: some View {
        VStack(spacing: expandedMode ? 6 : 4) {
            DeckWaveformLane(
                deck: .a,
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
                telemetry: telemetry,
                onSeek: onSeekA
            )
            Rectangle()
                .fill(Color.white.opacity(0.09))
                .frame(height: 0.75)
            DeckWaveformLane(
                deck: .b,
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
                telemetry: telemetry,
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
    var deck: DeckID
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
    var telemetry: TelemetryStore?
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
                .opacity(0.72 + emphasis * 0.28)
            scrubber
                .frame(height: expandedMode ? 20 : 11)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(isPlaying ? GlassPalette.ledGreen : midColor.opacity(0.65))
                .frame(width: 6, height: 6)
                .shadow(color: isPlaying ? GlassPalette.ledGreen.opacity(0.85) : .clear, radius: 3)
            Text(deckLabel)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(midColor)
            Text(name.isEmpty ? "No track loaded" : name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            if isTapActive {
                Text("TAP")
                    .font(.system(size: 8.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(GlassPalette.ledGreen)
            }
            Text(isLocal ? "HI-RES" : "STREAM")
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.84))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .liquidGlassPill(interactive: false)
            HStack(spacing: 3) {
                Text(timeString(currentTime))
                    .foregroundStyle(.white.opacity(0.88))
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
        SmoothWaveformRepresentable(
            deck: deck,
            telemetry: telemetry,
            fallbackHistory: history,
            overview: overview,
            currentTime: currentTime,
            duration: effectiveDuration,
            isPlaying: isPlaying,
            expandedMode: expandedMode
        )
        .background(Color(red: 0.035, green: 0.043, blue: 0.063), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.black.opacity(0.85), Color.white.opacity(0.18)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.85
                )
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var scrubber: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.black.opacity(0.45))
                if let overview, !overview.slices.isEmpty {
                    Canvas { context, size in drawOverview(context: context, size: size, slices: overview.slices) }
                        .opacity(0.92)
                } else {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(LinearGradient(colors: [GlassPalette.ledBlue.opacity(0.16), .clear], startPoint: .leading, endPoint: .trailing))
                }
                Rectangle()
                    .fill(GlassPalette.ledBlue.opacity(0.24))
                    .frame(width: width * CGFloat(progress), height: proxy.size.height)
                Rectangle()
                    .fill(GlassPalette.ledRed)
                    .frame(width: 2.0, height: proxy.size.height)
                    .offset(x: max(0, min(width - 2.0, width * CGFloat(progress))))
                    .shadow(color: GlassPalette.ledRed.opacity(0.85), radius: 2.5)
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
                    .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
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
        let lowRGB = Color(red: 0.114, green: 0.420, blue: 1.0)
        let midRGB = Color(red: 0.063, green: 0.878, blue: 0.627)
        let highRGB = Color(red: 1.0, green: 0.722, blue: 0.302)
        for bucket in 0..<count {
            let start = bucket * slices.count / count
            let end = max(start + 1, (bucket + 1) * slices.count / count)
            let slice = slices[start..<min(end, slices.count)].max(by: { $0.peak < $1.peak }) ?? WaveformSlice()
            let x = CGFloat(bucket) * (barWidth + 1)
            let lowH = CGFloat(min(max(slice.low, 0), 1)) * size.height * 0.48
            let midH = CGFloat(min(max(slice.mid, 0), 1)) * size.height * 0.40
            let highH = CGFloat(min(max(slice.high, 0), 1)) * size.height * 0.28
            context.fill(Path(CGRect(x: x, y: midY - lowH, width: barWidth, height: lowH * 2)), with: .color(lowRGB.opacity(0.75)))
            context.fill(Path(CGRect(x: x, y: midY - midH, width: barWidth, height: midH * 2)), with: .color(midRGB.opacity(0.84)))
            context.fill(Path(CGRect(x: x, y: midY - highH, width: max(barWidth * 0.5, 0.75), height: highH * 2)), with: .color(highRGB.opacity(0.86)))
        }
    }

    private func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Native 120fps Sub-Pixel Smooth NSView + displayLink Waveform Renderer

@MainActor
private struct SmoothWaveformRepresentable: NSViewRepresentable {
    var deck: DeckID
    var telemetry: TelemetryStore?
    var fallbackHistory: [WaveformSlice]
    var overview: LocalTrackOverview?
    var currentTime: Double
    var duration: Double
    var isPlaying: Bool
    var expandedMode: Bool

    func makeNSView(context: Context) -> SmoothWaveformNSView {
        let view = SmoothWaveformNSView()
        view.configure(
            deck: deck,
            telemetry: telemetry,
            fallbackHistory: fallbackHistory,
            overview: overview,
            currentTime: currentTime,
            duration: duration,
            isPlaying: isPlaying,
            expandedMode: expandedMode
        )
        return view
    }

    func updateNSView(_ nsView: SmoothWaveformNSView, context: Context) {
        nsView.configure(
            deck: deck,
            telemetry: telemetry,
            fallbackHistory: fallbackHistory,
            overview: overview,
            currentTime: currentTime,
            duration: duration,
            isPlaying: isPlaying,
            expandedMode: expandedMode
        )
    }
}

@MainActor
private final class SmoothWaveformNSView: NSView {
    private var deck: DeckID = .a
    private weak var telemetry: TelemetryStore?
    private var fallbackHistory: [WaveformSlice] = []
    private var overview: LocalTrackOverview?
    private var currentTime: Double = 0
    private var duration: Double = 0
    private var isPlaying: Bool = false
    private var expandedMode: Bool = false

    private var syncWallTime: CFTimeInterval = CACurrentMediaTime()
    private var lastGeneration: UInt64 = 0
    private var idleGraceUntil: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    // Pre-allocated RGB hardware colors (#1D6BFF, #10E0A0, #FFB84D, #FF2E47).
    private let lowCGColor = NSColor(srgbRed: 0.114, green: 0.420, blue: 1.0, alpha: 0.88).cgColor
    private let midCGColor = NSColor(srgbRed: 0.063, green: 0.878, blue: 0.627, alpha: 0.90).cgColor
    private let highCGColor = NSColor(srgbRed: 1.0, green: 0.722, blue: 0.302, alpha: 0.92).cgColor
    private let transientCGColor = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.90).cgColor
    private let horizonCGColor = NSColor(white: 1.0, alpha: 0.14).cgColor
    private let guideCGColor = NSColor(white: 1.0, alpha: 0.05).cgColor
    private let laserGlowCGColor = NSColor(srgbRed: 1.0, green: 0.180, blue: 0.278, alpha: 0.45).cgColor
    private let laserCoreCGColor = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.96).cgColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        } else {
            ensureDisplayLink()
            updateDisplayLinkPauseState()
            needsDisplay = true
        }
    }

    isolated deinit {
        displayLink?.invalidate()
        displayLink = nil
    }

    func configure(
        deck: DeckID,
        telemetry: TelemetryStore?,
        fallbackHistory: [WaveformSlice],
        overview: LocalTrackOverview?,
        currentTime: Double,
        duration: Double,
        isPlaying: Bool,
        expandedMode: Bool
    ) {
        let shouldRedraw = self.deck != deck
            || self.isPlaying != isPlaying
            || self.expandedMode != expandedMode
            || abs(self.currentTime - currentTime) > 0.01
            || abs(self.duration - duration) > 0.01
            || (self.overview?.duration != overview?.duration)

        self.deck = deck
        self.telemetry = telemetry
        self.fallbackHistory = fallbackHistory
        self.overview = overview
        self.currentTime = currentTime
        self.duration = duration
        self.isPlaying = isPlaying
        self.expandedMode = expandedMode
        self.syncWallTime = CACurrentMediaTime()

        let genChanged = (telemetry?.sliceGeneration ?? 0) != lastGeneration
        if isPlaying || genChanged {
            idleGraceUntil = syncWallTime + 0.35
        }
        ensureDisplayLink()
        updateDisplayLinkPauseState()
        if shouldRedraw || genChanged {
            lastGeneration = telemetry?.sliceGeneration ?? 0
            needsDisplay = true
        }
    }

    private func ensureDisplayLink() {
        guard window != nil, displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func updateDisplayLinkPauseState() {
        let now = CACurrentMediaTime()
        let active = isPlaying || now < idleGraceUntil
        displayLink?.isPaused = !active
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let telemetry, telemetry.sliceGeneration != lastGeneration {
            lastGeneration = telemetry.sliceGeneration
            if isPlaying {
                idleGraceUntil = now + 0.35
            }
        }
        needsDisplay = true
        updateDisplayLinkPauseState()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let width = bounds.width
        let height = bounds.height
        guard width > 2, height > 2 else { return }

        let midY = height * 0.5
        let now = CACurrentMediaTime()

        // Beat-grid horizon & optional expanded quarter-guides.
        if expandedMode {
            ctx.setStrokeColor(guideCGColor)
            ctx.setLineWidth(0.75)
            for factor in [CGFloat(0.25), CGFloat(0.75)] {
                let y = height * factor
                ctx.move(to: CGPoint(x: 0, y: y))
                ctx.addLine(to: CGPoint(x: width, y: y))
            }
            ctx.strokePath()
        }

        ctx.setStrokeColor(horizonCGColor)
        ctx.setLineWidth(0.75)
        ctx.move(to: CGPoint(x: 0, y: midY))
        ctx.addLine(to: CGPoint(x: width, y: midY))
        ctx.strokePath()

        let effectiveDuration = max(duration, overview?.duration ?? 0)
        let interpolatedTime: Double
        if isPlaying && effectiveDuration > 0 {
            interpolatedTime = min(effectiveDuration, max(0, currentTime + min(now - syncWallTime, 0.25)))
        } else {
            interpolatedTime = currentTime
        }
        let progress = effectiveDuration > 0 ? min(max(interpolatedTime / effectiveDuration, 0), 1) : 0

        let (slices, subPixelShift) = displayedSlicesAndSubPixelShift(progress: progress, width: width, now: now)
        if !slices.isEmpty {
            let count = slices.count
            let columnWidth = width / CGFloat(count)
            let barWidth = max(columnWidth * (expandedMode ? 0.72 : 0.68), 1.0)
            let coreWidth = max(barWidth * 0.46, 0.8)

            for index in 0..<count {
                let prev = slices[max(0, index - 1)]
                let curr = slices[index]
                let next = slices[min(count - 1, index + 1)]

                let low = CGFloat(min(max(0.2 * prev.low + 0.6 * curr.low + 0.2 * next.low, 0), 1))
                let mid = CGFloat(min(max(0.2 * prev.mid + 0.6 * curr.mid + 0.2 * next.mid, 0), 1))
                let high = CGFloat(min(max(0.2 * prev.high + 0.6 * curr.high + 0.2 * next.high, 0), 1))

                let x = CGFloat(index) * columnWidth + (columnWidth - barWidth) * 0.5 - subPixelShift
                if x + barWidth < 0 || x > width { continue }

                let lowH = low * height * 0.48
                if lowH > 0.4 {
                    fillRoundedBar(ctx: ctx, x: x, width: barWidth, midY: midY, halfH: lowH, color: lowCGColor)
                }

                let midH = mid * height * 0.40
                if midH > 0.4 {
                    fillRoundedBar(ctx: ctx, x: x, width: barWidth, midY: midY, halfH: midH, color: midCGColor)
                }

                let highH = high * height * 0.27
                if highH > 0.4 {
                    let coreX = x + (barWidth - coreWidth) * 0.5
                    let color = high > 0.68 ? transientCGColor : highCGColor
                    fillRoundedBar(ctx: ctx, x: coreX, width: coreWidth, midY: midY, halfH: highH, color: color)
                }
            }
        }

        // Razor-sharp glowing laser playhead.
        let playheadX = (overview != nil) ? width * 0.5 : width * CGFloat(progress)
        ctx.setStrokeColor(laserGlowCGColor)
        ctx.setLineWidth(4.0)
        ctx.move(to: CGPoint(x: playheadX, y: 1))
        ctx.addLine(to: CGPoint(x: playheadX, y: height - 1))
        ctx.strokePath()

        ctx.setStrokeColor(laserCoreCGColor)
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: playheadX, y: 1))
        ctx.addLine(to: CGPoint(x: playheadX, y: height - 1))
        ctx.strokePath()
    }

    private func fillRoundedBar(
        ctx: CGContext,
        x: CGFloat,
        width: CGFloat,
        midY: CGFloat,
        halfH: CGFloat,
        color: CGColor
    ) {
        let rect = CGRect(x: x, y: midY - halfH, width: width, height: halfH * 2)
        let radius = min(rect.width * 0.5, rect.height * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private func displayedSlicesAndSubPixelShift(
        progress: Double,
        width: CGFloat,
        now: CFTimeInterval
    ) -> ([WaveformSlice], CGFloat) {
        if let overview, !overview.slices.isEmpty {
            let total = overview.slices.count
            let targetWindow = expandedMode ? max(240, total / 6) : max(240, total / 8)
            let windowCount = min(total, targetWindow)
            let exactCenter = progress * Double(total)
            let center = Int(exactCenter)
            let frac = CGFloat(exactCenter - Double(center))
            let start = min(max(center - windowCount / 2, 0), max(total - windowCount, 0))
            let sliceSlice = Array(overview.slices[start..<min(start + windowCount, total)])
            let colW = sliceSlice.isEmpty ? 0 : width / CGFloat(sliceSlice.count)
            let shift = (start > 0 && start + windowCount < total) ? frac * colW : 0
            return (sliceSlice, shift)
        }

        let liveSlices: [WaveformSlice]
        if let telemetry {
            liveSlices = telemetry.copyRecentSlices(for: deck, count: 240)
        } else {
            liveSlices = Array(fallbackHistory.suffix(240))
        }

        guard !liveSlices.isEmpty else { return ([], 0) }
        let colW = width / CGFloat(liveSlices.count)
        let subPixel: CGFloat
        if isPlaying, let telemetry {
            let dt = max(0, min(now - telemetry.lastSliceTimestamp, 1.0 / 60.0))
            subPixel = CGFloat(dt * 60.0) * colW
        } else {
            subPixel = 0
        }
        return (liveSlices, subPixel)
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
