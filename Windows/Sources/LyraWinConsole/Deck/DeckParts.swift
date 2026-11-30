import Foundation
import LyraCore
import LyraWinAudio
import LyraWinUI
import LyraWinAppModel

/// Menus shared by the platter, the progress bar and the hot-cue pads.
enum DeckMenus {
    /// "Set mix-in here", "Set mix-out here", the stored points, "Clear mix points" (Mac `DeckView.mixPointItems`).
    @MainActor
    static func mixPointItems(_ model: StudioViewModel, _ deck: DeckID) -> [PopupMenuItem] {
        let state = model.deckState(deck)
        let range = state.songRange
        let hasTrack = state.track != nil
        var items = [
            PopupMenuItem("Set mix-in here", enabled: hasTrack) { model.setMixPointHere(deck, .mixIn) },
            PopupMenuItem("Set mix-out here", enabled: hasTrack) { model.setMixPointHere(deck, .mixOut) },
            .separator,
        ]
        if let range, !range.isEmpty {
            if let mixIn = range.mixInSeconds { items.append(PopupMenuItem("Mix-in at \(StudioViewModel.formatMixPoint(mixIn))", enabled: false)) }
            if let mixOut = range.mixOutSeconds { items.append(PopupMenuItem("Mix-out at \(StudioViewModel.formatMixPoint(mixOut))", enabled: false)) }
        } else {
            items.append(PopupMenuItem("No mix points set", enabled: false))
        }
        items.append(PopupMenuItem("Clear mix points", enabled: range != nil) { model.clearMixPoints(deck) })
        return items
    }
}

// MARK: - Platter

/// The platter (spec §3.3): a grooved disc that turns counter-clockwise at 33 1/3 rpm x the playback rate while
/// playing, with the elapsed and remaining time in the centre and a progress ring in the deck's colour around it.
/// The body is a cached layer; only the ring, the notch and the clock draw each frame. Dragging scrubs.
final class PlatterView: View {
    let model: StudioViewModel
    let deck: DeckID
    private var body: CachedLayer!
    private(set) var phase = 0.0           // revolutions
    private var progress = 0.0
    private var elapsed = "0:00", remaining = "−0:00"
    var isPlaying = false
    var rate = 1.0
    var art: GPUBitmap?
    var showsArt = false

    // Scrub state
    private var scrubbing = false
    private var lastAngle = 0.0, lastX = 0.0
    private var scrubBase = 0.0, scrubTotal = 0.0

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        super.init(frame: .zero)
        isDynamic = true
        body = CachedLayer { [unowned self] c, s in self.renderBody(c, s) }
    }

    override var cursor: Cursor { .hand }
    override func frameSizeDidChange() { body.invalidate() }

    private var radius: Double { min(bounds.width, bounds.height) / 2 }

    private func renderBody(_ c: Canvas, _ size: Size) {
        let ctr = Point(size.width / 2, size.height / 2)
        let R = min(size.width, size.height) / 2 - 1
        c.fillCircle(center: ctr, radius: R, Color(hex: 0x101114))
        c.strokeCircle(center: ctr, radius: R - 0.5, Color(hex: 0x23262C), width: 1)
        // Grooves: thin concentric rings in the outer band.
        for r in stride(from: R - 9, through: R - 21, by: -4.0) { c.strokeCircle(center: ctr, radius: r, Color(1, 1, 1, 0.035), width: 1) }
        // The inner face with its own rim.
        let inner = R - 26
        c.fillCircle(center: ctr, radius: inner, Color(hex: 0x14161A))
        c.strokeCircle(center: ctr, radius: inner - 0.5, Color(hex: 0x2A2D34), width: 1)
        c.strokeCircle(center: ctr, radius: inner - 12, Color(hex: 0x1D2025), width: 1)
    }

    func setClock(elapsed: String, remaining: String, progress: Double) {
        if elapsed != self.elapsed || remaining != self.remaining || abs(progress - self.progress) > 0.0004 {
            self.elapsed = elapsed; self.remaining = remaining; self.progress = progress
            setNeedsDisplay()
        }
    }

    /// Advances the spin: one revolution takes 1.8 s at rate 1.0.
    func advance(dt: Double) {
        guard isPlaying, !scrubbing else { return }
        phase += dt / 1.8 * rate
        phase -= phase.rounded(.down)
        setNeedsDisplay()
    }

    override func prepare(graphics: Graphics, scale: Double) {
        body.size = bounds.size
        body.prepare(graphics: graphics, scale: scale)
    }

    override func draw(_ c: Canvas) {
        body.draw(in: c)
        let ctr = Point(bounds.midX, bounds.midY)
        let R = radius - 1
        let color = Style.deck(deck)
        if progress > 0.001 {
            let arc = Path.arcStroke(center: ctr, radius: R - 2.5, start: -Double.pi / 2, end: -Double.pi / 2 + progress * 2 * Double.pi)
            c.stroke(arc, color, width: 4, roundJoins: true)
        }
        // The 12 o'clock tick.
        c.fillRoundedRect(Rect(ctr.x - 1, ctr.y - R - 1, 2, 11), radius: 1, Color(1, 1, 1, 0.95))
        // The notch that shows the spin: counter-clockwise, so the angle falls as the phase grows.
        let a = -Double.pi / 2 - phase * 2 * Double.pi
        let nr = R - 17
        c.fillCircle(center: Point(ctr.x + cos(a) * nr, ctr.y + sin(a) * nr), radius: 2.4, Color(1, 1, 1, 0.7))
        c.text(elapsed, in: Rect(ctr.x - 56, ctr.y - 26, 112, 30), style: Style.numerals(22, weight: 700, align: .center), color: Style.textTitle)
        c.text(remaining, in: Rect(ctr.x - 56, ctr.y + 4, 112, 18), style: Style.ui(12, align: .center), color: Style.textSecondary)
    }

    // MARK: Scrubbing

    private func angle(of p: Point) -> Double { atan2(p.y - bounds.midY, p.x - bounds.midX) }

    override func mouseDown(_ e: MouseEvent) {
        if e.button == .right { openMenu(at: e.location); return }
        guard e.button == .left else { return }
        scrubbing = true
        lastAngle = angle(of: e.location)
        lastX = e.location.x
        let live = model.telemetry.playhead(for: deck)
        let st = model.deckState(deck)
        scrubBase = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : st.currentTime
        scrubTotal = 0
    }

    override func mouseDragged(_ e: MouseEvent) {
        guard scrubbing else { return }
        let dist = hypot(e.location.x - bounds.midX, e.location.y - bounds.midY)
        var deltaSeconds: Double
        if dist < 18 {
            deltaSeconds = (e.location.x - lastX) * 0.02 * 12
        } else {
            var da = angle(of: e.location) - lastAngle
            if da > Double.pi { da -= 2 * Double.pi }
            if da < -Double.pi { da += 2 * Double.pi }
            deltaSeconds = da / (2 * Double.pi) * 12
        }
        lastAngle = angle(of: e.location)
        lastX = e.location.x
        scrubTotal += deltaSeconds
        let live = model.telemetry.playhead(for: deck)
        let dur = live.duration > 0 ? live.duration : model.deckState(deck).duration
        let next = min(dur > 0 ? dur : .greatestFiniteMagnitude, max(0, scrubBase + scrubTotal))
        model.seek(deck, to: next)
        model.noteDeckTouched(deck, kind: .transport)
    }

    override func mouseUp(_ e: MouseEvent) { scrubbing = false }
    override func mouseCancelled() { scrubbing = false }

    private func openMenu(at p: Point) {
        guard let popups else { return }
        var items: [PopupMenuItem] = [
            PopupMenuItem("Show album art on platter", checked: model.settings.platterShowsAlbumArt) { [model] in
                model.updateSettings { $0.platterShowsAlbumArt.toggle() }
            },
            .separator,
        ]
        items += DeckMenus.mixPointItems(model, deck)
        popups.presentMenu(items, at: convert(p, to: popups), minWidth: 210)
    }
}

// MARK: - Progress bar

/// The seekable progress bar (spec §3.3): 6 dp tall with an 18 dp hit area, a 14 dp thumb, the total time at the
/// right and the IN / OUT mix-point ticks. Click or drag to seek (on release); right-click for the mix-point menu.
final class ProgressBarView: View {
    let model: StudioViewModel
    let deck: DeckID
    private(set) var fraction = 0.0
    private var duration = 0.0
    private var range: SongRange?
    private var dragFraction: Double?

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        super.init(frame: .zero)
        isDynamic = true
    }

    override var cursor: Cursor { .arrow }

    var barRect: Rect { Rect(7, bounds.midY - 3, max(0, bounds.width - 7 - 48), 6) }

    func update(time: Double, duration: Double, range: SongRange?) {
        let f = duration > 0 ? min(1, max(0, time / duration)) : 0
        if abs(f - fraction) > 0.0003 || duration != self.duration || range != self.range {
            fraction = f; self.duration = duration; self.range = range
            setNeedsDisplay()
        }
    }

    private func fraction(atX x: Double) -> Double {
        let b = barRect
        return b.width > 0 ? min(1, max(0, (x - b.x) / b.width)) : 0
    }

    override func mouseDown(_ e: MouseEvent) {
        if e.button == .right { openMenu(at: e.location); return }
        guard e.button == .left, duration > 0 else { return }
        dragFraction = fraction(atX: e.location.x)
        setNeedsDisplay()
    }
    override func mouseDragged(_ e: MouseEvent) {
        guard dragFraction != nil else { return }
        dragFraction = fraction(atX: e.location.x)
        setNeedsDisplay()
    }
    override func mouseUp(_ e: MouseEvent) {
        guard let f = dragFraction else { return }
        dragFraction = nil
        model.seek(deck, to: f * duration)
        model.noteDeckTouched(deck, kind: .transport)
        setNeedsDisplay()
    }
    override func mouseCancelled() { dragFraction = nil; setNeedsDisplay() }

    private func openMenu(at p: Point) {
        guard let popups else { return }
        popups.presentMenu(DeckMenus.mixPointItems(model, deck), at: convert(p, to: popups), minWidth: 190)
    }

    override func draw(_ c: Canvas) {
        let b = barRect
        let color = Style.deckProgress(deck)
        c.fillRoundedRect(b, radius: 3, Color(1, 1, 1, 0.10))
        let f = dragFraction ?? fraction
        let x = b.x + b.width * f
        if f > 0 { c.fillRoundedRect(Rect(b.x, b.y, max(6, x - b.x), b.height), radius: 3, color) }
        func tick(_ seconds: Double?, _ label: String, right: Bool) {
            guard let s = seconds, duration > 0 else { return }
            let tx = b.x + b.width * min(1, max(0, s / duration))
            c.fillRoundedRect(Rect(tx - 1, b.midY - 5, 2, 10), radius: 1, Style.deck(deck))
            c.text(label, in: Rect(right ? tx + 3 : tx - 21, b.maxY + 0.5, 18, 8), style: Style.ui(6, weight: 800, align: right ? .leading : .trailing), color: Style.deck(deck))
        }
        tick(range?.mixInSeconds, "IN", right: true)
        tick(range?.mixOutSeconds, "OUT", right: false)
        // Thumb: white with a deck-colour ring, always visible.
        c.fillCircle(center: Point(x, b.midY), radius: 7, Style.deck(deck))
        c.fillCircle(center: Point(x, b.midY), radius: 5.5, .white)
        if let d = dragFraction, duration > 0 {
            let t = Style.clock(d * duration)
            let w = c.graphics.measure(t, Style.mono(10, weight: 700)).width + 14
            let r = Rect(min(max(0, x - w / 2), bounds.width - w), -22, w, 18)
            c.fillRoundedRect(r, radius: 9, Style.panelOuter)
            c.strokeRoundedRect(r.inset(0.5), radius: 8.5, Style.edge, width: 1)
            c.text(t, in: r, style: Style.mono(10, weight: 700, align: .center), color: Style.textPrimary)
        }
        c.text(duration > 0 ? Style.clock(duration) : "--:--", in: Rect(bounds.width - 44, 0, 44, bounds.height),
               style: Style.mono(9.5, weight: 500, align: .trailing), color: Style.textTertiary)
    }
}

// MARK: - BPM readout

/// The big tempo readout. A click opens the tempo popover; a long press (400 ms, moving at most 8 dp) opens the
/// halve / double menu, and the click that follows its release is ignored for 300 ms (Mac `DeckBPMControl`).
final class BPMReadoutView: View {
    let model: StudioViewModel
    let deck: DeckID
    private(set) var readout: DeckBPMReadout
    var onOpenPopover: (() -> Void)?
    var onLongPress: (() -> Void)?
    private var pressGeneration = 0
    private var pressStart: Point?
    private var longPressFired = false
    private var ignoreClickUntil = 0.0

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        readout = model.deckBPMReadout(deck)
        super.init(frame: .zero)
    }

    override var cursor: Cursor { readout.hasTrack ? .hand : .arrow }

    func sync() {
        let r = model.deckBPMReadout(deck)
        if r != readout { readout = r; setNeedsDisplay() }
        isEnabled = r.hasTrack
    }

    override func draw(_ c: Canvas) {
        let color = readout.isExact ? Style.ledAmber : (readout.hasTrack ? Style.textTitle : Style.textQuiet)
        c.text(readout.text, in: bounds, style: Style.numerals(24, weight: 700), color: color, ellipsis: false)
        if readout.choice != .normal {
            let w = c.graphics.measure(readout.text, Style.numerals(24, weight: 700)).width
            c.text(readout.choice.shortTitle, in: Rect(w + 5, bounds.midY - 11, 28, 12), style: Style.ui(10, weight: 700), color: Style.ledAmber)
        }
    }

    override func mouseDown(_ e: MouseEvent) {
        guard e.button == .left else { return }
        pressStart = e.location
        longPressFired = false
        pressGeneration += 1
        let gen = pressGeneration
        onMain(self, after: DeckBPMReadout.longPressMinimumDuration) { $0.longPressElapsed(gen) }
    }

    var currentPressGenerationForTesting: Int { pressGeneration }

    func longPressElapsed(_ generation: Int) {
        guard generation == pressGeneration, pressStart != nil, !longPressFired else { return }
        longPressFired = true
        ignoreClickUntil = monotonicSeconds() + DeckBPMReadout.clickSuppression
        onLongPress?()
    }

    override func mouseDragged(_ e: MouseEvent) {
        if let s = pressStart, hypot(e.location.x - s.x, e.location.y - s.y) > DeckBPMReadout.longPressMaximumDistance {
            pressGeneration += 1   // moved too far: not a long press
        }
    }

    override func mouseUp(_ e: MouseEvent) {
        guard e.button == .left else { return }
        let wasLong = longPressFired
        pressStart = nil
        pressGeneration += 1
        if wasLong { ignoreClickUntil = monotonicSeconds() + DeckBPMReadout.clickSuppression; return }
        if bounds.contains(e.location), monotonicSeconds() >= ignoreClickUntil { onOpenPopover?() }
    }
    override func mouseCancelled() { pressStart = nil; pressGeneration += 1 }
}

// MARK: - Artwork

/// The artwork tile (radius 12 / 16): the image when there is one, else the silhouette placeholder. A "NEXT"
/// badge sits at its top-left while this deck holds the track the AI DJ plays next.
final class ArtworkView: View {
    var image: GPUBitmap? { didSet { setNeedsDisplay() } }
    var radius = 12.0
    var showsNext = false { didSet { if showsNext != oldValue { setNeedsDisplay() } } }
    let accent: Color

    init(accent: Color) {
        self.accent = accent
        super.init(frame: .zero)
        isHitTestable = false
    }

    override func draw(_ c: Canvas) {
        let r = bounds
        c.withRoundedClip(r, radius: radius) {
            if let image, image.isValid {
                c.draw(image, in: r)
            } else {
                let g = Gradient([(0, Color(hex: 0x2E3E50)), (1, Color(hex: 0x1F2B39))])
                c.fillRect(r, .linear(g, from: Point(r.x, r.y), to: Point(r.maxX, r.maxY)))
                let s = r.width
                c.fillCircle(center: Point(r.midX, r.y + s * 0.38), radius: s * 0.21, Color(hex: 0x3F5670))
                c.fillRoundedRect(Rect(r.midX - s * 0.25, r.y + s * 0.68, s * 0.5, s * 0.14), radius: s * 0.07, Color(hex: 0x3F5670))
            }
        }
        c.strokeRoundedRect(r.inset(0.5), radius: radius - 0.5, Color(1, 1, 1, 0.14), width: 0.75)
        if showsNext {
            let pill = Rect(r.x + 5, r.y + 5, 46, 16)
            Style.drawPill(c, pill, fill: Color(0, 0, 0, 0.7), border: Color(1, 1, 1, 0.12))
            LEDPainter.draw(c, rect: Rect(pill.x + 7, pill.midY - 3, 6, 6), color: Style.ledAmber, on: true, shape: .dot)
            c.text("NEXT", in: Rect(pill.x + 17, pill.y, 28, pill.height), style: Style.ui(8.5, weight: 800, spacing: 0.6), color: Color(1, 1, 1, 0.92))
        }
    }
}

// MARK: - Chips

/// A capsule readout: an LED dot and text ("8A fits"), or text alone ("124.0 BPM"). Clickable when `onTap` is set.
final class ChipView: View {
    var text = "" { didSet { if text != oldValue { setNeedsDisplay() } } }
    var dot: Color? { didSet { if dot != oldValue { setNeedsDisplay() } } }
    var dotLit = false { didSet { if dotLit != oldValue { setNeedsDisplay() } } }
    var textColor = Style.textPrimary { didSet { if textColor != oldValue { setNeedsDisplay() } } }
    var border = Style.hairline { didSet { if border != oldValue { setNeedsDisplay() } } }
    var useMono = false
    var onTap: (() -> Void)?

    override var cursor: Cursor { onTap == nil ? .arrow : .hand }

    func fittingWidth(graphics: Graphics) -> Double {
        let style = useMono ? Style.mono(11.5, weight: 700) : Style.ui(11.5, weight: 700)
        return graphics.measure(text, style).width + (dot == nil ? 20 : 34)
    }

    override func mouseUp(_ e: MouseEvent) { if e.button == .left, bounds.contains(e.location) { onTap?() } }

    override func draw(_ c: Canvas) {
        Style.drawPill(c, bounds, border: border)
        var x = 10.0
        if let dot {
            LEDPainter.draw(c, rect: Rect(x, bounds.midY - 3.5, 7, 7), color: dot, on: dotLit, shape: .dot)
            x += 15
        }
        let style = useMono ? Style.mono(11.5, weight: 700) : Style.ui(11.5, weight: 700)
        c.text(text, in: Rect(x, 0, bounds.width - x - 6, bounds.height), style: style, color: textColor)
    }
}
