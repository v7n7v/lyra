import XCTest
@testable import LyraCore

final class StreamBylineTests: XCTestCase {
    func testTheAlbumAndTheYearAreNotTheArtist() {
        XCTAssertEqual(StreamByline.artist("Nhatty Man \u{2022} Vol. 2 \u{2022} 2017"), "Nhatty Man")
        XCTAssertEqual(StreamByline.artist("Aster Aweke\u{2022}Ebo"), "Aster Aweke")
    }

    func testALineWithoutBulletsIsTheArtist() {
        XCTAssertEqual(StreamByline.artist("Earth, Wind & Fire"), "Earth, Wind & Fire")
        XCTAssertEqual(StreamByline.artist("  Ali Birra \n"), "Ali Birra")
    }

    func testAnEmptyLineStaysEmpty() {
        XCTAssertEqual(StreamByline.artist(""), "")
        XCTAssertEqual(StreamByline.artist(" \u{2022} \u{2022} "), "")
    }
}
