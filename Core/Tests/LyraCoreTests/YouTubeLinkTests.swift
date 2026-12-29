import XCTest
@testable import LyraCore

final class YouTubeLinkTests: XCTestCase {
    func testEveryKindOfLinkGivesItsVideo() {
        for link in [
            "https://www.youtube.com/watch?v=HNiX_0ARaAQ", "https://music.youtube.com/watch?v=HNiX_0ARaAQ&list=RDAMVM1&si=x",
            "https://youtu.be/HNiX_0ARaAQ?si=abc", "youtu.be/HNiX_0ARaAQ", "m.youtube.com/watch?app=desktop&v=HNiX_0ARaAQ",
            "https://www.youtube.com/shorts/HNiX_0ARaAQ", "https://www.youtube.com/live/HNiX_0ARaAQ?t=5",
            "  https://YouTube.com/embed/HNiX_0ARaAQ\n",
        ] {
            XCTAssertEqual(YouTubeLink.videoID(in: link), "HNiX_0ARaAQ", link)
        }
    }

    func testASearchStaysASearch() {
        for text in ["", "tizita", "abcdefghijk", "HNiX_0ARaAQ", "aster aweke youtube.com", "https://example.com/watch?v=HNiX_0ARaAQ",
                     "https://youtube.com.example.com/watch?v=HNiX_0ARaAQ", "https://www.youtube.com/watch?v=short",
                     "https://www.youtube.com/@channel", "https://music.youtube.com/playlist?list=PL123", "file:///watch?v=HNiX_0ARaAQ",
                     "https://youtu.be/HNiX_0ARa%2FQ"] {
            XCTAssertNil(YouTubeLink.videoID(in: text), text)
        }
    }

    func testALinkShowsItsOwnSongOnly() {
        let wanted = TrackRecord(source: .youtube(videoID: "HNiX_0ARaAQ"), origin: .youTubeMusic, title: "Abaree", artist: "Somebody")
        let other = TrackRecord(source: .youtube(videoID: "YUpLjTZoCi4"), origin: .youTubeMusic, title: "Another", artist: "Else")
        XCTAssertEqual(YouTubeLink.song("HNiX_0ARaAQ", among: [other, wanted]).title, "Abaree")
        let unknown = YouTubeLink.song("HNiX_0ARaAQ", among: [other])
        XCTAssertEqual(unknown.source, .youtube(videoID: "HNiX_0ARaAQ"))
        XCTAssertFalse(unknown.title.isEmpty)
    }
}
