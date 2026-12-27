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

    func testYouTubesOwnChannelNameIsNotShown() {
        XCTAssertEqual(StreamByline.artist("Mastewal Eyayu - Topic"), "Mastewal Eyayu")
        XCTAssertEqual(StreamByline.artist("Hot Topic"), "Hot Topic")
    }

    private let fromList = StreamNames(title: "Tezeta", artist: "Mulatu Astatke")
    private let fromPage = StreamNames(title: "Tezeta (Official Audio)", artist: "MulatuVEVO")

    func testTheListKnowsASongsNameBest() {
        XCTAssertEqual(fromList.updated(from: fromPage, id: "abc", pageID: "abc"), fromList)
        XCTAssertEqual(fromList.updated(from: fromPage, id: "abc", pageID: nil), fromList)
        XCTAssertEqual(fromList.updated(from: StreamNames(title: "", artist: ""), id: "abc", pageID: "abc"), fromList)
    }

    func testASongFromABareLinkGetsItsNamesFromThePlayer() {
        let link = YouTubeLink.song("abc", among: [])
        for title in [link.title, "YouTube Track", "Spotify Track", "", "abc"] {
            XCTAssertEqual(StreamNames(title: title, artist: link.artist).updated(from: fromPage, id: "abc", pageID: "abc"), fromPage, title)
        }
        let page = StreamNames(title: "Tezeta", artist: "")
        XCTAssertEqual(StreamNames(title: link.title, artist: "").updated(from: page, id: "abc", pageID: "abc"), page, "the title comes first")
        XCTAssertEqual(page.updated(from: fromPage, id: "abc", pageID: "abc").artist, fromPage.artist, "the artist may come later")
    }

    func testAPageInFrontOfTheSongDoesNotNameIt() {
        let link = StreamNames(title: YouTubeLink.song("abc", among: []).title, artist: "")
        for pageID in [nil, ""] {
            XCTAssertEqual(link.updated(from: StreamNames(title: "Before you continue", artist: ""), id: "abc", pageID: pageID), link)
        }
    }

    func testTheHistoryGetsTheNameToo() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-names-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = CueStore(storageURL: url)
        store.recordHistory(deck: .a, track: TrackMetadata(id: "abc", title: "YouTube Track", artist: ""))
        store.recordHistory(deck: .b, track: TrackMetadata(id: "xyz", title: "Ebo", artist: "Aster Aweke"))
        XCTAssertTrue(store.rename("abc", title: "Tezeta", artist: "Mulatu Astatke"))
        XCTAssertFalse(store.rename("abc", title: "Tezeta", artist: "Mulatu Astatke"), "nothing new to write")
        XCTAssertFalse(store.rename("never played", title: "Tezeta", artist: ""))
        for known in [store, CueStore(storageURL: url)] {
            XCTAssertEqual(Set(known.recentHistory().map(\.track.title)), ["Tezeta", "Ebo"])
            XCTAssertEqual(known.memory(for: "abc")?.artist, "Mulatu Astatke")
        }
    }

    func testASongPickedOnTheDecksOwnPageTakesOver() {
        XCTAssertEqual(fromList.updated(from: fromPage, id: "abc", pageID: "xyz"), fromPage)
    }
}
