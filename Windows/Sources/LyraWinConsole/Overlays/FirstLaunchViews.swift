import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore

// First launch (spec 3.12; Mac: Views/InterfaceModeChoiceView.swift): the full-window Lite / Advanced choice, then the
// one-time tour offer. Until the choice is made the console's shortcuts are disabled (`needsInterfaceModeChoice`).

/// One of the two choice cards: a glyph, the title, a one-line subtitle, a longer detail and a key hint.
final class ChoiceCard: View, @unchecked Sendable {
    let mode: InterfaceMode
    let title: String
    let subtitle: String
    let detail: String
    let keyHint: String
    var onTap: (() -> Void)?
    private var hovering = false
    private var pressed = false

    init(mode: InterfaceMode, title: String, subtitle: String, detail: String, keyHint: String) {
        self.mode = mode; self.title = title; self.subtitle = subtitle; self.detail = detail; self.keyHint = keyHint
        super.init(frame: Rect(0, 0, 320, 230))
    }

    override var acceptsFirstResponder: Bool { true }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; pressed = false; setNeedsDisplay() }
    override func mouseDown(_ e: MouseEvent) { pressed = true; setNeedsDisplay() }
    override func mouseUp(_ e: MouseEvent) {
        let fire = pressed && bounds.contains(e.location)
        pressed = false
        setNeedsDisplay()
        if fire { onTap?() }
    }
    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.return || e.keyCode == Key.space { onTap?(); return true }
        return false
    }

    override func draw(_ canvas: Canvas) {
        let r = bounds
        canvas.fillRoundedRect(r, radius: 14, pressed ? OvStyle.press : (hovering ? Color(1, 1, 1, 0.08) : Color(1, 1, 1, 0.045)))
        canvas.strokeRoundedRect(r.inset(0.5), radius: 13.5, hovering ? OvStyle.edge : OvStyle.hairline, width: 1)
        // The glyph: a sparkle for "Let Lyra DJ", three sliders for "I'll DJ".
        let g = Rect(20, 22, 36, 36)
        canvas.fillRoundedRect(g, radius: 10, Color(1, 1, 1, 0.07))
        let cx = g.midX, cy = g.midY
        if mode == .lite {
            canvas.fill(Path { p in
                p.move(Point(cx, cy - 11)); p.quad(Point(cx, cy), Point(cx + 11, cy)); p.quad(Point(cx, cy), Point(cx, cy + 11))
                p.quad(Point(cx, cy), Point(cx - 11, cy)); p.quad(Point(cx, cy), Point(cx, cy - 11)); p.close()
            }, OvStyle.blue)
        } else {
            for (i, level) in [0.3, 0.7, 0.5].enumerated() {
                let x = cx - 10 + Double(i) * 10
                canvas.line(from: Point(x, cy - 11), to: Point(x, cy + 11), Color(1, 1, 1, 0.35), width: 2, roundCaps: true)
                canvas.fillCircle(center: Point(x, cy - 11 + 22 * level), radius: 3.5, OvStyle.blue)
            }
        }
        // Key hint at the top right.
        let k = Rect(r.maxX - 20 - 22, 24, 22, 22)
        canvas.strokeRoundedRect(k.inset(0.5), radius: 6, OvStyle.edge, width: 1)
        canvas.text(keyHint, in: k, style: OvStyle.mono(11, weight: 700, align: .center), color: OvStyle.secondary)

        canvas.text(title, in: Rect(20, 76, r.width - 40, 26), style: Theme.text(20, weight: 700), color: OvStyle.title)
        canvas.text(subtitle, in: Rect(20, 104, r.width - 40, 18), style: OvStyle.ui(12.5, weight: 600), color: OvStyle.blue.lighter(0.2))
        for (i, l) in OvMetrics.wrap(detail, style: OvStyle.ui(12), width: r.width - 40).enumerated() {
            canvas.text(l, in: Rect(20, 134 + Double(i) * 18, r.width - 40, 18), style: OvStyle.ui(12), color: OvStyle.secondary)
        }
    }
}

/// "How do you want to play?" over the whole window until a mode is chosen.
final class InterfaceModeChoiceView: View, @unchecked Sendable {
    let model: StudioViewModel
    private let lite = ChoiceCard(mode: .lite, title: "Let Lyra DJ", subtitle: "Put on music and Lyra mixes it",
                                  detail: "Two decks, a crossfader and a big AI DJ panel. Pick songs, press the AI DJ key.", keyHint: "1")
    private let advanced = ChoiceCard(mode: .advanced, title: "I'll DJ", subtitle: "The full console: decks, EQ, effects, cues",
                                      detail: "Platters, EQ, filters, effects, hot cues and the waveform stage. The AI DJ is there too.", keyHint: "2")
    private let observer = ModelObserver()

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        addSubview(lite); addSubview(advanced)
        isHidden = true
        onMain { self.build() }
    }

    /// Chooses the mode (Lite also applies the Lite defaults once) and lets the tour offer follow.
    @MainActor
    static func choose(_ mode: InterfaceMode, model: StudioViewModel) {
        let was = model.needsInterfaceModeChoice
        model.chooseInterfaceModeAtFirstLaunch(mode)
        model.interfaceModeChoiceDidChange(from: was, to: model.needsInterfaceModeChoice)
    }

    @MainActor private func build() {
        lite.onTap = { [model] in Self.choose(.lite, model: model) }
        advanced.onTap = { [model] in Self.choose(.advanced, model: model) }
        observer.watch(model)
        observer.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    override var acceptsFirstResponder: Bool { true }

    func refresh() {
        onMain {
            let show = model.needsInterfaceModeChoice
            isHidden = !show
            if show, window?.firstResponder == nil { window?.makeFirstResponder(self) }
        }
    }

    override func layoutSubviews() {
        let gap = 24.0
        let total = lite.frame.width + advanced.frame.width + gap
        let x = (bounds.width - total) / 2
        let y = bounds.midY - 70
        lite.frame = Rect(x, y, lite.frame.width, lite.frame.height)
        advanced.frame = Rect(x + lite.frame.width + gap, y, advanced.frame.width, advanced.frame.height)
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRect(bounds, Color(hex: 0x0D0E11))
        let cx = bounds.midX
        let top = lite.frame.y
        canvas.text("How do you want to play?", in: Rect(0, top - 92, bounds.width, 40), style: Theme.text(30, weight: 700, align: .center), color: OvStyle.title)
        canvas.text("You can switch any time from the top bar or in Settings. The music never stops when you do.",
                    in: Rect(0, top - 50, bounds.width, 22), style: OvStyle.ui(13.5, align: .center), color: OvStyle.secondary)
        canvas.text("Esc chooses the full console", in: Rect(0, lite.frame.maxY + 22, bounds.width, 18),
                    style: OvStyle.ui(11.5, align: .center), color: OvStyle.quiet)
        _ = cx
    }

    override func hitTest(_ point: Point) -> View? {
        guard !isHidden, bounds.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func keyDown(_ e: KeyEvent) -> Bool {
        switch e.keyCode {
        case Key.escape: onMain { Self.choose(.advanced, model: model) }; return true
        case 0x31: onMain { Self.choose(.lite, model: model) }; return true      // 1
        case 0x32: onMain { Self.choose(.advanced, model: model) }; return true  // 2
        default: return true   // every other key is disabled until the choice is made
        }
    }
}

/// "New to DJing? Take the tour": offered once, right after the choice. Not now (or Esc) never offers again.
final class TourOfferView: View, @unchecked Sendable {
    let model: StudioViewModel
    private let notNow = OvButton("Not now")
    private let start = OvButton("Start tour", glyph: .play, prominent: true)
    private let body = OvParagraph("", style: OvStyle.ui(12.5), color: Color(1, 1, 1, 0.74))
    private let observer = ModelObserver()
    static let cardWidth = 380.0

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        addSubview(body); addSubview(notNow); addSubview(start)
        onMain { self.build() }
    }

    @MainActor private func build() {
        body.text = "Lyra plays every feature for you on the real console, with sample songs. About \(TutorialFlow.minutesLabel(model.tourOfferMinutes)); stop any time with Esc. You can find it later under Help or the Learn button."
        notNow.onTap = { [model] in model.tourOffer.decline() }
        start.onTap = { [model] in model.startTourFromOffer() }
        observer.watch(model.tourOffer)
        observer.watch(model)
        observer.onChange = { [weak self] in self?.refresh() }
        isHidden = true
        refresh()
    }

    override var acceptsFirstResponder: Bool { true }

    func refresh() {
        onMain {
            let show = model.tourOffer.isVisible && !model.needsInterfaceModeChoice
            if show == isHidden {
                isHidden = !show
                if show {
                    body.text = "Lyra plays every feature for you on the real console, with sample songs. About \(TutorialFlow.minutesLabel(model.tourOfferMinutes)); stop any time with Esc. You can find it later under Help or the Learn button."
                    window?.makeFirstResponder(self)
                }
            }
            needsLayout = true
        }
    }

    var cardRect: Rect {
        let h = 18 + 28 + 10 + body.fittingHeight(width: Self.cardWidth - 40) + 16 + 28 + 18
        return Rect((bounds.width - Self.cardWidth) / 2, (bounds.height - h) / 2, Self.cardWidth, h)
    }

    override func layoutSubviews() {
        let c = cardRect
        body.frame = Rect(c.x + 20, c.y + 18 + 28 + 10, c.width - 40, body.fittingHeight(width: c.width - 40))
        start.sizeToFit(); notNow.sizeToFit()
        start.frame = Rect(c.maxX - 20 - start.fittingWidth - 8, c.maxY - 18 - 28, start.fittingWidth + 8, 28)
        notNow.frame = Rect(start.frame.x - 6 - notNow.fittingWidth - 8, c.maxY - 18 - 28, notNow.fittingWidth + 8, 28)
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRect(bounds, Color(0, 0, 0, 0.5))
        let c = cardRect
        canvas.fillRoundedRect(c, radius: 14, Color(hex: 0x15171B))
        canvas.strokeRoundedRect(c.inset(0.5), radius: 13.5, Color(1, 1, 1, 0.12), width: 0.75)
        OvGlyph.list.draw(canvas, in: Rect(c.x + 20, c.y + 22, 18, 18), color: OvStyle.blue)
        canvas.text("New to DJing? Take the tour", in: Rect(c.x + 46, c.y + 18, c.width - 66, 26), style: Theme.text(16, weight: 700), color: .white)
    }

    override func hitTest(_ point: Point) -> View? {
        guard !isHidden, bounds.contains(point) else { return nil }
        return super.hitTest(point) ?? self
    }

    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.escape { onMain { model.tourOffer.decline() }; return true }
        return false
    }
}
