import Foundation

// MARK: - Planner inputs

/// A track as the autopilot planner sees it.
public struct PlannerTrack: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var artist: String
    public var durationSeconds: Double
    public var analysis: TrackAnalysis?

    public init(id: String, title: String, artist: String, durationSeconds: Double, analysis: TrackAnalysis? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.analysis = analysis
    }
}

/// Where the set's energy should go over its length.
public enum EnergyArc: String, Codable, Sendable {
    case steady
    case build
    case peakThenCool
}

// MARK: - Score

/// Pair score with every component exposed for debugging and UI. All components are
/// 0...1 where 1 is best.
public struct TransitionScore: Sendable, Equatable {
    /// Tempo closeness (half/double-time aware).
    public var tempo: Double
    /// Camelot compatibility of outgoing -> incoming (unknown keys are neutral).
    public var harmonic: Double
    /// How well the energy step matches the arc's target step.
    public var energy: Double
    /// 1 - vocal clash risk (outgoing outro vocals x incoming intro vocals).
    public var vocal: Double
    /// 1 normally, 0 when the same artist plays back to back.
    public var artist: Double
    /// Weighted sum with the artist-repeat penalty applied, 0...1.
    public var total: Double
    /// Tempo gap in percent after half/double folding, nil when a BPM is unknown.
    public var tempoGapPercent: Double?
    /// 1 = direct match, 2 = incoming is half-time of outgoing (play x2), 0.5 = double-time.
    public var tempoFold: Double
}

public enum TransitionScorer {
    public struct Weights: Sendable, Equatable {
        public var tempo: Double = 0.30
        public var harmonic: Double = 0.30
        public var energy: Double = 0.20
        public var vocal: Double = 0.20
        /// Total is multiplied by this when the same artist repeats.
        public var artistRepeatMultiplier: Double = 0.5
        public init() {}
    }

    /// Scores `from` -> `to`.
    /// - Parameter progress: 0...1 position in the set (matters for `.peakThenCool`).
    public static func score(from: PlannerTrack, to: PlannerTrack, arc: EnergyArc = .steady,
                             progress: Double = 0.5, weights: Weights = Weights()) -> TransitionScore {
        let a = TrackFeatures(from)
        let b = TrackFeatures(to)
        let target = targetEnergyStep(arc: arc, progress: progress)
        return components(a, b, energyTarget: target, sameArtist: a.sameArtist(as: b), weights: weights)
    }

    /// The energy step (in 1...10 score units) the arc wants at this point of the set.
    public static func targetEnergyStep(arc: EnergyArc, progress: Double) -> Double {
        switch arc {
        case .steady: return 0
        case .build: return 0.6
        case .peakThenCool: return progress < 0.6 ? 0.8 : -0.9
        }
    }

    // MARK: Internals

    static func components(_ a: TrackFeatures, _ b: TrackFeatures, energyTarget: Double, sameArtist: Bool,
                           weights: Weights) -> TransitionScore {
        // Tempo
        var tempo = 0.5
        var gapPercent: Double?
        var fold = 1.0
        if a.bpm > 0, b.bpm > 0 {
            let match = tempoMatch(outgoing: a.bpm, incoming: b.bpm)
            fold = match.fold
            gapPercent = match.gap * 100
            tempo = max(0, 1 - max(0, match.gap - 0.01) / 0.11)
            if match.fold != 1 { tempo *= 0.85 }   // half/double-time pairs can't be beat-matched 1:1
        }

        // Harmonic
        var harmonic = HarmonicRules.unknownCompatibility
        if a.keyCode >= 0, b.keyCode >= 0 {
            let raw = HarmonicRules.table[a.keyCode * 24 + b.keyCode]
            let trust = min(1.0, min(a.keyConfidence, b.keyConfidence) / HarmonicRules.trustedKeyConfidence)
            harmonic = HarmonicRules.unknownCompatibility + (raw - HarmonicRules.unknownCompatibility) * trust
        }

        // Energy
        var energy = 0.5
        if a.hasEnergy, b.hasEnergy {
            let delta = b.energy - a.energy
            let err = delta - energyTarget
            energy = exp(-(err * err) / (2 * 1.5 * 1.5))
        }

        // Vocals
        var vocal = 0.75
        if a.hasVocal, b.hasVocal {
            vocal = 1 - min(1, max(0, a.outroVocal * b.introVocal))
        }

        let artist = sameArtist ? 0.0 : 1.0
        var total = weights.tempo * tempo + weights.harmonic * harmonic + weights.energy * energy + weights.vocal * vocal
        if sameArtist { total *= weights.artistRepeatMultiplier }
        return TransitionScore(tempo: tempo, harmonic: harmonic, energy: energy, vocal: vocal, artist: artist,
                               total: min(1, max(0, total)), tempoGapPercent: gapPercent, tempoFold: fold)
    }

    /// Tempo distance after allowing the incoming track to be read as half- or double-time.
    /// `gap` is |incomingEffective / outgoing - 1|; the direct reading wins ties.
    static func tempoMatch(outgoing: Double, incoming: Double) -> (gap: Double, fold: Double) {
        var bestFold = 1.0
        var bestGap = abs(incoming / outgoing - 1)
        for fold in [2.0, 0.5] {
            let gap = abs(incoming * fold / outgoing - 1)
            if gap + 0.005 < bestGap {
                bestGap = gap
                bestFold = fold
            }
        }
        return (bestGap, bestFold)
    }
}

// MARK: - Per-track features (computed once per track, reused for every pair)

struct TrackFeatures {
    var bpm: Double = 0
    var keyCode: Int = -1
    var keyConfidence: Double = 0
    var energy: Double = 0
    var hasEnergy = false
    var introVocal: Double = 0
    var outroVocal: Double = 0
    var hasVocal = false
    var artistKey: String = ""

    init(_ track: PlannerTrack) {
        if let grid = track.analysis?.grid, grid.bpm > 0 { bpm = grid.bpm }
        if let key = track.analysis?.key {
            keyCode = HarmonicRules.code(of: key)
            keyConfidence = key.confidence
        }
        if let profile = track.analysis?.energy {
            energy = profile.score
            hasEnergy = true
            let v = profile.vocalPresence
            if !v.isEmpty {
                let n = min(8, v.count)
                introVocal = Double(v.prefix(n).reduce(0, +)) / Double(n)
                outroVocal = Double(v.suffix(n).reduce(0, +)) / Double(n)
                hasVocal = true
            }
        }
        let normalized = track.artist.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.isEmpty, normalized != "unknown", normalized != "unknown artist" {
            artistKey = normalized
        }
    }

    func sameArtist(as other: TrackFeatures) -> Bool {
        !artistKey.isEmpty && artistKey == other.artistKey
    }
}
