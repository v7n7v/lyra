import Foundation

// Overhaul E1 (fix 1): what the app does when the AI DJ session ends by a route the app did not start itself
// (the strip's or panel's Stop and Close, a set that failed, a set that ran its course). The AI DJ key and AUTO are
// one switch, so a session must never end with the Autopilot left on and nothing behind it: nothing would continue
// the queue when it ends ("When the queue ends: keep going").
//
// Pure and testable; `StudioViewModel.aiDJSessionDidEnd()` applies the answer.

public enum AIDJSessionEndAction: Equatable, Sendable {
    /// Nothing more to do (the app ended the session itself, or the Autopilot is already off).
    case none
    /// Keep mixing the queue: a set ended (stopped, failed or finished) while the Autopilot stays on, so the
    /// queue-only session takes over and still follows "When the queue ends". What the old Stop promised.
    case restartQueue
    /// Turn the Autopilot off too: the queue-only session was stopped (or the queue ended with "stop"), so the key
    /// and AUTO stay one switch.
    case turnAutopilotOff
}

public enum AIDJSessionEndPolicy {
    /// - Parameters:
    ///   - endedSource: the source of the session that ended (read before the app clears it).
    ///   - failed: the session ended in its failed phase.
    ///   - endedWithTheQueue: the queue-only session ran out with "When the queue ends: stop".
    ///   - appInitiated: the app itself is starting, stopping or restarting the session (the Autopilot's changes it
    ///     causes are its own business).
    ///   - autopilotOn: whether the Autopilot is still on.
    public static func action(endedSource: AIDJSourceKind?, failed: Bool, endedWithTheQueue: Bool,
                              appInitiated: Bool, autopilotOn: Bool) -> AIDJSessionEndAction {
        guard autopilotOn else { return .none }
        if endedWithTheQueue { return .turnAutopilotOff }
        guard !appInitiated else { return .none }
        switch endedSource {
        case .pickForMe?:
            return .restartQueue
        case .yourQueue?:
            // A queue run that was stopped (or failed) has nothing to fall back to.
            return .turnAutopilotOff
        case nil:
            return failed ? .restartQueue : .none
        }
    }
}
