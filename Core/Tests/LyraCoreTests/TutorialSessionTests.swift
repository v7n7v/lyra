import XCTest
#if canImport(Combine)
import Combine
#endif
@testable import LyraCore

/// A performer that records what it is asked to do. `.wait` can be held until `cancelTutorialActions()`.
@MainActor
final class FakeTutorialPerformer: TutorialActionPerformer {
    var log: [TutorialAction] = []
    var cancelCount = 0
    var holdWaits = false
    /// Called at the start of every `perform`, so a test can look at the session at that moment.
    var onPerform: ((TutorialAction) -> Void)?
    private var pending: CheckedContinuation<Void, Never>?

    func perform(_ action: TutorialAction) async {
        log.append(action)
        onPerform?(action)
        if holdWaits, case .wait = action {
            await withCheckedContinuation { pending = $0 }
        }
    }

    func canPerform(_ action: TutorialAction) -> Bool { true }

    func cancelTutorialActions() {
        cancelCount += 1
        pending?.resume()
        pending = nil
    }

    /// Releases a held wait without counting as a cancel.
    func releaseWait() {
        pending?.resume()
        pending = nil
    }

    var isHoldingWait: Bool { pending != nil }
}

@MainActor
final class TutorialSessionTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var performer: FakeTutorialPerformer!
    private var cancellables: Set<AnyCancellable> = []

    override func setUp() async throws {
        #if !os(Windows)
        try await super.setUp()
        #endif
        suiteName = "lyra.tests.tutorial.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        performer = FakeTutorialPerformer()
        cancellables = []
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        performer = nil
        #if !os(Windows)
        try await super.tearDown()
        #endif
    }

    // MARK: Fixtures

    private func lessonOne() -> TutorialLesson {
        TutorialLesson(id: "one", title: "One", summary: "s", console: .both, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "a", title: "A", body: "Body of A.", anchor: .crate,
                         setup: [.loadSample(sampleID: "ascend", deck: .a, autoPlay: false)],
                         demo: [.caption("first"), .play(.a), .spotlight(.crossfader), .wait(seconds: 1),
                                .caption("second"), .pause(.a)],
                         goal: TutorialGoal(.played, deck: .a, instruction: "Press play on Deck A")),
            TutorialStep(id: "b", title: "B", body: "Body of B.", anchor: .crossfader,
                         goal: TutorialGoal(.crossfaderMoved, instruction: "Move the crossfader")),
            TutorialStep(id: "c", title: "C", body: "Body of C.", anchor: .masterVolume,
                         demo: [.caption("c"), .wait(seconds: 1)]),
        ])
    }

    private func lessonTwo() -> TutorialLesson {
        TutorialLesson(id: "two", title: "Two", summary: "s", console: .advanced, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "d", title: "D", body: "Body of D.", demo: [.glideCrossfader(to: 1, seconds: 2)]),
            TutorialStep(id: "e", title: "E", body: "Body of E."),
        ])
    }

    private func lessonLite() -> TutorialLesson {
        TutorialLesson(id: "lite", title: "Lite", summary: "s", console: .lite, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "f", title: "F", body: "Body of F.", demo: [.mixNow]),
        ])
    }

    private func makeSession(_ lessons: [TutorialLesson], withPerformer: Bool = true) -> TutorialSession {
        let session = TutorialSession(lessons: lessons, defaults: defaults)
        session.pacing = .zero
        session.sleeper = { _ in await Task.yield() }
        if withPerformer { session.performer = performer }
        return session
    }

    private func settle(_ session: TutorialSession) async {
        await session.setupTask?.value
        await session.demoTask?.value
        await session.tourTask?.value
    }

    /// Lets queued main-actor work run until `condition` holds (or gives up).
    private func spin(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { await Task.yield() }
    }

    private func running(_ session: TutorialSession) -> (id: String, step: Int, demo: Bool, goal: Bool, tour: Bool)? {
        guard case .running(let id, let step, let demo, let goal, let tour) = session.state else { return nil }
        return (id, step, demo, goal, tour)
    }

    // MARK: Starting and navigating

    func testStartOpensFirstStepAndRunsSetupWithoutDemoFlag() async {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        XCTAssertEqual(session.state, .running(lessonID: "one", stepIndex: 0, demoPlaying: false, goalMet: false, tour: false))
        XCTAssertEqual(session.spotlight, .crate)
        XCTAssertEqual(session.currentStep?.id, "a")
        XCTAssertEqual(session.currentLesson?.id, "one")
        await settle(session)
        XCTAssertEqual(performer.log, [.loadSample(sampleID: "ascend", deck: .a, autoPlay: false)])
        XCTAssertEqual(running(session)?.demo, false)
    }

    func testStartWithUnknownLessonDoesNothing() {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "nope")
        XCTAssertEqual(session.state, .idle)
    }

    func testStartCancelsWhatWasRunning() async {
        let session = makeSession([lessonOne(), lessonTwo()])
        session.start(lessonID: "one")
        await settle(session)
        performer.holdWaits = true
        session.showMe()
        await spin { self.performer.isHoldingWait }
        XCTAssertTrue(performer.isHoldingWait)
        let cancelsBefore = performer.cancelCount
        session.start(lessonID: "two")
        XCTAssertGreaterThan(performer.cancelCount, cancelsBefore)
        XCTAssertEqual(session.state, .running(lessonID: "two", stepIndex: 0, demoPlaying: false, goalMet: false, tour: false))
        XCTAssertNil(session.caption)
    }

    func testNextAndBackMoveOneStepAndRunTheNewSetup() async {
        let lesson = TutorialLesson(id: "nav", title: "Nav", summary: "s", console: .both, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "a", title: "A", body: "A", anchor: .crate),
            TutorialStep(id: "b", title: "B", body: "B", anchor: .crossfader, setup: [.play(.b)]),
            TutorialStep(id: "c", title: "C", body: "C", anchor: nil),
        ])
        let session = makeSession([lesson])
        session.start(lessonID: "nav")
        session.back()   // nothing before step 0
        XCTAssertEqual(running(session)?.step, 0)
        session.next()
        XCTAssertEqual(running(session)?.step, 1)
        XCTAssertEqual(session.spotlight, .crossfader)
        await settle(session)
        XCTAssertEqual(performer.log, [.play(.b)])
        session.next()
        XCTAssertEqual(running(session)?.step, 2)
        XCTAssertNil(session.spotlight)
        session.back()
        XCTAssertEqual(running(session)?.step, 1)
        XCTAssertEqual(session.spotlight, .crossfader)
        await settle(session)
        XCTAssertEqual(performer.log, [.play(.b), .play(.b)])
    }

    func testNextPastTheLastStepFinishesAndPersistsProgress() {
        let session = makeSession([lessonOne(), lessonTwo()])
        session.start(lessonID: "two")
        session.next()
        XCTAssertEqual(running(session)?.step, 1)
        XCTAssertTrue(session.completedLessons.isEmpty)
        session.next()
        XCTAssertEqual(session.state, .finished(lessonID: "two"))
        XCTAssertNil(session.spotlight)
        XCTAssertEqual(session.completedLessons, ["two"])
        XCTAssertEqual(defaults.array(forKey: TutorialSession.progressKey) as? [String], ["two"])
        // Next after finishing does nothing.
        session.next()
        XCTAssertEqual(session.state, .finished(lessonID: "two"))
    }

    func testProgressIsSortedPersistedAndLoaded() {
        let session = makeSession([lessonOne(), lessonTwo()])
        session.start(lessonID: "two")
        session.next(); session.next()
        session.start(lessonID: "one")
        session.next(); session.next(); session.next()
        XCTAssertEqual(defaults.array(forKey: TutorialSession.progressKey) as? [String], ["one", "two"])

        let again = TutorialSession(lessons: [lessonOne(), lessonTwo()], defaults: defaults)
        XCTAssertEqual(again.completedLessons, ["one", "two"])
    }

    func testGarbageProgressLoadsAsEmpty() {
        defaults.set("not an array", forKey: TutorialSession.progressKey)
        XCTAssertTrue(TutorialSession(lessons: [lessonOne()], defaults: defaults).completedLessons.isEmpty)
        defaults.set([1, 2, 3], forKey: TutorialSession.progressKey)
        XCTAssertTrue(TutorialSession(lessons: [lessonOne()], defaults: defaults).completedLessons.isEmpty)
        defaults.removeObject(forKey: TutorialSession.progressKey)
        XCTAssertTrue(TutorialSession(lessons: [lessonOne()], defaults: defaults).completedLessons.isEmpty)
    }

    func testResetProgressClearsMemoryAndDefaults() {
        let session = makeSession([lessonTwo()])
        session.start(lessonID: "two")
        session.next(); session.next()
        XCTAssertFalse(session.completedLessons.isEmpty)
        session.resetProgress()
        XCTAssertTrue(session.completedLessons.isEmpty)
        XCTAssertNil(defaults.array(forKey: TutorialSession.progressKey))
        XCTAssertTrue(TutorialSession(lessons: [lessonTwo()], defaults: defaults).completedLessons.isEmpty)
    }

    func testOpenPickerStopsWhatIsRunning() async {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        await settle(session)
        XCTAssertNotNil(session.spotlight)
        session.openPicker()
        XCTAssertEqual(session.state, .picker)
        XCTAssertNil(session.caption)
        XCTAssertNil(session.spotlight)
    }

    func testLessonsForConsoleIncludesBothAndKeepsCatalogOrder() {
        let session = makeSession([lessonOne(), lessonTwo(), lessonLite()])
        XCTAssertEqual(session.lessons(for: .advanced).map(\.id), ["one", "two"])
        XCTAssertEqual(session.lessons(for: .lite).map(\.id), ["one", "lite"])
    }

    // MARK: Show me

    func testShowMeRunsDemoInOrderAndHandlesCaptionsAndSpotlightItself() async {
        let session = makeSession([lessonOne()])
        var seen: [(TutorialAction, String?, TutorialAnchor?)] = []
        performer.onPerform = { [weak session] action in
            seen.append((action, session?.caption, session?.spotlight))
        }
        session.start(lessonID: "one")
        await settle(session)
        performer.log.removeAll()
        seen.removeAll()

        session.showMe()
        XCTAssertEqual(running(session)?.demo, true)
        await settle(session)

        XCTAssertEqual(performer.log, [.play(.a), .wait(seconds: 1), .pause(.a)])
        XCTAssertFalse(performer.log.contains(.caption("first")))
        XCTAssertFalse(performer.log.contains(.spotlight(.crossfader)))
        // At each action the session already showed the right caption / spotlight.
        XCTAssertEqual(seen[0].1, "first")
        XCTAssertEqual(seen[0].2, .crate)
        XCTAssertEqual(seen[1].1, "first")
        XCTAssertEqual(seen[1].2, .crossfader)
        XCTAssertEqual(seen[2].1, "second")
        // At the end everything is back.
        XCTAssertEqual(running(session)?.demo, false)
        XCTAssertNil(session.caption)
        XCTAssertEqual(session.spotlight, .crate)
    }

    func testDemoNeverMarksTheGoalMet() async {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        performer.onPerform = { [weak session] action in
            if case .play = action { session?.receive(TutorialSignal(.played, deck: .a)) }
        }
        await settle(session)
        session.showMe()
        await settle(session)
        XCTAssertEqual(running(session)?.goal, false)
    }

    func testShowMeIsANoOpWithoutPerformerOrDemo() async {
        let bare = makeSession([lessonOne()], withPerformer: false)
        bare.start(lessonID: "one")
        bare.showMe()
        XCTAssertEqual(running(bare)?.demo, false)

        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        session.next()   // step "b" has no demo
        session.showMe()
        XCTAssertEqual(running(session)?.demo, false)
        XCTAssertNil(session.demoTask)
    }

    func testShowMeWaitsForSetupToFinish() async {
        let session = makeSession([lessonOne()])
        performer.holdWaits = false
        session.start(lessonID: "one")
        session.showMe()
        await settle(session)
        XCTAssertEqual(performer.log.first, .loadSample(sampleID: "ascend", deck: .a, autoPlay: false))
        XCTAssertEqual(performer.log.dropFirst().first, .play(.a))
    }

    func testShowMeWhileADemoPlaysDoesNotStartASecondOne() async {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        await settle(session)
        performer.log.removeAll()
        performer.holdWaits = true
        session.showMe()
        await spin { self.performer.isHoldingWait }
        session.showMe()
        session.stopDemo()
        await settle(session)
        XCTAssertEqual(performer.log.filter { $0 == .play(.a) }.count, 1)
    }

    func testStopDemoCancelsTheDemoAndTheGlide() async {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        await settle(session)
        performer.log.removeAll()
        performer.holdWaits = true

        session.showMe()
        await spin { self.performer.isHoldingWait }
        XCTAssertTrue(performer.isHoldingWait)
        XCTAssertEqual(session.caption, "first")
        XCTAssertEqual(session.spotlight, .crossfader)

        let cancelsBefore = performer.cancelCount
        session.stopDemo()
        XCTAssertEqual(performer.cancelCount, cancelsBefore + 1)
        XCTAssertEqual(running(session)?.demo, false)
        XCTAssertNil(session.caption)
        XCTAssertEqual(session.spotlight, .crate)
        await settle(session)
        // The rest of the demo never ran.
        XCTAssertEqual(performer.log, [.play(.a), .wait(seconds: 1)])
        XCTAssertNil(session.caption)
    }

    func testNextDuringADemoStopsItAndMoves() async {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        await settle(session)
        performer.holdWaits = true
        session.showMe()
        await spin { self.performer.isHoldingWait }
        let cancelsBefore = performer.cancelCount
        session.next()
        XCTAssertGreaterThan(performer.cancelCount, cancelsBefore)
        XCTAssertEqual(session.state, .running(lessonID: "one", stepIndex: 1, demoPlaying: false, goalMet: false, tour: false))
        XCTAssertNil(session.caption)
        XCTAssertEqual(session.spotlight, .crossfader)
        await settle(session)
        XCTAssertFalse(performer.log.contains(.pause(.a)))
    }

    // MARK: Goals ("Try it")

    func testGoalIsMetOnlyByAMatchingSignal() {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        session.receive(TutorialSignal(.paused, deck: .a))          // wrong kind
        XCTAssertEqual(running(session)?.goal, false)
        session.receive(TutorialSignal(.played, deck: .b))          // right kind, wrong deck
        XCTAssertEqual(running(session)?.goal, false)
        session.receive(TutorialSignal(.played))                    // no deck: not Deck A
        XCTAssertEqual(running(session)?.goal, false)
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(running(session)?.goal, true)
        // It stays met.
        session.receive(TutorialSignal(.paused, deck: .a))
        XCTAssertEqual(running(session)?.goal, true)
    }

    func testAnyDeckGoalAcceptsEitherDeckAndNoDeck() {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        session.next()   // crossfaderMoved, any deck
        session.receive(TutorialSignal(.crossfaderMoved))
        XCTAssertEqual(running(session)?.goal, true)
        session.next()
        session.back()
        XCTAssertEqual(running(session)?.goal, false, "goalMet resets when the step is opened again")
        session.receive(TutorialSignal(.crossfaderMoved, deck: .b))
        XCTAssertEqual(running(session)?.goal, true)
    }

    func testStepWithoutGoalIgnoresSignals() {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        session.next(); session.next()   // step "c": no goal
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(running(session)?.goal, false)
    }

    func testSignalsAreIgnoredWhileADemoPlays() async {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        await settle(session)
        performer.holdWaits = true
        session.showMe()
        await spin { self.performer.isHoldingWait }
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(running(session)?.goal, false)
        session.stopDemo()
        await settle(session)
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(running(session)?.goal, true)
    }

    func testSignalsCausedByTheSetupItselfAreIgnored() async {
        let lesson = TutorialLesson(id: "s", title: "S", summary: "s", console: .both, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "a", title: "A", body: "A", setup: [.wait(seconds: 1)],
                         goal: TutorialGoal(.loaded, instruction: "Load a song")),
        ])
        let session = makeSession([lesson])
        performer.holdWaits = true
        session.start(lessonID: "s")
        await spin { self.performer.isHoldingWait }
        session.receive(TutorialSignal(.loaded, deck: .a))
        XCTAssertEqual(running(session)?.goal, false)
        performer.releaseWait()
        await settle(session)
        session.receive(TutorialSignal(.loaded, deck: .a))
        XCTAssertEqual(running(session)?.goal, true)
    }

    func testSignalsAreIgnoredOutsideALesson() {
        let session = makeSession([lessonOne()])
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(session.state, .idle)
        session.openPicker()
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(session.state, .picker)
    }

    // MARK: Tour

    func testTourWalksEveryStepOfTheConsoleAndRunsTheDemos() async {
        let lessons = [lessonOne(), lessonTwo(), lessonLite()]
        let session = makeSession(lessons)
        var visited: [String] = []
        var sawDemo: [String] = []
        session.$state.sink { state in
            if case .running(let id, let step, let demo, let goal, let tour) = state {
                XCTAssertTrue(tour)
                XCTAssertFalse(goal, "goals are skipped in a tour")
                let key = "\(id)#\(step)"
                if visited.last != key { visited.append(key) }
                if demo { sawDemo.append(key) }
            }
        }.store(in: &cancellables)

        session.startTour(for: .advanced)
        XCTAssertEqual(running(session)?.tour, true)
        await settle(session)

        XCTAssertEqual(visited, ["one#0", "one#1", "one#2", "two#0", "two#1"])
        XCTAssertEqual(sawDemo, ["one#0", "one#2", "two#0"])
        XCTAssertEqual(session.state, .finished(lessonID: "two"))
        XCTAssertEqual(session.completedLessons, ["one", "two"])
        XCTAssertNil(session.caption)
        XCTAssertNil(session.spotlight)
        // Setup first, then the demo's performer actions, step by step.
        XCTAssertEqual(performer.log, [
            .loadSample(sampleID: "ascend", deck: .a, autoPlay: false),
            .play(.a), .wait(seconds: 1), .pause(.a),
            .wait(seconds: 1),
            .glideCrossfader(to: 1, seconds: 2),
        ])
    }

    func testLiteTourUsesTheLiteLessons() async {
        let session = makeSession([lessonOne(), lessonTwo(), lessonLite()])
        session.startTour(for: .lite)
        await settle(session)
        XCTAssertEqual(session.state, .finished(lessonID: "lite"))
        XCTAssertTrue(performer.log.contains(.mixNow))
        XCTAssertFalse(performer.log.contains(.glideCrossfader(to: 1, seconds: 2)))
    }

    func testTourOverTheRealCatalogCoversEveryStepAndEveryDemo() async {
        for console in InterfaceMode.allCases {
            let performer = FakeTutorialPerformer()
            let freshSuite = "\(suiteName).\(console.rawValue)"
            let session = TutorialSession(defaults: UserDefaults(suiteName: freshSuite)!)
            defer { UserDefaults(suiteName: freshSuite)?.removePersistentDomain(forName: freshSuite) }
            session.pacing = .zero
            session.sleeper = { _ in await Task.yield() }
            session.performer = performer
            var visited: [String] = []
            let token = session.$state.sink { state in
                if case .running(let id, let step, _, _, _) = state {
                    let key = "\(id)#\(step)"
                    if visited.last != key { visited.append(key) }
                }
            }
            session.startTour(for: console)
            await settle(session)
            token.cancel()

            let lessons = session.lessons(for: console)
            let expectedSteps = lessons.flatMap { l in l.steps.indices.map { "\(l.id)#\($0)" } }
            XCTAssertEqual(visited, expectedSteps, "\(console)")
            XCTAssertEqual(session.state, .finished(lessonID: lessons.last!.id))
            XCTAssertEqual(session.completedLessons, Set(lessons.map(\.id)))

            func performed(_ actions: [TutorialAction]) -> [TutorialAction] {
                actions.filter { action in
                    switch action {
                    case .caption, .spotlight: return false
                    default: return true
                    }
                }
            }
            let expected = lessons.flatMap(\.steps).flatMap { performed($0.setup) + performed($0.demo) }
            XCTAssertEqual(performer.log, expected, "\(console)")
        }
    }

    func testTourReadingPausesFollowThePacingRules() async {
        let lesson = TutorialLesson(id: "p", title: "P", summary: "s", console: .both, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "short", title: "Short", body: "Hi."),
            TutorialStep(id: "long", title: "Long", body: String(repeating: "x", count: 400)),
            TutorialStep(id: "mid", title: "Mid", body: String(repeating: "x", count: 60)),
            TutorialStep(id: "demo", title: "Demo", body: "Body.", demo: [.play(.a)]),
        ])
        let session = TutorialSession(lessons: [lesson], defaults: defaults)
        session.performer = performer
        let recorder = SleepRecorder()
        session.sleeper = { seconds in await recorder.add(seconds) }
        session.startTour(for: .advanced)
        await settle(session)
        let sleeps = await recorder.values
        XCTAssertEqual(sleeps.count, 5)
        XCTAssertEqual(sleeps[0], 3, accuracy: 0.0001)            // clamp(2 + 0.045*3) -> 3
        XCTAssertEqual(sleeps[1], 8, accuracy: 0.0001)            // clamp(2 + 18) -> 8
        XCTAssertEqual(sleeps[2], 2 + 0.045 * 60, accuracy: 0.0001) // 4.7
        XCTAssertEqual(sleeps[3], 1.0, accuracy: 0.0001)          // the beat before a demo
        XCTAssertEqual(sleeps[4], 1.5, accuracy: 0.0001)          // after a demo
    }

    func testPacingClampsReadingTime() {
        let pacing = TutorialPacing()
        XCTAssertEqual(pacing.readingSeconds(forBody: ""), 3)
        XCTAssertEqual(pacing.readingSeconds(forBody: String(repeating: "a", count: 100)), 6.5, accuracy: 0.0001)
        XCTAssertEqual(pacing.readingSeconds(forBody: String(repeating: "a", count: 240)), 8)
    }

    func testSignalsAreIgnoredDuringATour() async {
        let session = makeSession([lessonOne()])
        performer.holdWaits = true
        session.startTour(for: .advanced)
        await spin { self.performer.isHoldingWait }
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(running(session)?.goal, false)
        session.exit()
        await settle(session)
    }

    func testNextAndBackInsideATourMoveTheTour() async {
        let lesson = TutorialLesson(id: "hold", title: "Hold", summary: "s", console: .both, minutes: 1, symbol: "star", steps: [
            TutorialStep(id: "a", title: "A", body: "A", demo: [.wait(seconds: 1)]),
            TutorialStep(id: "b", title: "B", body: "B", demo: [.wait(seconds: 1)]),
            TutorialStep(id: "c", title: "C", body: "C", demo: [.wait(seconds: 1)]),
        ])
        let session = makeSession([lesson])
        performer.holdWaits = true
        session.startTour(for: .advanced)
        await spin { self.performer.isHoldingWait }
        XCTAssertEqual(running(session)?.step, 0)

        session.next()
        await spin { self.running(session)?.step == 1 && self.performer.isHoldingWait }
        XCTAssertEqual(running(session)?.id, "hold")
        XCTAssertEqual(running(session)?.step, 1)
        XCTAssertEqual(running(session)?.tour, true)

        session.back()
        await spin { self.running(session)?.step == 0 && self.performer.isHoldingWait }
        XCTAssertEqual(running(session)?.step, 0)
        XCTAssertEqual(running(session)?.tour, true)

        session.exit()
        await settle(session)
        XCTAssertEqual(session.state, .idle)
    }

    func testStoppingADemoInATourHandsTheStepBackToTheLearner() async {
        let session = makeSession([lessonOne()])
        performer.holdWaits = true
        session.startTour(for: .advanced)
        await spin { self.performer.isHoldingWait }
        session.stopDemo()
        await settle(session)
        XCTAssertEqual(session.state, .running(lessonID: "one", stepIndex: 0, demoPlaying: false, goalMet: false, tour: false))
        session.receive(TutorialSignal(.played, deck: .a))
        XCTAssertEqual(running(session)?.goal, true)
    }

    func testTourWithNoLessonsForTheConsoleDoesNothing() {
        let session = makeSession([lessonLite()])
        session.startTour(for: .advanced)
        XCTAssertEqual(session.state, .idle)
    }

    // MARK: Exit

    func testExitFromEveryState() async {
        let session = makeSession([lessonOne(), lessonTwo()])

        session.exit()
        XCTAssertEqual(session.state, .idle)

        session.openPicker()
        session.exit()
        XCTAssertEqual(session.state, .idle)

        session.start(lessonID: "one")
        session.exit()
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.spotlight)

        session.start(lessonID: "two")
        session.next(); session.next()
        XCTAssertEqual(session.state, .finished(lessonID: "two"))
        session.exit()
        XCTAssertEqual(session.state, .idle)

        // Mid demo.
        session.start(lessonID: "one")
        await settle(session)
        performer.holdWaits = true
        session.showMe()
        await spin { self.performer.isHoldingWait }
        let cancelsBefore = performer.cancelCount
        session.exit()
        XCTAssertGreaterThan(performer.cancelCount, cancelsBefore)
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.caption)
        XCTAssertNil(session.spotlight)
        await settle(session)
        XCTAssertEqual(session.state, .idle)

        // Mid tour.
        session.startTour(for: .advanced)
        await spin { self.performer.isHoldingWait }
        session.exit()
        await settle(session)
        XCTAssertEqual(session.state, .idle)
        XCTAssertNil(session.caption)
        XCTAssertNil(session.spotlight)
        XCTAssertNil(session.tourTask)
    }

    func testExitDoesNotMarkTheLessonCompleted() {
        let session = makeSession([lessonOne()])
        session.start(lessonID: "one")
        session.next()
        session.exit()
        XCTAssertTrue(session.completedLessons.isEmpty)
        XCTAssertNil(defaults.array(forKey: TutorialSession.progressKey))
    }

    func testSessionIsNotKeptAliveByItsTasks() async {
        weak var weakSession: TutorialSession?
        do {
            let session = makeSession([lessonOne()])
            weakSession = session
            performer.holdWaits = true
            session.startTour(for: .advanced)
            await spin { self.performer.isHoldingWait }
            session.exit()
            await settle(session)
        }
        await spin { weakSession == nil }
        XCTAssertNil(weakSession)
    }
}

/// Collects the sleeps a tour asks for, without actually sleeping.
private actor SleepRecorder {
    private(set) var values: [Double] = []
    func add(_ seconds: Double) { values.append(seconds) }
}
