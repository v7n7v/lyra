import Foundation

// Learn Lyra: the pure maths behind "Show me" glides (a fader, knob or crossfader moved smoothly by the
// tutorial). The app applies the values on the main actor through the normal live-parameter paths; this
// file only decides WHICH values, so it is easy to test and never touches audio.

public enum TutorialGlide {
    /// Parameter updates per second sent to the engine during a glide.
    public static let rate: Double = 30
    /// Hard cap on one glide's duration, so a bad script value can't hold the console for minutes.
    public static let maxSeconds: Double = 60
    /// The on-screen controls are redrawn on every this-many-th step (and the last one): the engine hears
    /// every step, but the SwiftUI side is refreshed at about 15 Hz so a demo stays cheap.
    public static let publishStride = 2

    /// The values to send, in order, and the time between them.
    public struct Plan: Equatable, Sendable {
        /// Ease-in-out samples after the starting value. The last one is exactly the (clamped) target.
        public var values: [Double]
        /// Seconds between two values (0 when there is only one value).
        public var interval: Double

        /// Whether step `index` should also refresh the on-screen controls.
        public func publishes(step index: Int) -> Bool {
            index == values.count - 1 || index % TutorialGlide.publishStride == TutorialGlide.publishStride - 1
        }
    }

    /// Smoothstep ease-in-out: 0 at 0, 1 at 1, flat at both ends, monotonic in between.
    public static func ease(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x * x * (3 - 2 * x)
    }

    /// Plans a glide from `from` to `to` over `seconds`.
    ///
    /// - A zero, negative or non-finite duration gives one value: the target, sent at once.
    /// - Otherwise there are `max(2, round(seconds * hz))` values, eased, and the last one is exactly `to`.
    /// - `clamp` limits every value (the target included) to the control's range.
    /// - A non-finite `from` or `to` gives no values (nothing to do).
    public static func plan(from: Double, to: Double, seconds: Double, hz: Double = rate,
                            clamp: ClosedRange<Double>? = nil) -> Plan {
        guard from.isFinite, to.isFinite else { return Plan(values: [], interval: 0) }
        func limited(_ v: Double) -> Double { clamp.map { min($0.upperBound, max($0.lowerBound, v)) } ?? v }
        let start = limited(from)
        let end = limited(to)

        guard seconds.isFinite, seconds > 0 else { return Plan(values: [end], interval: 0) }
        let duration = min(seconds, maxSeconds)
        let frequency = hz.isFinite && hz > 0 ? hz : rate
        let count = max(2, Int((duration * frequency).rounded()))

        var values: [Double] = []
        values.reserveCapacity(count)
        for i in 1..<count {
            let t = Double(i) / Double(count)
            values.append(limited(start + (end - start) * ease(t)))
        }
        values.append(end)
        return Plan(values: values, interval: duration / Double(count))
    }

    /// Convenience: just the values.
    public static func values(from: Double, to: Double, seconds: Double, hz: Double = rate,
                              clamp: ClosedRange<Double>? = nil) -> [Double] {
        plan(from: from, to: to, seconds: seconds, hz: hz, clamp: clamp).values
    }
}
