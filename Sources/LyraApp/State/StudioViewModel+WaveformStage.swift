import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U4 (wave 2). The view-model side of the waveform stage (waveform plan §2 Zoom, §5, §6):
// zoom, hover readout, the waveform settings, the AI DJ mix windows and the loop bands.
// FROZEN: `WaveformStageModel`, `waveformSettings`, `updateWaveformSettings(_:)`, `setWaveformZoom(_:)`.

/// Stage state (U4 adds members here, never in StudioViewModel.swift).
@MainActor
public final class WaveformStageModel: ObservableObject {
    /// Current lane zoom (both lanes). nil = the default zoom from Settings.
    @Published public internal(set) var zoom: WaveformZoom?
    /// "1:42 · bar 57" under the pointer, nil when not hovering. Not @Published: the lane draws its own hover tag, and
    /// publishing every text change would rebuild the whole stage body.
    public internal(set) var hoverReadout: String?
    /// The mix window the Autopilot / AI DJ has planned, per deck (empty when nothing is planned). Changes a few times
    /// per transition, never per frame.
    @Published public internal(set) var planWindows: [DeckID: LaneMixWindow] = [:]
    /// Loop bands to tint on a lane (nothing sets one until the decks get a loop control).
    @Published public internal(set) var loops: [DeckID: WaveformLoopRegion] = [:]

    var isObserving = false
    var cancellables = Set<AnyCancellable>()

    public init() {}
}

extension StudioViewModel {
    public var waveformSettings: WaveformDisplaySettings { settings.waveform }

    public func updateWaveformSettings(_ mutate: (inout WaveformDisplaySettings) -> Void) {
        var updated = settings.waveform
        mutate(&updated)
        guard updated != settings.waveform else { return }
        updateSettings { $0.waveform = updated }
    }

    /// Sets the lane zoom (nil = back to the default, e.g. on double-click).
    public func setWaveformZoom(_ zoom: WaveformZoom?) {
        guard waveformStage.zoom != zoom else { return }
        waveformStage.zoom = zoom
    }

    /// The zoom the lanes use now: the user's, else the default from Settings.
    public var effectiveWaveformZoom: WaveformZoom { waveformStage.zoom ?? settings.waveform.defaultZoom }

    public func setWaveformStyle(_ style: WaveformStyle) {
        updateWaveformSettings { $0.style = style }
    }

    /// Hover readout under the pointer (nil when it leaves). Only publishes when the text changes.
    func setWaveformHoverReadout(_ text: String?) {
        guard waveformStage.hoverReadout != text else { return }
        waveformStage.hoverReadout = text
    }

    /// Tints a loop band on a deck's lane (nil removes it).
    public func setWaveformLoop(_ deck: DeckID, region: WaveformLoopRegion?) {
        guard waveformStage.loops[deck] != region else { return }
        waveformStage.loops[deck] = region
    }

    // MARK: Hot cue at a point

    /// Puts hot cue `slot` (0...3) at `seconds` (the lane's right-click menu: "Set hot cue here").
    public func setHotCue(_ deck: DeckID, slot: Int, at seconds: Double) {
        guard (0..<4).contains(slot), seconds.isFinite, let track = deckState(deck).track,
              track.source != .empty, !track.id.isEmpty else { return }
        let duration = max(deckState(deck).duration, telemetry.playhead(for: deck).duration)
        let position = duration > 0 ? min(max(0, seconds), duration) : max(0, seconds)
        let cue = HotCue(slot: slot, positionSeconds: position)
        modifyDeck(deck) { $0.hotCues[slot] = cue }
        cueStore.setHotCue(trackID: track.id, title: track.title, artist: track.artist, cue: cue)
        reportTutorial(.hotCueSet, deck: deck)
    }

    // MARK: Mix windows

    /// Starts following the AI DJ and Mix now so the lanes can mark the mix they plan. Called once by the stage.
    func startWaveformStageObservers() {
        guard !waveformStage.isObserving else { return }
        waveformStage.isObserving = true
        autopilot.$phase
            .combineLatest(autopilot.$mixNowPhase, autopilot.$planSummary)
            .sink { [weak self] phase, mixNow, summary in
                MainActor.assumeIsolated { self?.refreshStageMixWindows(phase: mixNow ?? phase, summary: summary) }
            }
            .store(in: &waveformStage.cancellables)
    }

    /// The deck that is leaving: the only one playing, else the Autopilot's outgoing deck.
    private var stageOutgoingDeck: DeckID {
        let playing = DeckID.allCases.filter { deckState($0).isPlaying }
        return playing.count == 1 ? playing[0] : autopilotOutgoingDeck
    }

    /// Whether `deck` holds the song that the next mix brings in. After a mix it still holds the one that has just ended,
    /// until the AI DJ loads the next.
    private func holdsNextSong(_ deck: DeckID) -> Bool {
        !autopilotIsEnabled || autopilotNextTrackID == deckState(deck).track?.id
    }

    private func refreshStageMixWindows(phase: AutopilotPhase, summary: String?) {
        var snapshots: [DeckID: MixDeckSnapshot] = [:]
        for deck in DeckID.allCases {
            let state = deckState(deck)
            let pos = position(deck)
            let gridBPM = deckAnalysis[deck]?.grid.flatMap { $0.bpm > 0 && $0.bpm.isFinite && $0.confidence >= 0.5 ? $0.bpm : nil }
            let bpm = gridBPM ?? (state.displayBPM > 0 ? state.displayBPM : nil)
            snapshots[deck] = MixDeckSnapshot(position: pos.current, rate: telemetry.playbackRate(for: deck), bpm: bpm,
                                              duration: max(pos.duration, state.duration), isPlaying: state.isPlaying)
        }
        let outgoing = stageOutgoingDeck
        let incoming: DeckID = outgoing == .a ? .b : .a
        var fresh = MixWindowPlanner.planWindows(phase: phase, summary: summary, outgoing: outgoing, decks: snapshots,
                                                 fallbackBeats: autopilot.settings.preferredLengthBeats, entry: autopilot.plannedEntry)
        if !holdsNextSong(incoming) { fresh[incoming] = nil }
        var stable = MixWindowPlanner.stabilised(fresh, previous: waveformStage.planWindows)
        // Unlike the countdown, the place where a song comes in is exact, so a small change of it counts too.
        if let start = fresh[incoming]?.startSeconds, stable[incoming]?.startSeconds != start { stable[incoming] = fresh[incoming] }
        if stable != waveformStage.planWindows { waveformStage.planWindows = stable }
    }
}
