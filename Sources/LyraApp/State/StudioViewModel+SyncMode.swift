import Foundation
import LyraCore

// M7: SYNC modes (Traktor's Tempo Sync vs Beat Sync). `syncTempo(_:)` matches the tempo, then calls
// `alignBeatsAfterTempoSync` which, depending on `settings.syncMode`, also moves the deck by the smallest
// offset that lands its beats on the other deck's (the phase math is `DeckControlMath.beatPhaseOffsetSeconds`).

extension StudioViewModel {
    /// Remembers the SYNC mode (Settings, the SYNC key's context menu).
    public func setSyncMode(_ mode: SyncMode) {
        guard settings.syncMode != mode else { return }
        updateSettings { $0.syncMode = mode }
    }

    /// Short name for tooltips and menus.
    public static func syncModeName(_ mode: SyncMode) -> String {
        switch mode {
        case .auto: return "Auto"
        case .tempo: return "Tempo only"
        case .tempoAndBeat: return "Tempo + beat"
        }
    }

    /// One line for the SYNC key's help text.
    public static func syncModeSummary(_ mode: SyncMode) -> String {
        switch mode {
        case .auto: return "Auto: tempo + beat for local files, tempo only when a deck is a stream"
        case .tempo: return "Tempo only"
        case .tempoAndBeat: return "Tempo + beat"
        }
    }

    /// Runs after the tempo has been matched. Returns the text to append to the status line ("" when only the
    /// tempo was asked for, ", beats aligned" or why only the tempo could be matched).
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
            return plan.note.map { " (\($0))" } ?? ""
        }

        let ownNow = position(deck)
        let otherNow = position(other)
        // A seek lands a moment after this instant (a stream's a bit later than a local file's).
        let lookahead = isLocal(deck) ? 0.02 : 0.12
        guard let aligned = DeckControlMath.beatAlignedSeekTarget(
            ownGrid: ownGrid, ownPosition: ownNow.current, ownRate: playbackRate(deck),
            otherGrid: otherGrid, otherPosition: otherNow.current, otherRate: playbackRate(other),
            lookahead: lookahead
        ) else { return " (tempo only: no usable beat position)" }
        let offset = aligned.offset

        // Seek to where the aligned beat is at the landing instant, not to where this deck is now.
        var target = aligned.target
        // Never seek before the start: take the beat after instead.
        if target < 0 { target += ownGrid.secondsPerBeat }
        let duration = ownNow.duration
        if duration > 0, target >= duration { target -= ownGrid.secondsPerBeat }
        guard target >= 0 else { return " (tempo only: too close to the start of the track)" }

        if abs(offset) < 0.002 { return ", beats aligned" }
        seek(deck, to: target)
        return String(format: ", beats aligned (%+.0f ms)", offset * 1000)
    }
}
