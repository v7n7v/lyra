import XCTest
import LyraCore
@testable import LyraDSPCore

/// What a silent scan found out about a song wins over what a playing deck hears of it.
@MainActor
final class ScanResultTests: XCTestCase {
    private func column(_ v: UInt8) -> WaveformColumn {
        WaveformColumn(lowPeak: v, lowRMS: v / 2, midPeak: v, midRMS: v / 2, highPeak: v, highRMS: v / 2, peak: v, rms: v / 2)
    }

    private func bytes(_ v: UInt8, _ count: Int) -> [UInt8] {
        (0..<count).flatMap { _ in column(v).bytes }
    }

    // MARK: Waveform

    func testScannedColumnsReplaceHeardOnesAndStay() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "yt", duration: 10, existing: nil)
        learner.record(columns: [WaveformColumn](repeating: column(90), count: 30), startingAt: 1)
        learner.overlay(bytes(50, 10), first: 155)
        learner.record(columns: [WaveformColumn](repeating: column(200), count: 30), startingAt: 1)
        let level = try XCTUnwrap(learner.current).levels[0]
        XCTAssertEqual(level.column(at: 154), column(200))
        XCTAssertEqual(level.column(at: 155), column(50))
        XCTAssertEqual(level.column(at: 164), column(50))
        XCTAssertEqual(level.column(at: 165), column(200))
        XCTAssertTrue(learner.hasNewColumns)
    }

    func testStretchesOfAnEarlierScanStay() async throws {
        let first = WaveformStreamLearner()
        first.begin(trackID: "yt", duration: 10, existing: nil)
        first.overlay(bytes(50, 300), first: 0)
        first.record(columns: [column(70)], startingAt: 3)
        let stored = try XCTUnwrap(first.current)

        let second = WaveformStreamLearner()
        second.begin(trackID: "yt", duration: 10, existing: stored)
        second.keepScanned(SongSpans([SongSpan(0, 2)]))
        second.record(columns: [WaveformColumn](repeating: column(200), count: 600), startingAt: 0)
        let level = try XCTUnwrap(second.current).levels[0]
        XCTAssertEqual(level.column(at: 0), column(50))
        XCTAssertEqual(level.column(at: 299), column(50))
        XCTAssertEqual(level.column(at: 300), column(200))
        XCTAssertEqual(level.column(at: 450), column(200), "played, not scanned: replaced")
    }

    func testOverlayPastTheAnnouncedEndGrowsTheSong() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "yt", duration: 2, existing: nil)
        learner.overlay(bytes(50, 100), first: 280)
        let level = try XCTUnwrap(learner.current).levels[0]
        XCTAssertGreaterThanOrEqual(level.columnCount, 380)
        XCTAssertEqual(level.column(at: 379), column(50))
        learner.overlay([1, 2, 3], first: 0)   // less than a column
        learner.overlay(bytes(50, 1), first: -1)
        XCTAssertEqual(try XCTUnwrap(learner.current).levels[0].column(at: 0), .silent)
    }

    /// The smaller versions of the waveform (zoomed out) follow what was overlaid, whatever was published before.
    func testZoomedOutLevelsFollow() async throws {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "yt", duration: 10, existing: nil)
        _ = learner.current
        learner.overlay(bytes(50, 1500), first: 0)
        let grown = try XCTUnwrap(learner.current)
        let fresh = WaveformData(duration: 10, bytes: grown.levels[0].bytes)
        XCTAssertEqual(grown.levels.map(\.bytes), fresh.levels.map(\.bytes))
    }

    // MARK: Beat grid

    private let song = QueueItem(source: .youtube(videoID: "abcdefghijk"), title: "Song", artist: "Artist", durationSeconds: 200)

    private func service(_ grid: BeatGrid, live: LiveBeatEstimate) -> (AnalysisService, CueStore) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-scan-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = CueStore(storageURL: url)
        let service = AnalysisService(cueStore: store, sampleRate: 48_000, liveEstimate: { _ in live }, liveFrame: { _ in 0 })
        service.trackPositionProvider = { _ in 12 }
        service.adoptScan(TrackAnalysis(source: .live, durationSeconds: 200, grid: grid, phrases: PhraseMap(phraseStartBeats: [0, 32])),
                          trackID: song.trackID, title: song.title, artist: song.artist)
        return (service, store)
    }

    func testAScanCountsLikeAFileAndIsStored() async throws {
        let grid = BeatGrid(bpm: 99, firstBeatSeconds: 0.55, confidence: 0.99)
        let (service, store) = service(grid, live: LiveBeatEstimate(bpm: 105, frame: 0, beatIndexFraction: 0, confidence: 1))
        XCTAssertEqual(store.analysis(for: song.trackID)?.source, .offline)
        let used = try XCTUnwrap(service.liveAnalysis(for: song, on: .a))
        XCTAssertEqual(used.grid, grid)
        XCTAssertNotNil(used.phrases)
    }

    func testALiveReadingOfTheSameTempoVouchesForAnUnsureScan() async throws {
        let grid = BeatGrid(bpm: 154, firstBeatSeconds: 0.08, downbeatPhase: 3, confidence: 0.06)
        let (service, store) = service(grid, live: LiveBeatEstimate(bpm: 154.3, frame: 0, beatIndexFraction: 0.5, confidence: 0.9))
        let used = try XCTUnwrap(service.liveAnalysis(for: song, on: .a))
        XCTAssertEqual(used.grid?.bpm, 154)
        XCTAssertEqual(used.grid?.firstBeatSeconds, 0.08)
        XCTAssertEqual(used.grid?.downbeatPhase, 3)
        XCTAssertEqual(used.grid?.confidence, 0.9)
        XCTAssertNotNil(used.phrases)
        XCTAssertEqual(store.analysis(for: song.trackID)?.grid, grid)
    }

    func testALiveReadingOfAnotherTempoStandsInForAnUnsureScan() async throws {
        let grid = BeatGrid(bpm: 154, firstBeatSeconds: 0.08, confidence: 0.06)
        let (service, store) = service(grid, live: LiveBeatEstimate(bpm: 77, frame: 0, beatIndexFraction: 0, confidence: 0.9))
        let used = try XCTUnwrap(service.liveAnalysis(for: song, on: .a))
        XCTAssertEqual(used.grid?.bpm ?? 0, 77, accuracy: 1e-9)
        XCTAssertNil(used.phrases)
        XCTAssertEqual(store.analysis(for: song.trackID)?.grid, grid)

        let unsure = self.service(grid, live: LiveBeatEstimate(bpm: 77, frame: 0, beatIndexFraction: 0, confidence: 0.5)).0
        XCTAssertEqual(try XCTUnwrap(unsure.liveAnalysis(for: song, on: .a)).grid, grid)
    }
}
