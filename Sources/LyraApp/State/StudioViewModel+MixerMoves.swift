import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U1 (wave 2). The moves row's target deck (plan §4 Mixer: "Moves aim at the deck you last
// touched; clicking the letter flips it").
// FROZEN (called by U3 deck views, U5 folded deck line, U1 mixer): `MovesTargetModel`, `noteDeckTouched(_:kind:)`,
// `movesTargetDeck`, `flipMovesTarget()`. Scaffold placeholder: touches are recorded, the target follows
// `MovesTargetRules`; today's mixer still keeps its own A/B key, so nothing changes until U1 switches over.

/// Last-touched deck bookkeeping (U1 adds members here, never in StudioViewModel.swift).
@MainActor
public final class MovesTargetModel: ObservableObject {
    @Published public internal(set) var lastTouched: DeckID?
    /// A deck picked by clicking the target letter (cleared by the next touch).
    @Published public internal(set) var explicit: DeckID?

    public init() {}
}

extension StudioViewModel {
    /// A deck's control was used (transport, tempo, cue, effect, its mixer channel, a load).
    public func noteDeckTouched(_ deck: DeckID, kind: DeckTouchKind) {
        movesTarget.explicit = nil
        if movesTarget.lastTouched != deck { movesTarget.lastTouched = deck }
    }

    /// The deck Drop / Echo / Brake hit.
    public var movesTargetDeck: DeckID {
        MovesTargetRules.target(explicit: movesTarget.explicit, lastTouched: movesTarget.lastTouched,
                                crossfader: masterParams.crossfader)
    }

    /// Clicking the target letter flips it.
    public func flipMovesTarget() {
        movesTarget.explicit = movesTargetDeck == .a ? .b : .a
    }
}
