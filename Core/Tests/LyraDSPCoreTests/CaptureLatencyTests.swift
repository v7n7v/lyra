import XCTest
import LyraCore
@testable import LyraDSPCore

/// The capture path's delay between a stream's reported position and what the live analysers hear, and where it is
/// taken out: the live grid lies `latency x rate` earlier in song time (twice as much song at a 2x pre-scan).
@MainActor
final class CaptureLatencyTests: XCTestCase {
    private let item = QueueItem(source: .youtube(videoID: "abcdefghijk"), title: "Stream", artist: "Art", durationSeconds: 200)

    private func grid(latency: Double, rate: Double) throws -> BeatGrid {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-latency-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let estimate = LiveBeatEstimate(bpm: 120 * rate, frame: 0, beatIndexFraction: 0, confidence: 0.9)
        let service = AnalysisService(cueStore: CueStore(storageURL: url), sampleRate: 48_000,
                                      liveEstimate: { _ in estimate }, liveFrame: { _ in 0 })
        service.trackPositionProvider = { _ in 90 }
        service.trackRateProvider = { _ in rate }
        service.captureLatency = { _ in latency }
        return try XCTUnwrap(service.liveAnalysis(for: item, on: .a)?.grid)
    }

    #if os(Windows)
    func testNoLatencyKeepsTheBeatOnThePlayhead() async throws {
        let g = try grid(latency: 0, rate: 1)
        XCTAssertEqual(g.bpm, 120, accuracy: 1e-9)
        XCTAssertEqual(g.firstBeatSeconds, 0, accuracy: 1e-9)
    }
    #else
    func testNoLatencyKeepsTheBeatOnThePlayhead() throws {
        let g = try grid(latency: 0, rate: 1)
        XCTAssertEqual(g.bpm, 120, accuracy: 1e-9)
        XCTAssertEqual(g.firstBeatSeconds, 0, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testLatencyMovesTheGridBackBySongTime() async throws {
        // A beat heard now left the player 0.1 s ago: at 1x the beat is at 89.9 s, so beats fall on .4 / .9.
        XCTAssertEqual(try grid(latency: 0.1, rate: 1).firstBeatSeconds, 0.4, accuracy: 1e-9)
    }
    #else
    func testLatencyMovesTheGridBackBySongTime() throws {
        // A beat heard now left the player 0.1 s ago: at 1x the beat is at 89.9 s, so beats fall on .4 / .9.
        XCTAssertEqual(try grid(latency: 0.1, rate: 1).firstBeatSeconds, 0.4, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testAtTwiceTheSpeedTheSameDelayIsTwiceTheSong() async throws {
        // Pre-scan at 2x: 120 BPM heard is 120 BPM of song played twice as fast; 0.1 s of delay is 0.2 s of song.
        let g = try grid(latency: 0.1, rate: 2)
        XCTAssertEqual(g.bpm, 120, accuracy: 1e-9)
        XCTAssertEqual(g.firstBeatSeconds, 0.3, accuracy: 1e-9)
    }
    #else
    func testAtTwiceTheSpeedTheSameDelayIsTwiceTheSong() throws {
        // Pre-scan at 2x: 120 BPM heard is 120 BPM of song played twice as fast; 0.1 s of delay is 0.2 s of song.
        let g = try grid(latency: 0.1, rate: 2)
        XCTAssertEqual(g.bpm, 120, accuracy: 1e-9)
        XCTAssertEqual(g.firstBeatSeconds, 0.3, accuracy: 1e-9)
    }
    #endif

    /// On Bluetooth headphones a player's clock says what is heard in them, a quarter of a second behind its sound.
    func testAPlayerWhoseClockLagsItsSoundMovesTheGridForward() async throws {
        XCTAssertEqual(try grid(latency: -0.1, rate: 1).firstBeatSeconds, 0.1, accuracy: 1e-9)
        XCTAssertEqual(try grid(latency: -0.1, rate: 2).firstBeatSeconds, 0.2, accuracy: 1e-9)
    }

    /// A grid stored from a live reading before that delay was known has its beats in the wrong place.
    func testASureLiveReadingReplacesAStoredOneWithBeatsElsewhere() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-latency-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = CueStore(storageURL: url)
        func firstBeat(stored: Double, confidence: Double) throws -> Double {
            store.setAnalysis(trackID: item.trackID, title: "Stream", artist: "Art", analysis: TrackAnalysis(
                source: .live, durationSeconds: 200, grid: BeatGrid(bpm: 120, firstBeatSeconds: stored, confidence: 0.95)))
            let estimate = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: confidence)
            let service = AnalysisService(cueStore: store, sampleRate: 48_000, liveEstimate: { _ in estimate }, liveFrame: { _ in 0 })
            service.trackPositionProvider = { _ in 90 }
            service.trackRateProvider = { _ in 1 }
            return try XCTUnwrap(service.liveAnalysis(for: item, on: .a)?.grid).firstBeatSeconds
        }
        XCTAssertEqual(try firstBeat(stored: 0.25, confidence: 0.8), 0, accuracy: 1e-9)
        XCTAssertEqual(try firstBeat(stored: 0.25, confidence: 0.7), 0.25, accuracy: 1e-9, "not sure enough")
        XCTAssertEqual(try firstBeat(stored: 0.03, confidence: 0.8), 0.03, accuracy: 1e-9, "the same beats")
        XCTAssertEqual(try firstBeat(stored: 0.48, confidence: 0.8), 0.48, accuracy: 1e-9, "the same beats, a hair early")
    }

    func testTheEngineReportsTheReaderBacklogPlusTheCapturePath() {
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        let backlog = engine.captureLatencySeconds(for: .a)
        XCTAssertGreaterThan(backlog, 0.005, "the drift-compensated reader keeps a backlog")
        XCTAssertLessThan(backlog, 0.1)
        engine.setDeckMode(.a, isLocal: true)
        XCTAssertEqual(engine.captureLatencySeconds(for: .a), 0, "a local deck has no capture path")
        XCTAssertEqual(engine.captureStatus(for: .a), .idle)
    }

    func testTheDefaultCaptureStatusFollowsIsCapturing() {
        final class Fake: DeckTapSource, @unchecked Sendable {
            var capturing = false
            func isCapturing(_ deck: DeckID) -> Bool { capturing }
            func stopAll() {}
        }
        let fake = Fake()
        XCTAssertEqual(fake.captureStatus(.a), .idle)
        XCTAssertEqual(fake.upstreamLatencySeconds(.a), 0)
        fake.capturing = true
        XCTAssertEqual(fake.captureStatus(.a), DeckCaptureStatus(source: .processTap, mode: .active))
    }
}
