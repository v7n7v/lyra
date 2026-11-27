import XCTest
@testable import LyraCore

/// B2: search-row validation, the page snapshot and poll tracker, and the resolver's pick rules.
final class ResolverParsingTests: XCTestCase {
    // MARK: - Helpers

    private func id(_ n: Int) -> String { String(format: "vid%08d", n) }

    private func row(_ n: Int, _ title: String, _ artist: String, album: String? = nil, duration: Double? = 200,
                     plays: String? = nil, shelf: SearchRow.Shelf = .songs) -> SearchRow {
        SearchRow(videoID: id(n), title: title, artist: artist, album: album, durationSeconds: duration, playsText: plays, shelf: shelf)
    }

    private func pick(_ rows: [SearchRow], title: String = "Blinding Lights", artist: String = "The Weeknd",
                      geez: Bool = false, year: Int? = nil) -> TrackCandidate? {
        ResolverRules.pick(rows: rows, query: SongQuery(title: title, artist: artist, yearHint: year), matchesGeEz: geez)
    }

    // MARK: - SearchRow validation

    func testVideoIDMustBeExactlyElevenSafeCharacters() {
        XCTAssertTrue(SearchRow.isValidVideoID("dQw4w9WgXcQ"))
        XCTAssertTrue(SearchRow.isValidVideoID("a_b-c_d-e_f"))
        XCTAssertFalse(SearchRow.isValidVideoID("dQw4w9WgXc"))      // 10
        XCTAssertFalse(SearchRow.isValidVideoID("dQw4w9WgXcQQ"))    // 12
        XCTAssertFalse(SearchRow.isValidVideoID("dQw4w9WgXc!"))
        XCTAssertFalse(SearchRow.isValidVideoID("dQw4w9 gXcQ"))
        XCTAssertFalse(SearchRow.isValidVideoID("dQw4w9WgXc\n"))
        XCTAssertFalse(SearchRow.isValidVideoID("../../etc/p"))
        XCTAssertFalse(SearchRow.isValidVideoID("dQw4w9WgXcé"))     // 11 bytes is not 11 safe characters
        XCTAssertFalse(SearchRow.isValidVideoID(""))
    }

    func testDecodeDropsRowsWithBadIDsOrNoTitle() {
        let json: [[String: Any]] = [
            ["videoID": "dQw4w9WgXcQ", "title": "Good", "artist": "A", "shelf": "songs"],
            ["videoID": "short", "title": "Bad ID", "artist": "A", "shelf": "songs"],
            ["videoID": "javascript:1", "title": "Bad ID 2", "artist": "A"],
            ["videoID": "dQw4w9WgXcR", "title": "   ", "artist": "A"],
            ["videoID": "dQw4w9WgXcS", "artist": "A"],
            ["title": "No ID"]
        ]
        let rows = SearchRow.decodeRows(json)
        XCTAssertEqual(rows.map(\.title), ["Good"])
    }

    func testDecodeIgnoresNonObjectsAndNonArrays() {
        XCTAssertEqual(SearchRow.decodeRows(["x", 3, NSNull()] as [Any]), [])
        XCTAssertEqual(SearchRow.decodeRows("not an array"), [])
        XCTAssertNil(SearchRow.decode("string"))
    }

    func testDecodeCapsLongStringsAndStripsControlCharacters() throws {
        let long = String(repeating: "x", count: 5000)
        let row = try XCTUnwrap(SearchRow.decode([
            "videoID": "dQw4w9WgXcQ", "title": long, "artist": long, "album": long, "playsText": long, "shelf": "songs"
        ]))
        XCTAssertEqual(row.title.count, 200)
        XCTAssertEqual(row.artist.count, 200)
        XCTAssertEqual(row.album?.count, 200)
        XCTAssertEqual(row.playsText?.count, 40)

        let messy = try XCTUnwrap(SearchRow.decode(["videoID": "dQw4w9WgXcQ", "title": "A\u{0}\n\tB   C\u{202E}"]))
        XCTAssertFalse(messy.title.unicodeScalars.contains { $0.value < 0x20 })
        XCTAssertTrue(messy.title.hasPrefix("A B C"))
    }

    func testDecodeKeepsAtMostSixtyRows() {
        let many = (0..<200).map { n -> [String: Any] in ["videoID": id(n), "title": "T\(n)", "artist": "A"] }
        XCTAssertEqual(SearchRow.decodeRows(many).count, SearchRow.maxRows)
    }

    func testUnknownShelfBecomesOther() throws {
        let row = try XCTUnwrap(SearchRow.decode(["videoID": "dQw4w9WgXcQ", "title": "T", "shelf": "albums"]))
        XCTAssertEqual(row.shelf, .other)
        let top = try XCTUnwrap(SearchRow.decode(["videoID": "dQw4w9WgXcQ", "title": "T", "shelf": "topResult"]))
        XCTAssertEqual(top.shelf, .topResult)
    }

    func testDurationParsing() {
        XCTAssertEqual(SearchRow.parseDuration("3:45"), 225)
        XCTAssertEqual(SearchRow.parseDuration("0:59"), 59)
        XCTAssertEqual(SearchRow.parseDuration("12:05"), 725)
        XCTAssertEqual(SearchRow.parseDuration("1:02:03"), 3723)
        XCTAssertEqual(SearchRow.parseDuration(" 4:00 "), 240)
        XCTAssertNil(SearchRow.parseDuration("0:00"))
        XCTAssertNil(SearchRow.parseDuration("3:75"))
        XCTAssertNil(SearchRow.parseDuration("1:75:00"))
        XCTAssertNil(SearchRow.parseDuration("abc"))
        XCTAssertNil(SearchRow.parseDuration("3"))
        XCTAssertNil(SearchRow.parseDuration("3:4"))
        XCTAssertNil(SearchRow.parseDuration("1:2:3:4"))
        XCTAssertNil(SearchRow.parseDuration("-3:45"))
        XCTAssertNil(SearchRow.parseDuration(""))
        XCTAssertNil(SearchRow.parseDuration(nil))
    }

    func testDurationTextBecomesSeconds() throws {
        let row = try XCTUnwrap(SearchRow.decode(["videoID": "dQw4w9WgXcQ", "title": "T", "durationText": "3:20"]))
        XCTAssertEqual(row.durationSeconds, 200)
    }

    // MARK: - Page snapshot and polling

    func testSnapshotDecodeAndGarbage() throws {
        let json = #"{"state":"ready","q":"the weeknd blinding lights","rows":[{"videoID":"dQw4w9WgXcQ","title":"T","artist":"A","shelf":"songs"},{"videoID":"bad","title":"X"}]}"#
        let snapshot = try XCTUnwrap(SearchPageSnapshot.decode(json))
        XCTAssertEqual(snapshot.state, .ready)
        XCTAssertEqual(snapshot.query, "the weeknd blinding lights")
        XCTAssertEqual(snapshot.rows.count, 1)

        XCTAssertNil(SearchPageSnapshot.decode(nil))
        XCTAssertNil(SearchPageSnapshot.decode("not json"))
        XCTAssertNil(SearchPageSnapshot.decode(#"{"state":"bogus","rows":[]}"#))
        XCTAssertNil(SearchPageSnapshot.decode(String(repeating: " ", count: 500_000)))
    }

    func testTrackerWaitsForStableRows() {
        var tracker = SearchPollTracker(expectedQuery: "a b")
        let one = [row(1, "T", "A")]
        let two = [row(1, "T", "A"), row(2, "U", "A")]
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .loading, query: "a b")), .wait)
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "a b", rows: one)), .wait)
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "a b", rows: two)), .wait)   // grew: not stable yet
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "a b", rows: two)), .rows(two))
    }

    func testTrackerIgnoresStalePageAndScriptFailure() {
        var tracker = SearchPollTracker(expectedQuery: "new song")
        let rows = [row(1, "T", "A")]
        XCTAssertEqual(tracker.ingest(nil), .wait)
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "old song", rows: rows)), .wait)
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "old song", rows: rows)), .wait)
        XCTAssertNil(tracker.rowsAtTimeout)
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "NEW  song", rows: rows)), .wait)
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "new song", rows: rows)), .rows(rows))
    }

    func testTrackerBlocksOnInterstitialAndReportsEmpty() {
        var blocked = SearchPollTracker(expectedQuery: "x")
        XCTAssertEqual(blocked.ingest(SearchPageSnapshot(state: .interstitial)), .blocked)
        var empty = SearchPollTracker(expectedQuery: "x")
        XCTAssertEqual(empty.ingest(SearchPageSnapshot(state: .empty, query: "x")), .noResults)
    }

    func testTrackerTimeoutKeepsBestRows() {
        var tracker = SearchPollTracker(expectedQuery: "x", requiredStablePolls: 3)
        let rows = [row(1, "T", "A")]
        XCTAssertEqual(tracker.ingest(SearchPageSnapshot(state: .ready, query: "x", rows: rows)), .wait)
        XCTAssertEqual(tracker.rowsAtTimeout, rows)
    }

    func testSearchSpacing() {
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(SearchSpacing.remaining(since: nil, now: t0, gap: 0.8), 0)
        XCTAssertEqual(SearchSpacing.remaining(since: t0, now: t0.addingTimeInterval(0.3), gap: 0.8), 0.5, accuracy: 1e-3)
        XCTAssertEqual(SearchSpacing.remaining(since: t0, now: t0.addingTimeInterval(2), gap: 0.8), 0)
        XCTAssertEqual(SearchSpacing.remaining(since: t0, now: t0.addingTimeInterval(-5), gap: 0.8), 0.8, accuracy: 1e-3)
    }

    /// What the page script returns for a typical results page (shape checked against a mock DOM).
    func testScriptOutputFixtureDecodesAndResolves() throws {
        let json = """
        {"state":"ready","q":"The Weeknd Blinding Lights","rows":[
         {"videoID":"bbbbbbbbbbb","title":"Blinding Lights","artist":"The Weeknd","album":"After Hours","durationText":"3:20","playsText":"","shelf":"topResult"},
         {"videoID":"dQw4w9WgXcQ","title":"Blinding Lights","artist":"The Weeknd","album":"After Hours","durationText":"3:20","playsText":"1.2B plays","shelf":"songs"},
         {"videoID":"aaaaaaaaaaa","title":"Blinding Lights (Official Video)","artist":"The Weeknd","album":"","durationText":"4:22","playsText":"1.5B views","shelf":"videos"}
        ]}
        """
        let snapshot = try XCTUnwrap(SearchPageSnapshot.decode(json))
        XCTAssertEqual(snapshot.rows.count, 3)
        XCTAssertNil(snapshot.rows[0].playsText)
        XCTAssertNil(snapshot.rows[2].album)
        let c = try XCTUnwrap(pick(snapshot.rows))
        XCTAssertEqual(c.videoID, "dQw4w9WgXcQ")
        XCTAssertEqual(c.popularity.youtubePlays, 1_200_000_000)
        XCTAssertEqual(c.durationSeconds, 200)
    }

    // MARK: - Rules: shelves

    func testSongsShelfBeatsEarlierVideo() {
        let rows = [
            row(1, "Blinding Lights", "The Weeknd", shelf: .videos),
            row(2, "Blinding Lights", "The Weeknd", shelf: .topResult),
            row(3, "Blinding Lights", "The Weeknd", shelf: .songs)
        ]
        XCTAssertEqual(pick(rows)?.videoID, id(3))
    }

    func testTopResultBeatsVideosAndVideosAreTheLastResort() {
        XCTAssertEqual(pick([row(1, "Blinding Lights", "The Weeknd", shelf: .videos), row(2, "Blinding Lights", "The Weeknd", shelf: .topResult)])?.videoID, id(2))
        XCTAssertEqual(pick([row(1, "Blinding Lights", "The Weeknd", shelf: .videos)])?.videoID, id(1))
    }

    func testOtherShelvesAreNeverUsed() {
        XCTAssertNil(pick([row(1, "Blinding Lights", "The Weeknd", shelf: .other)]))
    }

    func testBestMatchWithinShelfWins() {
        let rows = [
            row(1, "Blinding Lights Extended Version Of The Night", "The Weeknd"),
            row(2, "Blinding Lights", "The Weeknd")
        ]
        XCTAssertEqual(pick(rows)?.videoID, id(2))
    }

    func testEmptyRowsAndEmptyTitle() {
        XCTAssertNil(pick([]))
        XCTAssertNil(ResolverRules.pick(rows: [row(1, "X", "Y")], query: SongQuery(title: "  ", artist: "Y"), matchesGeEz: false))
    }

    // MARK: - Rules: rejected versions

    func testVersionWordsAreRejected() {
        let titles = [
            "Blinding Lights (Live at Wembley)", "Blinding Lights (Cover)", "Blinding Lights Karaoke Version",
            "Blinding Lights (Instrumental)", "Blinding Lights (Sped Up)", "Blinding Lights (Speed Up)",
            "Blinding Lights - Slowed + Reverb", "Blinding Lights Nightcore", "Blinding Lights (8D Audio)",
            "Blinding Lights (DJ Someone Remix)", "Blinding Lights [Live]"
        ]
        for title in titles {
            XCTAssertNil(pick([row(1, title, "The Weeknd")]), title)
        }
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd")]))
    }

    func testLiveAlbumMarksTheSongLive() {
        XCTAssertNil(pick([row(1, "Blinding Lights", "The Weeknd", album: "Live at SoFi Stadium")]))
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd", album: "After Hours")]))
    }

    func testRemixIsAllowedWhenTheQueryAsksForIt() {
        let rows = [row(1, "Blinding Lights (Chromeo Remix)", "The Weeknd")]
        XCTAssertNil(pick(rows))
        XCTAssertEqual(pick(rows, title: "Blinding Lights Remix")?.videoID, id(1))
        XCTAssertEqual(pick(rows, title: "Blinding Lights", artist: "The Weeknd remix")?.videoID, id(1))
    }

    func testOtherVersionExceptionsAreIndependent() {
        let live = [row(1, "Blinding Lights (Live)", "The Weeknd")]
        XCTAssertEqual(pick(live, title: "Blinding Lights live")?.videoID, id(1))
        // Asking for "live" does not excuse a remix.
        XCTAssertNil(pick([row(1, "Blinding Lights (Live Remix)", "The Weeknd")], title: "Blinding Lights live"))
        // A title that contains the word itself is fine.
        let title = pick([row(1, "Live and Let Die", "Paul McCartney")], title: "Live and Let Die", artist: "Paul McCartney")
        XCTAssertEqual(title?.videoID, id(1))
        XCTAssertEqual(pick([row(1, "Cover Me Up", "Jason Isbell")], title: "Cover Me Up", artist: "Jason Isbell")?.videoID, id(1))
    }

    func testNightcoreAnd8DExceptions() {
        XCTAssertEqual(pick([row(1, "Blinding Lights Nightcore", "The Weeknd")], title: "Blinding Lights nightcore")?.videoID, id(1))
        XCTAssertEqual(pick([row(1, "Blinding Lights 8D", "The Weeknd")], title: "Blinding Lights 8D")?.videoID, id(1))
    }

    // MARK: - Rules: duration

    func testDurationBounds() {
        XCTAssertNil(pick([row(1, "Blinding Lights", "The Weeknd", duration: 59)]))
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd", duration: 60)]))
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd", duration: 480)]))
        XCTAssertNil(pick([row(1, "Blinding Lights", "The Weeknd", duration: 481)]))
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd", duration: nil)]))
    }

    func testTooLongOrShortRowFallsThroughToNextRow() {
        let rows = [row(1, "Blinding Lights", "The Weeknd", duration: 900), row(2, "Blinding Lights", "The Weeknd", duration: 200)]
        XCTAssertEqual(pick(rows)?.videoID, id(2))
    }

    // MARK: - Rules: fuzzy matching

    func testArtistMustMatch() {
        XCTAssertNil(pick([row(1, "Blinding Lights", "Some Cover Band")]))
        XCTAssertNil(pick([row(1, "Blinding Lights", "Michael Bolton")], artist: "Michael Jackson"))
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd")]))
    }

    func testArtistContainmentAndTokenOverlap() {
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd, Daft Punk")]))
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "Weeknd")]))                              // "the" is noise
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd")], artist: "The Weeknd & Friend"))
        XCTAssertNotNil(pick([row(1, "Blinding Lights", "The Weeknd - Topic")]))
    }

    func testTitleOverlapNeedsHalfTheQueryWords() {
        let query = "Everybody Wants To Rule The World"   // tokens: everybody wants to rule world
        XCTAssertNotNil(pick([row(1, "Everybody Wants to Rule the World", "Tears for Fears")], title: query, artist: "Tears for Fears"))
        XCTAssertNotNil(pick([row(1, "Everybody Wants To Rule", "Tears for Fears")], title: query, artist: "Tears for Fears"))
        XCTAssertNil(pick([row(1, "Mad World", "Tears for Fears")], title: query, artist: "Tears for Fears"))
    }

    func testNormalisationStripsOfficialBracketsFeatAndDiacritics() {
        XCTAssertEqual(ResolverText.normalize("Blinding Lights (Official Video)"), "blinding lights")
        XCTAssertEqual(ResolverText.normalize("Blinding Lights [Remastered 2020]"), "blinding lights")
        XCTAssertEqual(ResolverText.normalize("Song (feat. Someone)"), "song")
        XCTAssertEqual(ResolverText.normalize("Song ft. Someone Else"), "song")
        XCTAssertEqual(ResolverText.normalize("Song featuring Someone"), "song")
        XCTAssertEqual(ResolverText.normalize("Beyoncé – Halo"), "beyonce halo")

        XCTAssertNotNil(pick([row(1, "Blinding Lights (Official Audio)", "The Weeknd")]))
        XCTAssertNotNil(pick([row(1, "Halo", "Beyoncé")], title: "Halo", artist: "Beyonce"))
        XCTAssertNotNil(pick([row(1, "Halo (feat. Somebody)", "Beyonce")], title: "Halo", artist: "Beyonce"))
    }

    func testVideoTitleCanCarryTheArtist() {
        let rows = [row(1, "The Weeknd - Blinding Lights (Official Video)", "SomeChannel", duration: nil, shelf: .videos)]
        XCTAssertEqual(pick(rows)?.videoID, id(1))
        // On the Songs shelf the artist field has to match.
        XCTAssertNil(pick([row(1, "The Weeknd - Blinding Lights", "SomeChannel", shelf: .songs)]))
    }

    // MARK: - Rules: Ethiopian

    func testGeezTitleAcceptedWhenArtistMatchesStrongly() {
        let rows = [row(1, "ትዝታ", "Tilahun Gessesse")]
        XCTAssertEqual(pick(rows, title: "Tizita", artist: "Tilahun Gessesse", geez: true)?.videoID, id(1))
        // Not an Ethiopian query: a title in another script does not count as a match.
        XCTAssertNil(pick(rows, title: "Tizita", artist: "Tilahun Gessesse", geez: false))
        // The artist has to match even for Ge'ez titles.
        XCTAssertNil(pick(rows, title: "Tizita", artist: "Mahmoud Ahmed", geez: true))
    }

    func testGeezTitleNeedsStrongArtistNotAPartialOne() {
        let rows = [row(1, "ትዝታ", "Tilahun Kebede")]
        XCTAssertNil(pick(rows, title: "Tizita", artist: "Tilahun Gessesse", geez: true))
    }

    func testGeezTitleAndGeezArtistWithGeezQueryMatchDirectly() {
        let rows = [row(1, "ትዝታ", "ጥላሁን ገሰሰ")]
        XCTAssertEqual(pick(rows, title: "ትዝታ", artist: "ጥላሁን ገሰሰ", geez: true)?.videoID, id(1))
        XCTAssertTrue(ResolverText.containsEthiopic("ትዝታ"))
        XCTAssertFalse(ResolverText.containsEthiopic("Tizita"))
    }

    func testTransliterationVariantsMatchForEthiopianQueries() {
        let rows = [row(1, "Tezeta", "Aster Awekey")]
        XCTAssertEqual(pick(rows, title: "Tizita", artist: "Aster Aweke", geez: true)?.videoID, id(1))
        XCTAssertNil(pick(rows, title: "Tizita", artist: "Aster Aweke", geez: false))

        let doubled = [row(2, "Yene Habesha", "Tilahun Gesese")]
        XCTAssertEqual(pick(doubled, title: "Yene Habesha", artist: "Tilahun Gessesse", geez: true)?.videoID, id(2))
        XCTAssertNil(pick(doubled, title: "Yene Habesha", artist: "Tilahun Gessesse", geez: false))

        let mahmud = [row(3, "Ere Mela Mela", "Mahmud Ahmed")]
        XCTAssertNotNil(pick(mahmud, title: "Ere Mela Mela", artist: "Mahmoud Ahmed", geez: true))
    }

    func testTransliterationDoesNotMergeUnrelatedNames() {
        XCTAssertNil(pick([row(1, "Tizita", "Teddy Afro")], title: "Tizita", artist: "Mahmoud Ahmed", geez: true))
        XCTAssertNotEqual(ResolverText.translitKey("tizita"), ResolverText.translitKey("bati"))
        XCTAssertEqual(ResolverText.translitKey("tezeta"), ResolverText.translitKey("tizita"))
    }

    // The resolver's decision function runs without any genre flag from the session.
    private func decide(_ rows: [SearchRow], title: String, artist: String, context: Bool = false) -> TrackCandidate? {
        ResolverRules.resolve(rows: rows, query: SongQuery(title: title, artist: artist, yearHint: nil), contextGeEz: context)
    }

    func testResolveHandlesLatinTransliterationWithoutAnyContextFlag() {
        XCTAssertEqual(decide([row(1, "Tezeta", "Aster Awekey")], title: "Tizita", artist: "Aster Aweke")?.videoID, id(1))
        XCTAssertEqual(decide([row(2, "Yene Habesha", "Tilahun Gesese")], title: "Yene Habesha", artist: "Tilahun Gessesse")?.videoID, id(2))
        XCTAssertEqual(decide([row(3, "Ere Mela Mela", "Mahmud Ahmed")], title: "Ere Mela Mela", artist: "Mahmoud Ahmed")?.videoID, id(3))
    }

    func testResolveHandlesGeezTitleRowForLatinQueryWithoutAnyContextFlag() {
        XCTAssertEqual(decide([row(1, "ትዝታ", "Tilahun Gessesse")], title: "Tizita", artist: "Tilahun Gessesse")?.videoID, id(1))
        // Still needs the artist.
        XCTAssertNil(decide([row(1, "ትዝታ", "Mahmoud Ahmed")], title: "Tizita", artist: "Tilahun Gessesse"))
        XCTAssertNil(decide([row(1, "ትዝታ", "Tilahun Kebede")], title: "Tizita", artist: "Tilahun Gessesse"))
    }

    func testResolveFallbackStaysStrictForOtherMusic() {
        // Fuzzy matching is only a second chance and never accepts a partial or unrelated artist.
        XCTAssertNil(decide([row(1, "Tezeta", "Teddy Afro")], title: "Tizita", artist: "Aster Aweke"))
        XCTAssertNil(decide([row(1, "Blinding Light", "The Weekend Band")], title: "Save Your Tears", artist: "The Weeknd"))
        // No artist in the query: nothing to verify, so no second (fuzzy) pass either.
        XCTAssertNil(decide([row(1, "Tezeta", "Aster Awekey")], title: "Tizita", artist: ""))
        XCTAssertNil(decide([], title: "Tizita", artist: "Aster Aweke"))
        // The normal pass is unchanged.
        XCTAssertEqual(decide([row(1, "Blinding Lights", "The Weeknd")], title: "Blinding Lights", artist: "The Weeknd")?.videoID, id(1))
    }

    func testResolveHonoursContextFlagAndEthiopicQuery() {
        XCTAssertEqual(decide([row(1, "Tezeta", "Aster Awekey")], title: "Tizita", artist: "Aster Aweke", context: true)?.videoID, id(1))
        XCTAssertEqual(decide([row(1, "ትዝታ", "ጥላሁን ገሰሰ")], title: "ትዝታ", artist: "ጥላሁን ገሰሰ")?.videoID, id(1))
    }

    func testEthiopianVersionWordsStillApply() {
        XCTAssertNil(pick([row(1, "ትዝታ live", "Tilahun Gessesse")], title: "Tizita", artist: "Tilahun Gessesse", geez: true))
    }

    // MARK: - Rules: output

    func testCandidateCarriesPlaysDurationAndYear() throws {
        let rows = [row(1, "Blinding Lights", "The Weeknd", album: "After Hours", duration: 200, plays: "4.2B plays")]
        let c = try XCTUnwrap(pick(rows, year: 2020))
        XCTAssertEqual(c.videoID, id(1))
        XCTAssertEqual(c.title, "Blinding Lights")
        XCTAssertEqual(c.artist, "The Weeknd")
        XCTAssertEqual(c.album, "After Hours")
        XCTAssertEqual(c.durationSeconds, 200)
        XCTAssertEqual(c.year, 2020)
        XCTAssertEqual(c.popularity.youtubePlays, 4_200_000_000)
        XCTAssertEqual(c.artworkURL, "https://i.ytimg.com/vi/\(id(1))/hqdefault.jpg")
    }

    func testUnparsablePlaysLeavesPopularityEmpty() throws {
        let c = try XCTUnwrap(pick([row(1, "Blinding Lights", "The Weeknd", plays: "lots")]))
        XCTAssertNil(c.popularity.youtubePlays)
    }

    // MARK: - Query encoding

    func testQueryValueEncoding() {
        XCTAssertEqual(ResolverText.encodeQueryValue("a b&c=d+e"), "a%20b%26c%3Dd%2Be")
        XCTAssertEqual(ResolverText.encodeQueryValue("Beyoncé"), "Beyonc%C3%A9")
        XCTAssertEqual(ResolverText.encodeQueryValue("ትዝታ"), "%E1%89%B5%E1%8B%9D%E1%89%B3")
        XCTAssertEqual(ResolverText.encodeQueryValue("safe-._~09AZaz"), "safe-._~09AZaz")
    }
}
