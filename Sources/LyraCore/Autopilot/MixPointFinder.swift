import Foundation

/// Where a transition happens on the two tracks.
public enum MixPoint: Sendable, Equatable {
    /// Both tracks have a trustworthy grid. `outgoingBeat` is the outgoing phrase start where the incoming
    /// track becomes audible (for blends that is also transition beat 0; for slam kinds the run-up starts
    /// `RecipeLayout.audibleEntryBeat` beats earlier). `incomingBeat` is the incoming phrase start that
    /// lands on it.
    case beatMatched(outgoingBeat: Int, outgoingSeconds: Double, incomingBeat: Int, incomingSeconds: Double)
    /// Missing or low-confidence grid on either track: no beat-matching. Times are track seconds where the
    /// incoming becomes audible on the outgoing, and where the incoming starts.
    case nonBeatmatched(outgoingSeconds: Double, incomingSeconds: Double)

    public var isBeatMatched: Bool {
        if case .beatMatched = self { return true }
        return false
    }
}

public enum MixPointFinder {
    /// Finds the mix point for `layout` (see `RecipeFactory.layout`).
    ///
    /// Outgoing: the first phrase start at or after `outroStartBeat - (length - audibleEntry)` so the blend
    /// ends near the end of the track, constrained so the transition starts at or after beat 0 and the
    /// outgoing audio it needs still exists. Without a phrase map it is the last downbeat at least 32 beats
    /// before the end (snapped to an 8-bar boundary from the first downbeat when one is within 4 bars).
    /// Incoming: the first phrase start (or the first downbeat without a phrase map).
    /// Either grid missing or below `BeatGrid.minimumConfidenceForBeatmatch` returns `.nonBeatmatched`.
    /// `minimumIncomingEntrySeconds` skips incoming phrase starts earlier than that track time, so a streaming
    /// incoming deck can start early, muted, long enough for its live beat tracker and phase lock to settle.
    ///
    /// Silence trim (M6): whenever the analyses carry an audible range (`loudness.audibleStartSeconds` /
    /// `audibleEndSeconds`), it is honoured. The outgoing track's effective end is its audible end, so the part
    /// of it the transition plays (up to `outgoingSourceTailBeats` after the mix beat) finishes by then and a
    /// silent tail is never mixed into. The incoming entry is never before the incoming's audible start: it snaps
    /// to the next phrase start (or downbeat, without a phrase map) at or after it, within 60 ms because the
    /// range is measured to 50 ms. Analyses without the fields (older analyses, live measurements) behave as before.
    public static func find(outgoing: TrackAnalysis, incoming: TrackAnalysis, layout: RecipeLayout,
                            minimumConfidence: Double = BeatGrid.minimumConfidenceForBeatmatch,
                            minimumIncomingEntrySeconds: Double = 0) -> MixPoint {
        guard let outGrid = outgoing.grid, let inGrid = incoming.grid,
              outGrid.confidence >= minimumConfidence, inGrid.confidence >= minimumConfidence,
              outGrid.bpm > 0, inGrid.bpm > 0,
              let outBeat = outgoingMixBeat(outgoing, grid: outGrid, layout: layout) else {
            return fallback(outgoing: outgoing, incoming: incoming, layout: layout)
        }
        let inBeat = incomingEntryBeat(incoming, grid: inGrid, minimumSeconds: minimumIncomingEntrySeconds)
        return .beatMatched(outgoingBeat: outBeat, outgoingSeconds: outGrid.time(ofBeat: Double(outBeat)),
                            incomingBeat: inBeat, incomingSeconds: inGrid.time(ofBeat: Double(inBeat)))
    }

    /// Number of whole beats in the track on its grid.
    public static func totalBeats(of analysis: TrackAnalysis, grid: BeatGrid) -> Int {
        max(0, Int(grid.beatIndex(at: analysis.durationSeconds).rounded(.down)))
    }

    /// How early (seconds) an incoming entry may land before the measured audible start: the range is measured
    /// to 50 ms, so a beat or phrase grid line a hair before it is the same moment.
    public static let audibleStartSlackSeconds = 0.06

    /// The track's audible end when known and before the file's end, else its duration.
    static func effectiveEndSeconds(_ track: TrackAnalysis) -> Double {
        guard let end = track.loudness?.audibleEndSeconds, end.isFinite, end > 0,
              track.durationSeconds <= 0 || end < track.durationSeconds else { return track.durationSeconds }
        return end
    }

    /// The track's audible start when known and meaningfully after the start of the file, else nil.
    static func audibleStartSeconds(_ track: TrackAnalysis) -> Double? {
        guard let start = track.loudness?.audibleStartSeconds, start.isFinite,
              start > audibleStartSlackSeconds else { return nil }
        return start
    }

    /// Whole beats between the grid origin and the track's effective (audible) end.
    static func effectiveTotalBeats(of track: TrackAnalysis, grid: BeatGrid) -> Int {
        max(0, Int(grid.beatIndex(at: effectiveEndSeconds(track)).rounded(.down)))
    }

    // MARK: Outgoing

    static func outgoingMixBeat(_ track: TrackAnalysis, grid: BeatGrid, layout: RecipeLayout) -> Int? {
        let total = effectiveTotalBeats(of: track, grid: grid)
        let entry = layout.audibleEntryBeat
        let tail = layout.outgoingSourceTailBeats
        // The transition must start at beat >= 0 and the source audio it needs must exist.
        func fits(_ beat: Int) -> Bool { Double(beat) - entry >= 0 && Double(beat) + tail <= Double(total) }

        if let phrases = track.phrases, !phrases.phraseStartBeats.isEmpty {
            let starts = phrases.phraseStartBeats.filter { $0 >= 0 }
            let outro = min(Double(phrases.outroStartBeat ?? total), Double(total))   // an outro past the audible end is not reachable
            let target = outro - (layout.lengthBeats - entry)
            if let hit = starts.first(where: { Double($0) >= target && fits($0) }) { return hit }
            if let last = starts.last(where: { fits($0) }) { return last }
        }

        // No usable phrase map: last downbeat at least max(32, tail) beats before the end.
        let limit = total - Int(max(32, tail))
        guard limit >= Int(entry) else { return nil }
        let firstDownbeat = grid.nextDownbeat(atOrAfter: 0)
        var plain = limit
        while plain >= 0, !grid.isDownbeat(plain) { plain -= 1 }
        guard plain >= 0, fits(plain) else { return nil }
        if plain >= firstDownbeat {
            let phraseLength = 32
            let snapped = firstDownbeat + ((plain - firstDownbeat) / phraseLength) * phraseLength
            if plain - snapped <= 16, fits(snapped) { return snapped }
        }
        return plain
    }

    // MARK: Incoming

    static func incomingEntryBeat(_ track: TrackAnalysis, grid: BeatGrid, minimumSeconds: Double = 0) -> Int {
        let starts = track.phrases?.phraseStartBeats.filter { $0 >= 0 } ?? []
        let audibleStart = audibleStartSeconds(track)
        // Never before the music starts (see `find`), and never before the caller's minimum.
        let floorSeconds = max(minimumSeconds, (audibleStart ?? 0) - audibleStartSlackSeconds)
        if floorSeconds > 0 {
            // The first phrase start late enough, as long as a 32-beat blend still fits before the end.
            let latest = track.durationSeconds > 0
                ? grid.beatIndex(at: effectiveEndSeconds(track)) - 32 : .infinity
            if let hit = starts.first(where: { grid.time(ofBeat: Double($0)) >= floorSeconds && Double($0) <= latest }) {
                return hit
            }
            if starts.isEmpty {
                let beat = grid.nextDownbeat(atOrAfter: grid.beatIndex(at: floorSeconds))
                if Double(beat) <= latest { return beat }
            }
            if audibleStart != nil {
                // No room for a full blend after the music starts: still never enter before it.
                if let hit = starts.first(where: { grid.time(ofBeat: Double($0)) >= floorSeconds }) { return hit }
                return grid.nextDownbeat(atOrAfter: grid.beatIndex(at: floorSeconds))
            }
        }
        if let first = starts.first { return first }
        return grid.nextDownbeat(atOrAfter: 0)
    }

    // MARK: Fallback

    private static func fallback(outgoing: TrackAnalysis, incoming: TrackAnalysis, layout: RecipeLayout) -> MixPoint {
        let spb = (outgoing.grid.map { $0.bpm > 0 ? 60.0 / $0.bpm : 0.5 }) ?? 0.5
        let entrySeconds = layout.audibleEntryBeat * spb
        // Leave the (non-synced) tail or four beats, plus a one second margin, before the end.
        let tailSeconds = max(layout.outgoingSourceTailBeats, 4) * spb
        let outSeconds = max(entrySeconds, effectiveEndSeconds(outgoing) - tailSeconds - 1.0)
        return .nonBeatmatched(outgoingSeconds: outSeconds, incomingSeconds: audibleStartSeconds(incoming) ?? 0)
    }
}


// MARK: - Dead-air guard

/// Decides when a playing track has gone silent near its end and autopilot should mix out of it (M6).
///
/// Pure and clock-free: the caller feeds it the deck's level a few times a second. It fires once per track
/// when the level has stayed below the threshold for `requiredSilenceSeconds`, the track is past its first
/// `minimumPositionSeconds`, and it is near the end (less than `endWindowSeconds` left, or past
/// `endFraction` of the duration).
public struct DeadAirGuard: Sendable, Equatable {
    public var thresholdDBFS: Double = -50
    public var requiredSilenceSeconds: Double = 3
    public var minimumPositionSeconds: Double = 20
    public var endWindowSeconds: Double = 60
    public var endFraction: Double = 0.7

    private var silentSince: Double?
    private var firedTrackKey: String?
    private var lastTrackKey: String?

    public init() {}

    /// - Parameters:
    ///   - trackKey: identity of the playing track (a new key resets the guard, including "already fired").
    ///   - now: a monotonic clock in seconds.
    ///   - levelDBFS: the deck's current level (peak of the louder channel, dBFS; `-.infinity` for digital silence).
    ///   - eligible: false while the conditions to act are not met (autopilot off, transition armed or running,
    ///     deck not playing, setting off): the silence timer restarts.
    /// - Returns: true exactly once per track, when autopilot should skip now.
    public mutating func update(trackKey: String, now: Double, levelDBFS: Double, position: Double, duration: Double,
                                eligible: Bool) -> Bool {
        if lastTrackKey != trackKey {
            lastTrackKey = trackKey
            firedTrackKey = nil
            silentSince = nil
        }
        let quiet = !levelDBFS.isNaN && levelDBFS < thresholdDBFS   // -infinity (digital silence) is quiet
        guard eligible, quiet else {
            silentSince = nil
            return false
        }
        if silentSince == nil { silentSince = now }
        guard let since = silentSince, now - since >= requiredSilenceSeconds,
              firedTrackKey != trackKey,
              position >= minimumPositionSeconds, duration > 0,
              duration - position < endWindowSeconds || position > endFraction * duration else { return false }
        firedTrackKey = trackKey
        return true
    }

    /// Forgets the running silence (the conditions to act stopped holding) but not which track already fired.
    public mutating func restartTimer() {
        silentSince = nil
    }

    /// Linear peak (0...1) to dBFS (`-.infinity` at 0).
    public static func dBFS(linear: Float) -> Double {
        linear > 0 ? 20 * log10(Double(linear)) : -.infinity
    }
}
