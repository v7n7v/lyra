import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: E4 (wave 1, colouring), then U4 (wave 2, seek / end strip / markings). The whole-song overview scrubber. See docs/plans/overhaul-ownership.md.

// MARK: - Native 120fps Learned/Overview RGB Scrubber

@MainActor
struct SmoothScrubberRepresentable: NSViewRepresentable {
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
