import Foundation
import LyraWinUI
import LyraCore
#if os(Windows)
import WinSDK
#endif

// The flat controls and layout helpers the AI DJ panel and the overlays are built from (spec 1.10: flat and simple
// everywhere that is not a deck or the mixer; light only inside LEDs). Everything here is main thread only.
//
// Concurrency: the toolkit's `View` is not actor isolated and the view model is `@MainActor`, so the views in
// `AIDJ/` and `Overlays/` are plain classes whose model-facing code is `@MainActor` and entered through
// `onMain { }` (all UI runs on the main thread).

/// Runs `body` on the main actor from non-isolated view code.
@inline(__always)
func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T { MainActor.assumeIsolated(body) }

// MARK: - Tokens

enum OvStyle {
    static let card = Color(hex: 0x1B1E24)
    static let hairline = Color(hex: 0x2A2D34)
    static let edge = Color(hex: 0x3A3F48)
    static let field = Color(hex: 0x0C0D10)
    static let trackFill = Color(1, 1, 1, 0.045)
    static let hover = Color(1, 1, 1, 0.06)
    static let selected = Color(1, 1, 1, 0.13)
    static let press = Color(1, 1, 1, 0.10)
    static let controlFill = Color(1, 1, 1, 0.06)

    static let title = Color(hex: 0xF2F4F7)
    static let primary = Color(hex: 0xE8EAEE)
    static let secondary = Color(hex: 0x9AA0AA)
    static let tertiary = Color(hex: 0x7B818B)
    static let quiet = Color(hex: 0x646A74)

    static let green = Color(hex: 0x23D36A)
    static let amber = Color(hex: 0xFFB020)
    static let red = Color(hex: 0xFF2E47)
    static let blue = Color(hex: 0x3B9CFF)

    static func ui(_ size: Double, weight: Int = 400, align: TextAlign = .leading, spacing: Double = 0) -> TextStyle {
        Theme.text(size, weight: weight, align: align, spacing: spacing)
    }
    static func mono(_ size: Double, weight: Int = 600, align: TextAlign = .leading) -> TextStyle {
        TextStyle(family: "Cascadia Mono", size: size, weight: weight, align: align)
    }
}

/// Text measuring outside a window (layout needs heights before the view is attached).
enum OvMetrics {
    static var graphics: Graphics { Application.shared.graphics }

    static func width(_ text: String, _ style: TextStyle) -> Double {
        graphics.measure(text, style).width.rounded(.up)
    }

    /// Greedy word wrap of `text` into lines no wider than `width`.
    static func wrap(_ text: String, style: TextStyle, width: Double) -> [String] {
        guard width > 4 else { return [text] }
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = ""
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: true) {
                let candidate = line.isEmpty ? String(word) : line + " " + word
                if line.isEmpty || width_(candidate, style) <= width {
                    line = candidate
                } else {
                    lines.append(line)
                    line = String(word)
                }
            }
            lines.append(line)
        }
        return lines.isEmpty ? [""] : lines
    }

    private static func width_(_ s: String, _ style: TextStyle) -> Double { graphics.measure(s, style).width }
}

// MARK: - Observing the model

/// Calls `onChange` once per main-queue turn after any watched object announces a change (`objectWillChange` fires
/// before the value changes, so the refresh runs on the next turn and reads the new state).
final class ModelObserver: @unchecked Sendable {
    private var tokens: [AnyCancellable] = []
    private var pending = false
    var onChange: (() -> Void)?

    @MainActor
    func watch<O: ObservableObject>(_ object: O) {
        tokens.append(object.objectWillChange.sink { [weak self] _ in self?.schedule() })
    }

    private func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            self.onChange?()
        }
    }
}

/// Runs `handler` on the main queue whenever the notification posts, until it is released.
final class OvNotificationHook: @unchecked Sendable {
    private var token: NSObjectProtocol?
    private let handler: () -> Void

    init(_ name: Notification.Name, handler: @escaping () -> Void) {
        self.handler = handler
        token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            self?.handler()
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }
}

// MARK: - Sizing

extension View {
    /// Marks this view and every ancestor for layout (a change in height has to reach the views that stack this one).
    func invalidateLayoutChain() {
        var v: View? = self
        while let c = v { c.needsLayout = true; v = c.superview }
        setNeedsDisplay()
    }
}

/// A view whose height depends on the width it is given (wrapped text, columns of such views).
protocol OvSizable: AnyObject {
    func fittingHeight(width: Double) -> Double
}

/// Wrapped, non-interactive text.
final class OvParagraph: View, OvSizable, @unchecked Sendable {
    var text: String { didSet { if text != oldValue { cache = nil; invalidateLayoutChain() } } }
    var style: TextStyle { didSet { cache = nil; invalidateLayoutChain() } }
    var color: Color { didSet { setNeedsDisplay() } }
    /// 0 = no limit.
    var maxLines: Int
    private var cache: (width: Double, lines: [String])?

    init(_ text: String, style: TextStyle = OvStyle.ui(11), color: Color = OvStyle.tertiary, maxLines: Int = 0) {
        self.text = text; self.style = style; self.color = color; self.maxLines = maxLines
        super.init(frame: .zero)
        isHitTestable = false
    }

    var lineHeight: Double { (style.size * 1.38).rounded(.up) }

    func lines(width: Double) -> [String] {
        if let c = cache, c.width == width { return c.lines }
        var l = text.isEmpty ? [] : OvMetrics.wrap(text, style: style, width: width)
        if maxLines > 0, l.count > maxLines {
            l = Array(l.prefix(maxLines))
            l[maxLines - 1] += "…"
        }
        cache = (width, l)
        return l
    }

    func fittingHeight(width: Double) -> Double { Double(lines(width: width).count) * lineHeight }

    override func draw(_ canvas: Canvas) {
        for (i, l) in lines(width: bounds.width).enumerated() {
            canvas.text(l, in: Rect(0, Double(i) * lineHeight, bounds.width, lineHeight), style: style, color: color)
        }
    }
}

/// A vertical stack: every child gets the full width and its fitting height (a child that is `OvSizable` is asked
/// for it, others keep their own frame height). Optional fill, border and corner radius draw behind.
final class OvColumn: View, OvSizable, @unchecked Sendable {
    var spacing: Double { didSet { invalidateLayoutChain() } }
    var insets: Insets { didSet { invalidateLayoutChain() } }
    var fill: Color? { didSet { setNeedsDisplay() } }
    var border: Color? { didSet { setNeedsDisplay() } }
    var cornerRadius: Double

    init(spacing: Double = 8, insets: Insets = .zero, fill: Color? = nil, border: Color? = nil, cornerRadius: Double = 0) {
        self.spacing = spacing; self.insets = insets; self.fill = fill; self.border = border; self.cornerRadius = cornerRadius
        super.init(frame: .zero)
        isHitTestable = false
    }

    @discardableResult
    func add(_ v: View, height: Double? = nil) -> View {
        if let height { v.frame = Rect(0, 0, 0, height) }
        addSubview(v)
        return v
    }

    private func heights(width: Double) -> [(View, Double)] {
        let w = max(0, width - insets.left - insets.right)
        return subviews.filter { !$0.isHidden }.map { v in
            ((v), (v as? OvSizable)?.fittingHeight(width: w) ?? v.frame.height)
        }
    }

    func fittingHeight(width: Double) -> Double {
        let hs = heights(width: width)
        return insets.top + insets.bottom + hs.reduce(0) { $0 + $1.1 } + spacing * Double(max(0, hs.count - 1))
    }

    override func layoutSubviews() {
        var y = insets.top
        let w = max(0, bounds.width - insets.left - insets.right)
        for (v, h) in heights(width: bounds.width) {
            v.frame = Rect(insets.left, y, w, h)
            y += h + spacing
        }
    }

    override func draw(_ canvas: Canvas) {
        if let fill { canvas.fillRoundedRect(bounds, radius: cornerRadius, fill) }
        if let border { canvas.strokeRoundedRect(bounds.inset(0.5), radius: max(0, cornerRadius - 0.5), border, width: 1) }
    }
}

/// A 1 dp rule.
final class OvRule: View, @unchecked Sendable {
    var color = Color(1, 1, 1, 0.07) { didSet { setNeedsDisplay() } }
    init() { super.init(frame: Rect(0, 0, 0, 1)); isHitTestable = false }
    override func draw(_ canvas: Canvas) { canvas.fillRect(bounds, color) }
}

/// "WHAT TO PLAY": the small caps section title (spec `label.section`).
func ovSectionTitle(_ text: String) -> Label {
    let l = Label(text.uppercased(), frame: Rect(0, 0, 0, 14), style: OvStyle.ui(10, weight: 600, spacing: 0.8), color: OvStyle.tertiary)
    return l
}

func ovFieldLabel(_ text: String) -> Label {
    Label(text, frame: Rect(0, 0, 0, 16), style: OvStyle.ui(11.5, weight: 500), color: Color(1, 1, 1, 0.7))
}

/// Wraps `content` so a column lays it out with a fixed height at full width.
func ovCaption(_ text: String) -> OvParagraph { OvParagraph(text, style: OvStyle.ui(11), color: Color(1, 1, 1, 0.5)) }

// MARK: - Scrolling

/// A vertically scrolling container for one content view.
final class OvScroll: View, @unchecked Sendable {
    let content: View
    private(set) var offset = 0.0
    var contentHeight = 0.0 { didSet { clampOffset(); applyOffset() } }
    private var draggingThumb = false
    private var grab = 0.0

    init(content: View) {
        self.content = content
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(content)
    }

    var maxOffset: Double { max(0, contentHeight - bounds.height) }
    override func frameSizeDidChange() { clampOffset(); applyOffset() }

    func setOffset(_ o: Double) { offset = clamp(o, 0, maxOffset); applyOffset() }
    private func clampOffset() { offset = clamp(offset, 0, maxOffset) }
    private func applyOffset() {
        content.frame = Rect(0, -offset, bounds.width, max(contentHeight, 0))
        setNeedsDisplay()
    }

    private var thumb: Rect? {
        guard let t = ListMath.thumb(offset: offset, count: 1, rowHeight: contentHeight, viewport: bounds.height,
                                     trackLength: bounds.height, minThumb: 28) else { return nil }
        return Rect(bounds.width - 6, t.start, 4, t.length)
    }

    override func scrollWheel(_ e: ScrollEvent) -> Bool {
        guard maxOffset > 0 else { return false }
        if window?.firstResponder is TextField { window?.makeFirstResponder(nil) }
        setOffset(offset - e.dy * 48)
        return true
    }

    override func drawOverlay(_ canvas: Canvas) {
        if let t = thumb { canvas.fillRoundedRect(t, radius: 2, Color(1, 1, 1, draggingThumb ? 0.32 : 0.18)) }
    }

    override func hitTest(_ point: Point) -> View? {
        if let t = thumb, bounds.contains(point), point.x >= t.x - 6 { return self }
        return super.hitTest(point)
    }

    override func mouseDown(_ e: MouseEvent) {
        guard let t = thumb else { return }
        draggingThumb = true
        grab = clamp(e.location.y - t.y, 0, t.height)
        drag(to: e.location.y)
    }
    override func mouseDragged(_ e: MouseEvent) { if draggingThumb { drag(to: e.location.y) } }
    override func mouseUp(_ e: MouseEvent) { draggingThumb = false; setNeedsDisplay() }
    override func mouseCancelled() { draggingThumb = false }

    private func drag(to y: Double) {
        guard let t = thumb else { return }
        let free = bounds.height - t.height
        guard free > 0 else { return }
        setOffset((y - grab) / free * maxOffset)
    }
}

// MARK: - Glyphs

enum OvGlyph {
    case play, stop, skip, heart, cross, chevronDown, energy, chill, surprise, check, swap, list, speaker, speakerOff, back

    func draw(_ c: Canvas, in r: Rect, color: Color) {
        let cx = r.midX, cy = r.midY
        let s = min(r.width, r.height)
        switch self {
        case .play:
            c.fill(Path { p in
                p.move(Point(cx - s * 0.28, cy - s * 0.38)); p.line(Point(cx + s * 0.4, cy)); p.line(Point(cx - s * 0.28, cy + s * 0.38)); p.close()
            }, color)
        case .stop:
            c.fillRoundedRect(Rect(cx - s * 0.3, cy - s * 0.3, s * 0.6, s * 0.6), radius: 1.5, color)
        case .skip:
            c.fill(Path { p in
                p.move(Point(cx - s * 0.32, cy - s * 0.34)); p.line(Point(cx + s * 0.18, cy)); p.line(Point(cx - s * 0.32, cy + s * 0.34)); p.close()
            }, color)
            c.fillRect(Rect(cx + s * 0.26, cy - s * 0.34, s * 0.12, s * 0.68), color)
        case .heart:
            c.fill(Path { p in
                let w = s * 0.46, top = cy - s * 0.3, bottom = cy + s * 0.42
                p.move(Point(cx, bottom))
                p.cubic(Point(cx - w * 1.6, cy + s * 0.05), Point(cx - w * 1.0, top - s * 0.12), Point(cx, top + s * 0.18))
                p.cubic(Point(cx + w * 1.0, top - s * 0.12), Point(cx + w * 1.6, cy + s * 0.05), Point(cx, bottom))
                p.close()
            }, color)
        case .cross:
            let d = s * 0.28
            c.line(from: Point(cx - d, cy - d), to: Point(cx + d, cy + d), color, width: 1.5, roundCaps: true)
            c.line(from: Point(cx - d, cy + d), to: Point(cx + d, cy - d), color, width: 1.5, roundCaps: true)
        case .chevronDown:
            c.stroke(Path { p in
                p.move(Point(cx - s * 0.26, cy - s * 0.12)); p.line(Point(cx, cy + s * 0.14)); p.line(Point(cx + s * 0.26, cy - s * 0.12))
            }, color, width: 1.5)
        case .energy:
            c.stroke(Path { p in
                p.move(Point(cx, cy + s * 0.34)); p.line(Point(cx, cy - s * 0.32))
                p.move(Point(cx - s * 0.26, cy - s * 0.06)); p.line(Point(cx, cy - s * 0.34)); p.line(Point(cx + s * 0.26, cy - s * 0.06))
            }, color, width: 1.5)
        case .chill:
            for a in [0.0, Double.pi / 3, 2 * Double.pi / 3] {
                let dx = cos(a) * s * 0.34, dy = sin(a) * s * 0.34
                c.line(from: Point(cx - dx, cy - dy), to: Point(cx + dx, cy + dy), color, width: 1.4, roundCaps: true)
            }
        case .surprise:
            c.strokeRoundedRect(Rect(cx - s * 0.32, cy - s * 0.32, s * 0.64, s * 0.64), radius: 3, color, width: 1.4)
            for (dx, dy) in [(-0.14, -0.14), (0.14, 0.14), (0, 0)] {
                c.fillCircle(center: Point(cx + s * dx, cy + s * dy), radius: 1.3, color)
            }
        case .check:
            c.stroke(Path { p in
                p.move(Point(cx - s * 0.3, cy + s * 0.02)); p.line(Point(cx - s * 0.08, cy + s * 0.24)); p.line(Point(cx + s * 0.32, cy - s * 0.22))
            }, color, width: 1.6)
        case .swap:
            c.line(from: Point(cx - s * 0.3, cy - s * 0.12), to: Point(cx + s * 0.3, cy - s * 0.12), color, width: 1.4, roundCaps: true)
            c.line(from: Point(cx - s * 0.3, cy + s * 0.14), to: Point(cx + s * 0.3, cy + s * 0.14), color, width: 1.4, roundCaps: true)
            c.fill(Path { p in
                p.move(Point(cx + s * 0.3, cy - s * 0.26)); p.line(Point(cx + s * 0.42, cy - s * 0.12)); p.line(Point(cx + s * 0.3, cy + s * 0.02)); p.close()
            }, color)
        case .speaker, .speakerOff:
            c.fill(Path { p in
                p.move(Point(cx - s * 0.36, cy - s * 0.14)); p.line(Point(cx - s * 0.18, cy - s * 0.14)); p.line(Point(cx + s * 0.04, cy - s * 0.34))
                p.line(Point(cx + s * 0.04, cy + s * 0.34)); p.line(Point(cx - s * 0.18, cy + s * 0.14)); p.line(Point(cx - s * 0.36, cy + s * 0.14)); p.close()
            }, color)
            if self == .speaker {
                c.stroke(Path.arcStroke(center: Point(cx + s * 0.04, cy), radius: s * 0.24, start: -0.9, end: 0.9), color, width: 1.3)
                c.stroke(Path.arcStroke(center: Point(cx + s * 0.04, cy), radius: s * 0.4, start: -0.9, end: 0.9), color, width: 1.3)
            } else {
                c.line(from: Point(cx + s * 0.16, cy - s * 0.16), to: Point(cx + s * 0.42, cy + s * 0.16), color, width: 1.4, roundCaps: true)
                c.line(from: Point(cx + s * 0.16, cy + s * 0.16), to: Point(cx + s * 0.42, cy - s * 0.16), color, width: 1.4, roundCaps: true)
            }
        case .back:
            c.stroke(Path { p in
                p.move(Point(cx + s * 0.14, cy - s * 0.3)); p.line(Point(cx - s * 0.16, cy)); p.line(Point(cx + s * 0.14, cy + s * 0.3))
            }, color, width: 1.6)
        case .list:
            for i in -1...1 {
                c.line(from: Point(cx - s * 0.3, cy + Double(i) * s * 0.26), to: Point(cx + s * 0.3, cy + Double(i) * s * 0.26), color, width: 1.4, roundCaps: true)
            }
        }
    }
}

// MARK: - Buttons

/// A flat text button (spec 1.10): no fill at rest, `row.hover` on hover, `flat.press` pressed, `flat.on` when on.
final class OvButton: View, @unchecked Sendable {
    var title: String { didSet { setNeedsDisplay() } }
    var glyph: OvGlyph? { didSet { setNeedsDisplay() } }
    var isOn = false { didSet { if isOn != oldValue { setNeedsDisplay() } } }
    /// A call to action: lit in the LED blue.
    var prominent = false { didSet { setNeedsDisplay() } }
    var onTap: (() -> Void)?
    private var hovering = false
    private var pressed = false

    init(_ title: String, glyph: OvGlyph? = nil, prominent: Bool = false, onTap: (() -> Void)? = nil) {
        self.title = title; self.glyph = glyph; self.prominent = prominent; self.onTap = onTap
        super.init(frame: Rect(0, 0, 80, 24))
        frame.width = fittingWidth
    }

    nonisolated(unsafe) static let titleStyle = OvStyle.ui(11.5, weight: 500)

    var fittingWidth: Double {
        let t: Double = title.isEmpty ? 0 : OvMetrics.width(title, Self.titleStyle)
        let g: Double = glyph == nil ? 0 : 12 + (title.isEmpty ? 0 : 5)
        return title.isEmpty && glyph != nil ? 26 : 16 + t + g
    }

    func sizeToFit() { frame = Rect(frame.x, frame.y, fittingWidth, frame.height) }

    override var acceptsFirstResponder: Bool { true }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; pressed = false; setNeedsDisplay() }
    override func mouseDown(_ e: MouseEvent) { if e.button == .left { pressed = true; setNeedsDisplay() } }
    override func mouseUp(_ e: MouseEvent) {
        let fire = pressed && bounds.contains(e.location)
        pressed = false
        setNeedsDisplay()
        if fire { onTap?() }
    }
    override func mouseCancelled() { pressed = false; setNeedsDisplay() }
    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.space || e.keyCode == Key.return { onTap?(); return true }
        return false
    }

    override func draw(_ canvas: Canvas) {
        let live = isEnabled
        var fill = Color.clear
        if prominent { fill = OvStyle.blue.withAlpha(pressed ? 0.30 : (hovering && live ? 0.24 : 0.16)) }
        else if pressed { fill = OvStyle.press }
        else if isOn { fill = OvStyle.selected }
        else if hovering && live { fill = OvStyle.hover }
        if fill.a > 0 { canvas.fillRoundedRect(bounds, radius: 6, fill) }
        let label: Color
        if !live { label = Color(1, 1, 1, 0.28) }
        else if prominent { label = OvStyle.blue.lighter(0.25) }
        else { label = Color(1, 1, 1, (hovering || isOn) ? 0.95 : 0.62) }
        let textW = title.isEmpty ? 0 : OvMetrics.width(title, Self.titleStyle)
        let gw = glyph == nil ? 0.0 : 12.0 + (title.isEmpty ? 0 : 5)
        var x = bounds.midX - (textW + gw) / 2
        if let glyph {
            glyph.draw(canvas, in: Rect(x, bounds.midY - 6, 12, 12), color: label)
            x += 17
        }
        if !title.isEmpty {
            canvas.text(title, in: Rect(x, 0, bounds.width - x, bounds.height), style: Self.titleStyle, color: label)
        }
        if isFirstResponder { canvas.strokeRoundedRect(bounds.inset(-1), radius: 7, OvStyle.blue.withAlpha(0.7), width: 1) }
    }
}

// MARK: - Tabs

/// A flat tab group (spec 1.10): a `flat.track` track, radius 8, padding 2; the selected tab is `flat.on`.
final class OvTabs: View, @unchecked Sendable {
    var items: [String] { didSet { setNeedsDisplay() } }
    var selectedIndex: Int { didSet { if selectedIndex != oldValue { setNeedsDisplay() } } }
    var onChange: ((Int) -> Void)?
    private var hoverIndex: Int?

    init(items: [String], selectedIndex: Int = 0, onChange: ((Int) -> Void)? = nil) {
        self.items = items; self.selectedIndex = selectedIndex; self.onChange = onChange
        super.init(frame: Rect(0, 0, 0, 28))
    }

    override var acceptsFirstResponder: Bool { true }
    override var cursor: Cursor { .hand }

    func tabRect(_ i: Int) -> Rect {
        let inner = bounds.inset(2)
        let gap = 2.0
        let w = (inner.width - gap * Double(max(0, items.count - 1))) / Double(max(1, items.count))
        return Rect(inner.x + Double(i) * (w + gap), inner.y, w, inner.height)
    }

    func index(at p: Point) -> Int? {
        for i in items.indices where tabRect(i).contains(p) { return i }
        return nil
    }

    override func mouseMoved(_ e: MouseEvent) {
        let i = index(at: e.location)
        if i != hoverIndex { hoverIndex = i; setNeedsDisplay() }
    }
    override func mouseExited() { hoverIndex = nil; setNeedsDisplay() }
    override func mouseUp(_ e: MouseEvent) {
        guard e.button == .left, let i = index(at: e.location), i != selectedIndex else { return }
        selectedIndex = i
        onChange?(i)
    }
    override func keyDown(_ e: KeyEvent) -> Bool {
        guard !items.isEmpty else { return false }
        switch e.keyCode {
        case Key.left: selectedIndex = max(0, selectedIndex - 1); onChange?(selectedIndex); return true
        case Key.right: selectedIndex = min(items.count - 1, selectedIndex + 1); onChange?(selectedIndex); return true
        default: return false
        }
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 8, OvStyle.trackFill)
        for (i, title) in items.enumerated() {
            let r = tabRect(i)
            let on = i == selectedIndex
            if on { canvas.fillRoundedRect(r, radius: 6, OvStyle.selected) }
            else if i == hoverIndex && isEnabled { canvas.fillRoundedRect(r, radius: 6, OvStyle.hover) }
            canvas.text(title, in: r.inset(Insets(horizontal: 4, vertical: 0)),
                        style: OvStyle.ui(12, weight: on ? 600 : 500, align: .center),
                        color: Color(1, 1, 1, !isEnabled ? 0.28 : (on || i == hoverIndex ? 0.95 : 0.62)))
        }
        if isFirstResponder { canvas.strokeRoundedRect(bounds.inset(-1), radius: 9, OvStyle.blue.withAlpha(0.7), width: 1) }
    }
}

// MARK: - Slider

/// A flat slider (spec 1.10): 4 dp track, 14 dp thumb. `onChange` fires while dragging, `onCommit` once when the
/// drag (or a key press) ends; a slider keeps its position while dragged.
final class OvSlider: View, @unchecked Sendable {
    var minimum: Double
    var maximum: Double
    var step: Double
    /// Fill from the middle of the range (a bipolar slider) instead of from the minimum.
    var fillsFromCenter: Bool
    var onChange: ((Double) -> Void)?
    var onCommit: ((Double) -> Void)?
    private(set) var isDragging = false
    var value: Double { didSet { if value != oldValue { setNeedsDisplay() } } }
    private var hovering = false

    init(minimum: Double, maximum: Double, value: Double, step: Double = 0, fillsFromCenter: Bool = false) {
        self.minimum = minimum; self.maximum = maximum; self.value = value; self.step = step
        self.fillsFromCenter = fillsFromCenter
        super.init(frame: Rect(0, 0, 0, 20))
    }

    override var acceptsFirstResponder: Bool { true }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }

    private var trackRect: Rect { Rect(7, bounds.midY - 2, max(0, bounds.width - 14), 4) }

    func normalized(_ v: Double) -> Double { maximum > minimum ? clamp((v - minimum) / (maximum - minimum), 0, 1) : 0 }

    func value(atX x: Double) -> Double {
        let t = trackRect
        var v = minimum + clamp((x - t.x) / max(1, t.width), 0, 1) * (maximum - minimum)
        if step > 0 { v = minimum + ((v - minimum) / step).rounded() * step }
        return clamp(v, minimum, maximum)
    }

    override func mouseDown(_ e: MouseEvent) {
        guard e.button == .left else { return }
        isDragging = true
        move(to: e.location.x)
    }
    override func mouseDragged(_ e: MouseEvent) { if isDragging { move(to: e.location.x) } }
    override func mouseUp(_ e: MouseEvent) {
        guard isDragging else { return }
        isDragging = false
        setNeedsDisplay()
        onCommit?(value)
    }
    override func mouseCancelled() { isDragging = false }

    private func move(to x: Double) {
        let v = value(atX: x)
        if v != value { value = v; onChange?(v) }
        setNeedsDisplay()
    }

    override func keyDown(_ e: KeyEvent) -> Bool {
        let s = step > 0 ? step : (maximum - minimum) / 20
        switch e.keyCode {
        case Key.left: value = clamp(value - s, minimum, maximum); onChange?(value); onCommit?(value); return true
        case Key.right: value = clamp(value + s, minimum, maximum); onChange?(value); onCommit?(value); return true
        default: return false
        }
    }

    override func draw(_ canvas: Canvas) {
        let t = trackRect
        canvas.fillRoundedRect(t, radius: 2, Color(1, 1, 1, 0.12))
        let n = normalized(value)
        let x = t.x + n * t.width
        let from = fillsFromCenter ? t.midX : t.x
        let f = Rect(min(from, x), t.y, abs(x - from), t.height)
        if f.width > 0 { canvas.fillRoundedRect(f, radius: 2, OvStyle.blue) }
        canvas.fillCircle(center: Point(x, t.midY), radius: 7, isEnabled ? Color(hex: 0xE8EAEE) : Color(hex: 0x6B6F7B))
        if isFirstResponder { canvas.strokeCircle(center: Point(x, t.midY), radius: 9, OvStyle.blue.withAlpha(0.7), width: 1) }
    }
}

// MARK: - Popup menu

/// A select field: shows the current choice; a click opens a custom-drawn menu (rows 28 dp, `panel.card`, `edge`
/// border, radius 10, a green LED dot on the selected row) over the window.
final class OvSelect: View, @unchecked Sendable {
    var items: [String] { didSet { setNeedsDisplay() } }
    var selectedIndex: Int? { didSet { setNeedsDisplay() } }
    /// Shown when nothing is selected.
    var placeholder = ""
    var onSelect: ((Int) -> Void)?
    private var hovering = false

    init(items: [String], selectedIndex: Int? = nil, onSelect: ((Int) -> Void)? = nil) {
        self.items = items; self.selectedIndex = selectedIndex; self.onSelect = onSelect
        super.init(frame: Rect(0, 0, 160, 26))
    }

    override var acceptsFirstResponder: Bool { true }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }
    override func mouseUp(_ e: MouseEvent) { if e.button == .left, bounds.contains(e.location), isEnabled { present() } }
    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.space || e.keyCode == Key.return || e.keyCode == Key.down { present(); return true }
        return false
    }

    var currentTitle: String { selectedIndex.flatMap { items.indices.contains($0) ? items[$0] : nil } ?? placeholder }

    func present() {
        guard let root = window?.rootView, !items.isEmpty else { return }
        let origin = convert(Point(0, bounds.height + 4), to: root)
        let layer = OvMenuLayer(items: items, selected: selectedIndex, anchor: Rect(origin.x, origin.y, max(bounds.width, 160), 0)) { [weak self] i in
            self?.selectedIndex = i
            self?.onSelect?(i)
        }
        layer.frame = root.bounds
        root.addSubview(layer)
        window?.makeFirstResponder(layer)
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 6, hovering && isEnabled ? Color(1, 1, 1, 0.09) : OvStyle.controlFill)
        canvas.text(currentTitle, in: Rect(10, 0, bounds.width - 30, bounds.height), style: OvStyle.ui(12, weight: 500),
                    color: isEnabled ? OvStyle.primary : OvStyle.quiet)
        OvGlyph.chevronDown.draw(canvas, in: Rect(bounds.width - 22, bounds.midY - 6, 12, 12), color: OvStyle.secondary)
        if isFirstResponder { canvas.strokeRoundedRect(bounds.inset(-1), radius: 7, OvStyle.blue.withAlpha(0.7), width: 1) }
    }
}

/// The open menu: a transparent full-window layer that closes on any click outside the card or on Esc.
final class OvMenuLayer: View, @unchecked Sendable {
    let items: [String]
    let selected: Int?
    let anchor: Rect
    let rowHeight = 28.0
    private let choose: (Int) -> Void
    private var hover: Int?
    private var cardRect: Rect = .zero

    init(items: [String], selected: Int?, anchor: Rect, choose: @escaping (Int) -> Void) {
        self.items = items; self.selected = selected; self.anchor = anchor; self.choose = choose
        super.init(frame: .zero)
    }

    override var acceptsFirstResponder: Bool { true }
    override func frameSizeDidChange() { cardRect = computeCard() }

    private func computeCard() -> Rect {
        let widest = items.map { OvMetrics.width($0, OvStyle.ui(12.5)) }.max() ?? 80
        let w = max(anchor.width, widest + 48)
        let h = Double(items.count) * rowHeight + 8
        var x = anchor.x, y = anchor.y
        if y + h > bounds.height - 8 { y = max(8, anchor.y - h - 34) }
        x = clamp(x, 8, max(8, bounds.width - w - 8))
        return Rect(x, y, w, h)
    }

    func rowRect(_ i: Int) -> Rect { Rect(cardRect.x + 4, cardRect.y + 4 + Double(i) * rowHeight, cardRect.width - 8, rowHeight) }
    func row(at p: Point) -> Int? { items.indices.first { rowRect($0).contains(p) } }

    func dismiss() {
        let w = window
        removeFromSuperview()
        _ = w
    }

    override func mouseMoved(_ e: MouseEvent) {
        let i = row(at: e.location)
        if i != hover { hover = i; setNeedsDisplay() }
    }
    override func mouseDown(_ e: MouseEvent) {
        if let i = row(at: e.location) { dismiss(); choose(i) } else { dismiss() }
    }
    override func keyDown(_ e: KeyEvent) -> Bool {
        switch e.keyCode {
        case Key.escape: dismiss(); return true
        case Key.down: hover = min(items.count - 1, (hover ?? (selected ?? -1)) + 1); setNeedsDisplay(); return true
        case Key.up: hover = max(0, (hover ?? (selected ?? items.count)) - 1); setNeedsDisplay(); return true
        case Key.return: if let h = hover { dismiss(); choose(h) } else { dismiss() }; return true
        default: return true
        }
    }

    override func draw(_ canvas: Canvas) {
        cardRect = computeCard()
        canvas.fillRoundedRect(cardRect, radius: 10, OvStyle.card)
        canvas.strokeRoundedRect(cardRect.inset(0.5), radius: 9.5, OvStyle.edge, width: 1)
        for (i, title) in items.enumerated() {
            let r = rowRect(i)
            if i == hover { canvas.fillRoundedRect(r, radius: 6, Color(hex: 0x1D2027)) }
            if i == selected { LEDPainter.draw(canvas, rect: Rect(r.x + 8, r.midY - 3, 6, 6), color: OvStyle.green, on: true, shape: .dot) }
            canvas.text(title, in: Rect(r.x + 22, r.y, r.width - 28, r.height), style: OvStyle.ui(12.5), color: OvStyle.primary)
        }
    }
}

// MARK: - Switch row

/// A label with an optional one-line detail and a flat switch at the right.
final class OvSwitchRow: View, OvSizable, @unchecked Sendable {
    let titleLabel: OvParagraph
    let detailLabel: OvParagraph?
    let toggle = Toggle(frame: Rect(0, 0, 34, 18), isOn: false)
    var onChange: ((Bool) -> Void)? { didSet { toggle.onChange = onChange } }

    init(title: String, detail: String? = nil, titleSize: Double = 12.5) {
        titleLabel = OvParagraph(title, style: OvStyle.ui(titleSize, weight: 600), color: OvStyle.primary)
        detailLabel = detail.map { OvParagraph($0, style: OvStyle.ui(11), color: OvStyle.tertiary) }
        super.init(frame: .zero)
        toggle.onColor = OvStyle.green
        addSubview(titleLabel)
        if let detailLabel { addSubview(detailLabel) }
        addSubview(toggle)
    }

    var isOn: Bool {
        get { toggle.isOn }
        set { if toggle.isOn != newValue { toggle.isOn = newValue } }
    }

    private var textWidth: Double { max(0, bounds.width - 34 - 14) }

    func fittingHeight(width: Double) -> Double {
        let w = max(0, width - 48)
        let t = titleLabel.fittingHeight(width: w) + (detailLabel.map { $0.fittingHeight(width: w) + 2 } ?? 0)
        return max(18, t)
    }

    override func layoutSubviews() {
        let w = textWidth
        let th = titleLabel.fittingHeight(width: w)
        titleLabel.frame = Rect(0, 0, w, th)
        if let d = detailLabel { d.frame = Rect(0, th + 2, w, d.fittingHeight(width: w)) }
        toggle.frame = Rect(bounds.width - 34, 0, 34, 18)
    }
}

// MARK: - System helpers

enum OvSystem {
    /// Opens a web address or a folder with the system's default handler.
    static func open(_ target: String) {
        #if os(Windows)
        let verb = Array("open".utf16) + [0]
        let file = Array(target.utf16) + [0]
        verb.withUnsafeBufferPointer { v in
            file.withUnsafeBufferPointer { f in
                _ = ShellExecuteW(nil, v.baseAddress, f.baseAddress, nil, nil, Int32(SW_SHOWNORMAL))
            }
        }
        #endif
    }
}
