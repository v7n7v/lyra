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
    }

    /// The choice the menu shows as selected.
    public func tempoFixChoice(for deck: DeckID) -> DeckTempoFixChoice {
        let m = tempoMultiplier(for: deck)
        if m < 0.75 { return .half }
        if m > 1.5 { return .double }
        return .normal
    }
}
