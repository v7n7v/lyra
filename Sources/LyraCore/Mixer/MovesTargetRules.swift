import Foundation

// Overhaul ownership: U1 (wave 2). Scaffold placeholder for the moves target (plan §4 Mixer: "Moves aim at the
// deck you last touched"). FROZEN signature: `MovesTargetRules.target(explicit:lastTouched:crossfader:)`.

public enum MovesTargetRules {
    /// The deck the moves row hits: a deck picked by clicking the letter, else the deck last touched, else the
    /// side the crossfader favours (A at the centre), which is today's default.
    public static func target(explicit: DeckID?, lastTouched: DeckID?, crossfader: Float) -> DeckID {
        explicit ?? lastTouched ?? (crossfader <= 0 ? .a : .b)
    }
}
