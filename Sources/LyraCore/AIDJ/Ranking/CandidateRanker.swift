import Foundation

// B3 owns this file. SCAFFOLD PLACEHOLDER: B3 implements features, weights and feedback learning.

@MainActor
public final class CandidateRanker: CandidateRanking {
    public let storageURL: URL

    /// Default: ~/Library/Application Support/Lyra/ai_ranker.json
    public init(storageURL: URL = LyraPaths.applicationSupport.appendingPathComponent("ai_ranker.json")) {
        self.storageURL = storageURL
    }

    public func rank(_ candidates: [TrackCandidate], context: RankingContext) -> [RankedCandidate] {
        candidates.map { RankedCandidate(candidate: $0, features: RankerFeatures(), score: 0) }
    }
    public func learn(from event: AIDJFeedbackEvent, features: RankerFeatures, genre: AIDJGenre) {}
    public func resetLearning(genre: AIDJGenre?) {}
}
