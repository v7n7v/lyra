import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Waveform/WaveformStageView.swift (`WaveformStageHost`, `WaveformStageBody`). The waveform stage (spec §2.6, §3.5):
// two lanes on one time scale with the playhead fixed in the middle, the whole-song overviews under them, no headers or
// scrubbers. The crate chooses the layout (`CrateShellLayout.stage`): standard, expanded on tall windows, overviews only at
// the crate's Full height, compact on a short collapsed console (the lanes take the height the console gives the stage).
//
// This view holds no state of its own: it asks the model for plain-data inputs (`stageLaneInput`, `stageOverviewInput`, ...)
// whenever the model, the settings or the stage store publish (coalesced to once per main-queue turn), and hands them to the
// lanes and overviews, which compare them and do nothing when nothing changed. The playhead is NOT an input: each lane reads
// the telemetry clock itself every frame and only moves a tile strip.

@MainActor
public final class WaveformStageView: View {
    public let model: StudioViewModel
    public let laneA: StageLaneView
    public let laneB: StageLaneView
    public let overviewA: StageOverviewView
    public let overviewB: StageOverviewView

    /// Tests and the gallery force a layout instead of deriving it from the window and the crate state.
    public var layoutOverride: WaveformStageLayout? { didSet { refreshInputs(); setNeedsLayout() } }
    /// The console's content size when this view is not inside a window (tests); otherwise the window's size decides.
    public var windowSizeOverride: Size?

    private let observer = ModelChangeObserver()
    private var appliedMetrics: WaveformStageMath.Metrics?
    private var observing = false

    public init(model: StudioViewModel) {
        self.model = model
        laneA = StageLaneView(deck: .a)
        laneB = StageLaneView(deck: .b)
        overviewA = StageOverviewView(deck: .a)
        overviewB = StageOverviewView(deck: .b)
        super.init(frame: .zero)
        for v in [laneA, laneB, overviewA, overviewB] as [View] { addSubview(v) }
        for lane in [laneA, laneB] { lane.telemetry = model.telemetry }
        for o in [overviewA, overviewB] { o.telemetry = model.telemetry }
        observer.onChange = { [weak self] in self?.refreshInputs() }
        observer.watch(model)
        observer.watch(model.waveformStage)
        observer.watch(model.crateShell)
        model.startWaveformStageObservers()
        wire()
        refreshInputs()
        registerAnchors()
    }

    private func wire() {
        for lane in [laneA, laneB] {
            let deck = lane.deck
            lane.onDrop = { [weak self] drag in self?.model.dropOnStageLane(drag, deck: deck) }
            lane.onCueClick = { [weak self] slot in
                guard let self, self.model.deckState(deck).hotCues[slot] != nil else { return }
                self.model.triggerHotCue(deck, slot: slot)
            }
        }
        for o in [overviewA, overviewB] {
            let deck = o.deck
            o.onSeek = { [weak self] seconds in self?.model.seek(deck, to: seconds) }
        }
    }

    /// Learn Lyra spotlights the stage, the lanes, the overviews and the mix window.
    private func registerAnchors() {
        let a = ConsoleOverlays.anchors
        a.register(.waveformStage, view: self)
        a.register(.waveformLanes, view: laneA)
        a.register(.waveformMixWindow, view: laneA)
        a.register(.waveformOverview(.a), view: overviewA)
        a.register(.waveformOverview(.b), view: overviewB)
    }

    // MARK: Layout choice

    /// The console's content size: the window's, else the override, else this view's superview.
    private var consoleSize: Size {
        windowSizeOverride ?? window?.size ?? superview?.bounds.size ?? bounds.size
    }

    /// The stage's metrics for the crate state, the window and the frame this view was given (nil: draw nothing).
    public func currentMetrics() -> WaveformStageMath.Metrics? {
        if let forced = layoutOverride {
            return StudioViewModel.waveformStageMetrics(layout: forced, expandedMode: forced == .expanded, compactHeight: bounds.height)
        }
        let size = consoleSize
        let layout = model.advancedConsoleLayout(width: size.width, height: size.height)
        if layout.stage == .hidden { return nil }
        let stageLayout = StudioViewModel.waveformStageLayout(for: layout.stage)
        return StudioViewModel.waveformStageMetrics(layout: stageLayout, expandedMode: layout.stage == .expanded,
                                                    compactHeight: bounds.height)
    }

    // MARK: Inputs

    /// Rebuilds the lanes' and overviews' plain-data inputs from the model. Cheap when nothing changed (the views compare).
    public func refreshInputs() {
        let metrics = currentMetrics()
        if metrics != appliedMetrics { appliedMetrics = metrics; setNeedsLayout() }
        let dense = metrics.map { StudioViewModel.stageDenseLabels($0) } ?? false
        let zoom = model.waveformStageZoom
        let reference = model.stageReferenceBPM
        for (lane, overview) in [(laneA, overviewA), (laneB, overviewB)] {
            let deck = lane.deck
            let input = model.stageLaneInput(deck, zoom: zoom, reference: .some(reference))
            let accent = Color(model.colorTheme.accent(for: deck))
            lane.accent = accent
            lane.fallbackTime = model.deckState(deck).currentTime
            lane.apply(input, label: model.stageLaneLabel(deck, input: input, dense: dense), actions: model.stageLaneActions(deck))
            overview.accent = accent
            overview.fallbackTime = lane.fallbackTime
            overview.apply(model.stageOverviewInput(deck))
        }
        applyVisibility()
    }

    private func applyVisibility() {
        let m = appliedMetrics
        let lanes = m?.showsLanes ?? false
        let overviews = m?.showsOverviews ?? false
        laneA.isHidden = !lanes; laneB.isHidden = !lanes
        overviewA.isHidden = !overviews; overviewB.isHidden = !overviews
    }

    public override func frameSizeDidChange() {
        refreshInputs()
        setNeedsLayout()
    }

    public override func windowDidChange(from old: Window?) { refreshInputs() }

    public override func layoutSubviews() {
        appliedMetrics = currentMetrics()
        applyVisibility()
        guard let m = appliedMetrics else { return }
        let w = bounds.width
        var y = 0.0
        if m.showsLanes {
            laneA.frame = Rect(0, y, w, m.laneHeight); y += m.laneHeight + m.laneGap
            laneB.frame = Rect(0, y, w, m.laneHeight); y += m.laneHeight
            if m.showsOverviews { y += m.sectionGap }
        }
        if m.showsOverviews {
            overviewA.frame = Rect(0, y, w, m.overviewHeight); y += m.overviewHeight + m.overviewGap
            overviewB.frame = Rect(0, y, w, m.overviewHeight)
        }
    }

    /// Lane drops are the only drag target this view owns; the rest of the stage is transparent to the mouse.
    public override func hitTest(_ point: Point) -> View? {
        guard let hit = super.hitTest(point), hit !== self else { return nil }
        return hit
    }
}

extension Color {
    /// A model colour (`StudioRGB`) as a toolkit colour.
    init(_ rgb: StudioRGB) { self.init(Double(rgb.red), Double(rgb.green), Double(rgb.blue)) }
}
