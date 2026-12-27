import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E4 (wave 1); U4 owns it in wave 2. The tile-based lane renderer (waveform plan §4):
// background-rasterized 512 px tiles as CALayer contents, only the strip's layer position moves per frame (render
// server), a played-part overlay whose edge follows the playhead, mip-level zoom with the old tiles kept, scaled,
// until the new ones arrive.
// FROZEN: `WaveformTileLane(deck:data:style:tint:visibleSeconds:telemetry:playedDimming:)` and
// `WaveformTileLaneNSView.update(data:style:tint:visibleSeconds:playedDimming:)`. U4 composes lanes, markings and
// overviews around it. The lane draws the waveform and the played-part dimming only: the playhead line, beat and bar
// lines, cues, the mix window and the labels are U4's layers on top.
//
// Streams: silent columns mean "not learned yet". With `setUnknownPlaceholder(true)` the tiles draw a quiet centre line
// there, and until the strip has an image (no waveform known at all, or the first tiles still rasterizing) one lane-level
// line of the same look stands in, so the lane is never a blank black area.
//
// Light rule: nothing here glows. The dimming is one black layer at (1 - playedDimming) opacity over the played part
// (left of the playhead); the waveform itself is never redrawn when the playhead passes.

@MainActor
struct WaveformTileLane: NSViewRepresentable {
    var deck: DeckID
    var data: WaveformData?
    var style: WaveformStyle
    /// The Simple style's colour (the deck colour).
    var tint: WaveformRGB
    /// Seconds across the lane width (from the zoom and the deck's tempo).
    var visibleSeconds: Double
    /// The playhead is read from telemetry on the display link, never through SwiftUI.
    var telemetry: TelemetryStore?
    /// Brightness of the played part (left of the playhead), 0.4 = dimmed to 40 %.
    var playedDimming: Double = 0.4
    /// The deck's play state when the caller knows it (nil: inferred from how the playhead moves). Additive.
    var isPlaying: Bool? = nil
    /// The playhead time to use when there is no telemetry (previews). Additive.
    var fallbackTime: Double = 0
    /// Where the playhead sits across the lane, 0.5 = the middle. Additive.
    var playheadFraction: Double = 0.5

    func makeNSView(context: Context) -> WaveformTileLaneNSView {
        let view = WaveformTileLaneNSView(deck: deck, telemetry: telemetry)
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: WaveformTileLaneNSView, context: Context) {
        nsView.telemetry = telemetry
        apply(to: nsView)
    }

    private func apply(to view: WaveformTileLaneNSView) {
        view.setPlayback(isPlaying: isPlaying, fallbackTime: fallbackTime, playheadFraction: playheadFraction)
        view.update(data: data, style: style, tint: tint, visibleSeconds: visibleSeconds, playedDimming: playedDimming)
    }
}

@MainActor
final class WaveformTileLaneNSView: NSView {
    let deck: DeckID
    weak var telemetry: TelemetryStore?
    /// U4: called at the end of every frame with the playhead time the strip was just moved to, so the stage's marking
    /// layers (beat lines, cues, the mix window) move in the same display-link turn as the waveform.
    var onFrame: ((_ time: Double, _ isMoving: Bool) -> Void)?

    private let strip = WaveformTileStrip()
    private let playedOverlay = CALayer()
    private let placeholderLine = CALayer()
    private var unknownPlaceholder = false
    private var clock = WaveformPlayheadClock()
    private var displayLink: CADisplayLink?
    private var linkIsFast = false

    private var data: WaveformData?
    private var style: WaveformStyle = .rgb
    private var tint: WaveformRGB = .deckA
    private var visibleSeconds: Double = 16
    private var playedDimming: Double = 0.4
    private var playbackHint: Bool?
    private var fallbackTime: Double = 0
    private var playheadFraction: Double = 0.5
    private var configuredSize: CGSize = .zero
    private var configuredScale: CGFloat = 0

    init(deck: DeckID, telemetry: TelemetryStore?) {
        self.deck = deck
        self.telemetry = telemetry
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let root = layer else { return }
        root.masksToBounds = true
        root.actions = ["contents": NSNull()]
        placeholderLine.backgroundColor = NSColor(white: 1, alpha: CGFloat(WaveformTileRasterizer.placeholderOpacity)).cgColor
        placeholderLine.zPosition = -1
        placeholderLine.isHidden = true
        placeholderLine.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "hidden": NSNull()]
        root.addSublayer(placeholderLine)
        root.addSublayer(strip.container)
        playedOverlay.anchorPoint = .zero
        playedOverlay.backgroundColor = NSColor.black.cgColor
        playedOverlay.zPosition = 10
        playedOverlay.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "opacity": NSNull(),
                                 "hidden": NSNull()]
        root.addSublayer(playedOverlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    isolated deinit {
        displayLink?.invalidate()
        displayLink = nil
    }

    // The lane never takes the mouse: U4's gestures sit on top of it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// New inputs. Re-tiles in the background only when the data, style, tint or zoom change.
    func update(data: WaveformData?, style: WaveformStyle, tint: WaveformRGB, visibleSeconds: Double, playedDimming: Double) {
        self.data = data
        self.style = style
        self.tint = tint
        self.visibleSeconds = visibleSeconds.isFinite && visibleSeconds > 0 ? visibleSeconds : 16
        self.playedDimming = playedDimming.isFinite ? min(1, max(0, playedDimming)) : 0.4
        strip.setData(data)
        reconfigure()
        tick(force: true)
    }

    /// Additive: silent columns mean "not learned yet" (a stream) and get the quiet placeholder line.
    func setUnknownPlaceholder(_ on: Bool) {
        guard on != unknownPlaceholder else { return }
        unknownPlaceholder = on
        strip.setUnknownPlaceholder(on)
        reconfigure()
    }

    /// The display gain the lane draws its song with (1 = as stored).
    var displayGain: Float { strip.displayGain }

    /// Additive inputs (see `WaveformTileLane`).
    func setPlayback(isPlaying: Bool?, fallbackTime: Double, playheadFraction: Double) {
        playbackHint = isPlaying
        self.fallbackTime = fallbackTime.isFinite ? max(0, fallbackTime) : 0
        let fraction = playheadFraction.isFinite ? min(1, max(0, playheadFraction)) : 0.5
        if fraction != self.playheadFraction {
            self.playheadFraction = fraction
            reconfigure()
        }
    }

    // MARK: Layout

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    override func layout() {
        super.layout()
        reconfigure()
        tick(force: true)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        reconfigure()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        } else {
            ensureDisplayLink()
            reconfigure()
            tick(force: true)
        }
    }

    private func reconfigure() {
        let size = bounds.size
        guard size.width > 2, size.height > 2 else { return }
        let scale = backingScale
        let layout = WaveformTileLayout(widthPoints: Double(size.width), visibleSeconds: visibleSeconds,
                                        scale: Double(scale), playheadFraction: playheadFraction)
        let heightPixels = Int((size.height * scale).rounded())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.configure(layout: layout, heightPixels: heightPixels, style: style, tint: tint)
        playedOverlay.frame = CGRect(x: 0, y: 0, width: (size.width * CGFloat(playheadFraction) * scale).rounded() / scale, height: size.height)
        playedOverlay.opacity = Float(1 - playedDimming)
        playedOverlay.isHidden = data == nil && !unknownPlaceholder
        // One device pixel either side of the centre, the same line the tiles draw in unknown columns.
        let lineHeight = CGFloat(2 * WaveformTileRasterizer.placeholderHalfPixels) / scale
        placeholderLine.frame = CGRect(x: 0, y: ((size.height - lineHeight) * scale / 2).rounded() / scale,
                                       width: size.width, height: lineHeight)
        updatePlaceholderLine()
        CATransaction.commit()
        configuredSize = size
        configuredScale = scale
    }

    /// The lane-level line shows only while no tile image covers the lane (a bool compare per frame).
    private func updatePlaceholderLine() {
        let hidden = !unknownPlaceholder || strip.hasRenderedImage
        if placeholderLine.isHidden != hidden { placeholderLine.isHidden = hidden }
    }

    // MARK: Display link

    private func ensureDisplayLink() {
        guard window != nil, displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 15, preferred: 15)
        link.add(to: .main, forMode: .common)
        displayLink = link
        linkIsFast = false
    }

    @objc private func onTick(_ link: CADisplayLink) {
        tick(force: false)
    }

    #if DEBUG || LYRA_DEV_HOOKS
    /// For the pictures of the test hooks: the display link stands still while the display sleeps.
    func catchUp() { tick(force: true) }
    #endif

    /// One frame: read the playhead, move the strip. Nothing is drawn.
    private func tick(force: Bool) {
        guard bounds.width > 2, bounds.height > 2 else { return }
        let now = CACurrentMediaTime()
        let observed: Double
        let rate: Double
        if let telemetry {
            observed = telemetry.playhead(for: deck).currentTime
            rate = telemetry.playbackRate(for: deck)
        } else {
            observed = fallbackTime
            rate = 1
        }
        let (time, moving) = clock.sample(observed: observed, now: now, rate: rate, playing: playbackHint)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.update(time: time)
        updatePlaceholderLine()
        CATransaction.commit()
        onFrame?(time, moving)
        if moving != linkIsFast, let link = displayLink {
            linkIsFast = moving
            link.preferredFrameRateRange = moving
                ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                : CAFrameRateRange(minimum: 10, maximum: 15, preferred: 15)
        }
    }
}
