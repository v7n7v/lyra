import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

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
    public var learnedOverviewA: [WaveformSlice]?
    public var learnedOverviewB: [WaveformSlice]?
    /// The user's mix points per deck (M7), drawn as static IN / OUT ticks on the overview.
    public var songRangeA: SongRange?
    public var songRangeB: SongRange?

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
        telemetry: TelemetryStore? = nil,
        learnedOverviewA: [WaveformSlice]? = nil,
        learnedOverviewB: [WaveformSlice]? = nil,
        songRangeA: SongRange? = nil,
        songRangeB: SongRange? = nil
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
        self.learnedOverviewA = learnedOverviewA
        self.learnedOverviewB = learnedOverviewB
        self.songRangeA = songRangeA
        self.songRangeB = songRangeB
    }

    public var body: some View {
        VStack(spacing: expandedMode ? 6 : 4) {
            DeckWaveformLane(
                deck: .a,
                deckLabel: "DECK A",
                name: deckAName,
                history: historyA,
                overview: localOverviewA,
                learnedOverview: learnedOverviewA,
                currentTime: currentTimeA,
                duration: durationA,
                isPlaying: isPlayingA,
                hotCues: hotCuesA,
                songRange: songRangeA,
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
                learnedOverview: learnedOverviewB,
                currentTime: currentTimeB,
                duration: durationB,
                isPlaying: isPlayingB,
                hotCues: hotCuesB,
                songRange: songRangeB,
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
        .hardwarePanel(tint: nil, cornerRadius: 22)
        .tutorialAnchor(.waveformStage)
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
    var learnedOverview: [WaveformSlice]?
    var currentTime: Double
    var duration: Double
    var isPlaying: Bool
    var hotCues: [Int: HotCue]
    var songRange: SongRange? = nil
    var isTapActive: Bool
    var lowColor: Color
    var midColor: Color
    var emphasis: Double
    var expandedMode: Bool
    var telemetry: TelemetryStore?
    var onSeek: (Double) -> Void

    private var isLocal: Bool { overview != nil }
    private var hasLearnedWaveform: Bool {
        guard let learnedOverview else { return false }
        return learnedOverview.contains { $0.peak > 0.001 || $0.low > 0.001 || $0.mid > 0.001 || $0.high > 0.001 }
    }
    private var effectiveDuration: Double {
        let liveDur = telemetry?.playhead(for: deck).duration ?? 0
        return max(duration, max(overview?.duration ?? 0, liveDur))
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
                .fill(isPlaying ? StudioPalette.ledGreen : midColor.opacity(0.65))
                .frame(width: 6, height: 6)
                .shadow(color: isPlaying ? StudioPalette.ledGreen.opacity(0.85) : .clear, radius: 3)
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
                    .foregroundStyle(StudioPalette.ledGreen)
            }
            Text(isLocal ? "HI-RES" : (hasLearnedWaveform ? "LEARNED" : "STREAM"))
                .font(.system(size: 8.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.84))
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(Color.black.opacity(0.45), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            DeckLaneTimeReadout(
                deck: deck,
                telemetry: telemetry,
                fallbackTime: currentTime,
                fallbackDuration: effectiveDuration,
                isPlaying: isPlaying,
                accent: midColor
            )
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
            let activeOverviewSlices = overview?.slices ?? (hasLearnedWaveform ? learnedOverview : nil)
            ZStack(alignment: .leading) {
                SmoothScrubberRepresentable(
                    deck: deck,
                    telemetry: telemetry,
                    overviewSlices: activeOverviewSlices,
                    fallbackTime: currentTime,
                    fallbackDuration: effectiveDuration,
                    isPlaying: isPlaying
                )
                ForEach(hotCues.values.sorted(by: { $0.slot < $1.slot })) { cue in
                    if effectiveDuration > 0 {
                        HotCuePin(cue: cue)
                            .position(x: width * CGFloat(min(max(cue.positionSeconds / effectiveDuration, 0), 1)), y: 5.5)
                    }
                }
                if let mixIn = songRange?.mixInSeconds,
                   let f = DeckControlMath.fraction(ofSeconds: mixIn, duration: effectiveDuration) {
                    MixPointTick(label: "IN", color: midColor, x: width * CGFloat(f), height: proxy.size.height, labelOnRight: true)
                }
                if let mixOut = songRange?.mixOutSeconds,
                   let f = DeckControlMath.fraction(ofSeconds: mixOut, duration: effectiveDuration) {
                    MixPointTick(label: "OUT", color: midColor, x: width * CGFloat(f), height: proxy.size.height, labelOnRight: false)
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
                        let dur = effectiveDuration
                        guard dur > 0, width > 0 else { return }
                        onSeek(Double(min(max(gesture.location.x / width, 0), 1)) * dur)
                    }
            )
        }
    }
}

@MainActor
private struct DeckLaneTimeReadout: View {
    var deck: DeckID
    var telemetry: TelemetryStore?
    var fallbackTime: Double
    var fallbackDuration: Double
    var isPlaying: Bool
    var accent: Color

    var body: some View {
        if isPlaying {
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                timeRow
            }
        } else {
            timeRow
        }
    }

    private var timeRow: some View {
        let live = telemetry?.playhead(for: deck)
        let cur = (live != nil && (live!.currentTime > 0 || live!.duration > 0)) ? live!.currentTime : fallbackTime
        let dur = max(fallbackDuration, live?.duration ?? 0)
        return HStack(spacing: 3) {
            Text(Self.format(cur))
                .foregroundStyle(.white.opacity(0.88))
            Text("/")
                .foregroundStyle(.white.opacity(0.35))
            Text(Self.format(dur))
                .foregroundStyle(.white.opacity(0.55))
            Text("-\(Self.format(max(dur - cur, 0)))")
                .fontWeight(.semibold)
                .foregroundStyle(accent)
                .padding(.leading, 4)
        }
        .font(.system(size: 11, weight: .medium, design: .monospaced))
    }

    private static func format(_ seconds: Double) -> String {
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

/// GPU-composited scrolling waveform.
///
/// Nothing is redrawn per frame. Bars are rasterized once into layer bitmaps and
/// the display link only moves `stripContainer` (and, in live mode, the
/// playhead), so each frame is a single cheap transform the compositor applies
/// to cached textures — the same approach that makes Mixxx/Serato waveforms smooth.
/// - Local tracks: the full overview is rendered once into one strip.
/// - Live streams: slices land in small 8-slice tiles; only the newest tile is
///   re-rasterized when telemetry pushes a slice (~60 Hz, ~1 KB of drawing).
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
    private var lastObservedLiveTime: Double = 0
    private var lastObservedLiveWall: CFTimeInterval = CACurrentMediaTime()
    private var idleGraceUntil: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    // Layer tree
    private let horizonLayer = CALayer()
    private let guideLayers = [CALayer(), CALayer()]
    private let stripContainer = CALayer()
    private let overviewStrip = CALayer()
    private let playheadGlow = CALayer()
    private let playheadCore = CALayer()

    // Overview cache
    private var overviewKey = ""
    private var overviewStripWidth: CGFloat = 0

    // Live tile cache (indices are "shifted" slice indices: s = generation + ring index)
    private static let liveWindow = 240
    private static let tileSlices = 8
    private var liveTiles: [Int: CALayer] = [:]
    private var tilePool: [CALayer] = []
    private var liveBase: Int = 0
    private var liveColumnWidth: CGFloat = 0
    private var renderedGeneration: UInt64?
    private var liveLayoutKey = ""

    // Hardware RGB palette (#1D6BFF, #10E0A0, #FFB84D, white transients).
    private let lowCGColor = NSColor(srgbRed: 0.114, green: 0.420, blue: 1.0, alpha: 0.88).cgColor
    private let midCGColor = NSColor(srgbRed: 0.063, green: 0.878, blue: 0.627, alpha: 0.90).cgColor
    private let highCGColor = NSColor(srgbRed: 1.0, green: 0.722, blue: 0.302, alpha: 0.92).cgColor
    private let transientCGColor = NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.90).cgColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.masksToBounds = true

        horizonLayer.backgroundColor = NSColor(white: 1.0, alpha: 0.12).cgColor
        root.addSublayer(horizonLayer)
        for guide in guideLayers {
            guide.backgroundColor = NSColor(white: 1.0, alpha: 0.05).cgColor
            guide.isHidden = true
            root.addSublayer(guide)
        }

        stripContainer.anchorPoint = .zero
        root.addSublayer(stripContainer)
        overviewStrip.anchorPoint = .zero
        overviewStrip.contentsGravity = .resize
        stripContainer.addSublayer(overviewStrip)

        playheadGlow.backgroundColor = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.28, alpha: 0.42).cgColor
        playheadGlow.cornerRadius = 2
        playheadCore.backgroundColor = NSColor(white: 1.0, alpha: 0.96).cgColor
        root.addSublayer(playheadGlow)
        root.addSublayer(playheadCore)

        disableImplicitAnimations(on: [horizonLayer, stripContainer, overviewStrip, playheadGlow, playheadCore] + guideLayers)
    }

    private func disableImplicitAnimations(on layers: [CALayer]) {
        let none: [String: CAAction] = [
            "position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "contents": NSNull(),
            "hidden": NSNull(), "transform": NSNull(), "opacity": NSNull(), "sublayers": NSNull()
        ]
        for l in layers { l.actions = none }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        } else {
            ensureDisplayLink()
            rebuildIfNeeded(force: true)
            updateFrame()
            updateDisplayLinkPauseState()
        }
    }

    override func layout() {
        super.layout()
        rebuildIfNeeded(force: false)
        updateFrame()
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
        self.deck = deck
        self.telemetry = telemetry
        self.fallbackHistory = fallbackHistory
        self.overview = overview
        self.currentTime = currentTime
        self.duration = duration
        self.isPlaying = isPlaying
        self.expandedMode = expandedMode
        self.syncWallTime = CACurrentMediaTime()

        if isPlaying || (telemetry?.sliceGeneration ?? 0) != renderedGeneration {
            idleGraceUntil = syncWallTime + 0.35
        }
        ensureDisplayLink()
        rebuildIfNeeded(force: false)
        updateFrame()
        updateDisplayLinkPauseState()
    }

    private func ensureDisplayLink() {
        guard window != nil, displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func updateDisplayLinkPauseState() {
        let active = isPlaying || CACurrentMediaTime() < idleGraceUntil
        displayLink?.isPaused = !active
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        if let telemetry, telemetry.sliceGeneration != renderedGeneration, isPlaying {
            idleGraceUntil = CACurrentMediaTime() + 0.35
        }
        updateFrame()
        updateDisplayLinkPauseState()
    }

    private var hasOverview: Bool { !(overview?.slices.isEmpty ?? true) }

    private var scale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0 }

    // MARK: Static geometry + cached rasters

    private func rebuildIfNeeded(force: Bool) {
        let w = bounds.width
        let h = bounds.height
        guard w > 2, h > 2 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        horizonLayer.frame = CGRect(x: 0, y: (h - 0.75) * 0.5, width: w, height: 0.75)
        for (i, factor) in [CGFloat(0.25), CGFloat(0.75)].enumerated() {
            guideLayers[i].frame = CGRect(x: 0, y: h * factor, width: w, height: 0.75)
            guideLayers[i].isHidden = !expandedMode
        }
        playheadGlow.bounds = CGRect(x: 0, y: 0, width: 4, height: h - 2)
        playheadCore.bounds = CGRect(x: 0, y: 0, width: 1.5, height: h - 2)
        stripContainer.bounds = CGRect(x: 0, y: 0, width: 1, height: h)

        if hasOverview, let overview {
            clearLiveTiles()
            let total = overview.slices.count
            let windowCount = min(total, expandedMode ? max(240, total / 6) : max(240, total / 8))
            let colW = w / CGFloat(max(1, windowCount))
            let key = "\(overview.path)|\(total)|\(overview.duration)|\(Int(w))x\(Int(h))|\(expandedMode)|\(scale)"
            if force || key != overviewKey {
                overviewKey = key
                overviewStripWidth = colW * CGFloat(total)
                overviewStrip.isHidden = false
                overviewStrip.frame = CGRect(x: 0, y: 0, width: overviewStripWidth, height: h)
                overviewStrip.contents = rasterize(slices: overview.slices, columnWidth: colW, height: h, smooth: true)
            }
        } else if telemetry == nil {
            clearLiveTiles()
            let slices = Array(fallbackHistory.suffix(Self.liveWindow))
            let colW = w / CGFloat(max(1, slices.count))
            let key = "fallback|\(slices.count)|\(Int(w))x\(Int(h))"
            if force || key != overviewKey {
                overviewKey = key
                overviewStripWidth = w
                overviewStrip.isHidden = false
                overviewStrip.frame = CGRect(x: 0, y: 0, width: w, height: h)
                overviewStrip.contents = slices.isEmpty ? nil : rasterize(slices: slices, columnWidth: colW, height: h, smooth: true)
            }
        } else {
            if !overviewKey.isEmpty {
                overviewKey = ""
                overviewStrip.contents = nil
                overviewStrip.isHidden = true
            }
            let layoutKey = "\(Int(w))x\(Int(h))|\(expandedMode)|\(scale)"
            if force || layoutKey != liveLayoutKey {
                liveLayoutKey = layoutKey
                liveColumnWidth = w / CGFloat(Self.liveWindow)
                clearLiveTiles()
                renderedGeneration = nil
            }
        }

        CATransaction.commit()
    }

    private func clearLiveTiles() {
        for (_, tile) in liveTiles {
            tile.removeFromSuperlayer()
            tile.contents = nil
            tilePool.append(tile)
        }
        liveTiles.removeAll()
    }

    // MARK: Per-frame update (transform only)

    private func updateFrame() {
        let w = bounds.width
        let h = bounds.height
        guard w > 2, h > 2 else { return }
        let now = CACurrentMediaTime()
        let (time, dur) = resolveLivePlayhead(now: now)
        let progress = dur > 0 ? min(max(time / dur, 0), 1) : 0

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let playheadX: CGFloat
        if hasOverview {
            // Fixed centre playhead; the whole track strip glides underneath.
            stripContainer.position = CGPoint(x: (w * 0.5 - CGFloat(progress) * overviewStripWidth), y: 0)
            playheadX = w * 0.5
        } else if let telemetry {
            updateLiveTiles(telemetry: telemetry, height: h)
            let generation = Int(truncatingIfNeeded: telemetry.sliceGeneration)
            let subPixel: CGFloat
            if isPlaying {
                let dt = max(0, min(now - telemetry.lastSliceTimestamp, 1.0 / 60.0))
                subPixel = CGFloat(dt * 60.0) * liveColumnWidth
            } else {
                subPixel = 0
            }
            let newestEnd = CGFloat(generation + Self.liveWindow - liveBase) * liveColumnWidth
            stripContainer.position = CGPoint(x: (w - newestEnd - subPixel), y: 0)
            playheadX = w * CGFloat(progress)
        } else {
            stripContainer.position = .zero
            playheadX = w * CGFloat(progress)
        }

        let midY = h * 0.5
        playheadGlow.position = CGPoint(x: playheadX, y: midY)
        playheadCore.position = CGPoint(x: playheadX, y: midY)
        CATransaction.commit()
    }

    private func updateLiveTiles(telemetry: TelemetryStore, height h: CGFloat) {
        let generation = telemetry.sliceGeneration
        guard generation != renderedGeneration, liveColumnWidth > 0 else { return }
        let g = Int(truncatingIfNeeded: generation)
        let ring = telemetry.copyRecentSlices(for: deck, count: Self.liveWindow)
        let ringStart = g + Self.liveWindow - ring.count   // shifted index of ring[0]
        let visibleStart = g
        let visibleEnd = g + Self.liveWindow                // exclusive

        // Keep container coordinates small for float precision in the render server.
        if visibleEnd - liveBase > 20_000 || visibleStart < liveBase {
            liveBase = (visibleStart / Self.tileSlices) * Self.tileSlices - Self.tileSlices
            for (k, tile) in liveTiles {
                tile.frame.origin.x = CGFloat(k * Self.tileSlices - liveBase) * liveColumnWidth
            }
        }

        // Retire tiles that scrolled out of view.
        let firstTile = Int((Double(visibleStart) / Double(Self.tileSlices)).rounded(.down))
        let lastTile = Int((Double(visibleEnd - 1) / Double(Self.tileSlices)).rounded(.down))
        for (k, tile) in liveTiles where k < firstTile - 1 {
            tile.removeFromSuperlayer()
            tile.contents = nil
            tilePool.append(tile)
            liveTiles[k] = nil
        }

        // Re-rasterize only tiles touched by new slices (plus the previous newest
        // slice, whose smoothing depends on its new right neighbour).
        let dirtyFrom: Int
        if let previous = renderedGeneration, generation > previous, generation - previous < UInt64(Self.liveWindow) {
            dirtyFrom = Int(truncatingIfNeeded: previous) + Self.liveWindow - 1
        } else {
            dirtyFrom = visibleStart
        }
        let dirtyFirstTile = max(firstTile, Int((Double(dirtyFrom) / Double(Self.tileSlices)).rounded(.down)))

        func slice(at s: Int) -> WaveformSlice {
            let i = s - ringStart
            return (i >= 0 && i < ring.count) ? ring[i] : WaveformSlice()
        }

        for k in firstTile...lastTile {
            let existing = liveTiles[k]
            guard existing == nil || k >= dirtyFirstTile else { continue }
            let tile = existing ?? dequeueTile()
            let s0 = k * Self.tileSlices
            var tileSlicesData: [WaveformSlice] = []
            tileSlicesData.reserveCapacity(Self.tileSlices + 2)
            for s in (s0 - 1)...(s0 + Self.tileSlices) { tileSlicesData.append(slice(at: s)) }
            tile.frame = CGRect(
                x: CGFloat(s0 - liveBase) * liveColumnWidth,
                y: 0,
                width: CGFloat(Self.tileSlices) * liveColumnWidth,
                height: h
            )
            tile.contents = rasterize(slices: tileSlicesData, columnWidth: liveColumnWidth, height: h, smooth: true, paddedEdges: true)
            if existing == nil {
                stripContainer.addSublayer(tile)
                liveTiles[k] = tile
            }
        }
        renderedGeneration = generation
    }

    private func dequeueTile() -> CALayer {
        if let tile = tilePool.popLast() { return tile }
        let tile = CALayer()
        tile.contentsGravity = .resize
        disableImplicitAnimations(on: [tile])
        return tile
    }

    // MARK: Rasterization

    /// Rasterizes bars for `slices`. With `paddedEdges`, the first and last
    /// slices are context only (used for smoothing) and are not drawn.
    private func rasterize(
        slices: [WaveformSlice],
        columnWidth colW: CGFloat,
        height h: CGFloat,
        smooth: Bool,
        paddedEdges: Bool = false
    ) -> CGImage? {
        let drawn = paddedEdges ? max(0, slices.count - 2) : slices.count
        guard drawn > 0, colW > 0 else { return nil }
        let widthPts = CGFloat(drawn) * colW
        var s = scale
        if widthPts * s > 16_000 { s = max(1, 16_000 / widthPts) }
        let pw = Int((widthPts * s).rounded(.up))
        let ph = Int((h * s).rounded(.up))
        guard pw > 0, ph > 0, let ctx = CGContext(
            data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.scaleBy(x: s, y: s)

        let midY = h * 0.5
        let barWidth = max(colW * (expandedMode ? 0.72 : 0.68), 1.0)
        let coreWidth = max(barWidth * 0.46, 0.8)
        let offset = paddedEdges ? 1 : 0

        for column in 0..<drawn {
            let index = column + offset
            let curr = slices[index]
            let prev = smooth ? slices[max(0, index - 1)] : curr
            let next = smooth ? slices[min(slices.count - 1, index + 1)] : curr
            let low = CGFloat(min(max(0.2 * prev.low + 0.6 * curr.low + 0.2 * next.low, 0), 1))
            let mid = CGFloat(min(max(0.2 * prev.mid + 0.6 * curr.mid + 0.2 * next.mid, 0), 1))
            let high = CGFloat(min(max(0.2 * prev.high + 0.6 * curr.high + 0.2 * next.high, 0), 1))
            let x = CGFloat(column) * colW + (colW - barWidth) * 0.5

            let lowH = low * h * 0.48
            if lowH > 0.4 { fillBar(ctx, x: x, width: barWidth, midY: midY, halfH: lowH, color: lowCGColor) }
            let midH = mid * h * 0.40
            if midH > 0.4 { fillBar(ctx, x: x, width: barWidth, midY: midY, halfH: midH, color: midCGColor) }
            let highH = high * h * 0.27
            if highH > 0.4 {
                fillBar(ctx, x: x + (barWidth - coreWidth) * 0.5, width: coreWidth, midY: midY, halfH: highH,
                        color: high > 0.68 ? transientCGColor : highCGColor)
            }
        }
        return ctx.makeImage()
    }

    private func fillBar(_ ctx: CGContext, x: CGFloat, width: CGFloat, midY: CGFloat, halfH: CGFloat, color: CGColor) {
        let rect = CGRect(x: x, y: midY - halfH, width: width, height: halfH * 2)
        let radius = min(rect.width * 0.5, rect.height * 0.5)
        ctx.setFillColor(color)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
    }

    private func resolveLivePlayhead(now: CFTimeInterval) -> (Double, Double) {
        let rate = telemetry?.playbackRate(for: deck) ?? 1.0
        if let telemetry {
            let live = telemetry.playhead(for: deck)
            let effDur = max(duration, max(overview?.duration ?? 0, live.duration))
            if live.currentTime > 0 || live.duration > 0 {
                if abs(live.currentTime - lastObservedLiveTime) > 0.0005 {
                    lastObservedLiveTime = live.currentTime
                    lastObservedLiveWall = now
                }
                if isPlaying && effDur > 0 {
                    let dt = min(max(0, now - lastObservedLiveWall), 0.25) * rate
                    return (min(effDur, max(0, live.currentTime + dt)), effDur)
                }
                return (live.currentTime, effDur)
            }
        }
        let effDur = max(duration, overview?.duration ?? 0)
        if isPlaying && effDur > 0 {
            let dt = min(max(0, now - syncWallTime), 0.25) * rate
            return (min(effDur, max(0, currentTime + dt)), effDur)
        }
        return (currentTime, effDur)
    }
}

// MARK: - Native 120fps Learned/Overview RGB Scrubber

@MainActor
private struct SmoothScrubberRepresentable: NSViewRepresentable {
    var deck: DeckID
    var telemetry: TelemetryStore?
    var overviewSlices: [WaveformSlice]?
    var fallbackTime: Double
    var fallbackDuration: Double
    var isPlaying: Bool

    func makeNSView(context: Context) -> SmoothScrubberNSView {
        let view = SmoothScrubberNSView()
        view.configure(
            deck: deck,
            telemetry: telemetry,
            overviewSlices: overviewSlices,
            fallbackTime: fallbackTime,
            fallbackDuration: fallbackDuration,
            isPlaying: isPlaying
        )
        return view
    }

    func updateNSView(_ nsView: SmoothScrubberNSView, context: Context) {
        nsView.configure(
            deck: deck,
            telemetry: telemetry,
            overviewSlices: overviewSlices,
            fallbackTime: fallbackTime,
            fallbackDuration: fallbackDuration,
            isPlaying: isPlaying
        )
    }
}

/// GPU-composited track overview scrubber: the overview bitmap is drawn only
/// when its slices or size change; playback progress just resizes a tint layer
/// and moves the playhead (30 Hz is visually continuous at overview scale).
@MainActor
private final class SmoothScrubberNSView: NSView {
    private var deck: DeckID = .a
    private weak var telemetry: TelemetryStore?
    private var overviewSlices: [WaveformSlice]?
    private var fallbackTime: Double = 0
    private var fallbackDuration: Double = 0
    private var isPlaying: Bool = false
    private var displayLink: CADisplayLink?

    private let backgroundLayer = CALayer()
    private let overviewLayer = CALayer()
    private let playedLayer = CALayer()
    private let playheadLayer = CALayer()
    private var renderedKey = ""

    private let lowColor = NSColor(srgbRed: 0.114, green: 0.420, blue: 1.0, alpha: 0.78).cgColor
    private let midColor = NSColor(srgbRed: 0.063, green: 0.878, blue: 0.627, alpha: 0.86).cgColor
    private let highColor = NSColor(srgbRed: 1.0, green: 0.722, blue: 0.302, alpha: 0.88).cgColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        backgroundLayer.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        overviewLayer.contentsGravity = .resize
        playedLayer.backgroundColor = NSColor(srgbRed: 0.12, green: 0.65, blue: 1.0, alpha: 0.22).cgColor
        playedLayer.anchorPoint = .zero
        playheadLayer.backgroundColor = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.28, alpha: 1.0).cgColor
        playheadLayer.anchorPoint = CGPoint(x: 0, y: 0)
        for l in [backgroundLayer, overviewLayer, playedLayer, playheadLayer] {
            l.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "contents": NSNull()]
            root.addSublayer(l)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        } else {
            ensureDisplayLink()
            displayLink?.isPaused = !isPlaying
            rebuildIfNeeded()
            updateProgress()
        }
    }

    override func layout() {
        super.layout()
        rebuildIfNeeded()
        updateProgress()
    }

    isolated deinit {
        displayLink?.invalidate()
        displayLink = nil
    }

    func configure(
        deck: DeckID,
        telemetry: TelemetryStore?,
        overviewSlices: [WaveformSlice]?,
        fallbackTime: Double,
        fallbackDuration: Double,
        isPlaying: Bool
    ) {
        self.deck = deck
        self.telemetry = telemetry
        self.overviewSlices = overviewSlices
        self.fallbackTime = fallbackTime
        self.fallbackDuration = fallbackDuration
        self.isPlaying = isPlaying
        ensureDisplayLink()
        displayLink?.isPaused = !isPlaying
        rebuildIfNeeded()
        updateProgress()
    }

    private func ensureDisplayLink() {
        guard window != nil, displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func onTick(_ link: CADisplayLink) {
        updateProgress()
    }

    private func rebuildIfNeeded() {
        let w = bounds.width
        let h = bounds.height
        guard w > 2, h > 2 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let slices = overviewSlices ?? []
        var checksum = 0.0
        for (i, s) in slices.enumerated() { checksum += Double(s.peak + s.low * 2 + s.mid * 3 + s.high * 5) * Double(i % 97 + 1) }
        let key = "\(Int(w))x\(Int(h))|\(scale)|\(slices.count)|\(checksum)"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundLayer.frame = bounds
        overviewLayer.frame = bounds
        playheadLayer.bounds = CGRect(x: 0, y: 0, width: 2, height: h)
        if key != renderedKey {
            renderedKey = key
            overviewLayer.contents = slices.isEmpty ? nil : rasterize(slices: slices, width: w, height: h, scale: scale)
        }
        CATransaction.commit()
    }

    private func rasterize(slices: [WaveformSlice], width w: CGFloat, height h: CGFloat, scale: CGFloat) -> CGImage? {
        let pw = Int((w * scale).rounded(.up)), ph = Int((h * scale).rounded(.up))
        guard pw > 0, ph > 0, let ctx = CGContext(
            data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        let barWidth: CGFloat = 2
        let count = max(Int(w / (barWidth + 1)), 1)
        let midY = h * 0.5
        for bucket in 0..<count {
            let start = bucket * slices.count / count
            let end = max(start + 1, (bucket + 1) * slices.count / count)
            let slice = slices[start..<min(end, slices.count)].max(by: { $0.peak < $1.peak }) ?? WaveformSlice()
            let x = CGFloat(bucket) * (barWidth + 1)
            let lowH = CGFloat(min(max(slice.low, 0), 1)) * h * 0.48
            let midH = CGFloat(min(max(slice.mid, 0), 1)) * h * 0.40
            let highH = CGFloat(min(max(slice.high, 0), 1)) * h * 0.28
            if lowH > 0.3 { ctx.setFillColor(lowColor); ctx.fill(CGRect(x: x, y: midY - lowH, width: barWidth, height: lowH * 2)) }
            if midH > 0.3 { ctx.setFillColor(midColor); ctx.fill(CGRect(x: x, y: midY - midH, width: barWidth, height: midH * 2)) }
            if highH > 0.3 {
                ctx.setFillColor(highColor)
                ctx.fill(CGRect(x: x + 0.5, y: midY - highH, width: max(barWidth * 0.5, 0.75), height: highH * 2))
            }
        }
        return ctx.makeImage()
    }

    private func updateProgress() {
        let w = bounds.width
        let h = bounds.height
        guard w > 2, h > 2 else { return }
        let live = telemetry?.playhead(for: deck)
        let cur = (live != nil && (live!.currentTime > 0 || live!.duration > 0)) ? live!.currentTime : fallbackTime
        let dur = max(fallbackDuration, live?.duration ?? 0)
        let progress = dur > 0 ? min(max(cur / dur, 0), 1) : 0
        let playedW = w * CGFloat(progress)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playedLayer.frame = CGRect(x: 0, y: 0, width: playedW, height: h)
        playheadLayer.position = CGPoint(x: max(0, min(w - 2, playedW)), y: 0)
        CATransaction.commit()
    }
}

/// A static mix-in / mix-out tick on the overview scrubber (M7): a thin line in the deck colour with a tiny
/// legend at the bottom edge. It never redraws per frame: it only moves when the points are edited.
private struct MixPointTick: View {
    var label: String
    var color: Color
    var x: CGFloat
    var height: CGFloat
    var labelOnRight: Bool

    var body: some View {
        ZStack {
            Rectangle()
                .fill(color)
                .frame(width: 1.5, height: height)
                .shadow(color: color.opacity(0.7), radius: 1.5)
                .position(x: x, y: height / 2)
            Text(label)
                .font(.system(size: 5, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .fixedSize()
                .padding(.horizontal, 2)
                .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 1.5, style: .continuous))
                .position(x: labelOnRight ? x + 7 : x - 9, y: height - 4)
        }
        .allowsHitTesting(false)
        .accessibilityLabel(label == "IN" ? "Mix-in point" : "Mix-out point")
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
