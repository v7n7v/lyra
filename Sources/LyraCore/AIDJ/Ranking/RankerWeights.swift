import Foundation

/// The per-genre weight vector of the ranker's weighted sum (novelty is a multiplier, not a weight).
/// Always kept non-negative, each within `minimum...maximum`, and summing to 1 (`projected()`).
public struct RankerWeights: Codable, Sendable, Equatable {
    public static let minimum = 0.02
    public static let maximum = 0.6
    public static let featureCount = 7

    public var popularity: Double
    public var energyFit: Double
    public var artistSpacing: Double
    public var tempoFit: Double
    public var eraBalance: Double
    public var feedback: Double
    public var keyFit: Double

    /// Documented defaults: popularity .30, energyFit .20, artistSpacing .15, tempoFit .10, eraBalance .10,
    /// feedback .10, keyFit .05.
    public init(popularity: Double = 0.30, energyFit: Double = 0.20, artistSpacing: Double = 0.15,
                tempoFit: Double = 0.10, eraBalance: Double = 0.10, feedback: Double = 0.10, keyFit: Double = 0.05) {
        self.popularity = popularity
        self.energyFit = energyFit
        self.artistSpacing = artistSpacing
        self.tempoFit = tempoFit
        self.eraBalance = eraBalance
        self.feedback = feedback
        self.keyFit = keyFit
    }

    /// Weights in the order popularity, energyFit, artistSpacing, tempoFit, eraBalance, feedback, keyFit.
    public var vector: [Double] {
        [popularity, energyFit, artistSpacing, tempoFit, eraBalance, feedback, keyFit]
    }

    public init(vector v: [Double]) {
        let d = RankerWeights()
        func at(_ i: Int, _ fallback: Double) -> Double { i < v.count && v[i].isFinite ? v[i] : fallback }
        self.init(popularity: at(0, d.popularity), energyFit: at(1, d.energyFit), artistSpacing: at(2, d.artistSpacing),
                  tempoFit: at(3, d.tempoFit), eraBalance: at(4, d.eraBalance), feedback: at(5, d.feedback),
                  keyFit: at(6, d.keyFit))
    }

    public var sum: Double { vector.reduce(0, +) }

    /// The closest valid vector: every weight within `minimum...maximum` and the total exactly 1
    /// (found by shifting all weights by one common offset and clamping, solved by bisection).
    public func projected() -> RankerWeights {
        RankerWeights(vector: Self.project(vector))
    }

    static func project(_ raw: [Double]) -> [Double] {
        let lo = minimum, hi = maximum
        let values = raw.map { $0.isFinite ? $0 : 0.0 }
        // Already valid (the common case): keep the exact values.
        if values.allSatisfy({ $0 >= lo && $0 <= hi }), abs(values.reduce(0, +) - 1) < 1e-12 { return values }
        func total(_ offset: Double) -> Double { values.reduce(0) { $0 + min(max($1 + offset, lo), hi) } }
        var a = -1.0, b = 1.0
        for _ in 0..<80 {
            let mid = (a + b) / 2
            if total(mid) < 1 { a = mid } else { b = mid }
        }
        let offset = (a + b) / 2
        return values.map { min(max($0 + offset, lo), hi) }
    }

    /// True when every weight is finite, inside the clamp range, and the total is 1 (within `tolerance`).
    public func isValid(tolerance: Double = 1e-6) -> Bool {
        vector.allSatisfy { $0.isFinite && $0 >= Self.minimum - tolerance && $0 <= Self.maximum + tolerance }
            && abs(sum - 1) <= tolerance
    }
}

/// Small deterministic generator (SplitMix64) for reproducible exploration in tests and replays.
public struct RankerSeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
