import Foundation
import LyraCore

// M7: song range. The user marks where a track should be entered when it is mixed in (mix-in) and where the
// mix out of it should start (mix-out). Stored per track (`TrackMemory.songRange`), mirrored in
// `DeckUIState.songRange` for the views, and read by the Autopilot through `AnalysisService`
// (`TrackAnalysis.songRange`). Ordering and clamping rules live in `DeckControlMath.applying`.

public enum MixPointKind: Sendable {
    case mixIn
    case mixOut

    public var title: String { self == .mixIn ? "mix-in" : "mix-out" }
}

extension StudioViewModel {
    /// The loaded track's mix points, nil when none.
    public func songRange(for deck: DeckID) -> SongRange? {
        deckState(deck).songRange
    }

    /// Sets one mix point at `seconds` (clamped to the track).
    public func setMixPoint(_ deck: DeckID, _ kind: MixPointKind, at seconds: Double) {
        let edit: DeckControlMath.SongRangeEdit = kind == .mixIn ? .setMixIn(seconds) : .setMixOut(seconds)
        let state = deckState(deck)
        let outcome = DeckControlMath.applying(edit, to: state.songRange, duration: knownDuration(deck))
        guard let applied = outcome.appliedSeconds else { return }
        store(outcome.range, for: deck)
        var message = "Deck \(deck.rawValue): a mix \(kind == .mixIn ? "comes in" : "goes out") at \(Self.formatMixPoint(applied))"
        if outcome.clearedOther {
            message += kind == .mixIn
                ? ". The place where it goes out was earlier, so that one is cleared"
                : ". The place where it comes in was later, so that one is cleared"
        }
        statusMessage = message
        reportTutorial(.mixPointSet, deck: deck)
    }

    /// Sets one mix point at the deck's current position.
    public func setMixPointHere(_ deck: DeckID, _ kind: MixPointKind) {
        setMixPoint(deck, kind, at: position(deck).current)
    }

    /// Forgets both mix points of the loaded track.
    public func clearMixPoints(_ deck: DeckID) {
        guard deckState(deck).songRange != nil else { return }
        store(nil, for: deck)
        statusMessage = "Deck \(deck.rawValue): Lyra chooses where to mix again"
    }

    /// Persists the range and updates every deck holding this track (the same track can sit on both).
    private func store(_ range: SongRange?, for deck: DeckID) {
        guard let track = deckState(deck).track, track.source != .empty, !track.id.isEmpty else { return }
        cueStore.setSongRange(trackID: track.id, title: track.title, artist: track.artist, range: range)
        for other in DeckID.allCases where deckState(other).track?.id == track.id {
            modifyDeck(other) { $0.songRange = range }
            refreshDeckAnalysis(other)
        }
    }

    private func knownDuration(_ deck: DeckID) -> Double {
        max(deckState(deck).duration, telemetry.playhead(for: deck).duration, position(deck).duration)
    }

    /// m:ss for status lines and menus.
    public static func formatMixPoint(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
