import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// The container Lite's console content lives in (agent C's `LiteConsoleView`: deck cards, the AI DJ panel, the Up
/// next tiles, the folded deck line). The shell sizes it per `ConsoleLayoutPlan.liteHost` and hides it in Advanced.
/// Hook: `console.liteHost.content = LiteConsoleView(...)`; the content is resized to fill the host.
public final class LiteConsoleHost: View {
    public var content: View? {
        didSet {
            oldValue?.removeFromSuperview()
            if let content { addSubview(content); content.frame = bounds }
        }
    }
    public override func layoutSubviews() { content?.frame = bounds }
}

/// The whole console window content: header, the two decks, the mixer, the waveform stage, the crate and the AI DJ
/// strip, laid out per Windows/docs/ui-spec.md §2 (`ConsoleLayoutPlan`). Each region is its own view in its own folder
/// (Header/, Deck/, Mixer/, Waveform/, Crate/, AIDJ/, Overlays/), bound to the shared `StudioViewModel`.
///
/// `attach(to:)` wires the window: the minimum size, drops, the global shortcuts, the frame tick and the title.
public final class ConsoleRootView: View {
    public let model: StudioViewModel
    public let header: HeaderView
    public let deckA: DeckView
    public let deckB: DeckView
    public let mixer: MixerView
    public let stage: WaveformStageView
    public let crate: CrateView
    /// The one AI DJ setup panel: a floating card at the header's AI DJ key that shows itself from `model.aiDJPanel`.
    public let aiDJ: AIDJPanelView
    /// The 36 dp live strip above the crate (placed per `ConsoleLayoutPlan.aiDJStrip`).
    public let liveStrip: LiveStripHost
    public let foldedBar: FoldedDecksBar
    public let liteHost = LiteConsoleHost()
    /// Menus and popovers above everything (also the hook for other regions: `console.popupLayer.presentMenu(...)`).
    public let popupLayer = PopupLayer()

    public private(set) var plan: ConsoleLayoutPlan
    /// Diagnostics (`--seconds`): draw every refresh even when nothing moves.
    public var keepFramesFlowing = false
    private var observers: [AnyCancellable] = []
    private var syncScheduled = false
    private weak var attachedWindow: Window?
    private var fading: [View] = []
    /// Bumped by every mode or crate swap; a fade only acts while its generation is the current one.
    private var fadeGeneration = 0
    private var lastMode: InterfaceMode?
    private var lastShowsDecks: Bool?

    public init(model: StudioViewModel) {
        self.model = model
        header = HeaderView(model: model)
        deckA = DeckView(model: model, deck: .a)
        deckB = DeckView(model: model, deck: .b)
        mixer = MixerView(model: model)
        stage = WaveformStageView(model: model)
        crate = CrateView(model: model)
        aiDJ = AIDJPanelView(model: model)
        liveStrip = LiveStripHost(strip: OverlayAdapter.liveStrip(for: model))
        foldedBar = FoldedDecksBar(model: model)
        plan = ConsoleLayoutPlan.make(size: Size(1440, 900), mode: .advanced, requested: .collapsed, userChoseCompact: false, setActive: false)
        super.init(frame: .zero)
        // Paint order: the regions, the live strip, Lite, the AI DJ setup card (over Lite too), the overlays, then the popups.
        for v in [header, stage, deckA, mixer, deckB, foldedBar, crate, liveStrip, liteHost, aiDJ] as [View] { addSubview(v) }
        foldedBar.isHidden = true
        liveStrip.isHidden = true
        liteHost.isHidden = true
        ConsoleOverlays.attach(to: self, model: model)
        liteHost.content = OverlayAdapter.liteConsole(for: model)
        registerAnchors()
        addSubview(popupLayer)
        popupLayer.onClose = { [weak self] in self?.syncNow() }
        model.applyConsoleLaunchState()
        observe()
    }

    // MARK: Window wiring

    /// Hooks the window up: minimum size 1320 x 840 dp, file and text drops, the global keyboard shortcuts, the
    /// per-frame tick (meters, clocks, the platter), the title. Call once after the window exists.
    public func attach(to window: Window) {
        attachedWindow = window
        window.title = "Lyra"
        window.setMinimumSize(ConsoleLayoutPlan.minimumSize)
        window.enableDrop()
        window.onFrame = { [weak self] dt in self?.frameTick(dt: dt) }
        window.keyInterceptor = { [weak self] e in self?.handleKey(e) ?? false }
        window.keyUpInterceptor = { [weak self] e in self.map { ConsoleShortcuts.handlePadKeyUp(e, console: $0) } ?? false }
        window.onDragOver = { [weak self] p in self?.dragOver(p) }
        window.onDrop = { [weak self] p, payload in self?.drop(payload, at: p) }
        syncNow()
        updateContinuousFrames()
    }

    // MARK: Observation

    private func observe() {
        observers.append(model.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        observers.append(model.headerStatus.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        observers.append(model.movesTarget.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        observers.append(model.aiDJMerge.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        observers.append(model.aiDJPanel.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        observers.append(model.transitionVisual.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        observers.append(model.crateShell.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        observers.append(model.castManager.objectWillChange.sink { [weak self] _ in self?.scheduleSync() })
        // The menu's "Hide Library" writes only `isLibraryExpanded`; in Full that has to collapse the crate too, and
        // the Sign-In Studio command opens the full crate on the site it names (Mac: the console's `onChange`s).
        observers.append(model.$isLibraryExpanded.dropFirst().sink { [weak self] expanded in
            guard let self else { return }
            onMain(self) { $0.model.libraryExpandedDidChange(expanded) }
        })
        observers.append(model.$showFullLibrarySheet.dropFirst().sink { [weak self] full in
            guard let self else { return }
            onMain(self) { $0.model.fullLibrarySheetDidChange(full) }
        })
    }

    /// Changes arrive in bursts (and before the value is stored): one sync runs a turn later.
    private func scheduleSync() {
        guard !syncScheduled else { return }
        syncScheduled = true
        onMain(self) { me in
            me.syncScheduled = false
            me.syncNow()
        }
    }

    /// Brings every region up to date with the model (cheap: setters ignore unchanged values).
    public func syncNow() {
        header.sync()
        if plan.decks != nil || !deckA.isHidden { deckA.sync(); deckB.sync(); mixer.sync() }
        if !foldedBar.isHidden { foldedBar.sync() }
        refreshPopup()
        applyPlanIfNeeded()
        placeAIDJPanel()
        updateContinuousFrames()
    }

    private func refreshPopup() { (popupLayer.content as? PopupRefreshable)?.refresh() }

    // MARK: Layout

    var userChoseCompact: Bool { model.userChoseCompact }

    private func makePlan() -> ConsoleLayoutPlan {
        ConsoleLayoutPlan.make(size: Size(bounds.width, bounds.height), mode: model.interfaceMode, requested: model.crateBrowseState,
                               userChoseCompact: userChoseCompact, setActive: model.aiDJSession.isActive)
    }

    private func applyPlanIfNeeded() {
        let p = makePlan()
        if p != plan || needsPlanApply {
            apply(p)
        }
    }
    private var needsPlanApply = true

    public override func layoutSubviews() {
        model.windowHeightChanged(bounds.height)
        apply(makePlan())
    }

    /// The regions that a mode or crate change takes off the screen cross-fade out over 220 ms (spec §4.2); the ones
    /// that appear fade in. A new window height or Browse <-> Full is a plain cut.
    private func apply(_ p: ConsoleLayoutPlan) {
        needsPlanApply = false
        let showsDecks = p.decks != nil || p.liteHost != nil
        let swapped = lastMode != nil && (lastMode != p.mode || lastShowsDecks != showsDecks || (plan.folded == nil) != (p.folded == nil))
        if swapped {
            // A new swap supersedes a fade still running: its closure stops at the generation check, the views it was fading
            // are back at full opacity (still on screen, so they count as shown below), and this plan alone decides them.
            fadeGeneration += 1
            fading = []
            for v in [deckA, mixer, deckB, foldedBar, liteHost] as [View] { v.alpha = 1 }
        }
        let before: [(View, Bool)] = [(deckA, deckA.isHidden), (mixer, mixer.isHidden), (deckB, deckB.isHidden), (foldedBar, foldedBar.isHidden),
                                      (liteHost, liteHost.isHidden)]
        plan = p
        lastMode = p.mode
        lastShowsDecks = showsDecks

        header.frame = p.header
        func place(_ v: View, _ r: Rect?) {
            if let r { v.isHidden = false; v.frame = r } else if !fading.contains(where: { $0 === v }) { v.isHidden = true }
        }
        place(stage, p.stage)
        if let d = p.decks {
            place(deckA, d[0]); place(mixer, d[1]); place(deckB, d[2])
        } else {
            place(deckA, nil); place(mixer, nil); place(deckB, nil)
        }
        foldedBar.showsSync = p.mode != .lite   // Lite has no SYNC key (Mac `LiteFoldedDecks`)
        place(foldedBar, p.folded)
        place(liteHost, p.liteHost)
        place(crate, p.crate)
        place(liveStrip, p.aiDJStrip)
        placeAIDJPanel()
        popupLayer.frame = bounds

        if swapped, let w = attachedWindow {
            // Views that just went hidden stay on screen at their old frames while they fade; new ones fade in.
            var out: [View] = [], into: [View] = []
            for (v, wasHidden) in before {
                if !wasHidden && v.isHidden { v.isHidden = false; out.append(v) }
                if wasHidden && !v.isHidden { into.append(v) }
            }
            if !out.isEmpty || !into.isEmpty {
                fading = out
                let generation = fadeGeneration
                w.animate(duration: 0.22) { [weak self] t in
                    guard let self, self.fadeGeneration == generation else { return }   // superseded by a later swap
                    for v in out { v.alpha = 1 - t }
                    for v in into { v.alpha = t }
                    if t >= 1 {
                        for v in out { v.isHidden = true; v.alpha = 1 }
                        for v in into { v.alpha = 1 }
                        self.fading = []
                    }
                }
            }
        }
        if p.decks != nil { deckA.sync(); deckB.sync(); mixer.sync() }
        if p.folded != nil { foldedBar.sync() }
    }

    /// The setup panel's frame: below the header, its left edge under the header's AI DJ key (kept inside the window), tall
    /// enough for the card. The panel owns its own visibility (`model.aiDJPanel.isOpen`) and passes clicks through outside the card.
    private func placeAIDJPanel() {
        header.layoutIfNeeded()   // the key's position is only final once the header has laid out
        let key = header.aiDJ.convert(.zero, to: self)
        let margin = ConsoleLayoutPlan.sidePadding
        let width = AIDJPanelView.width
        let x = max(margin, min(key.x, bounds.width - margin - width))
        var y = header.frame.maxY + 6
        let bottom = bounds.height - ConsoleLayoutPlan.verticalPadding
        if let h = OverlayAdapter.panelHeight(aiDJ) { y = max(header.frame.maxY + 6, min(y, bottom - h)) }
        let r = Rect(x, y, width, max(0, bottom - y))
        if aiDJ.frame != r { aiDJ.frame = r }
    }

    // MARK: Frame tick

    /// Called once per frame by the window.
    func frameTick(dt: Double) {
        let dt = min(max(dt, 0), 0.1)
        header.tick(dt: dt)
        if !deckA.isHidden { deckA.tick(dt: dt); deckB.tick(dt: dt); mixer.tick(dt: dt) }
        if !foldedBar.isHidden { foldedBar.tick() }
        updateContinuousFrames()
    }

    /// Frames keep coming only while something moves: a playing deck, a meter still falling, a transition, a recording.
    func updateContinuousFrames() {
        let active = deckA.isAnimating || deckB.isAnimating || header.master.isMeterActive || mixer.isMeterActive
            || model.transitionVisual.state != nil || model.isRecording || keepFramesFlowing
        if attachedWindow?.continuousFrames != active { attachedWindow?.continuousFrames = active }
    }

    /// Hands Learn Lyra the controls it can spotlight (through `OverlayAdapter`).
    private func registerAnchors() {
        let views: [(ConsoleAnchor, View)] = [
            (.headerAIDJKey, header.aiDJ), (.headerStrip, header.strip), (.headerMaster, header.master), (.headerRecord, header.record),
            (.headerCast, header.cast), (.headerMenu, header.more), (.mixerAIDJKey, mixer.aiKey), (.mixerCrossfader, mixer.crossfader),
        ]
        for (a, v) in views { OverlayAdapter.register(a, view: v) }
        for d in [deckA, deckB] {
            let id = d.deck
            let deckViews: [(ConsoleAnchor, View)] = [
                (.deckCard(id), d), (.deckPlatter(id), d.platter), (.deckPlay(id), d.playKey), (.deckSync(id), d.syncKey),
                (.deckPitch(id), d.pitch), (.deckBPM(id), d.bpm), (.deckEffectKey(id), d.effectKey), (.deckProgress(id), d.progress), (.deckFX(id), d.tray),
            ]
            for (a, v) in deckViews { OverlayAdapter.register(a, view: v) }
        }
    }

    // MARK: Diagnostics

    /// Opens a menu or popover by name, for screenshots (`--popup`): more, routing, aidj, curve, effect, effect-xy, bpm, tempo-fix.
    public func debugOpenPopup(_ name: String) {
        layoutIfNeeded()
        switch name {
        case "more": header.openMenu()
        case "routing": header.openRouting()
        case "aidj": header.aiDJ.key.onSecondaryClick?(Point(40, 20))
        case "curve": mixer.openCurveMenu(at: Point(100, 20))
        case "effect": deckA.openEffectMenu(tab: 0)
        case "effect-xy": deckA.openEffectMenu(tab: 1)
        case "bpm": deckA.openBPMPopoverForDiagnostics()
        default: break
        }
    }

    // MARK: Anchors

    /// Where a control sits in window coordinates (Learn Lyra's spotlight, popovers of other regions), nil when hidden.
    public func anchorFrame(_ anchor: ConsoleAnchor) -> Rect? {
        var all: [(ConsoleAnchor, Rect)] = header.anchorFrames()
        if !mixer.isHidden { all += mixer.anchorFrames() }
        if !deckA.isHidden { all += deckA.anchorFrames() + deckB.anchorFrames() }
        return all.first { $0.0 == anchor }?.1
    }

    // MARK: Drops

    private func deckAt(_ p: Point) -> DeckID? {
        let local = convertFromWindow(p)
        if !deckA.isHidden, deckA.frame.contains(local) { return .a }
        if !deckB.isHidden, deckB.frame.contains(local) { return .b }
        if !foldedBar.isHidden, foldedBar.frame.contains(local) { return foldedBar.deck(atLocalX: local.x - foldedBar.frame.x) }
        return nil
    }

    func dragOver(_ p: Point?) {
        let deck = p.flatMap { deckAt($0) }
        deckA.dropHighlight = deck == .a && !deckA.isHidden
        deckB.dropHighlight = deck == .b && !deckB.isHidden
        foldedBar.dropHighlight = foldedBar.isHidden ? nil : deck
    }

    static let audioExtensions: Set<String> = ["mp3", "wav", "flac", "m4a", "aiff", "aif", "aac", "caf", "ogg", "wma", "opus"]

    /// Audio files, URLs and text dropped on a deck (or on the folded line) load it; files dropped elsewhere join the
    /// library. A crate song dragged out of the table arrives as "lyra-track:" text.
    func drop(_ payload: DropPayload, at p: Point) {
        dragOver(nil)
        let deck = deckAt(p)
        switch payload {
        case .files(let paths):
            let urls = paths.map { URL(fileURLWithPath: $0) }
            let audio = urls.filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) }
            if let deck, let first = audio.first {
                model.dropOnDeck(url: first, deck: deck)
                let rest = Array(audio.dropFirst())
                if !rest.isEmpty { model.addLocalFiles(rest) }
            } else if !urls.isEmpty {
                model.addLocalFiles(urls)
            }
        case .text(let text):
            if let deck { model.dropOnDeck(text: text, deck: deck) }
        }
    }

    // MARK: Keyboard

    /// The pad keys this console has fired and not yet released (their release is always delivered, even if the deck left
    /// Sounds mode or a text field took the keyboard while the key was down).
    var heldPadKeys: [UInt32: (deck: DeckID, index: Int)] = [:]

    /// Lets go of every pad key still down (the window lost the keyboard, or the console is going away).
    func releaseAllPadKeys() {
        for (_, t) in heldPadKeys { model.releasePad(t.deck, index: t.index); setPadKeyHeld(t.deck, t.index, false) }
        heldPadKeys.removeAll()
    }

    /// Shows a pad key sunk while its computer key is down.
    func setPadKeyHeld(_ deck: DeckID, _ index: Int, _ down: Bool) {
        (deck == .a ? deckA : deckB).pads[index].isHeldDown = down
    }

    private func handleKey(_ e: KeyEvent) -> Bool {
        ConsoleShortcuts.handle(e, console: self)
    }
}
