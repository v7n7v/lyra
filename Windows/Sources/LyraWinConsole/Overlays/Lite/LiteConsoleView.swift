import Foundation
import LyraWinUI
import LyraWinAppModel
import LyraCore
import LyraDSP

// The Lite console's content (spec 2.10 and 3.8; Mac: Views/LiteConsoleView.swift, Views/Lite/*). One engine and one AI DJ:
// Lite only changes what is on screen, so switching never stops the music. The shell owns the header, the window layout
// and the crate; it places this view (`ConsoleOverlays.liteConsole(for:)`) in the console area when
// `model.interfaceMode == .lite`. It holds the deck row (a deck card on each side of a 412 dp centre column with the
// crossfader card and the AI DJ panel) and the 92 dp Up next strip. The waveform stage is not part of Lite.

enum LiteClock {
    static func format(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

// MARK: - Deck card

/// Artwork stand-in (88 dp, radius 16): the artwork is not loaded in Lite yet, so a quiet tile with a note glyph.
private final class LiteArtwork: View, @unchecked Sendable {
    var tint = OvStyle.blue { didSet { setNeedsDisplay() } }
    init() { super.init(frame: Rect(0, 0, 88, 88)); isHitTestable = false }
    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 16, Color(hex: 0x15171C))
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 15.5, OvStyle.hairline, width: 1)
        let c = bounds.center
        canvas.fillCircle(center: Point(c.x - 7, c.y + 14), radius: 8, tint.withAlpha(0.55))
        canvas.line(from: Point(c.x + 1, c.y + 14), to: Point(c.x + 1, c.y - 20), tint.withAlpha(0.55), width: 3)
        canvas.line(from: Point(c.x + 1, c.y - 20), to: Point(c.x + 16, c.y - 14), tint.withAlpha(0.55), width: 3, roundCaps: true)
    }
}

/// The deck card progress: a 5 dp bar with the elapsed time at the left and "LEFT m:ss" at the right (click to seek).
private final class LiteProgress: View, @unchecked Sendable {
    var elapsed = 0.0 { didSet { setNeedsDisplay() } }
    var duration = 0.0 { didSet { setNeedsDisplay() } }
    var accent = OvStyle.blue
    var onSeek: ((Double) -> Void)?

    init() { super.init(frame: Rect(0, 0, 0, 28)) }
    override var cursor: Cursor { .hand }

    private var barRect: Rect { Rect(0, 2, bounds.width, 5) }
    override func mouseDown(_ e: MouseEvent) { seek(e.location.x) }
    override func mouseDragged(_ e: MouseEvent) { seek(e.location.x) }
    private func seek(_ x: Double) {
        guard duration > 0, bounds.width > 0 else { return }
        onSeek?(clamp(x / bounds.width, 0, 1) * duration)
    }

    override func draw(_ canvas: Canvas) {
        let r = barRect
        canvas.fillRoundedRect(r, radius: 2.5, Color(1, 1, 1, 0.1))
        let f = duration > 0 ? clamp(elapsed / duration, 0, 1) : 0
        if f > 0 { canvas.fillRoundedRect(Rect(0, r.y, max(5, r.width * f), 5), radius: 2.5, accent) }
        canvas.text(LiteClock.format(duration > 0 ? elapsed : nil), in: Rect(0, 12, 80, 14), style: OvStyle.mono(10.5, weight: 500), color: OvStyle.secondary)
        let left = duration > 0 ? "LEFT " + LiteClock.format(max(0, duration - elapsed)) : "LEFT --:--"
        canvas.text(left, in: Rect(bounds.width - 120, 12, 120, 14), style: OvStyle.mono(10.5, weight: 500, align: .trailing), color: OvStyle.secondary)
    }
}

/// The BPM pill ("124.0 BPM", mono 20 / 700).
private final class LiteBPMPill: View, @unchecked Sendable {
    var text = "--" { didSet { setNeedsDisplay() } }
    init() { super.init(frame: Rect(0, 0, 150, 40)); isHitTestable = false }
    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 20, Color(hex: 0x121418))
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 19.5, OvStyle.hairline, width: 1)
        let bpm = OvMetrics.width(text, OvStyle.mono(20, weight: 700))
        let unit = OvMetrics.width("BPM", OvStyle.ui(10, weight: 600))
        let x = bounds.midX - (bpm + 4 + unit) / 2
        canvas.text(text, in: Rect(x, 0, bpm + 2, bounds.height), style: OvStyle.mono(20, weight: 700), color: OvStyle.title)
        canvas.text("BPM", in: Rect(x + bpm + 4, 12, unit + 2, bounds.height - 12), style: OvStyle.ui(10, weight: 600), color: OvStyle.tertiary)
    }
}

/// A small status pill ("DECK A", "ON AIR", "NOW PLAYING"), optionally with a dot.
private final class LitePill: View, @unchecked Sendable {
    var text: String { didSet { setNeedsDisplay() } }
    var dot: Color? { didSet { setNeedsDisplay() } }
    var litDot = true
    init(_ text: String, dot: Color? = nil) {
        self.text = text; self.dot = dot
        super.init(frame: Rect(0, 0, 80, 22))
        isHitTestable = false
    }
    var fittingWidth: Double { OvMetrics.width(text, OvStyle.ui(10, weight: 700, spacing: 0.8)) + 20 + (dot == nil ? 0 : 14) }
    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 11, Color(hex: 0x121418))
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 10.5, OvStyle.hairline, width: 1)
        var x = 10.0
        if let dot { LEDPainter.draw(canvas, rect: Rect(x, bounds.midY - 3.5, 7, 7), color: dot, on: litDot, shape: .dot); x += 14 }
        canvas.text(text, in: Rect(x, 0, bounds.width - x - 6, bounds.height), style: OvStyle.ui(10, weight: 700, spacing: 0.8), color: Color(1, 1, 1, 0.9))
    }
}

/// One deck: pills, now playing, progress, the play key and the BPM badge with its ÷2 / ×2 keys. No platter, hot cues,
/// effects, SYNC or tempo fader.
final class LiteDeckCardView: View, @unchecked Sendable {
    let model: StudioViewModel
    let deck: DeckID
    private let accent: Color
    private let deckPill: LitePill
    private let onAir = LitePill("ON AIR", dot: OvStyle.red)
    private let status = LitePill("EMPTY")
    private let art = LiteArtwork()
    private let titleLabel = OvParagraph("", style: Theme.text(22, weight: 700), color: OvStyle.title, maxLines: 2)
    private let artistLabel = Label("", style: OvStyle.ui(15), color: OvStyle.secondary)
    private let progress = LiteProgress()
    let playKey = Keycap(frame: Rect(0, 0, 72, 50), legend: "PLAY", mode: .momentary, ledColor: Theme.ledGreen)
    let halfKey = Keycap(frame: Rect(0, 0, 42, 40), legend: "÷2", mode: .momentary, ledColor: Theme.ledAmber)
    let doubleKey = Keycap(frame: Rect(0, 0, 42, 40), legend: "×2", mode: .momentary, ledColor: Theme.ledAmber)
    private let bpm = LiteBPMPill()
    private let bpmBox = View(frame: .zero)
    private let nextBadge = LitePill("NEXT")
    private let observer = ModelObserver()
    /// What the card shows now (tests).
    private(set) var shownTitle = ""
    private(set) var shownStatus = ""
    private(set) var shownBPM = ""

    init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        accent = deck == .a ? OvStyle.blue : Theme.accentB
        deckPill = LitePill("DECK \(deck.rawValue)", dot: deck == .a ? OvStyle.blue : Theme.accentB)
        super.init(frame: .zero)
        for v in [deckPill, onAir, status, art, titleLabel, artistLabel, progress, playKey, halfKey, doubleKey, bpm, nextBadge] as [View] { addSubview(v) }
        onMain { self.build() }
    }

    @MainActor private func build() {
        playKey.onRelease = { [model, deck] in model.togglePlayPause(deck) }
        halfKey.onRelease = { [model, deck] in model.setTempoMultiplier(deck, TempoFixKey.half.multiplier(afterPressingFrom: model.tempoMultiplier(for: deck))) }
        doubleKey.onRelease = { [model, deck] in model.setTempoMultiplier(deck, TempoFixKey.double.multiplier(afterPressingFrom: model.tempoMultiplier(for: deck))) }
        progress.accent = accent
        progress.onSeek = { [model, deck] s in model.seek(deck, to: s) }
        art.tint = accent
        observer.watch(model)
        observer.watch(model.autopilot)
        observer.onChange = { [weak self] in self?.refresh() }
        ConsoleOverlays.anchors.register(.liteDeck(deck), view: self)
        ConsoleOverlays.anchors.register(.liteTempoFix(deck), view: bpmBox)
        addSubview(bpmBox)
        bpmBox.isHitTestable = false
        refresh()
    }

    func refresh() {
        onMain {
            let state = model.deckState(deck)
            let hasTrack = state.track != nil && state.track?.title.isEmpty == false
            let gains = CrossfaderMath.gains(position: model.masterParams.crossfader, curve: model.masterParams.crossfaderCurve)
            let gain = deck == .a ? gains.0 : gains.1
            let isOnAir = gain > 0.08 && state.params.channelFader > 0.05
            var next = false
            if let preview = model.autopilotReadoutPreview { next = preview.nextDeck == deck }
            else if model.autopilotIsEnabled, let nextID = model.autopilotNextTrackID, let id = state.track?.id { next = nextID == id && !isOnAir }

            shownTitle = hasTrack ? (state.track?.title ?? "Untitled Track") : "No Track Loaded"
            titleLabel.text = shownTitle
            if let s = model.deckAdapterStatus[deck] { artistLabel.text = s; artistLabel.color = OvStyle.amber }
            else if let t = state.track { artistLabel.text = t.artist.isEmpty ? "Unknown Artist" : t.artist; artistLabel.color = OvStyle.secondary }
            else { artistLabel.text = "Pick a song from the crate below"; artistLabel.color = OvStyle.secondary }
            shownStatus = state.isPlaying ? "NOW PLAYING" : (state.track == nil ? "EMPTY" : (next ? "UP NEXT" : "CUED"))
            status.text = shownStatus
            onAir.isHidden = !(state.isPlaying && isOnAir)
            nextBadge.isHidden = !next || state.isPlaying
            progress.elapsed = state.currentTime
            progress.duration = state.duration

            playKey.legend = state.isPlaying ? "PAUSE" : "PLAY"
            playKey.isOn = state.isPlaying
            playKey.showsLED = true
            playKey.isEnabled = state.track != nil

            let multiplier = model.tempoMultiplier(for: deck)
            halfKey.showsLED = TempoFixKey.half.isLit(for: multiplier)
            doubleKey.showsLED = TempoFixKey.double.isLit(for: multiplier)
            halfKey.isEnabled = hasTrack; doubleKey.isEnabled = hasTrack
            shownBPM = model.effectiveBPM(deck).map { $0 > 0 ? String(format: "%.1f", $0) : "—" } ?? "—"
            bpm.text = shownBPM
            invalidateLayoutChain()
        }
    }

    override func layoutSubviews() {
        let w = bounds.width
        let p = 18.0
        deckPill.frame = Rect(p, p, deckPill.fittingWidth, 22)
        status.frame = Rect(w - p - status.fittingWidth, p, status.fittingWidth, 22)
        onAir.frame = Rect(status.frame.x - 8 - onAir.fittingWidth, p, onAir.fittingWidth, 22)
        // Middle: artwork and the song.
        let midY = p + 24 + 12
        art.frame = Rect(p, midY, 88, 88)
        let tx = p + 88 + 16
        let tw = max(0, w - tx - p)
        titleLabel.frame = Rect(tx, midY, tw, titleLabel.fittingHeight(width: tw))
        artistLabel.frame = Rect(tx, titleLabel.frame.maxY + 4, tw, 20)
        nextBadge.frame = Rect(tx, art.frame.maxY - 22, nextBadge.fittingWidth, 22)
        // Progress and the bottom row.
        let bottomY = bounds.height - p - 50
        progress.frame = Rect(p, bottomY - 14 - 28, w - 2 * p, 28)
        playKey.frame = Rect(p, bottomY, 72, 50)
        var right = w - p
        doubleKey.frame = Rect(right - 42, bottomY + 5, 42, 40); right -= 42 + 6
        bpm.frame = Rect(right - 150, bottomY + 5, 150, 40); right -= 150 + 6
        halfKey.frame = Rect(right - 42, bottomY + 5, 42, 40)
        bpmBox.frame = Rect(halfKey.frame.x, bottomY + 5, w - p - halfKey.frame.x, 40)
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 26, OvStyle.card)
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 25.5, OvStyle.hairline, width: 1)
        canvas.strokeRoundedRect(bounds.inset(1.5), radius: 24.5, Color(1, 1, 1, 0.05), width: 1)
    }
}

// MARK: - Centre column

/// The crossfader card (64 dp tall): A, the fader, B.
final class LiteCrossfaderCard: View, @unchecked Sendable {
    let model: StudioViewModel
    let fader = Fader(frame: Rect(0, 0, 0, 44), orientation: .horizontal, minimum: -1, maximum: 1, value: 0, defaultValue: 0,
                      fillMode: .none, capAccent: Theme.accentB)

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        addSubview(fader)
        fader.onChange = { [model] v in
            MainActor.assumeIsolated { model.updateMasterParamsLive(isFinal: false) { $0.crossfader = Float(v) } }
        }
        fader.onGestureEnded = { [model, weak fader] in
            let v = Float(fader?.value ?? 0)
            MainActor.assumeIsolated { model.updateMasterParamsLive(isFinal: true) { $0.crossfader = v } }
        }
    }

    func refresh() {
        onMain { if fader.value != Double(model.masterParams.crossfader) { fader.value = Double(model.masterParams.crossfader) } }
    }

    override func layoutSubviews() {
        fader.frame = Rect(48, (bounds.height - 44) / 2, max(0, bounds.width - 96), 44)
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 26, OvStyle.card)
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 25.5, OvStyle.hairline, width: 1)
        canvas.text("A", in: Rect(20, 0, 24, bounds.height), style: Theme.text(15, weight: 700), color: OvStyle.blue)
        canvas.text("B", in: Rect(bounds.width - 44, 0, 24, bounds.height), style: Theme.text(15, weight: 700, align: .trailing), color: Theme.accentB)
    }
}

/// The readout window: "MIX IN 1:25" and the plan (mono title, one or more detail lines).
private final class LiteReadout: View, @unchecked Sendable {
    var title = "" { didSet { setNeedsDisplay() } }
    var detail = "" { didSet { setNeedsDisplay() } }
    var accent = OvStyle.secondary { didSet { setNeedsDisplay() } }
    var progress: Double? { didSet { setNeedsDisplay() } }

    init() { super.init(frame: .zero); isHitTestable = false }

    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 14, Color(hex: 0x090A0D))
        if let progress { canvas.withRoundedClip(bounds, radius: 14) { canvas.fillRect(Rect(0, 0, bounds.width * clamp(progress, 0, 1), bounds.height), accent.withAlpha(0.16)) } }
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 13.5, Color(1, 1, 1, 0.08), width: 1)
        let roomy = bounds.height >= 90
        let pad = roomy ? 20.0 : 14.0
        canvas.text(title, in: Rect(pad, roomy ? 14 : 6, bounds.width - 2 * pad, roomy ? 24 : 18),
                    style: OvStyle.mono(roomy ? 18 : 12.5, weight: 700), color: accent)
        let y = roomy ? 44.0 : 24.0
        let style = OvStyle.ui(roomy ? 13 : 11, weight: 500)
        for (i, l) in OvMetrics.wrap(detail, style: style, width: bounds.width - 2 * pad).prefix(roomy ? 3 : 1).enumerated() {
            canvas.text(l, in: Rect(pad, y + Double(i) * (roomy ? 19 : 16), bounds.width - 2 * pad, 18), style: style, color: Color(1, 1, 1, 0.62))
        }
    }
}

/// The AI DJ panel of the centre column: key, Mix now, the four transition words with a one-line explanation.
final class LiteAIDJPanelView: View, @unchecked Sendable {
    let model: StudioViewModel
    private let statusBar = LED(frame: Rect(0, 0, 14, 3), color: OvStyle.green, isOn: false, shape: .bar)
    private let titleLabel = Label("AI DJ", style: Theme.text(11, weight: 700, spacing: 1.2), color: Color(1, 1, 1, 0.6))
    private let readout = LiteReadout()
    let aiDJKey = Keycap(frame: Rect(0, 0, 100, 60), legend: "AI DJ", mode: .latching, ledColor: Theme.ledGreen)
    let mixNowKey = Keycap(frame: Rect(0, 0, 148, 60), legend: "Mix now", mode: .momentary, ledColor: Theme.accentA)
    private let transitionsLabel = Label("TRANSITIONS", style: OvStyle.ui(9.5, weight: 700, spacing: 1.0), color: Color(1, 1, 1, 0.5))
    private(set) var styleKeys: [Keycap] = []
    private let explanation = Label("", style: OvStyle.ui(11, weight: 500), color: Color(1, 1, 1, 0.5))
    private(set) var readoutTitle = ""
    private(set) var selectedStyle: LiteTransitionStyle = .auto

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        for v in [statusBar, titleLabel, readout, aiDJKey, mixNowKey, transitionsLabel, explanation] as [View] { addSubview(v) }
        onMain { self.build() }
    }

    @MainActor private func build() {
        aiDJKey.onChange = { [model] _ in model.toggleAIDJ() }
        mixNowKey.onRelease = { [model] in model.mixNow() }
        for word in LiteTransitionStyle.allCases {
            // A latching key without an LED: the chosen word sits lower in its well (the 36 dp face has no room for a bar).
            let key = Keycap(frame: Rect(0, 0, 80, 36), legend: word.label, mode: .latching, ledColor: Theme.accentA, showsLED: false)
            key.onChange = { [weak self, model] _ in
                model.updateAutopilotSettings { $0.style = LiteTransitionStyle.style(selecting: word, current: $0.style) }
                self?.refresh()
            }
            styleKeys.append(key)
            addSubview(key)
        }
        ConsoleOverlays.anchors.register(.liteAutopilot, view: aiDJKey)
        ConsoleOverlays.anchors.register(.liteMixNow, view: mixNowKey)
        ConsoleOverlays.anchors.register(.liteStyle, view: self)
        refresh()
    }

    func refresh() {
        onMain {
            let on = model.autopilotReadoutPreview?.enabled ?? model.isAIDJOn
            statusBar.isOn = on
            titleLabel.color = Color(1, 1, 1, on ? 0.95 : 0.6)
            aiDJKey.isOn = on
            let readoutModel = LiteAutopilotReadout.make(enabled: on, phase: model.autopilotReadoutPreview?.phase ?? model.autopilot.phase,
                                                         summary: model.autopilotReadoutPreview?.summary ?? model.autopilot.planSummary)
            readout.title = readoutModel.title
            readoutTitle = readoutModel.title
            readout.detail = readoutModel.detail ?? ""
            readout.progress = readoutModel.progress
            readout.accent = readoutModel.isWarning ? OvStyle.amber : (on ? OvStyle.green : Color(1, 1, 1, 0.55))
            let canMix = model.mixNowAvailable
            mixNowKey.isEnabled = canMix
            mixNowKey.isOn = model.isAutoTransitioning
            let word = LiteTransitionStyle(style: model.settings.autopilot.style)
            selectedStyle = word
            for (key, w) in zip(styleKeys, LiteTransitionStyle.allCases) { key.isOn = w == word }
            explanation.text = word.detail
        }
    }

    override func layoutSubviews() {
        let p = 18.0
        let w = bounds.width
        statusBar.frame = Rect(p, p + 6, 14, 3)
        titleLabel.frame = Rect(p + 22, p, 100, 16)
        let keysY = bounds.height - p - 36 - 6 - 14 - 8 - 18 - 14 - 60 - 4
        let readoutTop = p + 16 + 10
        readout.frame = Rect(p, readoutTop, w - 2 * p, max(46, min(150, keysY - readoutTop - 14)))
        let rowY = readout.frame.maxY + 14
        mixNowKey.frame = Rect(w - p - 148, rowY, 148, 60)
        aiDJKey.frame = Rect(p, rowY, w - 2 * p - 148 - 10, 60)
        let tLabelY = rowY + 60 + 16
        transitionsLabel.frame = Rect(p, tLabelY, 200, 14)
        let each = (w - 2 * p - 3 * 6) / 4
        for (i, k) in styleKeys.enumerated() { k.frame = Rect(p + Double(i) * (each + 6), tLabelY + 20, each, 36) }
        explanation.frame = Rect(p + 3, tLabelY + 20 + 36 + 8, w - 2 * p, 16)
    }

    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 26, OvStyle.card)
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 25.5, OvStyle.hairline, width: 1)
    }
}

/// The 412 dp centre column.
final class LiteCenterColumnView: View, @unchecked Sendable {
    static let width = 412.0
    let crossfader: LiteCrossfaderCard
    let aiDJ: LiteAIDJPanelView

    init(model: StudioViewModel) {
        crossfader = LiteCrossfaderCard(model: model)
        aiDJ = LiteAIDJPanelView(model: model)
        super.init(frame: .zero)
        addSubview(crossfader); addSubview(aiDJ)
        ConsoleOverlays.anchors.register(.liteCrossfader, view: crossfader)
    }

    func refresh() { crossfader.refresh(); aiDJ.refresh() }

    override func layoutSubviews() {
        crossfader.frame = Rect(0, 0, bounds.width, 64)
        aiDJ.frame = Rect(0, 74, bounds.width, max(0, bounds.height - 74))
    }
}

// MARK: - Up next

/// A queue tile (262 x 62): number, title, artist and the pin.
private final class LiteQueueTile: View, @unchecked Sendable {
    var number = 0 { didSet { setNeedsDisplay() } }
    var title = "" { didSet { setNeedsDisplay() } }
    var artist = "" { didSet { setNeedsDisplay() } }
    var pinned = false { didSet { setNeedsDisplay() } }
    init() { super.init(frame: Rect(0, 0, 262, 62)); isHitTestable = false }
    override func draw(_ canvas: Canvas) {
        canvas.fillRoundedRect(bounds, radius: 12, Color(hex: 0x15171C))
        canvas.strokeRoundedRect(bounds.inset(0.5), radius: 11.5, OvStyle.hairline, width: 1)
        canvas.fillRoundedRect(Rect(8, 8, 46, 46), radius: 8, Color(hex: 0x0C0D10))
        canvas.text("\(number)", in: Rect(8, 8, 46, 46), style: OvStyle.mono(15, weight: 700, align: .center), color: OvStyle.secondary)
        canvas.text(title, in: Rect(64, 11, bounds.width - 64 - 30, 18), style: OvStyle.ui(12.5, weight: 600), color: OvStyle.primary)
        canvas.text(artist, in: Rect(64, 31, bounds.width - 64 - 30, 16), style: OvStyle.ui(11), color: OvStyle.secondary)
        if pinned { canvas.fillCircle(center: Point(bounds.width - 16, 16), radius: 3.5, OvStyle.amber) }
    }
}

/// "UP NEXT", the first queue tiles and "Manage" (92 dp). The crate's Up next column is where the queue is managed.
final class LiteUpNextStripView: View, @unchecked Sendable {
    static let height = 92.0
    let model: StudioViewModel
    private let caption = Label("UP NEXT", style: OvStyle.ui(10, weight: 700, spacing: 0.8), color: OvStyle.tertiary)
    private let manage = OvButton("Manage")
    private let empty = Label("Nothing queued. Add songs from the crate.", style: OvStyle.ui(12), color: OvStyle.tertiary)
    private var tiles: [LiteQueueTile] = []
    private(set) var queueTitles: [String] = []
    private let observer = ModelObserver()

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        addSubview(caption); addSubview(manage); addSubview(empty)
        onMain { self.build() }
    }

    @MainActor private func build() {
        manage.onTap = { [model] in model.selectCrateSource(.upNext) }
        observer.watch(model.queue)
        observer.onChange = { [weak self] in self?.refresh() }
        ConsoleOverlays.anchors.register(.liteUpNext, view: self)
        refresh()
    }

    func refresh() {
        onMain {
            let items = Array(model.queue.upcoming.prefix(8))
            queueTitles = items.map(\.title)
            tiles.forEach { $0.removeFromSuperview() }
            tiles = items.enumerated().map { i, item in
                let t = LiteQueueTile()
                t.number = i + 1; t.title = item.title; t.artist = item.artist; t.pinned = item.pinned
                addSubview(t)
                return t
            }
            empty.isHidden = !items.isEmpty
            needsLayout = true
        }
    }

    override func layoutSubviews() {
        caption.frame = Rect(18, 6, 80, 14)
        manage.frame = Rect(bounds.width - 18 - manage.fittingWidth, 2, manage.fittingWidth, 24)
        var x = 18.0
        for t in tiles {
            if x + 262 > bounds.width - 18 + 1 { t.isHidden = true; continue }
            t.isHidden = false
            t.frame = Rect(x, 24, 262, 62)
            x += 262 + 10
        }
        empty.frame = Rect(18, 44, bounds.width - 36, 18)
    }
}

// MARK: - The Lite console

/// The Lite console content: the deck row (a deck card either side of the centre column) and the 92 dp Up next strip.
/// The deck row takes the height left over (340 dp or more); the strip sits under it, 10 dp below.
public final class LiteConsoleView: View, @unchecked Sendable {
    public let model: StudioViewModel
    public static let stripHeight = 92.0
    public static let centerWidth = 412.0
    public static let gap = 10.0
    public static let deckGap = 14.0
    let deckA: LiteDeckCardView
    let deckB: LiteDeckCardView
    let center: LiteCenterColumnView
    let upNext: LiteUpNextStripView
    private let observer = ModelObserver()

    public init(model: StudioViewModel) {
        self.model = model
        deckA = LiteDeckCardView(model: model, deck: .a)
        deckB = LiteDeckCardView(model: model, deck: .b)
        center = LiteCenterColumnView(model: model)
        upNext = LiteUpNextStripView(model: model)
        super.init(frame: .zero)
        for v in [deckA, center, deckB, upNext] as [View] { addSubview(v) }
        onMain {
            observer.watch(model)
            observer.watch(model.autopilot)
            observer.onChange = { [weak self] in self?.center.refresh() }
            center.refresh()
        }
    }

    /// The frames of the parts for a content frame of `size` (pure, for the shell and tests).
    public static func layout(in size: Size) -> (deckA: Rect, center: Rect, deckB: Rect, upNext: Rect) {
        let rowH = max(0, size.height - stripHeight - gap)
        let deckW = max(0, (size.width - centerWidth - 2 * deckGap) / 2)
        return (Rect(0, 0, deckW, rowH),
                Rect(deckW + deckGap, 0, centerWidth, rowH),
                Rect(deckW + deckGap + centerWidth + deckGap, 0, deckW, rowH),
                Rect(0, rowH + gap, size.width, stripHeight))
    }

    public override func layoutSubviews() {
        let f = Self.layout(in: bounds.size)
        deckA.frame = f.deckA; center.frame = f.center; deckB.frame = f.deckB; upNext.frame = f.upNext
    }
}
