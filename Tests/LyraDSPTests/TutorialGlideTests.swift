import XCTest
import LyraCore

/// Learn Lyra: the glide maths behind "Show me" fader, knob and crossfader moves.
final class TutorialGlideTests: XCTestCase {

    // MARK: Endpoints

    func testLastValueIsExactlyTheTarget() {
        for target in [1.0, -1.0, 0.0, 0.3333333, 2.0] {
            let values = TutorialGlide.values(from: 0.123, to: target, seconds: 1.7)
            XCTAssertEqual(values.last, target)
        }
    }

    func testStartingValueIsNotRepeated() {
        let values = TutorialGlide.values(from: 0, to: 1, seconds: 1)
        XCTAssertNotEqual(values.first, 0, "the console already shows the starting value")
        XCTAssertGreaterThan(values.first ?? 0, 0)
    }

    // MARK: Shape

    func testRisingGlideIsMonotonicAndStaysBetweenTheEnds() {
        let values = TutorialGlide.values(from: -1, to: 1, seconds: 3)
        XCTAssertEqual(values, values.sorted())
        XCTAssertTrue(values.allSatisfy { $0 >= -1 && $0 <= 1 })
    }

    func testFallingGlideIsMonotonic() {
        let values = TutorialGlide.values(from: 1, to: 0, seconds: 2)
        XCTAssertEqual(values, values.sorted(by: >))
        XCTAssertEqual(values.last, 0)
    }

    func testEaseInOutStartsAndEndsSlowlyAndPassesTheMiddle() {
        XCTAssertEqual(TutorialGlide.ease(0), 0)
        XCTAssertEqual(TutorialGlide.ease(1), 1)
        XCTAssertEqual(TutorialGlide.ease(0.5), 0.5, accuracy: 1e-12)
        XCTAssertLessThan(TutorialGlide.ease(0.1), 0.1)
        XCTAssertGreaterThan(TutorialGlide.ease(0.9), 0.9)
        XCTAssertEqual(TutorialGlide.ease(-3), 0)
        XCTAssertEqual(TutorialGlide.ease(7), 1)
    }

    func testSamplesAreSymmetricAboutTheMiddle() {
        let values = TutorialGlide.values(from: 0, to: 1, seconds: 2)   // 60 steps
        XCTAssertEqual(values.count, 60)
        XCTAssertEqual(values[29], 0.5, accuracy: 1e-9)
        // value at step i (t = (i+1)/60) mirrors the value at step 58 - i
        for i in 0..<29 {
            XCTAssertEqual(values[i], 1 - values[58 - i], accuracy: 1e-9)
        }
    }

    // MARK: Step count

    func testStepCountFollowsTheDurationAtThirtyHertz() {
        XCTAssertEqual(TutorialGlide.values(from: 0, to: 1, seconds: 1).count, 30)
        XCTAssertEqual(TutorialGlide.values(from: 0, to: 1, seconds: 2.5).count, 75)
        XCTAssertEqual(TutorialGlide.values(from: 0, to: 1, seconds: 4, hz: 10).count, 40)
    }

    func testAShortGlideStillHasAtLeastTwoSteps() {
        XCTAssertEqual(TutorialGlide.values(from: 0, to: 1, seconds: 0.001).count, 2)
        XCTAssertEqual(TutorialGlide.values(from: 0, to: 1, seconds: 0.02).count, 2)
    }

    func testIntervalTimesStepsIsTheDuration() {
        let plan = TutorialGlide.plan(from: 0, to: 1, seconds: 3)
        XCTAssertEqual(plan.interval * Double(plan.values.count), 3, accuracy: 1e-9)
        XCTAssertEqual(plan.interval, 1.0 / 30.0, accuracy: 1e-9)
    }

    func testVeryLongDurationsAreCapped() {
        let plan = TutorialGlide.plan(from: 0, to: 1, seconds: 10_000)
        XCTAssertEqual(plan.interval * Double(plan.values.count), TutorialGlide.maxSeconds, accuracy: 1e-6)
    }

    // MARK: Zero, negative, bad input

    func testZeroOrNegativeDurationIsOneFinalValue() {
        for seconds in [0.0, -1.0, -0.001, .nan, -.infinity] {
            let plan = TutorialGlide.plan(from: 0, to: 0.8, seconds: seconds)
            XCTAssertEqual(plan.values, [0.8], "seconds = \(seconds)")
            XCTAssertEqual(plan.interval, 0)
        }
    }

    func testNonFiniteEndsGiveNothingToDo() {
        XCTAssertTrue(TutorialGlide.values(from: .nan, to: 1, seconds: 1).isEmpty)
        XCTAssertTrue(TutorialGlide.values(from: 0, to: .infinity, seconds: 1).isEmpty)
    }

    func testGlidingToTheCurrentValueStaysPut() {
        let values = TutorialGlide.values(from: 0.5, to: 0.5, seconds: 1)
        XCTAssertTrue(values.allSatisfy { $0 == 0.5 })
        XCTAssertEqual(values.last, 0.5)
    }

    // MARK: Clamping

    func testTargetAndEveryValueAreClampedToTheRange() {
        let values = TutorialGlide.values(from: 0, to: 5, seconds: 1, clamp: 0...2)
        XCTAssertEqual(values.last, 2)
        XCTAssertTrue(values.allSatisfy { $0 >= 0 && $0 <= 2 })
        XCTAssertEqual(values, values.sorted())
    }

    func testAStartOutsideTheRangeIsClampedToo() {
        let values = TutorialGlide.values(from: -4, to: 0, seconds: 1, clamp: -1...1)
        XCTAssertTrue(values.allSatisfy { $0 >= -1 && $0 <= 1 })
        XCTAssertEqual(values.last, 0)
        XCTAssertEqual(values, values.sorted())
    }

    func testZeroDurationClampsTheTarget() {
        XCTAssertEqual(TutorialGlide.values(from: 0, to: -9, seconds: 0, clamp: -1...1), [-1])
    }

    // MARK: Screen refresh cadence

    func testTheScreenRefreshesEveryOtherStepAndOnTheLastOne() {
        let plan = TutorialGlide.plan(from: 0, to: 1, seconds: 0.1)   // 3 steps
        XCTAssertEqual(plan.values.count, 3)
        XCTAssertEqual((0..<3).map(plan.publishes(step:)), [false, true, true])

        let long = TutorialGlide.plan(from: 0, to: 1, seconds: 1)     // 30 steps
        let published = (0..<30).filter(long.publishes(step:))
        XCTAssertEqual(published.count, 15)
        XCTAssertTrue(published.contains(29))
    }

    func testASingleValuePlanAlwaysRefreshesTheScreen() {
        let plan = TutorialGlide.plan(from: 0, to: 1, seconds: 0)
        XCTAssertTrue(plan.publishes(step: 0))
    }
}
