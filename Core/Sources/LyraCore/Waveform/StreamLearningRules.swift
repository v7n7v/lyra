import Foundation

// Overhaul ownership: E3 (wave 1). The pure rules that decide where the columns a stream's tap measured belong on
// the song's timeline. The view model applies them on every telemetry tick; they live here so they are tested.

public enum StreamLearningRules {
    /// A drain after a gap longer than this holds audio from before a pause or a stall: it is dropped.
    public static let staleGapSeconds: Double = 0.75
    /// A song is learned at any tempo a deck plays it (`ColumnCursor` stretches what was heard). Further than this from
    /// 1 its bass would be drawn as mids or the other way round: nothing is learned.
    public static let maximumRateError: Double = 0.5
    /// True when `rate` is close enough to 1 to learn at (a hair of slack for floating point).
    public static func rateIsLearnable(_ rate: Double) -> Bool {
        rate.isFinite && abs(rate - 1) <= maximumRateError + 1e-9
    }
    /// Seconds between publishing the learning waveform to the deck state (the lane redraws the changed tiles on
    /// each). 0.5 s: the learner keeps its mip levels up to date incrementally, so a publish costs only the columns
    /// heard since the last one (`WaveformStreamLearner`), live and during a 2x pre-scan alike.
    public static let publishIntervalSeconds: Double = 0.5
    /// Seconds between refreshing the 360-slice summary (`DeckUIState.learnedWaveform`, the old overview). It reads
    /// the whole song, so it keeps the old 2.5 s cadence.
    public static let summaryIntervalSeconds: Double = 2.5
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
        /// How many song columns the kept columns cover. Equal to `keepNewest` at rate 1; at another rate each tap
        /// column covers `rate` song columns, so the batch is stretched (or squeezed) to this length with
        /// `StreamLearningRules.resample` and consecutive batches meet exactly.
        public var spanColumns: Int

        public init(keepNewest: Int, startSeconds: Double, spanColumns: Int? = nil) {
            self.keepNewest = keepNewest
            self.startSeconds = startSeconds
            self.spanColumns = spanColumns ?? keepNewest
        }
    }

    /// `columns` stretched or squeezed (nearest column) to exactly `count` columns, so a batch measured at a playback
    /// rate other than 1 fills its stretch of the song with no silent column in between.
    public static func resample(_ columns: [WaveformColumn], to count: Int) -> [WaveformColumn] {
        guard count > 0, !columns.isEmpty else { return [] }
        if count == columns.count { return columns }
        let n = columns.count
        return (0..<count).map { columns[min(n - 1, $0 * n / count)] }
    }

    /// Decides what to do with `pending` columns drained `secondsSinceLastDrain` after the previous drain
    /// (nil for the first drain of a track), while the playhead is at `playhead` and the stream plays at `rate`.
    /// Returns nil when the batch must be dropped. The kept columns end at the playhead.
    public static func place(pending: Int, secondsSinceLastDrain: Double?, playhead: Double, rate: Double) -> Placement? {
        guard pending > 0, playhead.isFinite, playhead >= 0, rate.isFinite else { return nil }
        guard let gap = secondsSinceLastDrain, gap.isFinite, gap >= 0, gap <= staleGapSeconds else { return nil }
        guard rateIsLearnable(rate) else { return nil }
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
    /// The cursor is a position in song columns (fractional): the song column the next drained column belongs to.
    /// It anchors to the playhead on the first batch after a begin, a pause, a stale gap or a jump, and otherwise
    /// moves forward by what the batch covers of the song: each tap column is 1/150 s of audio that was played at
    /// `rate`, so it covers `rate` song columns. A steady rate never drifts against the playhead; only a real jump
    /// re-anchors.
    public struct ColumnCursor: Equatable, Sendable {
        /// Song column position (fractional) of the next column to place (nil: anchor to the playhead on the next batch).
        public private(set) var next: Double?

        public init() {}

        /// Forget the position (a new track, a pause, a seek).
        public mutating func reset() { next = nil }

        /// Decides where `pending` freshly drained columns go. Returns nil when the batch must be dropped.
        public mutating func place(pending: Int, secondsSinceLastDrain: Double?, playhead: Double, rate: Double) -> Placement? {
            guard rate.isFinite, StreamLearningRules.rateIsLearnable(rate) else { next = nil; return nil }
            guard let gap = secondsSinceLastDrain, gap.isFinite, gap >= 0, gap <= StreamLearningRules.staleGapSeconds else {
                next = nil
                return nil
            }
            guard pending > 0, playhead.isFinite, playhead >= 0 else { return nil }
            let columnsPerSecond = WaveformData.columnsPerSecond
            let playheadColumn = playhead * columnsPerSecond
            if let cursor = next {
                let end = cursor + Double(pending) * rate
                if abs(end - playheadColumn) > Double(StreamLearningRules.reanchorToleranceColumns) {
                    next = nil
                    return nil
                }
                next = end
                // Whole columns, so one batch ends exactly where the next begins (never a silent column between).
                let first = cursor.rounded(), last = end.rounded()
                return Placement(keepNewest: pending, startSeconds: first / columnsPerSecond, spanColumns: Int(last - first))
            }
            let keep = min(pending, Int(gap * columnsPerSecond) + 4)
            guard keep > 0 else { return nil }
            let span = max(1, Int((Double(keep) * rate).rounded()))
            let end = playheadColumn.rounded()
            let start = max(0, end - Double(span))
            next = start + Double(span)
            return Placement(keepNewest: keep, startSeconds: start / columnsPerSecond, spanColumns: span)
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

    /// True when the 360-slice summary is due (never refreshed: yes).
    public static func summaryIsDue(secondsSinceLastSummary: Double?) -> Bool {
        guard let s = secondsSinceLastSummary, s.isFinite else { return true }
        return s >= summaryIntervalSeconds
    }
}
