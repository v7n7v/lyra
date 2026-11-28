import Foundation

// Overhaul ownership: E2 (wave 1). The shared fit scoring (crate plan §5 "Fit scoring"). FROZEN signature:
// `MixFit.evaluate(_:against:)`.
//
// The tempo, key and energy TERMS live here and nowhere else: `RankerFeatureMath.tempoFit` / `energyFit` and
// `CandidateRanker`'s key term call them, and the crate's best-fit sort and fit lights use them, so the crate and
// the AI DJ always agree. Each term is 0...1 (1 = best) and has a neutral 0.5 when the information is missing.
//
// Energy units: a `MixFitTrack.energy` is 0...1; the analysis' `EnergyProfile.score` is 1...10 and maps to
// `(score - 1) / 9` (`energy(fromScore:)`), so a 0...1 difference equals the ranker's `|energy - target| / 9`.

public enum MixFit {
    /// Neutral term value for "no information".
    public static let neutral = 0.5

    // MARK: Terms (shared with the AI DJ ranker)

    /// Tempo error at or below which the tempo term is 1 (the ranker's plateau).
    public static let tempoPlateau = 0.03
    /// Tempo error at or beyond which the tempo term is 0.
    public static let tempoCutoff = 0.25
    /// A key needs at least this detector confidence to count in the key term (the ranker's gate).
    public static let keyTermMinimumConfidence = 0.3

    /// Tempo term for a relative tempo error (|candidate - reference| / reference after half / double time):
    /// 1 within 3 %, decaying linearly to 0 at 25 %.
    public static func tempoTerm(error: Double) -> Double {
        guard error.isFinite else { return 0 }
        if error <= tempoPlateau { return 1 }
        if error >= tempoCutoff { return 0 }
        return 1 - (error - tempoPlateau) / (tempoCutoff - tempoPlateau)
    }

    /// Tempo term against the previous song, allowing half and double time. 0.5 when either tempo is unknown.
    public static func tempoTerm(previousBPM: Double?, candidateBPM: Double?) -> Double {
        guard let p = previousBPM, let c = candidateBPM, p.isFinite, c.isFinite, p > 0, c > 0 else { return neutral }
        let error = min(abs(c / (p * 0.5) - 1), abs(c / p - 1), abs(c / (p * 2.0) - 1))
        return tempoTerm(error: error)
    }

    /// Energy term for a 0...1 difference between two songs: 1 - |delta|. 0.5 when unknown.
    public static func energyTerm(delta: Double?) -> Double {
        guard let delta, delta.isFinite else { return neutral }
        return clamp01(1 - abs(delta))
    }

    /// Energy term on the analysis scale (energy and target are 1...10): 1 - |energy - target| / 9.
    /// 0.5 when the energy is unknown.
    public static func energyTerm(energy: Double?, target: Double) -> Double {
        guard let energy, energy.isFinite, target.isFinite else { return neutral }
        return clamp01(1 - abs(energy - target) / 9)
    }

    /// Key term: the Camelot compatibility of `to` after `from` (pulled towards neutral by the detectors'
    /// confidence, `HarmonicRules.effectiveCompatibility`). 0.5 when a key is missing or either confidence is
    /// below `minimumConfidence`.
    public static func keyTerm(from: MusicalKey?, to: MusicalKey?,
                               minimumConfidence: Double = keyTermMinimumConfidence) -> Double {
        guard let from, let to, min(from.confidence, to.confidence) >= minimumConfidence else { return neutral }
        return clamp01(HarmonicRules.effectiveCompatibility(from: from, to: to))
    }

    /// 0...1 analysis-scale (1...10) energy mapping.
    public static func energy(fromScore score: Double) -> Double {
        guard score.isFinite else { return 0 }
        return clamp01((score - 1) / 9)
    }

    /// How the three terms combine into `MixFitResult.score` (the best-fit sort key).
    public static let tempoWeight = 0.5
    public static let keyWeight = 0.35
    public static let energyWeight = 0.15

    // MARK: Evaluation

    /// How well `candidate` mixes after `reference` (the playing song).
    public static func evaluate(_ candidate: MixFitTrack, against reference: MixFitTrack) -> MixFitResult {
        var difference: Double?
        var halving = false
        if let c = candidate.bpm, let r = reference.bpm {
            // Half / double time counts when it lands closer (the ranker's rule).
            var best = c, bestError = abs(c - r)
            let doubled = c * 2, halved = c / 2
            if abs(doubled - r) < bestError { best = doubled; bestError = abs(doubled - r); halving = true }
            if abs(halved - r) < bestError { best = halved; halving = true }
            difference = (best - r) / r
        }
        let tempoLight: TempoFitLight
        if let d = difference.map(abs) {
            tempoLight = d <= TempoFitLight.greenWithin ? .green : (d <= TempoFitLight.amberWithin ? .amber : .grey)
        } else {
            tempoLight = .unknown
        }
        let keyLight = keyLight(reference: reference.key, candidate: candidate.key)
        let energyDelta = candidate.energy.flatMap { c in reference.energy.map { c - $0 } }
        let tempo = difference.map { tempoTerm(error: abs($0)) } ?? neutral
        let key = keyTerm(from: reference.key, to: candidate.key)
        let energy = energyTerm(delta: energyDelta)
        return MixFitResult(bpmDifference: difference, usesHalving: halving, tempoLight: tempoLight, keyLight: keyLight,
                            energyDelta: energyDelta,
                            score: tempoWeight * tempo + keyWeight * key + energyWeight * energy)
    }

    /// The key light of `candidate` after `reference`: the Camelot relation of the two keys exactly as the Key column
    /// shows them (green = same key, ±1 or relative; amber = up two, an energy lift; grey = anything else), with
    /// `HarmonicRules`' thresholds, the same verdicts as `HarmonicBadge`. Unknown only when a key is missing.
    ///
    /// No detector-confidence gate: the column prints every detected key, so a light that went dark below some
    /// confidence would contradict the text next to it (two "8A" rows with no verdict). Real songs score far below
    /// `HarmonicBadge.minimumKeyConfidence` (KeyDetector's confidence is its best-vs-runner-up margin, typically
    /// 0.02-0.3 on mastered dance music), and the runner-up is nearly always the relative key or a wheel neighbour,
    /// which reads the same. The confidence still counts where it matters: `keyTerm` discounts an unsure key in the
    /// best-fit score, exactly as the AI DJ ranker does.
    public static func keyLight(reference: MusicalKey?, candidate: MusicalKey?) -> KeyFitLight {
        guard let reference, let candidate else { return .unknown }
        let raw = HarmonicRules.compatibility(from: reference, to: candidate)
        if HarmonicRules.isGood(raw) { return .fits }
        if HarmonicRules.isClash(raw) { return .clashes }
        return .lifts
    }

    /// True when the fit shows no clash and at least one sign that the song mixes (a green or amber tempo, or a
    /// key that fits or lifts). The "Fits deck A / B" chip keeps only these songs.
    public static func fits(_ result: MixFitResult) -> Bool {
        if result.tempoLight == .grey || result.keyLight == .clashes { return false }
        return result.tempoLight == .green || result.tempoLight == .amber
            || result.keyLight == .fits || result.keyLight == .lifts
    }

    static func clamp01(_ x: Double) -> Double {
        guard x.isFinite else { return 0 }
        return min(max(x, 0), 1)
    }
}
