import Foundation
import LyraCore
import LyraDSP

// Overhaul ownership: U3 (wave 2). The view-model side of the decluttered deck (plan §4 Decks): the BPM
// long-press tempo-fix menu and the one effect key.
// FROZEN: `setTempoFix(_:on:)`, `tempoFixChoice(for:)`.

extension StudioViewModel {
    /// The BPM long-press menu choice (÷2 / normal / ×2), forwarding to today's tempo correction.
    public func setTempoFix(_ choice: DeckTempoFixChoice, on deck: DeckID) {
        setTempoMultiplier(deck, choice.multiplier)
        noteDeckTouched(deck, kind: .tempo)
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

    /// The four favourite effect slots (always exactly four).
    var deckEffectSlots: [DeckFXMode] {
        DeckEffectBank.normalizedSlots(settings.favoriteFXSlots)
    }

    /// Picks `mode` from the effect menu. With a `slot`, the effect is also stored in that slot (the old
    /// "assign from the 20 FX grid") and selected on the deck.
    public func chooseDeckEffect(_ deck: DeckID, mode: DeckFXMode, assigningToSlot slot: Int?) {
        if let slot {
            let index = DeckEffectBank.clampedSlot(slot)
            setFXSlot(index: index, mode: mode)
            selectFXSlot(deck: deck, slotIndex: index)
        } else {
            updateDeckParams(deck) { $0.fxMode = mode }
        }
        noteDeckTouched(deck, kind: .effect)
    }

    /// Presses one of the four slots: selects its effect; pressing the current effect again switches FX on.
    public func pressDeckEffectSlot(_ deck: DeckID, slot: Int) {
        let slots = deckEffectSlots
        let index = DeckEffectBank.clampedSlot(slot)
        let mode = slots[index]
        if deckState(deck).params.fxMode != mode {
            selectFXSlot(deck: deck, slotIndex: index)
        } else if !deckState(deck).params.fxEnabled {
            updateDeckParams(deck) { $0.fxEnabled = true }
        }
        noteDeckTouched(deck, kind: .effect)
    }

    /// The beat length of the deck's effect.
    public func setDeckBeatFraction(_ deck: DeckID, _ fraction: Double) {
        updateDeckParams(deck) { $0.fxBeatFraction = fraction }
        noteDeckTouched(deck, kind: .effect)
    }

    /// The effect key's main area: effect on / off.
    public func toggleDeckEffect(_ deck: DeckID) {
        updateDeckParams(deck) { $0.fxEnabled.toggle() }
        noteDeckTouched(deck, kind: .effect)
    }
}
