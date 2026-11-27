import Foundation
import LyraCore

// M3: one automatic mixer. The old manual Smart Auto-Mix is retired: "Mix now" is Autopilot's. With Autopilot on
// it starts the next transition as soon as it is musically possible; with Autopilot off it runs ONE planned
// transition (the Autopilot engine: selected style, beat-matching when possible, no overlap for exclusive
// services, loudness trim) from the playing deck into the track loaded on the other deck, then everything
// returns to off. The Lite console (M2) calls `mixNow()` and reads `mixNowAvailable`; keep those signatures.

extension StudioViewModel {
    /// Mix to the next track now: with Autopilot on, skip to the next transition; with it off, run one
    /// planned transition into the track loaded on the idle deck.
    public func mixNow() {
        if autopilotIsEnabled {
            skipAutopilot()
            reportTutorial(.mixNowStarted)
            return
        }
        guard !isAutoTransitioning else { return }
        let controller = autopilot
        controller.host = self
        controller.analysis = analysisService
        let started = controller.mixLoadedNow { [weak self] outcome in
            guard let self else { return }
            self.isAutoTransitioning = false
            switch outcome {
            case .completed:
                self.statusMessage = "Mix now complete"
            case .failed(let reason):
                self.statusMessage = "Mix now stopped: \(reason)"
            case .cancelled:
                self.statusMessage = "Mix now cancelled"
            }
        }
        if started {
            isAutoTransitioning = true
            statusMessage = "Mix now: planning the transition"
            reportTutorial(.mixNowStarted)
        } else {
            statusMessage = "Mix now needs one deck playing and a track loaded on the other"
        }
    }

    /// Kept for the keyboard shortcut and the app menu: the old Smart Auto-Mix is now "Mix now".
    public func triggerSmartAutoTransition() {
        mixNow()
    }

    /// Whether "Mix now" can do something right now (drives the button's enabled state): Autopilot is on,
    /// or one deck is playing with a track loaded on the other and no Mix now is already running.
    public var mixNowAvailable: Bool {
        if autopilotIsEnabled { return true }
        if isAutoTransitioning { return false }
        return autopilot.canMixLoadedNow
    }
}
