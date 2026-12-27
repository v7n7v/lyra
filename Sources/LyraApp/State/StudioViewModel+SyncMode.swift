import Foundation
import LyraCore

// "Match speed" (SYNC) and its modes. `syncTempo(_:)` matches the tempo, then calls
// `alignBeatsAfterTempoSync` which, depending on `settings.syncMode`, also moves the deck by the smallest
// offset that lands its beats on the other deck's (the phase math is `DeckControlMath.beatPhaseOffsetSeconds`).

extension StudioViewModel {
    /// Remembers what "Match speed" matches (Settings, the key's right-click menu).
    public func setSyncMode(_ mode: SyncMode) {
        guard settings.syncMode != mode else { return }
        updateSettings { $0.syncMode = mode }
    }

    /// What each mode matches, for the key's right-click menu.
    static func syncModeName(_ mode: SyncMode) -> String {
        switch mode {
        case .auto: return "Speed and beat (streaming songs: speed only)"
        case .tempo: return "Speed only"
        case .tempoAndBeat: return "Always speed and beat"
        }
    }

    /// Runs after the tempo has been matched. Returns the end of the status line: that the beats line up too, that only
    /// the speed could be matched, or nothing when only the speed was asked for.
    func alignBeatsAfterTempoSync(_ deck: DeckID) -> String {
        let other: DeckID = deck == .a ? .b : .a
        let ownGrid = deckAnalysis[deck]?.grid
        let otherGrid = deckAnalysis[other]?.grid
        let plan = DeckControlMath.syncPlan(
            mode: settings.syncMode,
            ownIsLocal: isLocal(deck), otherIsLocal: isLocal(other),
            ownGrid: ownGrid, otherGrid: otherGrid,
            ownIsPlaying: isPlaying(deck), otherIsPlaying: isPlaying(other)
        )
        guard plan.alignBeats, let ownGrid, let otherGrid else {
            return plan.note == nil ? "" : Self.speedOnly
        }

        let ownNow = position(deck)
        let otherNow = position(other)
        // A seek lands a moment after this instant (a stream's a bit later than a local file's).
        let lookahead = isLocal(deck) ? 0.02 : 0.12
        guard let aligned = DeckControlMath.beatAlignedSeekTarget(
            ownGrid: ownGrid, ownPosition: ownNow.current, ownRate: playbackRate(deck),
            otherGrid: otherGrid, otherPosition: otherNow.current, otherRate: playbackRate(other),
            lookahead: lookahead
        ) else { return Self.speedOnly }
        let offset = aligned.offset

        // Seek to where the aligned beat is at the landing instant, not to where this deck is now.
        var target = aligned.target
        // Never seek before the start: take the beat after instead.
        if target < 0 { target += ownGrid.secondsPerBeat }
        let duration = ownNow.duration
        if duration > 0, target >= duration { target -= ownGrid.secondsPerBeat }
        guard target >= 0 else { return Self.speedOnly }

        if abs(offset) >= 0.002 { seek(deck, to: target) }
        return ", and the beats line up"
    }

    private static let speedOnly = " (speed only)"
}
