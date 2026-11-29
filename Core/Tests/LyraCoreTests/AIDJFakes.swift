import Foundation
@testable import LyraCore

// Shared AI DJ test fakes (scaffold, orchestrator-owned). Packages may add their own fakes in their own test files.

/// Returns scripted JSON responses in order (the last one repeats), or throws `error` when set.
final class FakeAIProvider: AIProvider, @unchecked Sendable {
    let config: AIProviderConfig
    private let lock = NSLock()
    private var responses: [String]
    var error: AIProviderError?
    var usagePerCall = AIUsage(inputTokens: 1000, outputTokens: 200)
    private(set) var requests: [AIRequest] = []

    init(responses: [String] = ["{}"], config: AIProviderConfig = AIProviderConfig(kind: .custom, baseURL: "https://example.invalid/v1", model: "fake")) {
        self.responses = responses
        self.config = config
    }

    func complete(_ request: AIRequest) async throws -> AIResponse {
        let (err, text) = lock.withLock { () -> (AIProviderError?, String) in
            requests.append(request)
            return (error, responses.count > 1 ? responses.removeFirst() : (responses.first ?? "{}"))
        }
        if let err { throw err }
        return AIResponse(json: Data(text.utf8), usage: usagePerCall, model: config.model)
    }
}

final class FakeSecretStore: AISecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    init(_ values: [AISecretAccount: String] = [:]) {
        for (k, v) in values { self.values[k.account] = v }
    }
    func secret(for account: AISecretAccount) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[account.account]
    }
    func setSecret(_ value: String?, for account: AISecretAccount) throws {
        lock.lock(); defer { lock.unlock() }
        values[account.account] = value
    }
}

/// Resolves queries from a fixed table keyed by "artist|title" (lowercased).
@MainActor
final class FakeSongResolver: SongResolving {
    var table: [String: TrackCandidate]
    private(set) var queries: [SongQuery] = []
    init(_ candidates: [TrackCandidate] = []) {
        table = Dictionary(candidates.map { ("\($0.artist.lowercased())|\($0.title.lowercased())", $0) }, uniquingKeysWith: { a, _ in a })
    }
    func resolve(_ query: SongQuery) async throws -> TrackCandidate? {
        queries.append(query)
        return table["\(query.artist.lowercased())|\(query.title.lowercased())"]
    }
}

final class FakePopularity: PopularityProviding, @unchecked Sendable {
    var signalsByID: [String: PopularitySignals]
    var top: [SongQuery]
    init(signals: [String: PopularitySignals] = [:], top: [SongQuery] = []) {
        signalsByID = signals
        self.top = top
    }
    func signals(for candidates: [TrackCandidate]) async -> [String: PopularitySignals] {
        signalsByID.filter { id, _ in candidates.contains { $0.videoID == id } }
    }
    func topTracks(tag: String, limit: Int) async -> [SongQuery] { Array(top.prefix(limit)) }
}

@MainActor
final class FakeDecisionLog: AIDJDecisionLogging {
    private(set) var decisions: [AIDJDecision] = []
    func log(_ decision: AIDJDecision) { decisions.append(decision) }
}

enum AIDJFixtures {
    /// Eleven-character fake video IDs.
    static func videoID(_ n: Int) -> String { String(format: "vid%08d", n) }

    static func candidate(_ n: Int, artist: String = "Artist", plays: Int64? = nil, year: Int? = nil,
                          energy: Double? = nil, bpm: Double? = nil) -> TrackCandidate {
        TrackCandidate(videoID: videoID(n), title: "Song \(n)", artist: "\(artist) \(n % 7)", durationSeconds: 210,
                       year: year, popularity: PopularitySignals(youtubePlays: plays),
                       estimatedEnergy: energy, estimatedBPM: bpm)
    }
}
