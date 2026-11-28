import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E4 (wave 1). The scrolling lane renderer (layer strip, cached rasters, display-link transform). See docs/plans/overhaul-ownership.md.

// MARK: - Native 120fps Sub-Pixel Smooth NSView + displayLink Waveform Renderer

@MainActor
struct SmoothWaveformRepresentable: NSViewRepresentable {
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
final class SmoothWaveformNSView: NSView {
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
