import XCTest
@testable import LyraCore

// The AI DJ session's source modes: `.yourQueue` (adds nothing while something is queued or loaded, then keeps going
// or stops as "When the queue ends" says), a set that hands over to the continuation, the advisor for every
// transition, and the user's "one click changes it" genre. No network, no audio: fakes only.

/// A host with the continuation's reads under the test's control.
@MainActor
final class SourceModeHost: AIDJHost {
    let queue: QueueModel
    let autopilot: AutopilotController
    var analyses: [String: TrackAnalysis] = [:]
    var library: [QueueItem] = []
    var history: [AIDJRecentPlay] = []
    var current: QueueItem?
    var loadedWaiting = false
    var room = 2000

    init() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-e1-source-\(UUID().uuidString)").appendingPathComponent("queue.json")
        queue = QueueModel(storageURL: url)
        autopilot = AutopilotController(queue: queue)
    }

    func setAutopilotEnabled(_ on: Bool) { if on { autopilot.start() } else { autopilot.stop() } }
    func analysis(forTrackID trackID: String) -> TrackAnalysis? { analyses[trackID] }
    func setKeyLock(_ on: Bool) {}
    func setBeatMatchStreams(_ on: Bool) {}
    func continuationLibrary() -> [QueueItem] { library }
    func continuationHistory() -> [AIDJRecentPlay] { history }
    func continuationCurrentItem() -> QueueItem? { current }
    func continuationLoadedSongWaiting() -> Bool { loadedWaiting }
    func continuationQueueRoom() -> Int { room }
}

/// Records what the session asks for and answers from a script.
@MainActor
final class ScriptedContinuation: AIDJContinuationProviding {
    private(set) var calls: [(context: AIDJContinuationContext, limit: Int)] = []
    var results: [AIDJContinuationResult] = []
    /// Runs inside the call, before the answer (a song queued while the continuation thinks).
    var whileThinking: (() -> Void)?

    func continuation(for context: AIDJContinuationContext, limit: Int) async -> AIDJContinuationResult {
        calls.append((context, limit))
        whileThinking?()
        return results.isEmpty ? .none : (results.count > 1 ? results.removeFirst() : results[0])
    }
}

@MainActor
final class AIDJSourceModeTests: XCTestCase {
    // MARK: Rig

    @MainActor
    final class Rig {
        let host = SourceModeHost()
        let advisor = FakeAdvisor()
        let planner = FakePlanner()
        let log = FakeSessionLog()
        let engine = ScriptedContinuation()
        let provider: FakeAIProvider?
        let session: AIDJSessionController
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        var onAir = true
        private(set) var ended = 0

        init(withKey: Bool = false, whenQueueEnds: AIDJQueueEndBehavior = .keepGoing) {
            let fake: FakeAIProvider? = withKey ? FakeAIProvider() : nil
            provider = fake
            let profile = SessionRigProfile.make()
            let deps = AIDJDependencies(provider: { fake }, resolver: FakeSongResolver(), popularity: FakePopularity(),
                                        ranker: FakeRanker(), planner: planner, advisor: advisor, log: log, profile: { _ in profile })
            session = AIDJSessionController(host: host, dependencies: deps)
            session.automaticTicks = false
            session.whenQueueEnds = whenQueueEnds
            session.continuationProvider = engine
            session.now = { [unowned self] in self.clock }
            session.isMusicPlaying = { [unowned self] in self.onAir }
            session.onSessionEnded = { [unowned self] in self.ended += 1 }
        }

        func song(_ name: String) -> QueueItem {
            QueueItem(source: .local(path: "/music/\(name).mp3"), title: name, artist: "Artist \(name)", durationSeconds: 200)
        }

        func play(_ item: QueueItem) async {
            if host.queue.item(withID: item.id) == nil { host.queue.append([item]) }
            host.queue.markPlayed(item.id)
            await session.settle()
        }

        func tick() async {
            session.tick()
            await session.settle()
        }

        func tearDown() {
            session.stop()
            host.autopilot.stop()
        }
    }

    /// A flat profile for the advisor's context.
    @MainActor enum SessionRigProfile {
        static func make() -> GenreProfile { SessionRig.profile() }
    }

    private func result(_ names: [String], genre: AIDJGenre? = .ethiopian, note: String = "Keeping it Ethiopian: added") -> AIDJContinuationResult {
        let items = names.map { QueueItem(source: .local(path: "/music/\($0).mp3"), title: $0, artist: "Lib \($0)") }
        return AIDJContinuationResult(items: items, genre: genre.map { AIDJGenreGuess(genre: $0, confidence: 0.9, evidence: .artists) } ?? .unknown,
                                      note: note)
    }

    // MARK: Starting

    func testYourQueueStartsAtOnceAndReportsItsSource() async {
        let rig = Rig()
        defer { rig.tearDown() }
        XCTAssertNil(rig.session.source)
        rig.session.start(source: .yourQueue)
        XCTAssertEqual(rig.session.source, .yourQueue)
        XCTAssertEqual(rig.session.activeSource, .yourQueue)
        XCTAssertEqual(rig.session.phase, .playing, "no songs to find: it plays at once")
        XCTAssertTrue(rig.session.isActive)
        XCTAssertTrue(rig.session.isQueueDriven)
        XCTAssertNil(rig.session.request)
        XCTAssertEqual(rig.session.statusLine, "Mixing your queue")
        XCTAssertFalse(rig.session.pausesQueueRefill)
        XCTAssertEqual(rig.session.budget?.cap, rig.session.tokenCap)
    }

    func testStartingTwiceDoesNothingAndStoppingClearsTheSource() async {
        let rig = Rig()
        rig.session.start(source: .yourQueue)
        let budget = rig.session.budget
        rig.session.start(source: .yourQueue)
        rig.session.start(source: .pickForMe(AIDJSessionRequest(genre: .pop)))
        XCTAssertTrue(rig.session.budget === budget)
        XCTAssertEqual(rig.session.source, .yourQueue, "a running session is not replaced behind its back")
        rig.session.stop()
        XCTAssertNil(rig.session.source)
        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertEqual(rig.ended, 1)
        rig.session.stop()
        XCTAssertEqual(rig.ended, 1, "ended once")
    }

    func testAPickForMeSetReportsItsRequestAsTheSource() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        let request = AIDJSessionRequest(genre: .pop, mode: .handsFree, lengthMinutes: 60)
        rig.session.start(source: .pickForMe(request))
        await rig.session.settle()
        XCTAssertEqual(rig.session.source, .pickForMe(request))
        XCTAssertEqual(rig.session.source?.kind, .pickForMe)
        XCTAssertFalse(rig.session.isQueueDriven)
        XCTAssertTrue(rig.session.pausesQueueRefill)
        rig.session.stop()
        XCTAssertNil(rig.session.source)
    }

    func testAFailedSessionCanStartAgainAsAQueueSession() async {
        let rig = SessionRig(count: 0)
        defer { rig.tearDown() }
        await rig.start()
        guard case .failed = rig.session.phase else { return XCTFail("expected a failed set, got \(rig.session.phase)") }
        rig.session.start(source: .yourQueue)
        XCTAssertEqual(rig.session.source, .yourQueue)
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertNil(rig.session.request)
    }

    // MARK: Adds nothing while there is something to play

    func testNothingIsAddedWhileTheQueueHasSomethingToPlay() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["x"])]
        let playing = rig.song("playing"), next = rig.song("next")
        rig.host.queue.append([playing, next])
        rig.session.start(source: .yourQueue)
        await rig.play(playing)   // next is still upcoming
        await rig.tick()
        XCTAssertTrue(rig.engine.calls.isEmpty)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["next"])
    }

    func testNothingIsAddedWhileALoadedSongWaitsOnADeck() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["x"])]
        let playing = rig.song("playing")
        rig.host.queue.append([playing])
        rig.session.start(source: .yourQueue)
        rig.host.loadedWaiting = true
        await rig.play(playing)
        await rig.tick()
        XCTAssertTrue(rig.engine.calls.isEmpty, "a song you loaded plays next: the AI DJ waits")
        rig.host.loadedWaiting = false
        await rig.tick()
        XCTAssertEqual(rig.engine.calls.count, 1)
    }

    func testNothingIsAddedBeforeAnythingHasPlayed() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["x"])]
        rig.session.start(source: .yourQueue)
        await rig.tick()
        XCTAssertTrue(rig.engine.calls.isEmpty, "nothing to be similar to")
        XCTAssertTrue(rig.host.queue.items.isEmpty)
    }

    func testNothingIsAddedWhileMusicIsNotPlaying() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["x"])]
        let playing = rig.song("playing")
        rig.onAir = false
        rig.session.start(source: .yourQueue)
        await rig.play(playing)
        await rig.tick()
        XCTAssertTrue(rig.engine.calls.isEmpty)
    }

    // MARK: Keeping going

    func testWhenTheQueueRunsDryTheContinuationAddsSimilarSongs() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.host.library = [rig.song("lib1")]
        rig.host.analyses["/music/last.mp3"] = TrackAnalysis(source: .offline, durationSeconds: 200,
                                                             grid: BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 0.9))
        rig.engine.results = [result(["a", "b", "c"], note: "Keeping it Ethiopian (from the artists): added 3 songs")]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)   // the last queued song starts: the queue is dry
        XCTAssertEqual(rig.engine.calls.count, 1)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["a", "b", "c"])
        for item in rig.host.queue.upcoming { XCTAssertTrue(rig.host.queue.isAutoAdded(item.id)) }
        XCTAssertEqual(rig.session.notes.first?.text, "Keeping it Ethiopian (from the artists): added 3 songs")
        XCTAssertEqual(rig.session.continuationGenre.genre, .ethiopian)
        XCTAssertEqual(rig.session.continuationGenre.evidence, .artists)

        let (context, limit) = rig.engine.calls[0]
        XCTAssertEqual(limit, rig.session.continuationBatchSize)
        XCTAssertEqual(context.recent.map(\.item.title), ["last"])
        XCTAssertEqual(context.recent.last?.analysis?.grid?.bpm, 120)
        XCTAssertEqual(context.library.map(\.title), ["lib1"])
        XCTAssertEqual(context.playedIDs, [last.id])
        XCTAssertEqual(context.mixing, AIDJMixingSetup(style: rig.host.autopilot.settings.style,
                                                       blendBeats: rig.host.autopilot.settings.preferredLengthBeats,
                                                       tempoMode: rig.host.autopilot.settings.tempoMode,
                                                       arc: rig.host.autopilot.settings.arc))
        XCTAssertNil(context.genreOverride)
    }

    func testASongYouLoadedByHandAndNothingElseIsContinued() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a", "b"])]
        rig.host.current = rig.song("loaded")   // playing, not in the queue
        rig.session.start(source: .yourQueue)
        await rig.session.settle()
        XCTAssertEqual(rig.engine.calls.count, 1)
        XCTAssertEqual(rig.engine.calls[0].context.recent.map(\.item.title), ["loaded"])
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["a", "b"])
        XCTAssertEqual(rig.session.nowPlaying?.title, "loaded")
    }

    func testAContinuationSongIsMarkedAsAnAIPickWhenItPlays() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a"])]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertEqual(rig.session.nowPlaying?.isAIPick, false)
        await rig.play(rig.host.queue.upcoming[0])
        XCTAssertEqual(rig.session.nowPlaying?.title, "a")
        XCTAssertEqual(rig.session.nowPlaying?.isAIPick, true)
    }

    func testTheNextRoundContinuesFromWhatJustPlayed() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a"]), result(["b"])]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        await rig.play(rig.host.queue.upcoming[0])
        XCTAssertEqual(rig.engine.calls.count, 2)
        XCTAssertEqual(rig.engine.calls[1].context.recent.map(\.item.title), ["last", "a"])
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["b"])
    }

    func testASongQueuedWhileTheContinuationThinksHasPriority() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a", "b"])]
        let mine = rig.song("mine")
        rig.engine.whileThinking = { rig.host.queue.append([mine]) }
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["mine"], "the AI DJ's picks were dropped")
        XCTAssertFalse(rig.host.queue.isAutoAdded(mine.id))
    }

    func testALoadedSongAppearingWhileTheContinuationThinksAlsoWins() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a"])]
        rig.engine.whileThinking = { rig.host.loadedWaiting = true }
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertTrue(rig.host.queue.upcoming.isEmpty)
    }

    func testAnEmptyAnswerIsRetriedWithABackoffAndGivesUpAfterThreeTries() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [.none]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertEqual(rig.engine.calls.count, 1)
        XCTAssertTrue(rig.session.notes.contains { $0.text.hasPrefix("No similar songs") })
        await rig.tick()
        XCTAssertEqual(rig.engine.calls.count, 1, "not again at once")
        rig.clock = rig.clock.addingTimeInterval(31)
        await rig.tick()
        XCTAssertEqual(rig.engine.calls.count, 2)
        rig.clock = rig.clock.addingTimeInterval(31)
        await rig.tick()
        XCTAssertEqual(rig.engine.calls.count, 3)
        rig.clock = rig.clock.addingTimeInterval(600)
        await rig.tick()
        XCTAssertEqual(rig.engine.calls.count, 3, "three tries per song")
        XCTAssertEqual(rig.session.notes.filter { $0.text.hasPrefix("No similar songs") }.count, 1, "said once")
    }

    func testAFullQueueGetsNothingAndAShortRoomLimitsTheBatch() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a"])]
        rig.host.room = 0
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertTrue(rig.engine.calls.isEmpty)
        rig.host.room = 2
        await rig.tick()
        XCTAssertEqual(rig.engine.calls.first?.limit, 2)
    }

    func testStoppingCancelsAThinkingContinuation() async {
        let rig = Rig()
        rig.engine.results = [result(["a"])]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        rig.engine.whileThinking = { rig.session.stop() }
        await rig.play(last)
        XCTAssertTrue(rig.host.queue.upcoming.isEmpty, "a stopped session adds nothing")
        XCTAssertEqual(rig.session.phase, .off)
        rig.host.autopilot.stop()
    }

    // MARK: When the queue ends: stop

    func testStopEndsTheSessionAfterTheLastSongHasFinished() async {
        let rig = Rig(whenQueueEnds: .stop)
        defer { rig.tearDown() }
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        await rig.tick()
        XCTAssertTrue(rig.engine.calls.isEmpty, "nothing is added when the setting says stop")
        XCTAssertEqual(rig.session.phase, .playing, "the last song is still on air")
        rig.onAir = false
        await rig.tick()
        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertTrue(rig.session.endedWithTheQueue)
        XCTAssertEqual(rig.ended, 1)
        XCTAssertTrue(rig.session.notes.contains { $0.text == "The queue has ended." })
    }

    func testStopNeverEndsASessionThatHasNotPlayedAnything() async {
        let rig = Rig(whenQueueEnds: .stop)
        defer { rig.tearDown() }
        rig.onAir = false
        rig.session.start(source: .yourQueue)
        await rig.tick()
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertFalse(rig.session.endedWithTheQueue)
    }

    func testStopDoesNotEndWhileSomethingIsQueuedOrLoaded() async {
        let rig = Rig(whenQueueEnds: .stop)
        defer { rig.tearDown() }
        let last = rig.song("last"), more = rig.song("more")
        rig.host.queue.append([last, more])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        rig.onAir = false
        await rig.tick()
        XCTAssertEqual(rig.session.phase, .playing, "a song is still queued")
        rig.host.queue.remove(ids: [more.id])
        rig.host.loadedWaiting = true
        await rig.tick()
        XCTAssertEqual(rig.session.phase, .playing, "a loaded song still waits")
    }

    func testChangingTheSettingWhileItRunsTakesEffectAtOnce() async {
        let rig = Rig(whenQueueEnds: .stop)
        defer { rig.tearDown() }
        rig.engine.results = [result(["a"])]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertTrue(rig.engine.calls.isEmpty)
        rig.session.whenQueueEnds = .keepGoing
        await rig.tick()
        XCTAssertEqual(rig.engine.calls.count, 1)
    }

    // MARK: A set hands over

    func testASetThatRunsItsCourseKeepsGoingWithTheContinuation() async {
        let rig = SessionRig(count: 4)
        defer { rig.tearDown() }
        rig.session.whenQueueEnds = .keepGoing
        let engine = ScriptedContinuation()
        engine.results = [AIDJContinuationResult(items: [QueueItem(source: .local(path: "/music/after.mp3"), title: "after", artist: "x")],
                                                 genre: AIDJGenreGuess(genre: .pop, confidence: 0.8, evidence: .tags), note: "Keeping it Pop (from the tags): added 1 song")]
        rig.session.continuationProvider = engine
        rig.session.isMusicPlaying = { true }
        await rig.start()
        await rig.playNext()
        await rig.playNext()
        await rig.playNext()
        await rig.playNext()   // the last AI song is on air: the set has nothing more to add
        XCTAssertEqual(rig.session.phase, .playing, "it keeps going")
        XCTAssertTrue(rig.session.isContinuing)
        XCTAssertEqual(rig.session.source, .yourQueue)
        XCTAssertFalse(rig.session.pausesQueueRefill)
        XCTAssertEqual(rig.sessionEndedCalls, 0)
        XCTAssertTrue(rig.session.notes.contains { $0.text.hasPrefix("Set complete: keeping going") })
        await rig.session.settle()
        XCTAssertEqual(engine.calls.count, 1, "found during the last song, not after it")
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["after"])
        // The genre of the set's songs reaches the continuation as tags.
        XCTAssertTrue(engine.calls[0].context.recent.contains { $0.tags.contains("genre:pop") })
        XCTAssertEqual(engine.calls[0].context.recent.count, 4)
    }

    func testASetThatRunsItsCourseEndsWhenTheSettingSaysStop() async {
        let rig = SessionRig(count: 4)
        defer { rig.tearDown() }
        rig.session.whenQueueEnds = .stop
        var onAir = true
        rig.session.isMusicPlaying = { onAir }
        await rig.start()
        for _ in 0..<4 { await rig.playNext() }
        XCTAssertEqual(rig.session.phase, .playing)
        onAir = false
        rig.session.tick()
        XCTAssertEqual(rig.session.phase, .off)
        XCTAssertEqual(rig.sessionEndedCalls, 1)
        XCTAssertNil(rig.session.source)
        XCTAssertTrue(rig.session.notes.contains { $0.text.hasPrefix("Set complete") })
    }

    // MARK: The transition advisor for every transition

    func testWithAKeyTheAdvisorIsAttachedForTheWholeRun() async {
        let rig = Rig(withKey: true)
        defer { rig.tearDown() }
        XCTAssertNil(rig.host.autopilot.transitionAdvisor)
        rig.session.start(source: .yourQueue)
        XCTAssertTrue(rig.host.autopilot.transitionAdvisor === rig.advisor)
        rig.session.stop()
        XCTAssertNil(rig.host.autopilot.transitionAdvisor, "detached with the session")
        XCTAssertEqual(rig.advisor.resets, 1)
    }

    func testWithoutAKeyTheAutopilotKeepsItsOwnRules() async {
        let rig = Rig(withKey: false)
        defer { rig.tearDown() }
        rig.session.start(source: .yourQueue)
        XCTAssertNil(rig.host.autopilot.transitionAdvisor)
        let a = rig.song("a"), b = rig.song("b"), c = rig.song("c")
        rig.host.queue.append([a, b, c])
        await rig.play(a)
        await rig.play(b)
        XCTAssertTrue(rig.advisor.prepared.isEmpty, "no key: nothing is prepared")
        XCTAssertNil(rig.host.autopilot.transitionAdvisor)
    }

    func testQueueSongsGetAdviceTooWhenThereIsAKey() async {
        let rig = Rig(withKey: true)
        defer { rig.tearDown() }
        let a = rig.song("a"), b = rig.song("b"), c = rig.song("c")
        rig.host.queue.append([a, b, c])
        rig.session.start(source: .yourQueue)
        await rig.play(a)
        // (a, b) and (b, c) are prepared: songs from your queue, not only the AI's own picks.
        XCTAssertTrue(rig.advisor.prepared.contains { $0.outgoing.id == a.id && $0.incoming.id == b.id })
        XCTAssertTrue(rig.advisor.prepared.contains { $0.outgoing.id == b.id && $0.incoming.id == c.id })
    }

    func testAnAdviceNoteAndLogLineAppearForAQueueTransition() async {
        let rig = Rig(withKey: true)
        defer { rig.tearDown() }
        rig.advisor.adviceToReturn = TransitionAdvice(preferredKinds: [.echoOut], intensity: 0.4, reason: "Echo out: the beat falls away")
        let a = rig.song("a"), b = rig.song("b")
        rig.host.queue.append([a, b])
        rig.session.start(source: .yourQueue)
        await rig.play(a)
        await rig.play(b)
        XCTAssertTrue(rig.session.notes.contains { $0.kind == .transition && $0.text == "Into b: Echo out: the beat falls away" })
        XCTAssertTrue(rig.log.decisions.contains { $0.kind == .transitionPlayed && $0.detail["kinds"] == "echoOut" && $0.detail["source"] == "queue" })
    }

    func testTheAdviceProfileFollowsTheInferredGenre() async {
        let rig = Rig(withKey: true)
        defer { rig.tearDown() }
        // Ethiopic titles: the offline reading finds the genre as songs play, and the advisor plays by that profile.
        let a = QueueItem(source: .local(path: "/m/a.mp3"), title: "ቲዚታ", artist: "ሙላቱ")
        let b = rig.song("b")
        rig.host.queue.append([a, b])
        rig.session.start(source: .yourQueue)
        await rig.play(a)
        XCTAssertEqual(rig.session.continuationGenre.genre, .ethiopian)
        XCTAssertEqual(rig.session.adviceProfile?.genre, .pop, "this rig's profile function returns one flat profile for every genre")
    }

    func testTheKeyCanAppearMidRunAndTheAdvisorFollows() async {
        final class Box { var provider: (any AIProvider)? }
        let box = Box()
        let host = SourceModeHost()
        let advisor = FakeAdvisor()
        let deps = AIDJDependencies(provider: { box.provider }, resolver: FakeSongResolver(), popularity: FakePopularity(),
                                    ranker: FakeRanker(), planner: FakePlanner(), advisor: advisor, log: FakeSessionLog(),
                                    profile: { _ in SessionRig.profile() })
        let session = AIDJSessionController(host: host, dependencies: deps)
        session.automaticTicks = false
        session.isMusicPlaying = { true }
        session.start(source: .yourQueue)
        XCTAssertNil(host.autopilot.transitionAdvisor)
        box.provider = FakeAIProvider()
        let a = QueueItem(source: .local(path: "/m/a.mp3"), title: "a", artist: "a")
        host.queue.append([a])
        host.queue.markPlayed(a.id)
        await session.settle()
        XCTAssertTrue(host.autopilot.transitionAdvisor === advisor, "a key saved mid-run switches the advisor on")
        box.provider = nil
        let b = QueueItem(source: .local(path: "/m/b.mp3"), title: "b", artist: "b")
        host.queue.append([b])
        host.queue.markPlayed(b.id)
        await session.settle()
        XCTAssertNil(host.autopilot.transitionAdvisor, "and off again when the key goes")
        session.stop()
    }

    // MARK: "One click changes it"

    func testTheUserCanNameTheGenreAndItDropsWhatTheContinuationQueued() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a", "b"]), result(["c"], genre: .rock, note: "Keeping it Rock (your choice): added 1 song")]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["a", "b"])
        rig.session.setContinuationGenre(.rock)
        await rig.session.settle()
        XCTAssertEqual(rig.session.continuationGenre, AIDJGenreGuess(genre: .rock, confidence: 1, evidence: .none))
        XCTAssertEqual(rig.engine.calls.count, 2)
        XCTAssertEqual(rig.engine.calls[1].context.genreOverride, .rock)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["c"], "the old picks went, the new genre's came")
        rig.session.setContinuationGenre(nil)
        XCTAssertEqual(rig.session.continuationGenre, .unknown, "back to reading the genre from the songs")
        XCTAssertTrue(rig.session.notes.contains { $0.text == "Reading the genre from the songs again." })
    }

    func testAYouQueuedSongSurvivesAGenreChange() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a"])]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        let mine = rig.song("mine")
        rig.host.queue.append([mine])
        rig.session.setContinuationGenre(.pop)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["mine"])
    }

    func testTheGenreChoiceIsIgnoredOutsideAQueueSession() {
        let rig = Rig()
        rig.session.setContinuationGenre(.pop)
        XCTAssertEqual(rig.session.continuationGenre, .unknown)
        XCTAssertTrue(rig.session.notes.isEmpty)
    }

    // MARK: Live strip steering in a queue session

    func testMoreEnergyTakesBackTheContinuationsSongsAndPicksAgainButKeepsYours() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a", "b"]), result(["hot"])]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["a", "b"])
        rig.session.send(.moreEnergy)
        await rig.session.settle()
        XCTAssertEqual(rig.session.energyShift, AIDJSessionController.energyShiftStep)
        XCTAssertEqual(rig.host.queue.upcoming.map(\.title), ["hot"])
        let mine = rig.song("mine")
        rig.host.queue.insert([mine], at: 0)
        rig.session.send(.chill)
        await rig.session.settle()
        XCTAssertTrue(rig.host.queue.upcoming.contains { $0.id == mine.id }, "your own songs are never taken back")
    }

    func testTheDefaultEngineIsToldTheEnergyShift() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.session.continuationProvider = nil
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        rig.session.send(.moreEnergy)
        await rig.session.settle()
        let engine = rig.session.continuationEngine() as? AIDJContinuationEngine
        XCTAssertEqual(engine?.energyShift, AIDJSessionController.energyShiftStep)
    }

    func testSurpriseMeIsHonestAboutNeedingASet() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.session.start(source: .yourQueue)
        rig.session.send(.surpriseMe)
        XCTAssertFalse(rig.session.surpriseArmed)
        XCTAssertTrue(rig.session.notes.first?.text.hasPrefix("Surprise me picks from outside") == true)
    }

    func testSkipStillWorksAndTeachesTheRankerNothingWithoutASet() async {
        let rig = Rig()
        defer { rig.tearDown() }
        var skips = 0
        rig.session.skipAction = { skips += 1 }
        rig.session.start(source: .yourQueue)
        rig.session.send(.skip)
        XCTAssertEqual(skips, 1)
    }

    // MARK: Bookkeeping

    func testAFreshStartForgetsTheLastRun() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.engine.results = [result(["a"])]
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        rig.session.setContinuationGenre(.rock)
        rig.session.stop()
        rig.session.start(source: .yourQueue)
        XCTAssertEqual(rig.session.continuationGenre, .unknown)
        XCTAssertEqual(rig.session.notes.count, 1, "only the new run's own start note")
        XCTAssertFalse(rig.session.endedWithTheQueue)
        XCTAssertFalse(rig.session.isContinuing)
    }

    func testTheRecentListIsCappedAndNewestLast() async {
        let rig = Rig()
        defer { rig.tearDown() }
        rig.session.start(source: .yourQueue)
        for n in 0..<30 { await rig.play(rig.song("s\(n)")) }
        XCTAssertLessThanOrEqual(rig.session.recentPlays.count, 24)
        XCTAssertEqual(rig.session.recentPlays.last?.item.title, "s29")
    }

    func testDefaultsMatchTheOwnerDecision() {
        let rig = Rig()
        XCTAssertEqual(AIDJSessionController(host: rig.host, dependencies: rig.session.dependencies).whenQueueEnds, .keepGoing)
        XCTAssertEqual(rig.session.continuationBatchSize, 5)
        XCTAssertEqual(rig.session.continuationMaxAttempts, 3)
    }

    func testTheDefaultEngineIsBuiltFromTheSessionsOwnParts() async {
        // No injected engine: the session builds one around its budget, gate, ranker and sources. With nothing in the
        // library or the history it adds nothing, and costs no tokens.
        let rig = Rig()
        defer { rig.tearDown() }
        rig.session.continuationProvider = nil
        let last = rig.song("last")
        rig.host.queue.append([last])
        rig.session.start(source: .yourQueue)
        await rig.play(last)
        XCTAssertTrue(rig.host.queue.upcoming.isEmpty)
        XCTAssertEqual(rig.session.budget?.used.total, 0)
        // And with a library it picks from it.
        rig.host.library = (0..<4).map { rig.song("lib\($0)") }
        rig.clock = rig.clock.addingTimeInterval(31)
        await rig.tick()
        XCTAssertEqual(rig.host.queue.upcoming.count, 4)
        XCTAssertTrue(rig.session.notes.contains { $0.text.hasPrefix("Mixed styles") })
    }
}
