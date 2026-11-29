import Foundation

public enum KnobMath {
    /// Sweep: 270 degrees, opening at the bottom. Angles are screen radians (0 = +x, clockwise positive).
    public static let startAngle = Double.pi * 0.75
    public static let endAngle = Double.pi * 2.25
    public static func angle(forNormalized n: Double) -> Double { startAngle + clamp(n, 0, 1) * (endAngle - startAngle) }

    /// Vertical drag: dragging up by `pixelsForFullRange` raises the value from min to max. Shift is ten times finer.
    public static func normalized(after dragUpPixels: Double, from start: Double, pixelsForFullRange: Double, fine: Bool) -> Double {
        clamp(start + dragUpPixels / pixelsForFullRange * (fine ? 0.1 : 1), 0, 1)
    }

    /// Bipolar centre detent: values within `width` of centre read exactly 0.5.
    public static func detent(_ n: Double, centre: Double = 0.5, width: Double = 0.02) -> Double {
        abs(n - centre) < width ? centre : n
    }
}

/// A rotary control with a bipolar centre detent option and an LED ring. Vertical drag turns it (Shift = fine),
/// double-click resets, the wheel nudges.
public final class Knob: View {
    public var minimum: Double
    public var maximum: Double
    public var defaultValue: Double
    public var isBipolar: Bool { didSet { arcDirty = true; staticLayer.invalidate(); setNeedsDisplay() } }
    public var ringColor: Color { didSet { arcDirty = true; staticLayer?.invalidate(); setNeedsDisplay() } }
    public var onChange: ((Double) -> Void)?
    public var pixelsForFullRange = 180.0
    /// A killed band shows a red pointer.
    public var isKilled = false { didSet { if isKilled != oldValue { staticLayer?.invalidate(); setNeedsDisplay() } } }
    /// True while a pointer drag is in progress (callers send "final" values when it ends or when it is false).
    public var isDragging: Bool { dragging }
    public var onGestureEnded: (() -> Void)?
    /// Distance from the LED ring to the cap edge; smaller = a bigger cap.
    public var capInset = 5.0 { didSet { staticLayer?.invalidate(); setNeedsDisplay() } }

    public var value: Double {
        get { _value }
        set {
            let v = clamp(newValue, min(minimum, maximum), max(minimum, maximum))
            if v != _value { _value = v; arcDirty = true; setNeedsDisplay() }
        }
    }
    private var _value: Double
    public var normalizedValue: Double { FaderMath.normalized(_value, min: minimum, max: maximum) }

    private var staticLayer: CachedLayer!
    private var arcPath = Path()
    private var arcDirty = true
    private var dragStartY = 0.0
    private var dragStartNormalized = 0.0
    private var dragging = false
    private var rawNormalized = 0.0   // undetented value while dragging

    public init(frame: Rect = Rect(0, 0, 64, 64), minimum: Double = 0, maximum: Double = 1, value: Double? = nil,
                defaultValue: Double? = nil, bipolar: Bool = false, ringColor: Color = Theme.accentA) {
        self.minimum = minimum; self.maximum = maximum
        let def = defaultValue ?? (bipolar ? (minimum + maximum) / 2 : minimum)
        self.defaultValue = def
        self.isBipolar = bipolar
        self.ringColor = ringColor
        self._value = clamp(value ?? def, min(minimum, maximum), max(minimum, maximum))
        super.init(frame: frame)
        isDynamic = true
        cachesDynamicContent = true
        staticLayer = CachedLayer { [unowned self] c, s in self.renderStatic(c, s) }
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var cursor: Cursor { .resizeVertical }
    public override func frameSizeDidChange() { staticLayer.invalidate(); arcDirty = true }

    /// The Mac's `knobSize / 2` (its view is `size + 8` square): the LED ring's centre line.
    private var ringRadius: Double { min(bounds.width, bounds.height) / 2 - 4 }
    private var capRadius: Double { ringRadius - capInset }

    /// Scale marks round the ring: 11 of them, the two ends and the centre major (KnobRingGeometry.tickAngles).
    private static let tickCount = 11

    private func renderStatic(_ c: Canvas, _ size: Size) {
        let ctr = Point(size.width / 2, size.height / 2)
        let ar = min(size.width, size.height) / 2 - 4
        // Socket: a well cut into the panel, dark floor and a rim shaded top-left, lit bottom-right.
        let sr = ar + 2
        c.fillCircle(center: ctr, radius: sr, Color(0.016, 0.018, 0.022, 0.9))
        let rim = Gradient([(0, Color(0, 0, 0, 0.9)), (0.5, Color(1, 1, 1, 0.04)), (1, Color(1, 1, 1, 0.16))])
        c.strokeEllipse(center: ctr, rx: sr - 0.5, ry: sr - 0.5, .linear(rim, from: Point(ctr.x - sr, ctr.y - sr), to: Point(ctr.x + sr, ctr.y + sr)), width: 1)
        // Scale marks.
        let tr = ar + 1.5
        for step in 0..<Self.tickCount {
            let t = Double(step) / Double(Self.tickCount - 1)
            let major = step == 0 || step == Self.tickCount - 1 || step == (Self.tickCount - 1) / 2
            let a = KnobMath.startAngle + t * (KnobMath.endAngle - KnobMath.startAngle)
            let len = major ? 3.8 : 2.4
            c.line(from: Point(ctr.x + cos(a) * (tr - len / 2), ctr.y + sin(a) * (tr - len / 2)),
                   to: Point(ctr.x + cos(a) * (tr + len / 2), ctr.y + sin(a) * (tr + len / 2)),
                   Color(1, 1, 1, major ? 0.42 : 0.18), width: major ? 1.3 : 0.9, roundCaps: true)
        }
        // Unlit LED ring: a dark groove with this knob's lens tint.
        let track = Path.arcStroke(center: ctr, radius: ar, start: KnobMath.startAngle, end: KnobMath.endAngle)
        c.stroke(track, Color(0, 0, 0, 0.6), width: 4.6, roundJoins: true)
        c.stroke(track, (isKilled ? Theme.ledRed : ringColor).withAlpha(0.17), width: 3.1, roundJoins: true)
        if isBipolar {
            let a = KnobMath.angle(forNormalized: 0.5)
            c.line(from: Point(ctr.x + cos(a) * (ar - 2.2), ctr.y + sin(a) * (ar - 2.2)),
                   to: Point(ctr.x + cos(a) * (ar + 2.2), ctr.y + sin(a) * (ar + 2.2)), Color(1, 1, 1, 0.75), width: 2)
        }
        // Cap: metal-ish dark disc, lit from the top-left.
        let cr = ar - capInset
        c.fillCircle(center: Point(ctr.x + 1, ctr.y + 2), radius: cr + 1, Color(0, 0, 0, 0.6))
        let g = Gradient([(0, Color(hex: 0x4B4D57)), (0.55, Color(hex: 0x32343B)), (1, Color(hex: 0x24262B))])
        c.fillCircle(center: ctr, radius: cr, .linear(g, from: Point(ctr.x - cr, ctr.y - cr), to: Point(ctr.x + cr, ctr.y + cr)))
        let capRim = Gradient([(0, Color(1, 1, 1, 0.4)), (0.5, Color(1, 1, 1, 0.05)), (1, Color(0, 0, 0, 0.5))])
        c.strokeEllipse(center: ctr, rx: cr - 0.5, ry: cr - 0.5, .linear(capRim, from: Point(ctr.x - cr, ctr.y - cr), to: Point(ctr.x + cr, ctr.y + cr)), width: 1)
        // Dished centre.
        let dish = Gradient([(0, Color(0, 0, 0, 0.18)), (1, Color(1, 1, 1, 0.05))])
        c.fillCircle(center: ctr, radius: cr - 6, .linear(dish, from: Point(ctr.x - cr, ctr.y - cr), to: Point(ctr.x + cr, ctr.y + cr)))
        if isKilled { c.strokeCircle(center: ctr, radius: cr + 1.5, Theme.ledRed, width: 1.75) }
    }

    public override func prepare(graphics: Graphics, scale: Double) {
        staticLayer.size = bounds.size
        staticLayer.prepare(graphics: graphics, scale: scale)
    }

    public override func draw(_ canvas: Canvas) {
        if !isEnabled { canvas.pushOpacity(0.45) }
        staticLayer.draw(in: canvas)
        let ctr = Point(bounds.midX, bounds.midY)
        let rr = ringRadius
        // Lit part of the LED ring: the arc and a thin white core inside it.
        let n = normalizedValue
        let from = isBipolar ? 0.5 : 0.0
        let lit = isKilled ? Theme.ledRed : ringColor
        if abs(n - from) > 0.002 || !isBipolar {
            if arcDirty {
                let lo = isBipolar ? (n >= 0.5 ? 0.5 : min(n, 0.497)) : 0.0
                let hi = isBipolar ? (n >= 0.5 ? max(n, 0.503) : 0.5) : max(n, 0.004)
                arcPath = Path.arcStroke(center: ctr, radius: rr, start: KnobMath.angle(forNormalized: lo), end: KnobMath.angle(forNormalized: hi))
                arcDirty = false
            }
            canvas.stroke(arcPath, lit, width: 3.1, roundJoins: true)
            canvas.stroke(arcPath, Color(1, 1, 1, isKilled ? 0.25 : 0.38), width: 1)
        }
        // Pointer: a stamped bar near the cap rim (0.76 to 0.16 of the cap radius) with a hairline of dark round it.
        let a = KnobMath.angle(forNormalized: n)
        let cr = capRadius
        let p0 = Point(ctr.x + cos(a) * (cr * 0.16), ctr.y + sin(a) * (cr * 0.16))
        let p1 = Point(ctr.x + cos(a) * (cr * 0.76), ctr.y + sin(a) * (cr * 0.76))
        canvas.line(from: p0, to: p1, Color(0, 0, 0, 0.55), width: 3.2, roundCaps: true)
        canvas.line(from: p0, to: p1, isKilled ? Theme.ledRed : Color(1, 1, 1, 0.94), width: 2.2, roundCaps: true)
        if isFirstResponder {
            canvas.strokeCircle(center: ctr, radius: rr + 4.5, Theme.accentA.withAlpha(0.85), width: 1)
        }
        if !isEnabled { canvas.popOpacity() }
    }

    // MARK: Interaction

    private func apply(normalized n: Double) {
        let nv = FaderMath.value(fromNormalized: isBipolar ? KnobMath.detent(n) : n, min: minimum, max: maximum)
        if nv != _value { value = nv; onChange?(nv) }
    }

    public override func mouseDown(_ e: MouseEvent) {
        guard e.button == .left else { return }
        if e.clickCount >= 2 {
            if _value != defaultValue { value = defaultValue; onChange?(defaultValue) }
            return
        }
        dragging = true
        dragStartY = e.location.y
        rawNormalized = normalizedValue
        dragStartNormalized = rawNormalized
    }

    public override func mouseDragged(_ e: MouseEvent) {
        guard dragging else { return }
        let fine = e.modifiers.contains(.shift)
        let delta = dragStartY - e.location.y
        rawNormalized = KnobMath.normalized(after: delta, from: dragStartNormalized, pixelsForFullRange: pixelsForFullRange, fine: fine)
        apply(normalized: rawNormalized)
        // Re-anchor on every move so toggling Shift never jumps the value.
        dragStartY = e.location.y
        dragStartNormalized = rawNormalized
    }

    public override func mouseUp(_ e: MouseEvent) { if dragging { dragging = false; onGestureEnded?() } }
    public override func mouseCancelled() { if dragging { dragging = false; onGestureEnded?() } }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        let step = e.modifiers.contains(.shift) ? 0.005 : 0.03
        apply(normalized: normalizedValue + (e.dy > 0 ? 1 : -1) * step)
        return true
    }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        let step = e.modifiers.contains(.shift) ? 0.005 : 0.02
        switch e.keyCode {
        case Key.up, Key.right: apply(normalized: normalizedValue + step); return true
        case Key.down, Key.left: apply(normalized: normalizedValue - step); return true
        default: return false
        }
    }
}
