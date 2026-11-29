import XCTest
@testable import LyraCore

// U1: the moves row aims at the deck you last touched; clicking the letter flips it (plan §4 Mixer). The rules are pure
// (`MovesTargetRules`, `MovesTargetState`), so they are tested without a view model.
final class MovesTargetTests: XCTestCase {
    // MARK: Rules

    func testNothingTouchedFollowsTheCrossfader() {
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: nil, crossfader: -1), .a)
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: nil, crossfader: 0), .a, "the centre is A (today's default)")
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: nil, crossfader: 0.01), .b)
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: nil, crossfader: 1), .b)
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: nil, crossfader: .nan), .a)
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: nil, crossfader: .infinity), .a)
    }

    func testTheLastTouchedDeckBeatsTheCrossfader() {
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: .b, crossfader: -1), .b)
        XCTAssertEqual(MovesTargetRules.target(explicit: nil, lastTouched: .a, crossfader: 1), .a)
    }

    func testAClickedLetterBeatsTheLastTouchedDeck() {
        XCTAssertEqual(MovesTargetRules.target(explicit: .a, lastTouched: .b, crossfader: 1), .a)
        XCTAssertEqual(MovesTargetRules.target(explicit: .b, lastTouched: .a, crossfader: -1), .b)
    }

    func testOtherDeck() {
        XCTAssertEqual(MovesTargetRules.other(than: .a), .b)
        XCTAssertEqual(MovesTargetRules.other(than: .b), .a)
    }

    // MARK: State

    func testATouchAimsTheMovesAndReportsAChangeOnlyOnce() {
        var state = MovesTargetState()
        XCTAssertTrue(state.touch(.b))
        XCTAssertEqual(state.target(crossfader: -1), .b)
        // A knob turn reports hundreds of touches: the repeats change nothing, so a store publishes nothing.
        for _ in 0..<200 { XCTAssertFalse(state.touch(.b)) }
        XCTAssertTrue(state.touch(.a))
        XCTAssertEqual(state.target(crossfader: 1), .a)
    }

    func testClickingTheLetterFlipsTheTargetAndFlipsBack() {
        var state = MovesTargetState()
        // Nothing touched, crossfader at the centre: the moves aim at A; the click picks B.
        state.flip(crossfader: 0)
        XCTAssertEqual(state.target(crossfader: 0), .b)
        state.flip(crossfader: 0)
        XCTAssertEqual(state.target(crossfader: 0), .a)
    }

    func testFlippingTheTouchedDeckPicksTheOther() {
        var state = MovesTargetState()
        state.touch(.a)
        state.flip(crossfader: -1)
        XCTAssertEqual(state.explicit, .b)
        XCTAssertEqual(state.lastTouched, .a, "the touch itself is remembered")
        XCTAssertEqual(state.target(crossfader: -1), .b)
    }

    func testTheNextTouchWinsOverAClickedLetter() {
        var state = MovesTargetState()
        state.touch(.a)
        state.flip(crossfader: 0)
        XCTAssertEqual(state.target(crossfader: 0), .b)
        // Touching the very deck that was already last touched still clears the pin (it is a change of state).
        XCTAssertTrue(state.touch(.a))
        XCTAssertNil(state.explicit)
        XCTAssertEqual(state.target(crossfader: 0), .a)
        // And touching the other deck aims at it.
        state.flip(crossfader: 0)
        XCTAssertTrue(state.touch(.b))
        XCTAssertEqual(state.target(crossfader: 0), .b)
    }

    // MARK: The moves

    func testMovesNameTheTargetDeck() {
        XCTAssertEqual(MixerMove.drop.label(target: .a), "Drop A")
        XCTAssertEqual(MixerMove.echo.label(target: .b), "Echo B")
        XCTAssertEqual(MixerMove.brake.label(target: .a), "Brake A")
        XCTAssertEqual(MixerMove.allCases.count, 3)
        let help = MixerMove.drop.help(target: .a)
        XCTAssertTrue(help.contains("Deck A"))
        XCTAssertTrue(help.contains("Deck B"), "it says how to aim at the other deck")
    }

    func testAMoveLightsOnlyWhileItRunsOnTheDeckTheKeyAimsAt() {
        XCTAssertTrue(MixerMove.drop.isLit(activeStunt: "DROP • DECK A", target: .a))
        XCTAssertFalse(MixerMove.drop.isLit(activeStunt: "DROP • DECK A", target: .b), "running on the other deck")
        XCTAssertFalse(MixerMove.echo.isLit(activeStunt: "DROP • DECK A", target: .a), "a different move")
        XCTAssertTrue(MixerMove.echo.isLit(activeStunt: "ECHO • DECK B", target: .b))
        XCTAssertTrue(MixerMove.brake.isLit(activeStunt: "BRAKE • DECK B", target: .b))
        XCTAssertFalse(MixerMove.brake.isLit(activeStunt: nil, target: .a))
        XCTAssertFalse(MixerMove.brake.isLit(activeStunt: "", target: .a))
    }

    func testTheRunningDeckIsReadFromTheLabel() {
        XCTAssertEqual(MixerMove.runningDeck(in: "ECHO • DECK B"), .b)
        XCTAssertEqual(MixerMove.runningDeck(in: "DROP • DECK A"), .a)
        XCTAssertNil(MixerMove.runningDeck(in: nil))
        XCTAssertNil(MixerMove.runningDeck(in: "something else"))
    }

    // MARK: The crossfader's curve menu

    func testTheCurveMenuListsEveryCurveWithTheCurrentOneTicked() {
        for current in CrossfaderCurve.allCases {
            let entries = CrossfaderCurveEntry.entries(current: current)
            XCTAssertEqual(entries.map(\.curve), CrossfaderCurve.allCases)
            XCTAssertEqual(entries.filter(\.isChecked).map(\.curve), [current])
            XCTAssertTrue(entries.allSatisfy { !$0.caption.isEmpty && !$0.title.isEmpty })
        }
        XCTAssertEqual(CrossfaderCurveEntry.entries(current: .smoothBlend).map(\.title), ["Blend", "Power", "Cut"])
    }

    func testTheCrossfaderTooltipSaysWhereTheCurveLives() {
        let help = CrossfaderCurveEntry.crossfaderHelp(current: .sharpCut)
        XCTAssertTrue(help.contains("Cut"))
        XCTAssertTrue(help.contains("right-click"))
    }
}
