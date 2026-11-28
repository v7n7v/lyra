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

    /// A batch that would end further than this many columns (0.13 s) from the playhead means the playhead jumped
    /// (a seek, a stall, a page that lost count): the batch holds audio from before the jump and is dropped, and the
    /// cursor anchors to the playhead on the next batch.
    public static let reanchorToleranceColumns: Int = 20

    /// Lays drained batches end to end. The capture worker makes columns on its own clock, so a batch's length does
    /// not follow how far the playhead moved; placing each batch against the playhead would overlap or leave holes.
    /// The cursor is the song column the next drained column belongs to: it anchors to the playhead on the first
    /// batch after a begin, a pause, a stale gap or a jump, and otherwise just follows the columns.
    public struct ColumnCursor: Equatable, Sendable {
        /// Song column index of the next column to place (nil: anchor to the playhead on the next batch).
        public private(set) var next: Int?

        public init() {}

        /// Forget the position (a new track, a pause, a seek).
        public mutating func reset() { next = nil }

        /// Decides where `pending` freshly drained columns go. Returns nil when the batch must be dropped.
        public mutating func place(pending: Int, secondsSinceLastDrain: Double?, playhead: Double, rate: Double) -> Placement? {
            guard rate.isFinite, abs(rate - 1) <= StreamLearningRules.maximumRateError else { next = nil; return nil }
            guard let gap = secondsSinceLastDrain, gap.isFinite, gap >= 0, gap <= StreamLearningRules.staleGapSeconds else {
                next = nil
                return nil
            }
            guard pending > 0, playhead.isFinite, playhead >= 0 else { return nil }
            let columnsPerSecond = WaveformData.columnsPerSecond
            let playheadColumn = playhead * columnsPerSecond
            if let cursor = next {
                if abs(Double(cursor + pending) - playheadColumn) > Double(StreamLearningRules.reanchorToleranceColumns) {
                    next = nil
                    return nil
                }
                next = cursor + pending
                return Placement(keepNewest: pending, startSeconds: Double(cursor) / columnsPerSecond)
            }
            let keep = min(pending, Int(gap * columnsPerSecond) + 4)
            guard keep > 0 else { return nil }
            let start = max(0, Int(playheadColumn.rounded()) - keep)
            next = start + keep
            return Placement(keepNewest: keep, startSeconds: Double(start) / columnsPerSecond)
        }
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
