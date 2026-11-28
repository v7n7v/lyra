import Foundation

// Overhaul ownership: E1 (wave 1). The session's source modes (plan §3 "Engine changes").
// FROZEN signatures: `source`, `start(source:)`. The queue-driven mode and the continuation live in
// AIDJ/Continuation/AIDJSessionController+Continuation.swift.

extension AIDJSessionController {
    /// The running session's source (nil while off). A set that ran its course and keeps going reads `.yourQueue`.
    public var source: AIDJSource? {
        isActive ? activeSource : nil
    }

    /// Starts the session from a source. `.pickForMe` starts today's set; `.yourQueue` mixes what you load and queue
    /// and adds nothing while a loaded song or the queue has something to play (then the continuation keeps going,
    /// or the session stops, as "When the queue ends" says).
    public func start(source: AIDJSource) {
        switch source {
        case .pickForMe(let request): start(request)
        case .yourQueue: startQueueMode()
        }
    }
}
