import Foundation

// Overhaul ownership: U1 (wave 2). The moves row (Drop / Echo / Brake) aims at the deck you last touched (plan §4
// Mixer: "Moves aim at the deck you last touched; the label shows it in that deck's color, and clicking the letter
// flips it"). FROZEN signature: `MovesTargetRules.target(explicit:lastTouched:crossfader:)`.

public enum MovesTargetRules {
    /// The deck the moves row hits: a deck picked by clicking the letter, else the deck last touched, else the
    /// side the crossfader favours (A at the centre), which is today's default.
    public static func target(explicit: DeckID?, lastTouched: DeckID?, crossfader: Float) -> DeckID {
        explicit ?? lastTouched ?? side(forCrossfader: crossfader)
    }

    /// The side a crossfader position favours; the exact centre (and anything that is not a number) is A.
    public static func side(forCrossfader crossfader: Float) -> DeckID {
        crossfader.isFinite && crossfader > 0 ? .b : .a
    }

    /// The other deck (what clicking the letter picks).
    public static func other(than deck: DeckID) -> DeckID {
        deck == .a ? .b : .a
    }
}

/// The bookkeeping behind the moves target, as a value so the rules can be tested without a view model.
///
/// - A touch of any deck control makes that deck the target and clears a letter click (the next touch wins).
/// - Clicking the letter pins the other deck until the next touch.
public struct MovesTargetState: Equatable, Sendable {
    public var lastTouched: DeckID?
    /// A deck picked by clicking the letter.
    public var explicit: DeckID?

    public init(lastTouched: DeckID? = nil, explicit: DeckID? = nil) {
        self.lastTouched = lastTouched
        self.explicit = explicit
    }

    /// The deck the moves hit right now.
    public func target(crossfader: Float) -> DeckID {
        MovesTargetRules.target(explicit: explicit, lastTouched: lastTouched, crossfader: crossfader)
    }

    /// A control of `deck` was used. Returns true when the state changed (so a store only publishes then: a knob
    /// turn reports hundreds of touches that change nothing).
    @discardableResult
    public mutating func touch(_ deck: DeckID) -> Bool {
        guard explicit != nil || lastTouched != deck else { return false }
        explicit = nil
        lastTouched = deck
        return true
    }

    /// The letter was clicked: the other deck becomes the target.
    public mutating func flip(crossfader: Float) {
        explicit = MovesTargetRules.other(than: target(crossfader: crossfader))
    }
}
