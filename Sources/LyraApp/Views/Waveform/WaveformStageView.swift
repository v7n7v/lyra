import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). The waveform stage (waveform plan §2 Layout): two parallel lanes on one time scale with
// the playhead fixed in the middle, the whole-song overviews below, no headers and no scrubbers. The crate (U5) chooses
// the layout: `.standard`, `.expanded` for roomy windows, `.overviewsOnly` at the crate's Full height, `.compact` for the
// collapsed console on a short window (the lanes fill the height the console gives the stage; a new height is a cut).
// FROZEN: `WaveformStageHost(telemetry:viewModel:expandedMode:layout:)`. See docs/plans/overhaul-ownership.md.

@MainActor
struct WaveformStageHost: View {
    let telemetry: TelemetryStore
    @ObservedObject var viewModel: StudioViewModel
    var expandedMode: Bool = false
    /// FROZEN (overhaul): the crate (U5) asks for `.overviewsOnly` at its Full height.
    var layout: WaveformStageLayout = .standard

    private var size: WaveformStageMath.Size {
        switch layout {
        case .overviewsOnly: return .overviewsOnly
        case .expanded: return .expanded
        case .standard, .compact: return expandedMode ? .expanded : .standard
        }
    }

    var body: some View {
        if layout == .compact {
            // The console gives the compact stage an exact height; the lanes take it (nothing when they do not fit).
            GeometryReader { proxy in
                if let metrics = WaveformStageMath.compactMetrics(height: Double(proxy.size.height)) {
                    WaveformStageBody(viewModel: viewModel, stage: viewModel.waveformStage, telemetry: telemetry,
                                      metrics: metrics, expanded: false)
                }
            }
            .transaction { $0.animation = nil }
        } else {
            WaveformStageBody(viewModel: viewModel, stage: viewModel.waveformStage, telemetry: telemetry,
                              metrics: WaveformStageMath.metrics(for: size), expanded: size == .expanded)
        }
    }
}

/// The stage content. Observes the view model (decks, analysis, settings) and the stage store (zoom, mix windows, loops);
/// everything it hands to the AppKit views is plain `Equatable` data, so a republish that changes nothing about a lane or
/// an overview does no work below this view.
@MainActor
struct WaveformStageBody: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var stage: WaveformStageModel
    let telemetry: TelemetryStore
    let metrics: WaveformStageMath.Metrics
    /// The tall lanes (the old live lane fallback draws taller too).
    let expanded: Bool

    /// Short lanes (the compact stage) carry a slimmer label so the waveform stays readable under it.
    private var denseLabels: Bool { metrics.laneHeight < 34 }

    private var settings: WaveformDisplaySettings { viewModel.settings.waveform }
    private var theme: StudioColorTheme { viewModel.colorTheme }

    var body: some View {
        let zoom = stage.zoom ?? settings.defaultZoom
        let reference = WaveformStageMath.referenceEffectiveBPM(a: tempo(.a), b: tempo(.b))
        let vm = viewModel
        return VStack(spacing: 0) {
            if metrics.showsLanes {
                VStack(spacing: metrics.laneGap) {
                    ForEach(DeckID.allCases, id: \.self) { deck in
                        lane(deck, zoom: zoom, reference: reference, expanded: expanded)
                            .frame(height: metrics.laneHeight)
                    }
                }
                .tutorialAnchor(.waveformLanes)
                .tutorialAnchor(.waveformMixWindow)
                .padding(.bottom, metrics.showsOverviews ? metrics.sectionGap : 0)
            }
            if metrics.showsOverviews {
                VStack(spacing: metrics.overviewGap) {
                    ForEach(DeckID.allCases, id: \.self) { deck in
                        StageOverviewCard(input: overviewInput(deck), telemetry: telemetry,
                                          onSeek: { seconds in vm.seek(deck, to: seconds) })
                            .frame(height: metrics.overviewHeight)
                    }
                }
            }
        }
        .frame(height: metrics.totalHeight)
        .tutorialAnchor(.waveformStage)
        .task { viewModel.startWaveformStageObservers() }
    }

    // MARK: Per deck

    private func analysis(_ deck: DeckID) -> TrackAnalysis? { viewModel.deckAnalysis[deck] }

    /// The beat grid worth drawing: one the tracker is reasonably sure of.
    private func grid(_ deck: DeckID) -> BeatGrid? {
        guard let grid = analysis(deck)?.grid, grid.bpm > 0, grid.bpm.isFinite, grid.confidence >= 0.5 else { return nil }
        return grid
    }

    /// The song's own tempo for the time scale: the grid's, else the readout's.
    private func songBPM(_ deck: DeckID) -> Double? {
        if let grid = grid(deck) { return grid.bpm }
        let shown = viewModel.deckState(deck).displayBPM
        return shown > 0 ? shown : nil
    }

    private func tempo(_ deck: DeckID) -> StageTempoInput {
        let state = viewModel.deckState(deck)
        return StageTempoInput(bpm: songBPM(deck), rate: state.playbackRate, isPlaying: state.isPlaying)
    }

    private func duration(_ deck: DeckID) -> Double {
        let state = viewModel.deckState(deck)
        return max(state.duration, telemetry.playhead(for: deck).duration, state.waveform?.duration ?? 0,
                   state.localOverview?.duration ?? 0)
    }

    private func mixWindows(_ deck: DeckID) -> [LaneMixWindow] {
        guard settings.showMixWindow else { return [] }
        let state = viewModel.deckState(deck)
        let user = MixWindowPlanner.userWindows(range: state.songRange, duration: duration(deck), bpm: songBPM(deck),
                                                fallbackBeats: viewModel.settings.autopilot.preferredLengthBeats)
        return MixWindowPlanner.merged(plan: stage.planWindows[deck], user: user)
    }

    private func laneInput(_ deck: DeckID, zoom: WaveformZoom, reference: Double?) -> StageLaneInput {
        let state = viewModel.deckState(deck)
        var input = StageLaneInput()
        input.deck = deck
        input.waveform = WaveformDataBox(data: state.waveform)
        input.style = settings.style
        input.tint = StageColors.rgb(theme.accent(for: deck))
        input.visibleSongSeconds = WaveformStageMath.visibleSongSeconds(zoom: zoom, referenceEffectiveBPM: reference, rate: state.playbackRate)
        input.duration = duration(deck)
        input.grid = grid(deck)
        input.phrases = analysis(deck)?.phrases
        input.hotCues = state.hotCues.values.sorted { $0.slot < $1.slot }
        input.loop = stage.loops[deck]
        input.mixWindows = mixWindows(deck)
        input.showBarNumbers = settings.showBarNumbers
        input.isPlaying = state.isPlaying
        input.isLocal = state.isLocalMode
        input.rate = state.playbackRate
        input.zoom = zoom
        input.isStream = isStream(state)
        input.tapActive = state.isTapActive
        return input
    }

    private func overviewInput(_ deck: DeckID) -> StageOverviewInput {
        let state = viewModel.deckState(deck)
        var input = StageOverviewInput()
        input.deck = deck
        input.waveform = WaveformDataBox(data: state.waveform)
        input.legacySlices = state.localOverview?.slices ?? (hasLearnedSlices(state) ? state.learnedWaveform : nil)
        input.style = settings.style
        input.tint = StageColors.rgb(theme.accent(for: deck))
        input.duration = duration(deck)
        input.grid = grid(deck)
        input.phrases = analysis(deck)?.phrases
        input.hotCues = state.hotCues.values.sorted { $0.slot < $1.slot }
        input.mixWindows = mixWindows(deck)
        input.isPlaying = state.isPlaying
        input.isLocal = state.isLocalMode
        input.unknownPlaceholder = isStream(state)
        return input
    }

    /// A stream is loaded: what has not been heard yet is unknown (drawn as the quiet placeholder line).
    private func isStream(_ state: DeckUIState) -> Bool {
        guard let track = state.track, track.source != .empty else { return false }
        return !state.isLocalMode
    }

    private func hasLearnedSlices(_ state: DeckUIState) -> Bool {
        guard let learned = state.learnedWaveform else { return false }
        return learned.contains { $0.peak > 0.001 || $0.low > 0.001 || $0.mid > 0.001 || $0.high > 0.001 }
    }

    // MARK: Lane

    private func lane(_ deck: DeckID, zoom: WaveformZoom, reference: Double?, expanded: Bool) -> StageLaneCard {
        let vm = viewModel
        let state = viewModel.deckState(deck)
        let input = laneInput(deck, zoom: zoom, reference: reference)
        let accent = theme.accent(for: deck)
        let hasTrack = state.track != nil && state.track?.source != .empty
        let bpm = songBPM(deck).map { String(format: "%.1f BPM", state.displayBPM > 0 ? state.displayBPM : $0) }
        let key = analysis(deck)?.key.flatMap { $0.confidence >= 0.5 ? $0.camelot : nil }
        let label = StageLaneLabel(deckLetter: deck.rawValue, title: state.track?.title ?? "", bpm: bpm, key: key,
                                   status: status(state, input: input), accent: accent, hasTrack: hasTrack,
                                   dense: denseLabels)
        let content = StageLaneCardContent(
            label: label,
            fallbackHistory: !input.showsLiveFallback ? [] : (deck == .a ? telemetry.waveformHistoryA : telemetry.waveformHistoryB),
            fallbackOverview: state.localOverview,
            currentTime: state.currentTime,
            expanded: expanded
        )
        return StageLaneCard(input: input, content: content, telemetry: telemetry, actions: actions(deck, input: input),
                             accent: accent, onDrop: { [weak vm] drag in vm?.loadCrateTrack(drag, on: deck) })
    }

    /// A short note while the full-resolution waveform is on its way: a local file being analysed, a stream being
    /// learned from the tap, or a stream not heard yet.
    private func status(_ state: DeckUIState, input: StageLaneInput) -> String? {
        guard state.track != nil else { return nil }
        if state.isLocalMode { return input.hasUsableWaveform ? nil : "ANALYSING" }
        if state.isTapActive && state.isPlaying { return "LEARNING" }
        return input.hasUsableWaveform ? nil : "NOT LEARNED YET"
    }

    private func actions(_ deck: DeckID, input: StageLaneInput) -> StageLaneActions {
        let vm = viewModel
        var actions = StageLaneActions()
        actions.seek = { [weak vm] seconds in vm?.seek(deck, to: seconds) }
        actions.setMixPoint = { [weak vm] role, seconds in
            vm?.setMixPoint(deck, role == .outgoing ? .mixOut : .mixIn, at: seconds)
        }
        actions.clearMixPoints = { [weak vm] in vm?.clearMixPoints(deck) }
        actions.setHotCue = { [weak vm] slot, seconds in vm?.setHotCue(deck, slot: slot, at: seconds) }
        actions.setZoom = { [weak vm] zoom in vm?.setWaveformZoom(zoom) }
        actions.setStyle = { [weak vm] style in vm?.setWaveformStyle(style) }
        actions.toggleBarNumbers = { [weak vm] in vm?.updateWaveformSettings { $0.showBarNumbers.toggle() } }
        actions.toggleMixWindow = { [weak vm] in vm?.updateWaveformSettings { $0.showMixWindow.toggle() } }
        actions.hover = { [weak vm] text in vm?.setWaveformHoverReadout(text) }
        actions.style = settings.style
        actions.showBarNumbers = settings.showBarNumbers
        actions.showMixWindow = settings.showMixWindow
        let range = viewModel.deckState(deck).songRange
        actions.hasMixPoints = !(range?.isEmpty ?? true)
        return actions
    }
}
