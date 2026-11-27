import Foundation

// Display-side evaluation of a recipe's automation lanes, with the same curve shapes the engine's scheduler
// uses. The app uses it to move the on-screen crossfader and channel faders while a transition runs (the
// engine automates the audio itself and only reports its values when the transition ends).

extension AutomationCurve {
    /// Shape of a ramp at progress `u` (0...1). Mirrors `TransitionMath.shape` in LyraDSP.
    public func shaped(_ u: Float, rising: Bool) -> Float {
        let u = min(1, max(0, u))
        switch self {
        case .step, .linear:
            return u
        case .easeInOut:
            return u * u * (3 - 2 * u)
        case .equalPower:
            return rising ? sinf(u * (.pi / 2)) : 1 - cosf(u * (.pi / 2))
        case .exponential:
            return (expf(3 * u) - 1) / 19.085537
        }
    }
}

extension AutomationLane {
    /// The lane's value at transition `beat`; nil before its first point (the pre-transition value holds).
    /// A point's curve describes the move from the previous point to it; `.step` jumps on the point's beat.
    public func value(atBeat beat: Double) -> Float? {
        guard let first = points.first, beat >= first.beat else { return nil }
        var i = 0
        while i + 1 < points.count, points[i + 1].beat <= beat { i += 1 }
        let p0 = points[i]
        guard i + 1 < points.count else { return p0.value }
        let p1 = points[i + 1]
        guard p1.curve != .step, p1.beat > p0.beat else { return p0.value }
        let u = Float((beat - p0.beat) / (p1.beat - p0.beat))
        return p0.value + (p1.value - p0.value) * p1.curve.shaped(u, rising: p1.value >= p0.value)
    }
}

extension TransitionRecipe {
    /// Value of the first lane automating `target` at transition `beat`; nil when no lane automates it yet.
    public func value(of target: AutomationTarget, atBeat beat: Double) -> Float? {
        lanes.first { $0.target == target }?.value(atBeat: beat)
    }

    /// How far the incoming track has taken over at `beat` (0 = all outgoing, 1 = all incoming), from the
    /// channel-fader and crossfader lanes. nil before the transition does anything. For display only.
    public func incomingShare(atBeat beat: Double) -> Float? {
        let outFader = value(of: .channelFader(.outgoing), atBeat: beat)
        let inFader = value(of: .channelFader(.incoming), atBeat: beat)
        let cross = value(of: .crossfaderToIncoming, atBeat: beat)
        guard outFader != nil || inFader != nil || cross != nil else { return nil }
        // The transition crossfader curve is a sharp cut: both sides are full anywhere strictly inside.
        let c = cross ?? 0
        let outGain = (outFader ?? 1) * (c >= 1 ? 0 : 1)
        let inGain = (inFader ?? 0) * (c <= 0 ? 0 : 1)
        let total = outGain + inGain
        guard total > 0.0001 else { return c }
        return inGain / total
    }
}
