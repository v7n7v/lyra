import Foundation

/// The end-of-song rule of the Autopilot / AI DJ: a transition must FINISH while at least `guardSeconds` (15 s) of
/// the outgoing song remain, so a song is never played out into its silent tail or its last seconds.
///
/// The end is where the song's audio actually stops: its measured audible end (`LoudnessInfo.audibleEndSeconds`)
/// when that is before the file's end (a silent tail, common on uploaded streams), else its duration. With neither
/// known there is no deadline yet; it applies as soon as the duration becomes known.
///
/// A transition of `length` seconds therefore starts no later than `end - guardSeconds - length`. An earlier start
/// (a phrase, the user's mix-out, an outro) is always fine. A later one is pulled back to the nearest earlier bar line
/// (or phrase start, when one is close) on a confident beat grid, or to the deadline itself without one.
///
/// Pure: every input is passed in, so the planner and the per-tick re-evaluation share one tested definition.
public enum TransitionDeadline {
    /// Seconds of the outgoing song that must remain when the transition ends.
    public static let guardSeconds: Double = 15
    /// The shortest transition the rule shortens to (two bars). Below that it starts at once with a short, safe style.
    public static let minimumLengthBeats: Double = 8
    /// The shortest transition, in seconds, when the outgoing song has no beat grid.
    public static let minimumLengthSeconds: Double = 4
    /// A phrase start this many beats (or fewer) before the deadline is preferred over the nearest bar line.
    public static let phraseReachBeats: Int = 16

    /// Where the song's audio ends: the audible end when it is known and before the duration, else the duration.
    /// nil while neither is known (a stream that has not reported its length yet).
    public static func effectiveEnd(duration: Double, audibleEnd: Double?) -> Double? {
        let knownDuration = duration.isFinite && duration > 0 ? duration : nil
        if let audible = audibleEnd, audible.isFinite, audible > 0 {
            guard let d = knownDuration else { return audible }
            return min(audible, d)
        }
        return knownDuration
    }

    /// The unsnapped latest start: `end - guardSeconds - length` (track seconds). nil while the end is unknown.
    public static func deadline(duration: Double, audibleEnd: Double?, length: Double,
                                guardSeconds: Double = guardSeconds) -> Double? {
        guard let end = effectiveEnd(duration: duration, audibleEnd: audibleEnd) else { return nil }
        return end - max(0, guardSeconds) - max(0, length.isFinite ? length : 0)
    }

    /// The latest start (track seconds) for a transition of `length` seconds, snapped to the music when `grid` is
    /// confident (see `latestStartBeat`), else the deadline itself. nil while the end is unknown.
    /// - Parameter entryOffsetBeats: beats from the transition's start to where the incoming becomes audible
    ///   (`RecipeLayout.audibleEntryBeat`). That moment is what lands on the bar line or phrase start.
    public static func latestStart(duration: Double, audibleEnd: Double?, length: Double, grid: BeatGrid?,
                                   phraseStartBeats: [Int] = [], entryOffsetBeats: Double = 0,
                                   guardSeconds: Double = guardSeconds) -> Double? {
        guard let raw = deadline(duration: duration, audibleEnd: audibleEnd, length: length, guardSeconds: guardSeconds) else {
            return nil
        }
        guard let grid, let beat = latestStartBeat(deadlineSeconds: raw, grid: grid, phraseStartBeats: phraseStartBeats,
                                                   entryOffsetBeats: entryOffsetBeats) else { return raw }
        return grid.time(ofBeat: beat)
    }

    /// The transition start beat for a deadline on a confident grid: the latest start at or before the deadline whose
    /// entry beat (start + `entryOffsetBeats`) is a phrase start no more than `phraseReachBeats` before the latest
    /// possible entry, else a bar line, else the latest whole beat. nil when the grid can't be trusted or the deadline
    /// is before the grid's first beat.
    public static func latestStartBeat(deadlineSeconds: Double, grid: BeatGrid, phraseStartBeats: [Int] = [],
                                       entryOffsetBeats: Double = 0) -> Double? {
        guard grid.bpm > 0, grid.confidence >= BeatGrid.minimumConfidenceForBeatmatch, deadlineSeconds.isFinite else {
            return nil
        }
        let entry = Int(entryOffsetBeats.rounded())
        var latestStart = Int((grid.beatIndex(at: deadlineSeconds) + 1e-6).rounded(.down))
        if grid.time(ofBeat: Double(latestStart)) > deadlineSeconds + 1e-6 { latestStart -= 1 }
        guard latestStart >= 0 else { return nil }
        let latestEntry = latestStart + entry
        if let phrase = phraseStartBeats.last(where: { $0 <= latestEntry && $0 - entry >= 0 }),
           latestEntry - phrase <= phraseReachBeats {
            return Double(phrase - entry)
        }
        var bar = latestEntry
        while bar - entry > 0, !grid.isDownbeat(bar) { bar -= 1 }
        if grid.isDownbeat(bar), bar - entry >= 0 { return Double(bar - entry) }
        return Double(latestStart)
    }

    /// True when a transition starting at `start` and lasting `length` seconds ends at least `guardSeconds` before
    /// the end. Always true while the end is unknown.
    public static func fits(start: Double, length: Double, duration: Double, audibleEnd: Double?,
                            guardSeconds: Double = guardSeconds) -> Bool {
        guard let latest = deadline(duration: duration, audibleEnd: audibleEnd, length: length, guardSeconds: guardSeconds) else {
            return true
        }
        return start <= latest + 1e-6
    }

    /// Seconds of transition that still fit when it starts at `start` (may be negative). nil while the end is unknown.
    public static func availableLength(from start: Double, duration: Double, audibleEnd: Double?,
                                       guardSeconds: Double = guardSeconds) -> Double? {
        guard let end = effectiveEnd(duration: duration, audibleEnd: audibleEnd) else { return nil }
        return end - max(0, guardSeconds) - start
    }

    /// Safety net: the outgoing deck is at `position` with `guardSeconds` or less left before the end and no
    /// transition is running, so one must start now (a late load, a seek, a duration that became known late).
    public static func mustStartNow(position: Double, duration: Double, audibleEnd: Double?, transitionRunning: Bool,
                                    guardSeconds: Double = guardSeconds) -> Bool {
        guard !transitionRunning, position.isFinite,
              let end = effectiveEnd(duration: duration, audibleEnd: audibleEnd) else { return false }
        return end - position <= max(0, guardSeconds)
    }
}
