import Foundation
import LyraCore
import QuartzCore

// M7: song range. The user marks where a track should be entered when it is mixed in (mix-in) and where the
// mix out of it should start (mix-out). Stored per track (`TrackMemory.songRange`), mirrored in
// `DeckUIState.songRange` for the views, and read by the Autopilot through `AnalysisService`
// (`TrackAnalysis.songRange`). Ordering and clamping rules live in `DeckControlMath.applying`.

public enum MixPointKind: Sendable {
    case mixIn
    case mixOut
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
        if kind == .mixIn { waitingPlaces[deck] = nil }   // the last word counts
        statusMessage = ConsoleWords.mixPlaceSet(deck, isStart: kind == .mixIn, at: Self.formatMixPoint(applied),
                                                 clearedOther: outcome.clearedOther)
        reportTutorial(.mixPointSet, deck: deck)
    }

    /// Sets one mix point at the deck's current position.
    public func setMixPointHere(_ deck: DeckID, _ kind: MixPointKind) {
        setMixPoint(deck, kind, at: position(deck).current)
    }

    /// The user chose where the loaded song starts or ends in a mix.
    func hasOwnMixPlace(_ deck: DeckID) -> Bool {
        !(deckState(deck).songRange?.isEmpty ?? true) || waitingPlace(deck) != nil
    }

    /// Forgets both mix points of the loaded track, and where the user put it while it waits.
    public func clearMixPoints(_ deck: DeckID) {
        guard hasOwnMixPlace(deck) else { return }
        waitingPlaces[deck] = nil
        if deckState(deck).songRange != nil { store(nil, for: deck) }
        statusMessage = "Deck \(deck.rawValue): Lyra chooses where to mix again"
    }

    // MARK: A waiting song comes in where you put it

    /// The user moves a song: on its strip, its waveform or its platter, or back to a saved spot.
    public func moveSong(_ deck: DeckID, to seconds: Double) {
        let seconds = max(0, seconds)
        seek(deck, to: seconds)
        noteWaitingPlace(deck, at: seconds)
        guard let moved = waitingPlace(deck), isNextInMix(deck) else { return }
        // The song may still be on the move: say where it ended up.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(WaitingPlace.settlingSeconds + 0.05))
            guard let self, self.waitingPlace(deck) == moved else { return }
            self.statusMessage = ConsoleWords.waitingPlaceSet(deck, at: self.chosenStart(deck).map(Self.formatMixPoint))
        }
    }

    /// The song on `deck` waits, and the next mix starts it: the other deck plays, and the AI DJ, if it is on, goes on with this one.
    func isNextInMix(_ deck: DeckID) -> Bool {
        guard !isPlaying(deck), isPlaying(deck == .a ? .b : .a), let song = deckState(deck).track, song.source != .empty else { return false }
        return !autopilotIsEnabled || autopilotNextTrackID == song.id
    }

    /// The user moved or paused the song on `deck`: the next mix brings it in there, unless they press Play first.
    func noteWaitingPlace(_ deck: DeckID, at seconds: Double) {
        guard !isPlaying(deck) else {
            waitingPlaces[deck] = nil
            return
        }
        let now = CACurrentMediaTime()
        if waitingPlace(deck) != nil {
            waitingPlaces[deck]?.place.move(to: seconds, now: now)
        } else {
            waitingPlaces[deck] = (deckLoadGeneration[deck] ?? 0, WaitingPlace(seconds, now: now))
        }
    }

    private func waitingPlace(_ deck: DeckID) -> WaitingPlace? {
        guard !isPlaying(deck), let noted = waitingPlaces[deck], noted.generation == deckLoadGeneration[deck] ?? 0 else { return nil }
        return noted.place
    }

    /// `AutopilotDeckHost`: where the next mix starts the song that waits on `deck`.
    public func chosenStart(_ deck: DeckID) -> Double? {
        waitingPlace(deck)?.start(now: CACurrentMediaTime(), grid: StageDeckReader(viewModel: self, stage: waveformStage).grid(deck),
                                  duration: knownDuration(deck))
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
