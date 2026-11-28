import Foundation

// Overhaul ownership: E1 (wave 1). Scaffold placeholders for the continuation that replaces `QueueRefill`, the
// offline genre inference and the AI DJ key status. FROZEN: the type names and initializers below, and the
// protocol conformances; E1 replaces the bodies.

/// Genre inference without an AI key: tags, known artists and script (Ethiopic). Placeholder: knows nothing.
public struct AIDJOfflineGenreInference: AIDJGenreInferring {
    public init() {}

    public func inferGenre(from recent: [AIDJRecentPlay]) async -> AIDJGenreGuess { .unknown }
}

/// Picks songs when the queue runs dry. Placeholder: today's never-dry refill (`QueueRefill.suggest`), so the
/// behaviour is unchanged until E1 builds the real continuation (pool, ranker and genre gate of a set).
@MainActor
public final class AIDJContinuationEngine: AIDJContinuationProviding {
    public let genreInference: any AIDJGenreInferring
    /// Cached analysis lookup (the app passes its analysis service).
    public var analysis: (QueueItem) -> TrackAnalysis?

    public init(genreInference: any AIDJGenreInferring = AIDJOfflineGenreInference(),
                analysis: @escaping (QueueItem) -> TrackAnalysis? = { _ in nil }) {
        self.genreInference = genreInference
        self.analysis = analysis
    }

    public func continuation(for context: AIDJContinuationContext, limit: Int) async -> AIDJContinuationResult {
        let refill = QueueRefill.Context(
            current: context.recent.last?.item,
            queueItems: context.queueItems,
            playedIDs: context.playedIDs,
            history: context.history.map { QueueRefill.HistoryPlay(item: $0.item, playedAt: $0.playedAt) },
            library: context.library,
            now: context.now
        )
        let items = QueueRefill.suggest(refill, limit: limit, arc: context.mixing.arc, analysis: analysis)
        return AIDJContinuationResult(items: items, genre: .unknown, note: "")
    }
}

extension AIDJKeyStatus {
    /// The key's status from the Autopilot phase (placeholder: what the mixer readout says today). E1 adds the
    /// session phase, the inferred genre and the planned transition ("Ethiopian · mix in 1:25 · echo out").
    public static func make(isOn: Bool, phase: AutopilotPhase, providerAnswers: Bool) -> AIDJKeyStatus {
        guard isOn else { return .off }
        let detail: String
        switch phase {
        case .off: detail = ""
        case .waitingForTracks: detail = "Waiting for songs"
        case .playing(let seconds):
            if let seconds, seconds.isFinite, seconds >= 0 {
                detail = String(format: "mix in %d:%02d", Int(seconds) / 60, Int(seconds) % 60)
            } else {
                detail = "Playing"
            }
        case .preparing(let title): detail = "Next: \(title)"
        case .armed: detail = "Mixing soon"
        case .transitioning: detail = "Mixing"
        case .recovering(let reason): detail = reason
        }
        return AIDJKeyStatus(isOn: true, led: providerAnswers ? .green : .amber, detail: detail)
    }
}
