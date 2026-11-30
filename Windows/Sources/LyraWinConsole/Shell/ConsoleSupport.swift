import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

final class MainBox<T: AnyObject>: @unchecked Sendable {
    weak var object: T?
    init(_ object: T) { self.object = object }
}

/// Runs `body` on the main thread (after `delay` seconds) with `target`, if it still exists. The UI classes are not
/// Sendable, so they cross the dispatch boundary in a weak box.
func onMain<T: AnyObject>(_ target: T, after delay: Double = 0, _ body: @escaping @MainActor @Sendable (T) -> Void) {
    let box = MainBox(target)
    let work: @Sendable () -> Void = {
        MainActor.assumeIsolated {
            if let t = box.object { body(t) }
        }
    }
    if delay > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    } else {
        DispatchQueue.main.async(execute: work)
    }
}

/// A line of text for readouts that change while playing (countdowns, clocks, rates): it is rasterized into the window's snapshot
/// like a static view and, when its text, colour or size changes, repaints only its own small region (`cachesDynamicContent`),
/// so it is not drawn at all on frames where it did not change and never re-renders the whole snapshot. The text layout is cached
/// by the text engine.
final class DynamicText: View {
    var text: String { didSet { if text != oldValue { setNeedsDisplay() } } }
    var style: TextStyle { didSet { setNeedsDisplay() } }
    var color: Color { didSet { if color != oldValue { setNeedsDisplay() } } }
    var ellipsis = true

    override var dynamicContentKey: Int? {
        var h = Hasher()
        h.combine(text); h.combine(style); h.combine(color.r); h.combine(color.g); h.combine(color.b); h.combine(color.a)
        h.combine(isEnabled); h.combine(ellipsis); h.combine(bounds.width); h.combine(bounds.height); h.combine(alpha)
        return h.finalize()
    }

    init(_ text: String = "", style: TextStyle, color: Color, frame: Rect = .zero) {
        self.text = text; self.style = style; self.color = color
        super.init(frame: frame)
        isHitTestable = false
        isDynamic = true
        cachesDynamicContent = true
    }

    override func draw(_ canvas: Canvas) {
        canvas.text(text, in: bounds, style: style, color: isEnabled ? color : color.withAlpha(0.45), ellipsis: ellipsis)
    }
}

/// Meter ballistics (spec §1.9): instant attack, release `level × 0.82` per 60 Hz frame.
struct MeterSmoother {
    private(set) var level = 0.0
    mutating func feed(_ raw: Double, dt: Double) -> Double {
        let r = min(1, max(0, raw))
        let decayed = level * pow(0.82, max(0, dt) * 60)
        level = max(r, decayed)
        if level < 0.002 { level = 0 }
        return level
    }
}

/// Splits `text` into lines no wider than `width` (the text engine draws one line at a time).
func wrapLines(_ text: String, style: TextStyle, width: Double, graphics: Graphics) -> [String] {
    var lines: [String] = []
    var current = ""
    for word in text.split(separator: " ", omittingEmptySubsequences: true) {
        let candidate = current.isEmpty ? String(word) : current + " " + word
        if graphics.measure(candidate, style).width <= width || current.isEmpty {
            current = candidate
        } else {
            lines.append(current)
            current = String(word)
        }
    }
    if !current.isEmpty { lines.append(current) }
    return lines
}

/// The console controls other regions (and Learn Lyra's spotlight) need to point at.
public enum ConsoleAnchor: Hashable, Sendable {
    case headerAIDJKey, headerStrip, headerMaster, headerRecord, headerCast, headerMenu
    case mixerAIDJKey, mixerCrossfader
    case deckCard(DeckID), deckPlatter(DeckID), deckPlay(DeckID), deckSync(DeckID), deckPitch(DeckID)
    case deckBPM(DeckID), deckHotCues(DeckID), deckEffectKey(DeckID), deckProgress(DeckID)
    /// The effects tray (Learn Lyra's FX strip), and the XY pad, which Deck A's tray stands for (the pad is in the menu).
    case deckFX(DeckID), xyPad
}

/// A view that can say where it sits for `ConsoleAnchor`s (window coordinates).
@MainActor
protocol ConsoleAnchored: AnyObject {
    func anchorFrames() -> [(ConsoleAnchor, Rect)]
}

extension View {
    /// The console's popup layer (menus and popovers above everything), found by walking up the tree.
    var popups: PopupLayer? {
        var v: View? = self
        while let c = v {
            if let root = c as? ConsoleRootView { return root.popupLayer }
            v = c.superview
        }
        return nil
    }

    /// This view's frame in window coordinates.
    var windowFrame: Rect {
        let o = convertToWindow(.zero)
        return Rect(o.x, o.y, bounds.width, bounds.height)
    }
}

extension Keycap {
    /// Makes the key a plain push button: `action` runs on a click (released inside the key), and the key shows
    /// `latched()` as its resting state (a key that is lit by the model, never by the click itself).
    func setClickAction(latched: @escaping () -> Bool = { false }, _ action: @escaping () -> Void) {
        mode = .latching
        isOn = latched()
        onChange = { [unowned self] _ in
            self.isOn = latched()
            action()
        }
    }
}

/// A flat square icon button (the header's Cast and ⋯): a quiet outline; the icon lights with its LED colour.
final class IconButton: View {
    enum Icon { case cast, more }
    let icon: Icon
    var tint: Color? { didSet { if tint != oldValue { setNeedsDisplay() } } }
    var onTap: (() -> Void)?
    private var hovering = false
    private var pressed = false

    init(icon: Icon, frame: Rect = Rect(0, 0, 36, 36)) {
        self.icon = icon
        super.init(frame: frame)
    }

    override var acceptsFirstResponder: Bool { true }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }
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
        let r = bounds
        let lit = tint != nil
        let fill = Color(1, 1, 1, pressed ? 0.12 : hovering ? 0.08 : lit ? 0.09 : 0.04)
        canvas.fillRoundedRect(r, radius: 10, fill)
        canvas.strokeRoundedRect(r.inset(0.5), radius: 9.5, Color(1, 1, 1, lit ? 0.16 : 0.10), width: 1)
        let color = tint ?? Color(1, 1, 1, 0.72)
        let c = r.center
        switch icon {
        case .more:
            for dx in [-6.0, 0, 6.0] { canvas.fillCircle(center: Point(c.x + dx, c.y), radius: 1.7, color) }
        case .cast:
            // A screen with its lower-left corner open and three broadcast arcs in it.
            let p = Path()
            p.move(Point(c.x - 3, c.y + 5)).line(Point(c.x + 8, c.y + 5)).line(Point(c.x + 8, c.y - 6))
            p.line(Point(c.x - 8, c.y - 6)).line(Point(c.x - 8, c.y - 3))
            canvas.stroke(p, color, width: 1.5)
            for rad in [3.0, 6.0, 9.0] {
                let a = Path.arcStroke(center: Point(c.x - 8, c.y + 5), radius: rad, start: -Double.pi / 2, end: 0)
                canvas.stroke(a, color, width: 1.5)
            }
            canvas.fillCircle(center: Point(c.x - 7.2, c.y + 4.2), radius: 1.1, color)
        }
        if isFirstResponder { canvas.strokeRoundedRect(r.inset(-1.5), radius: 11.5, Theme.accentA.withAlpha(0.7), width: 1) }
    }
}
