import Foundation
import LyraCore
import LyraWinUI

// TODO(windows): these numbers duplicate Core's `LyraStyle` (Palette, ControlStyle recipes: keycap, LED, panel, slot ticks). Read them
// from LyraStyle in a separate commit whose screenshots (OverlayScreenshotTests, docs/images) are unchanged; add the
// "LyraStyle" product to the LyraWinConsole target then.
/// The console's colour tokens (Windows/docs/ui-spec.md §1.2) and the small drawing helpers shared by the
/// header, the decks and the mixer. Light comes only from LEDs and stays inside them: nothing here glows.
enum Style {
    // Surfaces
    static let windowBackground = Color(hex: 0x0D0E11)
    static let panelCard = Color(hex: 0x1B1E24)
    static let panelOuter = Color(hex: 0x15171C)
    static let panelInner = Color(hex: 0x121418)
    static let panelTray = Color(hex: 0x171A1F)
    static let hairline = Color(hex: 0x2A2D34)
    static let edge = Color(hex: 0x3A3F48)
    static let wellDeep = Color(hex: 0x060708)
    static let field = Color(hex: 0x0C0D10)
    static let rowSelected = Color(hex: 0x1D2027)

    // Text
    static let textTitle = Color(hex: 0xF2F4F7)
    static let textPrimary = Color(hex: 0xE8EAEE)
    static let textSecondary = Color(hex: 0x9AA0AA)
    static let textTertiary = Color(hex: 0x7B818B)
    static let textQuiet = Color(hex: 0x646A74)
    static let legend = Color(hex: 0xD9DCE2)

    // Deck and LED colours
    static let deckA = Color(hex: 0x7AB8FA)       // HardwareTheme StudioPalette.deckA (0.48, 0.72, 0.98)
    static let deckB = Color(hex: 0xEBB87A)       // StudioPalette.deckB (0.92, 0.72, 0.48)
    static let deckADim = Color(hex: 0x5280C2)    // StudioPalette.deckASoft
    static let deckBDim = Color(hex: 0xAD855C)    // StudioPalette.deckBSoft
    static let deckAProgress = Color(hex: 0x7AB8FA)
    static let deckBProgress = Color(hex: 0xEBB87A)
    static let ledGreen = Color(hex: 0x23D36A)
    static let ledAmber = Color(hex: 0xFFB020)
    static let ledRed = Color(hex: 0xFF2E47)
    static let ledBlue = Color(hex: 0x3B9CFF)
    static let ledGrey = Color(hex: 0x6B7079)

    /// The deck's LED lens (a lit dot or key LED), as opposed to its accent colour.
    static func deckLED(_ id: DeckID) -> Color { id == .a ? ledBlue : ledAmber }
    static func deck(_ id: DeckID) -> Color { id == .a ? deckA : deckB }
    static func deckProgress(_ id: DeckID) -> Color { id == .a ? deckAProgress : deckBProgress }
    static func deckDim(_ id: DeckID) -> Color { id == .a ? deckADim : deckBDim }

    /// The lit legend of a key whose LED is on: the LED colour mixed 78 % with white 22 %.
    static func litLegend(_ led: Color) -> Color { led.mixed(with: .white, 0.22) }

    // Fonts
    static let displayFamily = "Segoe UI Variable Display"
    static let textFamily = "Segoe UI Variable Text"
    /// Tabular numerals: Cascadia Mono (Windows 11), resolved to Consolas by Graphics when it is not installed.
    static let monoFamily = Graphics.numeralFamily

    static func ui(_ size: Double, weight: Int = 400, align: TextAlign = .leading, spacing: Double = 0) -> TextStyle {
        TextStyle(family: size >= 16 ? displayFamily : textFamily, size: size, weight: weight, align: align, letterSpacing: spacing)
    }
    static func mono(_ size: Double, weight: Int = 600, align: TextAlign = .leading) -> TextStyle {
        TextStyle(family: monoFamily, size: size, weight: weight, align: align)
    }
    /// Big tabular numerals (the platter time, the BPM readout).
    static func numerals(_ size: Double, weight: Int = 700, align: TextAlign = .leading) -> TextStyle {
        TextStyle(family: monoFamily, size: size, weight: weight, align: align)
    }

    // Drawing helpers

    /// A capsule readout (deck chip, BPM pill, channel badge): `panel.inner` fill and a hairline.
    static func drawPill(_ c: Canvas, _ r: Rect, fill: Color = panelInner, border: Color = hairline) {
        c.fillRoundedRect(r, radius: r.height / 2, fill)
        c.strokeRoundedRect(r.inset(0.5), radius: r.height / 2 - 0.5, border, width: 1)
    }

    /// A recessed readout window (the header strip and master block).
    static func drawRecess(_ c: Canvas, _ r: Rect, radius: Double) {
        c.fillRoundedRect(r, radius: radius, Color(hex: 0x0E0F13))
        let rim = Gradient([(0, Color(0, 0, 0, 0.8)), (1, Color(1, 1, 1, 0.09))])
        c.strokeRoundedRect(r.inset(0.5), radius: radius - 0.5, .linear(rim, from: Point(r.x, r.y), to: Point(r.x, r.maxY)), width: 1)
    }

    /// Whole seconds as "1:41".
    static func clock(_ seconds: Double) -> String { DeckClockText.clock(seconds) }
}

/// A line of text with a cached layout. Static unless `isDynamic` is set by the owner.
final class TextView: View {
    var text: String { didSet { if text != oldValue { setNeedsDisplay() } } }
    var style: TextStyle { didSet { if style != oldValue { setNeedsDisplay() } } }
    var color: Color { didSet { if color != oldValue { setNeedsDisplay() } } }
    var ellipsis = true

    init(_ text: String = "", style: TextStyle, color: Color, frame: Rect = .zero) {
        self.text = text; self.style = style; self.color = color
        super.init(frame: frame)
        isHitTestable = false
    }

    override func draw(_ canvas: Canvas) {
        canvas.text(text, in: bounds, style: style, color: isEnabled ? color : color.withAlpha(0.45), ellipsis: ellipsis)
    }
}

/// A view that draws itself through a closure (small one-off chrome). Static (cached with the window snapshot).
final class DrawView: View {
    var drawing: (Canvas, Rect) -> Void
    var hitTestable: Bool { get { isHitTestable } set { isHitTestable = newValue } }

    init(frame: Rect = .zero, hitTestable: Bool = false, _ drawing: @escaping (Canvas, Rect) -> Void) {
        self.drawing = drawing
        super.init(frame: frame)
        isHitTestable = hitTestable
    }

    override func draw(_ canvas: Canvas) { drawing(canvas, bounds) }
}

/// Vector icon glyphs for keycap legends and flat icon buttons (spec §1.3: legends are paths, not font glyphs).
enum Glyph {
    static func play(in r: Rect) -> Path {
        let p = Path()
        p.move(Point(r.minX + r.width * 0.12, r.minY)).line(Point(r.maxX, r.midY)).line(Point(r.minX + r.width * 0.12, r.maxY))
        return p.close()
    }
    static func pauseBars(in r: Rect) -> [Rect] {
        let w = r.width * 0.30
        return [Rect(r.minX + r.width * 0.08, r.minY, w, r.height), Rect(r.maxX - r.width * 0.08 - w, r.minY, w, r.height)]
    }
    static func headphones(in r: Rect) -> Path {
        let p = Path()
        let cx = r.midX
        let rad = r.width / 2 - 1
        p.move(Point(r.minX + 1, r.midY + 2))
        p.arc(to: Point(r.maxX - 1, r.midY + 2), rx: rad, ry: rad + 1, clockwise: true)
        return p
    }
    static func sliders(in r: Rect) -> ([Point], [Point]) {
        (
            [Point(r.minX, r.minY + 2), Point(r.maxX, r.minY + 2), Point(r.minX, r.midY), Point(r.maxX, r.midY), Point(r.minX, r.maxY - 2), Point(r.maxX, r.maxY - 2)],
            [Point(r.minX + r.width * 0.65, r.minY + 2), Point(r.minX + r.width * 0.3, r.midY), Point(r.minX + r.width * 0.7, r.maxY - 2)]
        )
    }
}
