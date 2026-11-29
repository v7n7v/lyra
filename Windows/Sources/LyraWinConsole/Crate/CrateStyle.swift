import Foundation
import LyraCore
import LyraWinUI

// Mac: Views/Crate/CrateStyle.swift + SongTableStyle.swift. The crate's visual vocabulary (crate plan §2 design rules):
// flat surfaces, light only in an LED lens. Colour means something: deck blue / orange is "on that deck", green / amber /
// grey LEDs are fit, RGB is frequency (the mini waveforms); nothing is coloured for decoration. No glow, no halo, no tinted
// rows, no backdrop blur; every fill is opaque or a flat white at low opacity; nothing animates per frame.

enum CrateStyle {
    // Surfaces (spec §1.2): `panel.inner` for the board, `panel.outer` for the strip and cards.
    static let boardFill = Color(hex: 0x121418)
    static let stripFill = Color(hex: 0x15171C)
    static let hairline = Color(1, 1, 1, 0.07)
    static let cardFill = Color(1, 1, 1, 0.045)
    static let cardStroke = Color(1, 1, 1, 0.07)
    static let rowHover = Color(1, 1, 1, 0.05)
    static let rowSelected = Color(1, 1, 1, 0.085)
    static let divider = Color(1, 1, 1, 0.06)
    static let fieldFill = Color(1, 1, 1, 0.06)

    static let primaryText = Color(1, 1, 1, 0.92)
    static let secondaryText = Color(1, 1, 1, 0.60)
    static let tertiaryText = Color(1, 1, 1, 0.38)

    /// Section caption ("FIND", "UP NEXT"): small spaced capitals.
    static var captionStyle: TextStyle { Theme.text(10.5, weight: 600, spacing: 1.0) }

    static func ledColor(_ light: KeyFitLight) -> Color? {
        switch light {
        case .fits: return Theme.ledGreen
        case .lifts: return Theme.ledAmber
        case .clashes: return Color(1, 1, 1, 0.36)
        case .unknown: return nil
        }
    }

    static func ledColor(_ light: AIDJKeyStatus.LED) -> Color {
        switch light {
        case .green: return Theme.ledGreen
        case .amber: return Theme.ledAmber
        case .red: return Theme.ledRed
        case .off: return Color(1, 1, 1, 0.22)
        }
    }

    static func tempoText(_ light: TempoFitLight) -> Color {
        switch light {
        case .green: return Color(hex: 0x4ADE80)
        case .amber: return Color(hex: 0xF5B94A)
        case .grey, .unknown: return tertiaryText
        }
    }

    /// The deck's colour (blue A, orange B).
    static func deckColor(_ deck: DeckID) -> Color { deck == .a ? Theme.accentA : Theme.accentB }
}

// MARK: - Drawing helpers

extension Canvas {
    /// A flat fit light: a 6 dp lens (green fits, amber lifts, grey clashes); `.unknown` draws nothing.
    func fitLight(_ light: KeyFitLight, center: Point, radius: Double = 3, alpha: Double = 1) {
        guard let c = CrateStyle.ledColor(light) else { return }
        fillCircle(center: center, radius: radius, c.withAlpha(c.a * alpha))
    }

    /// A key light with the table's lens: a hollow ring when the key is unknown.
    func keyLight(_ light: KeyFitLight, center: Point, alpha: Double = 1) {
        if light == .unknown {
            strokeCircle(center: center, radius: 3, Color(1, 1, 1, 0.28 * alpha), width: 1)
        } else {
            fitLight(light, center: center, radius: 3.5, alpha: alpha)
        }
    }

    /// A small label on a flat outline ("ON B", "PINNED"): deck-coloured text for a deck, grey otherwise. Right-aligned to
    /// `maxX`, vertically centred in `midY`; returns the rect it used.
    @discardableResult
    func tag(_ text: String, maxX: Double, midY: Double, tint: Color? = nil, height: Double = 17, capsule: Bool = false, alpha: Double = 1) -> Rect {
        let style = Theme.text(9.5, weight: 700, align: .center, spacing: 0.4)
        let w = graphics.measure(text, style).width.rounded(.up) + (capsule ? 16 : 12)
        let r = Rect(maxX - w, midY - height / 2, w, height)
        let line = (tint ?? Color.white).withAlpha((tint == nil ? 0.16 : 0.55) * alpha)
        strokeRoundedRect(r.inset(0.5), radius: capsule ? height / 2 : 5, line, width: 0.75)
        self.text(text, in: r, style: style, color: (tint ?? CrateStyle.secondaryText).withAlpha((tint?.a ?? CrateStyle.secondaryText.a) * alpha))
        return r
    }

    /// A caption (section title).
    func caption(_ text: String, in r: Rect) {
        self.text(text.uppercased(), in: r, style: CrateStyle.captionStyle, color: CrateStyle.tertiaryText)
    }
}

// MARK: - Icons

/// The few glyphs the crate uses, drawn as vector paths (no icon font): flat, 1.4 dp round strokes, no glow.
enum CrateIcon {
    case search, chevronUp, chevronDown, close, plus, ellipsis, expand, collapse, sidebar, wand, pin, pinFilled, minus, arrows

    func draw(_ c: Canvas, in r: Rect, color: Color, width: Double = 1.4) {
        let m = r.center
        let s = min(r.width, r.height) / 2
        func p(_ x: Double, _ y: Double) -> Point { Point(m.x + x * s, m.y + y * s) }
        switch self {
        case .search:
            c.strokeCircle(center: p(-0.15, -0.15), radius: s * 0.5, color, width: width)
            c.line(from: p(0.22, 0.22), to: p(0.6, 0.6), color, width: width, roundCaps: true)
        case .chevronUp:
            c.stroke(Path().move(p(-0.5, 0.2)).line(p(0, -0.3)).line(p(0.5, 0.2)), color, width: width)
        case .chevronDown:
            c.stroke(Path().move(p(-0.5, -0.2)).line(p(0, 0.3)).line(p(0.5, -0.2)), color, width: width)
        case .close:
            c.line(from: p(-0.4, -0.4), to: p(0.4, 0.4), color, width: width, roundCaps: true)
            c.line(from: p(0.4, -0.4), to: p(-0.4, 0.4), color, width: width, roundCaps: true)
        case .plus:
            c.line(from: p(-0.5, 0), to: p(0.5, 0), color, width: width, roundCaps: true)
            c.line(from: p(0, -0.5), to: p(0, 0.5), color, width: width, roundCaps: true)
        case .minus:
            c.line(from: p(-0.5, 0), to: p(0.5, 0), color, width: width, roundCaps: true)
        case .ellipsis:
            for dx in [-0.5, 0, 0.5] { c.fillCircle(center: p(dx, 0), radius: 1.3, color) }
        case .expand:
            c.stroke(Path().move(p(0.1, -0.5)).line(p(0.5, -0.5)).line(p(0.5, -0.1)), color, width: width)
            c.stroke(Path().move(p(-0.1, 0.5)).line(p(-0.5, 0.5)).line(p(-0.5, 0.1)), color, width: width)
            c.line(from: p(0.5, -0.5), to: p(0.1, -0.1), color, width: width, roundCaps: true)
            c.line(from: p(-0.5, 0.5), to: p(-0.1, 0.1), color, width: width, roundCaps: true)
        case .collapse:
            c.stroke(Path().move(p(0.5, -0.1)).line(p(0.1, -0.1)).line(p(0.1, -0.5)), color, width: width)
            c.stroke(Path().move(p(-0.5, 0.1)).line(p(-0.1, 0.1)).line(p(-0.1, 0.5)), color, width: width)
        case .sidebar:
            c.strokeRoundedRect(Rect(m.x - s * 0.6, m.y - s * 0.5, s * 1.2, s), radius: 2, color, width: width)
            c.line(from: p(0.15, -0.5), to: p(0.15, 0.5), color, width: width)
        case .wand:
            c.line(from: p(-0.5, 0.5), to: p(0.25, -0.25), color, width: width + 0.4, roundCaps: true)
            for (dx, dy, r) in [(0.45, -0.45, 0.2), (0.5, 0.1, 0.1), (-0.1, -0.55, 0.1)] {
                c.line(from: p(dx - r, dy), to: p(dx + r, dy), color, width: 1, roundCaps: true)
                c.line(from: p(dx, dy - r), to: p(dx, dy + r), color, width: 1, roundCaps: true)
            }
        case .pin, .pinFilled:
            // A tack: the flared head, the body, the needle.
            let head = Path().move(p(-0.3, -0.6)).line(p(0.3, -0.6)).line(p(0.22, -0.12)).line(p(0.5, 0.1)).line(p(-0.5, 0.1)).line(p(-0.22, -0.12)).close()
            if self == .pinFilled { c.fill(head, color) } else { c.stroke(head, color, width: 1.1) }
            c.line(from: p(0, 0.1), to: p(0, 0.7), color, width: 1.2, roundCaps: true)
        case .arrows:
            c.line(from: p(-0.3, -0.5), to: p(-0.3, 0.5), color, width: width, roundCaps: true)
            c.stroke(Path().move(p(-0.55, -0.25)).line(p(-0.3, -0.5)).line(p(-0.05, -0.25)), color, width: width)
            c.line(from: p(0.3, 0.5), to: p(0.3, -0.5), color, width: width, roundCaps: true)
            c.stroke(Path().move(p(0.05, 0.25)).line(p(0.3, 0.5)).line(p(0.55, 0.25)), color, width: width)
        }
    }
}

// MARK: - Flat buttons

/// A flat icon button (Mac: `FlatIconButton`): a glyph on a soft fill, the lit state a slightly lighter fill.
final class CrateIconButton: View, @unchecked Sendable {
    var icon: CrateIcon { didSet { setNeedsDisplay() } }
    var isOn = false { didSet { setNeedsDisplay() } }
    var help = ""
    var onTap: (@MainActor () -> Void)?
    private var hovering = false
    private var pressed = false

    init(_ icon: CrateIcon, size: Size = Size(26, 24), onTap: (@MainActor () -> Void)? = nil) {
        self.icon = icon
        self.onTap = onTap
        super.init(frame: Rect(0, 0, size.width, size.height))
    }

    override var cursor: Cursor { isEnabled ? .hand : .arrow }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; pressed = false; setNeedsDisplay() }
    override func mouseDown(_ e: MouseEvent) { if e.button == .left { pressed = true; setNeedsDisplay() } }
    override func mouseUp(_ e: MouseEvent) {
        let fire = pressed && bounds.contains(e.location)
        pressed = false
        setNeedsDisplay()
        if fire { MainActor.assumeIsolated { onTap?() } }
    }
    override func mouseCancelled() { pressed = false; setNeedsDisplay() }

    override func draw(_ canvas: Canvas) {
        let fill: Color = isOn ? Theme.flatFillHover : (hovering && isEnabled ? Color(1, 1, 1, 0.07) : Color(1, 1, 1, 0.04))
        canvas.fillRoundedRect(bounds, radius: 6, pressed ? fill.darker(0.15) : fill)
        icon.draw(canvas, in: bounds.inset(Insets(horizontal: (bounds.width - 12) / 2, vertical: (bounds.height - 12) / 2)),
                  color: isEnabled ? (isOn ? Theme.text : CrateStyle.secondaryText) : CrateStyle.tertiaryText)
    }
}

/// A flat text button (Mac: `FlatTextButton`).
final class CrateTextButton: View, @unchecked Sendable {
    var title: String { didSet { setNeedsDisplay() } }
    var icon: CrateIcon?
    var isOn = false { didSet { setNeedsDisplay() } }
    var help = ""
    var onTap: (@MainActor () -> Void)?
    private var hovering = false
    private var pressed = false

    init(_ title: String, icon: CrateIcon? = nil, onTap: (@MainActor () -> Void)? = nil) {
        self.title = title
        self.icon = icon
        self.onTap = onTap
        super.init(frame: Rect(0, 0, 80, 26))
    }

    /// The width the title and glyph need.
    func fittingWidth(_ g: Graphics) -> Double {
        g.measure(title, Theme.text(12, weight: 500)).width.rounded(.up) + 24 + (icon == nil ? 0 : 16)
    }

    override var cursor: Cursor { isEnabled ? .hand : .arrow }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; pressed = false; setNeedsDisplay() }
    override func mouseDown(_ e: MouseEvent) { if e.button == .left { pressed = true; setNeedsDisplay() } }
    override func mouseUp(_ e: MouseEvent) {
        let fire = pressed && bounds.contains(e.location)
        pressed = false
        setNeedsDisplay()
        if fire { MainActor.assumeIsolated { onTap?() } }
    }
    override func mouseCancelled() { pressed = false; setNeedsDisplay() }

    override func draw(_ canvas: Canvas) {
        let fill: Color = isOn ? Theme.flatFillHover : (hovering && isEnabled ? Color(1, 1, 1, 0.09) : Color(1, 1, 1, 0.06))
        canvas.fillRoundedRect(bounds, radius: 6, pressed ? fill.darker(0.15) : fill)
        let color = isEnabled ? CrateStyle.primaryText : CrateStyle.tertiaryText
        var textRect = bounds.inset(Insets(horizontal: 10, vertical: 0))
        if let icon {
            icon.draw(canvas, in: Rect(textRect.x, bounds.midY - 6, 12, 12), color: color, width: 1.3)
            textRect = Rect(textRect.x + 16, textRect.y, textRect.width - 16, textRect.height)
        }
        canvas.text(title, in: textRect, style: Theme.text(12, weight: 500), color: color)
    }
}
