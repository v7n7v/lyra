import Foundation
import LyraCore
import LyraDSP

// The view-model side of the deck card: half or double tempo, how the song's key fits, and the one effect key.

extension StudioViewModel {
    /// The BPM long-press menu choice (÷2 / normal / ×2), forwarding to today's tempo correction.
    public func setTempoFix(_ choice: DeckTempoFixChoice, on deck: DeckID) {
        setTempoMultiplier(deck, choice.multiplier)
    }

    /// The choice the menu shows as selected.
    public func tempoFixChoice(for deck: DeckID) -> DeckTempoFixChoice {
        DeckTempoFixChoice(multiplier: tempoMultiplier(for: deck))
    }

    /// How the deck's key sits against the song that is playing, for the idle deck only (nil on the on-air deck
    /// or when nothing plays). Reads cached analysis, never triggers any.
    func deckKeyVerdict(_ deck: DeckID) -> HarmonicBadge? {
        guard let reference = onAirDeckForKeys, reference != deck, let key = deckAnalysis[deck]?.key else { return nil }
        return HarmonicBadge.compatibility(onAir: deckAnalysis[reference]?.key, candidate: key)
    }

    // MARK: The one effect key

    /// A click on an effect in the menu: you hear it at once. A click on the one you hear switches it off.
    func playDeckEffect(_ deck: DeckID, mode: DeckFXMode) {
        updateDeckParams(deck) { params in
            params.fxEnabled = !(params.fxMode == mode && params.fxEnabled)
            params.fxMode = mode
            Self.makeEffectAudible(&params)
        }
    }

    /// An effect that is switched on at no strength is heard as a broken button: it starts at the usual strength.
    private static func makeEffectAudible(_ params: inout DeckChannelParams) {
        if params.fxEnabled, params.fxWet < 0.05 { params.fxWet = 0.35 }
    }

    /// The effect the touch pad plays.
    func setDeckEffect(_ deck: DeckID, mode: DeckFXMode) {
        updateDeckParams(deck) { $0.fxMode = mode }
    }

    /// The beat length of the deck's effect.
    public func setDeckBeatFraction(_ deck: DeckID, _ fraction: Double) {
        updateDeckParams(deck) { $0.fxBeatFraction = fraction }
    }

    /// The effect key's main area: effect on / off.
    public func toggleDeckEffect(_ deck: DeckID) {
        updateDeckParams(deck) { params in
            params.fxEnabled.toggle()
            Self.makeEffectAudible(&params)
        }
    }
}
