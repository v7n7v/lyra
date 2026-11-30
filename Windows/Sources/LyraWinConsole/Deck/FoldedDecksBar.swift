import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// The two decks folded into one 40 dp line while the crate is open (spec §2.8; Mac `FoldedDeckLine`):
/// `[play] ● DECK A <title> 1:41 −0:35 128.0 BPM 8B [SYNC]  [mini crossfader]  [SYNC] 9B 128.0 BPM 0:13 −4:36 <title> DECK B ● [play]`.
/// Everything else of a deck (hot cues, effects, EQ) is one Esc away.
public final class FoldedDecksBar: View {
    public static let height = 40.0
    public let model: StudioViewModel
    let card = Panel(fill: Style.panelOuter, border: Style.hairline, cornerRadius: 12)
    let a: FoldedDeckHalf
    let b: FoldedDeckHalf
    let crossfader: Fader
    public var dropHighlight: DeckID? { didSet { if dropHighlight != oldValue { setNeedsDisplay() } } }
    /// The SYNC keys (Advanced). Lite's folded line has none (Mac `LiteFoldedDecks`).
    public var showsSync = true {
        didSet { if showsSync != oldValue { a.showsSync = showsSync; b.showsSync = showsSync } }
    }

    public init(model: StudioViewModel) {
        self.model = model
        a = FoldedDeckHalf(model: model, deck: .a)
        b = FoldedDeckHalf(model: model, deck: .b)
        crossfader = Fader(frame: .zero, orientation: .horizontal, minimum: -1, maximum: 1, value: 0, defaultValue: 0,
                           fillMode: .split(left: Style.deckADim, right: Style.deckBDim), capAccent: Style.deckB)
        super.init(frame: .zero)
        for v in [card, a, b, crossfader] as [View] { addSubview(v) }
        crossfader.capSizeOverride = Size(16, 20)
        crossfader.tickCount = 2
        crossfader.detentValue = 0
        crossfader.onChange = { [unowned self] v in
            self.model.updateMasterParamsLive(isFinal: !self.crossfader.isDragging) { $0.crossfader = Float(v) }
        }
        crossfader.onGestureEnded = { [unowned self] in
            let v = Float(self.crossfader.value)
            self.model.updateMasterParamsLive(isFinal: true) { $0.crossfader = v }
        }
        sync()
    }

    public override func layoutSubviews() {
        card.frame = bounds
        let mid = 90.0, pad = 10.0
        let half = max(0, (bounds.width - pad * 2 - mid - 20) / 2)
        a.frame = Rect(pad, 0, half, bounds.height)
        crossfader.frame = Rect(bounds.midX - mid / 2, 8, mid, 24)
        b.frame = Rect(bounds.width - pad - half, 0, half, bounds.height)
    }

    /// Which deck a drop at a local point lands on: the left half is A, the right half B.
    public func deck(atLocalX x: Double) -> DeckID { x < bounds.midX ? .a : .b }

    func sync() {
        a.sync(); b.sync()
        if !crossfader.isDragging { crossfader.value = Double(model.transitionVisual.state?.crossfader ?? model.masterParams.crossfader) }
    }

    func tick() {
        a.tick(); b.tick()
        if let v = model.transitionVisual.state, !crossfader.isDragging { crossfader.value = Double(v.crossfader) }
    }

    public override func drawOverlay(_ c: Canvas) {
        guard let d = dropHighlight else { return }
        let r = d == .a ? Rect(0, 0, bounds.midX, bounds.height) : Rect(bounds.midX, 0, bounds.midX, bounds.height)
        c.fillRoundedRect(r.inset(1), radius: 11, Color(0, 0, 0, 0.32))
        c.strokeRoundedRect(r.inset(1.5), radius: 10, Style.deck(d).withAlpha(0.75), width: 1.5)
        c.text("Drop to load \(d.displayName)", in: r, style: Style.ui(12, weight: 600, align: .center), color: .white)
    }
}

/// One deck's half of the folded line. Deck B is the mirror image of deck A.
final class FoldedDeckHalf: View {
    let model: StudioViewModel
    let deck: DeckID
    let play: Keycap
    let label: TextView
    let title = TextView("", style: Style.ui(12.5, weight: 600), color: Style.textPrimary)
    let elapsed = DynamicText("--:--", style: Style.mono(11.5, weight: 700), color: Style.textPrimary)
    let remaining = DynamicText("--:--", style: Style.mono(11, weight: 500), color: Style.textTertiary)
    let bpm = TextView("— BPM", style: Style.mono(11, weight: 600), color: Style.textSecondary)
    let keyText = ChipView()
    let syncKey: Keycap
    private var isPlayingShown: Bool?
    var showsSync = true { didSet { if showsSync != oldValue { syncKey.isHidden = !showsSync; setNeedsLayout() } } }

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        play = Keycap(legend: "", mode: .latching, ledColor: Style.ledGreen, showsLED: false, style: .small)
        label = TextView("DECK \(deck.rawValue)", style: Style.ui(10, weight: 700, align: deck == .a ? .leading : .trailing, spacing: 0.8), color: Style.deck(deck))
        syncKey = Keycap(legend: "SYNC", mode: .momentary, ledColor: Style.ledBlue, showsLED: true, style: .small)
        super.init(frame: .zero)
        for v in [play, label, title, elapsed, remaining, bpm, keyText, syncKey] as [View] { addSubview(v) }
        play.faceContent = { [unowned self] c, f, _ in
            let playing = self.model.deckState(self.deck).isPlaying
            let g = Rect(f.midX - 5, f.midY - 6, 11, 12)
            if playing {
                for r in Glyph.pauseBars(in: g) { c.fillRoundedRect(r, radius: 1, Style.ledGreen) }
            } else {
                c.fill(Glyph.play(in: g), Color(hex: 0xEDEFF3))
            }
        }
        play.setClickAction(latched: { [unowned self] in self.model.deckState(self.deck).isPlaying }) { [unowned self] in
            self.model.togglePlayPause(self.deck)
            self.model.noteDeckTouched(self.deck, kind: .transport)
        }
        syncKey.legendSize = 10
        syncKey.onClick = { [unowned self] in self.model.syncTempo(self.deck); self.model.noteDeckTouched(self.deck, kind: .tempo) }
        keyText.useMono = false
        elapsed.style = Style.mono(11.5, weight: 700, align: .leading)
        remaining.style = Style.mono(11, weight: 500, align: .leading)
        bpm.style = Style.mono(11, weight: 600, align: deck == .a ? .leading : .trailing)
        title.style = Style.ui(12.5, weight: 600, align: deck == .a ? .leading : .trailing)

    }

    override func layoutSubviews() {
        let h = bounds.height
        // Fixed widths from the outside in; the title takes the rest.
        var items: [(View, Double)] = [(play, 36), (label, 56), (title, 0), (elapsed, 38), (remaining, 46), (bpm, 78), (keyText, 40), (syncKey, 56)]
        if !showsSync { items.removeLast() }
        // Deck B mirrors the layout but keeps the times in reading order: SYNC, key, BPM, elapsed, remaining, title, name, play.
        let mirrored: [(View, Double)] = (showsSync ? [items[7]] : []) + [items[6], items[5], items[3], items[4], items[2], items[1], items[0]]
        let ordered: [(View, Double)] = deck == .a ? items : mirrored
        let fixed = items.reduce(0.0) { $0 + $1.1 } + Double(items.count - 1) * 8
        let flex = max(0, bounds.width - fixed)
        var x = 0.0
        for (v, w) in ordered {
            let width = v === title ? flex : w
            let height: Double = v === play ? 32 : (v === syncKey ? 28 : (v === keyText ? 22 : 18))
            v.frame = Rect(x, (h - height) / 2, width, height)
            x += width + 8
        }
        // In the mirrored half the times read away from the title: B shows "0:13 −4:36" left of the title.
    }


    func sync() {
        let st = model.deckState(deck)
        let name = FoldedDeckLineText.make(title: st.track?.title, currentTime: st.currentTime, duration: st.duration,
                                           bpm: st.displayBPM > 0 ? st.displayBPM : nil, keyCamelot: model.deckAnalysis[deck]?.key?.camelot)
        title.text = name.name
        title.color = name.hasTrack ? Style.textPrimary : Style.textQuiet
        bpm.text = name.bpm
        if let k = name.key {
            keyText.isHidden = false
            keyText.text = k

        } else {
            keyText.isHidden = true
        }
        play.isOn = st.isPlaying
        if isPlayingShown != st.isPlaying { isPlayingShown = st.isPlaying; play.invalidateLayers() }
        needsLayout = true
    }

    func tick() {
        let st = model.deckState(deck)
        let live = model.telemetry.playhead(for: deck)
        let time = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : st.currentTime
        let duration = live.duration > 0 ? live.duration : st.duration
        elapsed.text = DeckClockText.clock(time)
        remaining.text = DeckClockText.remaining(elapsed: time, duration: duration)
    }
}
