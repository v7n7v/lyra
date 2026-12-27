import Foundation
import LyraCore

// M7: BPM nudge and whole number. The deck's tempo reading is corrected to an exact value, stored per track
// as `TrackMemory.bpmOverride` (it replaces the analysed grid's tempo for the Autopilot too). The deck's
// playback rate is untouched: this fixes what the track's tempo *is*, it does not speed the track up.
// A tapped tempo is replaced by the override, so the readout never keeps a stale tap.

extension DeckUIState {
    /// The detected tempo with the x2 / /2 correction applied, ignoring a tap and an override. What
    /// "Reset" returns to.
    /// 0 when nothing has been detected yet.
    public var analysedBPM: Double {
        (rawBPM ?? 0) * tempoMultiplier
    }
}

extension StudioViewModel {
    /// Steps the loaded track's tempo reading by `delta` BPM from what the deck shows now.
    public func nudgeBPM(_ deck: DeckID, by delta: Double) {
        let current = deckState(deck).displayBPM
        guard current > 0, let bpm = DeckControlMath.nudgedBPM(current, by: delta) else { return }
        setBPMOverride(deck, bpm)
    }

    /// Rounds the tempo reading to the nearest whole BPM.
    public func roundBPMToWholeNumber(_ deck: DeckID) {
        let current = deckState(deck).displayBPM
        guard current > 0, let bpm = DeckControlMath.wholeNumberBPM(current) else { return }
        setBPMOverride(deck, bpm)
    }

    /// Back to the analysed tempo: forgets the override and any tapped tempo.
    public func resetBPMToAnalysed(_ deck: DeckID) {
        setBPMOverride(deck, nil)
    }

    /// Stores an exact tempo for the loaded track (nil clears it). Replaces a tapped tempo. Keeps both
    /// readouts in step when the same track sits on both decks.
    func setBPMOverride(_ deck: DeckID, _ bpm: Double?) {
        guard let track = deckState(deck).track, track.source != .empty, !track.id.isEmpty else { return }
        let value = bpm.flatMap { DeckControlMath.bpmRange.contains($0) ? $0 : nil }
        cueStore.setBPMOverride(trackID: track.id, title: track.title, artist: track.artist, bpm: value)
        // An override replaces a tapped tempo; Reset clears both so the readout shows the analysis.
        cueStore.clearSavedBPM(trackID: track.id)
        for other in DeckID.allCases where deckState(other).track?.id == track.id {
            modifyDeck(other) {
                $0.bpmOverride = value
                $0.manualBPM = nil
            }
            refreshDeckAnalysis(other)
        }
        if let value {
            statusMessage = "Deck \(deck.rawValue): Lyra counts \(String(format: "%.2f", value)) BPM for this song now"
        } else {
            statusMessage = "Deck \(deck.rawValue): back to the speed Lyra measured"
        }
        reportTutorial(.bpmNudged, deck: deck)
    }
}
