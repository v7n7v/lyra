/// The physical proportions of a keycap: how much well surrounds it and how tall its wall stands.
public struct KeycapStyle: Equatable, Sendable {
    public var wellMargin: Double
    /// Wall height at rest (the face sits this far above the well floor).
    public var maxLift: Double
    /// Wall height of a latched key.
    public var latchedLift: Double
    public var wellRadius: Double
    public var faceRadius: Double
    public var chamfer: Double
    public var legendSize: Double
    public init(wellMargin: Double, maxLift: Double, latchedLift: Double, wellRadius: Double, faceRadius: Double,
                chamfer: Double, legendSize: Double) {
        self.wellMargin = wellMargin; self.maxLift = maxLift; self.latchedLift = latchedLift
        self.wellRadius = wellRadius; self.faceRadius = faceRadius; self.chamfer = chamfer; self.legendSize = legendSize
    }
    /// Deck, mixer and header keys.
    public static let standard = KeycapStyle(wellMargin: 5, maxLift: 6, latchedLift: 2, wellRadius: 13, faceRadius: 8, chamfer: 9, legendSize: 15)
    /// Deck and mixer keys whose box is the whole key (the well hugs it): 44 to 58 dp tall.
    public static let tight = KeycapStyle(wellMargin: 3, maxLift: 5, latchedLift: 2, wellRadius: 12, faceRadius: 9, chamfer: 8, legendSize: 14)
    /// Small keys (SYNC, CUE, the folded deck line, row keys).
    public static let small = KeycapStyle(wellMargin: 3, maxLift: 4, latchedLift: 1, wellRadius: 9, faceRadius: 6, chamfer: 6, legendSize: 11.5)
}

/// A hardware keycap: dark recessed well, a visible key wall, a top-left chamfer, an embossed legend and an
/// optional LED bar inside the face. Latched keys sit lower than keys at rest; a held key is sunk flush.
/// The three physical states are rendered once into cached layers.
public final class Keycap: View {
    public enum Mode { case momentary, latching }
    public enum VisualState: Int { case rest = 0, latched = 1, pressed = 2 }

    public var legend: String { didSet { if legend != oldValue { invalidateLayers() } } }
    public var mode: Mode
    public var ledColor: Color { didSet { if ledColor != oldValue { setNeedsDisplay() } } }
    public var showsLED: Bool { didSet { if showsLED != oldValue { setNeedsDisplay() } } }
    /// Latching keys: the latched state. Setting it does not call `onChange`.
    public var isOn = false { didSet { if isOn != oldValue { setNeedsDisplay() } } }
    /// True while the pointer or Space holds the key down (settable to show the state statically).
    public var isHeldDown = false { didSet { if isHeldDown != oldValue { setNeedsDisplay() } } }
    public var onPress: (() -> Void)?
    public var onRelease: (() -> Void)?
    /// Called on a click: the pointer (or Space) was released while still inside the key.
    public var onClick: (() -> Void)?
    /// Overrides the LED: nil = lit while latched (or while held, for momentary keys).
    public var ledIsOn: Bool? { didSet { if ledIsOn != oldValue { setNeedsDisplay() } } }
    /// Latching keys: called with the new state after a click.
    public var onChange: ((Bool) -> Void)?

    public static let wellMargin = KeycapStyle.standard.wellMargin
    public static let maxLift = KeycapStyle.standard.maxLift
    /// Distance of the cap below its resting height for each state (wall height = lift).
    public static func lift(for state: VisualState) -> Double { lift(for: state, style: .standard) }
    public static func lift(for state: VisualState, style: KeycapStyle) -> Double {
        switch state { case .rest: return style.maxLift; case .latched: return style.latchedLift; case .pressed: return 0 }
    }

    /// Proportions (well, wall, radii). `.small` for keys under about 40 dp tall.
    public var style: KeycapStyle { didSet { if style != oldValue { invalidateLayers() } } }
    /// Draws the face content (instead of the text legend), in face-local coordinates of the given state's face
    /// rectangle. Part of the cached layer: call `invalidateLayers()` when what it draws changes.
    public var faceContent: ((Canvas, Rect, VisualState) -> Void)? { didSet { invalidateLayers() } }
    /// Lit legend: tints the text legend (the LED colour mixed with white); nil = the normal legend colour.
    public var legendTint: Color? { didSet { if legendTint != oldValue { invalidateLayers() } } }
    /// Text legend size; nil = the style's.
    public var legendSize: Double? { didSet { if legendSize != oldValue { invalidateLayers() } } }
    /// Draws a keyboard-focus ring (off for keys that are driven by other means).
    public var drawsFocusRing = true

    private var layers: [CachedLayer] = []
    private var hovering = false

    public init(frame: Rect = Rect(0, 0, 120, 64), legend: String, mode: Mode = .momentary, ledColor: Color = Theme.ledGreen,
                showsLED: Bool = true, style: KeycapStyle = .standard) {
        self.legend = legend; self.mode = mode; self.ledColor = ledColor; self.showsLED = showsLED; self.style = style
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

    public func invalidateLayers() { layers.forEach { $0.invalidate() }; setNeedsDisplay() }
    public override func frameSizeDidChange() { invalidateLayers() }

    /// The face rectangle (the cap's top surface) for a state, in local coordinates.
    public func faceRect(for state: VisualState, size: Size? = nil) -> Rect {
        let s = size ?? bounds.size
        let m = style.wellMargin
        let lift = Keycap.lift(for: state, style: style)
        let top = m + (style.maxLift - lift)
        return Rect(m, top, s.width - m * 2 - lift * 0.4, s.height - m * 2 - style.maxLift)
    }

    private func render(_ c: Canvas, _ size: Size, _ state: VisualState) {
        let all = Rect(0, 0, size.width, size.height)
        let fr = style.faceRadius
        // Well: the recess cut into the panel (HardwareSurface.well), the panel's light catching its lower lip.
        c.fillRoundedRect(all.inset(0.5), radius: style.wellRadius, Color(hex: 0x050607))
        let lip = Gradient([(0, Color(0, 0, 0, 0.8)), (1, Color(1, 1, 1, 0.10))])
        c.strokeRoundedRect(all.inset(0.5), radius: style.wellRadius, .linear(lip, from: Point(0, 0), to: Point(0, size.height)), width: 1)
        let lift = Keycap.lift(for: state, style: style)
        let face = faceRect(for: state, size: size)
        // Contact shadows on the well floor: fixed shapes, tight and dark then wide and faint (never a blur).
        if lift > 0 {
            let wallShape = Rect(face.x, face.y, face.width, face.height + lift)
            c.fillRoundedRect(wallShape.offsetBy(0, lift * 0.55 + 1.2), radius: fr, Color(0, 0, 0, 0.22))
            c.fillRoundedRect(wallShape.offsetBy(0, 1), radius: fr, Color(0, 0, 0, 0.5))
            // The wall: the key's side, in shade (light from the top-left).
            let wg = Gradient([(0, Color(hex: 0x07080A)), (1, Color(hex: 0x141518))])
            c.fillRoundedRect(wallShape, radius: fr, .linear(wg, from: Point(0, wallShape.y), to: Point(0, wallShape.maxY)))
            c.strokeRoundedRect(wallShape.inset(0.4), radius: fr - 0.4, Color(0, 0, 0, 0.9), width: 0.75)
        }
        // Face: matte rubber, a soft top-to-bottom body, a faint side-to-side shade and a top sheen.
        let pressed = state == .pressed
        let fg = Gradient([(0, Color(hex: 0x434650)), (0.5, Color(hex: 0x30323A)), (1, Color(hex: 0x23242A))])
        c.fillRoundedRect(face, radius: fr, .linear(fg, from: Point(0, face.y), to: Point(0, face.maxY)))
        let side = Gradient([(0, Color(1, 1, 1, 0.035)), (1, Color(0, 0, 0, 0.13))])
        c.fillRoundedRect(face, radius: fr, .linear(side, from: Point(face.x, 0), to: Point(face.maxX, 0)))
        let sheen = Gradient([(0, Color(1, 1, 1, 0.07)), (1, Color(1, 1, 1, 0))])
        c.fillRoundedRect(face, radius: fr, .linear(sheen, from: Point(0, face.y), to: Point(0, face.midY)))
        if pressed {
            c.fillRoundedRect(face, radius: fr, Color(0, 0, 0, 0.14))
            let top = Gradient([(0, Color(0, 0, 0, 0.5)), (1, Color(0, 0, 0, 0))])
            c.fillRoundedRect(face, radius: fr, .linear(top, from: Point(0, face.y), to: Point(0, face.y + face.height * 0.34)))
            let left = Gradient([(0, Color(0, 0, 0, 0.32)), (1, Color(0, 0, 0, 0))])
            c.fillRoundedRect(face, radius: fr, .linear(left, from: Point(face.x, 0), to: Point(face.x + face.width * 0.16, 0)))
        } else if state == .latched {
            let top = Gradient([(0, Color(0, 0, 0, 0.22)), (1, Color(0, 0, 0, 0))])
            c.fillRoundedRect(face, radius: fr, .linear(top, from: Point(0, face.y), to: Point(0, face.y + face.height * 0.22)))
        }
        // Top-left chamfer: a stroke from light to dark along the diagonal (quieter when sunk).
        let bevel = pressed
            ? Gradient([(0, Color(1, 1, 1, 0.14)), (0.5, Color(1, 1, 1, 0.02)), (1, Color(0, 0, 0, 0.58))])
            : Gradient([(0, Color(1, 1, 1, 0.34)), (0.5, Color(1, 1, 1, 0.06)), (1, Color(0, 0, 0, 0.58))])
        c.strokeRoundedRect(face.inset(0.5), radius: fr - 0.5, .linear(bevel, from: Point(face.x, face.y), to: Point(face.maxX, face.maxY)), width: 1)
        if let faceContent {
            faceContent(c, face, state)
        } else {
            // Embossed legend.
            let legendRect = Rect(face.x, face.y + (showsLED ? -3 : 0), face.width, face.height)
            c.embossedText(legend, in: legendRect,
                           style: Theme.text(legendSize ?? style.legendSize, weight: 650, align: .center),
                           color: legendTint ?? Theme.legend)
        }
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
            let on = ledIsOn ?? (mode == .latching ? isOn : isHeldDown)
            let small = style.maxLift < 5
            let bar = small ? Rect(face.midX - 8, face.maxY - 6, 16, 2.5) : Rect(face.midX - 12, face.maxY - (style.maxLift < 6 ? 9 : 11), 24, 3.5)
            LEDPainter.draw(canvas, rect: bar, color: ledColor, on: on, shape: .bar)
        }
        if hovering && isEnabled && state != .pressed {
            canvas.fillRoundedRect(face, radius: style.faceRadius, Color(1, 1, 1, 0.045))
        }
        if isFirstResponder && drawsFocusRing {
            canvas.strokeRoundedRect(bounds.inset(0.5), radius: style.wellRadius, Theme.accentA.withAlpha(0.8), width: 1)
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
        if fire { onClick?() }
        if mode == .latching && fire {
            isOn.toggle()
            onChange?(isOn)
        }
        onRelease?()
    }

    /// Right-click, with the pointer in local coordinates.
    public var onSecondaryClick: ((Point) -> Void)?

    public override func mouseDown(_ e: MouseEvent) {
        if e.button == .right { onSecondaryClick?(e.location); return }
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
