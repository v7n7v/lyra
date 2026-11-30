import Foundation
import LyraCore
import LyraWinAudio
import LyraWinUI
import LyraWinAppModel

/// One deck (spec §2.4, §3.3; Mac `DeckView`): the "DECK A" chip and source, the platter with the artwork and the
/// now-playing text, the tempo row (BPM, SYNC, tempo fader, rate), the progress bar, the transport (play and four hot
/// cues) and the effects tray (effect key, WET, FX ON). A and B are identical; the colours follow the deck.
public final class DeckView: View, ConsoleAnchored {
    public let model: StudioViewModel
    public let deck: DeckID

    let card: Panel = { let p = Panel(fill: Style.panelCard, border: Style.hairline, cornerRadius: 26); p.hardware = true; return p }()
    let chip: DeckChipView
    let service = TextView("", style: Style.ui(12, weight: 500, align: .trailing), color: Style.textTertiary)
    let platter: PlatterView
    let artwork: ArtworkView
    let status = TextView("", style: Style.ui(10, weight: 700, spacing: 1.0), color: Style.textSecondary)
    let statusDot = LED(frame: Rect(0, 0, 6, 6), color: Style.ledGreen, isOn: false)
    let titleView = TextView("", style: Style.ui(22, weight: 700, spacing: -0.35), color: Style.textTitle)
    let artistView = TextView("", style: Style.ui(15), color: Style.textSecondary)
    let albumView = TextView("", style: Style.ui(11.5), color: Color(1, 1, 1, 0.48))
    let keyBadge = ChipView()
    let bpmPill = ChipView()
    let bpm: BPMReadoutView
    let syncKey: Keycap
    let pitch: Fader
    let rate = DynamicText("1.000×", style: Style.mono(11.5, weight: 700, align: .trailing), color: Color(1, 1, 1, 0.88))
    let rateZone = ClickZone()
    let progress: ProgressBarView
    let playKey: Keycap
    var pads: [Keycap] = []
    /// The Cues | Sounds switch (Mac: `DeckPadModeSwitch`): two mini keycaps in the header.
    let cuesKey = Keycap(legend: "Cues", mode: .latching, ledColor: Style.ledBlue, showsLED: false, style: .small)
    let soundsKey = Keycap(legend: "Sounds", mode: .latching, ledColor: Style.ledBlue, showsLED: false, style: .small)
    let tray = Panel(fill: Style.panelTray, border: Style.hairline, cornerRadius: 16)
    let effectKey: DeckEffectKey
    let wet: Knob
    let wetLabel = TextView("WET", style: Style.ui(10, weight: 700, align: .center, spacing: 0.4), color: Style.textSecondary)

    private var fxOn = false
    /// Sounds mode: what each pad last showed (to redraw only on a change), and which pads this view has down.
    private(set) var padShown: [PadFace] = Array(repeating: PadFace(), count: 4)
    private var padFired: [Bool] = [false, false, false, false]
    private var padPressedEmpty: [Bool] = [false, false, false, false]
    private var anyPadPlaying = false
    private var hotCueTimes: [Int: Double] = [:]
    private var lastPlaying: Bool?
    private var isNextUp = false
    private var isLive = false
    private var artworkKey = ""
    public var dropHighlight = false { didSet { if dropHighlight != oldValue { setNeedsDisplay() } } }

    public init(model: StudioViewModel, deck: DeckID) {
        self.model = model
        self.deck = deck
        chip = DeckChipView(deck: deck)
        platter = PlatterView(model: model, deck: deck)
        artwork = ArtworkView(accent: Style.deck(deck))
        bpm = BPMReadoutView(model: model, deck: deck)
        syncKey = Keycap(legend: "SYNC", mode: .momentary, ledColor: Style.ledBlue, showsLED: true, style: .small)
        pitch = Fader(frame: .zero, orientation: .horizontal, minimum: 0.85, maximum: 1.15, value: 1, defaultValue: 1,
                      fillMode: .none, capAccent: Style.deckB)
        progress = ProgressBarView(model: model, deck: deck)
        playKey = Keycap(legend: "", mode: .latching, ledColor: Style.ledGreen, showsLED: true, style: .tight)
        effectKey = DeckEffectKey(ledColor: Style.ledBlue)
        wet = Knob(frame: Rect(0, 0, 48, 48), minimum: 0, maximum: 1, value: 0.35, defaultValue: 0.35, bipolar: false,
                   ringColor: Style.ledBlue)
        super.init(frame: .zero)
        for _ in 0..<4 { pads.append(Keycap(legend: "", mode: .momentary, ledColor: Style.ledBlue, showsLED: true, style: .tight)) }
        let views: [View] = [card, chip, service, platter, artwork, status, statusDot, titleView, artistView, albumView, keyBadge, bpmPill, bpm,
                             syncKey, pitch, rate, rateZone, progress, playKey, tray, effectKey, wet, wetLabel, cuesKey, soundsKey] + pads
        for v in views { addSubview(v) }
        wire()
        sync()
    }

    // MARK: Layout

    public struct Frames: Equatable {
        public var isCompact: Bool
        public var padding: Double
        public var header, platter, artwork, textStack, chips, tempo, progress, transport, tray: Rect
    }

    /// The deck's blocks for a card of `size` (spec §2.4). A card under 560 dp wide uses the compact metrics (platter
    /// 160, artwork 72, padding 16); the slack in the console row is spread over the five gaps.
    public static func frames(size: Size) -> Frames {
        let compact = size.width < 560
        let pad = compact ? 16.0 : 20.0
        let platter = compact ? 160.0 : 192.0
        let art = compact ? 72.0 : 88.0
        let heights = [28.0, platter, 36, 14, 58, 76]
        let gap = max(10, (size.height - pad * 2 - heights.reduce(0, +)) / 5)
        let w = size.width - pad * 2
        var y = pad
        func row(_ h: Double) -> Rect { let r = Rect(pad, y, w, h); y += h + gap; return r }
        let header = row(heights[0]), plat = row(platter), tempo = row(heights[2]), prog = row(heights[3]), trans = row(heights[4]), tr = row(heights[5])
        let x0 = plat.x + platter + 16
        let artR = Rect(x0, plat.y + 4, art, art)
        let textX = x0 + art + 14
        let stack = Rect(textX, plat.y + 4, max(0, size.width - pad - textX), art)
        let chips = Rect(x0, artR.maxY + 14, size.width - pad - x0, 24)
        return Frames(isCompact: compact, padding: pad, header: header, platter: Rect(plat.x, plat.y, platter, platter), artwork: artR,
                      textStack: stack, chips: chips, tempo: tempo, progress: prog, transport: trans, tray: tr)
    }

    override public func layoutSubviews() {
        let f = Self.frames(size: bounds.size)
        let g = window?.graphics
        card.frame = bounds
        chip.frame = Rect(f.header.x, f.header.y, 190, 28)
        service.frame = Rect(f.header.maxX - 110, f.header.y, 110, 28)
        // Cues | Sounds: 28 dp keys (the header's height) in the header's free space, left of the source text.
        let keyW = (cuesKey.style.wellMargin * 2) + 46, soundsW = (soundsKey.style.wellMargin * 2) + 58
        soundsKey.frame = Rect(service.frame.x - 8 - soundsW, f.header.y, soundsW, 28)
        cuesKey.frame = Rect(soundsKey.frame.x - 4 - keyW, f.header.y, keyW, 28)
        platter.frame = f.platter
        artwork.frame = f.artwork
        artwork.radius = f.isCompact ? 12 : 16
        // Now playing text.
        let s = f.textStack
        status.frame = Rect(s.x + 11, s.y, s.width - 11, 14)
        statusDot.frame = Rect(s.x, s.y + 4, 6, 6)
        titleView.style = Style.ui(f.isCompact ? 17 : 22, weight: 700, spacing: -0.35)
        titleView.frame = Rect(s.x, s.y + 18, s.width, f.isCompact ? 22 : 28)
        artistView.style = Style.ui(f.isCompact ? 12.5 : 15)
        artistView.frame = Rect(s.x, titleView.frame.maxY + 2, s.width, 20)
        albumView.frame = Rect(s.x, artistView.frame.maxY + 2, s.width, 16)
        albumView.isHidden = f.isCompact
        // Chips under the artwork.
        var cx = f.chips.x
        if let g {
            let kw = keyBadge.isHidden ? 0 : keyBadge.fittingWidth(graphics: g)
            keyBadge.frame = Rect(cx, f.chips.y, kw, 24)
            if kw > 0 { cx += kw + 8 }
            bpmPill.frame = Rect(cx, f.chips.y, bpmPill.fittingWidth(graphics: g), 24)
        } else {
            keyBadge.frame = Rect(cx, f.chips.y, 90, 24)
            bpmPill.frame = Rect(cx + 98, f.chips.y, 110, 24)
        }
        // Tempo row.
        let t = f.tempo
        bpm.frame = Rect(t.x, t.y, f.isCompact ? 76 : 84, t.height)
        syncKey.frame = Rect(bpm.frame.maxX + 10, t.y, 48, 36)
        let rateW = 56.0
        let fx0 = syncKey.frame.maxX + 12
        pitch.frame = Rect(fx0, t.y + 3, max(40, t.maxX - rateW - 10 - fx0), 30)
        rate.frame = Rect(t.maxX - rateW, t.y + 9, rateW, 18)
        rateZone.frame = rate.frame
        progress.frame = Rect(f.progress.x - 7, f.progress.y - 2, f.progress.width + 7, 18)
        // Transport.
        let tr = f.transport
        playKey.frame = Rect(tr.x, tr.y, f.isCompact ? 72 : 80, 58)
        let px0 = playKey.frame.maxX + 10
        let pw = (tr.maxX - px0 - 3 * 10) / 4
        for (i, p) in pads.enumerated() { p.frame = Rect(px0 + Double(i) * (pw + 10), tr.y, pw, 58) }
        // Effects tray.
        tray.frame = f.tray
        let ty = f.tray.y
        wet.frame = Rect(f.tray.maxX - 10 - 48 - 4, ty + 4, 48, 48)
        wetLabel.frame = Rect(wet.frame.x - 4, wet.frame.maxY, 56, 14)
        effectKey.frame = Rect(f.tray.x + 10, ty + 16, max(60, wet.frame.x - 12 - f.tray.x - 10), 44)
        positionOverlays()
    }

    // MARK: Wiring

    private func touch(_ kind: DeckTouchKind) {
        if model.movesTarget.lastTouched != deck || model.movesTarget.explicit != nil { model.noteDeckTouched(deck, kind: kind) }
    }

    private func wire() {
        // BPM
        bpm.onOpenPopover = { [unowned self] in self.openBPMPopover() }
        bpm.onLongPress = { [unowned self] in self.openTempoFixMenu() }
        bpmPill.onTap = { [unowned self] in self.openBPMPopover() }
        bpmPill.useMono = true

        // SYNC
        syncKey.legendSize = 10.5
        syncKey.onClick = { [unowned self] in self.model.syncTempo(self.deck); self.touch(.tempo) }
        syncKey.onSecondaryClick = { [unowned self] p in self.openSyncMenu(at: p) }

        // Tempo fader
        pitch.capSizeOverride = Size(32, 24)
        pitch.tickCount = 11
        pitch.detentValue = nil
        pitch.onChange = { [unowned self] v in
            self.model.setPlaybackRateLive(self.deck, rate: v, isFinal: !self.pitch.isDragging)
            self.updateRateText(v)
        }
        pitch.onGestureEnded = { [unowned self] in
            self.model.setPlaybackRateLive(self.deck, rate: self.pitch.value, isFinal: true)
            self.touch(.tempo)
        }
        rateZone.onDoubleTap = { [unowned self] in self.model.setPlaybackRateLive(self.deck, rate: 1.0, isFinal: true) }

        // Transport
        playKey.faceContent = { [unowned self] c, face, _ in self.drawPlayGlyph(c, face) }
        playKey.setClickAction(latched: { [unowned self] in self.model.deckState(self.deck).isPlaying }) { [unowned self] in
            self.model.togglePlayPause(self.deck)
            self.touch(.transport)
        }
        for (slot, pad) in pads.enumerated() {
            pad.faceContent = { [unowned self] c, face, _ in self.drawPad(c, face, slot) }
            pad.onPress = { [unowned self] in self.padPressed(slot) }
            pad.onRelease = { [unowned self] in self.padReleased(slot) }
            pad.onClick = { [unowned self] in self.padClicked(slot) }
            pad.onSecondaryClick = { [unowned self] p in self.openPadMenu(slot, at: p) }
        }
        // Cues | Sounds
        for (key, mode) in [(cuesKey, PadMode.cues), (soundsKey, .sounds)] {
            key.legendSize = 11
            key.onChange = { [unowned self] _ in
                self.model.setPadMode(self.deck, mode)
                self.sync()
            }
        }

        // Effects
        // One split key: the main area switches the effect on and off, the chevron opens the menu.
        effectKey.onToggle = { [unowned self] in
            guard self.model.isActionAllowed(.effects) else { return }
            self.model.toggleDeckEffect(self.deck)
        }
        effectKey.onMenu = { [unowned self] in self.openEffectMenu() }
        wet.onChange = { [unowned self] v in
            self.model.updateDeckParamsLive(self.deck, isFinal: !self.wet.isDragging) { $0.fxWet = Float(v) }
        }
        wet.onGestureEnded = { [unowned self] in
            let v = Float(self.wet.value)
            self.model.updateDeckParamsLive(self.deck, isFinal: true) { $0.fxWet = v }
            self.touch(.effect)
        }
    }

    // MARK: Key faces

    private func drawPlayGlyph(_ c: Canvas, _ f: Rect) {
        let playing = model.deckState(deck).isPlaying
        let color = playing ? Style.ledGreen : Color(hex: 0xEDEFF3)
        let g = Rect(f.midX - 9, f.midY - 14, 20, 22)
        if playing {
            for b in Glyph.pauseBars(in: g) {
                c.fillRoundedRect(b.offsetBy(0, 1), radius: 1.5, Color(0, 0, 0, 0.6))
                c.fillRoundedRect(b, radius: 1.5, color)
            }
        } else {
            let p = Glyph.play(in: Rect(g.x + 1, g.y, g.width - 1, g.height))
            c.fill(p, at: Point(0, 1), Color(0, 0, 0, 0.6))
            c.fill(p, color)
        }
    }

    /// A pad's face: the hot cue in Cues mode, the slot's sound in Sounds mode.
    private func drawPad(_ c: Canvas, _ f: Rect, _ slot: Int) {
        if model.padMode(deck) == .sounds { drawSoundPad(c, f, slot) } else { drawHotCue(c, f, slot) }
    }

    /// Mac `DeckSoundPad.label`: the sound's name on the legend (lit while it plays), its category beneath; an empty pad
    /// shows a dash and its slot label.
    private func drawSoundPad(_ c: Canvas, _ f: Rect, _ slot: Int) {
        let face = padFace(slot)
        let number = Rect(f.x + 4, f.y + 3, f.width - 8, 20)
        let lit = face.isPlaying || pads[slot].isHeldDown
        if let name = face.name {
            c.embossedText(SoundPadText.legend(forName: name), in: number, style: Style.ui(13, weight: 800, align: .center),
                           color: lit ? Style.litLegend(face.color) : Color(1, 1, 1, 0.88))
            c.text(face.category, in: Rect(f.x + 4, f.y + 22, f.width - 8, 14), style: Style.ui(10.5, weight: 600, align: .center),
                   color: Color(1, 1, 1, 0.45))
        } else {
            c.embossedText(SoundPadText.emptyLegend, in: number, style: Style.ui(15, weight: 800, align: .center), color: Color(1, 1, 1, 0.34))
            c.text(SoundPadSlotMap.label(deck: deck, index: slot), in: Rect(f.x, f.y + 22, f.width, 14),
                   style: Style.mono(10.5, weight: 600, align: .center), color: Color(1, 1, 1, 0.30))
        }
    }

    private func drawHotCue(_ c: Canvas, _ f: Rect, _ slot: Int) {
        let cue = model.deckState(deck).hotCues[slot]
        let slotColor = [Style.ledBlue, Style.ledGreen, Style.ledAmber, Style.ledRed][slot % 4]
        let number = Rect(f.x, f.y + 3, f.width, 20)
        c.embossedText("\(slot + 1)", in: number, style: Style.ui(15, weight: 700, align: .center),
                       color: cue != nil ? Style.litLegend(slotColor) : Style.legend)
        let time = cue.map { Style.clock($0.positionSeconds) } ?? "--:--"
        c.text(time, in: Rect(f.x, f.y + 22, f.width, 14), style: Style.mono(11, weight: 600, align: .center),
               color: cue != nil ? Color(1, 1, 1, 0.9) : Style.textQuiet)
    }

    private func positionOverlays() {}

    // MARK: Popups

    private var isEffectMenuOpen: Bool { (popups?.content as? EffectMenuView)?.deck == deck }

    func openBPMPopoverForDiagnostics() { openBPMPopover() }

    private func openBPMPopover() {
        guard let popups, model.deckState(deck).track != nil else { return }
        let a = bpm.convert(.zero, to: popups)
        popups.present(BPMPopoverView(model: model, deck: deck), size: BPMPopoverView.size,
                       anchor: Rect(a.x, a.y, bpm.bounds.width, bpm.bounds.height), placement: .belowLeading)
    }

    private func openTempoFixMenu() {
        guard let popups, model.deckState(deck).track != nil else { return }
        let current = model.tempoFixChoice(for: deck)
        let rows: [(DeckTempoFixChoice, String)] = [(.half, "Halve (÷2)"), (.double, "Double (×2)"), (.normal, "Back to detected tempo")]
        let items = rows.map { choice, title in
            PopupMenuItem(title, checked: current == choice) { [model, deck] in model.setTempoFix(choice, on: deck) }
        }
        let a = bpm.convert(Point(0, bpm.bounds.height + 4), to: popups)
        popups.presentMenu(items, at: a, minWidth: 190)
    }

    private func openSyncMenu(at p: Point) {
        guard let popups else { return }
        let mode = model.settings.syncMode
        let rows: [(SyncMode, String)] = [(.tempo, "Tempo only"), (.tempoAndBeat, "Tempo + beat"), (.auto, "Auto (beat for files, tempo for streams)")]
        let items = rows.map { m, title in PopupMenuItem(title, checked: mode == m) { [model] in model.setSyncMode(m) } }
        popups.presentMenu(items, at: syncKey.convert(p, to: popups), minWidth: 190)
    }

    private func openHotCueMenu(_ slot: Int, at p: Point) {
        guard let popups else { return }
        let cue = model.deckState(deck).hotCues[slot]
        let items = [
            PopupMenuItem("Use as mix-in point", enabled: cue != nil) { [model, deck] in
                if let cue { model.setMixPoint(deck, .mixIn, at: cue.positionSeconds) }
            },
            PopupMenuItem("Use as mix-out point", enabled: cue != nil) { [model, deck] in
                if let cue { model.setMixPoint(deck, .mixOut, at: cue.positionSeconds) }
            },
            .separator,
            PopupMenuItem("Clear Hot Cue \(slot + 1)", enabled: cue != nil) { [model, deck] in model.clearHotCue(deck, slot: slot) },
        ]
        popups.presentMenu(items, at: pads[slot].convert(p, to: popups), minWidth: 190)
    }

    func openEffectMenu(tab: Int = 0) {
        guard let popups else { return }
        if isEffectMenuOpen { popups.dismiss(); return }
        guard model.isActionAllowed(.effects) else { return }
        let a = effectKey.convert(.zero, to: popups)
        popups.present(EffectMenuView(model: model, deck: deck, initialTab: tab), size: EffectMenuView.size,
                       anchor: Rect(a.x, a.y, effectKey.bounds.width, effectKey.bounds.height), placement: .above)
        effectKey.isMenuOpen = true
    }

    // MARK: Pads (Cues | Sounds)

    /// What a pad shows in Sounds mode (Cues mode: the default, so a switch of mode changes it and redraws the pad).
    struct PadFace: Equatable {
        var isSounds = false
        var name: String?
        var category = ""
        var color = Color(0.55, 0.55, 0.55)
        var isPlaying = false
    }

    private func padFace(_ slot: Int) -> PadFace { padShown[slot] }

    private func currentFace(_ slot: Int) -> PadFace {
        guard model.padMode(deck) == .sounds else { return PadFace() }
        guard let sound = model.padSound(deck, index: slot) else { return PadFace(isSounds: true) }
        return PadFace(isSounds: true, name: sound.name, category: sound.category.displayName,
                       color: SoundCategoryStyle.color(for: sound.category), isPlaying: model.isPadPlaying(deck, index: slot))
    }

    /// Reads the mode and the pad LEDs from the model (the engine's playing state does not publish, so the frame tick
    /// asks again) and redraws only the pads that changed.
    func refreshPads() {
        var any = false
        for (slot, pad) in pads.enumerated() {
            let face = currentFace(slot)
            any = any || face.isPlaying
            if face != padShown[slot] { padShown[slot] = face; pad.invalidateLayers() }
            if face.isSounds {
                if pad.ledColor != face.color { pad.ledColor = face.color }
                pad.ledIsOn = face.isPlaying
            }
        }
        anyPadPlaying = any
    }

    /// The Cues | Sounds keys show the deck's mode.
    private func syncPadMode() {
        let sounds = model.padMode(deck) == .sounds
        cuesKey.isOn = !sounds; cuesKey.legendTint = sounds ? nil : Style.litLegend(Style.ledBlue)
        soundsKey.isOn = sounds; soundsKey.legendTint = sounds ? Style.litLegend(Style.ledBlue) : nil
    }

    private func padPressed(_ slot: Int) {
        guard model.padMode(deck) == .sounds else { return }
        if model.padSound(deck, index: slot) != nil {
            padPressedEmpty[slot] = false
            padFired[slot] = true
            model.firePad(deck, index: slot)
        } else {
            padPressedEmpty[slot] = true
        }
    }

    /// Lets go of what this key fired, whatever the pad shows now.
    private func padReleased(_ slot: Int) {
        padPressedEmpty[slot] = false
        guard padFired[slot] else { return }
        padFired[slot] = false
        model.releasePad(deck, index: slot)
    }

    /// A click that ends on the key: the hot cue in Cues mode; on an empty sound pad the crate's Sounds list opens.
    private func padClicked(_ slot: Int) {
        if model.padMode(deck) == .cues {
            model.triggerHotCue(deck, slot: slot)
            touch(.hotCue)
        } else if padPressedEmpty[slot] {
            padPressedEmpty[slot] = false
            model.selectCrateSource(.sounds)
        }
    }

    private func openPadMenu(_ slot: Int, at p: Point) {
        guard model.padMode(deck) == .sounds else { openHotCueMenu(slot, at: p); return }
        guard let popups else { return }
        let sound = model.padSound(deck, index: slot)
        let sl = SoundPadSlotMap.slot(deck: deck, index: slot) ?? 0
        let items = [
            PopupMenuItem("Choose a sound\u{2026}") { [model] in model.selectCrateSource(.sounds) },
            PopupMenuItem("Clear", enabled: sound != nil) { [model] in model.assignSound("", toSlot: sl) },
        ]
        popups.presentMenu(items, at: pads[slot].convert(p, to: popups), minWidth: 170)
    }

    // MARK: Model

    private var state: DeckUIState { model.deckState(deck) }

    private var onAir: Bool {
        let (ga, gb) = CrossfaderMath.gains(position: model.masterParams.crossfader, curve: model.masterParams.crossfaderCurve)
        let g = deck == .a ? ga : gb
        return g > 0.08 && state.params.channelFader > 0.05
    }

    func sync() {
        let st = state
        let params = st.params
        let live = st.isPlaying && onAir
        if live != isLive { isLive = live; chip.isLive = live }
        chip.onAir = live
        // Source
        switch st.track?.source {
        case .youtubeMusic: service.text = StreamingService.youtubeMusic.displayName; service.color = Style.textTertiary
        case .stream(let s, _, _): service.text = s.displayName; service.color = Style.textTertiary
        case .localFile: service.text = "Local Audio"; service.color = Style.textTertiary
        default: service.text = "Ready"; service.color = Style.textQuiet
        }
        // Now playing
        let hasTrack = st.track?.title.isEmpty == false
        status.text = st.isPlaying ? "NOW PLAYING" : (hasTrack ? "CUED" : "READY TO MIX")
        status.color = st.isPlaying ? Style.ledGreen.mixed(with: .white, 0.3) : Style.textSecondary
        statusDot.isOn = st.isPlaying
        let dotColor = st.isPlaying ? Style.ledGreen : Color(1, 1, 1, 0.38)
        if statusDot.color != dotColor { statusDot.color = dotColor }
        titleView.text = hasTrack ? (st.track?.title ?? "Untitled Track") : "No Track Loaded"
        titleView.color = hasTrack ? Style.textTitle : Color(1, 1, 1, 0.68)
        if let adapter = model.deckAdapterStatus[deck] {
            artistView.text = "⚠ " + adapter
            artistView.color = Style.ledAmber
        } else {
            let artist = st.track?.artist.isEmpty == false
                ? (st.track?.artist ?? "") : (hasTrack ? "Unknown Artist" : (model.settings.enabledServices.count > 1
                                                                              ? "Drop audio or drag from your Library"
                                                                              : "Drop audio or drag from YouTube Music"))
            let len = hasTrack && st.duration > 0 ? " · " + Style.clock(st.duration) : ""
            artistView.text = artist + len
            artistView.color = Style.textSecondary
        }
        albumView.text = st.track?.album ?? ""
        // Artwork: a placeholder until the (https, known-host) image arrives.
        let artKey = "\(st.track?.id ?? "")|\(st.track?.artworkURL ?? "")"
        if artKey != artworkKey {
            artworkKey = artKey
            artwork.image = nil
            if let url = ArtworkLoader.url(for: st.track?.artworkURL), let g = window?.graphics {
                ArtworkLoader.load(url, target: self, graphics: g) { [weak self] image in
                    guard let self, self.artworkKey == artKey else { return }
                    self.artwork.image = image
                }
            }
        }
        // The AI DJ's next pick (not on air yet).
        let next: Bool
        if let preview = model.autopilotReadoutPreview { next = preview.nextDeck == deck }
        else if model.autopilotIsEnabled, let id = model.autopilotNextTrackID, let tid = st.track?.id { next = id == tid && !onAir }
        else { next = false }
        artwork.showsNext = next

        // Key badge and BPM pill
        let analysis = model.deckAnalysis[deck]
        var verdict: HarmonicBadge?
        if let ref = model.onAirDeckForKeys, ref != deck, let key = analysis?.key {
            verdict = HarmonicBadge.compatibility(onAir: model.deckAnalysis[ref]?.key, candidate: key)
        }
        if let key = analysis?.key {
            keyBadge.isHidden = false
            keyBadge.text = DeckKeyFitWord.badgeText(camelot: key.camelot, verdict: verdict)
            switch verdict {
            case .match?: keyBadge.dot = Style.ledGreen; keyBadge.dotLit = true; keyBadge.border = Style.ledGreen.withAlpha(0.45)
            case .boost?: keyBadge.dot = Style.ledAmber; keyBadge.dotLit = true; keyBadge.border = Style.ledAmber.withAlpha(0.45)
            case .clash?: keyBadge.dot = Style.ledGrey; keyBadge.dotLit = true; keyBadge.border = Style.hairline
            default: keyBadge.dot = Style.ledGrey; keyBadge.dotLit = false; keyBadge.border = Style.hairline
            }
            keyBadge.textColor = key.confidence >= HarmonicBadge.minimumKeyConfidence ? Style.textPrimary : Style.textSecondary
        } else {
            keyBadge.isHidden = true
        }
        if let grid = analysis?.grid {
            bpmPill.isHidden = false
            bpmPill.text = String(format: "%.1f BPM", grid.bpm)
        } else {
            bpmPill.isHidden = true
        }

        bpm.sync()
        // Tempo
        if !pitch.isDragging { pitch.value = st.playbackRate }
        updateRateText(st.playbackRate)
        platter.isPlaying = st.isPlaying
        platter.rate = st.playbackRate
        platter.showsArt = model.settings.platterShowsAlbumArt
        // Transport
        playKey.isOn = st.isPlaying
        if lastPlaying != st.isPlaying { lastPlaying = st.isPlaying; playKey.invalidateLayers() }
        syncPadMode()
        refreshPads()
        let sounds = model.padMode(deck) == .sounds
        for (slot, pad) in pads.enumerated() {
            if !sounds {
                let cue = st.hotCues[slot]
                let slotColor = [Style.ledBlue, Style.ledGreen, Style.ledAmber, Style.ledRed][slot % 4]
                if pad.ledColor != slotColor { pad.ledColor = slotColor }
                pad.ledIsOn = cue != nil
            }
            let t = st.hotCues[slot]?.positionSeconds ?? -1
            if hotCueTimes[slot] != t { hotCueTimes[slot] = t; if !sounds { pad.invalidateLayers() } }
            pad.isEnabled = sounds || model.isActionAllowed(.hotCue)
        }
        // Effects: one split key (the main area is on / off, the chevron opens the menu).
        let text = DeckEffectKeyText.make(mode: params.fxMode, beatFraction: Double(params.fxBeatFraction), isOn: params.fxEnabled)
        fxOn = params.fxEnabled
        effectKey.title = text.title
        effectKey.detail = text.detail
        effectKey.isOn = fxOn
        effectKey.isMenuOpen = isEffectMenuOpen
        if !wet.isDragging { wet.value = Double(params.fxWet) }
        let fxAllowed = model.isActionAllowed(.effects)
        effectKey.isEnabled = fxAllowed; effectKey.cap.isEnabled = fxAllowed; wet.isEnabled = fxAllowed
        needsLayout = true
    }

    private func updateRateText(_ r: Double) {
        rate.text = String(format: "%.3f×", r)
        rate.color = abs(r - 1) > 0.002 ? Style.deck(deck) : Color(1, 1, 1, 0.88)
    }

    /// Display-rate work: the platter spin and clock, the progress bar.
    func tick(dt: Double) {
        let st = state
        let live = model.telemetry.playhead(for: deck)
        let time = (live.currentTime > 0 || live.duration > 0) ? live.currentTime : st.currentTime
        let duration = live.duration > 0 ? live.duration : st.duration
        platter.advance(dt: dt)
        if model.padMode(deck) == .sounds { refreshPads() }
        platter.setClock(elapsed: String(format: "%02d:%02d", Int(max(0, time)) / 60, Int(max(0, time)) % 60),
                         remaining: duration > 0 ? DeckClockText.remaining(elapsed: time, duration: duration).replacingOccurrences(of: "−", with: "-") : "--:--",
                         progress: duration > 0 ? min(1, max(0, time / duration)) : 0)
        progress.update(time: time, duration: duration, range: st.songRange)
    }

    var isAnimating: Bool { state.isPlaying || anyPadPlaying }

    // MARK: Drawing

    public override func drawOverlay(_ c: Canvas) {
        guard dropHighlight else { return }
        c.fillRoundedRect(bounds, radius: 26, Color(0, 0, 0, 0.32))
        c.strokeRoundedRect(bounds.inset(0.75), radius: 25.25, Style.deck(deck).withAlpha(0.75), width: 1.5)
        let text = "Drop to Load \(deck.displayName)"
        let w = c.graphics.measure(text, Style.ui(13, weight: 600)).width + 36
        let r = Rect(bounds.midX - w / 2, bounds.midY - 16, w, 32)
        Style.drawPill(c, r, fill: Style.panelOuter, border: Style.deck(deck).withAlpha(0.6))
        c.text(text, in: r, style: Style.ui(13, weight: 600, align: .center), color: .white)
    }

    func anchorFrames() -> [(ConsoleAnchor, Rect)] {
        [(.deckCard(deck), windowFrame), (.deckPlatter(deck), platter.windowFrame), (.deckPlay(deck), playKey.windowFrame),
         (.deckSync(deck), syncKey.windowFrame), (.deckPitch(deck), pitch.windowFrame), (.deckBPM(deck), bpm.windowFrame),
         (.deckFX(deck), tray.windowFrame),
         (.deckHotCues(deck), Rect(pads[0].windowFrame.x, pads[0].windowFrame.y, pads[3].windowFrame.maxX - pads[0].windowFrame.x, 58)),
         (.deckEffectKey(deck), effectKey.windowFrame), (.deckProgress(deck), progress.windowFrame)]
            + (deck == .a ? [(.xyPad, tray.windowFrame)] : [])
    }
}

/// "● DECK A": a pill with the deck's LED dot (full colour while the deck is live, 78 % otherwise) and, beside it,
/// "ON AIR" while the deck is playing and audible.
final class DeckChipView: View {
    let deck: DeckID
    var isLive = false { didSet { if isLive != oldValue { setNeedsDisplay() } } }
    var onAir = false { didSet { if onAir != oldValue { setNeedsDisplay() } } }

    init(deck: DeckID) {
        self.deck = deck
        super.init(frame: .zero)
        isHitTestable = false
    }

    override func draw(_ c: Canvas) {
        let pill = Rect(0, 0, 96, bounds.height)
        Style.drawPill(c, pill)
        let color = Style.deck(deck)
        LEDPainter.draw(c, rect: Rect(13, pill.midY - 3.5, 7, 7), color: isLive ? color : color.mixed(with: Style.panelInner, 0.22), on: true, shape: .dot)
        c.text("DECK \(deck.rawValue)", in: Rect(28, 0, 66, pill.height), style: Style.ui(12, weight: 700, spacing: 0.6), color: .white)
        if onAir {
            c.text("ON AIR", in: Rect(106, 0, 80, pill.height), style: Style.ui(10, weight: 700, spacing: 0.8), color: color)
        }
    }
}
