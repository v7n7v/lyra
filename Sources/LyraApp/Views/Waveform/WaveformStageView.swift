import SwiftUI
import AppKit
import QuartzCore
import LyraCore
import LyraDSP

/// The two waveform lanes across the top of the console: one time scale, the playhead fixed in the middle, the beats of
/// both songs above each other. The whole-song overviews are in the decks (`DeckView`'s song strip). The console decides
/// the lanes' height (`OneConsoleLayout`); a new height is a cut.
///
/// Observes the view model (decks, analysis, settings) and the stage store (zoom, mix windows, loops). Everything it hands
/// to the AppKit views is plain `Equatable` data, so a republish that changes nothing about a lane does no work below it.
@MainActor
struct WaveformLanes: View {
    @ObservedObject var viewModel: StudioViewModel
    @ObservedObject var stage: WaveformStageModel
    let laneHeight: Double

    init(viewModel: StudioViewModel, laneHeight: Double) {
        self.viewModel = viewModel
        self.stage = viewModel.waveformStage
        self.laneHeight = laneHeight
    }

    private var telemetry: TelemetryStore { viewModel.telemetry }

    var body: some View {
        let reader = StageDeckReader(viewModel: viewModel, stage: stage)
        let metrics = WaveformStageMath.lanesOnlyMetrics(laneHeight: laneHeight)
        let zoom = stage.zoom ?? viewModel.settings.waveform.defaultZoom
        let reference = WaveformStageMath.referenceEffectiveBPM(a: reader.tempo(.a), b: reader.tempo(.b))
        VStack(spacing: metrics.laneGap) {
            ForEach(DeckID.allCases, id: \.self) { deck in
                lane(deck, input: reader.lane(deck, zoom: zoom, reference: reference), reader: reader)
                    .frame(height: metrics.laneHeight)
            }
        }
        .frame(height: metrics.totalHeight)
        .tutorialAnchor(.waveformLanes)
        .hint(ConsoleHints.lanes, tooltip: false)
        .tutorialAnchor(.waveformMixWindow)
        .tutorialAnchor(.waveformStage)
        .task { viewModel.startWaveformStageObservers() }
    }

    private func lane(_ deck: DeckID, input: StageLaneInput, reader: StageDeckReader) -> StageLaneCard {
        let vm = viewModel
        let state = viewModel.deckState(deck)
        let accent = viewModel.colorTheme.accent(for: deck)
        let label = StageLaneLabel(deckLetter: deck.rawValue, title: state.track?.title ?? "",
                                   status: reader.laneStatus(deck, input: input), accent: accent, hasSong: reader.hasSong(deck))
        let content = StageLaneCardContent(
            label: label,
            fallbackHistory: !input.showsLiveFallback ? [] : (deck == .a ? telemetry.waveformHistoryA : telemetry.waveformHistoryB),
            fallbackOverview: state.localOverview,
            currentTime: state.currentTime
        )
        return StageLaneCard(input: input, content: content, telemetry: telemetry, actions: actions(deck),
                             accent: accent, onDrop: { [weak vm] drag in vm?.loadCrateTrack(drag, on: deck) })
    }

    private func actions(_ deck: DeckID) -> StageLaneActions {
        let vm = viewModel
        let settings = viewModel.settings.waveform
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
        actions.hasMixPoints = !(viewModel.deckState(deck).songRange?.isEmpty ?? true)
        return actions
    }
}
