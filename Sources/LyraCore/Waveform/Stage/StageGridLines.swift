import Foundation

// Overhaul ownership: U4 (wave 2). Where the lane draws its beat, bar and phrase lines and the bar numbers (waveform plan
// §2 Markings), from the track's `BeatGrid` and `PhraseMap`. Pure, so the positions are unit-tested.

public enum StageLineKind: Int, Sendable, Equatable {
    case beat = 0
    case bar = 1
    case phrase = 2
}

/// One line on a lane.
public struct StageLine: Equatable, Sendable {
    /// Song seconds.
    public var time: Double
    public var kind: StageLineKind
    /// The grid's beat index (stable, so views can key layers by it).
    public var beatIndex: Int
    /// 1-based bar number for bar and phrase lines; nil for beats and for anything before the first bar.
    public var barNumber: Int?

    public init(time: Double, kind: StageLineKind, beatIndex: Int, barNumber: Int?) {
        self.time = time
        self.kind = kind
        self.beatIndex = beatIndex
        self.barNumber = barNumber
    }
}

/// A line of the seconds ruler (used when a song has no tempo yet).
public struct StageTimeTick: Equatable, Sendable {
    public var time: Double
    /// Whole-second index (a stable key).
    public var index: Int
    public var isMajor: Bool
    public var label: String?
}

public enum StageGridLines {
    /// Longest list returned for one range (a guard against a corrupt grid).
    public static let maximumLines = 2_000
    /// A phrase is 8 bars unless the phrase map says otherwise.
    public static let projectedPhraseBars = 8

    // MARK: Bar numbers

    /// 1-based bar number of the bar that contains beat `beat` (bar 1 starts at the grid's first downbeat); nil before it.
    public static func barNumber(atBeat beat: Int, grid: BeatGrid) -> Int? {
        let bar = Int((Double(beat - grid.downbeatPhase) / Double(grid.beatsPerBar)).rounded(.down)) + 1
        return bar >= 1 ? bar : nil
    }

    /// The bar number under song time `seconds`; nil without a usable grid or before the first bar.
    public static func barNumber(atSeconds seconds: Double, grid: BeatGrid) -> Int? {
        guard grid.bpm > 0, seconds.isFinite else { return nil }
        let beat = Int(grid.beatIndex(at: seconds).rounded(.down))
        return barNumber(atBeat: beat, grid: grid)
    }

    // MARK: Lines

    /// The lines inside `range` (song seconds), ascending by time. `phrases` are the real phrase starts; without a map
    /// every `projectedPhraseBars`-th bar counts as a phrase start. Beats before time 0 or after `duration` (when
    /// known) are left out.
    public static func lines(grid: BeatGrid, phrases: PhraseMap?, range: ClosedRange<Double>, duration: Double) -> [StageLine] {
        guard grid.bpm > 0, grid.bpm.isFinite, range.lowerBound.isFinite, range.upperBound.isFinite else { return [] }
        let lower = max(0, range.lowerBound)
        let upper = duration.isFinite && duration > 0 ? min(range.upperBound, duration) : range.upperBound
        guard lower <= upper else { return [] }
        let first = Int(grid.beatIndex(at: lower).rounded(.down)) - 1
        let last = Int(grid.beatIndex(at: upper).rounded(.up)) + 1
        guard last >= first else { return [] }
        let phraseStarts: Set<Int> = Set((phrases?.phraseStartBeats ?? []).filter { $0 >= first && $0 <= last })
        let hasMap = !(phrases?.phraseStartBeats.isEmpty ?? true)
        let projectedStride = grid.beatsPerBar * projectedPhraseBars
        var result: [StageLine] = []
        result.reserveCapacity(min(last - first + 1, maximumLines))
        var beat = first
        while beat <= last, result.count < maximumLines {
            defer { beat += 1 }
            let time = grid.time(ofBeat: Double(beat))
            guard time >= lower - 1e-9, time <= upper + 1e-9 else { continue }
            let isBar = grid.isDownbeat(beat)
            let bar = isBar ? barNumber(atBeat: beat, grid: grid) : nil
            var kind: StageLineKind = isBar ? .bar : .beat
            if isBar {
                if hasMap {
                    if phraseStarts.contains(beat) { kind = .phrase }
                } else if let bar, (bar - 1) % projectedPhraseBars == 0, projectedStride > 0 {
                    kind = .phrase
                }
            }
            result.append(StageLine(time: time, kind: kind, beatIndex: beat, barNumber: bar))
        }
        return result
    }

    // MARK: Seconds ruler

    /// Ruler lines for a song without a tempo: every 1, 2, 5 or 10 s (so about 8 to 16 lines span `visibleSeconds`),
    /// the major ones (every fourth) labelled m:ss.
    public static func timeTicks(range: ClosedRange<Double>, visibleSeconds: Double, duration: Double) -> [StageTimeTick] {
        guard visibleSeconds.isFinite, visibleSeconds > 0, range.lowerBound.isFinite, range.upperBound.isFinite else { return [] }
        let interval = tickInterval(visibleSeconds: visibleSeconds)
        let lower = max(0, range.lowerBound)
        let upper = duration.isFinite && duration > 0 ? min(range.upperBound, duration) : range.upperBound
        guard lower <= upper else { return [] }
        var index = Int((lower / interval).rounded(.up))
        var result: [StageTimeTick] = []
        while Double(index) * interval <= upper, result.count < maximumLines {
            let time = Double(index) * interval
            let major = index % 4 == 0
            result.append(StageTimeTick(time: time, index: index, isMajor: major,
                                        label: major ? WaveformStageMath.clock(time) : nil))
            index += 1
        }
        return result
    }

    /// 1, 2, 5 or 10 s: the smallest of these giving at most 16 intervals across the lane.
    public static func tickInterval(visibleSeconds: Double) -> Double {
        for candidate in [1.0, 2.0, 5.0, 10.0, 20.0, 30.0] where visibleSeconds / candidate <= 16 { return candidate }
        return 60
    }

    // MARK: Phrases for the overviews

    /// Phrase start times (seconds) for the overview: the real phrase map when there is one, else every 8th bar from
    /// the first downbeat (`projected` = true: the beat tracker has locked but no phrases were found yet).
    public static func phraseTimes(grid: BeatGrid?, phrases: PhraseMap?, duration: Double) -> (times: [Double], projected: Bool) {
        guard let grid, grid.bpm > 0, grid.bpm.isFinite, duration.isFinite, duration > 0 else { return ([], false) }
        if let starts = phrases?.phraseStartBeats, !starts.isEmpty {
            let times = starts.map { grid.time(ofBeat: Double($0)) }.filter { $0 >= 0 && $0 <= duration }
            return (times, false)
        }
        var times: [Double] = []
        var beat = grid.downbeatPhase
        let stride = max(1, grid.beatsPerBar * projectedPhraseBars)
        while times.count < maximumLines {
            let time = grid.time(ofBeat: Double(beat))
            if time > duration { break }
            if time >= 0 { times.append(time) }
            beat += stride
        }
        return (times, true)
    }
}
