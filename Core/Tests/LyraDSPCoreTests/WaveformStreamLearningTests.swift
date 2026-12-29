import Synchronization
import XCTest
import LyraCore
@testable import LyraDSPCore

@MainActor
final class WaveformStreamLearningTests: XCTestCase {
    private typealias S = WaveformTestSignals

    private func makeDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wflearn-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func column(_ v: UInt8) -> WaveformColumn {
        WaveformColumn(lowPeak: v, lowRMS: v / 2, midPeak: v, midRMS: v / 2, highPeak: v, highRMS: v / 2, peak: v, rms: v / 2)
    }

    // MARK: Learner

    #if os(Windows)
    func testColumnsLandOnTheSongTimeline() async throws {
        let learner = WaveformStreamLearner()
        XCTAssertNil(learner.current)
        XCTAssertNil(learner.activeTrackID)
        learner.begin(trackID: "yt-1", duration: 20, existing: nil)
        XCTAssertEqual(learner.activeTrackID, "yt-1")
        learner.record(columns: (0..<150).map { column(UInt8($0 + 10)) }, startingAt: 5.0)

        let wf = try XCTUnwrap(learner.current)
        XCTAssertEqual(wf.columnCount, 3000)
        XCTAssertEqual(wf.duration, 20)
        XCTAssertEqual(wf.levels[0].column(at: 749), .silent)
        XCTAssertEqual(wf.levels[0].column(at: 750), column(10))
        XCTAssertEqual(wf.levels[0].column(at: 899), column(159))
        XCTAssertEqual(wf.levels[0].column(at: 900), .silent)
        XCTAssertEqual(learner.coverage, 150.0 / 3000, accuracy: 1e-9)
        XCTAssertTrue(learner.hasNewColumns)
    }
    #else
    func testColumnsLandOnTheSongTimeline() throws {
        let learner = WaveformStreamLearner()
        XCTAssertNil(learner.current)
        XCTAssertNil(learner.activeTrackID)
        learner.begin(trackID: "yt-1", duration: 20, existing: nil)
        XCTAssertEqual(learner.activeTrackID, "yt-1")
        learner.record(columns: (0..<150).map { column(UInt8($0 + 10)) }, startingAt: 5.0)

        let wf = try XCTUnwrap(learner.current)
        XCTAssertEqual(wf.columnCount, 3000)
        XCTAssertEqual(wf.duration, 20)
        XCTAssertEqual(wf.levels[0].column(at: 749), .silent)
        XCTAssertEqual(wf.levels[0].column(at: 750), column(10))
        XCTAssertEqual(wf.levels[0].column(at: 899), column(159))
        XCTAssertEqual(wf.levels[0].column(at: 900), .silent)
        XCTAssertEqual(learner.coverage, 150.0 / 3000, accuracy: 1e-9)
        XCTAssertTrue(learner.hasNewColumns)
    }
    #endif

    #if os(Windows)
    func testHearingAPositionAgainReplacesItButSilenceNeverErasesIt() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 10, existing: nil)
        learner.record(columns: [column(100), column(100)], startingAt: 1.0)
        learner.record(columns: [column(140)], startingAt: 1.0)
        learner.record(columns: [.silent, .silent], startingAt: 1.0)      // a pause or a buffering gap
        let wf = try XCTUnwrap(learner.current)
        XCTAssertEqual(wf.levels[0].column(at: 150), column(140))
        XCTAssertEqual(wf.levels[0].column(at: 151), column(100))
    }
    #else
    func testHearingAPositionAgainReplacesItButSilenceNeverErasesIt() throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 10, existing: nil)
        learner.record(columns: [column(100), column(100)], startingAt: 1.0)
        learner.record(columns: [column(140)], startingAt: 1.0)
        learner.record(columns: [.silent, .silent], startingAt: 1.0)      // a pause or a buffering gap
        let wf = try XCTUnwrap(learner.current)
        XCTAssertEqual(wf.levels[0].column(at: 150), column(140))
        XCTAssertEqual(wf.levels[0].column(at: 151), column(100))
    }
    #endif

    #if os(Windows)
    func testCurrentIsRebuiltOnlyWhenSomethingChanged() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 10, existing: nil)
        learner.record(columns: [column(60)], startingAt: 2)
        let a = try XCTUnwrap(learner.current)
        learner.record(columns: [column(60)], startingAt: 2)             // the same value again
        XCTAssertEqual(learner.current, a)
        learner.record(columns: [column(70)], startingAt: 2)
        XCTAssertNotEqual(learner.current, a)
    }
    #else
    func testCurrentIsRebuiltOnlyWhenSomethingChanged() throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 10, existing: nil)
        learner.record(columns: [column(60)], startingAt: 2)
        let a = try XCTUnwrap(learner.current)
        learner.record(columns: [column(60)], startingAt: 2)             // the same value again
        XCTAssertEqual(learner.current, a)
        learner.record(columns: [column(70)], startingAt: 2)
        XCTAssertNotEqual(learner.current, a)
    }
    #endif

    #if os(Windows)
    func testResumingOnTopOfAnEarlierWaveformKeepsAndExtendsIt() async throws {
        let first = WaveformStreamLearner()
        first.begin(trackID: "t", duration: 10, existing: nil)
        first.record(columns: (0..<300).map { _ in column(80) }, startingAt: 0)
        let saved = try XCTUnwrap(first.finish())
        XCTAssertNil(first.current)

        let second = WaveformStreamLearner()
        second.begin(trackID: "t", duration: 10, existing: saved)
        XCTAssertEqual(second.current, saved)
        XCTAssertFalse(second.hasNewColumns, "nothing new yet")
        XCTAssertNil(second.finish(), "listening to a fully learned song again changes nothing")

        second.begin(trackID: "t", duration: 10, existing: saved)
        second.record(columns: (0..<150).map { _ in column(90) }, startingAt: 4)
        let extended = try XCTUnwrap(second.finish())
        XCTAssertEqual(extended.levels[0].column(at: 10), column(80), "the first listen is kept")
        XCTAssertEqual(extended.levels[0].column(at: 700), column(90))
        XCTAssertEqual(extended.levels[0].column(at: 1000), .silent)
    }
    #else
    func testResumingOnTopOfAnEarlierWaveformKeepsAndExtendsIt() throws {
        let first = WaveformStreamLearner()
        first.begin(trackID: "t", duration: 10, existing: nil)
        first.record(columns: (0..<300).map { _ in column(80) }, startingAt: 0)
        let saved = try XCTUnwrap(first.finish())
        XCTAssertNil(first.current)

        let second = WaveformStreamLearner()
        second.begin(trackID: "t", duration: 10, existing: saved)
        XCTAssertEqual(second.current, saved)
        XCTAssertFalse(second.hasNewColumns, "nothing new yet")
        XCTAssertNil(second.finish(), "listening to a fully learned song again changes nothing")

        second.begin(trackID: "t", duration: 10, existing: saved)
        second.record(columns: (0..<150).map { _ in column(90) }, startingAt: 4)
        let extended = try XCTUnwrap(second.finish())
        XCTAssertEqual(extended.levels[0].column(at: 10), column(80), "the first listen is kept")
        XCTAssertEqual(extended.levels[0].column(at: 700), column(90))
        XCTAssertEqual(extended.levels[0].column(at: 1000), .silent)
    }
    #endif

    #if os(Windows)
    func testAStreamLongerThanAnnouncedGrowsTheWaveform() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 0, existing: nil)           // length not known yet
        learner.record(columns: [column(50)], startingAt: 30)
        let wf = try XCTUnwrap(learner.current)
        XCTAssertGreaterThanOrEqual(wf.columnCount, 4501)
        XCTAssertEqual(wf.levels[0].column(at: 4500), column(50))

        learner.begin(trackID: "t", duration: 4, existing: nil)
        learner.record(columns: [column(50)], startingAt: 40)
        XCTAssertEqual(learner.current?.levels[0].column(at: 6000), column(50))
    }
    #else
    func testAStreamLongerThanAnnouncedGrowsTheWaveform() throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 0, existing: nil)           // length not known yet
        learner.record(columns: [column(50)], startingAt: 30)
        let wf = try XCTUnwrap(learner.current)
        XCTAssertGreaterThanOrEqual(wf.columnCount, 4501)
        XCTAssertEqual(wf.levels[0].column(at: 4500), column(50))

        learner.begin(trackID: "t", duration: 4, existing: nil)
        learner.record(columns: [column(50)], startingAt: 40)
        XCTAssertEqual(learner.current?.levels[0].column(at: 6000), column(50))
    }
    #endif

    func testBadInputIsIgnored() {
        let learner = WaveformStreamLearner()
        learner.record(columns: [column(5)], startingAt: 1)               // before begin
        XCTAssertNil(learner.current)
        learner.begin(trackID: "t", duration: 5, existing: nil)
        learner.record(columns: [], startingAt: 1)
        learner.record(columns: [column(5)], startingAt: .nan)
        learner.record(columns: [column(5)], startingAt: -10)             // before the song starts
        learner.record(columns: [column(5), column(6)], startingAt: -1.0 / 150)   // only the second is inside
        XCTAssertEqual(learner.current?.levels[0].column(at: 0), column(6))
        XCTAssertNil(WaveformStreamLearner().finish())
    }

    /// A deck's clock runs on for a moment after a song has ended: what it hears then is no part of the song.
    func testSoundJustPastTheEndDoesNotMakeTheSongLonger() {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 20, existing: nil)
        learner.record(columns: (0..<150).map { _ in column(40) }, startingAt: 19.5)
        for _ in 0..<5 { learner.record(columns: (0..<100).map { _ in column(9) }, startingAt: 21.3) }   // played to its end five times
        XCTAssertEqual(learner.current?.columnCount, 3000)
        XCTAssertEqual(learner.current?.duration, 20)
        XCTAssertEqual(learner.current?.levels[0].column(at: 2999), column(40))
        XCTAssertEqual(learner.finish()?.columnCount, 3000)
    }

    func testASongLongerThanAnnouncedGrowsAndLosesNothing() {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 5, existing: nil)
        for batch in 0..<100 {
            learner.record(columns: (0..<15).map { column(UInt8(20 + (batch * 15 + $0) % 200)) }, startingAt: Double(batch) / 10)
        }
        XCTAssertGreaterThanOrEqual(learner.current?.columnCount ?? 0, 1500)
        XCTAssertEqual((0..<1500).first { learner.current?.levels[0].column(at: $0) != column(UInt8(20 + $0 % 200)) }, nil)
    }

    func testAnEmptyEndStoredEarlierIsCutOff() {
        func stored(sound: Range<Int>, of count: Int) -> WaveformData {
            WaveformData(duration: Double(count) / 150, columns: (0..<count).map { sound.contains($0) ? column(50) : .silent })
        }
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 20, existing: stored(sound: 0..<3010, of: 3525))
        XCTAssertEqual(learner.current?.columnCount, 3000)
        XCTAssertEqual(learner.current?.duration, 20)
        XCTAssertEqual(learner.coverage, 1)
        // A length that is far too short (an advert's) never cuts off what was heard.
        learner.begin(trackID: "t", duration: 5, existing: stored(sound: 0..<3000, of: 3000))
        XCTAssertEqual(learner.current?.columnCount, 3000)
        XCTAssertEqual(learner.current?.duration, 20)
    }

    func testMarkPersistedKeepsLearningGoing() {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 5, existing: nil)
        learner.record(columns: [column(5)], startingAt: 1)
        XCTAssertTrue(learner.hasNewColumns)
        learner.markPersisted()
        XCTAssertFalse(learner.hasNewColumns)
        XCTAssertNotNil(learner.current)
        learner.record(columns: [column(7)], startingAt: 2)
        XCTAssertTrue(learner.hasNewColumns)
        XCTAssertEqual(learner.activeTrackID, "t")
    }

    #if os(Windows)
    func testBeginningAnotherTrackDropsTheFirst() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "one", duration: 5, existing: nil)
        learner.record(columns: [column(5)], startingAt: 1)
        learner.begin(trackID: "two", duration: 5, existing: nil)
        XCTAssertEqual(learner.activeTrackID, "two")
        XCTAssertEqual(learner.coverage, 0)
        XCTAssertFalse(learner.hasNewColumns)
    }
    #else
    func testBeginningAnotherTrackDropsTheFirst() throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "one", duration: 5, existing: nil)
        learner.record(columns: [column(5)], startingAt: 1)
        learner.begin(trackID: "two", duration: 5, existing: nil)
        XCTAssertEqual(learner.activeTrackID, "two")
        XCTAssertEqual(learner.coverage, 0)
        XCTAssertFalse(learner.hasNewColumns)
    }
    #endif

    // MARK: Learned store

    #if os(Windows)
    func testLearnedWaveformsRoundTripAndContainNoAudio() async throws {
        let dir = makeDirectory()
        let store = LearnedWaveformStore(directory: dir)
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "yt-abc", duration: 60, existing: nil)
        learner.record(columns: (0..<9000).map { column(UInt8($0 % 200 + 1)) }, startingAt: 0)
        let wf = try XCTUnwrap(learner.finish())

        XCTAssertFalse(store.hasWaveform(forTrackID: "yt-abc"))
        XCTAssertTrue(store.store(wf, forTrackID: "yt-abc"))
        XCTAssertTrue(store.hasWaveform(forTrackID: "yt-abc"))
        XCTAssertEqual(LearnedWaveformStore(directory: dir).waveform(forTrackID: "yt-abc"), wf)
        XCTAssertNil(store.waveform(forTrackID: "other"))

        // Only analysis columns reach the disk: a minute of audio is 11.5 MB at 48 kHz, its columns 72 KB.
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        XCTAssertEqual(files.count, 1)
        let size = try XCTUnwrap(files.first?.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertEqual(size, 26 + 9000 * 8)
    }
    #else
    func testLearnedWaveformsRoundTripAndContainNoAudio() throws {
        let dir = makeDirectory()
        let store = LearnedWaveformStore(directory: dir)
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "yt-abc", duration: 60, existing: nil)
        learner.record(columns: (0..<9000).map { column(UInt8($0 % 200 + 1)) }, startingAt: 0)
        let wf = try XCTUnwrap(learner.finish())

        XCTAssertFalse(store.hasWaveform(forTrackID: "yt-abc"))
        XCTAssertTrue(store.store(wf, forTrackID: "yt-abc"))
        XCTAssertTrue(store.hasWaveform(forTrackID: "yt-abc"))
        XCTAssertEqual(LearnedWaveformStore(directory: dir).waveform(forTrackID: "yt-abc"), wf)
        XCTAssertNil(store.waveform(forTrackID: "other"))

        // Only analysis columns reach the disk: a minute of audio is 11.5 MB at 48 kHz, its columns 72 KB.
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])
        XCTAssertEqual(files.count, 1)
        let size = try XCTUnwrap(files.first?.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertEqual(size, 26 + 9000 * 8)
    }
    #endif

    #if os(Windows)
    func testTrackIDsNeverAppearInFileNames() async throws {
        let dir = makeDirectory()
        let store = LearnedWaveformStore(directory: dir)
        let wf = WaveformData(duration: 2, columns: [column(9), column(9)])
        for id in ["../../../etc/passwd", "ytm:Ünïcode 🎵 title", "a/b\\c", String(repeating: "x", count: 5000)] {
            XCTAssertTrue(store.store(wf, forTrackID: id))
            XCTAssertEqual(store.waveform(forTrackID: id), wf)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.count, 4)
        for name in names {
            XCTAssertTrue(name.range(of: "^[0-9a-f]{64}-v\\d+\\.lywf$", options: .regularExpression) != nil, name)
        }
        XCTAssertFalse(store.store(wf, forTrackID: ""))
        XCTAssertFalse(store.store(.empty, forTrackID: "x"))
    }
    #else
    func testTrackIDsNeverAppearInFileNames() throws {
        let dir = makeDirectory()
        let store = LearnedWaveformStore(directory: dir)
        let wf = WaveformData(duration: 2, columns: [column(9), column(9)])
        for id in ["../../../etc/passwd", "ytm:Ünïcode 🎵 title", "a/b\\c", String(repeating: "x", count: 5000)] {
            XCTAssertTrue(store.store(wf, forTrackID: id))
            XCTAssertEqual(store.waveform(forTrackID: id), wf)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertEqual(names.count, 4)
        for name in names {
            XCTAssertTrue(name.range(of: "^[0-9a-f]{64}-v\\d+\\.lywf$", options: .regularExpression) != nil, name)
        }
        XCTAssertFalse(store.store(wf, forTrackID: ""))
        XCTAssertFalse(store.store(.empty, forTrackID: "x"))
    }
    #endif

    #if os(Windows)
    func testLearnedStoreTrimsLeastRecentlyUsed() async throws {
        let dir = makeDirectory()
        let wf = WaveformData(duration: 20, columns: (0..<3000).map { column(UInt8($0 % 100 + 1)) })
        let size = Int64(wf.serialized().count)
        let store = LearnedWaveformStore(directory: dir, limitBytes: 2 * size + 50)
        for (n, id) in ["a", "b", "c"].enumerated() {
            store.store(wf, forTrackID: id)
            let file = dir.appendingPathComponent(LearnedWaveformStore.fileName(forTrackID: id)).path
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(n - 5) * 60)], ofItemAtPath: file)
        }
        // Storing "c" pushed the store past its cap: the least recently used ("a" or "b", whichever was older at that
        // moment) is gone, and the total is within the cap.
        XCTAssertLessThanOrEqual(store.totalBytes(), 2 * size + 50)
        XCTAssertTrue(store.hasWaveform(forTrackID: "c"))
    }
    #else
    func testLearnedStoreTrimsLeastRecentlyUsed() throws {
        let dir = makeDirectory()
        let wf = WaveformData(duration: 20, columns: (0..<3000).map { column(UInt8($0 % 100 + 1)) })
        let size = Int64(wf.serialized().count)
        let store = LearnedWaveformStore(directory: dir, limitBytes: 2 * size + 50)
        for (n, id) in ["a", "b", "c"].enumerated() {
            store.store(wf, forTrackID: id)
            let file = dir.appendingPathComponent(LearnedWaveformStore.fileName(forTrackID: id)).path
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(Double(n - 5) * 60)], ofItemAtPath: file)
        }
        // Storing "c" pushed the store past its cap: the least recently used ("a" or "b", whichever was older at that
        // moment) is gone, and the total is within the cap.
        XCTAssertLessThanOrEqual(store.totalBytes(), 2 * size + 50)
        XCTAssertTrue(store.hasWaveform(forTrackID: "c"))
    }
    #endif

    // MARK: Migration from 360 slices

    func testMigrationInterpolatesBetweenSlicesInsteadOfStepping() {
        let slices = (0..<360).map { WaveformSlice(low: 0.1 + 0.8 * Float($0) / 359, mid: 0.5, high: 0.2, peak: 0.9) }
        let wf = LearnedWaveformMigration.waveform(fromLegacySlices: slices, duration: 240)
        XCTAssertEqual(wf.columnCount, 36_000)
        var previous: UInt8 = 0
        var distinct = Set<UInt8>()
        for i in 0..<wf.columnCount {
            let v = wf.levels[0].column(at: i).lowRMS
            XCTAssertGreaterThanOrEqual(v, previous, "a rising ramp must not wobble (column \(i))")
            previous = v
            distinct.insert(v)
        }
        XCTAssertGreaterThan(distinct.count, 100, "smoothly varying, not 360 steps of 100 identical columns")
        let c = wf.levels[0].column(at: 18_000)
        XCTAssertEqual(c.midRMS, WaveformData.encode(0.5))
        XCTAssertEqual(c.highRMS, WaveformData.encode(0.2))
        XCTAssertEqual(c.peak, WaveformData.encode(0.9))
        XCTAssertGreaterThanOrEqual(c.midPeak, c.midRMS)
        XCTAssertGreaterThanOrEqual(c.peak, c.rms)
    }

    func testMigrationLeavesUnlearnedPartsSilentAndSharp() {
        var slices = [WaveformSlice](repeating: WaveformSlice(), count: 360)
        for i in 100..<200 { slices[i] = WaveformSlice(low: 0.6, mid: 0.4, high: 0.3, peak: 0.8) }
        let wf = LearnedWaveformMigration.waveform(fromLegacySlices: slices, duration: 360)
        // One slice is one second; slice 100 starts at column 15_000.
        XCTAssertEqual(wf.levels[0].column(at: 14_000), .silent)
        XCTAssertEqual(wf.levels[0].column(at: 15_001).lowRMS, WaveformData.encode(0.6), "no fade into the gap")
        XCTAssertEqual(wf.levels[0].column(at: 29_999).lowRMS, WaveformData.encode(0.6))
        XCTAssertEqual(wf.levels[0].column(at: 30_100), .silent)
        XCTAssertEqual(wf.levels[0].column(at: 52_000), .silent)
    }

    func testMigrationKeepsTheLegacyBandMeaning() {
        let slices = [WaveformSlice(low: 0.7, mid: 0.0, high: 0.0, peak: 0.7)]
        let wf = LearnedWaveformMigration.waveform(fromLegacySlices: slices, duration: 4)
        let c = wf.levels[0].column(at: 10)
        XCTAssertEqual(c.lowRMS, WaveformData.encode(0.7))
        XCTAssertEqual(c.midRMS, 0)
        XCTAssertEqual(c.highRMS, 0)
        XCTAssertEqual(c.peak, WaveformData.encode(0.7))
    }

    func testMigrationHandlesOddInputs() {
        XCTAssertTrue(LearnedWaveformMigration.waveform(fromLegacySlices: [WaveformSlice()], duration: 0).isEmpty)
        XCTAssertTrue(LearnedWaveformMigration.waveform(fromLegacySlices: [WaveformSlice()], duration: .nan).isEmpty)
        XCTAssertTrue(LearnedWaveformMigration.waveform(fromLegacySlices: [], duration: 100).isEmpty)
        let one = LearnedWaveformMigration.waveform(fromLegacySlices: [WaveformSlice(low: 0.3, mid: 0.3, high: 0.3, peak: 0.5)], duration: 7)
        XCTAssertEqual(one.columnCount, 1050)
        XCTAssertEqual(one.levels[0].column(at: 1049).midRMS, WaveformData.encode(0.3))
        // Other slice counts than 360 (older builds, short learned stubs) are fine too.
        let sixtyFour = (0..<64).map { WaveformSlice(low: Float($0) / 64, mid: 0.4, high: 0.1, peak: 0.6) }
        XCTAssertEqual(LearnedWaveformMigration.waveform(fromLegacySlices: sixtyFour, duration: 100).columnCount, 15_000)
    }

    #if os(Windows)
    func testLegacySummaryRoundTripsTheShapeOfAFullWaveform() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 120, existing: nil)
        // Quiet first half, loud second half, bass first then highs.
        let cols = (0..<18_000).map { i -> WaveformColumn in
            i < 9000 ? WaveformColumn(lowPeak: 120, lowRMS: 100, midPeak: 30, midRMS: 20, highPeak: 10, highRMS: 5, peak: 120, rms: 100)
                     : WaveformColumn(lowPeak: 40, lowRMS: 30, midPeak: 100, midRMS: 90, highPeak: 200, highRMS: 180, peak: 200, rms: 180)
        }
        learner.record(columns: cols, startingAt: 0)
        let wf = try XCTUnwrap(learner.finish())
        let summary = LearnedWaveformMigration.legacySlices(from: wf)
        XCTAssertEqual(summary.count, 360)
        XCTAssertGreaterThan(summary[10].low, summary[10].high)
        XCTAssertGreaterThan(summary[300].high, summary[300].low)
        XCTAssertGreaterThan(summary[300].peak, summary[10].peak)
        XCTAssertTrue(summary.allSatisfy { $0.low >= 0 && $0.low <= 1 && $0.mid <= 1 && $0.high <= 1 && $0.peak <= 1 })
        XCTAssertTrue(LearnedWaveformMigration.legacySlices(from: .empty).isEmpty)
        // And the summary migrates back into a waveform with the same two halves.
        let back = LearnedWaveformMigration.waveform(fromLegacySlices: summary, duration: 120)
        XCTAssertGreaterThan(back.levels[0].column(at: 2000).lowRMS, back.levels[0].column(at: 2000).highRMS)
        XCTAssertGreaterThan(back.levels[0].column(at: 16_000).highRMS, back.levels[0].column(at: 16_000).lowRMS)
    }
    #else
    func testLegacySummaryRoundTripsTheShapeOfAFullWaveform() throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 120, existing: nil)
        // Quiet first half, loud second half, bass first then highs.
        let cols = (0..<18_000).map { i -> WaveformColumn in
            i < 9000 ? WaveformColumn(lowPeak: 120, lowRMS: 100, midPeak: 30, midRMS: 20, highPeak: 10, highRMS: 5, peak: 120, rms: 100)
                     : WaveformColumn(lowPeak: 40, lowRMS: 30, midPeak: 100, midRMS: 90, highPeak: 200, highRMS: 180, peak: 200, rms: 180)
        }
        learner.record(columns: cols, startingAt: 0)
        let wf = try XCTUnwrap(learner.finish())
        let summary = LearnedWaveformMigration.legacySlices(from: wf)
        XCTAssertEqual(summary.count, 360)
        XCTAssertGreaterThan(summary[10].low, summary[10].high)
        XCTAssertGreaterThan(summary[300].high, summary[300].low)
        XCTAssertGreaterThan(summary[300].peak, summary[10].peak)
        XCTAssertTrue(summary.allSatisfy { $0.low >= 0 && $0.low <= 1 && $0.mid <= 1 && $0.high <= 1 && $0.peak <= 1 })
        XCTAssertTrue(LearnedWaveformMigration.legacySlices(from: .empty).isEmpty)
        // And the summary migrates back into a waveform with the same two halves.
        let back = LearnedWaveformMigration.waveform(fromLegacySlices: summary, duration: 120)
        XCTAssertGreaterThan(back.levels[0].column(at: 2000).lowRMS, back.levels[0].column(at: 2000).highRMS)
        XCTAssertGreaterThan(back.levels[0].column(at: 16_000).highRMS, back.levels[0].column(at: 16_000).lowRMS)
    }
    #endif

    #if os(Windows)
    func testTheLibraryFileKeepsItsLearnedFlagThroughTheNewFormat() async throws {
        let dir = makeDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("library_memory.json")
        // A file written before the overhaul: a 360-slice learnedWaveform and nothing else new.
        let old = """
        {"tracks":{"yt-old":{"trackID":"yt-old","title":"Old","artist":"A","hotCues":{},"trimDB":0,"lastPlayed":"2026-01-01T00:00:00Z",
        "learnedWaveform":[{"low":0.2,"mid":0.4,"high":0.1,"peak":0.5},{"low":0.3,"mid":0.4,"high":0.2,"peak":0.6}]}},"history":[]}
        """
        try Data(old.utf8).write(to: file)
        let store = CueStore(storageURL: file)
        let memory = try XCTUnwrap(store.memory(for: "yt-old"))
        XCTAssertTrue(memory.hasLearnedWaveform)
        let slices = try XCTUnwrap(memory.learnedWaveform)
        XCTAssertEqual(LearnedWaveformMigration.waveform(fromLegacySlices: slices, duration: 30).columnCount, 4500)

        // A newly learned waveform stores its summary: the flag stays true and the file stays small.
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "yt-new", duration: 200, existing: nil)
        learner.record(columns: (0..<30_000).map { _ in column(100) }, startingAt: 0)
        let wf = try XCTUnwrap(learner.finish())
        store.setLearnedWaveform(trackID: "yt-new", title: "New", artist: "B", slices: LearnedWaveformMigration.legacySlices(from: wf))
        let reopened = CueStore(storageURL: file)
        XCTAssertTrue(try XCTUnwrap(reopened.memory(for: "yt-new")).hasLearnedWaveform)
        XCTAssertTrue(try XCTUnwrap(reopened.memory(for: "yt-old")).hasLearnedWaveform)
        let bytes = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertLessThan(bytes, 60_000, "the library file holds 360-slice summaries, not 290 KB waveforms")
    }
    #else
    func testTheLibraryFileKeepsItsLearnedFlagThroughTheNewFormat() throws {
        let dir = makeDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("library_memory.json")
        // A file written before the overhaul: a 360-slice learnedWaveform and nothing else new.
        let old = """
        {"tracks":{"yt-old":{"trackID":"yt-old","title":"Old","artist":"A","hotCues":{},"trimDB":0,"lastPlayed":"2026-01-01T00:00:00Z",
        "learnedWaveform":[{"low":0.2,"mid":0.4,"high":0.1,"peak":0.5},{"low":0.3,"mid":0.4,"high":0.2,"peak":0.6}]}},"history":[]}
        """
        try Data(old.utf8).write(to: file)
        let store = CueStore(storageURL: file)
        let memory = try XCTUnwrap(store.memory(for: "yt-old"))
        XCTAssertTrue(memory.hasLearnedWaveform)
        let slices = try XCTUnwrap(memory.learnedWaveform)
        XCTAssertEqual(LearnedWaveformMigration.waveform(fromLegacySlices: slices, duration: 30).columnCount, 4500)

        // A newly learned waveform stores its summary: the flag stays true and the file stays small.
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "yt-new", duration: 200, existing: nil)
        learner.record(columns: (0..<30_000).map { _ in column(100) }, startingAt: 0)
        let wf = try XCTUnwrap(learner.finish())
        store.setLearnedWaveform(trackID: "yt-new", title: "New", artist: "B", slices: LearnedWaveformMigration.legacySlices(from: wf))
        let reopened = CueStore(storageURL: file)
        XCTAssertTrue(try XCTUnwrap(reopened.memory(for: "yt-new")).hasLearnedWaveform)
        XCTAssertTrue(try XCTUnwrap(reopened.memory(for: "yt-old")).hasLearnedWaveform)
        let bytes = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int)
        XCTAssertLessThan(bytes, 60_000, "the library file holds 360-slice summaries, not 290 KB waveforms")
    }
    #endif
}
