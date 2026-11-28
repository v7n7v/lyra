import XCTest
import LyraCore

/// Where drained columns belong on a stream's timeline (`StreamLearningRules`, applied by the view model).
final class StreamLearningRulesTests: XCTestCase {
    private typealias R = StreamLearningRules

    func testTheFirstDrainOfATrackIsDropped() {
        XCTAssertNil(R.place(pending: 40, secondsSinceLastDrain: nil, playhead: 30, rate: 1))
    }

    func testColumnsEndAtThePlayhead() throws {
        let p = try XCTUnwrap(R.place(pending: 15, secondsSinceLastDrain: 0.1, playhead: 42.0, rate: 1))
        XCTAssertEqual(p.keepNewest, 15)
        XCTAssertEqual(p.startSeconds, 42.0 - 15.0 / 150, accuracy: 1e-9)
    }

    func testABatchLargerThanTheElapsedTimeKeepsOnlyTheNewest() throws {
        let p = try XCTUnwrap(R.place(pending: 300, secondsSinceLastDrain: 0.2, playhead: 10, rate: 1))
        XCTAssertEqual(p.keepNewest, 34)                    // 0.2 s = 30 columns + 4 of slack
        XCTAssertEqual(p.startSeconds, 10 - 34.0 / 150, accuracy: 1e-9)
    }

    func testAfterAPauseNothingOldIsPlacedAtTheNewPlayhead() {
        XCTAssertNil(R.place(pending: 900, secondsSinceLastDrain: 6, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 5, secondsSinceLastDrain: R.staleGapSeconds + 0.01, playhead: 10, rate: 1))
        XCTAssertNotNil(R.place(pending: 5, secondsSinceLastDrain: R.staleGapSeconds, playhead: 10, rate: 1))
    }

    func testAStreamNotAtNormalSpeedLearnsNothing() {
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: 1.1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: 0.9))
        XCTAssertNotNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: 1.02))
    }

    func testStartNeverGoesBeforeTheSongStarts() throws {
        let p = try XCTUnwrap(R.place(pending: 30, secondsSinceLastDrain: 0.2, playhead: 0.05, rate: 1))
        XCTAssertEqual(p.startSeconds, 0)
    }

    func testBadNumbersAreRefused() {
        XCTAssertNil(R.place(pending: 0, secondsSinceLastDrain: 0.1, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: .nan, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: -1, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: -0.1, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: .infinity, playhead: 10, rate: 1))
        XCTAssertNil(R.place(pending: 10, secondsSinceLastDrain: 0.1, playhead: 10, rate: .nan))
    }

    func testThePlayheadIsExtrapolatedFromTheLastReportOnlyWhileItIsFresh() {
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: 52, stampRate: 1, age: 0.4), 52.4, accuracy: 1e-9)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: 52, stampRate: 1, age: R.maximumExtrapolationSeconds + 0.1), 50)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: nil, stampRate: nil, age: nil), 50)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: 52, stampRate: 1, age: -1), 50)
        XCTAssertEqual(R.extrapolatedPlayhead(reported: 50, stampTime: .nan, stampRate: 1, age: 0.1), 50)
    }

    func testPublishingIsRateLimited() {
        XCTAssertTrue(R.publishIsDue(secondsSinceLastPublish: nil))
        XCTAssertFalse(R.publishIsDue(secondsSinceLastPublish: 1.0))
        XCTAssertTrue(R.publishIsDue(secondsSinceLastPublish: 2.5))
        XCTAssertTrue(R.publishIsDue(secondsSinceLastPublish: .nan))
    }
}
