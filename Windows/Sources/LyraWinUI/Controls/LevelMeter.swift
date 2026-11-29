/// Peak-hold bookkeeping: the peak jumps up with the level, holds for `holdSeconds`, then falls at `fallPerSecond`.
public struct PeakHold: Equatable {
    public var level = 0.0
    public var peak = 0.0
    public var holdRemaining = 0.0
    public var holdSeconds = 1.0
    public var fallPerSecond = 0.6
    public init(holdSeconds: Double = 1.0, fallPerSecond: Double = 0.6) {
        self.holdSeconds = holdSeconds; self.fallPerSecond = fallPerSecond
    }

    public mutating func update(level newLevel: Double, dt: Double) {
        level = clamp(newLevel, 0, 1)
        if level >= peak {
            peak = level
            holdRemaining = holdSeconds
        } else if holdRemaining > 0 {
            holdRemaining = max(0, holdRemaining - dt)
        } else {
            peak = max(level, peak - fallPerSecond * dt)
        }
    }
}

/// A segmented LED level meter. The lit and unlit segment ladders are cached bitmaps; each frame only
/// clips the lit ladder to the current level and draws the peak segment.
public final class LevelMeter: View {
    public enum Orientation { case vertical, horizontal }
    public let orientation: Orientation
    public var segmentCount: Int { didSet { invalidate() } }
    /// Fractions of the scale where amber and red begin.
    public var amberStart = 0.7 { didSet { invalidate() } }
    public var redStart = 0.9 { didSet { invalidate() } }
    /// Gap between segments in dp.
    public var segmentGap = 2.0 { didSet { invalidate() } }
    /// Draws the dark bezel around the ladder.
    public var drawsBezel = true
    public private(set) var hold: PeakHold
    private var litLayer: CachedLayer!
    private var dimLayer: CachedLayer!

    public init(frame: Rect, orientation: Orientation = .vertical, segmentCount: Int = 24) {
        self.orientation = orientation
        self.segmentCount = segmentCount
        self.hold = PeakHold()
        super.init(frame: frame)
        isHitTestable = false
        isDynamic = true
        litLayer = CachedLayer { [unowned self] c, s in self.renderLadder(c, s, lit: true) }
        dimLayer = CachedLayer { [unowned self] c, s in self.renderLadder(c, s, lit: false) }
    }

    /// Feed the level (0...1) and the time since the last update; call once per frame.
    public func setLevel(_ level: Double, dt: Double) {
        let before = hold
        hold.update(level: level, dt: dt)
        if hold != before { setNeedsDisplay() }
    }

    func invalidate() { litLayer.invalidate(); dimLayer.invalidate(); setNeedsDisplay() }
    public override func frameSizeDidChange() { invalidate() }

    /// Index of the highest lit segment for a level, or -1 if none. Segment 0 is the bottom/left.
    public static func litSegments(level: Double, count: Int) -> Int { Int((clamp(level, 0, 1) * Double(count)).rounded(.down)) }

    private func segmentColor(_ i: Int) -> Color {
        let f = (Double(i) + 0.5) / Double(segmentCount)
        return f >= redStart ? Theme.ledRed : f >= amberStart ? Theme.ledAmber : Theme.ledGreen
    }

    private func segmentRect(_ i: Int, _ size: Size) -> Rect {
        let gap = segmentGap
        if orientation == .vertical {
            let h = (size.height - gap * Double(segmentCount - 1)) / Double(segmentCount)
            return Rect(0, size.height - Double(i + 1) * h - Double(i) * gap, size.width, h)
        }
        let w = (size.width - gap * Double(segmentCount - 1)) / Double(segmentCount)
        return Rect(Double(i) * (w + gap), 0, w, size.height)
    }

    private func renderLadder(_ c: Canvas, _ size: Size, lit: Bool) {
        for i in 0..<segmentCount {
            let r = segmentRect(i, size)
            let col = segmentColor(i)
            if lit {
                let g = Gradient([(0, col.lighter(0.25)), (1, col)])
                c.fillRoundedRect(r, radius: 1, .linear(g, from: Point(r.x, r.y), to: Point(r.x, r.maxY)))
            } else {
                c.fillRoundedRect(r, radius: 1, col.darker(0.86))
            }
        }
    }

    public override func prepare(graphics: Graphics, scale: Double) {
        litLayer.size = bounds.size
        dimLayer.size = bounds.size
        litLayer.prepare(graphics: graphics, scale: scale)
        dimLayer.prepare(graphics: graphics, scale: scale)
    }

    public override func draw(_ canvas: Canvas) {
        if drawsBezel { canvas.fillRoundedRect(bounds.inset(-2), radius: 3, Color(hex: 0x050608)) }
        dimLayer.draw(in: canvas)
        let lit = LevelMeter.litSegments(level: hold.level, count: segmentCount)
        if lit > 0 {
            let top = segmentRect(lit - 1, bounds.size)
            let clip: Rect = orientation == .vertical
                ? Rect(0, top.y, bounds.width, bounds.height - top.y)
                : Rect(0, 0, top.maxX, bounds.height)
            canvas.withClip(clip) { litLayer.draw(in: canvas) }
        }
        if hold.peak > 0 {
            let pi = min(segmentCount - 1, max(0, Int((hold.peak * Double(segmentCount)).rounded(.up)) - 1))
            if pi >= lit {
                let r = segmentRect(pi, bounds.size)
                canvas.fillRoundedRect(r, radius: 1, segmentColor(pi))
            }
        }
    }
}
