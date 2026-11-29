/// A hardware keycap: dark recessed well, a visible key wall, a top-left chamfer, an embossed legend and an
/// optional LED bar inside the face. Latched keys sit lower than keys at rest; a held key is sunk flush.
/// The three physical states are rendered once into cached layers.
public final class Keycap: View {
    public enum Mode { case momentary, latching }
    public enum VisualState: Int { case rest = 0, latched = 1, pressed = 2 }

    public var legend: String { didSet { invalidateLayers() } }
    public var mode: Mode
    public var ledColor: Color { didSet { setNeedsDisplay() } }
    public var showsLED: Bool { didSet { setNeedsDisplay() } }
    /// Latching keys: the latched state. Setting it does not call `onChange`.
    public var isOn = false { didSet { if isOn != oldValue { setNeedsDisplay() } } }
    /// True while the pointer or Space holds the key down (settable to show the state statically).
    public var isHeldDown = false { didSet { if isHeldDown != oldValue { setNeedsDisplay() } } }
    public var onPress: (() -> Void)?
    public var onRelease: (() -> Void)?
    /// Latching keys: called with the new state after a click.
    public var onChange: ((Bool) -> Void)?

    public static let wellMargin = 5.0
    public static let maxLift = 6.0
    /// Distance of the cap below its resting height for each state (wall height = lift).
    public static func lift(for state: VisualState) -> Double {
        switch state { case .rest: return maxLift; case .latched: return 2; case .pressed: return 0 }
    }

    private var layers: [CachedLayer] = []
    private var hovering = false

    public init(frame: Rect = Rect(0, 0, 120, 64), legend: String, mode: Mode = .momentary, ledColor: Color = Theme.ledGreen,
                showsLED: Bool = true) {
        self.legend = legend; self.mode = mode; self.ledColor = ledColor; self.showsLED = showsLED
        super.init(frame: frame)
        for state in [VisualState.rest, .latched, .pressed] {
            layers.append(CachedLayer { [unowned self] c, size in self.render(c, size, state) })
        }
    }

    public var visualState: VisualState {
        if isHeldDown { return .pressed }
        return mode == .latching && isOn ? .latched : .rest
    }

    public override var acceptsFirstResponder: Bool { true }
    public override var cursor: Cursor { .hand }

    func invalidateLayers() { layers.forEach { $0.invalidate() }; setNeedsDisplay() }
    public override func frameSizeDidChange() { invalidateLayers() }

    /// The face rectangle (the cap's top surface) for a state, in local coordinates.
    public func faceRect(for state: VisualState, size: Size? = nil) -> Rect {
        let s = size ?? bounds.size
        let m = Keycap.wellMargin
        let lift = Keycap.lift(for: state)
        let top = m + (Keycap.maxLift - lift)
        return Rect(m, top, s.width - m * 2 - lift * 0.4, s.height - m * 2 - Keycap.maxLift)
    }

    private func render(_ c: Canvas, _ size: Size, _ state: VisualState) {
        let all = Rect(0, 0, size.width, size.height)
        // Well: the recess in the console panel.
        c.fillRoundedRect(all.inset(0.5), radius: 13, Color(hex: 0x111217))
        c.strokeRoundedRect(all.inset(0.5), radius: 13, Color.black, width: 1.5)
        c.strokeRoundedRect(all.inset(1.5), radius: 12, Color(1, 1, 1, 0.045), width: 1)
        let lift = Keycap.lift(for: state)
        let face = faceRect(for: state, size: size)
        // Key wall: the cap's sides, visible below and to the right of the face (light is top-left).
        if lift > 0 {
            let wall = Rect(face.x, face.y, face.width + lift * 0.4, face.height + lift)
            let wg = Gradient([(0, Color(hex: 0x2E3038)), (0.5, Color(hex: 0x17181D)), (1, Color(hex: 0x07080A))])
            c.fillRoundedRect(wall, radius: 8, .linear(wg, from: Point(0, wall.y), to: Point(0, wall.maxY)))
            // wall edge catching a little light along its lower-right
            c.strokeRoundedRect(wall.inset(0.5), radius: 7.5, Color(0, 0, 0, 0.8), width: 1)
        }
        // Contact shadow on the well floor beneath the cap.
        if lift > 0 {
            let sg = Gradient([(0, Color(0, 0, 0, 0.5)), (1, Color(0, 0, 0, 0))])
            c.fillRect(Rect(face.x + 3, face.maxY + lift, face.width, 3), .linear(sg, from: Point(0, face.maxY + lift), to: Point(0, face.maxY + lift + 3)))
        }
        // Face.
        let path = Path.chamferedRect(face, chamfer: 9, radius: 8)
        let pressed = state == .pressed
        let fg = pressed
            ? Gradient([(0, Color(hex: 0x2D2F36)), (1, Color(hex: 0x24262B))])
            : Gradient([(0, Color(hex: 0x4D4F59)), (0.5, Color(hex: 0x383A42)), (1, Color(hex: 0x2A2C32))])
        c.fill(path, .linear(fg, from: Point(face.x, face.y), to: Point(face.maxX, face.maxY)))
        // Bevel: top-left edges catch light, bottom-right edges fall into shadow.
        let bevel = pressed
            ? Gradient([(0, Color(1, 1, 1, 0.10)), (0.5, Color(1, 1, 1, 0.02)), (1, Color(0, 0, 0, 0.30))])
            : Gradient([(0, Color(1, 1, 1, 0.38)), (0.45, Color(1, 1, 1, 0.07)), (1, Color(0, 0, 0, 0.45))])
        c.stroke(path, .linear(bevel, from: Point(face.x, face.y), to: Point(face.maxX, face.maxY)), width: 1.25, roundJoins: false)
        // Inner top-left chamfer highlight line.
        if !pressed {
            c.line(from: Point(face.x + 1.5, face.y + 9), to: Point(face.x + 9, face.y + 1.5), Color(1, 1, 1, 0.45), width: 1)
        }
        // Embossed legend.
        let legendRect = Rect(face.x, face.y + (showsLED ? -3 : 0), face.width, face.height)
        c.embossedText(legend, in: legendRect, style: Theme.text(15, weight: 650, align: .center), color: Theme.legend)
    }

    public override func prepare(graphics: Graphics, scale: Double) {
        for l in layers { l.size = bounds.size }
        layers[visualState.rawValue].prepare(graphics: graphics, scale: scale)
    }

    public override func draw(_ canvas: Canvas) {
        let state = visualState
        if !isEnabled { canvas.pushOpacity(0.45) }
        layers[state.rawValue].draw(in: canvas)
        let face = faceRect(for: state)
        if showsLED {
            // LED bar inside the face: lit when latched (or momentarily held), otherwise dark.
            let on = mode == .latching ? isOn : isHeldDown
            let bar = Rect(face.midX - 12, face.maxY - 11, 24, 3.5)
            LEDPainter.draw(canvas, rect: bar, color: ledColor, on: on, shape: .bar)
        }
        if hovering && isEnabled && state != .pressed {
            canvas.fill(Path.chamferedRect(face, chamfer: 9, radius: 8), Color(1, 1, 1, 0.045))
        }
        if isFirstResponder {
            canvas.strokeRoundedRect(bounds.inset(0.5), radius: 13, Theme.accentA.withAlpha(0.8), width: 1)
        }
        if !isEnabled { canvas.popOpacity() }
    }

    // MARK: Interaction

    public override func mouseEntered() { hovering = true; setNeedsDisplay() }
    public override func mouseExited() { hovering = false; setNeedsDisplay() }

    private var pressActive = false

    private func press() {
        guard !pressActive else { return }
        pressActive = true
        isHeldDown = true
        onPress?()
    }

    private func release(fire: Bool) {
        guard pressActive else { return }
        pressActive = false
        isHeldDown = false
        if mode == .latching && fire {
            isOn.toggle()
            onChange?(isOn)
        }
        onRelease?()
    }

    public override func mouseDown(_ e: MouseEvent) {
        guard e.button == .left else { return }
        press()
    }

    public override func mouseDragged(_ e: MouseEvent) {
        if pressActive { isHeldDown = bounds.contains(e.location) }
    }

    public override func mouseUp(_ e: MouseEvent) {
        guard e.button == .left else { return }
        release(fire: bounds.contains(e.location))
    }

    public override func mouseCancelled() { release(fire: false) }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        guard e.keyCode == Key.space || e.keyCode == Key.return else { return false }
        if !e.isRepeat { press() }
        return true
    }

    public override func keyUp(_ e: KeyEvent) -> Bool {
        guard e.keyCode == Key.space || e.keyCode == Key.return else { return false }
        release(fire: true)
        return true
    }
}
