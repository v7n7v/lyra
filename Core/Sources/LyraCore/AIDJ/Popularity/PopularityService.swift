import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Popularity signals from the YouTube Data API and Last.fm, merged per video and cached for 7 days.
/// A source whose key is missing is skipped silently. Nothing here throws, and a key never reaches a
/// log, an error, the cache or any output: keys are used only to build request URLs.
public final class PopularityService: PopularityProviding, @unchecked Sendable {
    /// Last.fm lookups per `signals` call (each costs a request; the rest are picked up on a later call).
    static let maxLastFMLookupsPerCall = 40
    static let lastFMRequestsPerSecond = 4.0
    static let backoffAfterQuotaError: TimeInterval = 3_600
    static let backoffAfterRateLimit: TimeInterval = 60

    private let secrets: any AISecretStore
    private let cache: PopularityCache
    private let transport: any PopularityHTTPTransport
    private let now: @Sendable () -> Date
    private let limiter: RequestRateLimiter
    private let lock = NSLock()
    private var youtubeBlockedUntil = Date.distantPast
    private var lastFMBlockedUntil = Date.distantPast

    public convenience init(secrets: any AISecretStore,
                            cacheURL: URL = LyraPaths.applicationSupport.appendingPathComponent("ai_cache.json")) {
        // The store is shared with the resolver (same file), so neither overwrites the other's section.
        self.init(secrets: secrets, store: AIDJCacheStore.shared(at: cacheURL), transport: URLSessionPopularityTransport())
    }

    /// Test seam: a private store with an injected clock.
    convenience init(secrets: any AISecretStore, cacheURL: URL, transport: any PopularityHTTPTransport,
                     now: @escaping @Sendable () -> Date,
                     sleep: (@Sendable (TimeInterval) async -> Void)? = nil) {
        self.init(secrets: secrets, store: AIDJCacheStore(url: cacheURL, now: now), transport: transport, now: now, sleep: sleep)
    }

    init(secrets: any AISecretStore, store: AIDJCacheStore, transport: any PopularityHTTPTransport,
         now: @escaping @Sendable () -> Date = { Date() },
         sleep: (@Sendable (TimeInterval) async -> Void)? = nil) {
        self.secrets = secrets
        self.cache = PopularityCache(store: store)
        self.transport = transport
        self.now = now
        let clock: @Sendable () -> TimeInterval = { now().timeIntervalSince1970 }
        if let sleep {
            self.limiter = RequestRateLimiter(minInterval: 1 / Self.lastFMRequestsPerSecond, now: clock, sleep: sleep)
        } else {
            self.limiter = RequestRateLimiter(minInterval: 1 / Self.lastFMRequestsPerSecond, now: clock)
        }
    }

    // MARK: PopularityProviding

    public func signals(for candidates: [TrackCandidate]) async -> [String: PopularitySignals] {
        var order: [String] = []
        var titles: [String: (artist: String, title: String)] = [:]
        for c in candidates where SearchRow.isValidVideoID(c.videoID) && titles[c.videoID] == nil {
            order.append(c.videoID)
            titles[c.videoID] = (c.artist, c.title)
        }
        guard !order.isEmpty else { return Dictionary(candidates.map { ($0.videoID, PopularitySignals()) }, uniquingKeysWith: { a, _ in a }) }

        let youtubeKey = key(.youtubeDataAPI)
        let lastFMKey = key(.lastFM)

        var entries: [String: SignalCacheEntry] = [:]
        for id in order { if let e = cache.entry(forVideoID: id) { entries[id] = e } }
        var dirty: [String: SignalCacheEntry] = [:]
        let stamp = now()

        // YouTube Data API: one call per 50 videos.
        if let youtubeKey {
            let needed = order.filter { !(entries[$0]?.youtubeChecked ?? false) }
            for batch in YouTubeDataAPIClient.batches(of: needed) {
                if Task.isCancelled || isBlocked(youtube: true) { break }
                guard let request = YouTubeDataAPIClient.videosRequest(ids: batch, key: youtubeKey),
                      let response = try? await transport.send(request) else { continue }
                guard response.status == 200 else {
                    if response.status == 403 || response.status == 429 { block(youtube: true, for: Self.backoffAfterQuotaError) }
                    continue
                }
                let parsed = YouTubeDataAPIClient.parseVideos(response.data)
                for id in batch {
                    var entry = entries[id] ?? SignalCacheEntry(storedAt: stamp)
                    if let stats = parsed[id] {
                        var fresh = PopularitySignals(youtubeViews: stats.views, youtubeLikes: stats.likes, fetchedAt: stamp)
                        fresh = fresh.merged(with: entry.signals)
                        entry.signals = fresh
                    }
                    // A video missing from the answer is private or removed: remember that it was asked.
                    entry.youtubeChecked = true
                    entry.storedAt = stamp
                    entries[id] = entry
                    dirty[id] = entry
                }
            }
        }

        // Last.fm: one track.getInfo per song, at most 4 requests a second.
        if let lastFMKey {
            var lookups = 0
            lookupLoop: for id in order where !(entries[id]?.lastFMChecked ?? false) {
                if Task.isCancelled || isBlocked(youtube: false) || lookups >= Self.maxLastFMLookupsPerCall { break }
                guard let meta = titles[id],
                      let request = LastFMClient.trackInfoRequest(artist: meta.artist, title: meta.title, key: lastFMKey) else { continue }
                lookups += 1
                await limiter.acquire()
                guard let response = try? await transport.send(request) else { continue }
                if response.status == 429 { block(youtube: false, for: Self.backoffAfterRateLimit); break }
                guard response.status == 200 else { continue }

                var entry = entries[id] ?? SignalCacheEntry(storedAt: stamp)
                switch LastFMClient.parseTrackInfo(response.data) {
                case .value(let info):
                    let fresh = PopularitySignals(lastFMListeners: info.listeners, lastFMPlaycount: info.playcount, fetchedAt: stamp)
                    entry.signals = fresh.merged(with: entry.signals)
                    entry.lastFMChecked = true
                case .notFound:
                    entry.lastFMChecked = true
                case .failure(let rateLimited):
                    if rateLimited { block(youtube: false, for: Self.backoffAfterRateLimit); break lookupLoop }
                    continue
                }
                entry.storedAt = stamp
                entries[id] = entry
                dirty[id] = entry
            }
        }

        cache.store(dirty)

        var result: [String: PopularitySignals] = [:]
        for c in candidates { result[c.videoID] = entries[c.videoID]?.signals ?? PopularitySignals() }
        return result
    }

    public func topTracks(tag: String, limit: Int) async -> [SongQuery] {
        let cleanTag = ResolverText.cleanField(tag, max: 80)
        guard limit > 0, !cleanTag.isEmpty, let lastFMKey = key(.lastFM) else { return [] }
        let capped = min(limit, 100)
        let cacheKey = cleanTag.lowercased() + "|" + String(capped)
        if let cached = cache.tagList(cacheKey) { return Array(cached.prefix(limit)) }
        guard !isBlocked(youtube: false), let request = LastFMClient.topTracksRequest(tag: cleanTag, limit: capped, key: lastFMKey) else { return [] }
        await limiter.acquire()
        guard let response = try? await transport.send(request) else { return [] }
        if response.status == 429 { block(youtube: false, for: Self.backoffAfterRateLimit) }
        guard response.status == 200 else { return [] }
        switch LastFMClient.parseTopTracks(response.data, limit: capped) {
        case .value(let queries):
            if !queries.isEmpty { cache.storeTagList(queries, for: cacheKey) }
            return Array(queries.prefix(limit))
        case .notFound:
            return []
        case .failure(let rateLimited):
            if rateLimited { block(youtube: false, for: Self.backoffAfterRateLimit) }
            return []
        }
    }

    // MARK: Helpers

    private func key(_ account: AISecretAccount) -> String? {
        guard let value = secrets.secret(for: account) else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func isBlocked(youtube: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return now() < (youtube ? youtubeBlockedUntil : lastFMBlockedUntil)
    }

    private func block(youtube: Bool, for seconds: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        let until = now().addingTimeInterval(seconds)
        if youtube { youtubeBlockedUntil = until } else { lastFMBlockedUntil = until }
    }
}
