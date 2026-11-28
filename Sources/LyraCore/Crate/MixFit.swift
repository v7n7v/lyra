import Foundation

// Overhaul ownership: E2 (wave 1). Scaffold placeholder for the shared fit scoring (crate plan §5 "Fit scoring").
// FROZEN signature: `MixFit.evaluate(_:against:)`. E2 moves the AI DJ ranker's tempo, key and energy terms here
// so the crate and the ranker always agree, and makes `CandidateRanker` call it.

public enum MixFit {
    /// How well `candidate` mixes after `reference` (the playing song).
    public static func evaluate(_ candidate: MixFitTrack, against reference: MixFitTrack) -> MixFitResult {
        var difference: Double?
        var halving = false
        if let c = candidate.bpm, let r = reference.bpm {
            let options: [(Double, Bool)] = [(c, false), (c * 2, true), (c / 2, true)]
            let best = options.min { abs($0.0 - r) < abs($1.0 - r) } ?? (c, false)
            difference = (best.0 - r) / r
            halving = best.1
        }
        let tempoLight: TempoFitLight
        if let d = difference.map(abs) {
            tempoLight = d <= TempoFitLight.greenWithin ? .green : (d <= TempoFitLight.amberWithin ? .amber : .grey)
        } else {
            tempoLight = .unknown
        }
        let keyLight: KeyFitLight
        switch HarmonicBadge.compatibility(onAir: reference.key, candidate: candidate.key) {
        case .match: keyLight = .fits
        case .boost: keyLight = .lifts
        case .clash: keyLight = .clashes
        case .unknown: keyLight = .unknown
        }
        let energyDelta = candidate.energy.flatMap { c in reference.energy.map { c - $0 } }
        let tempoScore = difference.map { max(0, 1 - abs($0) / 0.08) } ?? 0.5
        let keyScore: Double = keyLight == .fits ? 1 : (keyLight == .lifts ? 0.7 : (keyLight == .clashes ? 0.2 : 0.5))
        let energyScore = energyDelta.map { max(0, 1 - abs($0)) } ?? 0.5
        return MixFitResult(bpmDifference: difference, usesHalving: halving, tempoLight: tempoLight, keyLight: keyLight,
                            energyDelta: energyDelta, score: 0.5 * tempoScore + 0.35 * keyScore + 0.15 * energyScore)
    }
}
