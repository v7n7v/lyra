import XCTest
@testable import LyraCore

// B5: the AI DJ session loop (discovery, ranking, queueing, advisor, co-pilot, feedback, fallbacks).
// Uses the shared fakes plus the ones below: a host with a real QueueModel and an AutopilotController (no deck
// host, so the Autopilot never touches audio), a ranker, a planner and an advisor that record what they are asked.

// MARK: - Fakes

@MainActor
final class FakeAIDJHost: AIDJHost {
    let queue: QueueModel
    let autopilot: AutopilotController
    var analyses: [String: TrackAnalysis] = [:]
    private(set) var keyLockCalls: [Bool] = []
    private(set) var beatMatchCalls: [Bool] = []

    init() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-aidj-tests-\(UUID().uuidString)").appendingPathComponent("queue.json")
        queue = QueueModel(storageURL: url)
        autopilot = AutopilotController(queue: queue)
    }

    func setAutopilotEnabled(_ on: Bool) {
        if on { autopilot.start() } else { autopilot.stop() }
    }
    func analysis(forTrackID trackID: String) -> TrackAnalysis? { analyses[trackID] }
    func setKeyLock(_ on: Bool) { keyLockCalls.append(on) }
    func setBeatMatchStreams(_ on: Bool) { beatMatchCalls.append(on) }
    var library: [TrackCandidate] = []
    func libraryTracks() -> [TrackCandidate] { library }
}

/// Ranks by YouTube plays, most first.
@MainActor
final class FakeRanker: CandidateRanking {
    struct Learned: Equatable {
        var feedback: AIDJFeedback
        var videoID: String?
        var features: RankerFeatures
        var genre: AIDJGenre
    }
    private(set) var contexts: [RankingContext] = []
    private(set) var learned: [Learned] = []
    private(set) var resets = 0

    static func features(for candidate: TrackCandidate) -> RankerFeatures {
        RankerFeatures(popularity: Double(candidate.popularity.youtubePlays ?? 0) / 10_000)
    }

    func rank(_ candidates: [TrackCandidate], context: RankingContext) -> [RankedCandidate] {
        contexts.append(context)
        return candidates
            .sorted { ($0.popularity.youtubePlays ?? 0) > ($1.popularity.youtubePlays ?? 0) }
            .map { RankedCandidate(candidate: $0, features: Self.features(for: $0),
                                   score: Double($0.popularity.youtubePlays ?? 0) / 10_000) }
    }
    func learn(from event: AIDJFeedbackEvent, features: RankerFeatures, genre: AIDJGenre) {
        learned.append(Learned(feedback: event.feedback, videoID: event.videoID, features: features, genre: genre))
    }
    func resetLearning(genre: AIDJGenre?) { resets += 1 }
}

/// Plans the top of the ranked list unless told otherwise.
@MainActor
final class FakePlanner: SetPlanning {
    struct Failure: Error {}
    var initial = SetPlan()
    /// When set, the next `nextPicks` calls answer with this (instead of the top of the list).
    var nextOverride: ((PlanningContext) throws -> SetPlan)?
    var initialSleeps = false
    private(set) var initialContexts: [PlanningContext] = []
    private(set) var nextContexts: [PlanningContext] = []

    func initialPlan(_ context: PlanningContext) async throws -> SetPlan {
        initialContexts.append(context)
        if initialSleeps { try await Task.sleep(for: .seconds(60)) }
        return initial
    }

    func nextPicks(_ context: PlanningContext) async throws -> SetPlan {
        nextContexts.append(context)
        if let nextOverride { return try nextOverride(context) }
        let picks = context.ranked.prefix(context.picksWanted).map { SetPick(videoID: $0.candidate.videoID, reason: "AI: fits the moment", transitionNote: "Blend it in") }
        return SetPlan(picks: picks)
    }
}

@MainActor
final class FakeAdvisor: AIDJTransitionAdvising {
    struct Prepared {
        var outgoing: QueueItem
        var incoming: QueueItem
        var context: AdviceContext
    }
    private(set) var prepared: [Prepared] = []
    private(set) var resets = 0
    var adviceToReturn: TransitionAdvice?

    func advice(outgoing: QueueItem, incoming: QueueItem) -> TransitionAdvice? { adviceToReturn }
    func prepare(outgoing: QueueItem, incoming: QueueItem, context: AdviceContext) async {
        prepared.append(Prepared(outgoing: outgoing, incoming: incoming, context: context))
    }
    func reset() { resets += 1 }
}

/// Holds a caller at a point until the test lets it through (one-shot once armed).
final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var armed = false
    private var entered = false
    private var waiter: CheckedContinuation<Void, Never>?

    func arm() { lock.withLock { armed = true } }
    var hasEntered: Bool { lock.withLock { entered } }

    func pass() async {
        let hold = lock.withLock { () -> Bool in
            guard armed else { return false }
            armed = false
            return true
        }
        guard hold else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock { waiter = continuation; entered = true }
        }
    }

    func release() {
        let w = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            let w = waiter
            waiter = nil
            return w
        }
        w?.resume()
    }
}

final class GatedPopularity: PopularityProviding, @unchecked Sendable {
    let base: FakePopularity
    let gate = TestGate()
    init(_ base: FakePopularity) { self.base = base }
    func signals(for candidates: [TrackCandidate]) async -> [String: PopularitySignals] {
        await base.signals(for: candidates)
    }
    func topTracks(tag: String, limit: Int) async -> [SongQuery] {
        await gate.pass()
        return await base.topTracks(tag: tag, limit: limit)
    }
}

@MainActor
final class GatedResolver: SongResolving {
    let base: FakeSongResolver
    nonisolated let gate = TestGate()
    init(_ base: FakeSongResolver) { self.base = base }
    func resolve(_ query: SongQuery) async throws -> TrackCandidate? {
        await gate.pass()
        return try await base.resolve(query)
    }
}

/// A decision log that also frames sessions.
@MainActor
final class FakeSessionLog: AIDJSessionLogging {
    private(set) var decisions: [AIDJDecision] = []
    private(set) var begun: [AIDJSessionRequest] = []
    private(set) var ended = 0
    func log(_ decision: AIDJDecision) { decisions.append(decision) }
    func beginSession(_ request: AIDJSessionRequest) { begun.append(request) }
    func endSession() { ended += 1 }
}

/// A fully wired session around the fakes.
@MainActor
final class SessionRig {
    let host = FakeAIDJHost()
    let resolver: FakeSongResolver
    let popularity: FakePopularity
    let ranker = FakeRanker()
    let planner = FakePlanner()
    let advisor = FakeAdvisor()
    let log = FakeSessionLog()
    let provider: FakeAIProvider?
    let popularityGate: TestGate
    let resolverGate: TestGate
    let candidates: [TrackCandidate]
    let session: AIDJSessionController
    var clock = Date(timeIntervalSince1970: 1_000_000)
    private(set) var sessionEndedCalls = 0

    /// Candidate `n` is the n-th best by plays (`plays` falls with n).
    init(count: Int = 45, withProvider: Bool = true, resolvable: Bool = true, lastFM: Bool = true,
         profile: GenreProfile? = nil) {
        let list = (1...max(1, count)).map { AIDJFixtures.candidate($0, plays: Int64(10_000 - $0)) }
        candidates = count == 0 ? [] : list
        resolver = FakeSongResolver(resolvable ? candidates : [])
        popularity = FakePopularity(top: lastFM ? candidates.map { SongQuery(title: $0.title, artist: $0.artist) } : [])
        let fake: FakeAIProvider? = withProvider ? FakeAIProvider() : nil
        provider = fake
        let theProfile = profile ?? SessionRig.profile()
        let gatedPopularity = GatedPopularity(popularity)
        let gatedResolver = GatedResolver(resolver)
        popularityGate = gatedPopularity.gate
        resolverGate = gatedResolver.gate
        let deps = AIDJDependencies(provider: { fake }, resolver: gatedResolver, popularity: gatedPopularity, ranker: ranker,
                                    planner: planner, advisor: advisor, log: log, profile: { _ in theProfile })
        session = AIDJSessionController(host: host, dependencies: deps)
        session.automaticTicks = false
        // These tests cover the planned start (pool first, AI picks the first songs); the instant start
        // (the default) has its own tests in AIDJInstantStartTests.
        session.startsOnFirstSong = false
        session.randomIndex = { _ in 0 }
        // The set tests cover a set that ends; "keep going" (the merged AI DJ's default) has its own tests in
        // AIDJSourceModeTests and AIDJContinuationTests.
        session.whenQueueEnds = .stop
        session.now = { [unowned self] in self.clock }
        session.onSessionEnded = { [unowned self] in self.sessionEndedCalls += 1 }
    }

    /// A flat energy-5 profile with a Last.fm seed tag.
    static func profile(arc: [ArcPoint] = [ArcPoint(position: 0, energy: 5), ArcPoint(position: 1, energy: 5)]) -> GenreProfile {
        GenreProfile(genre: .pop, minBPM: 90, maxBPM: 130, subStyles: [], seedTags: ["pop"], seedHints: "",
                     usesKeyMatching: true, minGridConfidenceForLongBlend: 0.8,
                     playbook: [PlaybookEntry(kind: .crossfade, weight: 1, minBeats: 8, maxBeats: 32)],
                     momentsPer10Minutes: 1, moments: [], energyArc: arc, eras: [])
    }

    func start(_ mode: AIDJMode = .handsFree, length: Int = 60) async {
        session.start(AIDJSessionRequest(genre: .pop, mode: mode, lengthMinutes: length))
        await session.settle()
    }

    var upcoming: [QueueItem] { host.queue.upcoming }
    var upcomingIDs: [String] { upcoming.map(\.trackID) }
    func id(_ n: Int) -> String { AIDJFixtures.videoID(n) }

    /// Plays the next queued song (the Autopilot would mark it played when its transition starts).
    func playNext() async {
        guard let next = host.queue.upcoming.first else { return XCTFail("nothing queued") }
        host.queue.markPlayed(next.id)
        await session.settle()
    }

    func tearDown() {
        session.stop()
        host.autopilot.stop()
    }
}

// MARK: - Tests

@MainActor
final class AIDJSessionTests: XCTestCase {
    // MARK: Start: discovery, resolving, ranking, queueing

    func testStartFindsRanksAndQueuesThreePicksAndEnablesAutopilot() async throws {
        let rig = SessionRig(count: 45)
        defer { rig.tearDown() }
        // The AI's own discover list is resolved first; the 45th song only exists there.
        rig.planner.initial = SetPlan(discover: [SongQuery(title: rig.candidates[44].title, artist: rig.candidates[44].artist)])

        rig.session.start(AIDJSessionRequest(genre: .pop, mode: .handsFree))
        XCTAssertEqual(rig.session.phase, .warmingUp("Finding songs"))
        XCTAssertTrue(rig.session.pausesQueueRefill)
        await rig.session.settle()

        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.resolver.queries.first?.title, rig.candidates[44].title)
        XCTAssertGreaterThanOrEqual(rig.session.poolCount, 40, "the pool keeps growing in the background to about 40")
        XCTAssertLessThanOrEqual(rig.resolver.queries.count, 45)
        XCTAssertEqual(rig.upcomingIDs, [rig.id(1), rig.id(2), rig.id(3)], "the three best by the ranking")
        XCTAssertTrue(rig.upcoming.allSatisfy { rig.host.queue.isAutoAdded($0.id) }, "tagged as added automatically")
        XCTAssertTrue(rig.host.autopilot.isEnabled)
        XCTAssertTrue(rig.session.isActive)

        let kinds = rig.log.decisions.map(\.kind)
        XCTAssertEqual(kinds.first, .sessionStart)
        XCTAssertTrue(kinds.contains(.candidatesRanked))
        XCTAssertTrue(kinds.contains(.planReceived))
        XCTAssertEqual(kinds.filter { $0 == .pickQueued }.count, 3)
        let queued = rig.log.decisions.filter { $0.kind == .pickQueued }
        XCTAssertEqual(queued.first?.features, FakeRanker.features(for: rig.candidates[0]), "features and score are logged")
        XCTAssertNotNil(queued.first?.score)
        XCTAssertEqual(rig.log.begun.count, 1)
        // The first pick comes after about a dozen songs are found (no two-minute warm-up), best first.
        let planning = try XCTUnwrap(rig.planner.nextContexts.first)
        XCTAssertEqual(planning.ranked.count, 12)
        XCTAssertEqual(planning.ranked.first?.candidate.videoID, rig.id(1))
        // Notes explain the picks, newest first.
        XCTAssertTrue(rig.session.notes.contains { $0.kind == .song && $0.text.contains("fits the moment") })
        XCTAssertTrue(rig.session.notes.contains { $0.kind == .transition && $0.text == "Blend it in" })
    }

    func testPopularityFromTheServiceReachesTheRanker() async throws {
        let rig = SessionRig(count: 5)
        defer { rig.tearDown() }
        rig.popularity.signalsByID[rig.id(1)] = PopularitySignals(lastFMListeners: 99)
        await rig.start()
        let sent = try XCTUnwrap(rig.planner.nextContexts.first?.ranked.first { $0.candidate.videoID == rig.id(1) })
        XCTAssertEqual(sent.candidate.popularity.lastFMListeners, 99)
        XCTAssertEqual(sent.candidate.popularity.youtubePlays, 9_999, "the song's own count is kept")
    }

    func testInvalidVideoIDsFromTheResolverAreSkipped() async {
        let good = AIDJFixtures.candidate(1, plays: 100)
        var bad = AIDJFixtures.candidate(2, plays: 90)
        bad.videoID = "not an id!"
        let rig = SessionRig(count: 1)
        defer { rig.tearDown() }
        rig.resolver.table["artist 2|song 2"] = bad
        rig.popularity.top = [SongQuery(title: bad.title, artist: bad.artist),
                              SongQuery(title: good.title, artist: good.artist)]
        rig.resolver.table["artist 1|song 1"] = good
        await rig.start()
        XCTAssertEqual(rig.session.pool.keys.sorted(), [good.videoID])
    }

    func testNothingFoundFailsWithAPlainMessage() async {
        // No AI key and no Last.fm results: say what to add.
        let rig = SessionRig(count: 0, withProvider: false, lastFM: false)
        defer { rig.tearDown() }
        await rig.start()
        XCTAssertEqual(rig.session.phase, .failed("Add an AI key in Settings ▸ AI DJ, or a Last.fm key, so the AI DJ can find songs"))
        XCTAssertFalse(rig.host.autopilot.isEnabled, "nothing to play, nothing started")
        XCTAssertTrue(rig.upcoming.isEmpty)
        XCTAssertFalse(rig.session.pausesQueueRefill, "the never-dry refill is free again")
        XCTAssertEqual(rig.sessionEndedCalls, 1)
        XCTAssertTrue(rig.log.decisions.contains { $0.kind == .error })
        XCTAssertEqual(rig.log.ended, 1)
        // The panel's Close button leaves the failed state without a second end.
        rig.session.stop()
        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertEqual(rig.sessionEndedCalls, 1)
    }

    func testNothingResolvedWithAProviderFailsWithADifferentMessage() async {
        let rig = SessionRig(count: 8, resolvable: false)
        defer { rig.tearDown() }
        await rig.start()
        guard case .failed(let message) = rig.session.phase else { return XCTFail("expected failed, got \(rig.session.phase)") }
        XCTAssertTrue(message.contains("YouTube Music"))
        XCTAssertEqual(rig.resolver.queries.count, 8, "every query was tried and failures were skipped")
    }

    func testNoProviderRunsOnTheRankingAndSaysSo() async {
        let rig = SessionRig(count: 10, withProvider: false)
        defer { rig.tearDown() }
        await rig.start()
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.upcoming.count, 3)
        XCTAssertTrue(rig.session.notes.contains { $0.kind == .fallback && $0.text.hasPrefix("Lyra picks the songs itself") })
    }

    // MARK: Budget wiring

    func testBudgetIsCreatedPerSessionAndHandedToTheBrains() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        rig.session.tokenCap = 1234
        let budgetedPlanner = FakePlanner()
        let budgetedAdvisor = FakeAdvisor()
        var received: [AITokenBudget] = []
        rig.session.makeBudgetedBrains = { budget in
            received.append(budget)
            return (planner: budgetedPlanner, advisor: budgetedAdvisor)
        }
        await rig.start()
        XCTAssertEqual(received.count, 1)
        XCTAssertTrue(received.first === rig.session.budget)
        XCTAssertEqual(rig.session.budget?.cap, 1234)
        XCTAssertEqual(rig.upcoming.count, 3)
        XCTAssertFalse(budgetedPlanner.nextContexts.isEmpty, "the budgeted planner is the one that plans")
        XCTAssertTrue(rig.planner.nextContexts.isEmpty)
        XCTAssertTrue(rig.host.autopilot.transitionAdvisor === budgetedAdvisor)

        // A second set gets a fresh budget.
        rig.session.stop()
        rig.session.tokenCap = 99
        await rig.start()
        XCTAssertEqual(received.count, 2)
        XCTAssertEqual(rig.session.budget?.cap, 99)
        XCTAssertFalse(received[0] === received[1], "a fresh budget, counting only this set (the genre check spends from it)")
    }

    // MARK: Advisor

    func testAdvisorIsAttachedOnStartAndDetachedOnStop() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        XCTAssertNil(rig.host.autopilot.transitionAdvisor)
        await rig.start()
        XCTAssertTrue(rig.host.autopilot.transitionAdvisor === rig.advisor)

        rig.session.stop()
        XCTAssertNil(rig.host.autopilot.transitionAdvisor)
        XCTAssertEqual(rig.advisor.resets, 1)
        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertTrue(rig.host.autopilot.isEnabled, "Autopilot keeps playing the remaining queue")
        XCTAssertEqual(rig.upcoming.count, 3, "the queue is left alone")
        XCTAssertTrue(rig.session.proposals.isEmpty)
        XCTAssertEqual(rig.sessionEndedCalls, 1)
        XCTAssertEqual(rig.log.decisions.last?.kind, .sessionEnd)
        XCTAssertEqual(rig.log.ended, 1)
        XCTAssertFalse(rig.session.pausesQueueRefill)
        rig.session.stop()
        XCTAssertEqual(rig.sessionEndedCalls, 1, "stopping twice ends once")
    }

    func testStopLeavesAnotherAdvisorAlone() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        await rig.start()
        let other = FakeAdvisor()
        rig.host.autopilot.transitionAdvisor = other
        rig.session.stop()
        XCTAssertTrue(rig.host.autopilot.transitionAdvisor === other, "only our own advisor is detached")
    }

    func testStopCancelsInFlightWork() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        rig.planner.initialSleeps = true
        rig.session.start(AIDJSessionRequest(genre: .pop))
        rig.session.stop()
        await rig.session.settle()
        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertTrue(rig.upcoming.isEmpty)
        XCTAssertFalse(rig.host.autopilot.isEnabled)
    }

    func testStopDuringTheLastFMLookupStaysOffAndStartWorksAgain() async throws {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        rig.popularityGate.arm()
        rig.session.start(AIDJSessionRequest(genre: .pop))
        for _ in 0..<200 where !rig.popularityGate.hasEntered { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(rig.popularityGate.hasEntered)

        rig.session.stop()
        rig.popularityGate.release()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(rig.session.phase, .off, "a stale warm-up never revives the phase")
        XCTAssertFalse(rig.session.pausesQueueRefill)
        XCTAssertEqual(rig.sessionEndedCalls, 1)
        XCTAssertEqual(rig.log.ended, 1)
        rig.session.stop()
        XCTAssertEqual(rig.sessionEndedCalls, 1, "a second Stop is a no-op")
        XCTAssertEqual(rig.log.ended, 1)

        await rig.start()
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.upcoming.count, 3)
    }

    func testStopDuringResolveStaysOff() async throws {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        rig.resolverGate.arm()
        rig.session.start(AIDJSessionRequest(genre: .pop))
        for _ in 0..<200 where !rig.resolverGate.hasEntered { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(rig.resolverGate.hasEntered)

        rig.session.stop()
        rig.resolverGate.release()
        try await Task.sleep(for: .milliseconds(150))

        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertEqual(rig.sessionEndedCalls, 1)
        XCTAssertTrue(rig.upcoming.isEmpty)
        XCTAssertFalse(rig.host.autopilot.isEnabled)
    }

    func testAStaleWarmUpNeverWritesIntoANewSession() async throws {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        rig.popularityGate.arm()
        rig.session.start(AIDJSessionRequest(genre: .pop))
        for _ in 0..<200 where !rig.popularityGate.hasEntered { try await Task.sleep(for: .milliseconds(5)) }
        rig.session.stop()
        await rig.start()   // the new set runs through while the old task is still held
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.upcoming.count, 3)

        rig.popularityGate.release()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.upcoming.count, 3, "the old task queued nothing")
        XCTAssertEqual(rig.log.decisions.filter { $0.kind == .pickQueued }.count, 3)
        XCTAssertEqual(rig.sessionEndedCalls, 1)
    }

    func testAdviceIsPreparedForCurrentNextAndNextPlusOne() async throws {
        let rig = SessionRig(count: 12)
        defer { rig.tearDown() }
        rig.host.analyses[rig.id(2)] = TrackAnalysis(source: .manual, durationSeconds: 200)
        rig.planner.initial = SetPlan(arc: [SetArcSegment(name: "Peak", start: 0, end: 1, targetEnergy: 8, moment: .dropSwap)])
        await rig.start()

        // Nothing is playing yet: the pairs inside the queue.
        XCTAssertEqual(rig.advisor.prepared.count, 2)
        let first = try XCTUnwrap(rig.advisor.prepared.first)
        XCTAssertEqual(first.outgoing.trackID, rig.id(1))
        XCTAssertEqual(first.incoming.trackID, rig.id(2))
        XCTAssertEqual(first.context.outgoing?.videoID, rig.id(1))
        XCTAssertNotNil(first.context.incomingAnalysis, "analysis comes from the host")
        XCTAssertNil(first.context.outgoingAnalysis)
        XCTAssertEqual(first.context.momentWanted, .dropSwap)
        XCTAssertEqual(first.context.targetEnergy, 8, accuracy: 0.001)
        XCTAssertEqual(first.context.momentsInLast10Minutes, 0)

        await rig.playNext()   // song 1 on air
        XCTAssertEqual(rig.advisor.prepared.count, 2, "(1,2) and (2,3) are already prepared")
        await rig.playNext()   // song 2 on air: (2,3) and (3,4) are the pairs now
        XCTAssertEqual(rig.advisor.prepared.count, 3)
        XCTAssertEqual(rig.advisor.prepared.last?.incoming.trackID, rig.id(4))
        XCTAssertEqual(rig.advisor.prepared.last?.outgoing.trackID, rig.id(3))
    }

    func testMomentsInTheLastTenMinutesAreCounted() async {
        let rig = SessionRig(count: 12)
        defer { rig.tearDown() }
        rig.advisor.adviceToReturn = TransitionAdvice(preferredKinds: [.echoOut], moment: .dropSwap, reason: "Cut the bass, land on the drop")
        await rig.start()
        await rig.playNext()
        await rig.playNext()   // song 1 -> 2 played with a moment
        await rig.playNext()   // (3,4) is prepared now and sees the moment
        XCTAssertEqual(rig.advisor.prepared.last?.context.momentsInLast10Minutes, 2, "1 to 2 and 2 to 3 both had one")
        XCTAssertTrue(rig.session.notes.contains { $0.kind == .transition && $0.text.contains("Cut the bass") })
        let played = rig.log.decisions.filter { $0.kind == .transitionPlayed }
        XCTAssertEqual(played.count, 3)
        XCTAssertEqual(played[1].detail["moment"], "dropSwap")
        XCTAssertEqual(played[1].detail["kinds"], "echoOut")

        rig.clock = rig.clock.addingTimeInterval(11 * 60)
        await rig.playNext()
        XCTAssertEqual(rig.advisor.prepared.last?.context.momentsInLast10Minutes, 1, "the old moment ages out, the new transition adds one")
    }

    // MARK: Re-planning

    func testPlayedItemTriggersReplanAndTopUp() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start()
        XCTAssertEqual(rig.upcomingIDs, [rig.id(1), rig.id(2), rig.id(3)])
        let planningCalls = rig.planner.nextContexts.count

        await rig.playNext()
        XCTAssertEqual(rig.upcomingIDs, [rig.id(2), rig.id(3), rig.id(4)], "still three AI songs upcoming")
        XCTAssertGreaterThan(rig.planner.nextContexts.count, planningCalls)
        XCTAssertEqual(rig.session.nowPlaying?.videoID, rig.id(1))
        XCTAssertEqual(rig.session.playedCandidates.map(\.videoID), [rig.id(1)])
        let context = rig.planner.nextContexts.last
        XCTAssertEqual(context?.played.map(\.videoID), [rig.id(1)])
        XCTAssertEqual(context?.picksWanted, 1)
        XCTAssertTrue(rig.ranker.contexts.last?.playedVideoIDs.contains(rig.id(1)) == true)
        XCTAssertEqual(rig.log.decisions.filter { $0.kind == .transitionPlayed }.first?.videoID, rig.id(1))
        XCTAssertEqual(rig.log.decisions.filter { $0.kind == .pickQueued }.count, 4)

        // A song the user queued themselves does not count as an AI pick and does not break anything.
        let mine = QueueItem(source: .local(path: "/music/mine.mp3"), title: "Mine", artist: "Me")
        rig.host.queue.insert([mine], at: 0)
        rig.host.queue.markPlayed(mine.id)
        await rig.session.settle()
        XCTAssertEqual(rig.session.nowPlaying?.isAIPick, false)
        XCTAssertEqual(rig.upcoming.count, 3)
    }

    func testNeverRepeatsASongOrAnArtistSpotInThePool() async {
        let rig = SessionRig(count: 9)
        defer { rig.tearDown() }
        await rig.start()
        for _ in 0..<6 { await rig.playNext() }
        let played = rig.session.playedCandidates.map(\.videoID)
        XCTAssertEqual(Set(played).count, played.count)
        let all = played + rig.upcomingIDs
        XCTAssertEqual(Set(all).count, all.count, "no song is queued twice")
    }

    func testPlannerPicksOutsideTheMenuAreReplacedByTheRanking() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        rig.planner.nextOverride = { context in
            SetPlan(picks: [SetPick(videoID: "ZZZZZZZZZZZ", reason: "invented"),
                            SetPick(videoID: context.ranked[4].candidate.videoID, reason: "real")])
        }
        await rig.start()
        XCTAssertEqual(rig.upcomingIDs.first, rig.id(5), "the valid pick comes first")
        XCTAssertFalse(rig.upcomingIDs.contains("ZZZZZZZZZZZ"))
        XCTAssertEqual(rig.upcoming.count, 3, "the ranking fills the rest")
    }

    func testFiniteSetStopsAddingSongsWhenTheQueueFillsTheLength() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start(length: 5)   // 300 s: two queued 210 s songs already cover it once the first is on air
        XCTAssertEqual(rig.upcoming.count, 3)
        await rig.playNext()
        XCTAssertEqual(rig.upcoming.count, 2, "the queued songs are the last ones")
        XCTAssertTrue(rig.session.notes.contains { $0.text.hasPrefix("Set length reached") })
    }

    // MARK: Arc position and timing

    func testElapsedFractionForFiniteAndEndlessSets() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        await rig.start(length: 30)
        await rig.playNext()
        XCTAssertEqual(rig.session.elapsedFraction, 0, accuracy: 0.0001)
        rig.clock = rig.clock.addingTimeInterval(900)
        rig.session.tick()
        XCTAssertEqual(rig.session.elapsedFraction, 0.5, accuracy: 0.001)
        rig.clock = rig.clock.addingTimeInterval(5000)
        rig.session.tick()
        XCTAssertEqual(rig.session.elapsedFraction, 1, accuracy: 0.0001, "finite sets stop at 1")

        rig.session.stop()
        await rig.start(length: 0)
        await rig.playNext()
        rig.clock = rig.clock.addingTimeInterval(5400)
        rig.session.tick()
        XCTAssertEqual(rig.session.elapsedFraction, 0.5, accuracy: 0.001, "endless sets cycle every 60 minutes")
    }

    func testArcMath() {
        XCTAssertEqual(AIDJArcMath.fraction(elapsedSeconds: 600, lengthMinutes: 60), 600.0 / 3600, accuracy: 1e-9)
        XCTAssertEqual(AIDJArcMath.fraction(elapsedSeconds: 3600 * 3, lengthMinutes: 60), 1)
        XCTAssertEqual(AIDJArcMath.fraction(elapsedSeconds: 3600 * 2 + 1800, lengthMinutes: 0), 0.5, accuracy: 1e-9)
        XCTAssertEqual(AIDJArcMath.fraction(elapsedSeconds: -5, lengthMinutes: 30), 0)
        XCTAssertEqual(AIDJArcMath.fraction(elapsedSeconds: .nan, lengthMinutes: 30), 0)

        let profile = SessionRig.profile(arc: [ArcPoint(position: 0, energy: 2), ArcPoint(position: 1, energy: 8)])
        XCTAssertEqual(AIDJArcMath.targetEnergy(arc: [], profile: profile, position: 0.5), 5, accuracy: 1e-9)
        XCTAssertEqual(AIDJArcMath.targetEnergy(arc: [], profile: profile, position: 2), 8, "positions clamp to the set")
        let arc = [SetArcSegment(name: "A", start: 0, end: 0.5, targetEnergy: 3), SetArcSegment(name: "B", start: 0.5, end: 1, targetEnergy: 12)]
        XCTAssertEqual(AIDJArcMath.targetEnergy(arc: arc, profile: profile, position: 0.25), 3)
        XCTAssertEqual(AIDJArcMath.targetEnergy(arc: arc, profile: profile, position: 0.75), 10, "energy clamps to 1...10")
        XCTAssertEqual(AIDJArcMath.curve(arc: arc, profile: profile).count, 4)
        XCTAssertEqual(AIDJArcMath.curve(arc: [], profile: profile).count, 2)
    }

    func testRankingContextCarriesTheTargetEnergyOfTheCurrentPosition() async {
        let rig = SessionRig(count: 10, profile: SessionRig.profile(arc: [ArcPoint(position: 0, energy: 3), ArcPoint(position: 1, energy: 9)]))
        defer { rig.tearDown() }
        await rig.start(length: 60)
        XCTAssertEqual(rig.ranker.contexts.first?.targetEnergy ?? 0, 3, accuracy: 0.2)
        await rig.playNext()
        rig.clock = rig.clock.addingTimeInterval(1800)
        rig.session.tick()
        XCTAssertEqual(rig.session.currentTargetEnergy, 6, accuracy: 0.1, "halfway along a 3 to 9 curve")
    }

    // MARK: Feedback

    func testMoreEnergyAndChillShiftTheTargetAndDecayOverAboutThreeSongs() async {
        let rig = SessionRig(count: 30)
        defer { rig.tearDown() }
        await rig.start()
        XCTAssertEqual(rig.session.currentTargetEnergy, 5, accuracy: 0.001)

        rig.session.send(.moreEnergy)
        await rig.session.settle()
        XCTAssertEqual(rig.session.currentTargetEnergy, 6.5, accuracy: 0.001)
        XCTAssertEqual(rig.ranker.contexts.last?.targetEnergy ?? 0, 6.5, accuracy: 0.001, "the next picks are ranked against it")

        await rig.playNext()
        XCTAssertEqual(rig.session.currentTargetEnergy, 6.0, accuracy: 0.001)
        await rig.playNext()
        XCTAssertEqual(rig.session.currentTargetEnergy, 5.5, accuracy: 0.001)
        await rig.playNext()
        XCTAssertEqual(rig.session.currentTargetEnergy, 5.0, accuracy: 0.001, "back to the arc after three songs")
        XCTAssertEqual(rig.session.energyShift, 0)

        rig.session.send(.chill)
        XCTAssertEqual(rig.session.currentTargetEnergy, 3.5, accuracy: 0.001)
        rig.session.send(.chill)
        rig.session.send(.chill)
        rig.session.send(.chill)
        XCTAssertEqual(rig.session.currentTargetEnergy, 2.0, accuracy: 0.001, "the shift is limited to 3")
        await rig.session.settle()
    }

    func testEnergyFeedbackReplacesTheUpcomingPicksButKeepsTheNextOne() async {
        let rig = SessionRig(count: 30)
        defer { rig.tearDown() }
        await rig.start()
        let first = rig.upcoming[0].id
        rig.session.send(.moreEnergy)
        XCTAssertEqual(rig.upcoming.first?.id, first, "the next song may already be loading: it stays")
        XCTAssertEqual(rig.upcoming.count, 1)
        await rig.session.settle()
        XCTAssertEqual(rig.upcoming.count, 3)
        XCTAssertEqual(rig.upcoming.first?.id, first)
    }

    func testSurpriseMeRaisesExplorationForTheNextPickOnly() async {
        let rig = SessionRig(count: 30)
        defer { rig.tearDown() }
        await rig.start()
        XCTAssertEqual(rig.upcomingIDs, [rig.id(1), rig.id(2), rig.id(3)])

        rig.session.send(.surpriseMe)
        XCTAssertTrue(rig.session.surpriseArmed)
        await rig.session.settle()
        // Song 1 stays; the ranked list for the new picks started at 2, and index 3 of it (song 5) leads.
        XCTAssertEqual(rig.upcomingIDs.first, rig.id(1))
        XCTAssertEqual(rig.upcomingIDs[1], rig.id(5), "a pick from outside the top choices")
        XCTAssertEqual(rig.upcomingIDs[2], rig.id(2), "the second new pick is back to normal ranking")
        XCTAssertFalse(rig.session.surpriseArmed, "for the next pick only")
        XCTAssertTrue(rig.session.notes.contains { $0.text.contains("Surprise pick") })

        await rig.playNext()
        XCTAssertEqual(rig.upcomingIDs, [rig.id(5), rig.id(2), rig.id(3)], "later picks follow the ranking again")
    }

    func testSkipCallsAutopilotSkipAndLearns() async throws {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        var skips = 0
        rig.session.skipAction = { skips += 1 }
        await rig.start()
        await rig.playNext()

        rig.session.send(.skip)
        XCTAssertEqual(skips, 1)
        let learned = try XCTUnwrap(rig.ranker.learned.last)
        XCTAssertEqual(learned.feedback, .skip)
        XCTAssertEqual(learned.videoID, rig.id(1), "about the song on air")
        XCTAssertEqual(learned.features, FakeRanker.features(for: rig.candidates[0]), "the features stored for that song")
        XCTAssertEqual(learned.genre, .pop)
        XCTAssertTrue(rig.log.decisions.contains { $0.kind == .feedback && $0.detail["feedback"] == "skip" && $0.videoID == rig.id(1) })

        // Without the seam it asks the Autopilot (which, with no deck host here, does nothing).
        rig.session.skipAction = nil
        rig.session.send(.skip)
        XCTAssertEqual(skips, 1)
        XCTAssertEqual(rig.ranker.learned.filter { $0.feedback == .skip }.count, 2)
    }

    func testLoveLearnsAndEveryFeedbackIsLogged() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start()
        await rig.playNext()
        rig.session.send(.love)
        rig.session.send(.moreEnergy)
        rig.session.send(.chill)
        rig.session.send(.surpriseMe)
        await rig.session.settle()
        XCTAssertEqual(rig.ranker.learned.map(\.feedback), [.love], "set-wide feedback does not teach the ranker about a song")
        XCTAssertEqual(rig.ranker.learned.first?.videoID, rig.id(1))
        let logged = rig.log.decisions.filter { $0.kind == .feedback }.compactMap { $0.detail["feedback"] }
        XCTAssertEqual(logged, ["love", "moreEnergy", "chill", "surpriseMe"])
        XCTAssertEqual(rig.session.feedbackLog.count, 4)
    }

    func testFeedbackBeforeThePlayingPhaseIsIgnored() {
        let rig = SessionRig(count: 5)
        defer { rig.tearDown() }
        rig.session.send(.moreEnergy)
        XCTAssertEqual(rig.session.energyShift, 0)
        XCTAssertTrue(rig.log.decisions.isEmpty)
    }

    func testNotesAreCappedAtFiftyNewestFirst() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        await rig.start()
        for _ in 0..<60 { rig.session.send(.surpriseMe) }
        XCTAssertEqual(rig.session.notes.count, 50)
        XCTAssertTrue(rig.session.notes.first!.text.contains("Surprise"))
        XCTAssertGreaterThanOrEqual(rig.session.notes.first!.at, rig.session.notes.last!.at)
        await rig.session.settle()
    }

    // MARK: Failures keep the music going

    func testPlannerFallbackAddsANoteAndTheSetKeepsPlaying() async {
        let rig = SessionRig(count: 12)
        defer { rig.tearDown() }
        rig.planner.nextOverride = { context in
            let picks = context.ranked.prefix(context.picksWanted).map { SetPick(videoID: $0.candidate.videoID, reason: "Top of the ranking") }
            return SetPlan(picks: Array(picks), isFallback: true)
        }
        await rig.start()
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.upcoming.count, 3)
        XCTAssertTrue(rig.host.autopilot.isEnabled)
        XCTAssertEqual(rig.session.notes.filter { $0.kind == .fallback }.map(\.text), ["The AI does not answer: Lyra picks the songs itself."])
        XCTAssertTrue(rig.log.decisions.contains { $0.kind == .fallback })
        // Another fallback plan does not repeat the note.
        await rig.playNext()
        XCTAssertEqual(rig.session.notes.filter { $0.kind == .fallback }.count, 1)
    }

    func testAFailureAfterTheFirstSongStillKeepsThreeSongsUpcoming() async {
        let rig = SessionRig(count: 12)
        defer { rig.tearDown() }
        await rig.start()
        await rig.playNext()
        rig.planner.nextOverride = { _ in throw FakePlanner.Failure() }
        await rig.playNext()
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.upcoming.count, 3, "the ranker alone filled the queue")
        XCTAssertEqual(rig.upcomingIDs, [rig.id(3), rig.id(4), rig.id(5)])
        XCTAssertTrue(rig.session.notes.contains { $0.kind == .fallback && $0.text == "The AI does not answer: Lyra picks the songs itself." })
        XCTAssertTrue(rig.host.autopilot.isEnabled)

        // The AI comes back.
        rig.planner.nextOverride = nil
        await rig.playNext()
        XCTAssertTrue(rig.session.notes.contains { $0.text.hasPrefix("The AI is back") })
    }

    func testOverBudgetFallsBackWithABudgetNote() async {
        let rig = SessionRig(count: 12)
        defer { rig.tearDown() }
        rig.session.tokenCap = 100
        await rig.start()
        rig.session.budget?.record(AIUsage(inputTokens: 90, outputTokens: 20))
        XCTAssertEqual(rig.session.budget?.canSpend, false)
        rig.planner.nextOverride = { context in
            SetPlan(picks: context.ranked.prefix(context.picksWanted).map { SetPick(videoID: $0.candidate.videoID, reason: "ranking") }, isFallback: true)
        }
        await rig.playNext()
        XCTAssertTrue(rig.session.notes.contains { $0.kind == .fallback && $0.text.hasPrefix("This set's AI limit is used up") })
        XCTAssertEqual(rig.upcoming.count, 3)
    }

    /// The next item after the AI's last song (what the never-dry refill or the user adds).
    private func playForeignItem(_ rig: SessionRig) async {
        let item = AIDJFixtures.candidate(900, plays: 1).queueItem()
        rig.host.queue.append([item])
        rig.host.queue.markPlayed(item.id)
        await rig.session.settle()
    }

    func testRunningOutOfSongsKeepsTheQueueLockedAndEndsWhenTheLastSongFinishes() async {
        let rig = SessionRig(count: 4)
        defer { rig.tearDown() }
        var onAir = true
        rig.session.isMusicPlaying = { onAir }
        await rig.start()
        XCTAssertEqual(rig.upcoming.count, 3)
        XCTAssertTrue(rig.session.pausesQueueRefill)
        await rig.playNext()   // one more song exists
        XCTAssertEqual(rig.upcoming.count, 3)
        await rig.playNext()
        XCTAssertEqual(rig.upcoming.count, 2, "nothing left to add; what is queued plays out")
        await rig.playNext()
        await rig.playNext()   // the last AI song is on air
        XCTAssertEqual(rig.upcoming.count, 0)
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertTrue(rig.session.isWindingDown)
        XCTAssertTrue(rig.session.pausesQueueRefill, "strict: Keep playing never adds off-genre songs during a set")
        rig.session.tick()
        XCTAssertEqual(rig.session.phase, .playing, "still playing its last song")

        onAir = false
        rig.session.tick()
        XCTAssertEqual(rig.session.phase, .off, "the set ends once its last song has finished")
        XCTAssertEqual(rig.sessionEndedCalls, 1)
        XCTAssertTrue(rig.session.notes.contains { $0.text.hasPrefix("Set complete") })
        XCTAssertNil(rig.host.autopilot.transitionAdvisor, "advisor detached")
        XCTAssertFalse(rig.session.pausesQueueRefill, "after the set, Keep playing works again")
    }

    func testFiniteSetEndsAfterTheLastAISongHasPlayed() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        var onAir = true
        rig.session.isMusicPlaying = { onAir }
        await rig.start(length: 5)
        await rig.playNext()
        XCTAssertEqual(rig.upcoming.count, 2)
        rig.clock = rig.clock.addingTimeInterval(210)
        await rig.playNext()
        rig.clock = rig.clock.addingTimeInterval(210)
        await rig.playNext()
        XCTAssertEqual(rig.upcoming.count, 0)
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertTrue(rig.session.pausesQueueRefill)
        XCTAssertEqual(rig.sessionEndedCalls, 0)
        onAir = false
        rig.session.tick()
        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertEqual(rig.sessionEndedCalls, 1)
        rig.session.stop()
        XCTAssertEqual(rig.sessionEndedCalls, 1, "ended once")
    }

    func testAForeignSongMidSetDoesNotEndASetThatCanStillAddSongs() async {
        let rig = SessionRig(count: 30)
        defer { rig.tearDown() }
        await rig.start()
        await playForeignItem(rig)
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.sessionEndedCalls, 0)
    }

    func testMorePoolSongsAreResolvedWhenItRunsLow() async {
        let rig = SessionRig(count: 60)
        defer { rig.tearDown() }
        rig.session.poolTarget = 14
        await rig.start()
        XCTAssertEqual(rig.session.pool.count, 14)
        for _ in 0..<4 { await rig.playNext() }
        XCTAssertGreaterThan(rig.session.pool.count, 14, "pending queries were resolved when fewer than 12 songs were left")
        XCTAssertEqual(rig.upcoming.count, 3)
    }

    func testRestartAfterAFailureWorks() async {
        let rig = SessionRig(count: 5, resolvable: false)
        defer { rig.tearDown() }
        await rig.start()
        guard case .failed = rig.session.phase else { return XCTFail("expected failed") }
        for c in rig.candidates { rig.resolver.table["\(c.artist.lowercased())|\(c.title.lowercased())"] = c }
        await rig.start()
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.upcoming.count, 3)
        XCTAssertEqual(rig.session.notes.filter { $0.text.hasPrefix("Lyra could not") }.count, 0, "notes start fresh")
    }

    // MARK: Refill pause

    func testQueueRefillIsPausedOnlyWhileASetRuns() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        XCTAssertFalse(rig.session.pausesQueueRefill)
        rig.session.start(AIDJSessionRequest(genre: .pop))
        XCTAssertTrue(rig.session.pausesQueueRefill, "warming up")
        await rig.session.settle()
        XCTAssertTrue(rig.session.pausesQueueRefill, "playing")
        rig.session.stop()
        XCTAssertFalse(rig.session.pausesQueueRefill)
    }

    // MARK: Co-pilot

    func testCoPilotProposesThreeAndQueuesNothingUntilApproved() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start(.coPilot)
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertEqual(rig.session.proposals.map(\.id), [rig.id(1), rig.id(2), rig.id(3)])
        XCTAssertEqual(rig.session.proposals.first?.reason, "AI: fits the moment")
        XCTAssertEqual(rig.session.proposals.first?.transitionNote, "Blend it in")
        XCTAssertTrue(rig.upcoming.isEmpty, "nothing queued without an approval")
        XCTAssertFalse(rig.host.autopilot.isEnabled)
        XCTAssertTrue(rig.session.isCoPilot)
        XCTAssertNil(rig.session.coPilotCountdown)
    }

    func testApproveQueuesLearnsAndRefillsTheProposals() async throws {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start(.coPilot)
        rig.session.send(.approve, videoID: rig.id(2))
        await rig.session.settle()

        XCTAssertEqual(rig.upcomingIDs, [rig.id(2)])
        XCTAssertFalse(rig.host.queue.isAutoAdded(rig.upcoming[0].id), "the user approved it: not tagged automatic")
        XCTAssertTrue(rig.host.autopilot.isEnabled, "approving starts Autopilot")
        let learned = try XCTUnwrap(rig.ranker.learned.last)
        XCTAssertEqual(learned.feedback, .approve)
        XCTAssertEqual(learned.videoID, rig.id(2))
        XCTAssertEqual(learned.features, FakeRanker.features(for: rig.candidates[1]))
        XCTAssertEqual(rig.session.proposals.count, 3, "a new proposal takes its place")
        XCTAssertFalse(rig.session.proposals.contains { $0.id == rig.id(2) })
        XCTAssertTrue(rig.log.decisions.contains { $0.kind == .pickQueued && $0.detail["mode"] == "coPilot" })
        XCTAssertTrue(rig.log.decisions.contains { $0.kind == .feedback && $0.detail["feedback"] == "approve" })
        XCTAssertEqual(rig.advisor.prepared.count, 0, "one song: no pair yet")
    }

    func testSwapOffersThreeAlternativesAndTheChosenOneReplacesTheProposal() async throws {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start(.coPilot)
        rig.session.send(.swap, videoID: rig.id(2))
        XCTAssertEqual(rig.session.swappingVideoID, rig.id(2))
        XCTAssertEqual(rig.session.swapOptions.count, 3)
        XCTAssertTrue(rig.session.swapOptions.allSatisfy { o in !rig.session.proposals.contains { $0.id == o.id } })
        let choice = rig.session.swapOptions[1]

        rig.session.chooseSwap(choice.id)
        XCTAssertEqual(rig.session.proposals.map(\.id), [rig.id(1), choice.id, rig.id(3)])
        XCTAssertTrue(rig.session.swapOptions.isEmpty)
        XCTAssertNil(rig.session.swappingVideoID)
        let learned = try XCTUnwrap(rig.ranker.learned.last)
        XCTAssertEqual(learned.feedback, .swap)
        XCTAssertEqual(learned.videoID, rig.id(2), "learned from the song that was swapped out")

        // Cancel leaves everything as it was; the swapped-out song is not offered again.
        rig.session.requestSwap(rig.id(1))
        XCTAssertFalse(rig.session.swapOptions.contains { $0.id == rig.id(2) })
        rig.session.cancelSwap()
        XCTAssertTrue(rig.session.swapOptions.isEmpty)
        XCTAssertEqual(rig.ranker.learned.count, 1)
    }

    func testRemoveDropsTheProposalLearnsAndNeverReturnsIt() async throws {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start(.coPilot)
        rig.session.send(.remove, videoID: rig.id(1))
        await rig.session.settle()
        XCTAssertFalse(rig.session.proposals.contains { $0.id == rig.id(1) })
        XCTAssertEqual(rig.session.proposals.count, 3)
        XCTAssertEqual(rig.ranker.learned.last?.feedback, .remove)
        XCTAssertEqual(rig.ranker.learned.last?.videoID, rig.id(1))
        XCTAssertTrue(rig.upcoming.isEmpty)
        rig.session.send(.moreEnergy)
        await rig.session.settle()
        XCTAssertFalse(rig.session.proposals.contains { $0.id == rig.id(1) }, "a removed song stays out")
    }

    func testCoPilotCountdownRunsWhileASongIsOnAirAndNothingIsApproved() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        var onAir = false
        rig.session.isMusicPlaying = { onAir }
        await rig.start(.coPilot)

        rig.session.tick()
        XCTAssertNil(rig.session.coPilotCountdown, "nothing is playing yet: no countdown")
        onAir = true
        rig.session.tick()
        XCTAssertEqual(rig.session.coPilotCountdown, 60)
        rig.clock = rig.clock.addingTimeInterval(20)
        rig.session.tick()
        XCTAssertEqual(rig.session.coPilotCountdown, 40)

        // An approval cancels it.
        rig.session.approve(rig.id(1))
        await rig.session.settle()
        rig.session.tick()
        XCTAssertNil(rig.session.coPilotCountdown)
    }

    func testTimeoutPlayAIPickApprovesTheTopProposalWithoutLearning() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        rig.session.coPilotTimeout = .playAIPick
        rig.session.isMusicPlaying = { true }
        await rig.start(.coPilot)
        rig.session.tick()
        rig.clock = rig.clock.addingTimeInterval(59)
        rig.session.tick()
        XCTAssertEqual(rig.session.coPilotCountdown, 1)
        XCTAssertTrue(rig.upcoming.isEmpty)

        rig.clock = rig.clock.addingTimeInterval(1)
        rig.session.tick()
        await rig.session.settle()
        XCTAssertEqual(rig.upcomingIDs, [rig.id(1)], "the top proposal plays")
        XCTAssertNil(rig.session.coPilotCountdown)
        XCTAssertTrue(rig.ranker.learned.isEmpty, "a timeout is not the user's choice")
        XCTAssertTrue(rig.host.autopilot.isEnabled)
        XCTAssertTrue(rig.session.notes.contains { $0.text.contains("playing the AI's pick") })
        XCTAssertEqual(rig.session.proposals.count, 3)
        XCTAssertTrue(rig.log.decisions.contains { $0.detail["approvedBy"] == "timeout" })
    }

    func testTimeoutPlayMyQueueLeavesTheQueueAndAutopilotAlone() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        rig.session.coPilotTimeout = .playMyQueue
        rig.session.isMusicPlaying = { true }
        await rig.start(.coPilot)
        let queued = QueueItem(source: .local(path: "/music/next.mp3"), title: "Next", artist: "Me")
        rig.host.queue.append([queued])
        rig.session.tick()
        rig.clock = rig.clock.addingTimeInterval(60)
        rig.session.tick()
        await rig.session.settle()

        XCTAssertEqual(rig.upcoming.map(\.id), [queued.id], "no AI song was queued; the user's song is next")
        XCTAssertFalse(rig.host.autopilot.isEnabled, "Autopilot is not touched")
        XCTAssertNil(rig.session.coPilotCountdown)
        XCTAssertEqual(rig.session.proposals.count, 3, "the proposals stay for later")
        XCTAssertTrue(rig.session.notes.contains { $0.text.contains("playing your queue") })

        // It does not start another countdown right away; the next song starts a new one.
        rig.clock = rig.clock.addingTimeInterval(5)
        rig.session.tick()
        XCTAssertNil(rig.session.coPilotCountdown)
        let mine = QueueItem(source: .local(path: "/music/mine.mp3"), title: "Mine", artist: "Me")
        rig.host.queue.append([mine])
        rig.host.queue.markPlayed(mine.id)
        rig.session.tick()
        XCTAssertEqual(rig.session.coPilotCountdown, 60)
    }

    func testTimeoutPlayMyQueueWithAnEmptyQueuePlaysTheAIPick() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        rig.session.coPilotTimeout = .playMyQueue
        rig.session.isMusicPlaying = { true }
        await rig.start(.coPilot)
        rig.session.tick()
        rig.clock = rig.clock.addingTimeInterval(60)
        rig.session.tick()
        await rig.session.settle()

        XCTAssertEqual(rig.upcomingIDs, [rig.id(1)], "dead air is never an option: the top proposal plays")
        XCTAssertTrue(rig.host.autopilot.isEnabled)
        XCTAssertTrue(rig.session.notes.contains { $0.text.contains("Your queue is empty") })
        XCTAssertTrue(rig.ranker.learned.isEmpty, "a timeout is not the user's choice")
    }

    func testCoPilotKeepsTheRefillPausedEvenWithNothingProposed() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start(.coPilot)
        XCTAssertTrue(rig.session.pausesQueueRefill, "proposals are waiting")
        for proposal in rig.session.proposals { rig.session.remove(proposal.id) }
        XCTAssertTrue(rig.session.proposals.isEmpty)
        XCTAssertTrue(rig.session.pausesQueueRefill, "strict: the queue stays the AI DJ's while the set runs")
        await rig.session.settle()
        XCTAssertEqual(rig.session.proposals.count, 3)
        XCTAssertTrue(rig.session.pausesQueueRefill)

        // An approved song upcoming keeps the pause even with no proposals showing.
        rig.session.approve(rig.session.proposals[0].id)
        XCTAssertTrue(rig.session.pausesQueueRefill)
    }

    func testCountdownDoesNotRunInHandsFreeMode() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        rig.session.isMusicPlaying = { true }
        await rig.start()
        rig.session.tick()
        XCTAssertNil(rig.session.coPilotCountdown)
    }

    func testCoPilotAttachesTheAdvisorAndDetachesOnStop() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        await rig.start(.coPilot)
        XCTAssertTrue(rig.host.autopilot.transitionAdvisor === rig.advisor)
        rig.session.approve(rig.id(1))
        rig.session.approve(rig.id(2))
        await rig.session.settle()
        XCTAssertEqual(rig.advisor.prepared.count, 1, "the approved pair is prepared")
        rig.session.stop()
        XCTAssertNil(rig.host.autopilot.transitionAdvisor)
        XCTAssertTrue(rig.session.proposals.isEmpty)
        XCTAssertNil(rig.session.coPilotCountdown)
    }

    // MARK: Settings seam

    func testStartingWhileRunningIsIgnored() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        await rig.start()
        let calls = rig.resolver.queries.count
        rig.session.start(AIDJSessionRequest(genre: .rock))
        await rig.session.settle()
        XCTAssertEqual(rig.resolver.queries.count, calls)
        XCTAssertEqual(rig.session.request?.genre, .pop)
        XCTAssertEqual(rig.log.begun.count, 1)
    }

    func testSessionDoesNotKeepTheHostAlive() async {
        weak var weakHost: FakeAIDJHost?
        var session: AIDJSessionController?
        autoreleasepool {
            let host = FakeAIDJHost()
            weakHost = host
            let deps = AIDJDependencies(provider: { nil }, resolver: FakeSongResolver(), popularity: FakePopularity(),
                                        ranker: FakeRanker(), planner: FakePlanner(), advisor: FakeAdvisor(),
                                        log: FakeDecisionLog(), profile: { _ in SessionRig.profile() })
            session = AIDJSessionController(host: host, dependencies: deps)
        }
        XCTAssertNil(weakHost, "the session holds its host weakly")
        XCTAssertNotNil(session)
    }
}


// MARK: - Integration fixes (orchestrator)

@MainActor
final class AIDJSessionIntegrationTests: XCTestCase {
    func testRemovedUpcomingAISongsAreReplacedOnTheNextTick() async {
        let rig = SessionRig(count: 30)
        defer { rig.tearDown() }
        await rig.start()
        XCTAssertEqual(rig.upcoming.count, 3)
        rig.host.queue.remove(ids: Set(rig.upcoming.map(\.id)))
        XCTAssertEqual(rig.upcoming.count, 0)

        rig.clock = rig.clock.addingTimeInterval(rig.session.topUpRetrySeconds + 1)
        rig.session.tick()
        await rig.session.settle()
        XCTAssertEqual(rig.upcoming.count, 3, "the hands-free lookahead is restored without a played event")
        XCTAssertEqual(Set(rig.upcomingIDs).count, 3)
    }

    func testTopUpRetriesAreSpacedOut() async {
        let rig = SessionRig(count: 30)
        defer { rig.tearDown() }
        await rig.start()
        rig.host.queue.remove(ids: Set(rig.upcoming.map(\.id)))
        rig.clock = rig.clock.addingTimeInterval(rig.session.topUpRetrySeconds + 1)
        rig.session.tick()
        await rig.session.settle()
        let calls = rig.planner.nextContexts.count
        rig.host.queue.remove(ids: Set(rig.upcoming.map(\.id)))
        rig.session.tick()   // same second: inside the backoff
        await rig.session.settle()
        XCTAssertEqual(rig.planner.nextContexts.count, calls, "no second attempt inside the backoff")
    }

    func testAPlanThatLandsAfterASwapNeverDuplicatesAProposal() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        let gated = GatedPlanner()
        rig.session.makeBudgetedBrains = { _ in (planner: gated, advisor: rig.advisor) }
        await rig.start(.coPilot)
        XCTAssertEqual(rig.session.proposals.count, 3)

        // Remove triggers a top-up whose planner call is held while the user swaps another proposal.
        gated.gate.arm()
        rig.session.send(.remove, videoID: rig.id(3))
        while !gated.gate.hasEntered { await Task.yield() }
        rig.session.requestSwap(rig.id(2))
        let option = rig.session.swapOptions.first
        XCTAssertNotNil(option)
        if let option { rig.session.chooseSwap(option.id) }
        gated.gate.release()
        await rig.session.settle()

        let ids = rig.session.proposals.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "proposal IDs stay unique")
        XCTAssertEqual(ids.count, 3)
    }

    func testStreamBeatMatchingFollowsTheIncomingGridConfidence() async {
        let rig = SessionRig(count: 20)
        defer { rig.tearDown() }
        await rig.start()
        XCTAssertEqual(rig.host.beatMatchCalls.last, false, "no known grid: no beat-matching into the stream")

        let next = rig.upcoming[1]
        var analysis = TrackAnalysis(source: .live, durationSeconds: 200)
        analysis.grid = BeatGrid(bpm: 120, firstBeatSeconds: 0.1, downbeatPhase: 0, confidence: 0.9)
        rig.host.analyses[next.trackID] = analysis
        await rig.playNext()
        XCTAssertEqual(rig.host.beatMatchCalls.last, true, "a remembered confident grid allows beat-matching")

        rig.session.stop()
        XCTAssertEqual(rig.host.beatMatchCalls.last, false, "stopping the set turns it back off")
    }
}

/// Plans the top of the ranked list, holding at `gate` when armed (to interleave user actions with a slow model).
@MainActor
final class GatedPlanner: SetPlanning {
    let gate = TestGate()
    func initialPlan(_ context: PlanningContext) async throws -> SetPlan { SetPlan() }
    func nextPicks(_ context: PlanningContext) async throws -> SetPlan {
        await gate.pass()
        return SetPlan(picks: context.ranked.prefix(context.picksWanted).map { SetPick(videoID: $0.candidate.videoID, reason: "AI") })
    }
}


/// Resolves the first query at once and holds every later one until released (a slow search page).
@MainActor
final class SlowAfterFirstResolver: SongResolving {
    let base: FakeSongResolver
    private var calls = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    var releaseAll = false
    init(_ base: FakeSongResolver) { self.base = base }
    func resolve(_ query: SongQuery) async throws -> TrackCandidate? {
        calls += 1
        if calls > 1, !releaseAll { await withCheckedContinuation { held.append($0) } }
        return try await base.resolve(query)
    }
    var heldCount: Int { held.count }
    func release() {
        releaseAll = true
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }
}

@MainActor
final class AIDJInstantStartTests: XCTestCase {
    private func makeSession(_ resolver: any SongResolving, host: FakeAIDJHost, planner: FakePlanner,
                             popularity: FakePopularity) -> AIDJSessionController {
        let deps = AIDJDependencies(provider: { FakeAIProvider() }, resolver: resolver, popularity: popularity,
                                    ranker: FakeRanker(), planner: planner, advisor: FakeAdvisor(), log: FakeSessionLog(),
                                    profile: { _ in SessionRig.profile() })
        let session = AIDJSessionController(host: host, dependencies: deps)
        session.automaticTicks = false
        return session
    }

    func testHandsFreeStartsPlayingAsSoonAsTheFirstSongIsFound() async throws {
        let candidates = (1...20).map { AIDJFixtures.candidate($0, plays: Int64(10_000 - $0)) }
        let slow = SlowAfterFirstResolver(FakeSongResolver(candidates))
        let host = FakeAIDJHost()
        let planner = FakePlanner()
        let popularity = FakePopularity(top: candidates.map { SongQuery(title: $0.title, artist: $0.artist) })
        let session = makeSession(slow, host: host, planner: planner, popularity: popularity)
        defer { slow.release(); session.stop(); host.autopilot.stop() }

        session.start(AIDJSessionRequest(genre: .pop, mode: .handsFree))
        // Wait until the second search is being held: by then the first song must already be queued.
        for _ in 0..<200 where slow.heldCount == 0 { await Task.yield() }
        XCTAssertGreaterThan(slow.heldCount, 0)
        XCTAssertEqual(session.phase, .playing, "playing while the rest of the set is still being found")
        XCTAssertEqual(host.queue.upcoming.first?.trackID, candidates[0].videoID, "the first song found")
        XCTAssertTrue(host.autopilot.isEnabled, "Autopilot was started for it")
        XCTAssertTrue(session.notes.contains { $0.text.contains("starting right away") })
    }

    func testTheRestOfTheSetFollowsOnceMoreSongsAreFound() async throws {
        let candidates = (1...20).map { AIDJFixtures.candidate($0, plays: Int64(10_000 - $0)) }
        let slow = SlowAfterFirstResolver(FakeSongResolver(candidates))
        slow.releaseAll = true
        let host = FakeAIDJHost()
        let planner = FakePlanner()
        let popularity = FakePopularity(top: candidates.map { SongQuery(title: $0.title, artist: $0.artist) })
        let session = makeSession(slow, host: host, planner: planner, popularity: popularity)
        defer { session.stop(); host.autopilot.stop() }

        session.start(AIDJSessionRequest(genre: .pop, mode: .handsFree))
        await session.settle()
        XCTAssertEqual(host.queue.upcoming.count, 3, "three songs ahead once the pool has grown")
        XCTAssertEqual(Set(host.queue.upcoming.map(\.trackID)).count, 3)
        XCTAssertFalse(planner.nextContexts.isEmpty, "the AI planned the songs after the first")
    }
}
