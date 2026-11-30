import Foundation
import LyraCore

// M1: half/double-time tempo fix (x2 / /2), remembered per track.
//
// The detector's tempo is stored RAW (CueStore analysis + `TrackMetadata.detectedBPM`). The correction is a
// per-track multiplier (0.5, 1 or 2) stored in `TrackMemory.tempoMultiplier`; readers apply it:
//   - deck readouts through `DeckUIState.displayBPM` (a tapped tempo, `manualBPM`, is never scaled),
//   - badges and the autopilot through `AnalysisService` (which scales every analysis it returns),
//   - the autopilot's live beat through `autopilotLiveBeat`, which multiplies the tracker's tempo.
// Other packages call `tempoMultiplier(for:)`, `setTempoMultiplier(_:_:)` and `effectiveBPM(_:)`.
//
// Note for the autopilot: a transition plan that was already prepared keeps the tempo it was planned with;
// the next plan reads the corrected analysis. (AutopilotController is not touched by this change.)

extension StudioViewModel {
    /// The loaded track's tempo correction: 0.5, 1 or 2.
    public func tempoMultiplier(for deck: DeckID) -> Double {
        deckState(deck).tempoMultiplier
    }

    /// Sets the loaded track's tempo correction (0.5, 1 or 2; anything else is 1) and remembers it for that
    /// track. Does nothing when no track is loaded or the value is unchanged.
    public func setTempoMultiplier(_ deck: DeckID, _ multiplier: Double) {
        guard let track = deckState(deck).track, track.source != .empty, !track.id.isEmpty else { return }
        let m: Double = [0.5, 2].contains(multiplier) ? multiplier : 1
        guard deckState(deck).tempoMultiplier != m || cueStore.tempoMultiplier(for: track.id) != m else { return }

        cueStore.setTempoMultiplier(trackID: track.id, title: track.title, artist: track.artist, multiplier: m)
        // The same track can sit on both decks: keep both readouts and badges in step.
        for other in DeckID.allCases where deckState(other).track?.id == track.id {
            modifyDeck(other) { $0.tempoMultiplier = m }
            refreshDeckAnalysis(other)
        }
        reportTutorial(.tempoFixChanged, deck: deck)
    }

    /// The deck keycaps: `x2` (`doubling == true`) or `/2`. A correction, so pressing the lit key again, or
    /// the opposite key while the other is lit, returns to the detected tempo (1).
    public func toggleTempoCorrection(_ deck: DeckID, doubling: Bool) {
        let target: Double = doubling ? 2 : 0.5
        let current = tempoMultiplier(for: deck)
        setTempoMultiplier(deck, current == target ? 1 : (current == 1 ? target : 1))
    }

    /// The tempo shown on deck readouts (the same as `deckState(deck).displayBPM`), nil when nothing is loaded.
    public func effectiveBPM(_ deck: DeckID) -> Double? {
        let state = deckState(deck)
        return state.track == nil || state.displayBPM <= 0 ? nil : state.displayBPM
    }

    /// Called on every track load (from `applyStoredMemory`): restores the stored correction (1 when none).
    func applyTempoMultiplierMemory(deck: DeckID, trackID: String) {
        let m = cueStore.tempoMultiplier(for: trackID)
        modifyDeck(deck) { $0.tempoMultiplier = m }
    }
}
