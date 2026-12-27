import Foundation
import LyraCore

/// A second opinion on the beats found in a whole song.
///
/// `BeatGridAnalyzer` judges a song as one piece, so a band that speeds up and slows down leaves it unsure of beats it
/// has right. The live tracker knows only the last twelve seconds, as it does while a deck plays. Where it finds the
/// same beats all through the song, they can be trusted.
enum BeatSecondOpinion {
    /// What the tracker said while the song went by.
    struct Result: Equatable {
        /// Moments it was asked.
        var asked = 0
        /// Moments at which it was sure of a beat.
        var sure = 0
        /// Of those, the ones at which it was a beat of the grid.
        var agreed = 0

        /// How far the grid can be trusted, 0...1: what speaks for it less what speaks against it, and less where the
        /// tracker was seldom sure.
        var confidence: Double {
            guard asked > 0, sure > 0 else { return 0 }
            let heard = Double(sure) / Double(asked)
            return max(0, Double(2 * agreed - sure) / Double(sure)) * min(1, heard / BeatSecondOpinion.enoughHeard)
        }
    }

    /// Seconds between two questions.
    static let step = 1.0
    /// The tracker is asked once it has heard this much (its own window).
    static let window = 12.0
    /// From this confidence on the tracker is sure.
    static let sure = TempoLock.lockConfidence
    /// Relative difference between two tempos that are the same, over a few bars of a song that drifts.
    static let sameTempo = 0.02
    /// Seconds between two beats that are the same.
    static let sameBeat = 0.06
    /// The share of moments with a sure answer that says enough about a song (breaks and quiet parts have none).
    static let enoughHeard = 0.4

    /// `grid` with the confidence it earns by this second opinion, never less than its own. A grid that is sure already
    /// stays as it is.
    static func confirmed(_ grid: BeatGrid, in mono: [Float], sampleRate: Double) -> BeatGrid {
        guard grid.confidence < BeatGrid.minimumConfidenceForBeatmatch else { return grid }
        var judged = grid
        judged.confidence = max(grid.confidence, listen(to: mono, sampleRate: sampleRate, for: grid).confidence)
        return judged
    }

    static func listen(to mono: [Float], sampleRate: Double, for grid: BeatGrid) -> Result {
        var result = Result()
        guard grid.bpm > 0, sampleRate >= 8_000 else { return result }
        let tracker = LiveBeatTracker(sampleRate: sampleRate, windowSeconds: window, startTimer: false)
        let block = Int(step * sampleRate)
        mono.withUnsafeBufferPointer { audio in
            guard let base = audio.baseAddress else { return }
            var at = 0
            while at + block <= audio.count {
                tracker.process(left: base + at, right: base + at, frameCount: block)
                at += block
                let answer = tracker.analyzeNow()
                guard Double(at) >= window * sampleRate else { continue }
                result.asked += 1
                guard let answer, answer.confidence >= sure else { continue }
                result.sure += 1
                if agrees(answer, with: grid, sampleRate: sampleRate) { result.agreed += 1 }
            }
        }
        return result
    }

    /// The tracker's beat is one of the grid's, at the same tempo or at half or double time.
    static func agrees(_ heard: LiveBeatEstimate, with grid: BeatGrid, sampleRate: Double) -> Bool {
        guard heard.bpm > 0 else { return false }
        let beat = Double(heard.beatPhaseAtFrame.frame) / sampleRate - heard.beatPhaseAtFrame.beatIndexFraction * 60 / heard.bpm
        // The grid's own tempo around here: it may follow a song that drifts.
        let index = grid.beatIndex(at: beat)
        let bpm = (index - grid.beatIndex(at: beat - window / 2)) / (window / 2) * 60
        guard bpm > 0 else { return false }
        for fold in [1.0, 2, 0.5] where abs(heard.bpm / (bpm * fold) - 1) <= sameTempo {
            // In double time every other beat lies between two of the grid's.
            let steps = max(1, fold)
            let place = index * steps
            return abs(place - place.rounded()) / steps * 60 / bpm <= sameBeat
        }
        return false
    }
}
