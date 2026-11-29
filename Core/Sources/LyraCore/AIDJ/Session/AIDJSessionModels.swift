import Foundation

// B5: value types the AI DJ session publishes to its UI, and the pure arc math behind the energy curve.

/// A song the co-pilot proposes. Approving it queues it; swapping or removing it teaches the ranker.
public struct AIDJProposal: Identifiable, Equatable, Sendable {
    public var candidate: TrackCandidate
    /// Why the AI (or the ranking) picked it. Untrusted model text, length-capped.
    public var reason: String
    /// How to mix into it, when the planner said.
    public var transitionNote: String?
    public var features: RankerFeatures
    public var score: Double

    public var id: String { candidate.videoID }

    public init(candidate: TrackCandidate, reason: String, transitionNote: String? = nil,
                features: RankerFeatures = RankerFeatures(), score: Double = 0) {
        self.candidate = candidate
        self.reason = String(reason.prefix(300))
        self.transitionNote = transitionNote.map { String($0.prefix(300)) }
        self.features = features
        self.score = score
    }
}

/// One line in the DJ notes.
public struct AIDJNote: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        /// "Why this song".
        case song
        /// "Why this transition".
        case transition
        /// The AI was unavailable or over budget; the ranking carried on.
        case fallback
        /// Anything else worth saying (feedback taken, set length reached).
        case info
    }

    public let id: UUID
    public let at: Date
    public let kind: Kind
    public let text: String

    public init(id: UUID = UUID(), at: Date = Date(), kind: Kind, text: String) {
        self.id = id
        self.at = at
        self.kind = kind
        self.text = String(text.prefix(400))
    }
}

/// The song that is on air.
public struct AIDJNowPlaying: Equatable, Sendable {
    public var videoID: String?
    public var title: String
    public var artist: String
    /// True for songs the AI DJ picked; false for songs the user queued themselves.
    public var isAIPick: Bool

    public init(videoID: String?, title: String, artist: String, isAIPick: Bool) {
        self.videoID = videoID
        self.title = title
        self.artist = artist
        self.isAIPick = isAIPick
    }
}

/// Logging that also frames a whole session (JSONL file per session). `AIDJDecisionLog` adopts it
/// when the log package provides begin/end; any other log just receives `log()` calls.
@MainActor
public protocol AIDJSessionLogging: AIDJDecisionLogging {
    func beginSession(_ request: AIDJSessionRequest)
    func endSession()
}

/// Energy-arc and set-position math (pure).
public enum AIDJArcMath {
    /// Endless sets cycle every 60 minutes.
    public static let endlessCycleSeconds: Double = 3600

    /// 0...1 through the set. Finite sets stop at 1; endless sets cycle through the arc every 60 minutes.
    public static func fraction(elapsedSeconds: Double, lengthMinutes: Int) -> Double {
        let elapsed = elapsedSeconds.isFinite ? max(0, elapsedSeconds) : 0
        if lengthMinutes <= 0 {
            return elapsed.truncatingRemainder(dividingBy: endlessCycleSeconds) / endlessCycleSeconds
        }
        return min(1, elapsed / (Double(lengthMinutes) * 60))
    }

    /// The segment that covers `position` (the nearest one when none does).
    public static func segment(at position: Double, in arc: [SetArcSegment]) -> SetArcSegment? {
        guard !arc.isEmpty else { return nil }
        if let hit = arc.first(where: { position >= $0.start && position <= $0.end }) { return hit }
        return arc.min { distance(position, $0) < distance(position, $1) }
    }

    private static func distance(_ position: Double, _ s: SetArcSegment) -> Double {
        position < s.start ? s.start - position : position - s.end
    }

    /// Target energy (1...10) at `position`: the planner's arc when there is one, else the genre's curve.
    public static func targetEnergy(arc: [SetArcSegment], profile: GenreProfile, position: Double) -> Double {
        let p = position.isFinite ? min(max(position, 0), 1) : 0
        if let s = segment(at: p, in: arc) { return clamp(s.targetEnergy) }
        return interpolate(profile.energyArc, at: p)
    }

    /// Points for the energy-curve strip: the planner's arc as steps, else the genre curve.
    public static func curve(arc: [SetArcSegment], profile: GenreProfile?) -> [ArcPoint] {
        if !arc.isEmpty {
            return arc.sorted { $0.start < $1.start }.flatMap {
                [ArcPoint(position: min(max($0.start, 0), 1), energy: clamp($0.targetEnergy)),
                 ArcPoint(position: min(max($0.end, 0), 1), energy: clamp($0.targetEnergy))]
            }
        }
        guard let profile, !profile.energyArc.isEmpty else {
            return [ArcPoint(position: 0, energy: 5), ArcPoint(position: 1, energy: 5)]
        }
        return profile.energyArc.sorted { $0.position < $1.position }
    }

    static func interpolate(_ points: [ArcPoint], at position: Double) -> Double {
        let sorted = points.sorted { $0.position < $1.position }
        guard let first = sorted.first, let last = sorted.last else { return 5 }
        if position <= first.position { return clamp(first.energy) }
        if position >= last.position { return clamp(last.energy) }
        for (a, b) in zip(sorted, sorted.dropFirst()) where position >= a.position && position <= b.position {
            let span = b.position - a.position
            guard span > 0 else { return clamp(b.energy) }
            return clamp(a.energy + (b.energy - a.energy) * (position - a.position) / span)
        }
        return 5
    }

    static func clamp(_ energy: Double) -> Double { energy.isFinite ? min(max(energy, 1), 10) : 5 }
}
