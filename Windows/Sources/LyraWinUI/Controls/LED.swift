/// LED painting shared by the LED view and keycap indicators. Light never leaves the lens: no glow, no halo,
/// no bloom. A lit LED is a brighter, slightly gradient fill inside a dark recessed bezel.
public enum LEDPainter {
    public enum Shape { case dot, bar }

    public static func draw(_ c: Canvas, rect r: Rect, color: Color, on: Bool, shape: Shape) {
        switch shape {
        case .dot:
            let radius = min(r.width, r.height) / 2
            let ctr = r.center
            // Bezel and recess.
            c.fillCircle(center: ctr, radius: radius, Color(hex: 0x050608))
            c.strokeCircle(center: ctr, radius: radius - 0.5, Color(1, 1, 1, 0.07), width: 1)
            let lens = radius - 1.6
            if on {
                let g = Gradient([(0, color.lighter(0.45)), (0.55, color), (1, color.darker(0.28))])
                c.fillCircle(center: ctr, radius: lens, .radial(g, center: Point(ctr.x - lens * 0.3, ctr.y - lens * 0.35), rx: lens * 1.5, ry: lens * 1.5))
            } else {
                let dim = color.darker(0.82)
                c.fillCircle(center: ctr, radius: lens, dim)
                // inner shadow from the top-left bezel
                let g = Gradient([(0, Color(0, 0, 0, 0.55)), (1, Color(0, 0, 0, 0))])
                c.withClip(Rect(ctr.x - lens, ctr.y - lens, lens * 2, lens * 2)) {
                    c.fillCircle(center: ctr, radius: lens, .linear(g, from: Point(ctr.x - lens, ctr.y - lens), to: Point(ctr.x, ctr.y)))
                }
            }
        case .bar:
            let rad = min(r.width, r.height) / 2
            c.fillRoundedRect(r.inset(-1), radius: rad + 1, Color(hex: 0x050608, alpha: 0.9))
            if on {
                let g = Gradient([(0, color.lighter(0.4)), (1, color)])
                c.fillRoundedRect(r, radius: rad, .linear(g, from: Point(r.x, r.y), to: Point(r.x, r.maxY)))
            } else {
                c.fillRoundedRect(r, radius: rad, color.darker(0.78))
            }
        }
    }
}

public final class LED: View {
    public var color: Color { didSet { setNeedsDisplay() } }
    public var isOn: Bool { didSet { if isOn != oldValue { setNeedsDisplay() } } }
    public var shape: LEDPainter.Shape { didSet { setNeedsDisplay() } }

    public init(frame: Rect = Rect(0, 0, 12, 12), color: Color = Theme.ledGreen, isOn: Bool = false, shape: LEDPainter.Shape = .dot) {
        self.color = color; self.isOn = isOn; self.shape = shape
        super.init(frame: frame)
        isHitTestable = false
    }

    public override func draw(_ canvas: Canvas) {
        LEDPainter.draw(canvas, rect: bounds, color: color, on: isOn, shape: shape)
    }
}
