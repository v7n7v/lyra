import Foundation
import LyraCore
import LyraWinAudio
import LyraWinUI
import LyraWinAppModel

/// Popover content that follows the model while it is open.
@MainActor
protocol PopupRefreshable: AnyObject {
    func refresh()
}

// MARK: - BPM popover

/// The tempo popover (spec §3.3, Mac `DeckBPMControl`): the analysed and your tempo, nudge keys, whole number,
/// reset and tap tempo. 292 dp wide, flat controls.
final class BPMPopoverView: View, PopupRefreshable {
    static let size = Size(292, 268)
    let model: StudioViewModel
    let deck: DeckID
    private var nudges: [EffectChoice] = []
    private let whole = Button("Whole number", frame: .zero)
    private let reset = Button("Reset to analysed", frame: .zero)
    private let tap = Button("Tap tempo", frame: .zero)
    private var display = 0.0, analysed = 0.0
    private var yours: Double?
    private var yoursLabel = "YOURS"

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        super.init(frame: Rect(0, 0, Self.size.width, Self.size.height))
        let steps: [(String, Double)] = [("−1", -1), ("−0.1", -0.1), ("−0.01", -0.01), ("+0.01", 0.01), ("+0.1", 0.1), ("+1", 1)]
        for (title, step) in steps {
            let b = EffectChoice(title: title)
            b.onTap = { [unowned self] in self.model.nudgeBPM(self.deck, by: step); self.refresh() }
            nudges.append(b)
            addSubview(b)
        }
        whole.onTap = { [unowned self] in self.model.roundBPMToWholeNumber(self.deck); self.refresh() }
        reset.onTap = { [unowned self] in self.model.resetBPMToAnalysed(self.deck); self.refresh() }
        tap.onTap = { [unowned self] in self.model.tapBPM(self.deck); self.refresh() }
        for b in [whole, reset, tap] { addSubview(b) }
        layoutAll()
        refresh()
    }

    private func layoutAll() {
        let pad = 16.0
        let w = Self.size.width - pad * 2
        let bw = (w - 5 * 4) / 6
        for (i, b) in nudges.enumerated() { b.frame = Rect(pad + Double(i) * (bw + 4), 98, bw, 28) }
        whole.frame = Rect(pad, 134, (w - 8) / 2, 28)
        reset.frame = Rect(pad + (w - 8) / 2 + 8, 134, (w - 8) / 2, 28)
        tap.frame = Rect(pad, 170, w, 32)
    }

    func refresh() {
        let s = model.deckState(deck)
        display = s.displayBPM
        analysed = s.analysedBPM
        yours = s.manualBPM ?? s.bpmOverride
        yoursLabel = s.manualBPM != nil ? "TAPPED" : "YOURS"
        whole.isEnabled = display > 0 && abs(display - display.rounded()) > 0.004
        reset.isEnabled = s.bpmOverride != nil || s.manualBPM != nil
        for b in nudges { b.isEnabled = s.track != nil }
        tap.isEnabled = s.track != nil
        setNeedsDisplay()
    }

    override func draw(_ c: Canvas) {
        let pad = 16.0
        c.text("TEMPO", in: Rect(pad, 14, 100, 14), style: Style.ui(10, weight: 700, spacing: 0.8), color: Style.textTertiary)
        c.text(display > 0 ? String(format: "%.2f BPM", display) : "— BPM", in: Rect(pad, 12, Self.size.width - pad * 2, 20),
               style: Style.mono(15, weight: 700, align: .trailing), color: Style.textTitle)
        let w = (Self.size.width - pad * 2 - 8) / 2
        for (i, (label, value)) in [("ANALYSED", analysed > 0 ? String(format: "%.2f", analysed) : "—"),
                                    (yoursLabel, yours.map { String(format: "%.2f", $0) } ?? "—")].enumerated() {
            let r = Rect(pad + Double(i) * (w + 8), 40, w, 46)
            c.fillRoundedRect(r, radius: 6, Color(1, 1, 1, 0.045))
            c.text(label, in: Rect(r.x + 10, r.y + 6, r.width - 20, 12), style: Style.ui(9.5, weight: 700, spacing: 0.8), color: Style.textTertiary)
            c.text(value, in: Rect(r.x + 10, r.y + 20, r.width - 20, 20), style: Style.mono(15, weight: 700), color: Style.textPrimary)
        }
        let note = "Corrects what Lyra reads as this track's tempo (kept for the track, used by SYNC and the AI DJ). Playback speed is unchanged."
        let lines = wrapLines(note, style: Style.ui(10.5), width: Self.size.width - pad * 2, graphics: c.graphics)
        for (i, l) in lines.enumerated() {
            c.text(l, in: Rect(pad, 210 + Double(i) * 13, Self.size.width - pad * 2, 13), style: Style.ui(10.5), color: Style.textQuiet)
        }
    }
}

// MARK: - Effect menu

/// The effect menu (spec §3.3): tabs "Effects" and "XY pad". Effects: the 20 effects in four groups of five and the
/// beat length (½ ¾ 1). XY pad: X is the filter (-1 low-pass, +1 high-pass), Y the effect's wet amount; touching
/// turns the effect on.
final class EffectMenuView: View, PopupRefreshable {
    static let size = Size(420, 372)
    let model: StudioViewModel
    let deck: DeckID
    private let tabs = Segmented(frame: .zero, items: ["Effects", "XY pad"], selectedIndex: 0)
    private var effectButtons: [(DeckFXMode, EffectChoice)] = []
    private var beatButtons: [(Double, EffectChoice)] = []
    let pad: XYPadView
    private let holdSwitch = Segmented(frame: .zero, items: ["Hold", "Lock"], selectedIndex: 0)
    var tab = 0 { didSet { applyTab() } }

    init(model: StudioViewModel, deck: DeckID, initialTab: Int = 0) {
        self.model = model
        self.deck = deck
        pad = XYPadView(model: model, deck: deck)
        super.init(frame: Rect(0, 0, Self.size.width, Self.size.height))
        tabs.frame = Rect(16, 14, 180, 28)
        tabs.onChange = { [unowned self] i in self.tab = i }
        addSubview(tabs)
        for mode in DeckFXMode.allCases {
            let b = EffectChoice(title: mode.rawValue)
            b.onTap = { [unowned self] in
                self.model.chooseDeckEffect(self.deck, mode: mode, assigningToSlot: nil)
                self.refresh()
            }
            effectButtons.append((mode, b))
            addSubview(b)
        }
        for f in DeckBeatFraction.options {
            let b = EffectChoice(title: DeckBeatFraction.symbol(for: f))
            b.onTap = { [unowned self] in self.model.setDeckBeatFraction(self.deck, f); self.refresh() }
            beatButtons.append((f, b))
            addSubview(b)
        }
        pad.frame = Rect((Self.size.width - 240) / 2, 56, 240, 240)
        addSubview(pad)
        holdSwitch.frame = Rect((Self.size.width - 120) / 2, 308, 120, 28)
        holdSwitch.onChange = { [unowned self] i in self.pad.locks = i == 1 }
        addSubview(holdSwitch)
        layoutAll()
        tab = initialTab
        applyTab()
        tabs.selectedIndex = initialTab
        refresh()
    }

    private func layoutAll() {
        let pad = 16.0
        let w = Self.size.width - pad * 2
        let bw = (w - 4 * 6) / 5
        var y = 56.0
        let sections = DeckFXCategory.allCases
        for cat in sections {
            let modes = effectButtons.filter { $0.0.category == cat }
            for (i, e) in modes.enumerated() { e.1.frame = Rect(pad + Double(i) * (bw + 6), y + 16, bw, 28) }
            y += 52
        }
        let bbw = 56.0
        for (i, b) in beatButtons.enumerated() { b.1.frame = Rect(pad + Double(i) * (bbw + 6), y + 16, bbw, 28) }
    }

    private func applyTab() {
        let fx = tab == 0
        for (_, b) in effectButtons { b.isHidden = !fx }
        for (_, b) in beatButtons { b.isHidden = !fx }
        pad.isHidden = fx
        holdSwitch.isHidden = fx
        setNeedsDisplay()
    }

    func refresh() {
        let p = model.deckState(deck).params
        for (m, b) in effectButtons { b.isCurrent = m == p.fxMode }
        let near = DeckBeatFraction.nearestOption(to: Double(p.fxBeatFraction))
        for (f, b) in beatButtons { b.isCurrent = f == near }
        pad.refresh()
    }

    override func draw(_ c: Canvas) {
        let pad = 16.0
        guard tab == 0 else {
            c.text(self.pad.readout, in: Rect(16, 340, Self.size.width - 32, 16), style: Style.mono(11, weight: 600, align: .center), color: Style.textSecondary)
            return
        }
        var y = 56.0
        for cat in DeckFXCategory.allCases {
            c.text(cat.rawValue.uppercased(), in: Rect(pad, y, 200, 14), style: Style.ui(10, weight: 700, spacing: 0.8), color: Style.textTertiary)
            y += 52
        }
        c.text("BEAT LENGTH", in: Rect(pad, y, 200, 14), style: Style.ui(10, weight: 700, spacing: 0.8), color: Style.textTertiary)
    }
}

/// A flat choice chip in the effect menu: the current choice has an LED dot and a lighter fill.
final class EffectChoice: View {
    let title: String
    var isCurrent = false { didSet { if isCurrent != oldValue { setNeedsDisplay() } } }
    var onTap: (() -> Void)?
    private var hovering = false

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
    }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }
    override func mouseUp(_ e: MouseEvent) { if e.button == .left, bounds.contains(e.location) { onTap?() } }
    override func draw(_ c: Canvas) {
        if !isEnabled { c.pushOpacity(0.4) }
        defer { if !isEnabled { c.popOpacity() } }
        let fill = isCurrent ? Color(1, 1, 1, 0.13) : (hovering ? Color(1, 1, 1, 0.08) : Color(1, 1, 1, 0.045))
        c.fillRoundedRect(bounds, radius: 6, fill)
        var x = 0.0
        if isCurrent { LEDPainter.draw(c, rect: Rect(7, bounds.midY - 3, 6, 6), color: Style.ledGreen, on: true, shape: .dot); x = 8 }
        c.text(title, in: Rect(x + 4, 0, bounds.width - x - 8, bounds.height),
               style: Style.ui(11, weight: isCurrent ? 650 : 500, align: .center), color: isCurrent ? Style.textTitle : Style.textSecondary)
    }
}

/// The XY pad (spec §3.3): X = filter (-1...+1, centre 0), Y = the effect's wet amount (bottom 0, top 1). Touching
/// turns the effect on; in Hold mode releasing snaps the filter and the effect off, in Lock mode the position stays.
final class XYPadView: View {
    let model: StudioViewModel
    let deck: DeckID
    var locks = false
    private var dragging = false
    private var x = 0.0, y = 0.0
    private(set) var readout = "CENTER"

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        super.init(frame: .zero)
    }

    override var cursor: Cursor { .crosshair }

    func refresh() {
        guard !dragging else { return }
        let p = model.deckState(deck).params
        x = Double(p.filter)
        y = Double(p.fxWet)
        updateReadout()
        setNeedsDisplay()
    }

    private func updateReadout() {
        if abs(x) < 0.02 { readout = "CENTER" }
        else if x < 0 { readout = "LPF \(Int((-x * 100).rounded())) %" }
        else { readout = "HPF \(Int((x * 100).rounded())) %" }
        readout += String(format: "   WET %d %%", Int((y * 100).rounded()))
    }

    private func apply(_ p: Point, isFinal: Bool) {
        x = min(1, max(-1, (p.x / bounds.width) * 2 - 1))
        y = min(1, max(0, 1 - p.y / bounds.height))
        if abs(x) < 0.03 { x = 0 }
        updateReadout()
        let fx = Float(x), wet = Float(y)
        model.updateDeckParamsLive(deck, isFinal: isFinal) { $0.filter = fx; $0.fxWet = wet; $0.fxEnabled = true }
        model.noteDeckTouched(deck, kind: .effect)
        setNeedsDisplay()
    }

    override func mouseDown(_ e: MouseEvent) { guard e.button == .left else { return }; dragging = true; apply(e.location, isFinal: false) }
    override func mouseDragged(_ e: MouseEvent) { if dragging { apply(e.location, isFinal: false) } }
    override func mouseUp(_ e: MouseEvent) {
        guard dragging else { return }
        dragging = false
        if locks {
            apply(e.location, isFinal: true)
        } else {
            x = 0
            model.updateDeckParamsLive(deck, isFinal: true) { $0.filter = 0; $0.fxEnabled = false }
            updateReadout()
            setNeedsDisplay()
        }
    }
    override func mouseCancelled() { dragging = false }

    override func draw(_ c: Canvas) {
        c.fillRoundedRect(bounds, radius: 10, Style.field)
        c.strokeRoundedRect(bounds.inset(0.5), radius: 9.5, Style.hairline, width: 1)
        for f in [0.25, 0.5, 0.75] {
            c.line(from: Point(bounds.width * f, 6), to: Point(bounds.width * f, bounds.height - 6), Color(1, 1, 1, f == 0.5 ? 0.10 : 0.05), width: 1)
            c.line(from: Point(6, bounds.height * f), to: Point(bounds.width - 6, bounds.height * f), Color(1, 1, 1, f == 0.5 ? 0.10 : 0.05), width: 1)
        }
        let px = (x + 1) / 2 * bounds.width, py = (1 - y) * bounds.height
        c.fillCircle(center: Point(px, py), radius: 9, Style.deck(deck))
        c.fillCircle(center: Point(px, py), radius: 3.5, .white)
    }
}
