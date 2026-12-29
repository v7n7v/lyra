import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E4 (wave 1, colouring), then U4 (wave 2, seek / end strip / markings). The whole-song overview scrubber. See docs/plans/overhaul-ownership.md.
// E4: when the caller passes a `WaveformData` the overview is drawn in the waveform language (RGB / 3-band / Simple,
// peak outer + RMS body, one column per pixel) from the data's overview read, rasterized on a background queue and
// cached as one CGImage; the played part is dimmed by one black layer and the playhead is a plain white line (no glow).
// Without `waveform` the legacy 360-slice drawing is unchanged.
// Streams: the overview uses the same display gain as the lanes (`WaveformDisplayGain`, so a quiet tap-level stream
// fills the height) and, with `unknownPlaceholder`, draws the quiet centre line where nothing is known yet; with no
// waveform and no legacy slices at all, one lane-wide line of the same look stands in.

// MARK: - Native 120fps Learned/Overview RGB Scrubber

@MainActor
struct SmoothScrubberRepresentable: NSViewRepresentable {
    var deck: DeckID
    var telemetry: TelemetryStore?
    var overviewSlices: [WaveformSlice]?
    var fallbackTime: Double
    var fallbackDuration: Double
    var isPlaying: Bool
    /// The full-resolution waveform (additive). When set and not empty it replaces `overviewSlices`.
    var waveform: WaveformData? = nil
    var waveformStyle: WaveformStyle = .rgb
    var waveformTint: WaveformRGB = .deckA
    /// Brightness of the played part when `waveform` is drawn (0.4 = dimmed to 40 %).
    var playedDimming: Double = 0.4

    func makeNSView(context: Context) -> SmoothScrubberNSView {
        let view = SmoothScrubberNSView()
        view.setWaveform(waveform, style: waveformStyle, tint: waveformTint, playedDimming: playedDimming)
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
        nsView.setWaveform(waveform, style: waveformStyle, tint: waveformTint, playedDimming: playedDimming)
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
final class SmoothScrubberNSView: NSView {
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

    // Waveform-language overview (E4).
    private var waveform: WaveformData?
    private var waveformStyle: WaveformStyle = .rgb
    private var waveformTint: WaveformRGB = .deckA
    private var playedDimming: Double = 0.4
    private var waveformRevision = 0
    private var waveformKey = ""
    private var waveformTask: Task<Void, Never>?
    private var waveformTaskKey = ""
    private var hasWaveform: Bool { !(waveform?.isEmpty ?? true) }
    private var gainTracker = WaveformDisplayGain.Tracker()
    private var unknownPlaceholder = false
    private let placeholderLine = CALayer()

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
        playheadLayer.backgroundColor = NSColor.white.cgColor
        playheadLayer.anchorPoint = CGPoint(x: 0, y: 0)
        placeholderLine.backgroundColor = NSColor(white: 1, alpha: CGFloat(WaveformTileRasterizer.placeholderOpacity)).cgColor
        placeholderLine.isHidden = true
        for l in [backgroundLayer, placeholderLine, overviewLayer, playedLayer, playheadLayer] {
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

    /// Moves the progress to where the playhead is now (U4: a paused deck that was seeked has no running display link).
    func refreshProgress() { updateProgress() }

    /// The full-resolution waveform to draw instead of the legacy slices (nil or empty: legacy). Cheap to call on
    /// every update: the image is only remade when the data, size, style or colour change.
    func setWaveform(_ data: WaveformData?, style: WaveformStyle, tint: WaveformRGB, playedDimming: Double,
                     unknownPlaceholder: Bool = false) {
        let incoming = (data?.isEmpty ?? true) ? nil : data
        let same: Bool
        if let a = waveform, let b = incoming { same = a.sharesStorage(with: b) } else { same = waveform == nil && incoming == nil }
        if !same {
            waveformRevision += 1
            if let incoming {
                gainTracker.update(proposed: WaveformDisplayGain.gain(for: incoming))
            } else {
                gainTracker.reset()
            }
        }
        self.unknownPlaceholder = unknownPlaceholder
        waveform = incoming
        waveformStyle = style
        waveformTint = tint
        self.playedDimming = playedDimming.isFinite ? min(1, max(0, playedDimming)) : 0.4
        if incoming == nil {
            waveformTask?.cancel()
            waveformTask = nil
            waveformTaskKey = ""
        }
        applyPlayedStyle()
        rebuildIfNeeded()
        updateProgress()
    }

    /// The played part: a blue wash in the legacy look, one black dimming layer in the waveform look.
    private func applyPlayedStyle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hasWaveform {
            playedLayer.backgroundColor = NSColor.black.withAlphaComponent(CGFloat(1 - playedDimming)).cgColor
        } else {
            playedLayer.backgroundColor = NSColor(srgbRed: 0.12, green: 0.65, blue: 1.0, alpha: 0.22).cgColor
        }
        CATransaction.commit()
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

    #if DEBUG || LYRA_DEV_HOOKS
    /// For the pictures of the test hooks: the display link stands still while the display sleeps.
    func catchUp() { updateProgress() }
    #endif

    private func rebuildIfNeeded() {
        let w = bounds.width
        let h = bounds.height
        guard w > 2, h > 2 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        if hasWaveform {
            rebuildWaveformOverview(width: w, height: h, scale: scale)
            return
        }
        let slices = overviewSlices ?? []
        let showLine = unknownPlaceholder && slices.isEmpty
        if placeholderLine.isHidden == showLine || showLine {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            placeholderLine.isHidden = !showLine
            let lineHeight = 2 / scale
            placeholderLine.frame = CGRect(x: 0, y: ((h - lineHeight) * scale / 2).rounded() / scale, width: w, height: lineHeight)
            CATransaction.commit()
        }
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

    /// Makes the waveform overview image on a background queue and swaps it in when ready; the previous image (or the
    /// legacy one) stays on screen until then.
    private func rebuildWaveformOverview(width w: CGFloat, height h: CGFloat, scale: CGFloat) {
        guard let waveform else { return }
        let pixelsWide = max(1, Int((w * scale).rounded()))
        let pixelsHigh = max(1, Int((h * scale).rounded()))
        let display = WaveformDisplayOptions(gain: gainTracker.applied, unknownPlaceholder: unknownPlaceholder)
        let key = "\(pixelsWide)x\(pixelsHigh)|\(waveformRevision)|\(waveformStyle.rawValue)|\(waveformTint.r),\(waveformTint.g),\(waveformTint.b)"
            + "|\(display.gain)|\(display.unknownPlaceholder)"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !placeholderLine.isHidden { placeholderLine.isHidden = true }
        backgroundLayer.frame = bounds
        overviewLayer.frame = bounds
        playheadLayer.bounds = CGRect(x: 0, y: 0, width: 2, height: h)
        CATransaction.commit()
        guard key != waveformKey, key != waveformTaskKey else { return }
        waveformTask?.cancel()
        waveformTaskKey = key
        let style = waveformStyle, tint = waveformTint
        waveformTask = Task.detached(priority: .userInitiated) { [weak self] in
            let image = WaveformTileRasterizer.overviewImage(data: waveform, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh,
                                                             style: style, tint: tint, display: display)
            if Task.isCancelled { return }
            let box = OverviewImageBox(image: image)
            await MainActor.run { [weak self] in
                self?.installWaveformOverview(box.image, key: key)
            }
        }
    }

    private struct OverviewImageBox: @unchecked Sendable { var image: CGImage? }

    private func installWaveformOverview(_ image: CGImage?, key: String) {
        guard key == waveformTaskKey, hasWaveform else { return }
        waveformKey = key
        renderedKey = "waveform"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overviewLayer.contents = image
        CATransaction.commit()
        waveformTask = nil
        // The data may have changed while this one was being made.
        rebuildIfNeeded()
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
        playheadLayer.isHidden = dur <= 0
        CATransaction.commit()
    }
}
