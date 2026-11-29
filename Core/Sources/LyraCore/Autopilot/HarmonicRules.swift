import Foundation

/// Camelot-wheel harmonic compatibility for the autopilot planner.
///
/// Compatibility is **directional**: it answers "how well does `incoming` follow
/// `outgoing`?". The ±2 relations are asymmetric on purpose (moving up two Camelot
/// steps is the classic "energy boost", moving down is a drop).
public enum HarmonicRules {
    /// At or above this the pair is harmonically safe for long blends.
    public static let goodThreshold: Double = 0.85
    /// Below this the pair is a key clash: keep melodic overlap short or avoid blending.
    public static let clashThreshold: Double = 0.6
    /// Neutral value used when a key is unknown or the detector is not confident.
    public static let unknownCompatibility: Double = 0.65
    /// Detector confidence at (or above) which a key is fully trusted.
    public static let trustedKeyConfidence: Double = 0.6

    /// Raw Camelot compatibility in 0...1 for `outgoing` -> `incoming`.
    ///
    /// - same key 1.0
    /// - ±1 on the wheel (same letter) 0.9
    /// - relative major/minor (same number, other letter) 0.85
    /// - +2 (energy boost) 0.6, -2 0.5
    /// - everything else <= 0.2
    public static func compatibility(from outgoing: MusicalKey, to incoming: MusicalKey) -> Double {
        let diff = ((incoming.camelotNumber - outgoing.camelotNumber) % 12 + 12) % 12
        let circular = min(diff, 12 - diff)
        if outgoing.isMinor == incoming.isMinor {
            switch diff {
            case 0: return 1.0
            case 1, 11: return 0.9
            case 2: return 0.6
            case 10: return 0.5
            default:
                // 3...9 steps away: low and decreasing towards the tritone.
                return [0.0, 0.0, 0.0, 0.2, 0.15, 0.1, 0.05][circular]
            }
        }
        if diff == 0 { return 0.85 }   // relative major/minor
        // Cross-letter and not relative: always poor.
        return [0.0, 0.2, 0.15, 0.1, 0.05, 0.05, 0.0][circular]
    }

    /// Compatibility that accounts for unknown or low-confidence keys by pulling the
    /// raw value towards `unknownCompatibility`. Never overstates what the detector knows.
    public static func effectiveCompatibility(from outgoing: MusicalKey?, to incoming: MusicalKey?) -> Double {
        guard let outgoing, let incoming else { return unknownCompatibility }
        let raw = compatibility(from: outgoing, to: incoming)
        let trust = min(1.0, min(outgoing.confidence, incoming.confidence) / trustedKeyConfidence)
        return unknownCompatibility + (raw - unknownCompatibility) * trust
    }

    public static func isClash(_ compatibility: Double) -> Bool { compatibility < clashThreshold }
    public static func isGood(_ compatibility: Double) -> Bool { compatibility >= goodThreshold }

    /// A suggested ±1 semitone shift of the incoming track.
    public struct KeyShiftSuggestion: Sendable, Equatable {
        /// Semitones to shift the incoming track (+1 or -1).
        public var semitones: Int
        public var originalCompatibility: Double
        public var resultingCompatibility: Double
    }

    /// Suggests shifting the incoming track by ±1 semitone when that raises the
    /// compatibility to >= 0.85. Returns nil when the pair is already compatible,
    /// when no single semitone helps, or when either key is below
    /// `trustedKeyConfidence` (never key-shift on a guess).
    public static func keyShiftSuggestion(outgoing: MusicalKey, incoming: MusicalKey) -> KeyShiftSuggestion? {
        guard outgoing.confidence >= trustedKeyConfidence, incoming.confidence >= trustedKeyConfidence else { return nil }
        let original = compatibility(from: outgoing, to: incoming)
        guard original < goodThreshold else { return nil }
        var best: KeyShiftSuggestion?
        for shift in [-1, 1] {
            let shifted = compatibility(from: outgoing, to: incoming.transposed(by: shift))
            guard shifted >= goodThreshold else { continue }
            if best == nil || shifted > best!.resultingCompatibility {
                best = KeyShiftSuggestion(semitones: shift, originalCompatibility: original, resultingCompatibility: shifted)
            }
        }
        return best
    }

    /// Dense 24x24 lookup (index = outgoingCode * 24 + incomingCode) for the hot ordering loops.
    /// Code = (camelotNumber - 1) * 2 + (isMinor ? 1 : 0).
    static let table: [Double] = {
        var out = [Double](repeating: 0, count: 24 * 24)
        for a in 0..<24 {
            for b in 0..<24 {
                out[a * 24 + b] = compatibility(from: key(code: a), to: key(code: b))
            }
        }
        return out
    }()

    static func code(of key: MusicalKey) -> Int { (key.camelotNumber - 1) * 2 + (key.isMinor ? 1 : 0) }

    private static func key(code: Int) -> MusicalKey {
        let number = code / 2 + 1
        let minor = code % 2 == 1
        // Find the pitch class that maps to this Camelot position.
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor)
            if k.camelotNumber == number { return k }
        }
        return MusicalKey(pitchClass: 0, isMinor: minor)
    }
}
