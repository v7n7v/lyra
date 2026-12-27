import XCTest
@testable import LyraCore

/// A waiting song that the user moved: where the next mix brings it in.
final class WaitingPlaceTests: XCTestCase {
    /// Bars of 2 seconds, the first at 0.5 s.
    private let grid = BeatGrid(bpm: 120, firstBeatSeconds: 0.5, beatsPerBar: 4, downbeatPhase: 0, confidence: 0.9)

    func testTheSongComesInOnTheNearestBarLine() {
        let place = WaitingPlace(41.2, now: 100)
        XCTAssertEqual(try XCTUnwrap(place.start(now: 101, grid: grid, duration: 200)), 40.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(place.start(now: 101, grid: nil, duration: 200)), 41.2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(place.start(now: 101, grid: nil, duration: 0)), 41.2, accuracy: 1e-9, "a stream of unknown length")
    }

    /// While the song is dragged it follows the pointer. The place it had before stands until it is let go.
    func testAPlaceCountsOnceTheSongStandsStill() {
        var place = WaitingPlace(10.5, now: 100)
        XCTAssertNil(place.start(now: 100.3, grid: grid, duration: 200))
        XCTAssertEqual(place.start(now: 100.5, grid: grid, duration: 200), 10.5)
        for step in 1...30 {
            place.move(to: 10.5 + Double(step), now: 101 + Double(step) * 0.03)
            XCTAssertEqual(place.start(now: 101.01 + Double(step) * 0.03, grid: grid, duration: 200), 10.5)
        }
        XCTAssertEqual(place.start(now: 103, grid: grid, duration: 200), 40.5)
    }

    func testTooCloseToTheEndIsNoPlaceToStart() {
        XCTAssertNil(WaitingPlace(171, now: 0).start(now: 1, grid: nil, duration: 200))
        XCTAssertNotNil(WaitingPlace(169, now: 0).start(now: 1, grid: nil, duration: 200))
        XCTAssertNil(WaitingPlace(.nan, now: 0).start(now: 1, grid: nil, duration: 200))
        XCTAssertNil(WaitingPlace(-1, now: 0).start(now: 1, grid: nil, duration: 200))
    }

    /// Ready for its mix, a song stands a few silent beats before its place. Pushed from there, it takes its place along.
    func testASongThatIsPushedTakesItsPlaceAlong() {
        var place = WaitingPlace(40, now: 0)
        XCTAssertEqual(place.runUp(at: 40), 0)
        XCTAssertNil(place.runUp(at: 36), "it was moved there for the mix")
        place.move(to: 40.5, standingAt: 36.5, now: 10)
        XCTAssertEqual(place.runUp(at: 36.5), 4)
        XCTAssertTrue(place.isMoving(now: 10.3))
        XCTAssertFalse(place.isMoving(now: 10.5))
        XCTAssertEqual(place.start(now: 10.5, grid: nil, duration: 200), 40.5)
    }
}
