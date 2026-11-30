/// Pure value maths for faders, kept free of drawing so it can be tested directly.
public enum FaderMath {
    /// 0...1 for `value` in `min...max`.
    public static func normalized(_ value: Double, min lo: Double, max hi: Double) -> Double {
        hi > lo ? clamp((value - lo) / (hi - lo), 0, 1) : 0
    }
    public static func value(fromNormalized n: Double, min lo: Double, max hi: Double) -> Double {
        lo + clamp(n, 0, 1) * (hi - lo)
    }
    /// Position of the cap centre along the track for a vertical fader (min at the bottom).
    /// `trackStart`/`trackLength` describe the full slot; the cap centre travels `trackLength - capLength`.
    public static func capCentre(normalized n: Double, trackStart: Double, trackLength: Double, capLength: Double, inverted: Bool) -> Double {
        let travel = max(0, trackLength - capLength)
        let t = inverted ? n : 1 - n
        return trackStart + capLength / 2 + t * travel
    }
    public static func normalized(forCapCentre pos: Double, trackStart: Double, trackLength: Double, capLength: Double, inverted: Bool) -> Double {
        let travel = max(0, trackLength - capLength)
        guard travel > 0 else { return 0 }
        let t = clamp((pos - trackStart - capLength / 2) / travel, 0, 1)
        return inverted ? t : 1 - t
    }
    /// Snap to `step` if non-zero.
    public static func quantize(_ v: Double, step: Double, min lo: Double) -> Double {
        step > 0 ? lo + ((v - lo) / step).rounded() * step : v
    }
    /// Change in normalised value for a drag of `deltaPixels` over `travel` pixels; fine mode is 10x slower.
    public static func fineDelta(_ deltaPixels: Double, travel: Double, fine: Bool) -> Double {
        travel > 0 ? deltaPixels / travel * (fine ? 0.1 : 1) : 0
    }
}

/// A fader with a Mixxx-style cap (ridged grip, coloured centre line) in a dark slot with tick marks on both sides.
/// Vertical faders put the minimum at the bottom; horizontal faders put it on the left.
public final class Fader: View {
    public enum Orientation { case vertical, horizontal }
    public enum FillMode: Equatable {
        case none
        /// Slot lit from the minimum end up to the cap.
        case fromMin(Color)
        /// Slot lit from the centre toward the cap; `low` colours the min side, `high` the max side.
        case bipolar(low: Color, high: Color)
        /// Both halves of the slot coloured regardless of the cap (the crossfader: A side, B side), with a centre mark.
        case split(left: Color, right: Color)
    }

    public let orientation: Orientation
    public var minimum: Double { didSet { setNeedsDisplay() } }
    public var maximum: Double { didSet { setNeedsDisplay() } }
    public var defaultValue: Double
    /// 0 = continuous.
    public var step: Double = 0
    public var fillMode: FillMode { didSet { setNeedsDisplay() } }
    public var capAccent: Color { didSet { capLayer.invalidate(); setNeedsDisplay() } }
    public var tickCount = 11 { didSet { staticLayer.invalidate(); setNeedsDisplay() } }
    public var onChange: ((Double) -> Void)?
    /// Called once when a drag (or double-click reset) begins/ends, for hosts that care about gestures.
    public var onGestureBegan: (() -> Void)?
    /// A value the fader snaps to when released within `detentWidth` of it (the crossfader centre).
    public var detentValue: Double?
    /// Right-click, with the pointer in local coordinates.
    public var onSecondaryClick: ((Point) -> Void)?
    public var detentWidth = 0.025
    public var onGestureEnded: (() -> Void)?

    public var value: Double {
        get { _value }
        set {
            let v = clamp(FaderMath.quantize(newValue, step: step, min: minimum), min(minimum, maximum), max(minimum, maximum))
            if v != _value { _value = v; setNeedsDisplay() }
        }
    }
    private var _value: Double

    public var normalizedValue: Double { FaderMath.normalized(_value, min: minimum, max: maximum) }

    public static let capLong = 30.0    // along the travel direction
    public static let capShort = 44.0   // across it
    /// Overrides the cap dimensions (width x height of the cap rectangle as drawn).
    public var capSizeOverride: Size? { didSet { capLayer?.invalidate(); staticLayer?.invalidate(); setNeedsDisplay() } }
    public var capSize: Size {
        if let o = capSizeOverride { return o }
        return orientation == .vertical ? Size(Fader.capShort, Fader.capLong) : Size(Fader.capLong + 4, Fader.capShort + 6)
    }

    private var staticLayer: CachedLayer!
    private var capLayer: CachedLayer!
    private var dragging = false
    /// True while a pointer gesture (drag or click-jump) is in progress.
    public var isDragging: Bool { dragging }
    private var grabOffset = 0.0
    private var lastPos = 0.0

    public init(frame: Rect, orientation: Orientation, minimum: Double = 0, maximum: Double = 1, value: Double? = nil,
                defaultValue: Double? = nil, fillMode: FillMode = .fromMin(Theme.accentA), capAccent: Color = Theme.accentB) {
        self.orientation = orientation
        self.minimum = minimum
        self.maximum = maximum
        self.defaultValue = defaultValue ?? minimum
        self.fillMode = fillMode
        self.capAccent = capAccent
        self._value = clamp(value ?? defaultValue ?? minimum, min(minimum, maximum), max(minimum, maximum))
        super.init(frame: frame)
        isDynamic = true
        cachesDynamicContent = true
        staticLayer = CachedLayer { [unowned self] c, s in self.renderStatic(c, s) }
        capLayer = CachedLayer { [unowned self] c, s in self.renderCap(c, s) }
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var cursor: Cursor { .hand }
    public override func frameSizeDidChange() { staticLayer.invalidate() }

    // MARK: Geometry

    /// The slot (dark channel) rectangle.
    public var slotRect: Rect {
        if orientation == .vertical {
            let long = trackRange
            return Rect(bounds.midX - 4, long.start + capLength / 2 - 2, 8, long.length - capLength + 4)
        }
        let long = trackRange
        return Rect(long.start + capSize.width / 2 - 2, bounds.midY - 4, long.length - capSize.width + 4, 8)
    }

    /// Start and length of the full track along the travel axis (cap travels inside it).
    var trackRange: (start: Double, length: Double) {
        orientation == .vertical ? (0, bounds.height) : (0, bounds.width)
    }

    private var capLength: Double { orientation == .vertical ? capSize.height : capSize.width }

    /// Centre of the cap along the travel axis, in local coordinates.
    public var capCentreAlongAxis: Double {
        let r = trackRange
        return FaderMath.capCentre(normalized: normalizedValue, trackStart: r.start, trackLength: r.length, capLength: capLength,
                                   inverted: orientation == .horizontal)
    }

    public var capRect: Rect {
        let c = capCentreAlongAxis
        return orientation == .vertical
            ? Rect(bounds.midX - capSize.width / 2, c - capSize.height / 2, capSize.width, capSize.height)
            : Rect(c - capSize.width / 2, bounds.midY - capSize.height / 2, capSize.width, capSize.height)
    }

    func normalized(forAxisPosition p: Double) -> Double {
        let r = trackRange
        return FaderMath.normalized(forCapCentre: p, trackStart: r.start, trackLength: r.length, capLength: capLength,
                                    inverted: orientation == .horizontal)
    }

    private func axisPosition(of p: Point) -> Double { orientation == .vertical ? p.y : p.x }

    // MARK: Rendering

    private func renderStatic(_ c: Canvas, _ size: Size) {
        let slot = slotRect
        let tickColor = Color(hex: 0x4A4D58)
        let n = max(2, tickCount)
        let r = trackRange
        for i in 0..<n {
            let t = Double(i) / Double(n - 1)
            let major = i == 0 || i == n - 1 || (n % 2 == 1 && i == n / 2)
            let len = major ? 14.0 : 8.0
            if orientation == .vertical {
                let y = r.start + capLength / 2 + t * (r.length - capLength)
                c.line(from: Point(0, y.rounded() + 0.5), to: Point(len, y.rounded() + 0.5), tickColor, width: 1)
                c.line(from: Point(size.width - len, y.rounded() + 0.5), to: Point(size.width, y.rounded() + 0.5), tickColor, width: 1)
            } else {
                let x = r.start + capSize.width / 2 + t * (r.length - capSize.width)
                c.line(from: Point(x.rounded() + 0.5, 0), to: Point(x.rounded() + 0.5, len), tickColor, width: 1)
                c.line(from: Point(x.rounded() + 0.5, size.height - len), to: Point(x.rounded() + 0.5, size.height), tickColor, width: 1)
            }
        }
        // Slot: black channel with an inner shadow from the top-left.
        let rad = 4.0
        c.fillRoundedRect(slot.inset(-2), radius: rad + 2, Color.black)
        c.fillRoundedRect(slot, radius: rad, Color(hex: 0x07080A))
        let sh = Gradient([(0, Color(0, 0, 0, 0.8)), (1, Color(0, 0, 0, 0))])
        c.withRoundedClip(slot, radius: rad) {
            if orientation == .vertical {
                c.fillRect(Rect(slot.x, slot.y, 3, slot.height), .linear(sh, from: Point(slot.x, 0), to: Point(slot.x + 3, 0)))
            } else {
                c.fillRect(Rect(slot.x, slot.y, slot.width, 3), .linear(sh, from: Point(0, slot.y), to: Point(0, slot.y + 3)))
            }
        }
        c.strokeRoundedRect(slot.inset(-2.5), radius: rad + 2.5, Color(1, 1, 1, 0.05), width: 1)
    }

    private func renderCap(_ c: Canvas, _ size: Size) {
        let r = Rect(0, 0, size.width, size.height)
        // Drop shadow below-right (light from the top-left); a hard offset, not a blur.
        c.fillRoundedRect(r.offsetBy(1.5, 2.5).inset(1), radius: 5, Color(0, 0, 0, 0.55))
        let body = r.inset(1)
        let g = Gradient([(0, Color(hex: 0x6A6D77)), (0.12, Color(hex: 0x4E515A)), (1, Color(hex: 0x2F3137))])
        c.fillRoundedRect(body, radius: 5, .linear(g, from: Point(body.x, body.y), to: Point(body.maxX * 0.7, body.maxY)))
        c.strokeRoundedRect(body.inset(0.5), radius: 4.5,
                            .linear(Gradient([(0, Color(1, 1, 1, 0.42)), (0.5, Color(1, 1, 1, 0.06)), (1, Color(0, 0, 0, 0.5))]),
                                    from: Point(body.x, body.y), to: Point(body.maxX, body.maxY)), width: 1)
        // Ridged grip: pairs of lines either side of the centre, a dark groove with a light lip.
        if orientation == .vertical {
            let cy = body.midY
            for off in [-8.0, -5.0, 5.0, 8.0] {
                let y = (cy + off).rounded()
                c.line(from: Point(body.x + 7, y), to: Point(body.maxX - 7, y), Color(0, 0, 0, 0.55), width: 1)
                c.line(from: Point(body.x + 7, y + 1), to: Point(body.maxX - 7, y + 1), Color(1, 1, 1, 0.12), width: 1)
            }
            c.fillRect(Rect(body.x + 3, cy - 1, body.width - 6, 2), capAccent)
        } else {
            let cx = body.midX
            for off in [-8.0, -5.0, 5.0, 8.0] {
                let x = (cx + off).rounded()
                c.line(from: Point(x, body.y + 7), to: Point(x, body.maxY - 7), Color(0, 0, 0, 0.55), width: 1)
                c.line(from: Point(x + 1, body.y + 7), to: Point(x + 1, body.maxY - 7), Color(1, 1, 1, 0.12), width: 1)
            }
            c.fillRect(Rect(cx - 1, body.y + 3, 2, body.height - 6), capAccent)
        }
    }

    public override func prepare(graphics: Graphics, scale: Double) {
        staticLayer.size = bounds.size
        capLayer.size = capSize
        staticLayer.prepare(graphics: graphics, scale: scale)
        capLayer.prepare(graphics: graphics, scale: scale)
    }

    public override func draw(_ canvas: Canvas) {
        if !isEnabled { canvas.pushOpacity(0.45) }
        staticLayer.draw(in: canvas)
        drawFill(canvas)
        let cap = capRect
        capLayer.draw(in: canvas, at: Point(cap.x, cap.y))
        if isFirstResponder {
            canvas.strokeRoundedRect(cap.inset(-1), radius: 6, Theme.accentA.withAlpha(0.85), width: 1)
        }
        if !isEnabled { canvas.popOpacity() }
    }

    private func drawFill(_ c: Canvas) {
        let slot = slotRect.inset(1)
        let n = normalizedValue
        let cc = capCentreAlongAxis
        switch fillMode {
        case .none: break
        case .fromMin(let color):
            if orientation == .vertical {
                c.fillRect(Rect(slot.x + 1.5, cc, slot.width - 3, slot.maxY - cc), color)
            } else {
                c.fillRect(Rect(slot.x, slot.y + 1.5, cc - slot.x, slot.height - 3), color)
            }
        case .split(let left, let right):
            let mid = slot.midX
            c.fillRoundedRect(Rect(slot.x, slot.y + 1.5, mid - slot.x - 4, slot.height - 3), radius: 1.5, left)
            c.fillRoundedRect(Rect(mid + 4, slot.y + 1.5, slot.maxX - mid - 4, slot.height - 3), radius: 1.5, right)
            c.fillRect(Rect(mid - 0.5, slot.y - 4, 1, slot.height + 8), Color(hex: 0x3A3F48))
        case .bipolar(let low, let high):
            let centre = orientation == .vertical ? slot.midY : slot.midX
            if orientation == .vertical {
                // min at the bottom: below centre is the low side
                let top = min(cc, centre), bottom = max(cc, centre)
                c.fillRect(Rect(slot.x + 1.5, top, slot.width - 3, bottom - top), n >= 0.5 ? high : low)
            } else {
                let l = min(cc, centre), rr = max(cc, centre)
                c.fillRect(Rect(l, slot.y + 1.5, rr - l, slot.height - 3), n >= 0.5 ? high : low)
            }
        }
    }

    // MARK: Interaction

    private func setNormalized(_ n: Double) {
        var nv = FaderMath.value(fromNormalized: n, min: minimum, max: maximum)
        if let d = detentValue, abs(nv - d) < detentWidth { nv = d }
        let before = _value
        value = nv
        if _value != before { onChange?(_value) }
    }

    public override func mouseDown(_ e: MouseEvent) {
        if e.button == .right { onSecondaryClick?(e.location); return }
        guard e.button == .left else { return }
        if e.clickCount >= 2 {
            let before = _value
            value = defaultValue
            if _value != before { onChange?(_value) }
            return
        }
        let pos = axisPosition(of: e.location)
        onGestureBegan?()
        dragging = true
        lastPos = pos
        if capRect.contains(e.location) {
            grabOffset = pos - capCentreAlongAxis
        } else {
            grabOffset = 0
            if !e.modifiers.contains(.shift) { setNormalized(normalized(forAxisPosition: pos)) }
        }
    }

    public override func mouseDragged(_ e: MouseEvent) {
        guard dragging else { return }
        let pos = axisPosition(of: e.location)
        let fine = e.modifiers.contains(.shift)
        if fine {
            // Relative, ten times slower; re-anchor so releasing Shift does not jump.
            let r = trackRange
            let travel = max(1, r.length - capLength)
            let sign = orientation == .vertical ? -1.0 : 1.0
            setNormalized(normalizedValue + sign * FaderMath.fineDelta(pos - lastPos, travel: travel, fine: true))
            grabOffset = pos - capCentreAlongAxis
        } else {
            setNormalized(normalized(forAxisPosition: pos - grabOffset))
        }
        lastPos = pos
    }

    public override func mouseUp(_ e: MouseEvent) {
        if dragging { dragging = false; onGestureEnded?() }
    }

    public override func mouseCancelled() { if dragging { dragging = false; onGestureEnded?() } }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        let stepN = e.modifiers.contains(.shift) ? 0.005 : 0.03
        setNormalized(normalizedValue + (e.dy > 0 ? 1 : -1) * stepN * max(1, abs(e.dy)))
        return true
    }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        let stepN = e.modifiers.contains(.shift) ? 0.005 : 0.02
        switch e.keyCode {
        case Key.up, Key.right: setNormalized(normalizedValue + stepN); return true
        case Key.down, Key.left: setNormalized(normalizedValue - stepN); return true
        case Key.home: setNormalized(0); return true
        case Key.end: setNormalized(1); return true
        default: return false
        }
    }
}
