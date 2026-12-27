import SwiftUI
import AppKit
import QuartzCore

@MainActor
public struct LevelMeter: View {
    public let leftLevel: Float
    public let rightLevel: Float
    public var segmentCount: Int = 18
    public var isHorizontal: Bool = false
    public var telemetry: TelemetryStore? = nil

    public init(
        leftLevel: Float = 0,
        rightLevel: Float = 0,
        segmentCount: Int = 18,
        isHorizontal: Bool = false,
        telemetry: TelemetryStore? = nil
    ) {
        self.leftLevel = leftLevel
        self.rightLevel = rightLevel
        self.segmentCount = max(segmentCount, 1)
        self.isHorizontal = isHorizontal
        self.telemetry = telemetry
    }

    public var body: some View {
        HardwareVUMeterRepresentable(
            leftLevel: leftLevel,
            rightLevel: rightLevel,
            segmentCount: segmentCount,
            isHorizontal: isHorizontal,
            telemetry: telemetry
        )
        .accessibilityLabel("Level meter")
    }
}

@MainActor
private struct HardwareVUMeterRepresentable: NSViewRepresentable {
    var leftLevel: Float
    var rightLevel: Float
    var segmentCount: Int
    var isHorizontal: Bool
    var telemetry: TelemetryStore?

    func makeNSView(context: Context) -> HardwareVUMeterNSView {
        let view = HardwareVUMeterNSView()
        view.configure(
            leftLevel: leftLevel,
            rightLevel: rightLevel,
            segmentCount: segmentCount,
            isHorizontal: isHorizontal,
            telemetry: telemetry
        )
        return view
    }

    func updateNSView(_ nsView: HardwareVUMeterNSView, context: Context) {
        nsView.configure(
            leftLevel: leftLevel,
            rightLevel: rightLevel,
            segmentCount: segmentCount,
            isHorizontal: isHorizontal,
            telemetry: telemetry
        )
    }
}

/// A ladder of small segments. They are pre-built `CALayer`s; each frame
/// only toggles the colours of segments whose lit state changed, so steady
/// playback costs a handful of property writes instead of a full CPU redraw.
@MainActor
final class HardwareVUMeterNSView: NSView {
    private var fallbackLeft: Float = 0
    private var fallbackRight: Float = 0
    private var wantedSegmentCount: Int = 18
    /// The segments drawn: `wantedSegmentCount`, or as many as fit.
    private var segmentCount: Int = 18
    private var isHorizontal: Bool = false
    private weak var telemetry: TelemetryStore?

    private var displayLevel: [Float] = [0, 0]
    private var peakLevel: [Float] = [0, 0]
    private var litCount: [Int] = [-1, -1]
    private var peakIndex: [Int] = [-1, -1]
    private var displayLink: CADisplayLink?
    /// Frames in a row with nothing to show; past `idleFramesBeforeSlowing` the link drops to `idleFrameRate`.
    private var silentFrames = 0
    private var isIdleRate = false
    private static let idleFramesBeforeSlowing = 90
    private static let activeFrameRate = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    private static let idleFrameRate = CAFrameRateRange(minimum: 8, maximum: 15, preferred: 15)

    private let troughLayer = CALayer()
    private var segments: [[CALayer]] = [[], []]
    private var layoutKey = ""

    private struct SegmentColor {
        let lit, off: CGColor
        init(_ color: Color) {
            lit = NSColor(color).cgColor
            off = NSColor(color).withAlphaComponent(0.13).cgColor
        }
    }
    private let green = SegmentColor(StudioPalette.green)
    private let amber = SegmentColor(StudioPalette.amber)
    private let red = SegmentColor(StudioPalette.red)
    private let peakColor = NSColor(white: 1.0, alpha: 0.92).cgColor

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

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
        troughLayer.backgroundColor = NSColor.black.withAlphaComponent(0.4).cgColor
        root.addSublayer(troughLayer)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            displayLink?.invalidate()
            displayLink = nil
        } else {
            ensureDisplayLink()
            rebuildIfNeeded()
        }
    }

    override func layout() {
        super.layout()
        rebuildIfNeeded()
    }

    isolated deinit {
        displayLink?.invalidate()
        displayLink = nil
    }

    func configure(leftLevel: Float, rightLevel: Float, segmentCount: Int, isHorizontal: Bool, telemetry: TelemetryStore?) {
        fallbackLeft = leftLevel
        fallbackRight = rightLevel
        wantedSegmentCount = max(segmentCount, 1)
        self.isHorizontal = isHorizontal
        self.telemetry = telemetry
        ensureDisplayLink()
        rebuildIfNeeded()
    }

    private func ensureDisplayLink() {
        guard window != nil, displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
        link.preferredFrameRateRange = Self.activeFrameRate
        isIdleRate = false
        silentFrames = 0
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func rebuildIfNeeded() {
        let w = bounds.width, h = bounds.height
        guard w > 4, h > 4 else { return }
        // Never more segments than fit: a small meter would draw them past its own frame.
        segmentCount = min(wantedSegmentCount, isHorizontal ? wantedSegmentCount : Self.fittingSegments(height: h))
        let key = "\(Int(w))x\(Int(h))|\(segmentCount)|\(isHorizontal)"
        guard key != layoutKey else { return }
        layoutKey = key

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        troughLayer.frame = bounds
        troughLayer.cornerRadius = min(4, min(w, h) * 0.35)

        for ch in 0..<2 {
            segments[ch].forEach { $0.removeFromSuperlayer() }
            segments[ch] = (0..<segmentCount).map { idx in
                let seg = CALayer()
                seg.actions = ["backgroundColor": NSNull(), "frame": NSNull(),
                               "position": NSNull(), "bounds": NSNull()]
                seg.frame = segmentRect(channel: ch, index: idx, w: w, h: h)
                seg.cornerRadius = min(1.2, min(seg.frame.width, seg.frame.height) * 0.4)
                seg.backgroundColor = palette(forIndex: idx).off
                layer?.addSublayer(seg)
                return seg
            }
        }
        litCount = [0, 0]
        peakIndex = [-1, -1]
        CATransaction.commit()
    }

    private static let segmentGap: CGFloat = 1.8
    private static let segmentMinimum: CGFloat = 1.5
    private static func verticalPadding(height h: CGFloat) -> CGFloat { min(6, h * 0.14) }

    private static func fittingSegments(height h: CGFloat) -> Int {
        max(1, Int((h - 2 * verticalPadding(height: h) + segmentGap) / (segmentMinimum + segmentGap)))
    }

    private func segmentRect(channel ch: Int, index idx: Int, w: CGFloat, h: CGFloat) -> CGRect {
        if isHorizontal {
            let padX: CGFloat = 5, padY: CGFloat = 3, gap: CGFloat = 2.0, segGap: CGFloat = 1.75
            let rowH = max(2, (h - padY * 2 - gap) * 0.5)
            let segW = max(1.5, (w - padX * 2 - segGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount))
            return CGRect(x: padX + CGFloat(idx) * (segW + segGap), y: padY + CGFloat(ch) * (rowH + gap), width: segW, height: rowH)
        } else {
            let padX: CGFloat = 5, padY = Self.verticalPadding(height: h), gap: CGFloat = 3.0, segGap = Self.segmentGap
            let colW = max(2, (w - padX * 2 - gap) * 0.5)
            let segH = max(Self.segmentMinimum, (h - padY * 2 - segGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount))
            let inverted = (segmentCount - 1) - idx
            return CGRect(x: padX + CGFloat(ch) * (colW + gap), y: padY + CGFloat(inverted) * (segH + segGap), width: colW, height: segH)
        }
    }

    private func palette(forIndex idx: Int) -> SegmentColor {
        let frac = Double(idx) / Double(segmentCount)
        return frac < 0.68 ? green : (frac < 0.88 ? amber : red)
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) { step(link) }

    #if DEBUG || LYRA_DEV_HOOKS
    /// For the pictures of the test hooks: the display link stands still while the display sleeps.
    func catchUp() { step(nil) }
    #endif

    private func step(_ link: CADisplayLink?) {
        let raw: [Float] = [
            min(max(telemetry?.masterPeakLeft ?? fallbackLeft, 0), 1.2),
            min(max(telemetry?.masterPeakRight ?? fallbackRight, 0), 1.2)
        ]
        var newLit = [0, 0]
        var newPeak = [-1, -1]
        for ch in 0..<2 {
            // Fast attack, smooth release; peak hold falls slowly.
            displayLevel[ch] = raw[ch] >= displayLevel[ch] ? raw[ch] : max(raw[ch], displayLevel[ch] * 0.82)
            peakLevel[ch] = raw[ch] >= peakLevel[ch] ? raw[ch] : max(raw[ch], peakLevel[ch] - 0.012)
            if displayLevel[ch] < 0.002 { displayLevel[ch] = 0 }
            if peakLevel[ch] < 0.002 { peakLevel[ch] = 0 }
            newLit[ch] = min(segmentCount, Int((Double(displayLevel[ch]) * Double(segmentCount)).rounded(.up)))
            let p = Double(min(max(peakLevel[ch], 0), 1))
            newPeak[ch] = p > 0.03 ? min(segmentCount - 1, max(0, Int(p * Double(segmentCount)) - 1)) : -1
        }
        if let link { updateIdleRate(link, silent: raw[0] <= 0 && raw[1] <= 0 && displayLevel == [0, 0] && peakLevel == [0, 0]) }
        guard newLit != litCount || newPeak != peakIndex else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for ch in 0..<2 where ch < segments.count && segments[ch].count == segmentCount {
            let oldLit = max(0, litCount[ch]), lit = newLit[ch]
            for idx in min(oldLit, lit)..<max(oldLit, lit) { apply(ch, idx, active: idx < lit, peak: idx == newPeak[ch]) }
            for idx in Set([peakIndex[ch], newPeak[ch]]) where idx >= 0 && idx < segmentCount {
                apply(ch, idx, active: idx < lit, peak: idx == newPeak[ch])
            }
        }
        CATransaction.commit()
        litCount = newLit
        peakIndex = newPeak
    }

    /// While nothing plays the meter only needs to notice the next sound, so the link slows to 15 fps after
    /// ~1.5 s of silence and returns to 60 fps on the first non-zero level (at most ~67 ms late).
    private func updateIdleRate(_ link: CADisplayLink, silent: Bool) {
        if silent {
            silentFrames += 1
            if !isIdleRate, silentFrames >= Self.idleFramesBeforeSlowing {
                isIdleRate = true
                link.preferredFrameRateRange = Self.idleFrameRate
            }
        } else {
            silentFrames = 0
            if isIdleRate {
                isIdleRate = false
                link.preferredFrameRateRange = Self.activeFrameRate
            }
        }
    }

    private func apply(_ ch: Int, _ idx: Int, active: Bool, peak: Bool) {
        let seg = segments[ch][idx]
        let colors = palette(forIndex: idx)
        if active {
            seg.backgroundColor = colors.lit
        } else if peak {
            seg.backgroundColor = peakColor
        } else {
            seg.backgroundColor = colors.off
        }
    }
}
