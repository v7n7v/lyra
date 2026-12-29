import XCTest
@testable import LyraCore

final class SongListOrderTests: XCTestCase {
    private func song(_ id: String, bpm: Double? = nil) -> TrackSearchResult {
        TrackSearchResult(record: TrackRecord(source: .youtube(videoID: id), title: id, artist: "", bpm: bpm), matchScore: 0.5)
    }

    func testASongThatWasJustAddedStaysWhereItWasFound() {
        let found = [song("a"), song("b"), song("c")]
        XCTAssertEqual(SongListOrder.keepingPlaces(local: [song("mine")], found: found).map(\.id), ["mine", "a", "b", "c"])
        // "b" was put in Up next, so the user's own songs hold it now, with its tempo.
        let after = SongListOrder.keepingPlaces(local: [song("b", bpm: 92), song("mine")], found: found)
        XCTAssertEqual(after.map(\.id), ["mine", "a", "b", "c"])
        XCTAssertEqual(after[2].record.bpm, 92, "with what Lyra has learned about it")
    }

    func testWithoutAnAnswerFromYouTubeMusicTheOwnSongsKeepTheirOrder() {
        XCTAssertEqual(SongListOrder.keepingPlaces(local: [song("b"), song("a")], found: []).map(\.id), ["b", "a"])
    }
}
