import XCTest
@testable import LyraCore

final class LateReportTests: XCTestCase {
    func testAReportThatWasOnItsWayIsNotAboutTheNewSong() {
        let late = LateReport(after: "before", now: 100)
        XCTAssertTrue(late.matches("before", now: 100.05))
        XCTAssertTrue(late.matches("before", now: 100.9), "a busy moment holds it up")
        XCTAssertTrue(late.matches(nil, now: 100.1))
    }

    func testTheNewSongIsHeard() {
        let late = LateReport(after: "before", now: 100)
        XCTAssertFalse(late.matches("new", now: 100.4))
        XCTAssertFalse(late.matches(nil, now: 100.4))
        // YouTube may answer with another ID for the same song, even with that of the song before.
        XCTAssertFalse(late.matches("before", now: 101.5))
    }

    func testTheSameSongLoadedAgainStartsAfresh() {
        let late = LateReport(after: "song", now: 100)
        XCTAssertTrue(late.matches("song", now: 100.1))
        XCTAssertFalse(late.matches("song", now: 102))
    }

    func testAnEmptyDeckHasNothingToWaitFor() {
        let late = LateReport(after: nil, now: 100)
        XCTAssertFalse(late.matches("new", now: 100.4))
        XCTAssertFalse(late.matches("", now: 100.4))
    }
}
