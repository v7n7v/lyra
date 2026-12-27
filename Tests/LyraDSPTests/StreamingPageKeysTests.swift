import XCTest
import LyraCore

/// The keys Lyra puts on every song of a streaming site's own pages: the same A, B and + as in its own song list, on all three
/// sites. The page scripts run in a real web view on small copies of the sites' rows.
@MainActor
final class StreamingPageKeysTests: XCTestCase {
    private struct Site {
        let service: StreamingService
        let address: String
        let row: String
        let id: String
        let idField: String
    }

    private let sites = [
        Site(service: .youtubeMusic, address: "https://music.youtube.com/search?q=mulatu",
             row: """
                <ytmusic-responsive-list-item-renderer><div class="title-column"><yt-formatted-string class="title"><a href="watch?v=te9CHZCKWkU">Tezeta</a></yt-formatted-string></div>
                <div class="secondary-flex-columns"><yt-formatted-string>Song • Mulatu Astatke • 6:17</yt-formatted-string><yt-formatted-string>4.2M plays</yt-formatted-string></div></ytmusic-responsive-list-item-renderer>
                """,
             id: "te9CHZCKWkU", idField: "videoID"),
        Site(service: .spotify, address: "https://open.spotify.com/album/0VjIjW4GlUZAMYd2vXMi3b",
             row: """
                <div data-testid="tracklist-row"><div role="gridcell"><a href="/track/3n3Ppam7vgaVa1iaRUc9Lp">Tezeta</a> <a href="/artist/6M2wZ9GZgrQXHCFfjv46we">Mulatu Astatke</a></div>
                <div role="gridcell">6:17</div></div>
                """,
             id: "3n3Ppam7vgaVa1iaRUc9Lp", idField: "trackID"),
        Site(service: .appleMusic, address: "https://music.apple.com/us/album/ethiopiques/1440857781",
             row: """
                <div class="songs-list-row"><a href="/us/album/ethiopiques/1440857781?i=1440857786"><span class="songs-list-row__song-name">Tezeta</span></a>
                <span class="songs-list-row__by-line">Mulatu Astatke</span><time class="songs-list-row__length">6:17</time></div>
                """,
             id: "1440857786", idField: "trackID")
    ]

    private func open(_ body: String, on site: Site) async throws -> TestPage {
        let page = TestPage(script: ServicePageScripts.libraryScript(for: site.service))
        // YouTube Music's own rule: a script that writes HTML as text is stopped.
        let rule = "<meta http-equiv=\"Content-Security-Policy\" content=\"require-trusted-types-for 'script'\">"
        let isLoaded = await page.load("<html lang=\"en-US\"><head>\(rule)</head><body>\(body)</body></html>", at: site.address)
        try XCTSkipUnless(isLoaded, "this Mac could not start a web view")
        return page
    }

    private func texts(_ script: String, on page: TestPage) async throws -> [String] {
        try await page.evaluate("Array.from(\(script))") as? [String] ?? []
    }

    func testEverySongHasTheSameThreeKeysOnEverySite() async throws {
        for site in sites {
            let page = try await open(site.row, on: site)
            let labels = try await texts("document.querySelectorAll('.lyra-key')).map(b => b.textContent", on: page)
            XCTAssertEqual(labels, ["A", "B", "+"], "\(site.service)")
            let explanations = try await texts("document.querySelectorAll('.lyra-key')).map(b => b.title", on: page)
            XCTAssertEqual(explanations, [ConsoleHints.pageKey(.a), ConsoleHints.pageKey(.b), ConsoleHints.rowAdd], "\(site.service)")
        }
    }

    func testAKeySendsItsSong() async throws {
        for site in sites {
            let page = try await open(site.row, on: site)
            for (index, deck) in ["A", "B"].enumerated() {
                _ = try await page.evaluate("document.querySelectorAll('.lyra-key')[\(index)].click()")
                let sent = await page.message(after: index)
                let load = try XCTUnwrap(sent, "\(site.service) \(deck)")
                XCTAssertEqual(load["action"] as? String, "load")
                XCTAssertEqual(load["deck"] as? String, deck)
                XCTAssertEqual(load[site.idField] as? String, site.id)
                XCTAssertEqual(load["title"] as? String, "Tezeta", "\(site.service)")
                XCTAssertEqual(load["artist"] as? String, "Mulatu Astatke", "\(site.service)")
                XCTAssertNil(load["autoPlay"], "whether it starts or waits is the app's decision, as in its own list")
            }
            _ = try await page.evaluate("document.querySelectorAll('.lyra-key')[2].click()")
            let sent = await page.message(after: 2)
            let add = try XCTUnwrap(sent, "\(site.service) +")
            XCTAssertEqual(add["action"] as? String, "queueItems")
            let songs = try XCTUnwrap(add["items"] as? [[String: Any]])
            XCTAssertEqual(songs.map { $0[site.idField] as? String }, [site.id])
            XCTAssertEqual(songs.first?["artist"] as? String, "Mulatu Astatke", "\(site.service)")
            XCTAssertEqual((songs.first?["durationSeconds"] as? NSNumber)?.doubleValue, 377, "\(site.service)")
        }
    }

    // MARK: YouTube Music

    func testTheKeysAreThereBeforeThePointerIs() async throws {
        let cover = """
            <ytmusic-two-row-item-renderer><a class="title" href="watch?v=qhvPsf7nkKs">Dewel</a>
            <yt-formatted-string class="subtitle">Song • Mulatu Astatke</yt-formatted-string></ytmusic-two-row-item-renderer>
            """
        let page = try await open(sites[0].row + cover, on: sites[0])
        let shown = try await texts("document.querySelectorAll('.lyra-keys')).map(k => getComputedStyle(k).opacity", on: page)
        XCTAssertEqual(shown, ["0.85", "0"], "always on a row; on a cover only under the pointer")
        _ = try await page.evaluate("document.querySelector('ytmusic-two-row-item-renderer .lyra-key').click()")
        let sent = await page.message(after: 0)
        XCTAssertEqual(sent?["artist"] as? String, "Mulatu Astatke")
    }

    func testOnlySongsHaveKeys() async throws {
        let album = "<ytmusic-responsive-list-item-renderer><yt-formatted-string class=\"title\"><a href=\"browse/MPREb_yby3D2Eb6lj\">Ethiopiques</a></yt-formatted-string></ytmusic-responsive-list-item-renderer>"
        let page = try await open(album, on: sites[0])
        let count = try await page.evaluate("document.querySelectorAll('.lyra-key').length") as? Int
        XCTAssertEqual(count, 0)
    }

    func testASongInAnArtistsCardHasTheArtistsName() async throws {
        let card = """
            <ytmusic-card-shelf-renderer><yt-formatted-string class="title"><a href="channel/UCzEIYuYX27ZmTBTASkIjKZA">Mulatu Astatke</a></yt-formatted-string>
            <yt-formatted-string class="subtitle">Artist • 126K monthly audience</yt-formatted-string>
            <ytmusic-responsive-list-item-renderer><div class="title-column"><yt-formatted-string class="title"><a href="watch?v=te9CHZCKWkU">Tezeta</a></yt-formatted-string></div>
            <div class="secondary-flex-columns"><yt-formatted-string>Song • 6:17</yt-formatted-string></div></ytmusic-responsive-list-item-renderer></ytmusic-card-shelf-renderer>
            """
        let page = try await open(card, on: sites[0])
        _ = try await page.evaluate("document.querySelector('.lyra-key').click()")
        let sent = await page.message(after: 0)
        XCTAssertEqual(sent?["title"] as? String, "Tezeta")
        XCTAssertEqual(sent?["artist"] as? String, "Mulatu Astatke")
    }

    func testTheRightClickMenuUsesTheListsWords() async throws {
        let page = try await open(sites[0].row, on: sites[0])
        _ = try await page.evaluate("""
            document.querySelector('ytmusic-responsive-list-item-renderer').dispatchEvent(new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 40, clientY: 40 }))
            """)
        let items = try await texts("document.querySelectorAll('.gd-ctx-item')).map(b => b.textContent", on: page)
        let list = [SongTableMenuEntry.load(.a), .load(.b), .queue].map { ConsoleWords.songMenu($0, count: 1) }
        XCTAssertEqual(items, list + ["Copy Link"])
        _ = try await page.evaluate("document.querySelectorAll('.gd-ctx-item')[1].click()")
        let sent = await page.message(after: 0)
        XCTAssertEqual(sent?["deck"] as? String, "B")
    }

    func testAWholeAlbumIsReadForUpNext() async throws {
        let second = sites[0].row.replacingOccurrences(of: "te9CHZCKWkU", with: "qhvPsf7nkKs").replacingOccurrences(of: "Tezeta", with: "Dewel")
        let header = "<ytmusic-responsive-header-renderer><h1>Ethiopiques, Vol. 4</h1><a href=\"channel/UCzEIYuYX27ZmTBTASkIjKZA\">Mulatu Astatke</a></ytmusic-responsive-header-renderer>"
        let album = Site(service: .youtubeMusic, address: "https://music.youtube.com/playlist?list=OLAK5uy_test", row: "", id: "", idField: "")
        let page = try await open(header + sites[0].row + second, on: album)
        let started = try await page.evaluate("window.__lyraQueuePage()") as? Bool
        XCTAssertEqual(started, true)
        let sent = await page.message(after: 0)
        XCTAssertEqual(sent?["source"] as? String, "Ethiopiques, Vol. 4")
        XCTAssertEqual((sent?["items"] as? [[String: Any]])?.map { $0["title"] as? String }, ["Tezeta", "Dewel"])
    }

    /// An album's rows name no artist, and its address looks like a playlist's (`/playlist?list=OLAK…`).
    func testASongOfAYouTubeAlbumHasTheAlbumsArtist() async throws {
        let row = sites[0].row.replacingOccurrences(of: "Song • Mulatu Astatke • 6:17", with: "2.9M plays")
            .replacingOccurrences(of: "<img[^>]*>", with: "", options: .regularExpression)
        let header = """
            <ytmusic-responsive-header-renderer><img src="https://lyra.invalid/portrait.jpg" style="width: 24px">
            <a href="channel/UCzEIYuYX27ZmTBTASkIjKZA">Mulatu Astatke</a><img src="https://lyra.invalid/cover.jpg" style="width: 200px">
            <h1>Ethiopiques, Vol. 4</h1></ytmusic-responsive-header-renderer>
            """
        for (list, artist, cover) in [("OLAK5uy_test", "Mulatu Astatke", "https://lyra.invalid/cover.jpg"),
                                      ("PLtest", "", "https://i.ytimg.com/vi/te9CHZCKWkU/hqdefault.jpg")] {
            let site = Site(service: .youtubeMusic, address: "https://music.youtube.com/playlist?list=\(list)", row: "", id: "", idField: "")
            let page = try await open(header + row, on: site)
            _ = try await page.evaluate("document.querySelector('.lyra-key-a').click()")
            let sent = await page.message(after: 0)
            XCTAssertEqual(sent?["title"] as? String, "Tezeta")
            XCTAssertEqual(sent?["artist"] as? String, artist, "the maker of a playlist is not the artist of its songs")
            XCTAssertEqual(sent?["artworkURL"] as? String, cover)
        }
    }

    // MARK: Apple Music

    private func appleMusic(_ path: String) -> Site {
        Site(service: .appleMusic, address: "https://music.apple.com/us/" + path, row: "", id: "", idField: "")
    }

    /// The song list is a table with fixed columns. Keys that only appeared under the pointer made a new column each time, and
    /// the whole list jumped sideways.
    func testTheKeysHaveAColumnOfTheirOwnOnAppleMusic() async throws {
        let list = """
            <style>.songs-list { display: table; table-layout: fixed; width: 600px; } .songs-list__header, .songs-list-row { display: table-row; position: relative; } .songs-list__col { display: table-cell; } .songs-list__col--time { width: 100px; }</style>
            <div class="songs-list"><div class="songs-list__header"><div class="songs-list__col">Song</div><div class="songs-list__col songs-list__col--time">Time</div></div>
            <div class="songs-list-row"><div class="songs-list__col"><a href="/us/song/tezeta/335309256"><span class="songs-list-row__song-name">Tezeta</span></a></div><div class="songs-list__col songs-list__col--time"><time class="songs-list-row__length">6:17</time></div></div></div>
            """
        let page = try await open(list, on: appleMusic("album/ethiopiques/335309234"))
        let edges = try await page.evaluate("""
            (() => { const right = q => document.querySelector(q).getBoundingClientRect().right; const left = q => document.querySelector(q).getBoundingClientRect().left;
              return [right('.songs-list-row .songs-list__col--time') - left('.songs-list'), left('.lyra-key-a') - left('.songs-list'), right('.lyra-keys') - left('.songs-list')]; })()
            """) as? [Double]
        let found = try XCTUnwrap(edges)
        XCTAssertEqual(found[0], 476, accuracy: 1, "the time ends where the keys' own column begins")
        XCTAssertGreaterThanOrEqual(found[1], found[0], "nothing lies under the keys")
        XCTAssertEqual(found[2], 600, accuracy: 1)
    }

    func testASongOfAnAlbumHasTheAlbumsArtistAndCover() async throws {
        let album = """
            <div class="product-page-header"><picture><source srcset="https://is1-ssl.mzstatic.com/image/thumb/a/335309234/160x160bb.jpg 160w"></picture><h1 class="headings__title">New York - Addis - London</h1>
            <div class="headings__subtitles"><a href="/us/artist/mulatu-astatke/76533627">Mulatu Astatke</a></div></div>
            <div class="songs-list-row"><a href="/us/song/tezeta/335309256"><span class="songs-list-row__song-name">Tezeta</span></a></div>
            """
        let page = try await open(album, on: appleMusic("album/new-york-addis-london/335309234"))
        _ = try await page.evaluate("document.querySelector('.lyra-key').click()")
        let sent = await page.message(after: 0)
        XCTAssertEqual(sent?["artist"] as? String, "Mulatu Astatke")
        XCTAssertEqual(sent?["artworkURL"] as? String, "https://is1-ssl.mzstatic.com/image/thumb/a/335309234/300x300bb.jpg")
    }

    func testSongsFoundBySearchingAppleMusicHaveKeys() async throws {
        let found = """
            <div data-testid="top-search-result" class="top-search-lockup"><a href="/us/artist/mulatu-astatke/76533627"></a><div class="top-search-lockup__content"><li data-testid="top-search-result-title">Mulatu Astatke</li><li data-testid="top-search-result-subtitle">Artist</li></div></div>
            <div data-testid="top-search-result" class="top-search-lockup"><a href="/us/album/tezeta-nostalgia/78928362?i=78928247"></a><div class="top-search-lockup__content"><li data-testid="top-search-result-title">Tezeta (Nostalgia)</li><li data-testid="top-search-result-subtitle">Song · Mulatu Astatke</li></div></div>
            <div data-testid="track-lockup" class="track-lockup"><li data-testid="track-lockup-title"><a href="/us/album/tezeta/335309234?i=335309256">Tezeta</a></li><span data-testid="track-lockup-subtitle"><a href="/us/artist/mulatu-astatke/76533627">Mulatu Astatke</a></span></div>
            """
        let page = try await open(found, on: appleMusic("search?term=tezeta"))
        let keyed = try await texts("document.querySelectorAll('.lyra-keyed')).map(r => r.dataset.testid", on: page)
        XCTAssertEqual(keyed, ["top-search-result", "track-lockup"], "the artist's card is no song")
        for (index, title) in ["Tezeta (Nostalgia)", "Tezeta"].enumerated() {
            _ = try await page.evaluate("document.querySelectorAll('.lyra-key-a')[\(index)].click()")
            let sent = await page.message(after: index)
            XCTAssertEqual(sent?["title"] as? String, title)
            XCTAssertEqual(sent?["artist"] as? String, "Mulatu Astatke")
        }
        let shown = try await texts("document.querySelectorAll('.lyra-keys')).map(k => getComputedStyle(k).opacity", on: page)
        XCTAssertEqual(shown, ["0.85", "0"], "always on a card; on a small tile only under the pointer")
    }

    // MARK: Spotify

    func testTheKeysHaveTheirOwnRoomOnSpotify() async throws {
        let card = """
            <div data-testid="top-result-card"><a href="/track/7JPNvoMjoIXkTDAMx9Aajj">Tezeta</a> <a href="/artist/6M2wZ9GZgrQXHCFfjv46we">Mulatu Astatke</a></div>
            """
        let page = try await open("<style>[data-testid] { width: 700px; box-sizing: border-box; }</style>" + sites[1].row + card, on: sites[1])
        let room = try await page.evaluate("""
            (() => { const row = document.querySelector('[data-testid="tracklist-row"]'); const keys = row.querySelector('.lyra-keys').getBoundingClientRect();
              return [parseFloat(getComputedStyle(row).paddingRight), row.getBoundingClientRect().right - keys.left, document.querySelectorAll('.lyra-keys').length]; })()
            """) as? [Double]
        let found = try XCTUnwrap(room)
        XCTAssertGreaterThanOrEqual(found[0], found[1], "the row ends before the keys begin")
        XCTAssertEqual(found[2], 2, "the best hit of a search has keys too, when it is a song")
    }

    /// The short list beside a search's best hit has no room for a column more: the keys stand where the length was.
    func testTheKeysReplaceTheLengthInANarrowSpotifyRow() async throws {
        for (width, isLengthShown) in [(700, "visible"), (373, "hidden")] {
            let rows = "<div style=\"width: \(width)px\"><div role=\"row\">\(sites[1].row)</div></div>"
            let page = try await open("<style>[data-testid=tracklist-row] { display: grid; grid-template-columns: minmax(180px, 4fr) minmax(120px, 1fr); position: relative; }</style>" + rows, on: sites[1])
            let length = try await page.evaluate("getComputedStyle(document.querySelector('[data-testid=\"tracklist-row\"] > div:last-of-type')).visibility") as? String
            XCTAssertEqual(length, isLengthShown, "\(width) wide")
        }
    }
}
