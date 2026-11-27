import XCTest
@testable import LyraCore

/// The on-screen faders follow a running transition: the recipe's lanes evaluated at the current beat.
final class TransitionVisualTests: XCTestCase {

    func testCrossfadeShareMovesSmoothlyFromOutgoingToIncoming() {
        let r = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: 16))
        XCTAssertNil(r.incomingShare(atBeat: -1), "before the transition nothing moves")
        XCTAssertEqual(r.incomingShare(atBeat: 0) ?? -1, 0, accuracy: 0.01)
        var last: Float = -1
        for beat in stride(from: 0.0, through: 16, by: 0.5) {
            let share = r.incomingShare(atBeat: beat) ?? -1
            XCTAssertGreaterThanOrEqual(share, last - 0.0001, "monotonic at beat \(beat)")
            last = share
        }
        XCTAssertEqual(r.incomingShare(atBeat: 8) ?? -1, 0.5, accuracy: 0.05, "half way at the middle")
        XCTAssertEqual(r.incomingShare(atBeat: 16) ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(r.incomingShare(atBeat: 20) ?? -1, 1, accuracy: 0.001, "holds after the end")
    }

    func testQuickCutJumpsOnTheBeat() {
        let r = RecipeFactory.make(RecipeRequest(kind: .quickCut, lengthBeats: 4))
        let shares = stride(from: 0.0, through: r.lengthBeats, by: 0.25).compactMap { r.incomingShare(atBeat: $0) }
        XCTAssertEqual(shares.last ?? -1, 1, accuracy: 0.001)
        XCTAssertTrue(shares.contains { $0 < 0.01 } || shares.first.map { $0 > 0.99 } == true)
    }

    func testStepAndCurvesMatchTheEngineShapes() {
        let lane = AutomationLane(target: .channelFader(.incoming), points: [
            AutomationPoint(beat: 0, value: 0, curve: .linear),
            AutomationPoint(beat: 4, value: 1, curve: .equalPower),
            AutomationPoint(beat: 8, value: 0.2, curve: .step),
        ])
        XCTAssertNil(lane.value(atBeat: -0.1))
        XCTAssertEqual(lane.value(atBeat: 2) ?? -1, sinf(.pi / 4), accuracy: 0.0001)
        XCTAssertEqual(lane.value(atBeat: 7.9) ?? -1, 1, accuracy: 0.0001, "a step holds until its beat")
        XCTAssertEqual(lane.value(atBeat: 8) ?? -1, 0.2, accuracy: 0.0001)
    }
}
