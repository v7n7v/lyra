import Foundation
import LyraCore

// M3: one automatic mixer. The old manual Smart Auto-Mix becomes Autopilot's "Mix now".
// SCAFFOLD (orchestrator-owned signatures): the M3/M4 builder implements the bodies. The Lite console
// (M2) calls `mixNow()` and reads `mixNowAvailable`; keep those signatures.

extension StudioViewModel {
    /// Mix to the next track now: with Autopilot on, skip to the next transition; with it off, run one
    /// planned transition into the track loaded on the idle deck.
    public func mixNow() {
        if autopilotIsEnabled {
            skipAutopilot()
        } else {
            triggerSmartAutoTransition()
        }
    }

    /// Whether "Mix now" can do something right now (drives the button's enabled state).
    public var mixNowAvailable: Bool {
        if autopilotIsEnabled { return true }
        return !isAutoTransitioning && deckA.track != nil && deckB.track != nil
    }
}
