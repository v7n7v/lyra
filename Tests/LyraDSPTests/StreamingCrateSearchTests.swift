import XCTest
@testable import LyraCore

/// E2: streaming songs in the one crate search. The page rows are untrusted, so these tests feed hostile data
/// through the same code the app uses; the resolvers are fakes (no web view, no network).
final class StreamingCrateSearchTests: XCTestCase {
    // MARK: Helpers

    private func row(_ id: String, _ title: String, _ artist: String = "Artist", shelf: SearchRow.Shelf = .songs,
                     duration: Double? = 200) -> SearchRow {
        SearchRow(videoID: id, title: title, artist: artist, durationSeconds: duration, shelf: shelf)
    }

    private func id(_ n: Int) -> String { String(format: "vid%08d", n) }   // 11 valid characters

    private struct FakeResolver: StreamingSearchResolving {
        var origin: TrackOrigin = .youTubeMusic
        var behaviour: Behaviour

        enum Behaviour: Sendable {
            case songs([TrackRecord])
            case fail
            case slow(Duration)
            case echo
        }

        func search(_ text: String, limit: Int) async throws -> [TrackRecord] {
            switch behaviour {
            case .songs(let records): return records
            case .fail: throw StreamingSearchUnavailable()
            case .slow(let wait):
                try await Task.sleep(for: wait)
                return []
            case .echo:
                return [TrackRecord(source: .youtube(videoID: "ECHOECHOECH"), origin: .youTubeMusic, title: text, artist: "\(limit)")]
            }
        }
    }

    private func yt(_ n: Int, _ title: String = "Song") -> TrackRecord {
        TrackRecord(source: .youtube(videoID: id(n)), origin: .youTubeMusic, title: "\(title) \(n)", artist: "A")
    }

    // MARK: Rows to records

    func testRowsBecomeYouTubeMusicRecordsWithTheShelfOrder() {
        let rows = [row(id(1), "Video One", shelf: .videos), row(id(2), "Top", shelf: .topResult),
                    row(id(3), "Song Three", shelf: .songs), row(id(4), "Shelf We Ignore", shelf: .other),
                    row(id(5), "Song Five", shelf: .songs)]
        let records = StreamingCrateSearch.records(from: rows, limit: 10)
        XCTAssertEqual(records.map(\.title), ["Song Three", "Song Five", "Top", "Video One"], "songs, top result, videos; other shelves never")
        XCTAssertTrue(records.allSatisfy { $0.origin == .youTubeMusic && $0.origin.tag == "YT" })
        XCTAssertEqual(records[0].source, .youtube(videoID: id(3)))
        XCTAssertEqual(records[0].artworkURL, "https://i.ytimg.com/vi/\(id(3))/hqdefault.jpg")
        XCTAssertEqual(records[0].durationSeconds, 200)
        XCTAssertNil(records[0].bpm, "nothing is known about a song nobody has played here")
        XCTAssertFalse(records[0].hasWaveform)
    }

    func testBadRowsEmptyTitlesAndRepeatsAreDropped() {
        let rows = [row("short", "Bad id"), row(id(1), "   "), row("has space!!", "Bad chars"),
                    row(id(2), "Good"), row(id(2), "Good again"), row(id(3), "Also good")]
        XCTAssertEqual(StreamingCrateSearch.records(from: rows, limit: 10).map(\.title), ["Good", "Also good"])
    }

    func testTheCountAndTheTextAreCapped() {
        let rows = (0..<100).map { row(id($0), "Song \($0)", String(repeating: "a", count: 5_000)) }
        let all = StreamingCrateSearch.records(from: rows, limit: 1_000)
        XCTAssertEqual(all.count, StreamingCrateSearch.maxResults)
        XCTAssertEqual(StreamingCrateSearch.records(from: rows, limit: 5).count, 5)
        XCTAssertTrue(StreamingCrateSearch.records(from: rows, limit: 0).isEmpty)
        XCTAssertTrue(StreamingCrateSearch.records(from: rows, limit: -3).isEmpty)
        XCTAssertEqual(all[0].artist.count, TrackRecord.maxTextLength)
    }

    // MARK: Sanitising what a resolver returns

    func testSanitizeKeepsOnlyValidSongsOfTheResolversOrigin() {
        let good = yt(1)
        let wrongOrigin = TrackRecord(source: .stream(service: .spotify, trackID: String(repeating: "a", count: 22)),
                                      origin: .spotify, title: "From Spotify", artist: "")
        let badID = TrackRecord(source: .youtube(videoID: "x"), origin: .youTubeMusic, title: "Short ID", artist: "")
        let local = TrackRecord(source: .local(path: "/etc/passwd"), title: "A local file", artist: "")
        let blank = TrackRecord(source: .youtube(videoID: id(9)), origin: .youTubeMusic, title: " \n ", artist: "")
        let clean = StreamingCrateSearch.sanitize([good, wrongOrigin, badID, local, blank, good], origin: .youTubeMusic, limit: 10)
        XCTAssertEqual(clean.map(\.id), [id(1)], "one song: the rest are the wrong service, malformed or repeated")
    }

    func testSanitizeStripsPageClaimsAndUnsafeArtwork() {
        let hostile = TrackRecord(source: .youtube(videoID: id(1)), origin: .library, title: "Title\u{0}with\ncontrols", artist: "A",
                                  durationSeconds: 100, bpm: 999, key: MusicalKey(pitchClass: 0, isMinor: true), energy: 1,
                                  genreTags: ["ok", "\u{1}"], artworkURL: "http://evil.example/a.jpg", lastPlayedAt: Date(), hasWaveform: true)
        let record = StreamingCrateSearch.sanitize([hostile], origin: .youTubeMusic, limit: 5)[0]
        XCTAssertEqual(record.origin, .youTubeMusic, "the origin is the resolver's, not the page's")
        XCTAssertEqual(record.title, "Title with controls")
        XCTAssertNil(record.bpm)
        XCTAssertNil(record.key)
        XCTAssertNil(record.energy)
        XCTAssertNil(record.lastPlayedAt)
        XCTAssertFalse(record.hasWaveform)
        XCTAssertNil(record.artworkURL, "http artwork is dropped")
        XCTAssertEqual(record.genreTags, ["ok"])
        XCTAssertEqual(StreamingCrateSearch.sanitize([yt(1)], origin: .youTubeMusic, limit: 5)[0].artworkURL, nil, "no artwork given, none made up")
    }

    func testSpotifyAndAppleMusicRecordsAreAcceptedForTheirOwnOrigin() {
        let spotify = TrackRecord(source: .stream(service: .spotify, trackID: String(repeating: "a", count: 22)), title: "S", artist: "")
        let apple = TrackRecord(source: .stream(service: .appleMusic, trackID: "12345"), title: "A", artist: "")
        XCTAssertEqual(StreamingCrateSearch.sanitize([spotify], origin: .spotify, limit: 5).count, 1)
        XCTAssertEqual(StreamingCrateSearch.sanitize([apple], origin: .appleMusic, limit: 5).count, 1)
        XCTAssertEqual(StreamingCrateSearch.sanitize([spotify], origin: .appleMusic, limit: 5).count, 0)
        XCTAssertEqual(StreamingCrateSearch.sanitize([spotify], origin: .youTubeMusic, limit: 5).count, 0)
        XCTAssertEqual(StreamingCrateSearch.sanitize([spotify], origin: .library, limit: 5).count, 0, "a local origin is never a streaming result")
    }

    // MARK: The query

    func testQueriesAreCleanedCappedAndNeedTwoCharacters() {
        XCTAssertEqual(StreamingCrateSearch.cleanQuery("  tizita \n aster\u{0} "), "tizita aster")
        XCTAssertEqual(StreamingCrateSearch.cleanQuery("a"), "")
        XCTAssertEqual(StreamingCrateSearch.cleanQuery("  "), "")
        XCTAssertEqual(StreamingCrateSearch.cleanQuery("ab"), "ab")
        XCTAssertEqual(StreamingCrateSearch.cleanQuery(String(repeating: "x", count: 1_000)).count, StreamingCrateSearch.maxQueryLength)
    }

    // MARK: Running resolvers

    func testRunReturnsSanitisedSongsInOrder() async {
        let outcome = await StreamingCrateSearch.run([FakeResolver(behaviour: .songs([yt(1), yt(2), yt(3)]))], text: "tizita", limit: 2)
        XCTAssertEqual(outcome.records.map(\.id), [id(1), id(2)])
        XCTAssertFalse(outcome.unavailable)
    }

    func testRunPassesTheCleanedQueryAndTheLimit() async {
        let outcome = await StreamingCrateSearch.run([FakeResolver(behaviour: .echo)], text: "  hello \n world ", limit: 7)
        XCTAssertEqual(outcome.records.first?.title, "hello world")
        XCTAssertEqual(outcome.records.first?.artist, "7")
    }

    func testAFailingResolverIsUnavailableNotAnError() async {
        let outcome = await StreamingCrateSearch.run([FakeResolver(behaviour: .fail)], text: "tizita", limit: 10)
        XCTAssertTrue(outcome.records.isEmpty)
        XCTAssertTrue(outcome.unavailable, "\"YouTube Music results unavailable\"")
    }

    func testOneFailingResolverDoesNotHideTheOthersSongs() async {
        let outcome = await StreamingCrateSearch.run(
            [FakeResolver(behaviour: .fail),
             FakeResolver(origin: .youTubeMusic, behaviour: .songs([yt(4)]))], text: "tizita", limit: 10)
        XCTAssertEqual(outcome.records.map(\.id), [id(4)])
        XCTAssertTrue(outcome.unavailable)
    }

    func testAResolverThatNeverAnswersTimesOut() async {
        let started = ContinuousClock.now
        let outcome = await StreamingCrateSearch.run([FakeResolver(behaviour: .slow(.seconds(60)))], text: "tizita", limit: 10,
                                                     timeout: .milliseconds(150))
        XCTAssertTrue(outcome.unavailable)
        XCTAssertTrue(outcome.records.isEmpty)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5), "the slow resolver was cancelled, not waited for")
    }

    func testTooShortOrEmptyRequestsNeverReachTheResolver() async {
        struct Boom: StreamingSearchResolving {
            var origin: TrackOrigin { .youTubeMusic }
            func search(_ text: String, limit: Int) async throws -> [TrackRecord] { XCTFail("must not be called"); return [] }
        }
        for text in ["", " ", "a", "\n\n"] {
            let outcome = await StreamingCrateSearch.run([Boom()], text: text, limit: 10)
            XCTAssertEqual(outcome, StreamingSearchOutcome())
        }
        let none = await StreamingCrateSearch.run([], text: "tizita", limit: 10)
        XCTAssertEqual(none, StreamingSearchOutcome())
        let zero = await StreamingCrateSearch.run([Boom()], text: "tizita", limit: 0)
        XCTAssertEqual(zero, StreamingSearchOutcome())
    }

    func testACancelledSearchReturnsNothingAndIsNotReportedAsUnavailable() async {
        let task = Task {
            await StreamingCrateSearch.run([FakeResolver(behaviour: .slow(.seconds(30)))], text: "tizita", limit: 10)
        }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        let outcome = await task.value
        XCTAssertEqual(outcome, StreamingSearchOutcome(), "the caller moved on to a newer query: nothing to show, nothing to apologise for")
    }

    func testResolversRunSideBySideAndRepeatsAcrossThemAreDropped() async {
        let outcome = await StreamingCrateSearch.run(
            [FakeResolver(origin: .youTubeMusic, behaviour: .songs([yt(1), yt(2)])),
             FakeResolver(origin: .youTubeMusic, behaviour: .songs([yt(2), yt(3)]))], text: "tizita", limit: 10)
        XCTAssertEqual(outcome.records.map(\.id), [id(1), id(2), id(3)])
        XCTAssertFalse(outcome.unavailable)
    }

    // MARK: Status

    func testStatusValuesCompareByCase() {
        XCTAssertEqual(StreamingSearchStatus.ready(count: 3), .ready(count: 3))
        XCTAssertNotEqual(StreamingSearchStatus.ready(count: 3), .ready(count: 4))
        XCTAssertNotEqual(StreamingSearchStatus.unavailable, .idle)
    }

    // MARK: The index keeps streaming songs apart from the library

    func testStreamingRecordsSearchLikeAnyOtherSongAndKeepTheirTag() {
        var index = TrackIndex(records: [TrackRecord(source: .local(path: "/a.mp3"), title: "Tizita", artist: "Aster")])
        index.upsert(StreamingCrateSearch.records(from: [row(id(1), "Tizita (Live)", "Aster Aweke")], limit: 5))
        let results = index.search(TrackSearchQuery(text: "tizita", filters: TrackFilters(origins: [.youTubeMusic])))
        XCTAssertEqual(results.map(\.record.origin.tag), ["YT"])
        XCTAssertEqual(index.search(TrackSearchQuery(text: "tizita")).count, 2)
    }
}
