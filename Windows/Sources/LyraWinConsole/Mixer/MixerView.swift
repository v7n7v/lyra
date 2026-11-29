import Foundation
import LyraCore
import LyraDSP
import LyraWinUI
import LyraWinAppModel

/// The clean mixer (spec §2.5, §3.4; Mac `MixerCenterView`): per channel TRIM / FILTER, HI / MID / LOW with kills
/// and a fader; the level meter between the faders; the crossfader (right-click for its curve); one AI DJ key with
/// Skip; one moves row aimed at the deck you last touched. 412 dp wide, 516 tall.
public final class MixerView: View, ConsoleAnchored {
    public let model: StudioViewModel
    let shell = Panel(fill: Style.panelOuter, border: Style.hairline, cornerRadius: 26)
    let inner = Panel(fill: Style.panelInner, border: Style.hairline, cornerRadius: 22)
    var channels: [DeckID: MixerChannelViews] = [:]
    let levelsLabel = TextView("LEVELS", style: Style.ui(10, weight: 700, align: .center, spacing: 0.8), color: Style.textTertiary)
    let spine = MeterSpine()
    let crossfader: Fader
    let aLabel = TextView("A", style: Style.ui(12, weight: 700, align: .center), color: Style.deckA)
    let bLabel = TextView("B", style: Style.ui(12, weight: 700, align: .center), color: Style.deckB)
    let aiKey: MixerAIDJKey
    let skip: Keycap
    var moves: [MoveKey] = []
    let mixNow: MixNowKey
    private var smoothL = MeterSmoother(), smoothR = MeterSmoother()
    private var glide: [DeckID: Double] = [:]
    private var xfGlide = 0.0

    public init(model: StudioViewModel) {
        self.model = model
        crossfader = Fader(frame: .zero, orientation: .horizontal, minimum: -1, maximum: 1, value: 0, defaultValue: 0,
                           fillMode: .split(left: Style.deckADim, right: Style.deckBDim), capAccent: Style.deckB)
        aiKey = MixerAIDJKey(model: model)
        skip = Keycap(legend: "Skip", mode: .momentary, showsLED: false, style: .tight)
        mixNow = MixNowKey(model: model)
        super.init(frame: .zero)
        for v in [shell, inner] as [View] { addSubview(v) }
        for d in [DeckID.a, .b] {
            let ch = MixerChannelViews(model: model, deck: d)
            channels[d] = ch
            for v in ch.allViews { addSubview(v) }
        }
        for v in [levelsLabel, spine, aLabel, bLabel] as [View] { addSubview(v) }
        addSubview(crossfader)
        addSubview(aiKey)
        addSubview(skip)
        for m in MixerMove.allCases {
            let k = MoveKey(model: model, move: m)
            moves.append(k)
            addSubview(k)
        }
        addSubview(mixNow)

        crossfader.capSizeOverride = Size(28, 36)
        crossfader.tickCount = 5
        crossfader.detentValue = 0
        crossfader.onChange = { [unowned self] v in
            self.model.updateMasterParamsLive(isFinal: !self.crossfader.isDragging) { $0.crossfader = Float(v) }
        }
        crossfader.onGestureEnded = { [unowned self] in
            let v = Float(self.crossfader.value)
            self.model.updateMasterParamsLive(isFinal: true) { $0.crossfader = v }
        }
        crossfader.onSecondaryClick = { [unowned self] p in self.openCurveMenu(at: p) }

        skip.legendSize = 15
        skip.setClickAction { [unowned self] in self.model.skipAIDJ() }
        sync()
    }

    // MARK: Layout

    /// The vertical rhythm of the 516 dp mixer (spec §2.5): headers 24, knob rows 70 and 68, faders 128, crossfader
    /// 46, AI DJ row 48, moves row 44, with gaps 12, 8, 8, 8, 10, 10 inside a 16 dp padding.
    public struct Rows: Equatable {
        public var headers, knobs1, knobs2, faders, crossfader, aiDJ, moves: Rect
    }

    public static func rows(width: Double = 412) -> Rows {
        let x = 16.0, w = width - 32
        var y = 16.0
        func row(_ h: Double, gap: Double) -> Rect { let r = Rect(x, y, w, h); y += h + gap; return r }
        return Rows(headers: row(24, gap: 12), knobs1: row(70, gap: 8), knobs2: row(68, gap: 8), faders: row(128, gap: 8),
                    crossfader: row(46, gap: 10), aiDJ: row(48, gap: 10), moves: row(44, gap: 0))
    }

    public override func layoutSubviews() {
        shell.frame = bounds
        inner.frame = bounds.inset(8)
        let r = Self.rows(width: bounds.width)
        let stripW = 160.0, meterW = 36.0
        let xA = r.headers.x, xMeter = xA + stripW + 12, xB = xMeter + meterW + 12
        for (d, x) in [(DeckID.a, xA), (DeckID.b, xB)] {
            channels[d]?.layout(x: x, width: stripW, rows: r, hasCue: hasHeadphoneOutput)
        }
        levelsLabel.frame = Rect(xMeter - 6, r.headers.y + 4, meterW + 12, 16)
        spine.frame = Rect(xMeter, r.faders.y, meterW, r.faders.height)
        crossfader.frame = Rect(r.crossfader.x + 24, r.crossfader.y, r.crossfader.width - 48, r.crossfader.height)
        aLabel.frame = Rect(r.crossfader.x, r.crossfader.midY - 9, 18, 18)
        bLabel.frame = Rect(r.crossfader.maxX - 18, r.crossfader.midY - 9, 18, 18)
        aiKey.frame = Rect(r.aiDJ.x, r.aiDJ.y, r.aiDJ.width - 80, r.aiDJ.height)
        skip.frame = Rect(r.aiDJ.maxX - 72, r.aiDJ.y, 72, r.aiDJ.height)
        let mw = (r.moves.width - 6 * 3) / 4
        let moveViews: [View] = moves + [mixNow]
        for (i, k) in moveViews.enumerated() {
            k.frame = Rect(r.moves.x + Double(i) * (mw + 6), r.moves.y, mw, r.moves.height)
        }
    }

    var hasHeadphoneOutput: Bool { model.selectedCueDeviceID != nil && model.interfaceMode == .advanced }

    // MARK: Model

    func sync() {
        let cue = hasHeadphoneOutput
        for (d, ch) in channels { ch.sync(hasCue: cue); _ = d }
        let visual = model.transitionVisual.state
        if !crossfader.isDragging { crossfader.value = Double(visual?.crossfader ?? model.masterParams.crossfader) }
        aiKey.sync()
        skip.isEnabled = model.aiDJKeyStatus.isOn
        for m in moves { m.sync() }
        mixNow.sync()
        let target = model.movesTargetDeck
        _ = target
        needsLayout = true
    }

    /// Display-rate work: the meter spine, the gliding faders during an AI DJ transition, the Mix now percentage.
    func tick(dt: Double) {
        let t = model.telemetry
        spine.left.setLevel(smoothL.feed(Double(t.masterPeakLeft), dt: dt), dt: dt)
        spine.right.setLevel(smoothR.feed(Double(t.masterPeakRight), dt: dt), dt: dt)
        if let v = model.transitionVisual.state {
            // The model reports 15 times a second; the faders glide between reports.
            let k = min(1, dt / (1.0 / 15.0))
            for d in [DeckID.a, .b] {
                guard let ch = channels[d], !ch.fader.isDragging else { continue }
                let target = Double(v.fader(d))
                ch.fader.value += (target - ch.fader.value) * k
            }
            if !crossfader.isDragging { crossfader.value += (Double(v.crossfader) - crossfader.value) * k }
        }
        mixNow.tick()
        aiKey.tick()
    }

    var isMeterActive: Bool { smoothL.level > 0 || smoothR.level > 0 }

    // MARK: Menus

    func openCurveMenu(at p: Point) {
        guard let popups else { return }
        var items: [PopupMenuItem] = [.header("Crossfader curve")]
        for e in CrossfaderCurveEntry.entries(current: model.userCrossfaderCurve) {
            items.append(PopupMenuItem(e.title, checked: e.isChecked) { [model] in model.setUserCrossfaderCurve(e.curve) })
        }
        popups.presentMenu(items, at: crossfader.convert(p, to: popups), minWidth: 170)
    }

    func anchorFrames() -> [(ConsoleAnchor, Rect)] {
        [(.mixerAIDJKey, aiKey.windowFrame), (.mixerCrossfader, crossfader.windowFrame)]
    }
}

// MARK: - A channel strip

@MainActor
final class MixerChannelViews {
    let deck: DeckID
    unowned let model: StudioViewModel
    let badge: ChannelBadge
    let cue: Keycap
    let trim, filter, hi, mid, low: Knob
    let trimLabel, filterLabel: TextView
    let hiLabel, midLabel, lowLabel: KillLabel
    let fader: Fader

    var allViews: [View] { [badge, cue, trim, filter, hi, mid, low, trimLabel, filterLabel, hiLabel, midLabel, lowLabel, fader] }

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        badge = ChannelBadge(deck: deck)
        cue = Keycap(legend: "CUE", mode: .latching, ledColor: Style.ledAmber, showsLED: true, style: .small)
        func knob(_ size: Double, _ lo: Double, _ hi: Double, _ def: Double, _ ring: Color) -> Knob {
            let k = Knob(frame: Rect(0, 0, size + 8, size + 8), minimum: lo, maximum: hi, value: def, defaultValue: def, bipolar: true, ringColor: ring)
            k.capInset = 6
            return k
        }
        trim = knob(46, -12, 12, 0, Style.ledAmber)
        filter = knob(46, -1, 1, 0, Style.ledGreen)
        hi = knob(44, 0, 2, 1, Style.ledRed)
        mid = knob(44, 0, 2, 1, Style.ledBlue)
        low = knob(44, 0, 2, 1, Style.ledGreen)
        let lab = Style.ui(10, weight: 700, align: .center, spacing: 0.4)
        trimLabel = TextView("TRIM", style: lab, color: Style.textSecondary)
        filterLabel = TextView("FILTER", style: lab, color: Style.textSecondary)
        hiLabel = KillLabel("HI"); midLabel = KillLabel("MID"); lowLabel = KillLabel("LOW")
        fader = Fader(frame: .zero, orientation: .vertical, minimum: 0, maximum: 1, value: 0.85, defaultValue: 0.85,
                      fillMode: .fromMin(Style.deck(deck)), capAccent: Style.deckB)
        fader.capSizeOverride = Size(34, 20)

        bind(trim) { $0.trimDB = Float($1) }
        bind(filter) { $0.filter = Float($1) }
        bind(hi) { $0.eqHigh = Float($1) }
        bind(mid) { $0.eqMid = Float($1) }
        bind(low) { $0.eqLow = Float($1) }
        hiLabel.onToggle = { [unowned self] in self.kill { $0.killHigh.toggle() } }
        midLabel.onToggle = { [unowned self] in self.kill { $0.killMid.toggle() } }
        lowLabel.onToggle = { [unowned self] in self.kill { $0.killLow.toggle() } }
        fader.onChange = { [unowned self] v in
            self.model.noteDeckTouched(self.deck, kind: .mixerChannel)
            self.model.updateDeckParamsLive(self.deck, isFinal: !self.fader.isDragging) { $0.channelFader = Float(v) }
        }
        fader.onGestureEnded = { [unowned self] in
            let v = Float(self.fader.value)
            self.model.updateDeckParamsLive(self.deck, isFinal: true) { $0.channelFader = v }
        }
        cue.onChange = { [unowned self] _ in
            self.model.noteDeckTouched(self.deck, kind: .mixerChannel)
            self.model.updateDeckParams(self.deck) { $0.cueEnabled.toggle() }
        }
        cue.faceContent = { c, face, _ in
            // A headphone glyph: an arc over two ear cups.
            let cx = face.midX - 8, cy = face.midY - 1
            let p = Path.arcStroke(center: Point(cx, cy + 1), radius: 5, start: Double.pi, end: Double.pi * 2)
            c.stroke(p, Style.legend, width: 1.5)
            c.fillRoundedRect(Rect(cx - 6.5, cy, 3, 5), radius: 1, Style.legend)
            c.fillRoundedRect(Rect(cx + 3.5, cy, 3, 5), radius: 1, Style.legend)
            c.embossedText("CUE", in: Rect(face.midX - 1, face.y - 1, 24, face.height), style: Theme.text(10.5, weight: 700), color: Style.legend)
        }
    }

    private func bind(_ k: Knob, _ apply: @escaping (inout DeckChannelParams, Double) -> Void) {
        k.onChange = { [unowned self, unowned k] v in
            self.model.noteDeckTouched(self.deck, kind: .mixerChannel)
            self.model.updateDeckParamsLive(self.deck, isFinal: !k.isDragging) { apply(&$0, v) }
        }
        k.onGestureEnded = { [unowned self, unowned k] in
            let v = k.value
            self.model.updateDeckParamsLive(self.deck, isFinal: true) { apply(&$0, v) }
        }
    }

    private func kill(_ change: (inout DeckChannelParams) -> Void) {
        model.noteDeckTouched(deck, kind: .mixerChannel)
        model.updateDeckParams(deck, change)
    }

    func layout(x: Double, width: Double, rows r: MixerView.Rows, hasCue: Bool) {
        badge.frame = Rect(x + width / 2 - 36 - (hasCue ? 24 : 0), r.headers.y, 72, 24)
        cue.frame = Rect(badge.frame.maxX + 6, r.headers.y, 44, 24)
        cue.isHidden = !hasCue
        // Row 1: TRIM and FILTER, boxes of 54 with the caps 16 apart.
        let k1 = 54.0, p1 = 62.0
        let x1 = x + (width - (p1 + k1)) / 2
        trim.frame = Rect(x1, r.knobs1.y, k1, k1)
        filter.frame = Rect(x1 + p1, r.knobs1.y, k1, k1)
        trimLabel.frame = Rect(trim.frame.x - 4, r.knobs1.y + 54, k1 + 8, 16)
        filterLabel.frame = Rect(filter.frame.x - 4, r.knobs1.y + 54, k1 + 8, 16)
        // Row 2: HI MID LOW, boxes of 52 side by side.
        let k2 = 52.0
        let x2 = x + (width - k2 * 3) / 2
        for (i, k) in [hi, mid, low].enumerated() {
            k.frame = Rect(x2 + Double(i) * k2, r.knobs2.y, k2, k2)
        }
        for (i, l) in [hiLabel, midLabel, lowLabel].enumerated() {
            l.frame = Rect(x2 + Double(i) * k2, r.knobs2.y + 52, k2, 16)
        }
        fader.frame = Rect(x + (width - 44) / 2, r.faders.y, 44, r.faders.height)
    }

    func sync(hasCue: Bool) {
        let s = model.deckState(deck)
        let p = s.params
        if !trim.isDragging { trim.value = Double(p.trimDB) }
        if !filter.isDragging { filter.value = Double(p.filter) }
        if !hi.isDragging { hi.value = Double(p.eqHigh) }
        if !mid.isDragging { mid.value = Double(p.eqMid) }
        if !low.isDragging { low.value = Double(p.eqLow) }
        hi.isKilled = p.killHigh; mid.isKilled = p.killMid; low.isKilled = p.killLow
        hiLabel.killed = p.killHigh; midLabel.killed = p.killMid; lowLabel.killed = p.killLow
        if !fader.isDragging, model.transitionVisual.state == nil { fader.value = Double(p.channelFader) }
        cue.isOn = p.cueEnabled
        cue.isHidden = !hasCue
    }
}

/// "● CH A": a pill with the deck's LED dot.
final class ChannelBadge: View {
    let deck: DeckID
    init(deck: DeckID) {
        self.deck = deck
        super.init(frame: .zero)
        isHitTestable = false
    }
    override func draw(_ c: Canvas) {
        Style.drawPill(c, bounds, fill: Style.panelCard.mixed(with: Style.deck(deck), 0.06))
        LEDPainter.draw(c, rect: Rect(14, bounds.midY - 3.5, 7, 7), color: Style.deck(deck), on: true, shape: .dot)
        c.text("CH \(deck.rawValue)", in: Rect(28, 0, bounds.width - 30, bounds.height), style: Style.ui(11, weight: 700), color: Style.textPrimary)
    }
}

/// An EQ knob's label, which is also its kill switch: a small LED dot left of the word lights red when killed.
final class KillLabel: View {
    let title: String
    var killed = false { didSet { if killed != oldValue { setNeedsDisplay() } } }
    var onToggle: (() -> Void)?
    private var hovering = false

    init(_ title: String) {
        self.title = title
        super.init(frame: .zero)
    }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }
    override func mouseUp(_ e: MouseEvent) { if e.button == .left && bounds.contains(e.location) { onToggle?() } }
    override func draw(_ c: Canvas) {
        let w = c.graphics.measure(title, Style.ui(10, weight: 700, spacing: 0.4)).width
        let total = w + 11
        let x0 = bounds.midX - total / 2
        LEDPainter.draw(c, rect: Rect(x0, bounds.midY - 2.5, 5, 5), color: Style.ledRed, on: killed, shape: .dot)
        c.text(title, in: Rect(x0 + 10, 0, w + 4, bounds.height), style: Style.ui(10, weight: 700, spacing: 0.4),
               color: killed ? Style.ledRed : (hovering ? Style.textPrimary : Style.textSecondary))
    }
}

/// The meter spine: a recessed 36 x 128 housing with two 16-segment columns (spec §1.9).
final class MeterSpine: View {
    let left = LevelMeter(frame: .zero, orientation: .vertical, segmentCount: 16)
    let right = LevelMeter(frame: .zero, orientation: .vertical, segmentCount: 16)

    init() {
        super.init(frame: .zero)
        isHitTestable = false
        for m in [left, right] {
            m.segmentGap = 1.8
            m.amberStart = 0.8125
            m.redStart = 0.94
            m.drawsBezel = false
            addSubview(m)
        }
    }

    override func layoutSubviews() {
        left.frame = Rect(5, 6, 11.5, bounds.height - 12)
        right.frame = Rect(19.5, 6, 11.5, bounds.height - 12)
    }

    override func draw(_ c: Canvas) {
        c.fillRoundedRect(bounds, radius: 8, Color(hex: 0x0F1114))
        c.strokeRoundedRect(bounds.inset(0.5), radius: 7.5, Color(1, 1, 1, 0.05), width: 1)
    }
}

// MARK: - The AI DJ key (mixer)

/// The mixer's wide AI DJ key: a click turns the AI DJ on or off; the sliders glyph at the right end (a 40 dp click
/// zone) and a right-click open the setup. The light is the LED lens and the lit status text only.
final class MixerAIDJKey: View {
    let model: StudioViewModel
    let key: Keycap
    let sub: DynamicText
    let setupZone = ClickZone()
    private var display = AIDJKeyDisplay(isOn: false, tone: .off, title: "AI DJ", detail: "", tooltip: "")

    init(model: StudioViewModel) {
        self.model = model
        key = Keycap(legend: "AI DJ", mode: .latching, showsLED: false, style: .tight)
        sub = DynamicText("", style: Style.ui(11.5, weight: 500), color: Style.textTertiary)
        super.init(frame: .zero)
        addSubview(key); addSubview(sub); addSubview(setupZone)
        key.faceContent = { [unowned self] c, f, _ in self.drawFace(c, f) }
        key.onChange = { [unowned self] _ in
            self.model.toggleAIDJ()
            self.key.isOn = self.model.isAIDJOn
        }
        key.onSecondaryClick = { [unowned self] p in self.rightClick(at: p) }
        setupZone.onTap = { [unowned self] in self.model.openAIDJSetup() }
    }

    override func layoutSubviews() {
        key.frame = bounds
        setupZone.frame = Rect(bounds.width - 40, 0, 40, bounds.height)
        position()
    }

    private func position() {
        let f = key.faceRect(for: key.visualState)
        sub.frame = Rect(f.x + 42, f.y + 20, max(0, f.width - 42 - 36), 15)
    }

    private static func color(_ t: AIDJKeyDisplay.Tone) -> Color {
        switch t { case .off: return Style.ledGreen; case .green: return Style.ledGreen; case .amber: return Style.ledAmber; case .red: return Style.ledRed }
    }

    private func drawFace(_ c: Canvas, _ f: Rect) {
        // The LED in a 24 dp dark recess.
        let rc = Point(f.x + 24, f.midY)
        c.fillCircle(center: rc, radius: 11, Color(0, 0, 0, 0.42))
        c.strokeCircle(center: rc, radius: 10.6, Color(1, 1, 1, 0.06), width: 0.75)
        LEDPainter.draw(c, rect: Rect(rc.x - 6, rc.y - 6, 12, 12), color: Self.color(display.tone), on: display.tone != .off, shape: .dot)
        c.embossedText(display.title, in: Rect(f.x + 42, f.y + 3, f.width - 42 - 36, 18), style: Style.ui(15, weight: 700),
                       color: display.isOn ? Style.litLegend(Style.ledGreen) : Style.legend)
        // The sliders glyph at the right end (decoration; the hit zone is `setupZone`).
        let gx = f.maxX - 26, gy = f.midY
        for (i, off) in [-5.0, 0, 5.0].enumerated() {
            c.line(from: Point(gx, gy + off), to: Point(gx + 14, gy + off), Color(1, 1, 1, 0.34), width: 1.5, roundCaps: true)
            let kx = gx + [9.0, 4.0, 10.0][i]
            c.fillCircle(center: Point(kx, gy + off), radius: 2.2, Color(1, 1, 1, 0.5))
        }
    }

    func sync() {
        let d = AIDJKeyDisplay.make(status: model.aiDJKeyStatus, setup: model.aiDJSetup, mixNowReady: model.mixNowAvailable)
        if d != display { display = d; key.invalidateLayers() }
        key.isOn = d.isOn
        sub.text = d.detail
        sub.color = d.isOn ? Self.color(d.tone) : Style.textTertiary
        position()
    }

    func tick() {}

    private func rightClick(at p: Point) {
        guard let popups else { return }
        let on = display.isOn
        let items = [
            PopupMenuItem(on ? "Turn AI DJ off" : "Turn AI DJ on") { [model] in model.toggleAIDJ() },
            PopupMenuItem("AI DJ setup…") { [model] in model.openAIDJSetup() },
        ]
        popups.presentMenu(items, at: convert(p, to: popups), minWidth: 170)
    }
}

/// An invisible click zone (the sliders glyph of the mixer's AI DJ key).
final class ClickZone: View {
    var onTap: (() -> Void)?
    var onDoubleTap: (() -> Void)?
    override var cursor: Cursor { .hand }
    override func mouseDown(_ e: MouseEvent) { if e.button == .left && e.clickCount >= 2 { onDoubleTap?() } }
    override func mouseUp(_ e: MouseEvent) { if e.button == .left && bounds.contains(e.location) { onTap?() } }
}

// MARK: - Moves row

/// "Drop A": a move key aimed at a deck. The letter is in that deck's colour and clicking it flips the target; the
/// rest of the key fires the move. Lit (LED and lit legend) only while its move runs on the deck it aims at.
final class MoveKey: View {
    let model: StudioViewModel
    let move: MixerMove
    let key: Keycap
    let letterZone = ClickZone()
    private var target = DeckID.a
    private var lit = false

    init(model: StudioViewModel, move: MixerMove) {
        self.model = model
        self.move = move
        key = Keycap(legend: move.title, mode: .momentary, ledColor: Style.deckA, showsLED: false, style: .tight)
        super.init(frame: .zero)
        addSubview(key); addSubview(letterZone)
        key.faceContent = { [unowned self] c, f, _ in self.drawFace(c, f) }
        key.setClickAction(latched: { [unowned self] in self.lit }) { [unowned self] in
            self.model.triggerMixerMove(self.move, on: self.target)
        }
        letterZone.onTap = { [unowned self] in self.model.flipMovesTarget() }
    }

    override func layoutSubviews() { key.frame = bounds; place(in: nil) }

    private func place(in g: Graphics?) {
        guard let g = g ?? window?.graphics else { return }
        let style = Style.ui(14, weight: 600)
        // DirectWrite drops trailing white space when measuring, so the gap is measured as "title A" minus "A".
        let lw = g.measure(target.rawValue, style).width, tw = g.measure(move.title + " " + target.rawValue, style).width - lw
        let f = key.faceRect(for: .rest)
        let x0 = f.midX - (tw + lw) / 2
        letterZone.frame = Rect(x0 + tw - 6, 0, lw + 12, bounds.height)
        letterX = x0 + tw
        titleX = x0
    }
    private var titleX = 0.0, letterX = 0.0

    private func drawFace(_ c: Canvas, _ f: Rect) {
        let style = Style.ui(14, weight: 600)
        let lw = c.graphics.measure(target.rawValue, style).width
        let tw = c.graphics.measure(move.title + " " + target.rawValue, style).width - lw
        let x0 = f.midX - (tw + lw) / 2
        let deck = Style.deck(target)
        c.embossedText(move.title, in: Rect(x0, f.y - 1, tw, f.height), style: style, color: lit ? Style.litLegend(deck) : Style.legend)
        c.text(target.rawValue, in: Rect(x0 + tw, f.y - 1, lw + 2, f.height), style: style, color: deck)
        if lit { LEDPainter.draw(c, rect: Rect(f.midX - 12, f.maxY - 7, 24, 3), color: deck, on: true, shape: .bar) }
    }

    func sync() {
        let t = model.movesTargetDeck
        let l = move.isLit(activeStunt: model.activeStuntLabel, target: t)
        if t != target || l != lit {
            target = t; lit = l
            key.isOn = l
            key.ledColor = Style.deck(t)
            key.invalidateLayers()
            place(in: nil)
        }
        key.isEnabled = model.isActionAllowed(.stunt)
    }
}

/// "Mix now", then "Mixing 40 %" while a transition runs. The legend is a dynamic overlay (15 Hz updates never
/// re-render the static layer).
final class MixNowKey: View {
    let model: StudioViewModel
    let key: Keycap
    let label: DynamicText
    var asView: View { self }

    init(model: StudioViewModel) {
        self.model = model
        key = Keycap(legend: "", mode: .momentary, ledColor: Style.ledGreen, showsLED: true, style: .tight)
        label = DynamicText("Mix now", style: Style.ui(14, weight: 600, align: .center), color: Style.legend)
        super.init(frame: .zero)
        addSubview(key); addSubview(label)
        key.faceContent = { _, _, _ in }
        key.setClickAction(latched: { [unowned self] in self.model.isAutoTransitioning }) { [unowned self] in self.model.mixNow() }
    }

    override func layoutSubviews() {
        key.frame = bounds
        position()
    }

    private func position() {
        let f = key.faceRect(for: key.visualState)
        label.frame = Rect(f.x, f.midY - 12, f.width, 18)
    }

    func sync() {
        key.isEnabled = model.mixNowAvailable
        key.isOn = model.isAutoTransitioning
        position()
    }

    func tick() {
        label.text = model.mixNowKeyTitle
        label.color = model.isAutoTransitioning ? Style.ledGreen : Style.legend
    }
}
