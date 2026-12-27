import Foundation
import Combine
import LyraCore
import LyraDSP

/// What is open on the console. A store of its own: opening a drawer redraws only the views that watch it.
@MainActor
public final class ConsoleModel: ObservableObject {
    /// The decks whose "Pads and effects" drawer is open.
    @Published public internal(set) var openDrawers: Set<DeckID> = []

    public init() {}
}

extension StudioViewModel {
    // MARK: The decks' drawers

    /// Opens or closes a deck's "Pads and effects" drawer. The choice is kept for the next launch unless `remember` is
    /// false (a lesson opens a drawer only for as long as it needs it).
    func setDeckDrawer(_ deck: DeckID, open: Bool, remember: Bool = true) {
        if open { console.openDrawers.insert(deck) } else { console.openDrawers.remove(deck) }
        guard remember else { return }
        let decks = DeckID.allCases.filter(console.openDrawers.contains)
        if settings.openDeckDrawers != decks { updateSettings { $0.openDeckDrawers = decks } }
    }

    // MARK: Loading a song

    /// A song the user puts on `deck` (the A and B keys, a drop, a double-click) starts at once or waits for Play
    /// (`SongRowKeyRules`). When it starts and nothing else plays, a crossfader that is all the way on the other deck
    /// comes back to the middle: the song must be heard.
    func startsWhenLoaded(on deck: DeckID) -> Bool {
        let other: DeckID = deck == .a ? .b : .a
        let otherIsPlaying = deckState(other).isPlaying
        guard SongRowKeyRules.startsAtOnce(targetIsPlaying: deckState(deck).isPlaying, otherIsPlaying: otherIsPlaying,
                                           waitsForPlay: settings.songsWaitForPlay, alwaysStarts: settings.autoPlayOnLoad)
        else { return false }
        if !otherIsPlaying, crossfaderGain(for: deck) < 0.08 {
            updateMasterParams { $0.crossfader = 0 }
        }
        return true
    }

    /// How much of `deck` the crossfader lets through (0…1).
    func crossfaderGain(for deck: DeckID) -> Float {
        let (a, b) = CrossfaderMath.gains(position: masterParams.crossfader, curve: masterParams.crossfaderCurve)
        return deck == .a ? a : b
    }

    /// The deck can be heard: the crossfader and its volume fader let it through.
    func isDeckOnAir(_ deck: DeckID) -> Bool {
        crossfaderGain(for: deck) > 0.08 && deckState(deck).params.channelFader > 0.05
    }
}
