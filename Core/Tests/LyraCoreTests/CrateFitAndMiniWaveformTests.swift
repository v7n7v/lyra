import XCTest
@testable import LyraCore

/// Crate polish: the two table columns that showed nothing.
///  - Key: every key-fit LED was a hollow ring, even on rows in the playing song's key. The light was gated on
///    `HarmonicBadge`'s 0.5 detector confidence, which real songs almost never reach (KeyDetector's confidence is a
///    best-vs-runner-up margin: 0.02-0.3 on the bundled samples), while the column printed the key anyway.
///  - Waveform: every row showed the flat placeholder. The mini waveform was only looked up for records flagged
///    `hasWaveform`, a flag that only import analysis and learned streams set, so history entries and deck-loaded
///    local files never asked the cache that held their waveform.
final class CrateFitAndMiniWaveformTests: XCTestCase {
    private func key(_ camelot: String, confidence: Double) -> MusicalKey {
        let minor = camelot.hasSuffix("A")
        let number = Int(camelot.dropLast())!
        for pc in 0..<12 {
            let k = MusicalKey(pitchClass: pc, isMinor: minor, confidence: confidence)
            if k.camelotNumber == number { return k }
        }
        fatalError("bad camelot")
    }

    // MARK: Key fit

    func testASameKeyTrackGetsAGreenFitAgainstThePlayingReference() {
        // The screenshot's setup: deck B plays "2_starting_over" (123.9 BPM, 8A at the detector's real 0.25).
        let playing = MixFitTrack(bpm: 123.9, key: key("8A", confidence: 0.25), energy: 0.6)
        let sameKey = TrackRecord(source: .local(path: "/Music/same.wav"), origin: .library, title: "Same", artist: "",
                                  bpm: 127.9, key: key("8A", confidence: 0.02), energy: 0.7)
        let lift = TrackRecord(source: .local(path: "/Music/lift.wav"), origin: .library, title: "Lift", artist: "",
                               bpm: 124, key: key("10A", confidence: 0.2))
        let clash = TrackRecord(source: .local(path: "/Music/clash.wav"), origin: .library, title: "Clash", artist: "",
                                bpm: 124, key: key("3B", confidence: 0.3))
        let noKey = TrackRecord(source: .local(path: "/Music/nokey.wav"), origin: .library, title: "No key", artist: "",
                                bpm: 124)
        let index = TrackIndex(records: [sameKey, lift, clash, noKey])

        // The same path the table takes: the list job searches with the reference and builds the rows.
        let job = CrateListJob(index: index, source: .library, query: TrackSearchQuery(), reference: playing)
        let rows = Dictionary(uniqueKeysWithValues: job.rows().map { ($0.result.record.title, $0) })
        XCTAssertEqual(rows["Same"]?.keyLight, .fits, "a row in the playing song's key is green")
        XCTAssertEqual(rows["Same"]?.keyLightHelp, "Key fits the playing song")
        XCTAssertEqual(rows["Lift"]?.keyLight, .lifts)
        XCTAssertEqual(rows["Clash"]?.keyLight, .clashes)
        XCTAssertEqual(rows["No key"]?.keyLight, .unknown, "a missing key stays unknown")
        // The tempo difference comes from the same reference (the two always agree).
        XCTAssertEqual(rows["Same"]?.bpmDeltaText, "+3.2%")

        // An unsure key still counts for less in the best-fit score (the ranker's term), only the light is ungated.
        XCTAssertEqual(MixFit.keyTerm(from: playing.key, to: sameKey.key), MixFit.neutral)

        // Nothing playing: no reference, no light.
        let idle = CrateListJob(index: index, source: .library, query: TrackSearchQuery(), reference: nil)
        XCTAssertTrue(idle.rows().allSatisfy { $0.keyLight == .unknown && $0.bpmDeltaText.isEmpty })
    }

    func testTheReferenceDeckWhenBothPlayIsTheOneTheMixFavours() {
        // `mixFitReference(for: nil)` feeds both the delta and the key light from this one deck.
        XCTAssertEqual(HarmonicBadge.onAirDeck(playingA: true, playingB: true, gainA: 1, gainB: 0.2), .a)
        XCTAssertEqual(HarmonicBadge.onAirDeck(playingA: true, playingB: true, gainA: 0.2, gainB: 1), .b)
        XCTAssertEqual(HarmonicBadge.onAirDeck(playingA: false, playingB: true, gainA: 1, gainB: 0), .b)
        XCTAssertNil(HarmonicBadge.onAirDeck(playingA: false, playingB: false, gainA: 1, gainB: 1))
    }

    // MARK: Mini waveform source

    private func makeDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-mini-wf-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func waveform(columns: Int = 3000) -> WaveformData {
        let cols = (0..<columns).map { i -> WaveformColumn in
            let v = UInt8(truncatingIfNeeded: (i * 13) % 200) + 40
            return WaveformColumn(lowPeak: v, lowRMS: v / 2, midPeak: v / 2, midRMS: v / 4, highPeak: v / 3, highRMS: v / 6,
                                  peak: v, rms: v / 2)
        }
        return WaveformData(duration: Double(columns) / 150, columns: cols)
    }

    func testTheMiniWaveformResolvesForAnAnalysedLocalHistoryEntry() throws {
        let dir = makeDirectory()
        let file = dir.appendingPathComponent("5_flying_temple.wav")
        try Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: file)

        // The deck analysed the file: its waveform is in the one cache under the file's key.
        let cache = WaveformDiskCache(directory: dir.appendingPathComponent("Waveforms", isDirectory: true))
        let stored = waveform()
        cache.store(stored, for: try XCTUnwrap(WaveformContentHash.cacheKey(for: file)))
        let learned = LearnedWaveformStore(directory: dir.appendingPathComponent("Learned", isDirectory: true))
        let source = MiniWaveformSource(cache: cache, learned: learned, keyMemo: WaveformKeyMemo())

        // A history entry of that local file: no learned waveform, so its flag says nothing is stored.
        let entry = MixHistoryEntry(deck: .a, track: TrackMetadata(id: file.path, title: "5_flying_temple", artist: "",
                                                                   duration: 20, source: .localFile(path: file.path)))
        let record = try XCTUnwrap(TrackRecordBuilder.historyRecord(entry, memory: nil))
        XCTAssertEqual(record.origin, .history)
        XCTAssertFalse(record.hasWaveform)

        // It is looked up by the file anyway, and finds the waveform.
        XCTAssertEqual(MiniWaveformLookup.of(record), .fileCache(path: file.path))
        XCTAssertEqual(source.waveform(for: record), stored)
        // The same song as a library row resolves to the same waveform.
        let library = TrackRecordBuilder.localRecord(path: file.path)
        XCTAssertEqual(source.waveform(for: library), stored)

        // And it rasterizes into a visible RGB mini overview at the table's size.
        let data = try XCTUnwrap(source.waveform(for: record))
        let columns = data.overview(pixels: 232)
        let bitmap = WaveformTileRasterizer.bitmap(columns: columns, height: 48, style: .rgb,
                                                   tint: WaveformRGB(r: 0.62, g: 0.68, b: 0.78))
#if canImport(CoreGraphics)
        XCTAssertNotNil(bitmap.cgImage)
#endif
        var lit = 0, tall = 0
        for x in 0..<bitmap.width {
            var height = 0
            for y in 0..<bitmap.height where bitmap.pixels[(y * bitmap.width + x) * 4 + 3] > 0 { height += 1 }
            if height > 0 { lit += 1 }
            if height > 4 { tall += 1 }
        }
        XCTAssertGreaterThan(lit, bitmap.width * 9 / 10, "the overview covers the whole row")
        XCTAssertGreaterThan(tall, bitmap.width / 2, "not a flat line")

        // A file nobody analysed has nothing stored (the placeholder line).
        let other = dir.appendingPathComponent("never.wav")
        try Data(repeating: 7, count: 1000).write(to: other)
        XCTAssertNil(source.waveform(for: TrackRecordBuilder.localRecord(path: other.path)))
    }

    func testAStreamingSongUsesItsLearnedWaveform() throws {
        let dir = makeDirectory()
        let cache = WaveformDiskCache(directory: dir.appendingPathComponent("Waveforms", isDirectory: true))
        let learned = LearnedWaveformStore(directory: dir.appendingPathComponent("Learned", isDirectory: true))
        let source = MiniWaveformSource(cache: cache, learned: learned, keyMemo: WaveformKeyMemo())
        let played = TrackRecord(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "Played", artist: "")
        let never = TrackRecord(source: .youtube(videoID: "AAAAAAAAAAA"), title: "Never", artist: "")

        XCTAssertEqual(MiniWaveformLookup.of(played), .learned(trackID: "dQw4w9WgXcQ"))
        XCTAssertNil(source.waveform(for: played))
        let wf = waveform(columns: 1500)
        XCTAssertTrue(learned.store(wf, forTrackID: "dQw4w9WgXcQ"))
        XCTAssertEqual(source.waveform(for: played), wf)
        XCTAssertNil(source.waveform(for: never), "a stream never played has nothing learned")
    }

    func testAMissIsAskedAgainWhenTheRecordStartsSayingAWaveformExists() {
        let missed = Date(timeIntervalSince1970: 1_000)
        let soon = missed.addingTimeInterval(2)
        XCTAssertFalse(MiniWaveformRetry.shouldAskAgain(missedAt: missed, flaggedThen: false, flaggedNow: false, now: soon))
        XCTAssertTrue(MiniWaveformRetry.shouldAskAgain(missedAt: missed, flaggedThen: false, flaggedNow: true, now: soon),
                      "a deck load or import just stored it")
        XCTAssertFalse(MiniWaveformRetry.shouldAskAgain(missedAt: missed, flaggedThen: true, flaggedNow: true, now: soon))
        XCTAssertTrue(MiniWaveformRetry.shouldAskAgain(missedAt: missed, flaggedThen: true, flaggedNow: true,
                                                       now: missed.addingTimeInterval(MiniWaveformRetry.interval)))
    }
}
