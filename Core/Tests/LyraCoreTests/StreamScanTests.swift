import XCTest
@testable import LyraCore

final class StreamScanTests: XCTestCase {
    // MARK: Spans

    func testSpansJoinAndLeaveHoles() {
        var spans = SongSpans([SongSpan(10, 20), SongSpan(40, 50)])
        spans.insert(SongSpan(20, 25))
        spans.insert(SongSpan(.nan, 3))
        spans.insert(SongSpan(9, 9))
        XCTAssertEqual(spans.spans, [SongSpan(10, 25), SongSpan(40, 50)])
        XCTAssertEqual(spans.missing(in: SongSpan(0, 60)), [SongSpan(0, 10), SongSpan(25, 40), SongSpan(50, 60)])
        XCTAssertEqual(spans.missing(in: SongSpan(12, 24)), [])
        XCTAssertEqual(spans.missing(in: SongSpan(0, 60), minimum: 11), [SongSpan(25, 40)])
        spans.insert(SongSpan(0, 45))
        XCTAssertEqual(spans.spans, [SongSpan(0, 50)])
        XCTAssertEqual(spans.fraction(of: SongSpan(0, 100)), 0.5, accuracy: 1e-9)
    }

    func testReachStopsAtTheFirstRealHole() {
        let spans = SongSpans([SongSpan(0, 30), SongSpan(30.1, 60), SongSpan(80, 90)])
        XCTAssertEqual(spans.reach(from: 12), 60)
        XCTAssertEqual(spans.reach(from: 65), 65, "not covered here")
        XCTAssertEqual(spans.reach(from: 85), 90)
    }

    // MARK: Order

    func testAPlayingSongIsReadFromJustAheadOfThePlayhead() {
        let order = StreamScanRules.order(SongSpans(), duration: 200, from: 50, isPlaying: true, lead: 6)
        XCTAssertEqual(order, [SongSpan(56, 200 - StreamScanRules.endMargin), SongSpan(0, 56)])
    }

    func testACuedSongIsReadFromTheCueAndNeverForgetsTheIntro() {
        let order = StreamScanRules.order(SongSpans(), duration: 200, from: 6.5, isPlaying: false)
        XCTAssertEqual(order.first?.start, 6.5)
        XCTAssertEqual(order.last, SongSpan(0, 6.5))
        XCTAssertEqual(StreamScanRules.order(SongSpans(), duration: 200, from: 0, isPlaying: false).count, 1)
    }

    func testOnlyHolesAreReadAgain() {
        let known = SongSpans([SongSpan(0, 90), SongSpan(100, 200)])
        XCTAssertEqual(StreamScanRules.order(known, duration: 200, from: 150, isPlaying: true), [SongSpan(90, 100)])
        XCTAssertFalse(StreamScanRules.isComplete(known, duration: 200))
        XCTAssertTrue(StreamScanRules.isComplete(SongSpans([SongSpan(0, 90), SongSpan(90.3, 199.4)]), duration: 200))
        XCTAssertFalse(StreamScanRules.isComplete(SongSpans(), duration: 0))
    }

    // MARK: Clock

    func testClockSettlesAndMapsThroughJitter() {
        var clock = ScanClock(rate: 4)
        XCTAssertNil(clock.song(atHost: 0))
        // The page still stands at 60 while it starts, then runs at 4x with a millisecond of jitter.
        for i in 0..<5 { XCTAssertEqual(clock.add(host: 100 + Double(i) * 0.04, song: 60), .settling) }
        var verdict = ScanClock.Verdict.settling
        for i in 0..<60 {
            let host = 100.2 + Double(i) * 0.04
            verdict = clock.add(host: host, song: 60 + (host - 100.2) * 4 + (i % 2 == 0 ? 0.002 : -0.002))
        }
        XCTAssertEqual(verdict, .steady)
        XCTAssertEqual(clock.song(atHost: 101.2) ?? 0, 64, accuracy: 0.0025)
    }

    func testClockFollowsASlowDriftAndCallsAStall() {
        var clock = ScanClock(rate: 4)
        var host = 0.0
        for _ in 0..<1500 { XCTAssertNotEqual(clock.add(host: host, song: host * 4 * 1.00008), .broke); host += 0.04 }
        XCTAssertEqual(clock.song(atHost: host) ?? 0, host * 4 * 1.00008, accuracy: 0.004, "80 ppm over a minute")
        let stalledAt = host * 4 * 1.00008
        let steady = clock.steadyUntil
        XCTAssertEqual(clock.add(host: host + 0.08, song: stalledAt), .steady, "one odd report is not a stall")
        XCTAssertEqual(clock.add(host: host + 0.12, song: stalledAt), .broke)
        XCTAssertEqual(clock.steadyUntil, steady)
    }

    func testLeadIsWhatMeasurementsAgreeOn() {
        var lead = ScanLead()
        lead.use(device: "bose", reported: 0.2532)
        XCTAssertEqual(lead.seconds, 0.2532)
        lead.measure(0.2921)   // the player started early
        lead.measure(0.2520)
        XCTAssertNil(lead.measuredOnPage)
        XCTAssertEqual(lead.seconds, 0.2532, "one measurement alone proves nothing")
        lead.measure(0.2515)
        XCTAssertEqual(lead.seconds, 0.25175, accuracy: 1e-9)
        lead.measure(0.2571)   // one packet early: plausible, but alone
        XCTAssertEqual(lead.seconds, 0.25175, accuracy: 1e-9)
        lead.use(device: "bose", reported: 0.2532)
        XCTAssertEqual(lead.seconds, 0.25175, accuracy: 1e-9)
        lead.use(device: "speakers", reported: 0.0061)
        XCTAssertEqual(lead.seconds, 0.0061)
        XCTAssertNil(lead.measured)
    }

    func testWhatMeasurementsAgreeOnCountsEvenFarFromTheDevicesFigure() {
        var lead = ScanLead()
        lead.use(device: "bose", reported: 0.2532)
        lead.measure(0.2529); lead.measure(0.2528)
        lead.beginPage()
        lead.measure(0.23886); lead.measure(0.2391); lead.measure(0.2391)   // seen after the audio process restarted
        XCTAssertEqual(lead.seconds, 0.2391, accuracy: 1e-9)
        lead.beginPage()
        lead.measure(0.12); lead.measure(0.12)
        XCTAssertNil(lead.measuredOnPage, "half the device's delay is no delay")
    }

    func testEveryPageIsMeasuredAfresh() {
        var lead = ScanLead()
        lead.use(device: "bose", reported: 0.2532)
        lead.measure(0.2528); lead.measure(0.2529)
        lead.beginPage()
        XCTAssertNil(lead.measuredOnPage)
        XCTAssertEqual(lead.seconds, 0.25285, accuracy: 1e-9, "the device's until this page has its own")
        lead.measure(0.2560); lead.measure(0.2561)
        XCTAssertEqual(lead.seconds, 0.25605, accuracy: 1e-9)
        XCTAssertEqual(lead.measured ?? 0, (0.25285 + 0.25605) / 2, accuracy: 1e-9)
    }

    // MARK: What comes next

    private func want(_ id: String, _ place: ScanWant.Place) -> ScanWant {
        ScanWant(trackID: id, place: place, missing: [SongSpan(0, 10)])
    }

    func testDecksComeBeforeUpNext() {
        let wants = [want("next", .upNext(0)), want("later", .upNext(1)), want("cued", .deck(isPlaying: false, reach: 0)),
                     want("playing", .deck(isPlaying: true, reach: 5))]
        XCTAssertEqual(ScanPlanner.next(wants, current: nil)?.trackID, "playing")
        XCTAssertEqual(ScanPlanner.next(Array(wants.prefix(3)), current: nil)?.trackID, "cued")
        XCTAssertEqual(ScanPlanner.next(Array(wants.prefix(2)), current: nil)?.trackID, "next")
        XCTAssertNil(ScanPlanner.next([], current: "gone"))
    }

    func testARunningScanIsLeftAloneUntilSomethingMoreUrgentWaits() {
        let cued = want("cued", .deck(isPlaying: false, reach: 0))
        // The playing deck was started on because it ran short: it gets well ahead before the cued deck has its turn.
        XCTAssertEqual(ScanPlanner.next([cued, want("playing", .deck(isPlaying: true, reach: 60))], current: "playing")?.trackID, "playing")
        XCTAssertEqual(ScanPlanner.next([cued, want("playing", .deck(isPlaying: true, reach: 120))], current: "playing")?.trackID, "cued")
        // A deck that is about to run off its waveform goes first.
        XCTAssertEqual(ScanPlanner.next([cued, want("playing", .deck(isPlaying: true, reach: 10))], current: "cued")?.trackID, "playing")
        // Up next steps aside for a deck, not for a song further down the list.
        XCTAssertEqual(ScanPlanner.next([want("n0", .upNext(0)), want("n1", .upNext(1))], current: "n1")?.trackID, "n0")
        XCTAssertEqual(ScanPlanner.next([want("n1", .upNext(1)), cued], current: "n1")?.trackID, "cued")
    }

    func testRetryWaitsLongerAndGivesUp() {
        var retry = ScanRetry()
        XCTAssertTrue(retry.mayTry(now: 0))
        retry.fail(now: 0)
        XCTAssertFalse(retry.mayTry(now: 5))
        XCTAssertTrue(retry.mayTry(now: 9))
        retry.fail(now: 10)
        XCTAssertFalse(retry.mayTry(now: 50))
        XCTAssertTrue(retry.mayTry(now: 56))
        retry.fail(now: 60)
        XCTAssertFalse(retry.isGivenUp)
        retry.fail(now: 400)
        XCTAssertTrue(retry.isGivenUp, "after four failures the deck reads the song itself")
        XCTAssertFalse(retry.mayTry(now: 1200))
        XCTAssertTrue(retry.mayTry(now: 1301), "the connection may be back")
        retry.fail(now: 1301)
        XCTAssertFalse(retry.mayTry(now: 2200))
        XCTAssertTrue(retry.mayTry(now: 2202))
        var refused = ScanRetry()
        refused.refuse()
        XCTAssertFalse(refused.mayTry(now: 1e9))
        XCTAssertTrue(refused.isGivenUp)
    }

    // MARK: Index and messages

    func testIndexSurvivesARestartAndHidesOldVersions() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = ScanIndex(directory: folder)
        XCTAssertNil(index.pendingData())
        index.set(ScanRecord(duration: 100, spans: SongSpans([SongSpan(0, 99.8)]), isAnalysed: true), for: "Ryszphg43gE")
        index.set(ScanRecord(version: 0, duration: 100), for: "old")
        let data = try XCTUnwrap(index.pendingData())
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Ryszphg43gE"), "songs are filed under a hash")
        try data.write(to: index.url)
        let again = ScanIndex(directory: folder)
        XCTAssertEqual(again.record(for: "Ryszphg43gE")?.isComplete, true)
        XCTAssertNil(again.record(for: "old"))
        XCTAssertNil(again.record(for: "never"))
    }

    /// Signed in, YouTube may play the song where the scanner got its video.
    func testASongOfWhichTheDecksPlayAnotherRecordingIsLeftToThem() throws {
        let read = ScanRecord(duration: 251, spans: SongSpans([SongSpan(0, 251)]), isAnalysed: true)
        XCTAssertEqual(read.verdict(deckPlays: 250.2), .fits)
        XCTAssertEqual(read.verdict(deckPlays: 0), .fits, "it does not know yet")
        XCTAssertEqual(read.verdict(deckPlays: 238), .drop)
        let left = ScanRecord.leftToDecks(duration: 238)
        XCTAssertFalse(left.isComplete)
        XCTAssertEqual(left.verdict(deckPlays: 238.4), .fits)
        XCTAssertEqual(left.verdict(deckPlays: 251), .tryAgain)
        // It is remembered, and records written before there was such a thing still count.
        XCTAssertEqual(try JSONDecoder().decode(ScanRecord.self, from: JSONEncoder().encode(left)), left)
        let old = try XCTUnwrap(String(data: JSONEncoder().encode(read), encoding: .utf8))
        XCTAssertFalse(old.contains("isLeftToDecks"))
        XCTAssertEqual(try JSONDecoder().decode(ScanRecord.self, from: Data(old.utf8)), read)
    }

    func testForgettingHowASongSoundsKeepsWhatTheUserDidWithIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-forget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CueStore(storageURL: folder.appendingPathComponent("memory.json"))
        store.setHotCue(trackID: "a", title: "A", artist: "", cue: HotCue(slot: 0, positionSeconds: 12))
        store.setAnalysis(trackID: "a", title: "A", artist: "", analysis: TrackAnalysis(source: .offline, durationSeconds: 9))
        store.setLearnedWaveform(trackID: "a", title: "A", artist: "", slices: [WaveformSlice(low: 1, peak: 1)])
        store.forgetSound(trackID: "a")
        store.forgetSound(trackID: "never seen")
        XCTAssertNil(store.analysis(for: "a"))
        XCTAssertNil(store.memory(for: "a")?.learnedWaveform)
        XCTAssertEqual(store.memory(for: "a")?.hotCues.count, 1)
        XCTAssertNil(store.memory(for: "never seen"))
    }

    func testMessagesSurviveTheWire() throws {
        let requests: [ScanRequest] = [.scan(job: 3, videoID: "Ryszphg43gE", spans: [SongSpan(1, 2)], analyse: true), .stop, .quit,
                                       .session(cookies: [SerializableCookie(name: "a", value: "b", domain: "youtube.com", path: "/")])]
        for request in requests {
            XCTAssertEqual(try JSONDecoder().decode(ScanRequest.self, from: JSONEncoder().encode(request)), request)
        }
        let reports: [ScanReport] = [.ready(pid: 4), .columns(job: 1, first: 150, bytes: Data([1, 2, 3])), .failed(job: 1, .deaf),
                                     .analysis(job: 1, TrackAnalysis(source: .offline, durationSeconds: 9)), .outputLead(seconds: 0.25)]
        for report in reports {
            XCTAssertEqual(try JSONDecoder().decode(ScanReport.self, from: JSONEncoder().encode(report)), report)
        }
    }

    func testLinesAreSplitAcrossReadsAndRunawayLinesDropped() {
        var splitter = LineSplitter(limit: 10)
        XCTAssertEqual(splitter.add(Data("ab".utf8)), [])
        XCTAssertEqual(splitter.add(Data("c\nde\n\nf".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["abc", "de"])
        XCTAssertEqual(splitter.add(Data("g\n".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["fg"])
        XCTAssertEqual(splitter.add(Data(repeating: 65, count: 20)), [])
        XCTAssertEqual(splitter.add(Data("tail\nok\n".utf8)).map { String(decoding: $0, as: UTF8.self) }, ["ok"])
    }
}
