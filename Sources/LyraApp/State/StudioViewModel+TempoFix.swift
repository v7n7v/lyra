import Foundation
import LyraCore

// M1: half/double-time tempo fix (×2 / ÷2), remembered per track.
// SCAFFOLD (orchestrator-owned signatures): the M1 builder implements the bodies. Other packages call
// `tempoMultiplier(for:)`, `setTempoMultiplier(_:_:)` and `effectiveBPM(_:)`; keep those signatures.

extension StudioViewModel {
    /// The loaded track's tempo correction: 0.5, 1 or 2.
    public func tempoMultiplier(for deck: DeckID) -> Double {
        deckState(deck).tempoMultiplier
    }

    /// Sets the loaded track's tempo correction (0.5, 1 or 2) and remembers it for that track.
    public func setTempoMultiplier(_ deck: DeckID, _ multiplier: Double) {
        let m: Double = [0.5, 2].contains(multiplier) ? multiplier : 1
        modifyDeck(deck) { $0.tempoMultiplier = m }
    }

    /// The tempo shown on deck readouts (the same as `deckState(deck).displayBPM`), nil when nothing is loaded.
    public func effectiveBPM(_ deck: DeckID) -> Double? {
        let state = deckState(deck)
        return state.track == nil ? nil : state.displayBPM
    }

    /// Called on every track load (from `applyStoredMemory`): restores the stored correction (1 when none).
    func applyTempoMultiplierMemory(deck: DeckID, trackID: String) {
        let m = cueStore.tempoMultiplier(for: trackID)
        modifyDeck(deck) { $0.tempoMultiplier = m }
    }
}
