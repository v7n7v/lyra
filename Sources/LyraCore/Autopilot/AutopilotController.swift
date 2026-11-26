import Foundation
import Combine

// OWNER: Phase B / B3. Public API frozen by the orchestrator; implementation is a stub.

/// Plays the queue unattended: prepares the next track, plans and arms beat-matched,
/// phrase-aligned transitions, and recovers musically when something fails.
@MainActor
public final class AutopilotController: ObservableObject {
    @Published public private(set) var phase: AutopilotPhase = .off
    @Published public var settings: AutopilotSettings
    /// Human-readable summary of the planned or running transition,
    /// e.g. "32-beat EQ blend · 8A → 9A · 124 → 126 BPM".
    @Published public private(set) var planSummary: String?
    /// The item the autopilot will play next.
    @Published public private(set) var nextItem: QueueItem?

    public weak var host: AutopilotDeckHost?
    public weak var analysis: AutopilotAnalysisProviding?
    public let queue: QueueModel

    public init(queue: QueueModel, settings: AutopilotSettings = AutopilotSettings()) {
        self.queue = queue
        self.settings = settings
    }

    public var isEnabled: Bool { phase != .off }

    /// Turns autopilot on (starts playing the queue if nothing is playing).
    public func start() {}
    /// Turns autopilot off; a running transition is cancelled cleanly (values held, no jump).
    public func stop() {}
    /// Starts the next transition as soon as musically possible (next phrase, shortened).
    public func skipToNext() {}
    /// Advances the state machine. Driven by the controller's own ~10 Hz timer while
    /// enabled; exposed so tests can step it deterministically.
    public func tick() {}
}
