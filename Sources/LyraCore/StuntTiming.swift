import Foundation

/// The three one-tap performance moves on the mixer.
public enum StuntMove: String, Sendable, CaseIterable {
    case bassDrop
    case echoFreeze
    case vinylBrake
}

/// Beat-based timing for the one-tap moves (Bass Drop, Echo Freeze, Vinyl Brake).
///
/// The moves used to run for fixed wall-clock seconds, so they ended off the beat at most tempos. Here each
/// move's length comes from a beat count at the target deck's effective tempo (BPM x playback rate), and a
/// deck with a confident beat position starts the move on the next beat. Pure arithmetic: no state, no clocks.
public enum StuntTiming {
    /// Shortest and longest length of a move, in seconds.
    public static let minimumDuration: Double = 0.4
    public static let maximumDuration: Double = 4.0

    /// A move that starts this close after a beat (seconds) is treated as already on it.
    public static let onBeatGraceSeconds: Double = 0.02

    /// Beats each move spans: Bass Drop build 4, Echo Freeze tail 4, Vinyl Brake 2.
    public static func beats(for move: StuntMove) -> Double {
        switch move {
        case .bassDrop: return 4
        case .echoFreeze: return 4
        case .vinylBrake: return 2
        }
    }

    /// The old fixed lengths (seconds), used when the deck's tempo is unknown.
    /// Echo Freeze is its three phases together (0.65 + 1.15 + 0.45).
    public static func fallbackDuration(for move: StuntMove) -> Double {
        switch move {
        case .bassDrop: return 1.6
        case .echoFreeze: return 2.25
        case .vinylBrake: return 1.2
        }
    }

    /// The tempo the listener hears: the deck's BPM times its playback rate. nil when the BPM is unknown
    /// (nil, zero, negative or not finite). A missing or unusable rate counts as 1.
    public static func effectiveBPM(bpm: Double?, rate: Double? = 1) -> Double? {
        guard let bpm, bpm.isFinite, bpm > 0 else { return nil }
        var r = 1.0
        if let rate, rate.isFinite, rate > 0 { r = rate }
        let effective = bpm * r
        return effective.isFinite && effective > 0 ? effective : nil
    }

    /// Length of a move in seconds: its beat count at the deck's effective tempo, clamped to
    /// `minimumDuration...maximumDuration`; the old fixed length when the tempo is unknown.
    public static func duration(for move: StuntMove, bpm: Double?, rate: Double? = 1) -> Double {
        guard let effective = effectiveBPM(bpm: bpm, rate: rate) else {
            return fallbackDuration(for: move)
        }
        let seconds = beats(for: move) * 60.0 / effective
        return min(maximumDuration, max(minimumDuration, seconds))
    }

    /// Echo Freeze's three phases (fader out, float, fader back) as shares of its total: the old 0.65 / 1.15 /
    /// 0.45 second split, scaled so they add up to `total`.
    public static func echoPhases(total: Double) -> (fadeOut: Double, float: Double, restore: Double) {
        let t = total.isFinite ? max(0, total) : fallbackDuration(for: .echoFreeze)
        let sum = 0.65 + 1.15 + 0.45
        return (t * 0.65 / sum, t * 1.15 / sum, t * 0.45 / sum)
    }

    /// Seconds to wait before starting so the move lands on a beat. Zero when the phase is unknown.
    /// - Parameters:
    ///   - phase: how far past the last beat the deck is, in beats (only the fractional part is used).
    ///   - beatSeconds: length of one beat in real seconds at the deck's current rate.
    public static func delayToNextBeat(phase: Double, beatSeconds: Double) -> Double {
        guard phase.isFinite, beatSeconds.isFinite, beatSeconds > 0 else { return 0 }
        var fraction = phase - phase.rounded(.down)
        if fraction >= 1 { fraction = 0 }
        if fraction * beatSeconds <= onBeatGraceSeconds || fraction >= 1 - 1e-9 { return 0 }
        return min(beatSeconds, (1 - fraction) * beatSeconds)
    }

    /// Whether `grid` is good enough to time a start by (the condition `startDelay` applies before it waits).
    public static func isUsable(grid: BeatGrid?) -> Bool {
        guard let grid, grid.bpm > 0, grid.bpm.isFinite else { return false }
        return grid.confidence >= BeatGrid.minimumConfidenceForBeatmatch
    }

    /// Seconds to wait until the deck's next beat (never more than one beat), from its beat grid and playhead.
    /// - Parameters:
    ///   - grid: the deck's beat grid; used only when its confidence reaches
    ///     `BeatGrid.minimumConfidenceForBeatmatch`, otherwise the move starts at once (0).
    ///   - positionSeconds: the playhead in track time.
    ///   - rate: the deck's playback rate (track seconds per real second).
    public static func startDelay(grid: BeatGrid?, positionSeconds: Double, rate: Double = 1) -> Double {
        guard let grid, grid.bpm > 0, grid.bpm.isFinite,
              grid.confidence >= BeatGrid.minimumConfidenceForBeatmatch,
              positionSeconds.isFinite, rate.isFinite, rate > 0 else { return 0 }
        let beatIndex = grid.beatIndex(at: positionSeconds)
        guard beatIndex.isFinite else { return 0 }
        let fraction = beatIndex - beatIndex.rounded(.down)
        let beatRealSeconds = grid.secondsPerBeat / rate
        if fraction * beatRealSeconds <= onBeatGraceSeconds || fraction >= 1 - 1e-9 { return 0 }
        let nextBeatTime = grid.time(ofBeat: beatIndex.rounded(.down) + 1)
        let delay = (nextBeatTime - positionSeconds) / rate
        guard delay.isFinite, delay > 0 else { return 0 }
        return min(beatRealSeconds, delay)
    }
}
