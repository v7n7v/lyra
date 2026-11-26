import Foundation
import LyraCore

// OWNER: Phase B / B1. Public API frozen by the orchestrator; implementation is a stub.

/// Analyzes tracks (offline for local files, live for streams) and caches results in CueStore.
@MainActor
public final class AnalysisService: AutopilotAnalysisProviding {
    /// Set by the app: the current track time (seconds) of a deck, used to place a
    /// live beat estimate on the track's timeline. nil when the deck has nothing loaded.
    public var trackPositionProvider: ((DeckID) -> Double?)?

    public init(cueStore: CueStore, engine: DualDeckAudioEngine) {}

    public func cachedAnalysis(for item: QueueItem) -> TrackAnalysis? { nil }
    public func analyze(_ item: QueueItem) async -> TrackAnalysis? { nil }
    public func liveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis? { nil }
}
