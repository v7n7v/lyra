import Foundation

// M7: pure helpers behind the Advanced deck and Autopilot controls (SYNC modes, BPM nudge, song range,
// transition length). No state, no UI: the view model and the views call these, the tests pin them.

/// What one press of SYNC does, decided from the mode, the decks and their beat grids.
public struct BeatSyncPlan: Equatable, Sendable {
    /// True when the deck should be moved so its beats land on the other deck's (after the tempo match).
    public var alignBeats: Bool
    /// Why only the tempo is matched (nil when the mode simply asked for tempo only, or when aligning).
    public var note: String?

    public init(alignBeats: Bool, note: String? = nil) {
        self.alignBeats = alignBeats
        self.note = note
    }
}

public enum DeckControlMath {
    // MARK: - Sync mode and beat phase

    /// Decides whether SYNC should also line the beats up.
    /// - `.tempo`: never.
    /// - `.auto`: for two local files with confident grids; tempo only when either deck is a stream.
    /// - `.tempoAndBeat`: whenever both decks have confident grids (a stream included).
    /// Beat alignment also needs both decks playing: a stopped deck has no running phase to match.
    public static func syncPlan(
        mode: SyncMode,
        ownIsLocal: Bool, otherIsLocal: Bool,
        ownGrid: BeatGrid?, otherGrid: BeatGrid?,
        ownIsPlaying: Bool, otherIsPlaying: Bool
    ) -> BeatSyncPlan {
        if mode == .tempo { return BeatSyncPlan(alignBeats: false) }
        if mode == .auto, !(ownIsLocal && otherIsLocal) {
            return BeatSyncPlan(alignBeats: false, note: "tempo only: a stream is on a deck")
        }
        let minimum = BeatGrid.minimumConfidenceForBeatmatch
        guard let ownGrid, ownGrid.confidence >= minimum else {
            return BeatSyncPlan(alignBeats: false, note: "tempo only: this deck has no confident beat grid yet")
        }
        guard let otherGrid, otherGrid.confidence >= minimum else {
            return BeatSyncPlan(alignBeats: false, note: "tempo only: the other deck has no confident beat grid yet")
        }
        guard ownIsPlaying, otherIsPlaying else {
            return BeatSyncPlan(alignBeats: false, note: "tempo only: beats line up while both decks play")
        }
        return BeatSyncPlan(alignBeats: true)
    }

    /// The fractional part of a beat index in 0..<1.
    static func fraction(_ beatIndex: Double) -> Double {
        let f = beatIndex - beatIndex.rounded(.down)
        return f >= 1 ? 0 : f
    }

    /// How far to move the own deck (track seconds, positive = later in the track) so its beats land on the
    /// other deck's beats. Both phases are taken at the same instant, `lookahead` seconds from now, each deck
    /// advancing at its own playback rate, so a seek that lands a moment later is still on the beat.
    /// The offset is the shortest way round: `abs(result) <= half a beat` of the own grid, and it is relative to
    /// where the own deck will be when the seek lands (`ownPosition + ownRate * lookahead`), not to `ownPosition`;
    /// use `beatAlignedSeekTarget` to get the position to seek to.
    /// Returns nil when a grid or a position is unusable.
    public static func beatPhaseOffsetSeconds(
        ownGrid: BeatGrid, ownPosition: Double, ownRate: Double,
        otherGrid: BeatGrid, otherPosition: Double, otherRate: Double,
        lookahead: Double = 0
    ) -> Double? {
        guard ownGrid.secondsPerBeat > 0, otherGrid.secondsPerBeat > 0,
              ownPosition.isFinite, otherPosition.isFinite,
              ownRate.isFinite, otherRate.isFinite, ownRate > 0, otherRate > 0,
              lookahead.isFinite else { return nil }
        let ownAt = ownPosition + ownRate * lookahead
        let otherAt = otherPosition + otherRate * lookahead
        let ownBeat = ownGrid.beatIndex(at: ownAt)
        let otherBeat = otherGrid.beatIndex(at: otherAt)
        // Phase difference wrapped into [-0.5, 0.5): the smallest move that lines the beats up.
        var delta = fraction(otherBeat) - fraction(ownBeat)
        delta -= delta.rounded()
        if delta >= 0.5 { delta -= 1 }
        if delta < -0.5 { delta += 1 }
        let target = ownGrid.time(ofBeat: ownBeat + delta)
        let offset = target - ownAt
        return offset.isFinite ? offset : nil
    }

    /// The track position to seek the own deck to so that, once the seek lands `lookahead` seconds from now,
    /// its beats sit on the other deck's beats: `ownPosition + ownRate * lookahead + offset`.
    public static func beatAlignedSeekTarget(
        ownGrid: BeatGrid, ownPosition: Double, ownRate: Double,
        otherGrid: BeatGrid, otherPosition: Double, otherRate: Double,
        lookahead: Double = 0
    ) -> (target: Double, offset: Double)? {
        guard let offset = beatPhaseOffsetSeconds(
            ownGrid: ownGrid, ownPosition: ownPosition, ownRate: ownRate,
            otherGrid: otherGrid, otherPosition: otherPosition, otherRate: otherRate,
            lookahead: lookahead
        ) else { return nil }
        let target = ownPosition + ownRate * lookahead + offset
        return target.isFinite ? (target, offset) : nil
    }

    // MARK: - BPM nudge / whole number

    /// A tempo the BPM override accepts (CueStore stores nothing outside this range).
    public static let bpmRange: ClosedRange<Double> = 40...250

    /// `current + delta`, rounded to 0.01 and clamped to 40...250. Nil when either input is not finite.
    public static func nudgedBPM(_ current: Double, by delta: Double) -> Double? {
        guard current.isFinite, delta.isFinite else { return nil }
        let raw = ((current + delta) * 100).rounded() / 100
        return min(max(raw, bpmRange.lowerBound), bpmRange.upperBound)
    }

    /// The nearest whole BPM (halves round up), clamped to 40...250. Nil when `current` is not finite.
    public static func wholeNumberBPM(_ current: Double) -> Double? {
        guard current.isFinite else { return nil }
        return min(max(current.rounded(), bpmRange.lowerBound), bpmRange.upperBound)
    }

    // MARK: - Song range (mix-in / mix-out)

    public enum SongRangeEdit: Equatable, Sendable {
        case setMixIn(Double)
        case setMixOut(Double)
        case clear
    }

    public struct SongRangeOutcome: Equatable, Sendable {
        /// The range to store (nil = no mix points).
        public var range: SongRange?
        /// The edit pushed the other point out of the way (it would have ended up on the wrong side).
        public var clearedOther: Bool
        /// The value that was stored for the edited point (after clamping), nil for `.clear`.
        public var appliedSeconds: Double?
    }

    /// Applies one edit to a track's mix points. Values are clamped to 0...duration (to >= 0 when the
    /// duration is unknown). The mix-in must come before the mix-out: setting one at or past the other
    /// clears the other. An empty result is nil.
    public static func applying(_ edit: SongRangeEdit, to range: SongRange?, duration: Double) -> SongRangeOutcome {
        var result = range ?? SongRange()
        var cleared = false
        var applied: Double?

        func clamp(_ seconds: Double) -> Double? {
            guard seconds.isFinite else { return nil }
            let low = max(0, seconds)
            return duration.isFinite && duration > 0 ? min(low, duration) : low
        }

        switch edit {
        case .clear:
            result = SongRange()
        case .setMixIn(let seconds):
            guard let value = clamp(seconds) else { break }
            result.mixInSeconds = value
            applied = value
            if let out = result.mixOutSeconds, out <= value {
                result.mixOutSeconds = nil
                cleared = true
            }
        case .setMixOut(let seconds):
            guard let value = clamp(seconds) else { break }
            result.mixOutSeconds = value
            applied = value
            if let mixIn = result.mixInSeconds, value <= mixIn {
                result.mixInSeconds = nil
                cleared = true
            }
        }
        return SongRangeOutcome(range: result.isEmpty ? nil : result, clearedOther: cleared, appliedSeconds: applied)
    }

    /// Position of a mix point on a progress bar, 0...1 (nil without a usable duration).
    public static func fraction(ofSeconds seconds: Double, duration: Double) -> Double? {
        guard seconds.isFinite, duration.isFinite, duration > 0 else { return nil }
        return min(max(seconds / duration, 0), 1)
    }

    // MARK: - Transition length

    /// The blend lengths the Advanced console offers, in beats (2 / 4 / 8 / 16 bars of 4 beats).
    public static let blendLengthOptionsBeats: [Double] = [8, 16, 32, 64]

    /// The offered length nearest to `beats` (an in-between value from an older settings file snaps to
    /// the closest option, the shorter one on a tie). Non-finite input gives the default, 32.
    public static func snappedBlendLength(_ beats: Double) -> Double {
        guard beats.isFinite else { return 32 }
        return blendLengthOptionsBeats.min { abs($0 - beats) < abs($1 - beats) } ?? 32
    }

    /// "8 BARS" for the keycap legend (the Autopilot works in 4/4).
    public static func blendLengthLegend(beats: Double) -> String {
        "\(Int((snappedBlendLength(beats) / 4).rounded())) BARS"
    }
}
