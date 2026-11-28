import Foundation

// Overhaul ownership: E3 (wave 1). The pure rules that decide where the columns a stream's tap measured belong on
// the song's timeline. The view model applies them on every telemetry tick; they live here so they are tested.

public enum StreamLearningRules {
    /// A drain after a gap longer than this holds audio from before a pause or a stall: it is dropped.
    public static let staleGapSeconds: Double = 0.75
    /// Playback rates further than this from 1 would put the columns at the wrong song time: nothing is learned.
    public static let maximumRateError: Double = 0.03
    /// Seconds between publishing the learning waveform to the deck state (the lane redraws on each).
    public static let publishIntervalSeconds: Double = 2.5
    /// The page's last playhead report is moved forward by its age up to this long; after that it is not trusted.
    public static let maximumExtrapolationSeconds: Double = 1.5
    /// A stream must be at least this long before anything is learned (the page reports 0 until it knows).
    public static let minimumDurationSeconds: Double = 5

    /// Where a batch of freshly drained columns goes.
    public struct Placement: Equatable, Sendable {
        /// The newest columns to keep (the batch may hold more than the time since the last drain allows).
        public var keepNewest: Int
        /// Song time of the first kept column.
        public var startSeconds: Double
    }

    /// Decides what to do with `pending` columns drained `secondsSinceLastDrain` after the previous drain
    /// (nil for the first drain of a track), while the playhead is at `playhead` and the stream plays at `rate`.
    /// Returns nil when the batch must be dropped. The kept columns end at the playhead.
    public static func place(pending: Int, secondsSinceLastDrain: Double?, playhead: Double, rate: Double) -> Placement? {
        guard pending > 0, playhead.isFinite, playhead >= 0, rate.isFinite else { return nil }
        guard let gap = secondsSinceLastDrain, gap.isFinite, gap >= 0, gap <= staleGapSeconds else { return nil }
        guard abs(rate - 1) <= maximumRateError else { return nil }
        let keep = min(pending, Int(gap * WaveformData.columnsPerSecond) + 4)
        guard keep > 0 else { return nil }
        return Placement(keepNewest: keep, startSeconds: max(0, playhead - Double(keep) / WaveformData.columnsPerSecond))
    }

    /// The stream's playhead now: the last report (`time`, playing at `rate`) moved forward by `age` seconds.
    /// Falls back to `reported` (the telemetry store's value) when there is no report or it is too old.
    public static func extrapolatedPlayhead(reported: Double, stampTime: Double?, stampRate: Double?, age: Double?) -> Double {
        guard let stampTime, let stampRate, let age, stampTime.isFinite, stampRate.isFinite, age.isFinite,
              age >= 0, age <= maximumExtrapolationSeconds else { return reported }
        return stampTime + age * stampRate
    }

    /// True when the publish interval has passed since the last publish (never published: yes).
    public static func publishIsDue(secondsSinceLastPublish: Double?) -> Bool {
        guard let s = secondsSinceLastPublish, s.isFinite else { return true }
        return s >= publishIntervalSeconds
    }
}
