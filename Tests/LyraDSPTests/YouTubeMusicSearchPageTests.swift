import XCTest
import WebKit
import LyraCore

/// The page script that reads YouTube Music's search results, run in a real web view on small copies of both page layouts
/// (made by hand, no network).
@MainActor
final class YouTubeMusicSearchPageTests: XCTestCase {
    private func rows(_ body: String, language: String = "en-US", file: StaticString = #filePath, line: UInt = #line) async throws -> [SearchRow] {
        let snapshot = try await snapshot(body, language: language)
        XCTAssertEqual(snapshot.query, "mulatu astatke", file: file, line: line)
        return snapshot.rows
    }

    private func snapshot(_ body: String, language: String = "en-US") async throws -> SearchPageSnapshot {
        let page = Page()
        let html = """
            <html lang="\(language)"><body>\(body)
            <script>document.querySelectorAll('[data-type]').forEach(r => { r.data = { overlay: { musicVideoType: 'MUSIC_VIDEO_TYPE_' + r.dataset.type } }; });</script>
            </body></html>
            """
        let isLoaded = await page.load(html, at: "https://music.youtube.com/search?q=mulatu+astatke")
        try XCTSkipUnless(isLoaded, "this Mac could not start a web view")
        let text = try await page.view.evaluateJavaScript(YouTubeMusicSearchScript.source) as? String
        return try XCTUnwrap(SearchPageSnapshot.decode(text))
    }

    private func row(_ title: String, _ parts: [String], id: String? = nil, type: String? = nil) -> String {
        let link = id.map { "<a href=\"watch?v=\($0)\">\(title)</a>" } ?? title
        return "<ytmusic-responsive-list-item-renderer\(type.map { " data-type=\"\($0)\"" } ?? "")><div class=\"title-column\"><yt-formatted-string class=\"title\">\(link)</yt-formatted-string></div>"
            + "<div class=\"secondary-flex-columns\">" + parts.map { "<yt-formatted-string>\($0)</yt-formatted-string>" }.joined()
            + "</div></ytmusic-responsive-list-item-renderer>"
    }

    private func list(_ items: [String], card: String = "") -> String {
        "<ytmusic-section-list-renderer>\(card)"
            + items.map { "<ytmusic-item-section-renderer>\($0)</ytmusic-item-section-renderer>" }.joined()
            + "</ytmusic-section-list-renderer>"
    }

    private let topSong = """
        <ytmusic-card-shelf-renderer><yt-formatted-string class="title"><a href="watch?v=te9CHZCKWkU">Tezeta</a></yt-formatted-string>
        <yt-formatted-string class="subtitle">Song • Mulatu Astatke • Ethiopiques • 6:17</yt-formatted-string></ytmusic-card-shelf-renderer>
        """

    private func line(_ row: SearchRow) -> String {
        "\(row.shelf.rawValue): \(row.title) by \(row.artist)" + (row.durationSeconds.map { ", \(Int($0)) s" } ?? "")
    }

    func testTheMixedListIsReadRowByRow() async throws {
        let card = """
            <ytmusic-card-shelf-renderer><a class="title" href="channel/UCzEIYuYX27ZmTBTASkIjKZA">Mulatu Astatke</a>
            <yt-formatted-string class="subtitle">Artist • 134K monthly audience</yt-formatted-string>
            \(row("Tezeta", ["Song • 6:17", "4.2M plays"], id: "te9CHZCKWkU", type: "ATV"))</ytmusic-card-shelf-renderer>
            """
        let page = "<ytmusic-search-box>" + row("mulatu astatke live", ["Video • 6K views"], id: "suggestion1", type: "UGC") + "</ytmusic-search-box>"
            + list([row("Ethiopiques, Vol. 4", ["Album • Mulatu Astatke • 2004"]),
                    row("Dewel (Stereo Master)", ["Song • Mulatu Astatke", "230K plays"], id: "qhvPsf7nkKs", type: "ATV"),
                    row("Tezeta (Nostalgia)", ["Video • El Cancionero • 1.6M views"], id: "Wy-v-FgiUD8", type: "UGC"),
                    row("A talk about him", ["Episode • Nov 27, 2025 • A Podcast"], id: "podcast0001", type: "PODCAST_EPISODE"),
                    row("The Heliocentrics", ["Artist • 2.64K subscribers"])], card: card)
        let found = try await rows(page)
        XCTAssertEqual(found.map(line), ["songs: Tezeta by Mulatu Astatke, 377 s", "songs: Dewel (Stereo Master) by Mulatu Astatke",
                                         "videos: Tezeta (Nostalgia) by El Cancionero"])
    }

    func testTheSongAtTheTopOfTheMixedListIsItsFirstSong() async throws {
        let found = try await rows(list([row("Teyim (Sepia)", ["Song • Aster Aweke"], id: "aaaaaaaaaaa", type: "ATV")], card: topSong))
        XCTAssertEqual(found.map(line), ["songs: Tezeta by Mulatu Astatke, 377 s", "songs: Teyim (Sepia) by Aster Aweke"])
    }

    /// The labels are in the user's language; what a row is stands in the page's data too.
    func testTheMixedListIsReadInAnotherLanguage() async throws {
        let found = try await rows(list([row("Dewel", ["Titel • Mulatu Astatke", "230.000 Wiedergaben"], id: "qhvPsf7nkKs", type: "ATV"),
                                         row("Tezeta", ["Video • El Cancionero"], id: "Wy-v-FgiUD8", type: "OMV")]), language: "de-DE")
        XCTAssertEqual(found.map(line), ["songs: Dewel by Mulatu Astatke", "videos: Tezeta by El Cancionero"])
    }

    func testTheMixedListWorksWithoutThePagesData() async throws {
        let found = try await rows(list([row("Dewel", ["Song • Mulatu Astatke"], id: "qhvPsf7nkKs"), row("X", ["Album • Y"], id: "aaaaaaaaaaa")]))
        XCTAssertEqual(found.map(line), ["songs: Dewel by Mulatu Astatke"])
    }

    func testThePageWithAShelfForEachKindIsStillRead() async throws {
        func shelf(_ name: String, _ row: String) -> String { "<ytmusic-shelf-renderer><h2>\(name)</h2>\(row)</ytmusic-shelf-renderer>" }
        let found = try await rows("<ytmusic-section-list-renderer>" + topSong
            + shelf("Songs", row("Dewel", ["Mulatu Astatke • Mulatu of Ethiopia • 4:18"], id: "qhvPsf7nkKs", type: "ATV"))
            + shelf("Videos", row("Tezeta live", ["El Cancionero • 1.6M views • 5:00"], id: "Wy-v-FgiUD8", type: "UGC"))
            + shelf("Albums", row("Ethiopiques", ["Album • Mulatu Astatke"])) + "</ytmusic-section-list-renderer>")
        XCTAssertEqual(found.map(line), ["topResult: Tezeta by Mulatu Astatke, 377 s", "songs: Dewel by Mulatu Astatke, 258 s",
                                         "videos: Tezeta live by El Cancionero, 300 s"])
    }

    func testAPageThatIsStillEmptyIsLoadingAndAMessageMeansNothingFound() async throws {
        let loading = try await snapshot("<ytmusic-section-list-renderer></ytmusic-section-list-renderer>")
        XCTAssertEqual(loading.state, .loading)
        let empty = try await snapshot("<ytmusic-message-renderer>No results found</ytmusic-message-renderer>")
        XCTAssertEqual(empty.state, .empty)
    }

    /// A web view that has loaded one page.
    private final class Page: NSObject, WKNavigationDelegate {
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        private var finished: CheckedContinuation<Bool, Never>?

        func load(_ html: String, at address: String) async -> Bool {
            view.navigationDelegate = self
            view.loadHTMLString(html, baseURL: URL(string: address))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.finish(false)
            }
            return await withCheckedContinuation { finished = $0 }
        }

        private func finish(_ isLoaded: Bool) {
            finished?.resume(returning: isLoaded)
            finished = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }
    }
}
