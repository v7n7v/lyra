import Foundation

// B4: helpers shared by the transition advisor and the Autopilot's use of advice.

extension TransitionAdvice {
    /// A vinyl brake needs a local outgoing deck: a stream can't be braked (spinbacks on streams are already
    /// disallowed), so an echo freeze takes its place. Everything else is unchanged.
    public func substitutingUnavailableMoments(outgoingIsLocal: Bool) -> TransitionAdvice {
        guard moment == .brakeCut, !outgoingIsLocal else { return self }
        var copy = self
        copy.moment = .echoFreeze
        return copy
    }
}
