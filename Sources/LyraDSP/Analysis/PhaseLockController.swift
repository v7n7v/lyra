import Foundation

/// Pure PI controller that nudges an incoming deck's playback rate so its beat
/// phase lines up with the outgoing deck's.
///
/// Output is a *rate multiplier* for the incoming deck:
///
///     rate = slewedTempoRate * (1 + trim)
///
/// - `slewedTempoRate` chases `outgoingBPM / incomingBPM` (the rate that makes
///   the two tempi equal) at no more than `maxTempoSlewPerSecond`, so a tempo
///   change or a re-estimated BPM never steps the rate.
/// - `trim` is the PI phase correction, clamped to `±maxTrim` (±0.6 %), with a
///   `deadbandSeconds` (3 ms) dead zone that is subtracted from the error (so
///   the output stays continuous at the edge) and conditional-integration
///   anti-windup (the integrator freezes while the trim is saturated and the
///   error still pushes the same way). Inside the dead zone the integrator holds
///   its value, so a learned residual tempo error keeps being cancelled.
///
/// Sign convention: a positive phase error means the incoming deck is *ahead*
/// of the outgoing deck, so the trim goes negative to slow it down.
///
/// Phases are fractional beats, either absolute beat positions or fractions in
/// `[0, 1)`; only their difference, wrapped to ±0.5 beat, is used. The error in
/// seconds is measured against the outgoing deck's beat period.
public struct PhaseLockController: Sendable, Equatable {

    public struct Configuration: Sendable, Equatable {
        /// Maximum phase trim (ratio), 0.006 = ±0.6 %.
        public var maxTrim: Double = 0.006
        /// Phase errors smaller than this (seconds) are treated as zero.
        public var deadbandSeconds: Double = 0.003
        /// Proportional gain: trim per second of phase error (1/s).
        public var kp: Double = 1.0
        /// Integral gain: trim per second-of-error integrated over time (1/s^2).
        public var ki: Double = 0.12
        /// Time constant (seconds) of the low-pass on the measured phase error. It keeps beat-tracker jitter
        /// (a few ms on a live stream) from turning into audible rate chatter. 0 disables it.
        public var errorSmoothingSeconds: Double = 0.25
        /// Largest change of the tempo-matching rate per second (ratio/s).
        public var maxTempoSlewPerSecond: Double = 0.02
        /// Largest rate the tempo term may request (ratio), a sanity clamp.
        public var maxTempoRatio: Double = 1.25

        public init() {}
    }

    public var configuration: Configuration

    /// Current slewed tempo-matching rate (the multiplier before the phase trim).
    public private(set) var tempoRate: Double
    /// Current PI trim (ratio).
    public private(set) var trim: Double = 0
    /// Integral state (seconds of error * seconds), exposed for tests and diagnostics.
    public private(set) var integral: Double = 0
    /// The last measured (unsmoothed) phase error in seconds (positive = incoming ahead).
    public private(set) var phaseErrorSeconds: Double = 0
    /// The low-passed error the PI acts on.
    public private(set) var filteredErrorSeconds: Double = 0
    private var hasMeasurement = false
    /// The last rate returned by `update`.
    public private(set) var rate: Double

    /// - Parameter initialRate: the incoming deck's current rate, so the tempo term starts there and slews.
    public init(configuration: Configuration = Configuration(), initialRate: Double = 1.0) {
        self.configuration = configuration
        let start = initialRate.isFinite && initialRate > 0 ? initialRate : 1
        self.tempoRate = start
        self.rate = start
    }

    /// Clears the integrator and trim and restarts the tempo term at `initialRate`.
    public mutating func reset(initialRate: Double = 1.0) {
        let start = initialRate.isFinite && initialRate > 0 ? initialRate : 1
        tempoRate = start
        rate = start
        trim = 0
        integral = 0
        phaseErrorSeconds = 0
        filteredErrorSeconds = 0
        hasMeasurement = false
    }

    /// Wraps a phase difference in beats to `[-0.5, 0.5)`.
    @inline(__always)
    public static func wrappedBeatError(_ difference: Double) -> Double {
        guard difference.isFinite else { return 0 }
        return difference - (difference + 0.5).rounded(.down)
    }

    /// Advances the controller by `dt` seconds and returns the incoming rate multiplier.
    ///
    /// Invalid inputs (non-finite phase, non-positive BPM or `dt`) hold the
    /// previous rate rather than injecting a glitch.
    @discardableResult
    public mutating func update(
        outgoingPhase: Double,
        incomingPhase: Double,
        outgoingBPM: Double,
        incomingBPM: Double,
        dt: Double
    ) -> Double {
        guard dt > 0, dt.isFinite, outgoingBPM > 0, incomingBPM > 0,
              outgoingBPM.isFinite, incomingBPM.isFinite,
              outgoingPhase.isFinite, incomingPhase.isFinite else {
            return rate
        }
        let config = configuration

        // Tempo term: slew toward the rate that equalises the two tempi.
        let target = Swift.min(config.maxTempoRatio, Swift.max(1 / config.maxTempoRatio, outgoingBPM / incomingBPM))
        let maxStep = config.maxTempoSlewPerSecond * dt
        tempoRate += Swift.min(maxStep, Swift.max(-maxStep, target - tempoRate))

        // Phase error in seconds of the outgoing beat period (positive = incoming ahead).
        let beatError = Self.wrappedBeatError(incomingPhase - outgoingPhase)
        let errorSeconds = beatError * 60 / outgoingBPM
        phaseErrorSeconds = errorSeconds
        if !hasMeasurement || config.errorSmoothingSeconds <= 0 {
            filteredErrorSeconds = errorSeconds
            hasMeasurement = true
        } else {
            filteredErrorSeconds += (1 - exp(-dt / config.errorSmoothingSeconds)) * (errorSeconds - filteredErrorSeconds)
        }

        // Dead zone with the band subtracted, so the error (and trim) is continuous across its edge.
        let filtered = filteredErrorSeconds
        let magnitude = abs(filtered)
        let effective = magnitude > config.deadbandSeconds
            ? (magnitude - config.deadbandSeconds) * (filtered < 0 ? -1 : 1)
            : 0

        // PI on the dead-zoned error; positive error needs a negative (slower) trim.
        let integralLimit = config.ki > 0 ? config.maxTrim / config.ki : 0
        var candidate = integral + effective * dt
        candidate = Swift.min(integralLimit, Swift.max(-integralLimit, candidate))
        let unclamped = -(config.kp * effective + config.ki * candidate)
        let saturated = abs(unclamped) > config.maxTrim
        // Conditional integration: do not wind up while saturated in the error's direction.
        let pushesFurther = (unclamped < 0) == (effective > 0) && effective != 0
        if !(saturated && pushesFurther) {
            integral = candidate
        }
        trim = Swift.min(config.maxTrim, Swift.max(-config.maxTrim, -(config.kp * effective + config.ki * integral)))

        rate = tempoRate * (1 + trim)
        return rate
    }
}
