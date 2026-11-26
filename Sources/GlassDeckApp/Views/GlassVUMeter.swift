import SwiftUI
import AppKit
import QuartzCore

@MainActor
public struct GlassVUMeter: View {
    public let leftLevel: Float
    public let rightLevel: Float
    public var segmentCount: Int = 18
    public var accentColor: Color = GlassPalette.amber
    public var isHorizontal: Bool = false
    public var telemetry: TelemetryStore? = nil

    public init(
        leftLevel: Float = 0,
        rightLevel: Float = 0,
        segmentCount: Int = 18,
        accentColor: Color = GlassPalette.amber,
        isHorizontal: Bool = false,
        telemetry: TelemetryStore? = nil
    ) {
        self.leftLevel = leftLevel
        self.rightLevel = rightLevel
        self.segmentCount = max(segmentCount, 1)
        self.accentColor = accentColor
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

@MainActor
private final class HardwareVUMeterNSView: NSView {
    private var fallbackLeft: Float = 0
    private var fallbackRight: Float = 0
    private var segmentCount: Int = 18
    private var isHorizontal: Bool = false
    private weak var telemetry: TelemetryStore?

    private var displayLeft: Float = 0
    private var displayRight: Float = 0
    private var peakLeft: Float = 0
    private var peakRight: Float = 0
    private var hasDrawnIdleDark: Bool = false
    private var displayLink: CADisplayLink?

    // Pre-allocated Mixxx LED CGColors (zero offscreen shadow masks).
    private let bgCGColor = NSColor.black.withAlphaComponent(0.62).cgColor
    private let topRimCGColor = NSColor.black.withAlphaComponent(0.80).cgColor
    private let bottomRimCGColor = NSColor.white.withAlphaComponent(0.22).cgColor

    private let greenLit = NSColor(srgbRed: 0.08, green: 0.92, blue: 0.46, alpha: 0.96).cgColor
    private let greenDim = NSColor(srgbRed: 0.08, green: 0.92, blue: 0.46, alpha: 0.14).cgColor
    private let amberLit = NSColor(srgbRed: 1.0, green: 0.56, blue: 0.12, alpha: 0.96).cgColor
    private let amberDim = NSColor(srgbRed: 1.0, green: 0.56, blue: 0.12, alpha: 0.14).cgColor
    private let redLit = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.28, alpha: 0.96).cgColor
    private let redDim = NSColor(srgbRed: 1.0, green: 0.18, blue: 0.28, alpha: 0.14).cgColor
    private let peakCapColor = NSColor.white.withAlphaComponent(0.95).cgColor

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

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
            hasDrawnIdleDark = false
            needsDisplay = true
        }
    }

    isolated deinit {
        displayLink?.invalidate()
        displayLink = nil
    }

    func configure(
        leftLevel: Float,
        rightLevel: Float,
        segmentCount: Int,
        isHorizontal: Bool,
        telemetry: TelemetryStore?
    ) {
        let layoutChanged = self.segmentCount != segmentCount || self.isHorizontal != isHorizontal
        self.fallbackLeft = leftLevel
        self.fallbackRight = rightLevel
        self.segmentCount = max(segmentCount, 1)
        self.isHorizontal = isHorizontal
        self.telemetry = telemetry

        ensureDisplayLink()
        if layoutChanged {
            hasDrawnIdleDark = false
            needsDisplay = true
        }
    }

    private func ensureDisplayLink() {
        guard window != nil, displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        let rawL = min(max(telemetry?.masterPeakLeft ?? fallbackLeft, 0), 1.2)
        let rawR = min(max(telemetry?.masterPeakRight ?? fallbackRight, 0), 1.2)

        // Fast attack, smooth ballistics.
        displayLeft = rawL >= displayLeft ? rawL : max(rawL, displayLeft * 0.82)
        displayRight = rawR >= displayRight ? rawR : max(rawR, displayRight * 0.82)

        if rawL >= peakLeft {
            peakLeft = rawL
        } else if peakLeft > 0 {
            peakLeft = max(rawL, peakLeft - 0.012)
        }

        if rawR >= peakRight {
            peakRight = rawR
        } else if peakRight > 0 {
            peakRight = max(rawR, peakRight - 0.012)
        }

        let isDark = displayLeft < 0.002 && displayRight < 0.002 && peakLeft < 0.002 && peakRight < 0.002
        if isDark {
            if !hasDrawnIdleDark {
                displayLeft = 0
                displayRight = 0
                peakLeft = 0
                peakRight = 0
                hasDrawnIdleDark = true
                needsDisplay = true
            }
            return
        }

        hasDrawnIdleDark = false
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let w = bounds.width
        let h = bounds.height
        guard w > 4, h > 4 else { return }

        // Recessed 3D hardware meter trough.
        let cornerR = min(8.0, min(w, h) * 0.4)
        let troughPath = CGPath(roundedRect: bounds, cornerWidth: cornerR, cornerHeight: cornerR, transform: nil)
        ctx.setFillColor(bgCGColor)
        ctx.addPath(troughPath)
        ctx.fillPath()

        let insetBounds = bounds.insetBy(dx: 0.45, dy: 0.45)
        let rimR = max(0, cornerR - 0.45)
        let rimPath = CGPath(roundedRect: insetBounds, cornerWidth: rimR, cornerHeight: rimR, transform: nil)
        ctx.setStrokeColor(bottomRimCGColor)
        ctx.setLineWidth(0.9)
        ctx.addPath(rimPath)
        ctx.strokePath()

        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: w, height: h * 0.5))
        ctx.setStrokeColor(topRimCGColor)
        ctx.setLineWidth(0.9)
        ctx.addPath(rimPath)
        ctx.strokePath()
        ctx.restoreGState()

        if isHorizontal {
            drawHorizontal(ctx: ctx, w: w, h: h)
        } else {
            drawVertical(ctx: ctx, w: w, h: h)
        }
    }

    private func drawHorizontal(ctx: CGContext, w: CGFloat, h: CGFloat) {
        let padX: CGFloat = 5
        let padY: CGFloat = 3
        let channelGap: CGFloat = 2.0
        let segGap: CGFloat = 1.75
        let innerW = max(1, w - padX * 2)
        let innerH = max(1, h - padY * 2)
        let rowH = max(2, (innerH - channelGap) * 0.5)
        let segW = max(1.5, (innerW - segGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount))

        let levels = [displayLeft, displayRight]
        let peaks = [peakLeft, peakRight]
        for ch in 0..<2 {
            let y = padY + CGFloat(ch) * (rowH + channelGap)
            let lvl = Double(levels[ch])
            let peakIdx = peakSegmentIndex(peak: peaks[ch])
            for idx in 0..<segmentCount {
                let frac = Double(idx) / Double(segmentCount)
                let active = lvl > frac
                let isPeak = peakIdx == idx
                let x = padX + CGFloat(idx) * (segW + segGap)
                let rect = CGRect(x: x, y: y, width: segW, height: rowH)
                fillSegment(ctx: ctx, rect: rect, fraction: frac, active: active, isPeak: isPeak)
            }
        }
    }

    private func drawVertical(ctx: CGContext, w: CGFloat, h: CGFloat) {
        let padX: CGFloat = 5
        let padY: CGFloat = 6
        let channelGap: CGFloat = 3.0
        let segGap: CGFloat = 1.8
        let innerW = max(1, w - padX * 2)
        let innerH = max(1, h - padY * 2)
        let colW = max(2, (innerW - channelGap) * 0.5)
        let segH = max(1.5, (innerH - segGap * CGFloat(segmentCount - 1)) / CGFloat(segmentCount))

        let levels = [displayLeft, displayRight]
        let peaks = [peakLeft, peakRight]
        for ch in 0..<2 {
            let x = padX + CGFloat(ch) * (colW + channelGap)
            let lvl = Double(levels[ch])
            let peakIdx = peakSegmentIndex(peak: peaks[ch])
            for idx in 0..<segmentCount {
                let frac = Double(idx) / Double(segmentCount)
                let active = lvl > frac
                let isPeak = peakIdx == idx
                let inverted = (segmentCount - 1) - idx
                let y = padY + CGFloat(inverted) * (segH + segGap)
                let rect = CGRect(x: x, y: y, width: colW, height: segH)
                fillSegment(ctx: ctx, rect: rect, fraction: frac, active: active, isPeak: isPeak)
            }
        }
    }

    private func fillSegment(ctx: CGContext, rect: CGRect, fraction: Double, active: Bool, isPeak: Bool) {
        let color: CGColor
        if isPeak && !active {
            color = peakCapColor
        } else if fraction < 0.68 {
            color = active ? greenLit : greenDim
        } else if fraction < 0.88 {
            color = active ? amberLit : amberDim
        } else {
            color = active ? redLit : redDim
        }
        let r = min(1.5, min(rect.width, rect.height) * 0.45)
        let path = CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
        ctx.setFillColor(color)
        ctx.addPath(path)
        ctx.fillPath()
    }

    private func peakSegmentIndex(peak: Float) -> Int? {
        let normalized = Double(min(max(peak, 0), 1))
        guard normalized > 0.03 else { return nil }
        return min(segmentCount - 1, max(0, Int(normalized * Double(segmentCount)) - 1))
    }
}
