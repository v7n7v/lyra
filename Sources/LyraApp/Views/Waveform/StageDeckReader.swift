import SwiftUI
import LyraCore
import LyraDSP

/// What the waveform views draw for one deck, read from the view model: the beat grid worth drawing, the tempo, the
/// song's length, the cues and the mix windows. The two lanes and each deck's song strip read it here, so they agree.
@MainActor
struct StageDeckReader {
    let viewModel: StudioViewModel
    let stage: WaveformStageModel

    private var settings: WaveformDisplaySettings { viewModel.settings.waveform }
    private var theme: StudioColorTheme { viewModel.colorTheme }

    func analysis(_ deck: DeckID) -> TrackAnalysis? { viewModel.deckAnalysis[deck] }

    /// The beat grid worth drawing: one the tracker is reasonably sure of.
    func grid(_ deck: DeckID) -> BeatGrid? {
        guard let grid = analysis(deck)?.grid, grid.bpm > 0, grid.bpm.isFinite, grid.confidence >= 0.5 else { return nil }
        return grid
    }

    /// The song's own tempo for the time scale: the grid's, else the readout's.
    func songBPM(_ deck: DeckID) -> Double? {
        if let grid = grid(deck) { return grid.bpm }
        let shown = viewModel.deckState(deck).displayBPM
        return shown > 0 ? shown : nil
    }

    func tempo(_ deck: DeckID) -> StageTempoInput {
        let state = viewModel.deckState(deck)
        return StageTempoInput(bpm: songBPM(deck), rate: state.playbackRate, isPlaying: state.isPlaying)
    }

    func duration(_ deck: DeckID) -> Double {
        let state = viewModel.deckState(deck)
        return max(state.duration, viewModel.telemetry.playhead(for: deck).duration, state.waveform?.duration ?? 0,
                   state.localOverview?.duration ?? 0)
    }

    func hasSong(_ deck: DeckID) -> Bool {
        guard let track = viewModel.deckState(deck).track else { return false }
        return track.source != .empty
    }

    /// A stream is loaded: what has not been heard yet is unknown (drawn as the quiet placeholder line).
    func isStream(_ deck: DeckID) -> Bool { hasSong(deck) && !viewModel.deckState(deck).isLocalMode }

    func mixWindows(_ deck: DeckID) -> [LaneMixWindow] {
        guard settings.showMixWindow else { return [] }
        let state = viewModel.deckState(deck)
        let user = MixWindowPlanner.userWindows(range: state.songRange, duration: duration(deck), bpm: songBPM(deck),
                                                fallbackBeats: viewModel.settings.autopilot.preferredLengthBeats)
        // What is going to happen comes first: also when the AI DJ can't start or leave the song where you wanted it to.
        let plan = stage.planWindows[deck]
        return ([plan].compactMap { $0 } + user.filter { $0.role != plan?.role }).sorted { $0.startSeconds < $1.startSeconds }
    }

    func lane(_ deck: DeckID, zoom: WaveformZoom, reference: Double?) -> StageLaneInput {
        let state = viewModel.deckState(deck)
        var input = StageLaneInput()
        input.deck = deck
        input.hasSong = hasSong(deck)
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
        input.isMixOn = (viewModel.deckA.isPlaying && viewModel.deckB.isPlaying) || viewModel.autopilot.mixNowPhase != nil
        input.isLocal = state.isLocalMode
        input.rate = state.playbackRate
        input.zoom = zoom
        input.isStream = isStream(deck)
        input.tapActive = state.isTapActive
        return input
    }

    /// The whole song on the deck's strip.
    func overview(_ deck: DeckID) -> StageOverviewInput {
        let state = viewModel.deckState(deck)
        var input = StageOverviewInput()
        input.deck = deck
        input.waveform = WaveformDataBox(data: state.waveform)
        // A stream's 360-slice summary is not drawn: it may be an old full-scale one (2026-11-29). Until real columns
        // are known the strip shows the placeholder line.
        input.legacySlices = state.localOverview?.slices
        input.style = settings.style
        input.tint = StageColors.rgb(theme.accent(for: deck))
        input.duration = duration(deck)
        input.grid = grid(deck)
        input.phrases = analysis(deck)?.phrases
        input.hotCues = state.hotCues.values.sorted { $0.slot < $1.slot }
        input.mixWindows = mixWindows(deck)
        input.isPlaying = state.isPlaying
        input.isLocal = state.isLocalMode
        input.unknownPlaceholder = isStream(deck)
        return input
    }

    /// What the lane says beside the title while the waveform is not finished.
    func laneStatus(_ deck: DeckID, input: StageLaneInput) -> String? {
        let state = viewModel.deckState(deck)
        return ConsoleWords.lane(hasSong: hasSong(deck), isLocal: state.isLocalMode, hasWaveform: input.hasUsableWaveform,
                                 readingPercent: viewModel.preScanProgress[deck],
                                 isRead: state.track.map { viewModel.isStreamRead($0.id) } ?? false,
                                 isHeard: state.isTapActive && state.isPlaying)
    }
}
