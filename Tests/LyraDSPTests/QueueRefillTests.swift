import XCTest
import LyraCore

/// M5: the never-dry queue's pure choice (`QueueRefill`).
final class QueueRefillTests: XCTestCase {
    // MARK: - Helpers

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func local(_ name: String) -> QueueItem {
        QueueItem(source: .local(path: "/music/\(name).mp3"), title: name, artist: "Artist \(name)", durationSeconds: 200)
    }

    private func yt(_ name: String) -> QueueItem {
        QueueItem(source: .youtube(videoID: String((name + "AAAAAAAAAAA").prefix(11))), title: name, artist: "A", durationSeconds: 200)
    }

    private func names(_ items: [QueueItem]) -> [String] { items.map(\.title) }
    private func ids(_ items: [QueueItem]) -> Set<String> { Set(items.map(\.trackID)) }

    /// A context where `played` were played in this order, `upcoming` are waiting, `current` is playing.
    private func context(current: QueueItem? = nil, played: [QueueItem] = [], upcoming: [QueueItem] = [],
                         history: [QueueRefill.HistoryPlay] = [], library: [QueueItem] = []) -> QueueRefill.Context {
        QueueRefill.Context(current: current, queueItems: played + upcoming, playedIDs: played.map(\.id),
                            history: history, library: library, now: now)
    }

    private func play(_ item: QueueItem, minutesAgo: Double) -> QueueRefill.HistoryPlay {
        QueueRefill.HistoryPlay(item: item, playedAt: now.addingTimeInterval(-minutesAgo * 60))
    }

    private func library(_ count: Int, prefix: String = "lib") -> [QueueItem] {
        (0..<count).map { local("\(prefix)\($0)") }
    }

    // MARK: - Exclusions

    func testNeverRepeatsAnythingUpcomingOrPlayingNow() {
        let current = local("now")
        let waiting = [local("next1")]
        let lib = library(8) + [current, waiting[0]]
        let picks = QueueRefill.suggest(context(current: current, upcoming: waiting, library: lib))
        XCTAssertEqual(picks.count, 5)
        XCTAssertFalse(ids(picks).contains(current.trackID))
        XCTAssertFalse(ids(picks).contains(waiting[0].trackID))
    }

    func testExcludesTheLastTenPlayedButAllowsOlderOnes() {
        let played = (0..<14).map { local("p\($0)") }     // p0 is the oldest, p13 the newest
        let picks = QueueRefill.suggest(context(current: played.last, played: played), limit: 20)
        // p4...p13 are the last ten; p0...p3 are old enough to come back.
        XCTAssertEqual(ids(picks), Set(played[0..<4].map(\.trackID)))
    }

    /// Ten plays from the last ten minutes: they fill the "last ten played" window, so older history can be judged on its own.
    private func recentFillers() -> [QueueRefill.HistoryPlay] {
        (0..<10).map { play(local("f\($0)"), minutesAgo: Double($0) + 1) }
    }

    func testExcludesHistoryFromTheLast45Minutes() {
        let recent = local("recent"), old = local("old")
        let fillers = recentFillers()
        // `recent` (44 min) is outside the ten newest but inside the 45 minute window; `old` is outside both.
        let history = fillers + [play(recent, minutesAgo: 44), play(old, minutesAgo: 46)]
        XCTAssertEqual(names(QueueRefill.suggest(context(history: history))), ["old"])
    }

    func testTheLastTenPlaysAreExcludedWhateverTheirAge() {
        // Eleven plays, all older than 45 minutes: the ten newest are still excluded, only the oldest may return.
        let old = local("old")
        let crowd = (0..<10).map { local("c\($0)") }
        let history = crowd.enumerated().map { play($0.element, minutesAgo: 60 + Double($0.offset) * 5) } + [play(old, minutesAgo: 200)]
        XCTAssertEqual(names(QueueRefill.suggest(context(history: history))), ["old"])
        // With only ten plays in the history, all of them are "the last ten".
        XCTAssertTrue(QueueRefill.suggest(context(history: Array(history.prefix(10)))).isEmpty)
    }

    func testHistoryEntryExactlyAtTheBoundaryCountsAsRecent() {
        let edge = local("edge")
        XCTAssertTrue(QueueRefill.suggest(context(history: recentFillers() + [play(edge, minutesAgo: 45)])).isEmpty)
        XCTAssertEqual(names(QueueRefill.suggest(context(history: recentFillers() + [play(edge, minutesAgo: 45.1)]))), ["edge"])
    }

    func testTheSameTrackUnderAnotherQueueIDIsStillExcluded() {
        let a = local("a")
        let twin = QueueItem(source: a.source, title: "a again", artist: "x")
        XCTAssertTrue(QueueRefill.suggest(context(upcoming: [twin], library: [a])).isEmpty)
    }

    // MARK: - Preference and caps

    func testPrefersThisSessionThenTheLibrary() {
        let played = (0..<14).map { local("p\($0)") }
        let lib = library(10)
        let picks = QueueRefill.suggest(context(current: played.last, played: played, library: lib), limit: 5)
        XCTAssertEqual(picks.count, 5)
        // Four old session tracks come first; the fifth slot is the library.
        XCTAssertEqual(ids(picks).intersection(played[0..<4].map(\.trackID)).count, 4)
        XCTAssertEqual(ids(picks).intersection(lib.map(\.trackID)).count, 1)
    }

    func testHistoryCountsAsThisSession() {
        let h = (0..<3).map { yt("hist\($0)") }
        let picks = QueueRefill.suggest(context(history: recentFillers() + h.map { play($0, minutesAgo: 300) }, library: library(10)), limit: 5)
        XCTAssertTrue(ids(picks).isSuperset(of: Set(h.map(\.trackID))), "history before library")
        XCTAssertEqual(picks.count, 5)
    }

    func testAtMostFiveAndNeverDuplicates() {
        let lib = library(50) + library(50)   // duplicate tracks in the library list
        let picks = QueueRefill.suggest(context(library: lib))
        XCTAssertEqual(picks.count, 5)
        XCTAssertEqual(ids(picks).count, 5)
        XCTAssertEqual(QueueRefill.suggest(context(library: lib), limit: 2).count, 2)
        XCTAssertTrue(QueueRefill.suggest(context(library: lib), limit: 0).isEmpty)
    }

    func testReturnsFewerWhenThereIsNothingMoreAndNothingWhenNothingFits() {
        XCTAssertEqual(QueueRefill.suggest(context(library: library(3))).count, 3)
        XCTAssertTrue(QueueRefill.suggest(context()).isEmpty)
        let only = local("only")
        XCTAssertTrue(QueueRefill.suggest(context(current: only, library: [only])).isEmpty)
    }

    func testNewItemsGetFreshIDsAreNotPinnedAndKeepTheirMetadata() {
        var old = yt("old")
        old.pinned = true
        old.artworkURL = "https://i.ytimg.com/vi/x/hq.jpg"
        let played = [old] + (0..<10).map { local("p\($0)") }
        let picks = QueueRefill.suggest(context(current: played.last, played: played))
        let again = picks.first { $0.trackID == old.trackID }
        XCTAssertNotNil(again)
        XCTAssertNotEqual(again?.id, old.id, "the played original keeps its row; the refill is a new one")
        XCTAssertEqual(again?.pinned, false)
        XCTAssertEqual(again?.artworkURL, old.artworkURL)
        XCTAssertEqual(again?.title, "old")
    }

    func testPlayableFilterSkipsRejectedCandidates() {
        let lib = library(10)
        let reject = Set(lib.prefix(6).map(\.trackID))
        let picks = QueueRefill.suggest(context(library: lib), isPlayable: { !reject.contains($0.trackID) })
        XCTAssertEqual(picks.count, 4, "only four playable tracks exist")
        XCTAssertTrue(ids(picks).isDisjoint(with: reject))
    }

    // MARK: - Determinism and ordering

    func testSameInputsGiveTheSameTracksInTheSameOrder() {
        let current = local("now")
        let lib = library(40)
        let a = QueueRefill.suggest(context(current: current, library: lib))
        let b = QueueRefill.suggest(context(current: current, library: lib))
        XCTAssertEqual(names(a), names(b))
    }

    func testInputOrderDoesNotMatter() {
        let current = local("now")
        let lib = library(40)
        let forward = QueueRefill.suggest(context(current: current, library: lib))
        let backward = QueueRefill.suggest(context(current: current, library: lib.reversed()))
        XCTAssertEqual(names(forward), names(backward))
    }

    func testTheSeedIsTheCurrentTrackSoDifferentTracksShuffleDifferently() {
        let lib = library(60)
        let one = QueueRefill.suggest(context(current: local("alpha"), library: lib))
        let two = QueueRefill.suggest(context(current: local("beta"), library: lib))
        XCTAssertNotEqual(names(one), names(two))
    }

    func testShuffleIsAFixedKeyedOrderNotAProcessHash() {
        // FNV-1a test vectors: stable across runs and machines.
        XCTAssertEqual(QueueRefill.fnv1a(""), 0xcbf2_9ce4_8422_2325)
        XCTAssertEqual(QueueRefill.fnv1a("a"), 0xaf63_dc4c_8601_ec8c)
    }

    private func analysis(bpm: Double, key: (Int, Bool), energy: Double = 6) -> TrackAnalysis {
        TrackAnalysis(source: .offline, durationSeconds: 200,
                      grid: BeatGrid(bpm: bpm, firstBeatSeconds: 0, confidence: 0.9),
                      key: MusicalKey(pitchClass: key.0, isMinor: key.1, confidence: 0.9))
    }

    func testOrdersByCompatibilityWithTheCurrentTrackWhenAnalysesExist() {
        let current = local("now")
        let match = local("match"), farTempo = local("far"), clash = local("clash")
        var table: [String: TrackAnalysis] = [:]
        table[current.trackID] = analysis(bpm: 124, key: (9, true))      // 8A
        table[match.trackID] = analysis(bpm: 125, key: (9, true))        // same key, 1 BPM away
        table[farTempo.trackID] = analysis(bpm: 90, key: (4, false))
        table[clash.trackID] = analysis(bpm: 170, key: (1, true))
        let ctx = context(current: current, library: [farTempo, clash, match])
        let picks = QueueRefill.suggest(ctx, analysis: { table[$0.trackID] })
        XCTAssertEqual(picks.first?.title, "match", "the best transition from the current track comes first")
        XCTAssertEqual(Set(names(picks)), ["match", "far", "clash"], "ordering never adds or drops a pick")
        let again = QueueRefill.suggest(ctx, analysis: { table[$0.trackID] })
        XCTAssertEqual(names(picks), names(again), "deterministic with analyses too")
    }

    func testWithoutAnyAnalysisTheShuffleOrderIsKept() {
        let ctx = context(current: local("now"), library: library(20))
        let plain = QueueRefill.suggest(ctx)
        let none = QueueRefill.suggest(ctx, analysis: { _ in nil })
        XCTAssertEqual(names(plain), names(none))
    }

    func testOrderingStillWorksWithoutACurrentTrack() {
        let a = local("a"), b = local("b"), c = local("c")
        let table: [String: TrackAnalysis] = [a.trackID: analysis(bpm: 120, key: (0, false)),
                                              b.trackID: analysis(bpm: 121, key: (0, false))]
        let picks = QueueRefill.suggest(context(library: [a, b, c]), analysis: { table[$0.trackID] })
        XCTAssertEqual(Set(names(picks)), ["a", "b", "c"])
    }

    // MARK: - History mapping

    func testHistoryEntriesMapToQueueSources() {
        func entry(_ source: DeckSource, id: String) -> MixHistoryEntry {
            MixHistoryEntry(deck: .a, track: TrackMetadata(id: id, title: "T", artist: "A", artworkURL: "u", duration: 123, source: source),
                            playedAt: now)
        }
        let localPlay = QueueRefill.historyPlay(from: entry(.localFile(path: "/m/x.mp3"), id: "/m/x.mp3"))
        XCTAssertEqual(localPlay?.item.source, .local(path: "/m/x.mp3"))
        XCTAssertEqual(localPlay?.item.durationSeconds, 123)
        XCTAssertEqual(localPlay?.item.artworkURL, "u")
        let yt = QueueRefill.historyPlay(from: entry(.youtubeMusic(videoID: "dQw4w9WgXcQ", url: "https://music.youtube.com/watch?v=dQw4w9WgXcQ"), id: "dQw4w9WgXcQ"))
        XCTAssertEqual(yt?.item.source, .youtube(videoID: "dQw4w9WgXcQ"))
        let sp = QueueRefill.historyPlay(from: entry(.stream(service: .spotify, trackID: "abc", url: "u"), id: "sp:abc"))
        XCTAssertEqual(sp?.item.source, .stream(service: .spotify, trackID: "abc"))
        XCTAssertEqual(sp?.item.trackID, "sp:abc", "matches the history's own track ID")
        XCTAssertNil(QueueRefill.historyPlay(from: entry(.empty, id: "")))
        XCTAssertNil(QueueRefill.historyPlay(from: entry(.youtubeMusic(videoID: "", url: ""), id: "")))
        XCTAssertEqual(localPlay?.playedAt, now)
    }
}
