import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U1 (wave 2). The moves row's target deck (plan §4 Mixer: "Moves aim at the deck you last
// touched; clicking the letter flips it") and what the mixer's AI DJ key shows.
// FROZEN (called by U3 deck views, U5 folded deck line, U1 mixer): `MovesTargetModel`, `noteDeckTouched(_:kind:)`,
// `movesTargetDeck`, `flipMovesTarget()`.
//
// The rules live in `MovesTargetState` (LyraCore, tested). The store is a separate `ObservableObject`: a view that
// shows the target observes `movesTarget` itself (the mixer's moves row does), so a knob turn elsewhere never
// redraws more than that row, and then only when the target really changes.

/// Last-touched deck bookkeeping (U1 adds members here, never in StudioViewModel.swift).
@MainActor
public final class MovesTargetModel: ObservableObject {
    @Published public internal(set) var lastTouched: DeckID?
    /// A deck picked by clicking the target letter (cleared by the next touch).
    @Published public internal(set) var explicit: DeckID?

    public init() {}

    /// The two fields as the pure value the rules work on.
    var state: MovesTargetState { MovesTargetState(lastTouched: lastTouched, explicit: explicit) }

    /// Stores `new`, publishing only the fields that changed.
    func apply(_ new: MovesTargetState) {
        if explicit != new.explicit { explicit = new.explicit }
        if lastTouched != new.lastTouched { lastTouched = new.lastTouched }
    }
}

extension StudioViewModel {
    /// A deck's control was used (transport, tempo, cue, effect, its mixer channel, a load). A knob turn reports many
    /// touches: only a change of the target publishes anything.
    public func noteDeckTouched(_ deck: DeckID, kind: DeckTouchKind) {
        var state = movesTarget.state
        guard state.touch(deck) else { return }
        movesTarget.apply(state)
    }

    /// The deck Drop / Echo / Brake hit.
    public var movesTargetDeck: DeckID {
        movesTarget.state.target(crossfader: masterParams.crossfader)
    }

    /// Clicking the target letter flips it.
    public func flipMovesTarget() {
        var state = movesTarget.state
        state.flip(crossfader: masterParams.crossfader)
        movesTarget.apply(state)
    }

    // MARK: The mixer's AI DJ key

    /// What the mixer's AI DJ key shows: the shared status (the same one the header key reads), explained by the stored
    /// setup while the AI DJ is off. Views that show it observe `aiDJMerge` (the status store) next to the view model.
    var mixerAIDJKeyDisplay: AIDJKeyDisplay {
        let status: AIDJKeyStatus
        if let preview = autopilotReadoutPreview {
            // The development preview (LYRA_AUTOPILOT_PREVIEW) fills the key like a running AI DJ.
            status = AIDJKeyStatus.make(isOn: preview.enabled, phase: preview.phase, providerAnswers: true,
                                        session: .playing, genre: nil, planSummary: preview.summary)
        } else if aiDJMerge.keyStatus.isOn == isAIDJOn {
            status = aiDJMerge.keyStatus
        } else {
            // The 2 Hz refresh has not caught up with an on / off made by another route (the menu, ⇧⌘A): ask directly.
            status = aiDJKeyStatus
        }
        return AIDJKeyDisplay.make(status: status, setup: aiDJSetup, mixNowReady: mixNowAvailable)
    }
}
