import XCTest
@testable import LyraCore

final class SongEndTests: XCTestCase {
    func testTheLastHalfSecondIsTheEnd() {
        XCTAssertTrue(SongEnd.isReached(at: 177, of: 177))
        XCTAssertTrue(SongEnd.isReached(at: 176.72, of: 177), "where a stream is held")
        XCTAssertFalse(SongEnd.isReached(at: 176.4, of: 177))
        XCTAssertFalse(SongEnd.isReached(at: 0, of: 177))
    }

    func testASongThatIsNotThereYetIsNotOver() {
        XCTAssertFalse(SongEnd.isReached(at: 0, of: 0))
        XCTAssertFalse(SongEnd.isReached(at: 6.5, of: 0), "it stands at its start, and its length isn't known")
    }
}
