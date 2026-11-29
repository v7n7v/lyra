import XCTest
@testable import LyraCore

/// U6: the song table's row formatting and the rows built from search results (crate plan §3 table).
final class SongTableRowTests: XCTestCase {
    private func key(_ camelot: String) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor)
            if k.camelotNumber == number { return k }
        }
        fatalError("bad camelot")
    }

    private func record(_ id: String, bpm: Double? = 128, key camelot: String? = "8A", energy: Double? = 0.6,
                        duration: Double? = 312, lastPlayed: Date? = nil, origin: TrackOrigin? = nil) -> TrackRecord {
        TrackRecord(source: .local(path: "/music/\(id).mp3"), origin: origin, title: "Title \(id)", artist: "Artist",
                    durationSeconds: duration, bpm: bpm, key: camelot.map(key), energy: energy, lastPlayedAt: lastPlayed)
    }

    private func fit(_ difference: Double?, halving: Bool = false, tempo: TempoFitLight = .green,
                     keyLight: KeyFitLight = .fits) -> MixFitResult {
        MixFitResult(bpmDifference: difference, usesHalving: halving, tempoLight: tempo, keyLight: keyLight,
                     energyDelta: nil, score: 0.8)
    }

    // MARK: Formats

    func testBPMText() {
        XCTAssertEqual(SongTableFormat.bpmText(128), "128.0")
        XCTAssertEqual(SongTableFormat.bpmText(127.96), "128.0")
        XCTAssertEqual(SongTableFormat.bpmText(nil), "–")
        XCTAssertEqual(SongTableFormat.bpmText(0), "–")
        XCTAssertEqual(SongTableFormat.bpmText(.nan), "–")
    }

    func testDeltaTextIsSignedAndNeverMinusZero() {
        XCTAssertEqual(SongTableFormat.deltaText(fit(0.016)), "+1.6%")
        XCTAssertEqual(SongTableFormat.deltaText(fit(-0.008)), "−0.8%")
        XCTAssertEqual(SongTableFormat.deltaText(fit(0)), "0.0%")
        XCTAssertEqual(SongTableFormat.deltaText(fit(-0.0002)), "0.0%", "a tiny negative difference must not read -0.0")
        XCTAssertEqual(SongTableFormat.deltaText(fit(0.0002)), "0.0%")
        XCTAssertEqual(SongTableFormat.deltaText(fit(0.031)), "+3.1%")
    }

    func testDeltaTextShowsHalvingAndStaysEmptyWithoutAFit() {
        XCTAssertEqual(SongTableFormat.deltaText(fit(0.004, halving: true)), "÷2 +0.4%")
        XCTAssertEqual(SongTableFormat.deltaText(fit(-0.02, halving: true)), "÷2 −2.0%")
        XCTAssertEqual(SongTableFormat.deltaText(nil), "")
        XCTAssertEqual(SongTableFormat.deltaText(fit(nil, tempo: .unknown)), "")
    }

    func testTimeText() {
        XCTAssertEqual(SongTableFormat.timeText(312), "5:12")
        XCTAssertEqual(SongTableFormat.timeText(59.6), "1:00")
        XCTAssertEqual(SongTableFormat.timeText(3750), "1:02:30")
        XCTAssertEqual(SongTableFormat.timeText(0), "–")
        XCTAssertEqual(SongTableFormat.timeText(nil), "–")
        XCTAssertEqual(SongTableFormat.timeText(.infinity), "–")
    }

    func testPlayedText() {
        let now = Date()
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(-20), now: now), "just now")
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(60), now: now), "just now", "a clock skew never reads as the future")
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(-12 * 60), now: now), "12 min ago")
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(-5 * 3600), now: now), "5 h ago")
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(-30 * 3600), now: now), "yesterday")
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(-3 * 86400), now: now), "3 d ago")
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(-70 * 86400), now: now), "2 mo ago")
        XCTAssertEqual(SongTableFormat.playedText(now.addingTimeInterval(-800 * 86400), now: now), "2 y ago")
    }

    func testEnergySegments() {
        XCTAssertEqual(SongTableFormat.energySegments(nil), 0)
        XCTAssertEqual(SongTableFormat.energySegments(0), 1, "a known energy always lights one segment")
        XCTAssertEqual(SongTableFormat.energySegments(0.5), 3)
        XCTAssertEqual(SongTableFormat.energySegments(1), 5)
        XCTAssertEqual(SongTableFormat.energySegments(7), 5)
        XCTAssertEqual(SongTableFormat.energySegments(.nan), 0)
    }

    // MARK: make

    func testMakeFormatsEveryColumn() {
        let result = TrackSearchResult(record: record("a"), matchScore: 1, fit: fit(0.016, keyLight: .lifts))
        let row = SongTableRow.make(result: result, position: 3, loadedOn: .b, isPlayed: true)
        XCTAssertEqual(row.position, 3)
        XCTAssertEqual(row.loadedOn, .b)
        XCTAssertTrue(row.isPlayed)
        XCTAssertEqual(row.bpmText, "128.0")
        XCTAssertEqual(row.bpmDeltaText, "+1.6%")
        XCTAssertEqual(row.keyText, "8A")
        XCTAssertEqual(row.timeText, "5:12")
        XCTAssertEqual(row.energySegments, 3)
        XCTAssertEqual(row.sourceTag, "LIB")
        XCTAssertEqual(row.keyLight, .lifts)
        XCTAssertEqual(row.tempoLight, .green)
    }

    func testMakeWithUnknownFactsUsesDashesAndNoLights() {
        let result = TrackSearchResult(record: record("b", bpm: nil, key: nil, energy: nil, duration: nil), matchScore: 1)
        let row = SongTableRow.make(result: result, position: 1, loadedOn: nil, isPlayed: false)
        XCTAssertEqual(row.bpmText, "–")
        XCTAssertEqual(row.bpmDeltaText, "")
        XCTAssertEqual(row.keyText, "–")
        XCTAssertEqual(row.timeText, "–")
        XCTAssertEqual(row.energySegments, 0)
        XCTAssertEqual(row.tempoLight, .unknown)
        XCTAssertEqual(row.keyLight, .unknown)
    }

    func testTooltips() {
        let faster = SongTableRow.make(result: TrackSearchResult(record: record("a"), matchScore: 1, fit: fit(0.016)),
                                       position: 1, loadedOn: nil, isPlayed: false)
        XCTAssertEqual(faster.bpmDeltaHelp, "1.6 % faster than the playing song")
        let halved = SongTableRow.make(result: TrackSearchResult(record: record("a"), matchScore: 1, fit: fit(-0.01, halving: true)),
                                       position: 1, loadedOn: nil, isPlayed: false)
        XCTAssertEqual(halved.bpmDeltaHelp, "1.0 % slower than the playing song (at half or double time)")
        let none = SongTableRow.make(result: TrackSearchResult(record: record("a"), matchScore: 1), position: 1, loadedOn: nil, isPlayed: false)
        XCTAssertEqual(none.bpmDeltaHelp, "")
        XCTAssertEqual(none.keyLightHelp, "Key not compared yet")
    }

    // MARK: Context: loaded and played

    func testRowsAreNumberedFromOneInGivenOrder() {
        let results = (0..<4).map { TrackSearchResult(record: record("\($0)"), matchScore: 1) }
        let rows = SongTableRows.build(results)
        XCTAssertEqual(rows.map(\.position), [1, 2, 3, 4])
        XCTAssertEqual(rows.map(\.id), results.map(\.id))
    }

    func testLoadedDeckMarksTheRowAndNeverDimsIt() {
        let now = Date()
        let loaded = record("loaded", lastPlayed: now.addingTimeInterval(-60))
        let other = record("other", lastPlayed: now.addingTimeInterval(-60))
        let context = SongTableContext(loadedDecks: [.a: loaded.id], playedTrackIDs: [loaded.id], now: now)
        let rows = SongTableRows.build([loaded, other].map { TrackSearchResult(record: $0, matchScore: 1) }, context: context)
        XCTAssertEqual(rows[0].loadedOn, .a)
        XCTAssertFalse(rows[0].isPlayed, "a song on a deck is never dimmed")
        XCTAssertNil(rows[1].loadedOn)
        XCTAssertTrue(rows[1].isPlayed)
    }

    func testPlayedTonightWindow() {
        let now = Date()
        let context = SongTableContext(now: now)
        XCTAssertTrue(context.isPlayed(record("recent", lastPlayed: now.addingTimeInterval(-3600))))
        XCTAssertTrue(context.isPlayed(record("edge", lastPlayed: now.addingTimeInterval(-SongTableContext.tonight))))
        XCTAssertFalse(context.isPlayed(record("old", lastPlayed: now.addingTimeInterval(-SongTableContext.tonight - 60))))
        XCTAssertFalse(context.isPlayed(record("never")))
        XCTAssertFalse(context.isPlayed(record("future", lastPlayed: now.addingTimeInterval(600))))
    }

    func testPlayedFromTheQueueDims() {
        let r = record("queued")
        let context = SongTableContext(playedTrackIDs: [r.id])
        XCTAssertTrue(context.isPlayed(r))
    }

    func testSameSongOnBothDecksReadsAsA() {
        let r = record("twice")
        let context = SongTableContext(loadedDecks: [.a: r.id, .b: r.id])
        XCTAssertEqual(context.deck(of: r.id), .a)
    }

    func testTenThousandRowsBuildQuickly() {
        let results = (0..<10_000).map { TrackSearchResult(record: record("\($0)"), matchScore: 1, fit: fit(0.01)) }
        let start = Date()
        let rows = SongTableRows.build(results, context: SongTableContext(loadedDecks: [.a: "/music/5.mp3"]))
        XCTAssertEqual(rows.count, 10_000)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.0)
    }
}
