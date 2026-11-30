import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// The deck's one effect key (Mac: `DeckEffectKey`): a keycap with two zones. The main area switches the effect on and
/// off (its LED shows which, and the name is backlit while on); a chevron zone on the right edge, behind a hairline
/// divider, opens the effect menu. Pressing either zone sinks the whole key. The separate FX ON key is gone.
public final class DeckEffectKey: View {
    /// The chevron zone's width (Mac: `DeckEffectKey.chevronZoneWidth`).
    public static let chevronZoneWidth = 32.0

    public enum Zone: Equatable { case toggle, menu }

    let cap: Keycap
    private let ledColor: Color
    /// Called when a click ends on the main area / on the chevron zone.
    var onToggle: (() -> Void)?
    var onMenu: (() -> Void)?

    /// The effect's name and the detail line ("½ beat · tap to switch on").
    var title = "" { didSet { if title != oldValue { cap.invalidateLayers() } } }
    var detail = "" { didSet { if detail != oldValue { cap.invalidateLayers() } } }
    /// The effect is on: the key sits latched with its LED lit.
    var isOn = false {
        didSet { if isOn != oldValue { cap.isOn = isOn; cap.ledIsOn = isOn; cap.invalidateLayers() } }
    }
    /// The effect menu is open (the chevron brightens).
    var isMenuOpen = false { didSet { if isMenuOpen != oldValue { cap.invalidateLayers() } } }

    private var pressedZone: Zone?

    init(ledColor: Color) {
        self.ledColor = ledColor
        cap = Keycap(legend: "", mode: .latching, ledColor: ledColor, showsLED: true, style: .tight)
        super.init(frame: .zero)
        cap.isHitTestable = false
        cap.drawsFocusRing = false
        cap.ledIsOn = false
        cap.faceContent = { [unowned self] c, face, _ in self.drawFace(c, face) }
        addSubview(cap)
    }

    public override func layoutSubviews() { cap.frame = bounds; if cap.isEnabled != isEnabled { cap.isEnabled = isEnabled } }
    public override var cursor: Cursor { .hand }

    /// Which zone a point (local coordinates) is in.
    func zone(at p: Point) -> Zone {
        p.x >= bounds.width - KeycapStyle.tight.wellMargin - Self.chevronZoneWidth ? .menu : .toggle
    }

    private func drawFace(_ c: Canvas, _ f: Rect) {
        let textW = f.width - Self.chevronZoneWidth - 16
        c.embossedText(title, in: Rect(f.x + 14, f.y + 1, textW, 18), style: Style.ui(15, weight: 700),
                       color: isOn ? Style.litLegend(ledColor) : Style.legend)
        c.text(detail, in: Rect(f.x + 14, f.y + 17, textW, 14), style: Style.ui(10.5, weight: 500), color: Style.textSecondary)
        let divX = f.maxX - Self.chevronZoneWidth
        c.fillRect(Rect(divX, f.y + 9, 1, max(0, f.height - 22)), Color(1, 1, 1, 0.14))
        // The chevron: a small "v".
        let cx = divX + 1 + (Self.chevronZoneWidth - 1) / 2, cy = f.y + (f.height - 6) / 2
        let color = Color(1, 1, 1, isMenuOpen ? 0.95 : 0.6)
        let p = Path()
        p.move(Point(cx - 4, cy)).line(Point(cx, cy + 4)).line(Point(cx + 4, cy))
        c.stroke(p, color, width: 1.6)
    }

    // MARK: Interaction

    public override func mouseDown(_ e: MouseEvent) {
        guard e.button == .left, isEnabled else { return }
        pressedZone = zone(at: e.location)
        cap.isHeldDown = true
    }

    public override func mouseDragged(_ e: MouseEvent) {
        if pressedZone != nil { cap.isHeldDown = bounds.contains(e.location) }
    }

    public override func mouseUp(_ e: MouseEvent) {
        guard e.button == .left, let zone = pressedZone else { return }
        pressedZone = nil
        cap.isHeldDown = false
        guard bounds.contains(e.location) else { return }
        // The click counts in the zone it began in.
        if zone == .toggle { onToggle?() } else { onMenu?() }
    }

    public override func mouseCancelled() { pressedZone = nil; cap.isHeldDown = false }
}
