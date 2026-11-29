import XCTest
@testable import LyraCore

// U1: the AI DJ Live Strip's pure view model.
final class AIDJLiveStripTests: XCTestCase {
    private func candidate(_ id: String, _ title: String = "Song", _ artist: String = "Artist") -> TrackCandidate {
        TrackCandidate(videoID: id, title: title, artist: artist)
    }

    private func proposal(_ id: String, _ title: String = "Song") -> AIDJProposal {
        AIDJProposal(candidate: candidate(id, title), reason: "fits")
    }

    private func model(phase: AIDJPhase = .playing, status: String = "Now playing: X", notes: [AIDJNote] = [],
                       proposals: [AIDJProposal] = [], swapping: String? = nil, options: [AIDJProposal] = [],
                       countdown: Int? = nil, coPilot: Bool = false) -> AIDJStripModel {
        AIDJStripModel(phase: phase, statusLine: status, notes: notes, proposals: proposals,
                       swappingVideoID: swapping, swapOptions: options, coPilotCountdown: countdown, isCoPilot: coPilot)
    }

    func testLEDFollowsPhase() {
        XCTAssertEqual(model(phase: .playing).led, .playing)
        XCTAssertEqual(model(phase: .warmingUp("Finding songs")).led, .warmingUp)
        XCTAssertEqual(model(phase: .failed("No key")).led, .failed)
        XCTAssertEqual(model(phase: .off).led, .off)
    }

    func testSteeringOnlyWhilePlaying() {
        XCTAssertTrue(model(phase: .playing).steeringEnabled)
        XCTAssertFalse(model(phase: .warmingUp("x")).steeringEnabled)
        XCTAssertFalse(model(phase: .failed("x")).steeringEnabled)
        XCTAssertTrue(model(phase: .failed("x")).isFailed)
    }

    func testHeadlinePrefersNewestNoteWhilePlaying() {
        let notes = [AIDJNote(kind: .song, text: "Newest note"), AIDJNote(kind: .info, text: "Older")]
        XCTAssertEqual(model(notes: notes).headline, "Newest note")
        XCTAssertEqual(model(notes: []).headline, "Now playing: X")
    }

    /// A queue-only run (My queue) has no AI picks and no co-pilot: the strip still reads sensibly.
    @MainActor
    func testAQueueOnlyRunReadsSensiblyWithNoAIPicks() {
        let host = FakeAIDJHost()
        let deps = AIDJDependencies(provider: { nil }, resolver: FakeSongResolver(), popularity: FakePopularity(),
                                    ranker: FakeRanker(), planner: FakePlanner(), advisor: FakeAdvisor(), log: FakeDecisionLog(),
                                    profile: { _ in SessionRig.profile() })
        let session = AIDJSessionController(host: host, dependencies: deps)
        session.automaticTicks = false
        session.start(source: .yourQueue)
        defer { session.stop() }
        XCTAssertTrue(session.isActive, "the strip shows for every AI DJ run, queue-only included")
        let strip = AIDJStripModel(phase: session.phase, statusLine: session.statusLine, notes: session.notes,
                                   proposals: session.proposals, swappingVideoID: session.swappingVideoID,
                                   swapOptions: session.swapOptions, coPilotCountdown: session.coPilotCountdown,
                                   isCoPilot: session.isCoPilot)
        XCTAssertEqual(strip.led, .playing)
        XCTAssertTrue(strip.steeringEnabled)
        XCTAssertEqual(strip.decision, .none)
        XCTAssertFalse(strip.headline.isEmpty)
        XCTAssertTrue(strip.headline.contains("queue") || strip.headline.contains("playbook") || strip.headline.contains("Mixing"))
    }

    func testHeadlineIsTheStatusLineWhileWarmingUpOrFailed() {
        let notes = [AIDJNote(kind: .song, text: "A note")]
        XCTAssertEqual(model(phase: .warmingUp("Finding songs"), status: "Finding songs", notes: notes).headline, "Finding songs")
        XCTAssertEqual(model(phase: .failed("Key rejected"), status: "Key rejected", notes: notes).headline, "Key rejected")
    }

    func testHeadlineIsFlattenedAndCapped() {
        XCTAssertEqual(AIDJStripModel.cleaned("  one\ntwo   three \n"), "one two three")
        let cleaned = AIDJStripModel.cleaned(String(repeating: "a", count: 1000))
        XCTAssertEqual(cleaned.count, AIDJStripModel.maxHeadlineLength)
        XCTAssertTrue(cleaned.hasSuffix("…"))
    }

    func testHandsFreeNeverShowsADecision() {
        let m = model(proposals: [proposal("a")], countdown: 30, coPilot: false)
        XCTAssertEqual(m.decision, .none)
        XCTAssertFalse(m.showsDecision)
    }

    func testCoPilotShowsTheTopProposalWithCountdown() {
        let m = model(proposals: [proposal("a", "First"), proposal("b", "Second")], countdown: 42, coPilot: true)
        guard case .proposal(let p) = m.decision else { return XCTFail("expected a proposal") }
        XCTAssertEqual(p.videoID, "a")
        XCTAssertEqual(p.title, "First")
        XCTAssertEqual(p.countdownSeconds, 42)
    }

    func testCountdownHiddenWhenNotRunningOrZero() {
        guard case .proposal(let none) = model(proposals: [proposal("a")], countdown: nil, coPilot: true).decision,
              case .proposal(let zero) = model(proposals: [proposal("a")], countdown: 0, coPilot: true).decision
        else { return XCTFail("expected proposals") }
        XCTAssertNil(none.countdownSeconds)
        XCTAssertNil(zero.countdownSeconds)
    }

    func testCoPilotWithoutProposalsOrBeforePlayingHasNoDecision() {
        XCTAssertEqual(model(proposals: [], coPilot: true).decision, .none)
        XCTAssertEqual(model(phase: .warmingUp("x"), proposals: [proposal("a")], coPilot: true).decision, .none)
        XCTAssertEqual(model(phase: .failed("x"), proposals: [proposal("a")], coPilot: true).decision, .none)
    }

    func testSwappingListsAtMostThreeOptions() {
        let options = (0..<5).map { proposal("o\($0)", "Option \($0)") }
        let m = model(proposals: [proposal("a")], swapping: "a", options: options, coPilot: true)
        guard case .swapping(let id, let shown, _) = m.decision else { return XCTFail("expected swapping") }
        XCTAssertEqual(id, "a")
        XCTAssertEqual(shown.map(\.id), ["o0", "o1", "o2"])
        XCTAssertEqual(shown.first?.title, "Option 0")
    }

    func testSwappingWithNoOptionsYetIsStillASwap() {
        let m = model(proposals: [proposal("a")], swapping: "a", options: [], coPilot: true)
        XCTAssertEqual(m.decision, .swapping(videoID: "a", options: [], countdownSeconds: nil))
        XCTAssertTrue(m.showsDecision)
    }

    func testSteeringLayoutThresholds() {
        typealias M = AIDJStripModel
        // The Advanced strip at the 1320 pt minimum window is about 1270 pt wide.
        XCTAssertEqual(M.steeringLayout(width: 1270, stacked: false, showsDecision: false), .labelled)
        XCTAssertEqual(M.steeringLayout(width: 1270, stacked: false, showsDecision: true), .iconOnly)
        XCTAssertEqual(M.steeringLayout(width: 1880, stacked: false, showsDecision: true), .labelled)
        // The Lite strip has two rows, so labels survive a co-pilot decision at the minimum width.
        XCTAssertEqual(M.steeringLayout(width: 1250, stacked: true, showsDecision: true), .labelled)
        XCTAssertEqual(M.steeringLayout(width: 700, stacked: true, showsDecision: true), .iconOnly)
        XCTAssertEqual(M.steeringLayout(width: 500, stacked: true, showsDecision: false), .labelled)
    }

    func testSwappingCarriesTheCountdown() {
        func seconds(_ countdown: Int?) -> Int?? {
            guard case .swapping(_, _, let s) = model(proposals: [proposal("a")], swapping: "a", countdown: countdown,
                                                      coPilot: true).decision else { return .none }
            return .some(s)
        }
        XCTAssertEqual(seconds(42), .some(42))
        XCTAssertEqual(seconds(0), .some(nil))
        XCTAssertEqual(seconds(nil), .some(nil))
    }

    func testStripAboveCrateUsesTheRealFloor() {
        let need = AIDJStripModel.slimStripHeight + AIDJStripModel.stripGap + AIDJStripModel.crateFloorHeight
        XCTAssertTrue(AIDJStripModel.showsStripAboveCrate(regionHeight: need, setActive: true, crateOpen: true))
        XCTAssertFalse(AIDJStripModel.showsStripAboveCrate(regionHeight: need - 1, setActive: true, crateOpen: true))
        // About 190 pt of region (1320 x 840, waveform hidden) must still show the countdown.
        XCTAssertTrue(AIDJStripModel.showsStripAboveCrate(regionHeight: 190, setActive: true, crateOpen: true))
        XCTAssertFalse(AIDJStripModel.showsStripAboveCrate(regionHeight: 600, setActive: false, crateOpen: true))
        XCTAssertFalse(AIDJStripModel.showsStripAboveCrate(regionHeight: 600, setActive: true, crateOpen: false))
    }

    // MARK: U1: the strip for a queue-only run

    private func queueDrivenModel(phase: AIDJPhase = .playing) -> AIDJStripModel {
        AIDJStripModel(phase: phase, statusLine: "Mixing your queue", notes: [], proposals: [], swappingVideoID: nil,
                       swapOptions: [], coPilotCountdown: nil, isCoPilot: false, isQueueDriven: true)
    }

    func testAQueueRunHasNoSurpriseButAPlainSetKeepsIt() {
        XCTAssertFalse(queueDrivenModel().showsSurprise)
        XCTAssertTrue(model().showsSurprise, "the default (a set) is unchanged")
        // The other steering buttons still work for a queue run (energy steers the continuation; Skip is the mix).
        XCTAssertTrue(queueDrivenModel().steeringEnabled)
    }

    func testStopSaysWhatItDoesForEachKindOfRun() {
        XCTAssertTrue(queueDrivenModel().stopHelp.contains("off"))
        XCTAssertTrue(model().stopHelp.contains("keeps mixing your queue"))
        XCTAssertEqual(queueDrivenModel(phase: .failed("No key")).stopHelp, "Close the AI DJ")
    }
}
