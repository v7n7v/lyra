import XCTest
@testable import LyraCore

// E1 fix 1: a session that ends by a route the app did not start (the strip's or panel's Stop and Close, a set that
// fails or finishes) must not leave the Autopilot on with nothing behind it. The pure rule, and a small mirror of the
// view model's hook driving a real session through Stop and a failed start.

@MainActor
final class AIDJSessionEndPolicyTests: XCTestCase {
    private func act(_ source: AIDJSourceKind?, failed: Bool = false, queueEnded: Bool = false,
                     app: Bool = false, autopilot: Bool = true) -> AIDJSessionEndAction {
        AIDJSessionEndPolicy.action(endedSource: source, failed: failed, endedWithTheQueue: queueEnded,
                                    appInitiated: app, autopilotOn: autopilot)
    }

    // MARK: The rule

    func testAStoppedSetHandsOverToTheQueueWhileTheAutopilotIsOn() {
        XCTAssertEqual(act(.pickForMe), .restartQueue)
    }

    func testAFailedSetHandsOverToTheQueueToo() {
        XCTAssertEqual(act(.pickForMe, failed: true), .restartQueue)
        XCTAssertEqual(act(nil, failed: true), .restartQueue)
    }

    func testAStoppedQueueRunTurnsTheAutopilotOffSoTheKeyAndAutoStayOneSwitch() {
        XCTAssertEqual(act(.yourQueue), .turnAutopilotOff)
        XCTAssertEqual(act(.yourQueue, failed: true), .turnAutopilotOff)
    }

    func testTheQueueEndingWithStopTurnsTheAutopilotOff() {
        XCTAssertEqual(act(.yourQueue, queueEnded: true), .turnAutopilotOff)
        XCTAssertEqual(act(.yourQueue, queueEnded: true, app: true), .turnAutopilotOff)
    }

    func testTheAppsOwnStopsAndRestartsAreLeftAlone() {
        XCTAssertEqual(act(.pickForMe, app: true), .none)
        XCTAssertEqual(act(.yourQueue, app: true), .none)
        XCTAssertEqual(act(.pickForMe, failed: true, app: true), .none)
    }

    func testNothingHappensWhenTheAutopilotIsAlreadyOff() {
        for source in [AIDJSourceKind.pickForMe, .yourQueue, nil] {
            XCTAssertEqual(act(source, autopilot: false), .none)
            XCTAssertEqual(act(source, failed: true, autopilot: false), .none)
        }
        XCTAssertEqual(act(.yourQueue, queueEnded: true, autopilot: false), .none)
    }

    func testAnEndWithNoKnownSourceAndNoFailureChangesNothing() {
        XCTAssertEqual(act(nil), .none)
    }

    // MARK: Driving a real session

    /// What the view model's `aiDJSessionDidEnd` does, over a fake Autopilot switch.
    @MainActor
    final class Mirror {
        let session: AIDJSessionController
        var autopilotOn = true
        var sessionSource: AIDJSourceKind?
        var transitioning = false
        private(set) var actions: [AIDJSessionEndAction] = []

        init(session: AIDJSessionController) {
            self.session = session
            session.onSessionEnded = { [weak self] in self?.didEnd() }
        }

        func start(_ source: AIDJSource) {
            transitioning = true
            session.start(source: source)
            transitioning = false
            sessionSource = source.kind
        }

        private func didEnd() {
            let endedSource = sessionSource
            sessionSource = nil
            var failed = false
            if case .failed = session.phase { failed = true }
            let action = AIDJSessionEndPolicy.action(endedSource: endedSource, failed: failed,
                                                     endedWithTheQueue: session.endedWithTheQueue,
                                                     appInitiated: transitioning, autopilotOn: autopilotOn)
            actions.append(action)
            switch action {
            case .none: break
            case .turnAutopilotOff: autopilotOn = false
            case .restartQueue: start(.yourQueue)
            }
        }
    }

    func testStoppingASetFromTheStripKeepsMixingTheQueue() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        let mirror = Mirror(session: rig.session)
        mirror.start(.pickForMe(AIDJSessionRequest(genre: .pop, mode: .handsFree, lengthMinutes: 60)))
        await rig.session.settle()
        XCTAssertEqual(rig.session.activeSource?.kind, .pickForMe)
        rig.session.stop()   // the strip's Stop
        XCTAssertEqual(mirror.actions, [.restartQueue])
        XCTAssertTrue(mirror.autopilotOn)
        XCTAssertEqual(rig.session.activeSource, .yourQueue, "the queue-only session carries on")
        XCTAssertTrue(rig.session.isActive)
        XCTAssertEqual(mirror.sessionSource, .yourQueue)
    }

    func testStoppingAQueueRunFromTheStripTurnsTheAutopilotOff() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        let mirror = Mirror(session: rig.session)
        mirror.start(.yourQueue)
        rig.session.stop()
        XCTAssertEqual(mirror.actions, [.turnAutopilotOff])
        XCTAssertFalse(mirror.autopilotOn)
        XCTAssertFalse(rig.session.isActive)
    }

    func testASetThatFailsWhileTheAutopilotIsOnFallsBackToTheQueue() async {
        let rig = SessionRig(count: 0)
        defer { rig.tearDown() }
        let mirror = Mirror(session: rig.session)
        mirror.start(.pickForMe(AIDJSessionRequest(genre: .pop, mode: .handsFree, lengthMinutes: 60)))
        await rig.session.settle()
        XCTAssertEqual(mirror.actions, [.restartQueue])
        XCTAssertEqual(rig.session.phase, .playing)
        XCTAssertTrue(rig.session.isQueueDriven)
        XCTAssertTrue(mirror.autopilotOn)
    }

    func testTheAppsOwnStopDoesNotRestartAnything() async {
        let rig = SessionRig(count: 10)
        defer { rig.tearDown() }
        let mirror = Mirror(session: rig.session)
        mirror.start(.pickForMe(AIDJSessionRequest(genre: .pop, mode: .handsFree, lengthMinutes: 60)))
        await rig.session.settle()
        mirror.transitioning = true
        rig.session.stop()
        mirror.transitioning = false
        XCTAssertEqual(mirror.actions, [.none])
        XCTAssertFalse(rig.session.isActive)
    }
}
