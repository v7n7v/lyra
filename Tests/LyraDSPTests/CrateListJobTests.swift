import XCTest
@testable import LyraCore

/// U6 fix 1: the crate list builds off the main actor from values, rebuilds at once only for structure changes and
/// waits for a moving tempo to settle; the mini waveform requests are bounded, newest first and cancellable.
final class CrateListJobTests: XCTestCase {
    private func records(_ count: Int, origin: TrackOrigin = .library) -> [TrackRecord] {
        (0..<count).map { i in
            TrackRecord(source: .local(path: "/music/\(i).mp3"), origin: origin, title: "Song \(i)", artist: "Artist \(i % 40)",
                        durationSeconds: 200 + Double(i % 90), bpm: 100 + Double(i % 60), key: MusicalKey(pitchClass: i % 12, isMinor: i % 2 == 0),
                        energy: Double(i % 10) / 10)
        }
    }

    // MARK: Job

    func testJobRowsEqualTheSearchAndBuild() {
        let index = TrackIndex(records: records(300))
        let reference = MixFitTrack(bpm: 128, key: MusicalKey(pitchClass: 3, isMinor: false), energy: 0.6)
        let context = SongTableContext(loadedDecks: [.a: "/music/5.mp3"], playedTrackIDs: ["/music/6.mp3"])
        let query = TrackSearchQuery(text: "song 1", sort: TrackSort(key: .bestFit))
        let job = CrateListJob(index: index, source: .searchEverything, query: query, reference: reference, context: context)
        let direct = SongTableRows.build(index.search(query, reference: reference), context: context)
        XCTAssertEqual(job.rows(), direct)
        XCTAssertFalse(direct.isEmpty)
    }

    func testJobSourcesPickTheRightSongs() {
        let index = TrackIndex(records: records(20))
        let query = TrackSearchQuery(sort: TrackSort(key: .position))
        var job = CrateListJob(index: index, source: .upNext, upcomingIDs: ["/music/3.mp3", "/music/1.mp3", "/music/none.mp3"], query: query)
        XCTAssertEqual(job.results().map(\.id), ["/music/3.mp3", "/music/1.mp3"])
        job.source = .crate(UUID())
        job.crateTrackIDs = ["/music/9.mp3"]
        XCTAssertEqual(job.results().map(\.id), ["/music/9.mp3"])
        job.source = .library
        job.referencedOnly = ["/music/0.mp3"]
        XCTAssertEqual(job.results().count, 19)
        job.source = .streaming(.youtubeMusic)
        XCTAssertTrue(job.results().isEmpty)
    }

    func testJobRunsOffTheMainThread() async {
        let index = TrackIndex(records: records(2000))
        let job = CrateListJob(index: index, source: .searchEverything, query: TrackSearchQuery())
        let expected = job.rows()
        let built = await Task.detached { () -> ([SongTableRow], Bool) in (job.rows(), pthread_main_np() != 0) }.value
        XCTAssertFalse(built.1)
        XCTAssertEqual(built.0, expected)
    }

    // MARK: Refresh policy

    private func signature(structure: Int = 1, bpm: Double? = 128) -> CrateListSignature {
        CrateListSignature(structure: structure, reference: MixFitTrack(bpm: bpm, key: nil, energy: nil))
    }

    func testFirstLookBuildsAndAnUnchangedLookDoesNot() {
        var policy = CrateListRefreshPolicy()
        let t0 = Date(timeIntervalSince1970: 1000)
        XCTAssertEqual(policy.observe(signature(), at: t0), .rebuildNow)
        policy.didBuild(signature())
        XCTAssertEqual(policy.observe(signature(), at: t0.addingTimeInterval(1)), .none)
    }

    func testStructureChangeRebuildsAtOnce() {
        var policy = CrateListRefreshPolicy()
        let t0 = Date(timeIntervalSince1970: 1000)
        policy.didBuild(signature())
        XCTAssertEqual(policy.observe(signature(structure: 2), at: t0), .rebuildNow)
    }

    func testATempoGlideDoesNotRebuildEveryLook() {
        var policy = CrateListRefreshPolicy()
        let t0 = Date(timeIntervalSince1970: 1000)
        policy.didBuild(signature(bpm: 128))
        // The tempo moves a little at every look for one second: no rebuild at all.
        var rebuilds = 0
        for step in 0..<10 {
            let now = t0.addingTimeInterval(Double(step) * 0.1)
            if policy.observe(signature(bpm: 128 + Double(step + 1) * 0.5), at: now) == .rebuildNow { rebuilds += 1 }
        }
        XCTAssertEqual(rebuilds, 0)
    }

    func testATempoThatSettlesRebuildsOnce() {
        var policy = CrateListRefreshPolicy()
        let t0 = Date(timeIntervalSince1970: 1000)
        policy.didBuild(signature(bpm: 128))
        let moved = signature(bpm: 131)
        guard case .rebuild(let delay) = policy.observe(moved, at: t0) else { return XCTFail("a changed tempo waits") }
        XCTAssertEqual(delay, CrateListRefreshPolicy.settle, accuracy: 0.001)
        // Still the same tempo after the delay: now.
        XCTAssertEqual(policy.observe(moved, at: t0.addingTimeInterval(delay)), .rebuildNow)
        policy.didBuild(moved)
        XCTAssertEqual(policy.observe(moved, at: t0.addingTimeInterval(1)), .none)
    }

    func testAnEndlessGlideStillRebuildsAfterTheMaximumWait() {
        var policy = CrateListRefreshPolicy()
        let t0 = Date(timeIntervalSince1970: 1000)
        policy.didBuild(signature(bpm: 120))
        var firstRebuild: TimeInterval?
        for step in 0..<50 {
            let elapsed = Double(step) * 0.2
            if policy.observe(signature(bpm: 121 + Double(step)), at: t0.addingTimeInterval(elapsed)) == .rebuildNow {
                firstRebuild = elapsed
                break
            }
        }
        let when = try? XCTUnwrap(firstRebuild)
        XCTAssertNotNil(when)
        XCTAssertGreaterThanOrEqual(when ?? 0, CrateListRefreshPolicy.maxWait)
        XCTAssertLessThan(when ?? 99, CrateListRefreshPolicy.maxWait + 0.5)
    }

    func testATempoThatReturnsNeedsNoRebuild() {
        var policy = CrateListRefreshPolicy()
        let t0 = Date(timeIntervalSince1970: 1000)
        policy.didBuild(signature(bpm: 128))
        _ = policy.observe(signature(bpm: 129), at: t0)
        XCTAssertEqual(policy.observe(signature(bpm: 128), at: t0.addingTimeInterval(0.4)), .none)
    }

    func testTheSignatureRoundsToWhatTheTableShows() {
        XCTAssertEqual(signature(bpm: 128.01), signature(bpm: 128.04))
        XCTAssertNotEqual(signature(bpm: 128.0), signature(bpm: 128.2))
    }

    // MARK: Mini waveform requests

    func testNewestRequestsComeFirst() {
        var queue = NewestFirstWorkQueue<String>(capacity: 10)
        for id in ["a", "b", "c"] { queue.push(id) }
        XCTAssertEqual(queue.popNewest(), "c")
        XCTAssertEqual(queue.popNewest(), "b")
        XCTAssertEqual(queue.popNewest(), "a")
        XCTAssertNil(queue.popNewest())
    }

    func testACancelledRequestIsNeverStarted() {
        var queue = NewestFirstWorkQueue<String>(capacity: 10)
        queue.push("a")
        queue.push("b")
        XCTAssertTrue(queue.cancel("b"))
        XCTAssertFalse(queue.cancel("b"))
        XCTAssertFalse(queue.contains("b"))
        XCTAssertEqual(queue.popNewest(), "a")
        XCTAssertNil(queue.popNewest())
    }

    func testAFastScrollKeepsOnlyTheNewestRequests() {
        var queue = NewestFirstWorkQueue<Int>(capacity: 64)
        var dropped = 0
        for id in 0..<5000 { dropped += queue.push(id).count }
        XCTAssertEqual(queue.count, 64)
        XCTAssertEqual(dropped, 5000 - 64)
        // The rows the user stopped on come first.
        XCTAssertEqual(queue.popNewest(), 4999)
        XCTAssertFalse(queue.contains(0))
    }

    func testAskingAgainMakesARequestTheNewest() {
        var queue = NewestFirstWorkQueue<String>(capacity: 3)
        queue.push("a"); queue.push("b"); queue.push("c")
        queue.push("a")
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(queue.popNewest(), "a")
    }

    // MARK: Key memo

    func testTheContentHashIsReadOnceWhileTheFileIsUnchanged() {
        let memo = WaveformKeyMemo()
        var computed = 0
        let stat: (String) -> (size: Int64, modified: Double)? = { _ in (1000, 50) }
        let compute: (String) -> WaveformCacheKey? = { _ in
            computed += 1
            return WaveformCacheKey(contentHash: "ab12", byteSize: 1000, modificationTime: 50)
        }
        for _ in 0..<5 { XCTAssertNotNil(memo.key(forPath: "/x.mp3", stat: stat, compute: compute)) }
        XCTAssertEqual(computed, 1)
        // The file changed: hashed again.
        _ = memo.key(forPath: "/x.mp3", stat: { _ in (2000, 60) }, compute: { _ in
            computed += 1
            return WaveformCacheKey(contentHash: "cd34", byteSize: 2000, modificationTime: 60)
        })
        XCTAssertEqual(computed, 2)
        XCTAssertNil(memo.key(forPath: "/gone.mp3", stat: { _ in nil }, compute: { _ in XCTFail("unreadable"); return nil }))
    }
}
