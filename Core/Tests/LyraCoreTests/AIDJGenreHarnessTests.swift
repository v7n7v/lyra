import XCTest
@testable import LyraCore

/// Answers the genre check with the given IDs (and anything else with an empty plan).
final class GenreCheckProvider: AIProvider, @unchecked Sendable {
    let config = AIProviderConfig(kind: .custom, baseURL: "https://example.invalid/v1", model: "fake")
    let inGenre: Set<String>
    private let lock = NSLock()
    private var _checks = 0
    var checks: Int { lock.withLock { _checks } }
    init(inGenre: Set<String>) { self.inGenre = inGenre }
    func complete(_ request: AIRequest) async throws -> AIResponse {
        if request.schemaName == "genre_check" {
            lock.withLock { _checks += 1 }
            let ids = inGenre.map { "\"\($0)\"" }.joined(separator: ",")
            return AIResponse(json: Data("{\"inGenre\":[\(ids)]}".utf8), usage: AIUsage(inputTokens: 100, outputTokens: 10))
        }
        return AIResponse(json: Data("{}".utf8))
    }
}

@MainActor
final class AIDJGenreHarnessTests: XCTestCase {
    private func ethiopian() -> GenreProfile { GenreProfileCatalog.profile(for: .ethiopian) }

    // MARK: The gate

    func testTheModelDecidesAndUnsureMeansNo() async {
        let a = AIDJFixtures.candidate(1), b = AIDJFixtures.candidate(2)
        let provider = GenreCheckProvider(inGenre: [a.videoID])
        let gate = AIDJGenreGate(provider: { provider }, budget: AITokenBudget(cap: 0), log: nil)
        let kept = await gate.filter([a, b], profile: ethiopian())
        XCTAssertEqual(kept.map(\.videoID), [a.videoID])
        _ = await gate.filter([a, b], profile: ethiopian())
        XCTAssertEqual(provider.checks, 1, "a song is never checked twice")
    }

    func testWithoutAModelTheRulesDecide() async {
        let gate = AIDJGenreGate(provider: { nil }, budget: nil, log: nil)
        var script = AIDJFixtures.candidate(1); script.title = "ልቤ እንደ አባይ"
        var known = AIDJFixtures.candidate(2); known.artist = "Mahmoud Ahmed"
        var tagged = AIDJFixtures.candidate(3); tagged.tags = ["genre:ethiopian"]
        var edm = AIDJFixtures.candidate(4); edm.title = "Ping Pong (Hardwell Remix)"; edm.artist = "Armin van Buuren"
        let kept = await gate.filter([script, known, tagged, edm], profile: ethiopian())
        XCTAssertEqual(Set(kept.map(\.videoID)), [script.videoID, known.videoID, tagged.videoID], "the EDM remix is out")
    }

    func testTrustedSongsPassWithoutACheck() async {
        let a = AIDJFixtures.candidate(1)
        let provider = GenreCheckProvider(inGenre: [])
        let gate = AIDJGenreGate(provider: { provider }, budget: nil, log: nil)
        let kept = await gate.filter([a], profile: ethiopian(), trusted: [a.videoID])
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(provider.checks, 0)
    }

    // MARK: The session

    private func session(host: FakeAIDJHost, provider: GenreCheckProvider, candidates: [TrackCandidate],
                         planner: FakePlanner = FakePlanner()) -> AIDJSessionController {
        let deps = AIDJDependencies(provider: { provider }, resolver: FakeSongResolver(candidates),
                                    popularity: FakePopularity(top: candidates.map { SongQuery(title: $0.title, artist: $0.artist) }),
                                    ranker: FakeRanker(), planner: planner, advisor: FakeAdvisor(), log: FakeSessionLog(),
                                    profile: { _ in SessionRig.profile() })
        let s = AIDJSessionController(host: host, dependencies: deps)
        s.automaticTicks = false
        return s
    }

    func testOffGenreSongsNeverReachTheQueue() async {
        let candidates = (1...12).map { AIDJFixtures.candidate($0, plays: Int64(10_000 - $0)) }
        let allowed = Set(candidates.filter { $0.videoID.hasSuffix("1") || $0.videoID.hasSuffix("3") || $0.videoID.hasSuffix("5") || $0.videoID.hasSuffix("7") }.map(\.videoID))
        let host = FakeAIDJHost()
        let s = session(host: host, provider: GenreCheckProvider(inGenre: allowed), candidates: candidates)
        defer { s.stop(); host.autopilot.stop() }
        s.start(AIDJSessionRequest(genre: .pop, mode: .handsFree))
        await s.settle()
        let queued = Set(host.queue.items.map(\.trackID))
        XCTAssertFalse(queued.isEmpty)
        XCTAssertTrue(queued.isSubset(of: allowed), "only songs the genre check accepted: \(queued.subtracting(allowed))")
    }

    func testAIPicksPlayBeforeSongsAlreadyWaitingInTheQueue() async {
        let candidates = (1...12).map { AIDJFixtures.candidate($0, plays: Int64(10_000 - $0)) }
        let host = FakeAIDJHost()
        let old = QueueItem(source: .youtube(videoID: "oldSong0001"), title: "Old", artist: "Somebody")
        host.queue.append([old])
        let s = session(host: host, provider: GenreCheckProvider(inGenre: Set(candidates.map(\.videoID))), candidates: candidates)
        defer { s.stop(); host.autopilot.stop() }
        s.start(AIDJSessionRequest(genre: .pop, mode: .handsFree))
        await s.settle()
        let upcoming = host.queue.upcoming.map(\.trackID)
        XCTAssertEqual(upcoming.last, "oldSong0001", "the song that was waiting comes after the set's picks: \(upcoming)")
        XCTAssertEqual(upcoming.count, 4)
    }

    func testTheSetStartsFromYourLibraryWithoutASearch() async {
        let candidates = (1...12).map { AIDJFixtures.candidate($0, plays: Int64(10_000 - $0)) }
        let host = FakeAIDJHost()
        var known = AIDJFixtures.candidate(99)
        known.tags = ["your-library", "plays:7"]
        host.library = [known]
        let provider = GenreCheckProvider(inGenre: Set(candidates.map(\.videoID) + [known.videoID]))
        let resolver = FakeSongResolver(candidates)
        let deps = AIDJDependencies(provider: { provider }, resolver: resolver,
                                    popularity: FakePopularity(top: candidates.map { SongQuery(title: $0.title, artist: $0.artist) }),
                                    ranker: FakeRanker(), planner: FakePlanner(), advisor: FakeAdvisor(), log: FakeSessionLog(),
                                    profile: { _ in SessionRig.profile() })
        let s = AIDJSessionController(host: host, dependencies: deps)
        s.automaticTicks = false
        defer { s.stop(); host.autopilot.stop() }
        s.start(AIDJSessionRequest(genre: .pop, mode: .handsFree))
        await s.settle()
        XCTAssertEqual(host.queue.items.first?.trackID, known.videoID, "the first song is one you already play")
        XCTAssertTrue(s.notes.contains { $0.text.contains("Your library") })
        XCTAssertEqual(host.queue.upcoming.count, 3, "the rest follows from the AI and the charts")
    }
}
