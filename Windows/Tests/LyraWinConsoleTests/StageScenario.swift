import XCTest
import Foundation
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// A model with two decks loaded the way the stage reads them (track, analysis, full-resolution waveform, cues, mix
/// windows), built without touching audio so tests are quick and deterministic.
@MainActor
enum StageScenario {
    static func model(in box: ConsoleSandbox, secondsA: Double = 200, secondsB: Double = 190) -> StudioViewModel {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.chooseInterfaceModeAtFirstLaunch(.advanced)
        load(model, .a, title: "Flying Temple", bpm: 128, seconds: secondsA, position: 114.5, playing: true)
        load(model, .b, title: "Starting Over", bpm: 128, seconds: secondsB, position: 26.5, playing: true)
        return model
    }

    static func load(_ model: StudioViewModel, _ deck: DeckID, title: String, bpm: Double, seconds: Double, position: Double,
                     playing: Bool) {
        let path = "C:\\Music\\\(title).wav"
        let data = TestWaveforms.data(seconds: seconds, bpm: bpm)
        model.modifyDeck(deck) { state in
            state.track = TrackMetadata(id: path, title: title, artist: "Test", duration: seconds, source: .localFile(path: path),
                                        detectedBPM: bpm)
            state.duration = seconds
            state.currentTime = position
            state.isPlaying = playing
            state.waveform = data
            state.hotCues = deck == .a ? [1: HotCue(slot: 1, positionSeconds: 98.0)] : [0: HotCue(slot: 0, positionSeconds: 33.0)]
        }
        let grid = BeatGrid(bpm: bpm, firstBeatSeconds: 0.2, beatsPerBar: 4, downbeatPhase: 0, confidence: 0.95)
        var analysis = TrackAnalysis(source: .offline, durationSeconds: seconds, grid: grid,
                                     key: MusicalKey(pitchClass: 11, isMinor: false, confidence: 0.9))
        analysis.phrases = nil
        model.deckAnalysis[deck] = analysis
        model.telemetry.updatePlayhead(deck: deck, currentTime: position, duration: seconds)
        model.telemetry.updatePlaybackRate(deck: deck, rate: 1)
    }

    /// The stage in a headless window of the given size, with the lanes' tile work made synchronous.
    static func stageWindow(_ model: StudioViewModel, width: Double = 1440, height: Double = 900, stageHeight: Double? = nil,
                            layout: WaveformStageLayout? = nil) -> (window: Window, stage: WaveformStageView) {
        let window = ConsoleTestEnv.headlessWindow(width, height)
        let stage = WaveformStageView(model: model)
        stage.layoutOverride = layout
        window.rootView.addSubview(stage)
        stage.frame = Rect(14, 20, width - 28, stageHeight ?? 244)
        for lane in [stage.laneA, stage.laneB] { lane.strip.runsSynchronously = true }
        for overview in [stage.overviewA, stage.overviewB] { overview.image.runsSynchronously = true }
        window.rootView.layoutIfNeeded()
        stage.refreshInputs()
        return (window, stage)
    }
}
