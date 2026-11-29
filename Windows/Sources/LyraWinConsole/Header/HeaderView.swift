import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// The header (spec §2.3, §3.2; Mac `TopBarControls.swift`): Lyra, the wide AI DJ key, the A ▸ B strip, the master
/// block, Record (Advanced only), Cast and the ⋯ menu. The AI DJ key and Record are hardware keycaps; the strip and
/// the master block are recessed readout windows; Cast and ⋯ are flat icon buttons.
public final class HeaderView: View, ConsoleAnchored {
    public let model: StudioViewModel
    let card: Panel = { let p = Panel(fill: Style.panelCard, border: Style.hairline, cornerRadius: 20); p.hardware = true; return p }()
    let lyra = LyraMarkView()
    let aiDJ: HeaderAIDJKey
    let strip: HeaderStrip
    let master: HeaderMaster
    let record: HeaderRecordKey
    let cast = IconButton(icon: .cast)
    let more = IconButton(icon: .more)
    /// The quiet "a newer version is out" note (only while the model has one).
    let updateNotice = UpdateNoticeButton()
    private var lastNoticeText: String?
    private var lastShowsRecord = true

    public init(model: StudioViewModel) {
        self.model = model
        aiDJ = HeaderAIDJKey(model: model)
        strip = HeaderStrip(model: model)
        master = HeaderMaster(model: model)
        record = HeaderRecordKey(model: model)
        super.init(frame: .zero)
        for v in [card, lyra, aiDJ, strip, updateNotice, master, record, cast, more] as [View] { addSubview(v) }
        updateNotice.isHidden = true
        updateNotice.onTap = { [unowned self] in self.model.openUpdatePage() }
        cast.onTap = { [unowned self] in self.openCast() }
        more.onTap = { [unowned self] in self.openMenu() }
        sync()
    }

    // MARK: Layout (pure, tested)

    public struct Frames: Equatable {
        public var lyra, aiDJ, strip, master, record, cast, more: Rect
        /// The update note between the strip and the master block (zero width when there is none).
        public var notice = Rect.zero
    }

    /// Item frames inside a header `width` dp wide (spec §2.3): padding 14, items 12 apart, Lyra 112, master 200,
    /// Record 56 (88 while recording), Cast and ⋯ 36; the AI DJ key takes about 40 % of the rest (240...360).
    public static func frames(width: Double, showsRecord: Bool, isRecording: Bool, noticeWidth: Double = 0) -> Frames {
        let pad = 14.0, gap = 12.0, h = 56.0
        let recordW = isRecording ? 88.0 : 56.0
        let lyraW = 112.0, masterW = 200.0, iconW = 36.0
        let items = (showsRecord ? 7.0 : 6.0) + (noticeWidth > 0 ? 1 : 0)
        let fixed = lyraW + masterW + iconW * 2 + (showsRecord ? recordW : 0) + noticeWidth
        let flexible = max(0, width - pad * 2 - fixed - gap * (items - 1))
        let aiW = min(max(flexible * 0.4, 240), 360)
        let stripW = max(0, flexible - aiW)
        var x = pad
        func next(_ w: Double, _ hh: Double) -> Rect {
            let r = Rect(x, (h - hh) / 2, w, hh)
            x += w + gap
            return r
        }
        let lyra = next(lyraW, 40)
        let ai = next(aiW, 44)
        let st = next(stripW, 40)
        let no = noticeWidth > 0 ? next(noticeWidth, 28) : Rect.zero
        let ma = next(masterW, 40)
        let rec = showsRecord ? next(recordW, 44) : Rect(x, (h - 44) / 2, 0, 44)
        let ca = next(iconW, 36)
        let mo = next(iconW, 36)
        return Frames(lyra: lyra, aiDJ: ai, strip: st, master: ma, record: rec, cast: ca, more: mo, notice: no)
    }

    var showsRecord: Bool { model.isActionAllowed(.recording) && model.interfaceMode == .advanced }

    public override func layoutSubviews() {
        card.frame = bounds
        let note = currentNotice
        let f = Self.frames(width: bounds.width, showsRecord: showsRecord, isRecording: model.isRecording, noticeWidth: note?.width ?? 0)
        lyra.frame = f.lyra; aiDJ.frame = f.aiDJ; strip.frame = f.strip; master.frame = f.master
        record.frame = f.record; record.isHidden = !showsRecord
        cast.frame = f.cast; more.frame = f.more
        updateNotice.frame = f.notice
        updateNotice.isHidden = note == nil
        if let note { updateNotice.text = note.text }
        lastNoticeText = note?.text
    }

    /// What the update note says at this header width, and how wide it is: the full sentence on a wide header, shorter
    /// ones as it narrows (the A ▸ B strip keeps most of the room), nil when the model has no newer release to report.
    public static func noticeLayout(for update: AvailableUpdate?, headerWidth: Double) -> (text: String, width: Double)? {
        guard let update else { return nil }
        if headerWidth >= 1280 { return (update.message, 360) }
        if headerWidth >= 1040 { return ("Lyra \(update.version) is available", 190) }
        return ("Update \(update.version)", 110)
    }

    private var currentNotice: (text: String, width: Double)? { Self.noticeLayout(for: model.updateNotice, headerWidth: bounds.width) }

    // MARK: Model

    func sync() {
        if showsRecord != lastShowsRecord || record.isRecordingShown != model.isRecording { lastShowsRecord = showsRecord; needsLayout = true; setNeedsDisplay() }
        if currentNotice?.text != lastNoticeText { needsLayout = true; setNeedsDisplay() }
        aiDJ.sync()
        strip.sync()
        master.sync()
        record.sync()
        cast.tint = model.castManager.activeDevice != nil ? Style.ledGreen : nil
        syncTip()
    }

    // MARK: The one-time "What moved" tip (after the AI DJ merge)

    private weak var tipView: UpdateTipView?
    private var tipWasShown = false

    /// A small flat popover under the strip says what moved; "Got it" (or a click anywhere else) closes it for good.
    private func syncTip() {
        guard let popups else { return }
        if let tip = model.headerStatus.updateTip {
            if let v = tipView, popups.content === v { return }
            if tipWasShown {
                // It was on screen and a click elsewhere closed it.
                model.dismissMergeTip()
                tipWasShown = false
                return
            }
            guard !popups.isOpen else { return }
            guard let g = window?.graphics else { return }
            let v = UpdateTipView(text: tip, graphics: g) { [unowned self] in
                self.model.dismissMergeTip()
                self.tipWasShown = false
                self.popups?.dismiss(notify: false)
            }
            tipView = v
            tipWasShown = true
            let a = strip.convert(.zero, to: popups)
            popups.present(v, size: v.preferredSize, anchor: Rect(a.x, a.y, strip.bounds.width, strip.bounds.height), placement: .belowCenter)
        } else {
            tipWasShown = false
        }
    }

    /// Display-rate updates (meters, the clock, the crossfader marker).
    func tick(dt: Double) {
        strip.tick()
        master.tick(dt: dt)
        record.tick()
        aiDJ.tick()
    }

    // MARK: Menus

    func openMenu() {
        guard let popups else { return }
        var items: [PopupMenuItem] = []
        for (i, group) in model.headerMenuGroups.enumerated() {
            if i > 0 { items.append(.separator) }
            for e in group {
                let shortcut = e.shortcut.map { $0.replacingOccurrences(of: "⌘", with: "Ctrl+") }
                items.append(PopupMenuItem(e.title, shortcut: shortcut, checked: e.isChecked,
                                           enabled: model.isHeaderMenuItemEnabled(e.item)) { [weak self] in
                    guard let self else { return }
                    if e.item == .routing {
                        onMain(self) { $0.openRouting() }
                    } else {
                        self.model.chooseHeaderMenuItem(e.item)
                    }
                })
            }
        }
        popups.presentMenu(items, below: more, trailing: true, minWidth: 220)
    }

    func openRouting() {
        guard let popups else { return }
        model.refreshAudioDevices()
        var items: [PopupMenuItem] = [.header("Master output")]
        for d in model.outputDevices {
            items.append(PopupMenuItem(d.name, checked: model.selectedMasterDeviceID == d.id) { [model] in model.selectMasterDevice(d.id) })
        }
        items.append(.separator)
        items.append(.header("Headphones (cue)"))
        items.append(PopupMenuItem("None", checked: model.selectedCueDeviceID == nil) { [model] in model.selectCueDevice(nil) })
        for d in model.outputDevices {
            items.append(PopupMenuItem(d.name, checked: model.selectedCueDeviceID == d.id) { [model] in model.selectCueDevice(d.id) })
        }
        items.append(.separator)
        items.append(PopupMenuItem("Re-lock audio taps") { [model] in model.relockAudioTaps() })
        // MIDI (routed to the model's controller; the Windows MIDI input is phase P4, so no devices show yet).
        let midi = model.midiController
        midi.refreshDevices()
        items.append(.separator)
        items.append(.header("MIDI"))
        if midi.connectedDevices.isEmpty {
            items.append(PopupMenuItem("No MIDI devices", enabled: false))
        } else {
            for d in midi.connectedDevices { items.append(PopupMenuItem(d, enabled: false)) }
        }
        if let learning = midi.learningTarget {
            items.append(PopupMenuItem("Cancel learning \(learning.displayName)") { midi.cancelLearn() })
        } else {
            items.append(PopupMenuItem("MIDI Learn…") { [unowned self] in onMain(self) { $0.openMIDILearn() } })
        }
        items.append(PopupMenuItem(midi.lastMIDIActivity, enabled: false))
        popups.presentMenu(items, below: more, trailing: true, minWidth: 300)
    }

    /// One row per MIDI target: choosing it starts Learn (the next controller message binds to it); a bound target is checked.
    func openMIDILearn() {
        guard let popups else { return }
        let midi = model.midiController
        var items: [PopupMenuItem] = [.header("Learn a control")]
        for t in MIDIControlTarget.allCases {
            items.append(PopupMenuItem(t.displayName, checked: midi.bindings[t] != nil) { midi.beginLearn(target: t) })
        }
        popups.presentMenu(items, below: more, trailing: true, minWidth: 230)
    }

    func openCast() {
        guard let popups else { return }
        let cast = model.castManager
        var status = "Idle"
        switch cast.state {
        case .idle: status = "Not casting"
        case .discovering: status = "Scanning for devices..."
        case .connecting(let n): status = "Connecting to \(n)..."
        case .casting(let n): status = "Casting to \(n)"
        case .error(let m): status = m
        }
        var items: [PopupMenuItem] = [.header("Cast"), PopupMenuItem(status, enabled: false)]
        items.append(.separator)
        if cast.devices.isEmpty {
            items.append(PopupMenuItem("No devices found", enabled: false))
        } else {
            for d in cast.devices {
                items.append(PopupMenuItem(cast.displayName(for: d), checked: cast.activeDevice == d) { cast.startCasting(to: d) })
            }
        }
        if cast.activeDevice != nil { items.append(.separator); items.append(PopupMenuItem("Stop casting") { cast.stopCasting() }) }
        cast.startDiscovery()
        popups.presentMenu(items, below: self.cast, trailing: true, minWidth: 260)
    }

    func anchorFrames() -> [(ConsoleAnchor, Rect)] {
        [(.headerAIDJKey, aiDJ.windowFrame), (.headerStrip, strip.windowFrame), (.headerMaster, master.windowFrame),
         (.headerRecord, record.windowFrame), (.headerCast, cast.windowFrame), (.headerMenu, more.windowFrame)]
    }
}

// MARK: - Lyra mark

/// The brand: a 300 degree gradient ring (round caps, no shadow, no glow) and the wordmark.
final class LyraMarkView: View {
    private var layer: CachedLayer!

    init() {
        super.init(frame: .zero)
        isHitTestable = false
        layer = CachedLayer { [unowned self] c, size in self.render(c, size) }
    }

    private func render(_ c: Canvas, _ size: Size) {
        let ctr = Point(13, size.height / 2)
        let g = Gradient([(0, Color(hex: 0x40A8FF)), (0.5, Color(hex: 0x9473FF)), (1, Color(hex: 0xFFB34D))])
        let ring = Path.arcStroke(center: ctr, radius: 10.5, start: -Double.pi * 0.62, end: Double.pi * 1.05 - 0.01)
        c.stroke(ring, .linear(g, from: Point(0, 0), to: Point(26, 26)), width: 2.6, roundJoins: true)
        c.fillCircle(center: ctr, radius: 3, Color(hex: 0x9473FF))
        c.text("Lyra", in: Rect(36, 0, size.width - 36, size.height), style: Style.ui(18, weight: 600, spacing: 0.4),
               color: Color(1, 1, 1, 0.95))
    }

    override func prepare(graphics: Graphics, scale: Double) {
        layer.size = bounds.size
        layer.prepare(graphics: graphics, scale: scale)
    }
    override func draw(_ canvas: Canvas) { layer.draw(in: canvas) }
}

// MARK: - AI DJ key

/// The header's one wide AI DJ key: a status lamp, "AI DJ" and what it does next. Click opens the setup; a
/// right-click turns the AI DJ on or off, skips to the next mix, or opens the setup.
final class HeaderAIDJKey: View {
    let model: StudioViewModel
    let key: Keycap
    let sub: DynamicText
    private var status = AIDJKeyStatus.off

    init(model: StudioViewModel) {
        self.model = model
        key = Keycap(legend: "AI DJ", mode: .latching, showsLED: false, style: .tight)
        sub = DynamicText("", style: Style.ui(11, weight: 500), color: Style.textTertiary)
        super.init(frame: .zero)
        key.drawsFocusRing = true
        addSubview(key)
        addSubview(sub)
        key.faceContent = { [unowned self] c, face, state in self.drawFace(c, face) }
        key.onChange = { [unowned self] _ in
            // The model decides the latch: a click opens the setup, it does not toggle the key itself.
            self.key.isOn = self.status.isOn
            self.model.toggleAIDJSetupFromKey()
        }
        key.onSecondaryClick = { [unowned self] p in self.rightClick(at: p) }
    }

    override func layoutSubviews() {
        key.frame = bounds
        positionSub()
    }

    private func positionSub() {
        let f = key.faceRect(for: key.visualState)
        sub.frame = Rect(f.x + 36, f.y + 17, max(0, f.width - 36 - 14), 14)
    }

    private func drawFace(_ c: Canvas, _ f: Rect) {
        let lamp = HeaderAIDJLamp.make(for: status.led)
        let color: Color
        switch lamp.colour { case .green: color = Style.ledGreen; case .amber: color = Style.ledAmber; case .red: color = Style.ledRed }
        LEDPainter.draw(c, rect: Rect(f.x + 14, f.midY - 4, 8, 8), color: color, on: lamp.isLit, shape: .dot)
        let title = Rect(f.x + 36, f.y + 1, f.width - 36 - 12, 18)
        c.embossedText(status.title, in: title, style: Style.ui(14, weight: 700),
                       color: status.isOn ? Style.litLegend(Style.ledGreen) : Style.legend)
    }

    func sync() {
        let s = model.aiDJMerge.keyStatus
        if s != status {
            status = s
            key.invalidateLayers()
        }
        key.isOn = s.isOn
        let copy = model.headerAIDJKeyCopy
        sub.text = copy.subtitle
        let lamp = HeaderAIDJLamp.make(for: s.led)
        let tone: Color
        switch lamp.colour { case .green: tone = Style.ledGreen; case .amber: tone = Style.ledAmber; case .red: tone = Style.ledRed }
        sub.color = lamp.isLit && s.isOn ? tone : Style.textTertiary
        positionSub()
    }

    func tick() {}

    private func rightClick(at p: Point) {
        guard let popups else { return }
        let on = status.isOn
        let items = [
            PopupMenuItem(on ? "Turn AI DJ Off" : "Turn AI DJ On") { [model] in model.toggleAIDJ() },
            PopupMenuItem("Skip to Next Mix", enabled: on) { [model] in model.skipAIDJ() },
            .separator,
            PopupMenuItem("AI DJ Setup…") { [model] in model.openAIDJSetup() },
        ]
        let o = convert(p, to: popups)
        popups.presentMenu(items, at: o, minWidth: 190)
    }
}

// MARK: - A ▸ B strip

/// `A <title> ▸ <title> B` over a thin bar showing where the crossfader sits; short messages and running stunts
/// replace the titles for a moment (spec §2.3).
final class HeaderStrip: View {
    let model: StudioViewModel
    private var strip = HeaderStatusStrip(deckATitle: "", deckBTitle: "", liveDeck: nil, mixProgress: nil, message: nil)
    private var stunt: String?
    let bar = MixBar()

    init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        isHitTestable = false
        addSubview(bar)
    }

    /// The Mac's VStack(spacing 6): a 15 pt line over a 4 pt bar, centred in the strip, so a message never touches the bar.
    private var lineY: Double { ((bounds.height - 25) / 2).rounded() }
    override func layoutSubviews() { bar.frame = Rect(14, lineY + 21, bounds.width - 28, 4) }

    func sync() {
        let s = model.headerStatusStrip
        let st = model.activeStuntLabel
        if s != strip || st != stunt {
            strip = s; stunt = st
            setNeedsDisplay()
        }
        bar.isMixing = s.mixProgress != nil
    }

    func tick() {
        let cf = model.transitionVisual.state.map { Double($0.crossfader) } ?? Double(model.masterParams.crossfader)
        bar.position = HeaderStatusStrip.markerPosition(crossfader: cf)
    }

    override func draw(_ canvas: Canvas) {
        Style.drawRecess(canvas, bounds, radius: 12)
        let y = lineY, h = 15.0
        let message = stunt ?? strip.message
        if let message {
            canvas.text(message, in: Rect(14, y, bounds.width - 28, h),
                        style: Style.ui(12, weight: stunt == nil ? 500 : 600, align: .center),
                        color: stunt == nil ? Color(1, 1, 1, 0.9) : Style.textSecondary)
            return
        }
        let half = (bounds.width - 28 - 16) / 2
        func title(_ t: String, live: Bool, _ r: Rect, align: TextAlign) {
            if t.isEmpty {
                canvas.text("Empty", in: r, style: Style.ui(12, weight: 400, align: align), color: Style.textQuiet)
            } else {
                canvas.text(t, in: r, style: Style.ui(12, weight: live ? 600 : 400, align: align), color: live ? Style.textPrimary : Style.textSecondary)
            }
        }
        let liveA = strip.liveDeck == .a, liveB = strip.liveDeck == .b
        canvas.text("A", in: Rect(14, y, 12, h), style: Style.ui(12, weight: 700), color: Style.deckA.withAlpha(liveA ? 1 : 0.62))
        title(strip.deckATitle, live: liveA, Rect(30, y, half - 18, h), align: .leading)
        // The arrow between the two halves.
        let mid = bounds.width / 2
        let arrow = Path()
        arrow.move(Point(mid - 3, y + h / 2 - 4)).line(Point(mid + 3, y + h / 2)).line(Point(mid - 3, y + h / 2 + 4))
        canvas.fill(arrow.close(), Color(1, 1, 1, strip.mixProgress != nil ? 0.9 : 0.34))
        canvas.text("B", in: Rect(bounds.width - 26, y, 12, h), style: Style.ui(12, weight: 700, align: .trailing), color: Style.deckB.withAlpha(liveB ? 1 : 0.62))
        title(strip.deckBTitle, live: liveB, Rect(bounds.width - 30 - (half - 18), y, half - 18, h), align: .trailing)
    }
}

/// The bar of the strip: deck A's colour up to the marker, deck B's (dim) after it, a 2 dp white marker at the join.
/// Brighter while a transition runs. Dynamic (the crossfader moves during mixes).
final class MixBar: View {
    var position = 0.5 { didSet { if abs(position - oldValue) > 0.0005 { setNeedsDisplay() } } }
    var isMixing = false { didSet { if isMixing != oldValue { setNeedsDisplay() } } }

    init() {
        super.init(frame: .zero)
        isHitTestable = false
        isDynamic = true
        cachesDynamicContent = true
    }

    override func draw(_ c: Canvas) {
        let r = bounds
        c.withRoundedClip(r, radius: r.height / 2) {
            c.fillRect(r, Color(1, 1, 1, 0.08))
            let x = r.width * position
            c.fillRect(Rect(0, 0, x, r.height), Style.deckA.mixed(with: Color(hex: 0x0D0E11), isMixing ? 0.05 : 0.22))
            c.fillRect(Rect(x, 0, r.width - x, r.height), Style.deckB.withAlpha(isMixing ? 0.55 : 0.28))
        }
        let mx = min(max(r.width * position - 1, 0), r.width - 2)
        c.fillRect(Rect(mx - 0.25, -2.5, 2.5, r.height + 5), Color(1, 1, 1, 0.95))
    }
}

// MARK: - Master block

/// One compact block: a level meter, the master volume fader and its percentage.
final class HeaderMaster: View {
    let model: StudioViewModel
    let left = LevelMeter(frame: .zero, orientation: .vertical, segmentCount: 10)
    let right = LevelMeter(frame: .zero, orientation: .vertical, segmentCount: 10)
    let fader: Fader
    let percent: DynamicText
    private var smoothL = MeterSmoother(), smoothR = MeterSmoother()

    init(model: StudioViewModel) {
        self.model = model
        fader = Fader(frame: .zero, orientation: .horizontal, minimum: 0, maximum: 1.25, value: Double(model.masterParams.masterVolume),
                      defaultValue: 0.9, fillMode: .fromMin(Style.ledGreen), capAccent: Style.deckB)
        percent = DynamicText("90%", style: Style.mono(11, weight: 700, align: .trailing), color: Color(1, 1, 1, 0.85))
        super.init(frame: .zero)
        for m in [left, right] {
            m.segmentGap = 1; m.drawsBezel = false
            m.amberStart = 0.7; m.redStart = 0.9
        }
        fader.capSizeOverride = Size(14, 22)
        fader.tickCount = 2
        fader.step = 0
        fader.onChange = { [unowned self] v in
            self.model.updateMasterParamsLive(isFinal: !self.fader.isDragging) { $0.masterVolume = Float(v) }
            self.updatePercent()
        }
        fader.onGestureEnded = { [unowned self] in
            let v = Float(self.fader.value)
            self.model.updateMasterParamsLive(isFinal: true) { $0.masterVolume = v }
        }
        for v in [left, right, fader, percent] as [View] { addSubview(v) }
    }

    override func layoutSubviews() {
        left.frame = Rect(14, 6, 5, 28)
        right.frame = Rect(22, 6, 5, 28)
        fader.frame = Rect(94, 17, bounds.width - 94 - 48, 18)
        percent.frame = Rect(bounds.width - 44, 15, 34, 18)
    }

    override func draw(_ canvas: Canvas) {
        Style.drawRecess(canvas, bounds, radius: 12)
        canvas.text("MASTER", in: Rect(40, 7, 60, 12), style: Style.ui(9.5, weight: 700, spacing: 0.9), color: Style.textTertiary)
    }

    private func updatePercent() {
        let v = Double(model.liveMasterMixerParams().masterVolume)
        percent.text = "\(Int((v * 100).rounded()))%"
        percent.color = v > 1.0 ? Style.ledAmber : Color(1, 1, 1, 0.85)
    }

    func sync() {
        let v = Double(model.masterParams.masterVolume)
        fader.value = v
        percent.text = "\(Int((v * 100).rounded()))%"
        percent.color = v > 1.0 ? Style.ledAmber : Color(1, 1, 1, 0.85)
    }

    func tick(dt: Double) {
        let t = model.telemetry
        left.setLevel(smoothL.feed(Double(t.masterPeakLeft), dt: dt), dt: dt)
        right.setLevel(smoothR.feed(Double(t.masterPeakRight), dt: dt), dt: dt)
    }

    var isMeterActive: Bool { smoothL.level > 0 || smoothR.level > 0 }
}

// MARK: - Record

/// Record as a keycap with a red lamp that lights while recording; the time appears beside it while it runs.
final class HeaderRecordKey: View {
    let model: StudioViewModel
    let key: Keycap
    let time: DynamicText
    private(set) var isRecordingShown = false

    init(model: StudioViewModel) {
        self.model = model
        key = Keycap(legend: "Record", mode: .latching, showsLED: false, style: .tight)
        time = DynamicText("00:00", style: Style.mono(11, weight: 700), color: Style.ledRed)
        super.init(frame: .zero)
        addSubview(key)
        addSubview(time)
        key.faceContent = { [unowned self] c, face, _ in
            LEDPainter.draw(c, rect: Rect(self.isRecordingShown ? face.x + 14 : face.midX - 5, face.midY - 5, 10, 10),
                            color: Style.ledRed, on: self.isRecordingShown, shape: .dot)
        }
        key.onChange = { [unowned self] _ in
            self.model.toggleRecording()
            self.key.isOn = self.model.isRecording
        }
        time.isHidden = true
    }

    override func layoutSubviews() {
        key.frame = bounds
        let f = key.faceRect(for: key.visualState)
        time.frame = Rect(f.x + 32, f.midY - 9, max(0, f.width - 36), 18)
    }

    func sync() {
        let rec = model.isRecording
        if rec != isRecordingShown {
            isRecordingShown = rec
            key.invalidateLayers()
            needsLayout = true
        }
        key.isOn = rec
        time.isHidden = !rec
        let f = key.faceRect(for: key.visualState)
        time.frame = Rect(f.x + 32, f.midY - 9, max(0, f.width - 36), 18)
    }

    func tick() {
        if isRecordingShown {
            let s = Int(model.telemetry.recordingDuration)
            time.text = String(format: "%02d:%02d", s / 60, s % 60)
        }
    }
}

// MARK: - Update note

/// "Lyra 1.2.0 is available — download it from GitHub Releases": a quiet text button in the header that opens the release
/// page. Shown only while the daily check has found a newer release.
final class UpdateNoticeButton: View {
    var text = "" { didSet { if text != oldValue { setNeedsDisplay() } } }
    var onTap: (() -> Void)?
    private var hovering = false
    private var pressed = false

    init() { super.init(frame: .zero) }

    override var acceptsFirstResponder: Bool { true }
    override var cursor: Cursor { .hand }
    override func mouseEntered() { hovering = true; setNeedsDisplay() }
    override func mouseExited() { hovering = false; setNeedsDisplay() }
    override func mouseDown(_ e: MouseEvent) { if e.button == .left { pressed = true; setNeedsDisplay() } }
    override func mouseUp(_ e: MouseEvent) {
        let fire = pressed && bounds.contains(e.location)
        pressed = false
        setNeedsDisplay()
        if fire { onTap?() }
    }
    override func mouseCancelled() { pressed = false; setNeedsDisplay() }
    override func keyDown(_ e: KeyEvent) -> Bool {
        if e.keyCode == Key.space || e.keyCode == Key.return { onTap?(); return true }
        return false
    }

    override func draw(_ canvas: Canvas) {
        let r = bounds
        if hovering || pressed { canvas.fillRoundedRect(r, radius: 9, Color(1, 1, 1, pressed ? 0.10 : 0.06)) }
        canvas.text(text, in: Rect(8, 0, max(0, r.width - 16), r.height),
                    style: Style.ui(12, weight: 500, align: .center), color: hovering || pressed ? Style.textPrimary : Style.deckAProgress)
    }
}
