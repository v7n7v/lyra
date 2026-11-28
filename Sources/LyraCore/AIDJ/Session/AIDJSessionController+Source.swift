import Foundation

// Overhaul ownership: E1 (wave 1). Scaffold placeholder for the session's source modes (plan §3 "Engine changes").
// FROZEN signatures: `source`, `start(source:)`. E1 implements `.yourQueue` (the session adds nothing while the
// queue or a loaded song has something to play, then continues) and may move this into the controller.

extension AIDJSessionController {
    /// The running session's source (nil while off). Placeholder: a running set is always `.pickForMe`.
    public var source: AIDJSource? {
        guard isActive, let request else { return nil }
        return .pickForMe(request)
    }

    /// Starts the session from a source. Placeholder: `.pickForMe` starts today's set; `.yourQueue` does nothing
    /// yet (today the Autopilot alone mixes the queue).
    public func start(source: AIDJSource) {
        switch source {
        case .pickForMe(let request): start(request)
        case .yourQueue: break
        }
    }
}
