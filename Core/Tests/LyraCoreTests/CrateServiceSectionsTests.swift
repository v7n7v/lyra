import XCTest
@testable import LyraCore

/// The crate CSS hides each site's left navigation, so the pane header's Sections menu and search field must reach
/// what that column held (integration fix for the U5 critic finding).
final class CrateServiceSectionsTests: XCTestCase {
    func testEveryServiceReachesItsLibraryAfterTheSidebarIsHidden() {
        for service in StreamingService.allCases {
            let sections = CrateServiceSections.sections(for: service)
            XCTAssertGreaterThanOrEqual(sections.count, 3, "\(service)")
            XCTAssertEqual(Set(sections.map(\.id)).count, sections.count, "no duplicate links for \(service)")
            for section in sections {
                XCTAssertEqual(section.url.scheme, "https")
                XCTAssertTrue(service.allowsNavigation(to: section.url), "\(section.url) must pass the pane's allow-list")
                XCTAssertTrue(service.isPlayerOrigin(host: section.url.host ?? ""), "\(section.url) stays on the player")
            }
        }
        XCTAssertTrue(CrateServiceSections.sections(for: .spotify).contains { $0.url.path == "/collection/tracks" },
                      "Liked Songs")
        XCTAssertTrue(CrateServiceSections.sections(for: .spotify).contains { $0.url.path == "/collection/playlists" })
        XCTAssertTrue(CrateServiceSections.sections(for: .appleMusic).contains { $0.url.path == "/library/playlists" })
        XCTAssertTrue(CrateServiceSections.sections(for: .appleMusic).contains { $0.url.path == "/library/recently-added" })
        XCTAssertTrue(CrateServiceSections.sections(for: .youtubeMusic).contains { $0.url.path == "/library/playlists" })
    }

    func testSearchURLsStayOnThePlayerAndEncodeTheText() {
        let yt = CrateServiceSections.searchURL(for: .youtubeMusic, query: "  C++  remix ")
        XCTAssertEqual(yt?.absoluteString, "https://music.youtube.com/search?q=C%2B%2B%20remix")
        let apple = CrateServiceSections.searchURL(for: .appleMusic, query: "Teddy Afro")
        XCTAssertEqual(apple?.absoluteString, "https://music.apple.com/search?term=Teddy%20Afro")
        let spotify = CrateServiceSections.searchURL(for: .spotify, query: "AC/DC & friends?")
        XCTAssertEqual(spotify?.host, "open.spotify.com")
        XCTAssertTrue(spotify?.path.hasPrefix("/search/") ?? false)
        XCTAssertFalse(spotify?.absoluteString.contains("?") ?? true, "the text never becomes a query or a new path")
        XCTAssertEqual(spotify?.pathComponents.count, 3, "one path segment for the text")
        for service in StreamingService.allCases {
            let url = CrateServiceSections.searchURL(for: service, query: "x")
            XCTAssertNotNil(url)
            XCTAssertTrue(service.allowsNavigation(to: url!))
        }
    }

    func testBlankSearchOpensTheEmptySearchPage() {
        XCTAssertEqual(CrateServiceSections.searchURL(for: .spotify, query: "   ")?.absoluteString, "https://open.spotify.com/search")
        XCTAssertEqual(CrateServiceSections.searchURL(for: .appleMusic, query: "")?.absoluteString, "https://music.apple.com/search")
        XCTAssertEqual(CrateServiceSections.searchURL(for: .youtubeMusic, query: "\n")?.absoluteString, "https://music.youtube.com/search")
    }

    func testSearchTextIsFoldedAndCapped() {
        XCTAssertEqual(CrateServiceSections.cleanedQuery(" a \n\t b "), "a b")
        let long = String(repeating: "x", count: 1_000)
        XCTAssertEqual(CrateServiceSections.cleanedQuery(long).count, CrateServiceSections.maxQueryLength)
    }
}
