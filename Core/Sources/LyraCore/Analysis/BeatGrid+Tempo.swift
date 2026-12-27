import Foundation

// M1: half/double-time tempo correction.
//
// A detector that locks onto half (or double) of the felt tempo is the most common beat-tracking
// failure. The user fixes it with one tap (x2 / /2) and the correction is remembered per track. The
// stored analysis stays RAW; `AnalysisService` applies the correction on every read through
// `TrackAnalysis.applyingTempoMultiplier(_:)`. Pure value transforms, no I/O.

/// How beat indices of a grid map onto the scaled grid. Shared by the grid and the phrase map so
/// the two can never disagree.
struct TempoBeatMap {
    /// `0.5` (halve) or `2` (double).
    let factor: Double
    /// x2: 1 when a new beat was inserted before the first original beat, else 0.
    /// /2: index (0 or 1) of the first original beat that is kept (the downbeat's parity).
    let offset: Int

    /// New beat index for original beat `index`; nil when the beat does not exist in the scaled grid
    /// (/2: dropped beats and beats before the first kept one).
    func newIndex(for index: Int) -> Int? {
        if factor == 2 { return 2 * index + offset }
        let rel = index - offset
        guard rel >= 0, rel % 2 == 0 else { return nil }
        return rel / 2
    }

    /// New index at or before the position of original beat `index` (never negative).
    func newIndexRoundingDown(for index: Int) -> Int {
        if factor == 2 { return max(0, 2 * index + offset) }
        let rel = index - offset
        return rel <= 0 ? 0 : rel / 2
    }
}

extension BeatGrid {
    /// The tempo multipliers the app offers: 0.5, 1 (as detected) and 2.
    public static let supportedTempoMultipliers: [Double] = [0.5, 1, 2]

    /// This grid read at `factor` times the tempo: 2 (detected at half speed) or 0.5 (detected at
    /// double speed). Anything else, including 1, returns the grid unchanged.
    ///
    /// - x2 doubles `bpm` and inserts a beat midway between every pair of beats. A beat is kept at
    ///   `firstBeatSeconds`; when there is room, `firstBeatSeconds` moves half a beat earlier so the
    ///   grid starts on the inserted beat. `downbeatPhase` is recomputed so the original downbeats
    ///   stay on the same audio (the bar is still `beatsPerBar` beats, so bar lines are twice as dense).
    /// - /2 halves `bpm` and keeps only the beats with the parity of the downbeat, so the original
    ///   downbeats survive (every other original bar line becomes a new bar line).
    ///
    /// x2 followed by /2 restores `bpm`, `firstBeatSeconds` and `beatTimes` exactly, and the downbeat
    /// phase when the original phase is 0 or 1 (a x2 grid cannot remember which of two bar lines that
    /// are two beats apart was the true downbeat).
    public func scaled(by factor: Double) -> BeatGrid {
        scaledWithMap(by: factor)?.grid ?? self
    }

    /// Scaled grid plus the beat-index map for the phrase structure; nil for an identity factor.
    func scaledWithMap(by factor: Double) -> (grid: BeatGrid, map: TempoBeatMap)? {
        guard factor == 2 || factor == 0.5, bpm > 0 else { return nil }
        let bar = beatsPerBar

        if factor == 2 {
            let shift = doubledFirstBeatShift ? 1 : 0
            var newBeats: [Double]?
            var first = firstBeatSeconds
            if let beats = beatTimes, beats.count >= 2 {
                var out: [Double] = []
                out.reserveCapacity(beats.count * 2)
                if shift == 1 { out.append(beats[0] - (beats[1] - beats[0]) / 2) }
                for i in 0..<beats.count {
                    out.append(beats[i])
                    if i + 1 < beats.count { out.append((beats[i] + beats[i + 1]) / 2) }
                }
                newBeats = out
                first = out[0]
            } else if shift == 1 {
                first = firstBeatSeconds - secondsPerBeat / 2
            }
            let phase = ((2 * downbeatPhase + shift) % bar + bar) % bar
            let grid = BeatGrid(bpm: bpm * 2, firstBeatSeconds: first, beatsPerBar: bar,
                                downbeatPhase: phase, confidence: confidence, beatTimes: newBeats)
            return (grid, TempoBeatMap(factor: 2, offset: shift))
        }

        let p0 = downbeatPhase % 2
        var newBeats: [Double]?
        var first = firstBeatSeconds + Double(p0) * secondsPerBeat
        if let beats = beatTimes, beats.count >= 2 {
            let kept = stride(from: min(p0, beats.count), to: beats.count, by: 2).map { beats[$0] }
            if kept.count >= 2 {
                newBeats = kept
                first = kept[0]
            } else if let only = kept.first {
                first = only
            }
        }
        let phase = (((downbeatPhase - p0) / 2) % bar + bar) % bar
        let grid = BeatGrid(bpm: bpm / 2, firstBeatSeconds: first, beatsPerBar: bar,
                            downbeatPhase: phase, confidence: confidence, beatTimes: newBeats)
        return (grid, TempoBeatMap(factor: 0.5, offset: p0))
    }

    /// True when a x2 grid starts on an inserted beat half a beat before the first original beat.
    private var doubledFirstBeatShift: Bool {
        if let beats = beatTimes, beats.count >= 2 { return beats[0] - (beats[1] - beats[0]) / 2 >= 0 }
        return firstBeatSeconds - secondsPerBeat / 2 >= 0
    }
}

// M7: exact tempo override (BPM nudge / whole number).

extension BeatGrid {
    /// Smallest and largest tempo an override may set (the `CueStore.bpmOverride` range).
    public static let overrideBPMRange: ClosedRange<Double> = 40...250

    /// This grid at exactly `bpm` (the user's override, absolute: the x2 / /2 correction is not applied on top).
    ///
    /// The phase is kept: `firstBeatSeconds` stays the anchor beat (the beat the old grid started on, which is
    /// also the nearest beat of the new constant grid), `downbeatPhase`, `beatsPerBar` and `confidence` are
    /// unchanged, and the per-beat times are dropped so the result is a constant grid at the exact tempo.
    /// Phrase indices are beat indices from the anchor, so they stay valid too. An unusable tempo (not finite,
    /// outside 40...250) returns the grid unchanged.
    public func withTempo(_ bpm: Double) -> BeatGrid {
        guard bpm.isFinite, Self.overrideBPMRange.contains(bpm) else { return self }
        let anchor = beatTimes?.first ?? firstBeatSeconds
        return BeatGrid(bpm: bpm, firstBeatSeconds: anchor, beatsPerBar: beatsPerBar,
                        downbeatPhase: downbeatPhase, confidence: confidence, beatTimes: nil)
    }
}

extension TrackAnalysis {
    /// This analysis with the beat grid at exactly `bpm` (M7 override). Key, energy and loudness are untouched;
    /// an analysis without a grid is returned as is (an override needs a phase to anchor to).
    ///
    /// The override lives in the user's corrected tempo space, so it may sit an octave away from the raw grid
    /// (a track marked x2 and then nudged stores about 2x raw). Phrase indices are beat indices of the raw grid,
    /// so when the override is nearer to half or double of the raw tempo (in log2 space) the analysis is first
    /// read at that multiplier, which scales the grid, the downbeat phase and the phrase / intro / outro
    /// indices together; only then is the tempo set exactly. In the same octave the indices stay as they are.
    public func applyingBPMOverride(_ bpm: Double?) -> TrackAnalysis {
        guard let bpm, let grid, bpm.isFinite, BeatGrid.overrideBPMRange.contains(bpm), grid.bpm > 0 else { return self }
        let ratio = log2(bpm / grid.bpm)
        let fold = BeatGrid.supportedTempoMultipliers.min { abs(log2($0) - ratio) < abs(log2($1) - ratio) } ?? 1
        var out = fold == 1 ? self : applyingTempoMultiplier(fold)
        guard let scaled = out.grid else { return self }
        out.grid = scaled.withTempo(bpm)
        return out
    }

    /// This analysis read at the user's tempo correction (0.5, 1 or 2; anything else is 1).
    ///
    /// Scales the beat grid and the phrase map's beat indices (phrase starts that would no longer sit
    /// on a bar line are dropped; intro/outro markers snap down to a bar line). Key, energy and
    /// loudness describe the audio, not the tempo reading, so they are left alone.
    public func applyingTempoMultiplier(_ multiplier: Double) -> TrackAnalysis {
        guard multiplier == 2 || multiplier == 0.5,
              let grid, let scaled = grid.scaledWithMap(by: multiplier) else { return self }
        var out = self
        out.grid = scaled.grid
        guard let phrases else { return out }

        let newGrid = scaled.grid
        let map = scaled.map
        func snapToBar(_ original: Int) -> Int {
            var index = map.newIndexRoundingDown(for: original)
            while index > 0, !newGrid.isDownbeat(index) { index -= 1 }
            return index
        }
        var seen = Set<Int>()
        let starts = phrases.phraseStartBeats
            .compactMap { map.newIndex(for: $0) }
            .filter { $0 >= 0 && newGrid.isDownbeat($0) && seen.insert($0).inserted }
        out.phrases = PhraseMap(phraseStartBeats: starts,
                                introEndBeat: phrases.introEndBeat.map(snapToBar),
                                outroStartBeat: phrases.outroStartBeat.map(snapToBar))
        return out
    }
}

// MARK: - The tempo at one place

extension BeatGrid {
    /// The tempo over the 32 beats around `seconds`. A band that speeds up and slows down is seldom at its average there,
    /// and it is this tempo that a mix has to match.
    public func bpm(around seconds: Double) -> Double {
        guard let beats = beatTimes, beats.count >= 2 else { return bpm }
        let last = beats.count - 1, wide = min(32, last)
        let first = min(last - wide, max(0, Int(beatIndex(at: seconds).rounded()) - wide / 2))
        let span = beats[first + wide] - beats[first]
        return span > 0 ? Double(wide) * 60 / span : bpm
    }
}
