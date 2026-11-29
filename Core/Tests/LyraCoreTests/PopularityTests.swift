#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import LyraCore

/// B2: play-count parsing, the resolver/popularity cache, the YouTube Data API and Last.fm clients,
/// the rate limiter and PopularityService. No test touches the network: every request goes to a fake transport.

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: TimeInterval
    init(_ start: TimeInterval = 1_800_000_000) { t = start }
    var time: TimeInterval { lock.lock(); defer { lock.unlock() }; return t }
    var date: Date { Date(timeIntervalSince1970: time) }
    func advance(_ seconds: TimeInterval) { lock.lock(); t += seconds; lock.unlock() }
}

private final class FakeTransport: PopularityHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    var handler: @Sendable (URLRequest) throws -> (Data, Int)

    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, Int) = { _ in (Data("{}".utf8), 200) }) {
        self.handler = handler
    }

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return log }

    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        lock.withLock { log.append(request) }
        let (data, status) = try handler(request)
        return (data, status)
    }
}

private func queryItems(_ request: URLRequest) -> [String: String] {
    guard let url = request.url, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return [:] }
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

private func tempFile(_ name: String = "ai_cache.json") -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("lyra-popularity-tests-\(UUID().uuidString)")
        .appendingPathComponent(name)
}

private func candidate(_ n: Int, artist: String = "Artist", title: String? = nil) -> TrackCandidate {
    TrackCandidate(videoID: String(format: "vid%08d", n), title: title ?? "Song \(n)", artist: artist)
}

// MARK: - Play counts

final class PlayCountParserTests: XCTestCase {
    func testSuffixesAndWords() {
        XCTAssertEqual(PlayCountParser.parse("1.2B plays"), 1_200_000_000)
        XCTAssertEqual(PlayCountParser.parse("345K views"), 345_000)
        XCTAssertEqual(PlayCountParser.parse("3.4M"), 3_400_000)
        XCTAssertEqual(PlayCountParser.parse("12,345 plays"), 12_345)
        XCTAssertEqual(PlayCountParser.parse("1 play"), 1)
        XCTAssertEqual(PlayCountParser.parse("1 view"), 1)
        XCTAssertEqual(PlayCountParser.parse("1,234,567 views"), 1_234_567)
        XCTAssertEqual(PlayCountParser.parse("2.5k plays"), 2_500)
        XCTAssertEqual(PlayCountParser.parse("987M views"), 987_000_000)
        XCTAssertEqual(PlayCountParser.parse("  12 plays  "), 12)
        XCTAssertEqual(PlayCountParser.parse("5.0M plays"), 5_000_000)
        XCTAssertEqual(PlayCountParser.parse("1.2\u{00A0}B plays"), 1_200_000_000)
    }

    func testRoundingOfFractions() {
        XCTAssertEqual(PlayCountParser.parse("1.23K"), 1_230)
        XCTAssertEqual(PlayCountParser.parse("0.5M"), 500_000)
    }

    func testAnythingElseIsNil() {
        for text in ["", "   ", "plays", "lots of plays", "3:45", "2020", "12", "1.5 plays", "1.2.3M", "12,34 plays",
                     "1,2345 plays", "-5 plays", "1e9 plays", "1.2T plays", "NaN", "1.2B streams", "1.2B plays extra",
                     "99999999999999999999 plays", "1000B plays", "Song • 3:45"] {
            XCTAssertNil(PlayCountParser.parse(text), text)
        }
        XCTAssertNil(PlayCountParser.parse(nil))
        XCTAssertNil(PlayCountParser.parse(String(repeating: "9", count: 100) + " plays"))
    }
}

// MARK: - Cache

final class AIDJCacheTests: XCTestCase {
    private let query = SongQuery(title: "Blinding Lights", artist: "The Weeknd")

    func testResolvedTTLThirtyDaysAndNotFoundThreeDays() {
        let clock = FakeClock()
        let url = tempFile()
        let store = AIDJCacheStore(url: url, now: { clock.date })
        let cache = ResolverCache(store: store)
        let hit = candidate(1)
        let missQuery = SongQuery(title: "Nothing", artist: "Nobody")

        XCTAssertEqual(cache.lookup(query), .miss)
        cache.store(hit, for: query)
        cache.store(nil, for: missQuery)
        XCTAssertEqual(cache.lookup(query), .found(hit))
        XCTAssertEqual(cache.lookup(missQuery), .notFound)

        clock.advance(2.9 * 86_400)
        XCTAssertEqual(cache.lookup(missQuery), .notFound)
        clock.advance(0.2 * 86_400)                        // 3.1 days
        XCTAssertEqual(cache.lookup(missQuery), .miss)
        XCTAssertEqual(cache.lookup(query), .found(hit))

        clock.advance(26.8 * 86_400)                       // 29.9 days
        XCTAssertEqual(cache.lookup(query), .found(hit))
        clock.advance(0.3 * 86_400)                        // 30.2 days
        XCTAssertEqual(cache.lookup(query), .miss)
    }

    func testQueryKeyIgnoresCaseDiacriticsAndNoise() {
        let a = AIDJCacheStore.queryKey(SongQuery(title: "Halo (Official Video)", artist: "Beyoncé"))
        let b = AIDJCacheStore.queryKey(SongQuery(title: "HALO", artist: "beyonce"))
        XCTAssertEqual(a, b)
    }

    func testSignalsTTLSevenDays() {
        let clock = FakeClock()
        let store = AIDJCacheStore(url: tempFile(), now: { clock.date })
        let cache = PopularityCache(store: store)
        cache.store(["vid00000001": SignalCacheEntry(signals: PopularitySignals(youtubeViews: 5), storedAt: clock.date, youtubeChecked: true)])
        XCTAssertEqual(cache.entry(forVideoID: "vid00000001")?.signals.youtubeViews, 5)
        clock.advance(6.9 * 86_400)
        XCTAssertNotNil(cache.entry(forVideoID: "vid00000001"))
        clock.advance(0.2 * 86_400)
        XCTAssertNil(cache.entry(forVideoID: "vid00000001"))
    }

    func testPersistsAcrossInstancesAndSectionsDoNotClobberEachOther() {
        let clock = FakeClock()
        let url = tempFile()
        let first = AIDJCacheStore(url: url, now: { clock.date })
        // Both views share one store, so each write keeps the other section intact.
        ResolverCache(store: first).store(candidate(1), for: query)
        PopularityCache(store: first).store(["vid00000002": SignalCacheEntry(signals: PopularitySignals(youtubeLikes: 9), storedAt: clock.date)])
        PopularityCache(store: first).storeTagList([SongQuery(title: "T", artist: "A")], for: "pop|10")

        let second = AIDJCacheStore(url: url, now: { clock.date })
        XCTAssertEqual(ResolverCache(store: second).lookup(query), .found(candidate(1)))
        XCTAssertEqual(PopularityCache(store: second).entry(forVideoID: "vid00000002")?.signals.youtubeLikes, 9)
        XCTAssertEqual(PopularityCache(store: second).tagList("pop|10")?.first?.title, "T")
    }

    func testSharedStoreIsOnePerPath() {
        let url = tempFile()
        let a = AIDJCacheStore.shared(at: url)
        let b = AIDJCacheStore.shared(at: url)
        XCTAssertTrue(a === b)
        ResolverCache(url: url).store(candidate(3), for: query)
        XCTAssertEqual(PopularityCache(url: url).backing.resolved(forKey: AIDJCacheStore.queryKey(query)), .found(candidate(3)))
    }

    func testCorruptFileStartsEmptyAndRecovers() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{ this is not json".utf8).write(to: url)
        let store = AIDJCacheStore(url: url)
        XCTAssertEqual(ResolverCache(store: store).lookup(query), .miss)
        ResolverCache(store: store).store(candidate(4), for: query)
        XCTAssertEqual(ResolverCache(store: AIDJCacheStore(url: url)).lookup(query), .found(candidate(4)))
    }

    func testTruncatedOrWrongShapeFilesStartEmpty() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        for text in ["", "[]", "null", #"{"version":1,"resolved":"oops"}"#, #"{"resolved":{}}"#] {
            try Data(text.utf8).write(to: url)
            XCTAssertEqual(ResolverCache(store: AIDJCacheStore(url: url)).lookup(query), .miss, text)
        }
    }

    func testOtherVersionIsDiscarded() throws {
        let url = tempFile()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":99,"resolved":{},"signals":{},"tags":{},"fallback":{"day":"","count":0}}"#.utf8).write(to: url)
        let store = AIDJCacheStore(url: url)
        store.storeTagList([], forKey: "x")
        let written = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(written.contains("\"version\":1"))
    }

    func testFileIsVersionedAndExpiredEntriesDropOnLoad() throws {
        let clock = FakeClock()
        let url = tempFile()
        let store = AIDJCacheStore(url: url, now: { clock.date })
        ResolverCache(store: store).store(candidate(5), for: query)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("\"version\":1"))
        clock.advance(40 * 86_400)
        let reloaded = AIDJCacheStore(url: url, now: { clock.date })
        XCTAssertEqual(ResolverCache(store: reloaded).lookup(query), .miss)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains(candidate(5).videoID))
    }

    func testFallbackSearchQuotaPersistsAndResetsDaily() {
        let clock = FakeClock()
        let url = tempFile()
        let store = AIDJCacheStore(url: url, now: { clock.date })
        let cache = ResolverCache(store: store)
        for _ in 0..<50 { XCTAssertTrue(cache.reserveFallbackSearch(limit: 50)) }
        XCTAssertFalse(cache.reserveFallbackSearch(limit: 50))
        XCTAssertEqual(store.fallbackSearchesToday(), 50)

        // A fresh process sees the same count.
        let reloaded = ResolverCache(store: AIDJCacheStore(url: url, now: { clock.date }))
        XCTAssertFalse(reloaded.reserveFallbackSearch(limit: 50))

        clock.advance(86_400)
        XCTAssertTrue(reloaded.reserveFallbackSearch(limit: 50))
        XCTAssertEqual(reloaded.backing.fallbackSearchesToday(), 1)
    }
}

// MARK: - Rate limiter

final class RequestRateLimiterTests: XCTestCase {
    func testSpacesRequestsAtFourPerSecond() async {
        let clock = FakeClock(100)
        let waits = WaitLog()
        let limiter = RequestRateLimiter(minInterval: 0.25, now: { clock.time }, sleep: { seconds in
            waits.add(seconds)
            clock.advance(seconds)
        })
        var starts: [TimeInterval] = []
        for _ in 0..<9 {
            await limiter.acquire()
            starts.append(clock.time)
        }
        for i in 1..<starts.count { XCTAssertGreaterThanOrEqual(starts[i] - starts[i - 1], 0.25 - 1e-9) }
        // No more than four starts in any one-second window.
        for i in 0..<starts.count {
            XCTAssertLessThanOrEqual(starts.filter { $0 >= starts[i] && $0 < starts[i] + 1 }.count, 4)
        }
        XCTAssertEqual(waits.values.count, 8)     // the first call never waits
    }

    func testNoWaitWhenEnoughTimeHasPassed() async {
        let clock = FakeClock(0)
        let waits = WaitLog()
        let limiter = RequestRateLimiter(minInterval: 0.25, now: { clock.time }, sleep: { waits.add($0); clock.advance($0) })
        await limiter.acquire()
        clock.advance(1)
        await limiter.acquire()
        XCTAssertTrue(waits.values.isEmpty)
    }

    func testConcurrentCallersQueueInOrder() async {
        let clock = FakeClock(0)
        let waits = WaitLog()
        // The sleep does not advance the clock, so the reserved slots show up as the waits themselves.
        let limiter = RequestRateLimiter(minInterval: 0.25, now: { clock.time }, sleep: { waits.add($0) })
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 { group.addTask { await limiter.acquire() } }
        }
        XCTAssertEqual(waits.values.sorted(), [0.25, 0.5, 0.75])
    }
}

private final class WaitLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [TimeInterval] = []
    func add(_ v: TimeInterval) { lock.lock(); items.append(v); lock.unlock() }
    var values: [TimeInterval] { lock.lock(); defer { lock.unlock() }; return items }
}

// MARK: - YouTube Data API

final class YouTubeDataAPIClientTests: XCTestCase {
    func testBatchesOfFifty() {
        let ids = (0..<51).map { String(format: "vid%08d", $0) }
        let batches = YouTubeDataAPIClient.batches(of: ids)
        XCTAssertEqual(batches.map(\.count), [50, 1])
        XCTAssertEqual(YouTubeDataAPIClient.batches(of: Array(ids.prefix(50))).count, 1)
        XCTAssertEqual(YouTubeDataAPIClient.batches(of: []).count, 0)
    }

    func testBatchesDropInvalidAndDuplicateIDs() {
        let batches = YouTubeDataAPIClient.batches(of: ["vid00000001", "vid00000001", "bad", "vid00000002"])
        XCTAssertEqual(batches, [["vid00000001", "vid00000002"]])
    }

    func testVideosRequestShape() throws {
        let request = try XCTUnwrap(YouTubeDataAPIClient.videosRequest(ids: ["vid00000001", "vid00000002"], key: "K&Y+1"))
        XCTAssertEqual(request.url?.host, "www.googleapis.com")
        XCTAssertEqual(request.url?.path, "/youtube/v3/videos")
        XCTAssertEqual(request.httpMethod, "GET")
        let q = queryItems(request)
        XCTAssertEqual(q["part"], "statistics")
        XCTAssertEqual(q["id"], "vid00000001,vid00000002")
        XCTAssertEqual(q["key"], "K&Y+1")          // survives encoding intact
        XCTAssertNil(YouTubeDataAPIClient.videosRequest(ids: [], key: "k"))
        XCTAssertNil(YouTubeDataAPIClient.videosRequest(ids: ["vid00000001"], key: ""))
        XCTAssertNil(YouTubeDataAPIClient.videosRequest(ids: (0..<51).map { String(format: "vid%08d", $0) }, key: "k"))
    }

    func testParseVideos() {
        let json = """
        {"items":[
          {"id":"vid00000001","statistics":{"viewCount":"1234567","likeCount":"89"}},
          {"id":"vid00000002","statistics":{"viewCount":"42"}},
          {"id":"vid00000003"},
          {"id":"bad","statistics":{"viewCount":"7"}},
          {"id":"vid00000004","statistics":{"viewCount":"-5","likeCount":"1e3"}}
        ]}
        """
        let stats = YouTubeDataAPIClient.parseVideos(Data(json.utf8))
        XCTAssertEqual(stats["vid00000001"], .init(views: 1_234_567, likes: 89))
        XCTAssertEqual(stats["vid00000002"], .init(views: 42, likes: nil))
        XCTAssertEqual(stats["vid00000003"], .init(views: nil, likes: nil))
        XCTAssertNil(stats["bad"])
        XCTAssertEqual(stats["vid00000004"], .init(views: nil, likes: nil))
        XCTAssertTrue(YouTubeDataAPIClient.parseVideos(Data("nope".utf8)).isEmpty)
        XCTAssertTrue(YouTubeDataAPIClient.parseVideos(Data(#"{"error":{"code":403}}"#.utf8)).isEmpty)
    }

    func testSearchRequestAndParse() throws {
        let request = try XCTUnwrap(YouTubeDataAPIClient.searchRequest(query: "Tilahun Gessesse ትዝታ", key: "KEY"))
        XCTAssertEqual(request.url?.path, "/youtube/v3/search")
        let q = queryItems(request)
        XCTAssertEqual(q["type"], "video")
        XCTAssertEqual(q["videoCategoryId"], "10")
        XCTAssertEqual(q["maxResults"], "5")
        XCTAssertEqual(q["part"], "snippet")
        XCTAssertEqual(q["q"], "Tilahun Gessesse ትዝታ")

        let json = """
        {"items":[
         {"id":{"videoId":"vid00000001"},"snippet":{"title":"Tilahun &amp; Band - Tizita &quot;Live&quot;","channelTitle":"Tilahun Gessesse - Topic"}},
         {"id":{"videoId":"nope"},"snippet":{"title":"Bad","channelTitle":"X"}},
         {"id":{"channelId":"UC1"},"snippet":{"title":"A channel","channelTitle":"X"}}
        ]}
        """
        let rows = YouTubeDataAPIClient.parseSearch(Data(json.utf8))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].title, "Tilahun & Band - Tizita \"Live\"")
        XCTAssertEqual(rows[0].artist, "Tilahun Gessesse")
        XCTAssertEqual(rows[0].shelf, .videos)
    }
}

// MARK: - Last.fm

final class LastFMClientTests: XCTestCase {
    func testTrackInfoRequestShape() throws {
        let request = try XCTUnwrap(LastFMClient.trackInfoRequest(artist: "Mahmoud Ahmed", title: "Ere Mela Mela", key: "SECRET"))
        XCTAssertEqual(request.url?.host, "ws.audioscrobbler.com")
        XCTAssertTrue(request.url?.absoluteString.hasPrefix("https://ws.audioscrobbler.com/2.0/?format=json") ?? false)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Lyra/1.1 (+https://github.com/v7n7v/lyra)")
        let q = queryItems(request)
        XCTAssertEqual(q["format"], "json")
        XCTAssertEqual(q["method"], "track.getInfo")
        XCTAssertEqual(q["artist"], "Mahmoud Ahmed")
        XCTAssertEqual(q["track"], "Ere Mela Mela")
        XCTAssertEqual(q["autocorrect"], "1")
        XCTAssertEqual(q["api_key"], "SECRET")
        XCTAssertNil(LastFMClient.trackInfoRequest(artist: "", title: "x", key: "k"))
        XCTAssertNil(LastFMClient.trackInfoRequest(artist: "a", title: "x", key: ""))
    }

    func testTopTracksRequestClampsLimit() throws {
        let request = try XCTUnwrap(LastFMClient.topTracksRequest(tag: "ethiopian", limit: 500, key: "K"))
        let q = queryItems(request)
        XCTAssertEqual(q["method"], "tag.getTopTracks")
        XCTAssertEqual(q["tag"], "ethiopian")
        XCTAssertEqual(q["limit"], "100")
        XCTAssertNil(LastFMClient.topTracksRequest(tag: "ethiopian", limit: 0, key: "K"))
    }

    func testParseTrackInfo() {
        let ok = #"{"track":{"name":"X","listeners":"12345","playcount":"987654"}}"#
        XCTAssertEqual(LastFMClient.parseTrackInfo(Data(ok.utf8)), .value(.init(listeners: 12_345, playcount: 987_654)))
        let numeric = #"{"track":{"listeners":5,"playcount":6}}"#
        XCTAssertEqual(LastFMClient.parseTrackInfo(Data(numeric.utf8)), .value(.init(listeners: 5, playcount: 6)))
        XCTAssertEqual(LastFMClient.parseTrackInfo(Data(#"{"error":6,"message":"Track not found"}"#.utf8)), .notFound)
        XCTAssertEqual(LastFMClient.parseTrackInfo(Data(#"{"error":29,"message":"Rate limit"}"#.utf8)), .failure(rateLimited: true))
        XCTAssertEqual(LastFMClient.parseTrackInfo(Data(#"{"error":10,"message":"Invalid key"}"#.utf8)), .failure(rateLimited: false))
        XCTAssertEqual(LastFMClient.parseTrackInfo(Data("garbage".utf8)), .failure(rateLimited: false))
        XCTAssertEqual(LastFMClient.parseTrackInfo(Data(#"{"other":1}"#.utf8)), .failure(rateLimited: false))
    }

    func testParseTopTracks() {
        let json = """
        {"tracks":{"track":[
          {"name":"Tizita","artist":{"name":"Tilahun Gessesse"}},
          {"name":"Tizita","artist":{"name":"Tilahun Gessesse"}},
          {"name":"","artist":{"name":"Nobody"}},
          {"name":"Bati","artist":{"name":"Mahmoud Ahmed"}}
        ]}}
        """
        guard case .value(let queries) = LastFMClient.parseTopTracks(Data(json.utf8), limit: 10) else { return XCTFail() }
        XCTAssertEqual(queries.map(\.title), ["Tizita", "Bati"])
        XCTAssertEqual(queries.map(\.artist), ["Tilahun Gessesse", "Mahmoud Ahmed"])

        guard case .value(let limited) = LastFMClient.parseTopTracks(Data(json.utf8), limit: 1) else { return XCTFail() }
        XCTAssertEqual(limited.count, 1)

        let single = #"{"tracks":{"track":{"name":"Solo","artist":{"name":"One"}}}}"#
        guard case .value(let one) = LastFMClient.parseTopTracks(Data(single.utf8), limit: 5) else { return XCTFail() }
        XCTAssertEqual(one.map(\.title), ["Solo"])

        XCTAssertEqual(LastFMClient.parseTopTracks(Data(#"{"error":6}"#.utf8), limit: 5), .notFound)
        XCTAssertEqual(LastFMClient.parseTopTracks(Data("x".utf8), limit: 5), .failure(rateLimited: false))
    }

    func testLongStringsAreCapped() {
        let long = String(repeating: "x", count: 1000)
        let json = #"{"tracks":{"track":[{"name":"\#(long)","artist":{"name":"\#(long)"}}]}}"#
        guard case .value(let queries) = LastFMClient.parseTopTracks(Data(json.utf8), limit: 5) else { return XCTFail() }
        XCTAssertEqual(queries.first?.title.count, 200)
        XCTAssertEqual(queries.first?.artist.count, 200)
    }
}

// MARK: - PopularityService

/// A Data API answer giving every requested video 1000 views and 10 likes.
private func youtubeHandler(_ request: URLRequest) -> (Data, Int) {
    let ids = (queryItems(request)["id"] ?? "").split(separator: ",").map(String.init)
    let items = ids.map { #"{"id":"\#($0)","statistics":{"viewCount":"1000","likeCount":"10"}}"# }
    return (Data(#"{"items":[\#(items.joined(separator: ","))]}"#.utf8), 200)
}

final class PopularityServiceTests: XCTestCase {
    private let ytKey = "YT-SECRET-KEY-123"
    private let lfKey = "LF-SECRET-KEY-456"

    private func service(secrets: [AISecretAccount: String], transport: FakeTransport, clock: FakeClock = FakeClock(),
                         url: URL? = nil) -> PopularityService {
        PopularityService(secrets: FakeSecretStore(secrets), cacheURL: url ?? tempFile(), transport: transport,
                          now: { clock.date }, sleep: { clock.advance($0) })
    }

    func testNoKeysMeansNoCallsAndEmptySignals() async {
        let transport = FakeTransport()
        let s = service(secrets: [:], transport: transport)
        let result = await s.signals(for: [candidate(1), candidate(2)])
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result["vid00000001"], PopularitySignals())
        let top = await s.topTracks(tag: "ethiopian", limit: 10)
        XCTAssertEqual(top, [])
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testBlankKeysCountAsMissing() async {
        let transport = FakeTransport()
        let s = service(secrets: [.youtubeDataAPI: "   ", .lastFM: ""], transport: transport)
        _ = await s.signals(for: [candidate(1)])
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testFiftyOneVideosMakeTwoDataAPICalls() async {
        let transport = FakeTransport { req in youtubeHandler(req) }
        let s = service(secrets: [.youtubeDataAPI: ytKey], transport: transport)
        let candidates = (0..<51).map { candidate($0) }
        let result = await s.signals(for: candidates)

        let requests = transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.map { (queryItems($0)["id"] ?? "").split(separator: ",").count }, [50, 1])
        XCTAssertTrue(requests.allSatisfy { $0.url?.path == "/youtube/v3/videos" })
        XCTAssertEqual(result.count, 51)
        XCTAssertEqual(result["vid00000000"]?.youtubeViews, 1000)
        XCTAssertEqual(result["vid00000050"]?.youtubeLikes, 10)
        XCTAssertNotNil(result["vid00000007"]?.fetchedAt)
    }

    func testSecondCallUsesTheCache() async {
        let transport = FakeTransport { req in youtubeHandler(req) }
        let url = tempFile()
        let clock = FakeClock()
        let s = service(secrets: [.youtubeDataAPI: ytKey], transport: transport, clock: clock, url: url)
        let c = (0..<5).map { candidate($0) }
        _ = await s.signals(for: c)
        XCTAssertEqual(transport.requests.count, 1)
        let again = await s.signals(for: c)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(again["vid00000003"]?.youtubeViews, 1000)

        // After 7 days the entries expire and are fetched again.
        clock.advance(8 * 86_400)
        _ = await s.signals(for: c)
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testOnlyUncachedVideosAreRequested() async {
        let transport = FakeTransport { req in youtubeHandler(req) }
        let s = service(secrets: [.youtubeDataAPI: ytKey], transport: transport)
        _ = await s.signals(for: [candidate(1), candidate(2)])
        _ = await s.signals(for: [candidate(1), candidate(2), candidate(3)])
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(queryItems(transport.requests[1])["id"], "vid00000003")
    }

    func testMissingVideoIsRememberedAsChecked() async {
        let transport = FakeTransport { _ in (Data(#"{"items":[]}"#.utf8), 200) }
        let s = service(secrets: [.youtubeDataAPI: ytKey], transport: transport)
        let first = await s.signals(for: [candidate(1)])
        XCTAssertEqual(first["vid00000001"], PopularitySignals())
        _ = await s.signals(for: [candidate(1)])
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testQuotaErrorGivesEmptySignalsAndBacksOff() async {
        let transport = FakeTransport { _ in (Data(#"{"error":{"code":403}}"#.utf8), 403) }
        let s = service(secrets: [.youtubeDataAPI: ytKey], transport: transport)
        let result = await s.signals(for: [candidate(1)])
        XCTAssertEqual(result["vid00000001"], PopularitySignals())
        XCTAssertEqual(transport.requests.count, 1)
        _ = await s.signals(for: [candidate(2)])
        XCTAssertEqual(transport.requests.count, 1)     // backed off: no further calls this hour
    }

    func testNetworkFailureNeverThrowsAndIsNotCached() async {
        let transport = FakeTransport { _ in throw URLError(.notConnectedToInternet) }
        let s = service(secrets: [.youtubeDataAPI: ytKey, .lastFM: lfKey], transport: transport)
        let result = await s.signals(for: [candidate(1)])
        XCTAssertEqual(result["vid00000001"], PopularitySignals())
        transport.handler = { req in youtubeHandler(req) }
        let retry = await s.signals(for: [candidate(1)])
        XCTAssertEqual(retry["vid00000001"]?.youtubeViews, 1000)
    }

    func testLastFMTrackInfoMergesWithYouTubeAndCaches() async {
        let transport = FakeTransport { req in
            if req.url?.host == "ws.audioscrobbler.com" {
                return (Data(#"{"track":{"listeners":"500","playcount":"9000"}}"#.utf8), 200)
            }
            return youtubeHandler(req)
        }
        let s = service(secrets: [.youtubeDataAPI: ytKey, .lastFM: lfKey], transport: transport)
        let result = await s.signals(for: [candidate(1, artist: "Aster Aweke", title: "Tizita")])
        let signals = result["vid00000001"]
        XCTAssertEqual(signals?.youtubeViews, 1000)
        XCTAssertEqual(signals?.lastFMListeners, 500)
        XCTAssertEqual(signals?.lastFMPlaycount, 9000)

        let lastFMRequest = transport.requests.first { $0.url?.host == "ws.audioscrobbler.com" }
        XCTAssertEqual(queryItems(lastFMRequest!)["artist"], "Aster Aweke")
        XCTAssertEqual(queryItems(lastFMRequest!)["track"], "Tizita")

        _ = await s.signals(for: [candidate(1, artist: "Aster Aweke", title: "Tizita")])
        XCTAssertEqual(transport.requests.count, 2)
    }

    func testLastFMOnlyWhenKeyPresentAndUnknownTrackIsCached() async {
        let transport = FakeTransport { _ in (Data(#"{"error":6,"message":"Track not found"}"#.utf8), 200) }
        let s = service(secrets: [.lastFM: lfKey], transport: transport)
        _ = await s.signals(for: [candidate(1)])
        _ = await s.signals(for: [candidate(1)])
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertTrue(transport.requests.allSatisfy { $0.url?.host == "ws.audioscrobbler.com" })
    }

    func testAddingAKeyLaterFetchesThatSource() async {
        let transport = FakeTransport { req in
            req.url?.host == "ws.audioscrobbler.com" ? (Data(#"{"track":{"listeners":"1","playcount":"2"}}"#.utf8), 200) : youtubeHandler(req)
        }
        let store = FakeSecretStore([.lastFM: lfKey])
        let url = tempFile()
        let clock = FakeClock()
        let s = PopularityService(secrets: store, cacheURL: url, transport: transport, now: { clock.date }, sleep: { clock.advance($0) })
        _ = await s.signals(for: [candidate(1)])
        XCTAssertEqual(transport.requests.count, 1)
        try? store.setSecret(ytKey, for: .youtubeDataAPI)
        let result = await s.signals(for: [candidate(1)])
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(result["vid00000001"]?.youtubeViews, 1000)
        XCTAssertEqual(result["vid00000001"]?.lastFMListeners, 1)
    }

    func testLastFMIsRateLimitedToFourPerSecond() async {
        let clock = FakeClock()
        let transport = FakeTransport { _ in (Data(#"{"track":{"listeners":"1","playcount":"2"}}"#.utf8), 200) }
        let stamps = WaitLog()
        let wrapped = FakeTransport { req in
            stamps.add(clock.time)
            return try transport.handler(req)
        }
        let s = service(secrets: [.lastFM: lfKey], transport: wrapped, clock: clock)
        _ = await s.signals(for: (0..<9).map { candidate($0) })
        let times = stamps.values
        XCTAssertEqual(times.count, 9)
        for i in 1..<times.count { XCTAssertGreaterThanOrEqual(times[i] - times[i - 1], 0.25 - 1e-6) }
    }

    func testLastFMLookupsPerCallAreCapped() async {
        let transport = FakeTransport { _ in (Data(#"{"track":{"listeners":"1","playcount":"2"}}"#.utf8), 200) }
        let s = service(secrets: [.lastFM: lfKey], transport: transport)
        let many = (0..<60).map { candidate($0) }
        _ = await s.signals(for: many)
        XCTAssertEqual(transport.requests.count, PopularityService.maxLastFMLookupsPerCall)
        _ = await s.signals(for: many)
        XCTAssertEqual(transport.requests.count, 60)     // the rest are picked up on the next call
    }

    func testLastFMRateLimitErrorStopsTheBatch() async {
        let transport = FakeTransport { _ in (Data(#"{"error":29,"message":"Rate Limit Exceeded"}"#.utf8), 200) }
        let s = service(secrets: [.lastFM: lfKey], transport: transport)
        _ = await s.signals(for: (0..<5).map { candidate($0) })
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testTopTracksParsesAndCaches() async {
        let json = #"{"tracks":{"track":[{"name":"Tizita","artist":{"name":"Tilahun Gessesse"}},{"name":"Bati","artist":{"name":"Mahmoud Ahmed"}}]}}"#
        let transport = FakeTransport { _ in (Data(json.utf8), 200) }
        let s = service(secrets: [.lastFM: lfKey], transport: transport)
        let first = await s.topTracks(tag: "ethiopian", limit: 25)
        XCTAssertEqual(first.map(\.title), ["Tizita", "Bati"])
        XCTAssertEqual(queryItems(transport.requests[0])["tag"], "ethiopian")
        XCTAssertEqual(queryItems(transport.requests[0])["limit"], "25")
        let second = await s.topTracks(tag: "Ethiopian", limit: 25)
        XCTAssertEqual(second, first)
        XCTAssertEqual(transport.requests.count, 1)
        let none = await s.topTracks(tag: "ethiopian", limit: 0)
        XCTAssertEqual(none, [])
    }

    func testTopTracksFailureGivesEmpty() async {
        let transport = FakeTransport { _ in (Data("oops".utf8), 500) }
        let s = service(secrets: [.lastFM: lfKey], transport: transport)
        let result = await s.topTracks(tag: "pop", limit: 10)
        XCTAssertEqual(result, [])
    }

    func testKeysNeverReachTheCacheFile() async throws {
        let transport = FakeTransport { req in
            req.url?.host == "ws.audioscrobbler.com" ? (Data(#"{"track":{"listeners":"1","playcount":"2"}}"#.utf8), 200) : youtubeHandler(req)
        }
        let url = tempFile()
        let s = service(secrets: [.youtubeDataAPI: ytKey, .lastFM: lfKey], transport: transport, url: url)
        let result = await s.signals(for: [candidate(1), candidate(2)])
        _ = await s.topTracks(tag: "pop", limit: 5)
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(onDisk.contains(ytKey))
        XCTAssertFalse(onDisk.contains(lfKey))
        XCTAssertFalse("\(result)".contains(ytKey))
        XCTAssertFalse("\(result)".contains(lfKey))
    }

    func testInvalidVideoIDsGetEmptySignalsWithoutCalls() async {
        let transport = FakeTransport()
        let s = service(secrets: [.youtubeDataAPI: ytKey], transport: transport)
        let bad = TrackCandidate(videoID: "x", title: "T", artist: "A")
        let result = await s.signals(for: [bad])
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(result["x"], PopularitySignals())
    }

    func testPublicInitIsUsable() {
        let s = PopularityService(secrets: FakeSecretStore(), cacheURL: tempFile())
        XCTAssertNotNil(s)
    }
}
