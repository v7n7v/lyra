import Foundation
import Combine
import LyraCore
import LyraDSP

/// What is open on the console. A store of its own: opening a drawer redraws only the views that watch it.
@MainActor
public final class ConsoleModel: ObservableObject {
    /// The decks whose "Effects and sounds" drawer is open.
    @Published public internal(set) var openDrawers: Set<DeckID> = []
    /// The mixer's "Bass and treble" drawer is open.
    @Published public internal(set) var isToneOpen = false

    public init() {}
}

extension StudioViewModel {
    // MARK: The drawers

    /// Opens or closes a deck's "Effects and sounds" drawer. The choice is kept for the next launch unless `remember` is
    /// false (a lesson opens a drawer only for as long as it needs it).
    func setDeckDrawer(_ deck: DeckID, open: Bool, remember: Bool = true) {
        if open { console.openDrawers.insert(deck) } else { console.openDrawers.remove(deck) }
        guard remember else { return }
        let decks = DeckID.allCases.filter(console.openDrawers.contains)
        if settings.openDeckDrawers != decks { updateSettings { $0.openDeckDrawers = decks } }
    }

    /// Opens or closes the mixer's "Bass and treble" drawer, kept in the same way.
    func setToneDrawer(open: Bool, remember: Bool = true) {
        console.isToneOpen = open
        if remember, settings.isToneDrawerOpen != open { updateSettings { $0.isToneDrawerOpen = open } }
    }

    // MARK: The tone knobs

    /// The decks on which a tone knob, a cut or the filter is not at rest. While a mix runs the knobs belong to it.
    var decksWithChangedTone: [DeckID] {
        guard !isAutoTransitioning else { return [] }
        return DeckID.allCases.filter { deck in
            let p = deckState(deck).params
            return p.killLow || p.killMid || p.killHigh || abs(p.eqLow - 1) > 0.02 || abs(p.eqMid - 1) > 0.02
                || abs(p.eqHigh - 1) > 0.02 || abs(p.filter) > 0.02
        }
    }

    /// Puts a deck's tone knobs and its filter back to rest.
    func resetTone(_ deck: DeckID) {
        updateDeckParams(deck) { p in
            p.eqLow = 1; p.eqMid = 1; p.eqHigh = 1; p.filter = 0
            p.killLow = false; p.killMid = false; p.killHigh = false
        }
    }

    // MARK: Loading a song

    /// A song the user puts on `deck` (the A and B keys, a drop, a double-click) starts at once or waits for Play
    /// (`SongRowKeyRules`). When it starts and nothing else plays, a crossfader that is all the way on the other deck
    /// comes back to the middle: the song must be heard.
    func startsWhenLoaded(on deck: DeckID) -> Bool {
        guard wouldStart(on: deck) else { return false }
        if !deckState(deck == .a ? .b : .a).isPlaying, crossfaderGain(for: deck) < 0.08 {
            updateMasterParams { $0.crossfader = 0 }
        }
        return true
    }

    /// Whether a song put on `deck` now would start at once (for the explanation of its key).
    func wouldStart(on deck: DeckID) -> Bool {
        SongRowKeyRules.startsAtOnce(targetIsPlaying: deckState(deck).isPlaying,
                                     otherIsPlaying: deckState(deck == .a ? .b : .a).isPlaying,
                                     waitsForPlay: settings.songsWaitForPlay, alwaysStarts: settings.autoPlayOnLoad)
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
