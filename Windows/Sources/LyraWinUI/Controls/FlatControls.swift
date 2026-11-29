/// A single line of text. Transparent to the mouse.
public final class Label: View {
    public var text: String { didSet { if text != oldValue { setNeedsDisplay() } } }
    public var style: TextStyle { didSet { setNeedsDisplay() } }
    public var color: Color { didSet { setNeedsDisplay() } }

    public init(_ text: String, frame: Rect = .zero, style: TextStyle = Theme.text(13), color: Color = Theme.textSecondary) {
        self.text = text; self.style = style; self.color = color
        super.init(frame: frame)
        isHitTestable = false
    }

    /// Natural size of the text.
    public func fittingSize(graphics: Graphics) -> Size {
        let m = graphics.measure(text, style)
        return Size(m.width.rounded(.up), m.height.rounded(.up))
    }

    public override func draw(_ canvas: Canvas) {
        canvas.text(text, in: bounds, style: style, color: isEnabled ? color : color.withAlpha(0.5))
    }
}

/// A flat rounded button: no bevel, no gradient. Fires `onTap` on release inside.
public final class Button: View {
    public var title: String { didSet { setNeedsDisplay() } }
    public var isAccent: Bool { didSet { setNeedsDisplay() } }
    public var onTap: (() -> Void)?
    public var cornerRadius = 8.0
    private var hovering = false
    private var pressed = false

    public init(_ title: String, frame: Rect = Rect(0, 0, 96, 32), accent: Bool = false, onTap: (() -> Void)? = nil) {
        self.title = title; self.isAccent = accent; self.onTap = onTap
        super.init(frame: frame)
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var cursor: Cursor { .hand }
    public override func mouseEntered() { hovering = true; setNeedsDisplay() }
    public override func mouseExited() { hovering = false; setNeedsDisplay() }
    public override func mouseDown(_ e: MouseEvent) { if e.button == .left { pressed = true; setNeedsDisplay() } }
    public override func mouseDragged(_ e: MouseEvent) {
        let inside = bounds.contains(e.location)
        if inside != pressed { pressed = inside; setNeedsDisplay() }
    }
    public override func mouseUp(_ e: MouseEvent) {
        let fire = pressed && bounds.contains(e.location)
        pressed = false
        setNeedsDisplay()
        if fire { onTap?() }
    }
    public override func mouseCancelled() { pressed = false; setNeedsDisplay() }
    public override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.space || e.keyCode == Key.return { onTap?(); return true }
        return false
    }

    public override func draw(_ canvas: Canvas) {
        let base: Color = isAccent ? Theme.accentA.darker(0.35) : Theme.flatFill
        let fill = pressed ? base.darker(0.2) : hovering && isEnabled ? base.lighter(0.06) : base
        canvas.fillRoundedRect(bounds, radius: cornerRadius, fill)
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: cornerRadius - 0.5, isAccent ? Theme.accentA.withAlpha(0.8) : Theme.flatBorder, width: 1)
        canvas.text(title, in: bounds.inset(Insets(horizontal: 10, vertical: 0)),
                    style: Theme.text(13, weight: 600, align: .center), color: isEnabled ? Theme.text : Theme.textDim)
        if isFirstResponder { canvas.strokeRoundedRect(bounds.inset(-1.5), radius: cornerRadius + 1.5, Theme.accentA.withAlpha(0.7), width: 1) }
    }
}

/// A flat on/off switch. The thumb slides over ~120 ms.
public final class Toggle: View {
    public var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            animateThumb()
        }
    }
    public var onChange: ((Bool) -> Void)?
    public var onColor = Theme.accentA
    /// 0 (off) ... 1 (on); animated.
    public private(set) var thumbPosition: Double
    private var hovering = false

    public init(frame: Rect = Rect(0, 0, 40, 22), isOn: Bool = false) {
        self.isOn = isOn
        thumbPosition = isOn ? 1 : 0
        super.init(frame: frame)
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var cursor: Cursor { .hand }
    public override func mouseEntered() { hovering = true; setNeedsDisplay() }
    public override func mouseExited() { hovering = false; setNeedsDisplay() }

    private func animateThumb() {
        let from = thumbPosition, to = isOn ? 1.0 : 0.0
        guard let w = window else { thumbPosition = to; return }
        w.animate(duration: 0.12) { [weak self] t in
            guard let self else { return }
            self.thumbPosition = from + (to - from) * t
            self.setNeedsDisplay()
        }
    }

    private func toggle() { isOn.toggle(); onChange?(isOn) }
    public override func mouseUp(_ e: MouseEvent) { if bounds.contains(e.location) && e.button == .left { toggle() } }
    public override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.space { toggle(); return true }
        return false
    }

    public override func draw(_ canvas: Canvas) {
        let r = bounds
        let track = Color(hex: 0x1A1C22).mixed(with: onColor.darker(0.25), thumbPosition)
        canvas.fillRoundedRect(r, radius: r.height / 2, hovering ? track.lighter(0.05) : track)
        canvas.strokeRoundedRect(r.inset(0.5), radius: r.height / 2 - 0.5, thumbPosition > 0.5 ? onColor.withAlpha(0.7) : Theme.flatBorder, width: 1)
        let d = r.height - 8
        let cx = r.x + 4 + d / 2 + thumbPosition * (r.width - d - 8)
        canvas.fillCircle(center: Point(cx, r.midY), radius: d / 2, Color(hex: 0xEDEFF3).mixed(with: Color(hex: 0x9AA0AD), 1 - thumbPosition))
        if isFirstResponder { canvas.strokeRoundedRect(r.inset(-1.5), radius: r.height / 2 + 1.5, Theme.accentA.withAlpha(0.7), width: 1) }
        if !isEnabled { canvas.fillRoundedRect(r, radius: r.height / 2, Theme.panel.withAlpha(0.55)) }
    }
}

/// A flat segmented selector.
public final class Segmented: View {
    public var items: [String] { didSet { setNeedsDisplay() } }
    public var selectedIndex: Int { didSet { if selectedIndex != oldValue { setNeedsDisplay() } } }
    public var onChange: ((Int) -> Void)?
    private var hoverIndex: Int?

    public init(frame: Rect = Rect(0, 0, 240, 30), items: [String], selectedIndex: Int = 0) {
        self.items = items; self.selectedIndex = selectedIndex
        super.init(frame: frame)
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var cursor: Cursor { .hand }

    public func segmentRect(_ i: Int) -> Rect {
        let w = bounds.width / Double(max(1, items.count))
        return Rect(Double(i) * w, 0, w, bounds.height)
    }

    /// Segment index for a local point, or nil.
    public func index(at p: Point) -> Int? {
        guard bounds.contains(p), !items.isEmpty else { return nil }
        return min(items.count - 1, Int(p.x / (bounds.width / Double(items.count))))
    }

    public override func mouseMoved(_ e: MouseEvent) {
        let i = index(at: e.location)
        if i != hoverIndex { hoverIndex = i; setNeedsDisplay() }
    }
    public override func mouseExited() { hoverIndex = nil; setNeedsDisplay() }
    public override func mouseUp(_ e: MouseEvent) {
        guard e.button == .left, let i = index(at: e.location), i != selectedIndex else { return }
        selectedIndex = i
        onChange?(i)
    }
    public override func keyDown(_ e: KeyEvent) -> Bool {
        guard !items.isEmpty else { return false }
        switch e.keyCode {
        case Key.left: selectedIndex = max(0, selectedIndex - 1); onChange?(selectedIndex); return true
        case Key.right: selectedIndex = min(items.count - 1, selectedIndex + 1); onChange?(selectedIndex); return true
        default: return false
        }
    }

    public override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 8, Color(hex: 0x15171C))
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 7.5, Theme.flatBorder, width: 1)
        for (i, title) in items.enumerated() {
            let r = segmentRect(i).inset(2)
            if i == selectedIndex {
                canvas.fillRoundedRect(r, radius: 6, Theme.flatFillHover)
                canvas.strokeRoundedRect(r.inset(0.5), radius: 5.5, Theme.accentA.withAlpha(0.7), width: 1)
            } else if i == hoverIndex {
                canvas.fillRoundedRect(r, radius: 6, Theme.flatFill)
            }
            canvas.text(title, in: r, style: Theme.text(12.5, weight: i == selectedIndex ? 650 : 500, align: .center),
                        color: i == selectedIndex ? Theme.text : Theme.textSecondary)
        }
        if isFirstResponder { canvas.strokeRoundedRect(bounds.inset(-1.5), radius: 9.5, Theme.accentA.withAlpha(0.7), width: 1) }
    }
}
