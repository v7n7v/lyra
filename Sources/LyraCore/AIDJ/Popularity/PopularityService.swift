import Foundation

// B2 owns this file. SCAFFOLD PLACEHOLDER: B2 adds YouTube Data API + Last.fm clients and the cache.

public final class PopularityService: PopularityProviding, @unchecked Sendable {
    public init(secrets: any AISecretStore,
                cacheURL: URL = LyraPaths.applicationSupport.appendingPathComponent("ai_cache.json")) {}

    public func signals(for candidates: [TrackCandidate]) async -> [String: PopularitySignals] { [:] }
    public func topTracks(tag: String, limit: Int) async -> [SongQuery] { [] }
}
