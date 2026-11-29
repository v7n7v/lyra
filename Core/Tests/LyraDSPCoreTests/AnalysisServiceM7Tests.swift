import XCTest
@testable import LyraCore
@testable import LyraDSPCore

// Split out of SongRangeAndTempoModeTests.swift (M7): the part that needs `AnalysisService`. The two private helpers
// below are copies of the ones there.

private func tempStoreURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("lyra-m7-store-\(UUID().uuidString).json")
}

private func gridAnalysis(bpm: Double = 64, first: Double = 1.0, phase: Int = 1, beats: Int? = nil,
                          duration: Double = 240, confidence: Double = 0.9) -> TrackAnalysis {
    var times: [Double]?
    if let beats {
        let spb = 60 / bpm
        times = (0..<beats).map { first + Double($0) * spb }
    }
    let grid = BeatGrid(bpm: bpm, firstBeatSeconds: first, beatsPerBar: 4, downbeatPhase: phase,
                        confidence: confidence, beatTimes: times)
    return TrackAnalysis(
        source: .offline, durationSeconds: duration, grid: grid,
        phrases: PhraseMap(phraseStartBeats: [1, 33, 65, 97], introEndBeat: 33, outroStartBeat: 97),
        key: MusicalKey(pitchClass: 9, isMinor: true, confidence: 0.8),
        energy: EnergyProfile(score: 7, curve: [0.1, 0.5, 0.9], vocalPresence: [0, 0.2, 0], curveIsPerBar: true),
        loudness: LoudnessInfo(integratedLUFS: -9.5, peakDBFS: -0.3))
}

// MARK: - AnalysisService: override and song range on read

@MainActor
final class AnalysisServiceM7Tests: XCTestCase {
    private var cleanup: [URL] = []
    override func tearDown() async throws {
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
        cleanup = []
    }

    private func makeStore() -> CueStore {
        let url = tempStoreURL()
        cleanup.append(url)
        return CueStore(storageURL: url)
    }

    private func makeService(store: CueStore, estimate: LiveBeatEstimate? = nil, frame: UInt64 = 0) -> AnalysisService {
        let service = AnalysisService(cueStore: store, sampleRate: 48_000,
                                      liveEstimate: { _ in estimate }, liveFrame: { _ in frame })
        service.trackPositionProvider = { _ in 10 }
        return service
    }

    private let item = QueueItem(source: .youtube(videoID: "vid1"), title: "T", artist: "A", durationSeconds: 240)
    private let localItem = QueueItem(source: .local(path: "/music/m7.wav"), title: "L", artist: "A", durationSeconds: 240)

    // MARK: BPM override

    func testOverrideIsAbsoluteAndTheStoreStaysRaw() {
        let store = makeStore()
        let raw = gridAnalysis(bpm: 64, first: 1.0, phase: 1)
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: raw)
        let service = makeService(store: store)

        store.setBPMOverride(trackID: item.trackID, title: "T", artist: "A", bpm: 127.5)
        let read = service.cachedAnalysis(for: item)
        XCTAssertEqual(read?.grid?.bpm ?? 0, 127.5, accuracy: 1e-12)
        XCTAssertEqual(read?.grid?.firstBeatSeconds ?? 0, raw.applyingTempoMultiplier(2).grid?.firstBeatSeconds ?? -1,
                       accuracy: 1e-12, "anchored on the x2 grid's first beat")
        XCTAssertNil(read?.grid?.beatTimes)
        XCTAssertEqual(read?.phrases, raw.applyingTempoMultiplier(2).phrases, "phrase indices follow the octave")
        XCTAssertEqual(read?.grid?.confidence, raw.grid?.confidence)

        // The x2 correction is not applied on top of the override.
        store.setTempoMultiplier(trackID: item.trackID, title: "", artist: "", multiplier: 2)
        XCTAssertEqual(service.cachedAnalysis(for: item)?.grid?.bpm ?? 0, 127.5, accuracy: 1e-12)

        XCTAssertEqual(store.analysis(for: item.trackID), raw, "stored analysis is raw")

        // Clearing the override brings the corrected analysis back.
        store.setBPMOverride(trackID: item.trackID, title: "", artist: "", bpm: nil)
        XCTAssertEqual(service.cachedAnalysis(for: item)?.grid?.bpm ?? 0, 128, accuracy: 1e-9)
    }

    #if os(Windows)
    func testAnalyzeAndLiveAnalysisReturnTheOverrideAndStoreRaw() async throws {
        let store = makeStore()
        store.setBPMOverride(trackID: item.trackID, title: "T", artist: "A", bpm: 70)
        let estimate = LiveBeatEstimate(bpm: 64, frame: 48_000, beatIndexFraction: 0, confidence: 0.9)
        let service = makeService(store: store, estimate: estimate, frame: 48_000)

        let live = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(live.grid?.bpm ?? 0, 70, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6,
                       "the tracker's tempo is stored raw")
        // A second read is not seen as a contradiction of the stored tempo.
        XCTAssertEqual(try XCTUnwrap(service.liveAnalysis(for: item, on: .a)).grid?.bpm ?? 0, 70, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6)
    }
    #else
    func testAnalyzeAndLiveAnalysisReturnTheOverrideAndStoreRaw() throws {
        let store = makeStore()
        store.setBPMOverride(trackID: item.trackID, title: "T", artist: "A", bpm: 70)
        let estimate = LiveBeatEstimate(bpm: 64, frame: 48_000, beatIndexFraction: 0, confidence: 0.9)
        let service = makeService(store: store, estimate: estimate, frame: 48_000)

        let live = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(live.grid?.bpm ?? 0, 70, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6,
                       "the tracker's tempo is stored raw")
        // A second read is not seen as a contradiction of the stored tempo.
        XCTAssertEqual(try XCTUnwrap(service.liveAnalysis(for: item, on: .a)).grid?.bpm ?? 0, 70, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6)
    }
    #endif

    func testAnalyzeReturnsTheOverrideForACachedFile() async {
        let store = makeStore()
        store.setAnalysis(trackID: localItem.trackID, title: "L", artist: "A", analysis: gridAnalysis(bpm: 100))
        store.setBPMOverride(trackID: localItem.trackID, title: "L", artist: "A", bpm: 101)
        let service = makeService(store: store)
        let result = await service.analyze(localItem)
        XCTAssertEqual(result?.grid?.bpm ?? 0, 101, accuracy: 1e-12)
        XCTAssertEqual(store.analysis(for: localItem.trackID)?.grid?.bpm ?? 0, 100, accuracy: 1e-12)
    }

    func testAnOverrideWithoutAGridGivesNoGrid() {
        let store = makeStore()
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A",
                          analysis: TrackAnalysis(source: .live, durationSeconds: 240))
        store.setBPMOverride(trackID: item.trackID, title: "T", artist: "A", bpm: 120)
        XCTAssertNil(makeService(store: store).cachedAnalysis(for: item)?.grid)
    }

    // MARK: Song range

    #if os(Windows)
    func testExplicitSongRangeIsAttachedButNeverStored() async throws {
        let store = makeStore()
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: gridAnalysis())
        store.setSongRange(trackID: item.trackID, title: "T", artist: "A",
                           range: SongRange(mixInSeconds: 12.5, mixOutSeconds: 200))
        let read = makeService(store: store).cachedAnalysis(for: item)
        XCTAssertEqual(read?.songRange, SongRange(mixInSeconds: 12.5, mixOutSeconds: 200))

        let stored = try XCTUnwrap(store.analysis(for: item.trackID))
        XCTAssertNil(stored.songRange, "the memory cache keeps raw entries")
        let json = try JSONEncoder().encode(read)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("songRange"), "never encoded")
    }
    #else
    func testExplicitSongRangeIsAttachedButNeverStored() throws {
        let store = makeStore()
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: gridAnalysis())
        store.setSongRange(trackID: item.trackID, title: "T", artist: "A",
                           range: SongRange(mixInSeconds: 12.5, mixOutSeconds: 200))
        let read = makeService(store: store).cachedAnalysis(for: item)
        XCTAssertEqual(read?.songRange, SongRange(mixInSeconds: 12.5, mixOutSeconds: 200))

        let stored = try XCTUnwrap(store.analysis(for: item.trackID))
        XCTAssertNil(stored.songRange, "the memory cache keeps raw entries")
        let json = try JSONEncoder().encode(read)
        XCTAssertFalse(String(decoding: json, as: UTF8.self).contains("songRange"), "never encoded")
    }
    #endif

    func testAHotCueInTheFirstHalfIsTheMixInHint() {
        let store = makeStore()
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: gridAnalysis(duration: 240))
        let service = makeService(store: store)
        XCTAssertNil(service.cachedAnalysis(for: item)?.songRange, "no cue, no range")

        // Slot 3 in the second half (ignored), slot 2 and slot 5 in the first half: the lowest-numbered wins.
        store.setHotCue(trackID: item.trackID, title: "T", artist: "A", cue: HotCue(slot: 0, positionSeconds: 150))
        store.setHotCue(trackID: item.trackID, title: "T", artist: "A", cue: HotCue(slot: 5, positionSeconds: 30))
        store.setHotCue(trackID: item.trackID, title: "T", artist: "A", cue: HotCue(slot: 2, positionSeconds: 64))
        XCTAssertEqual(service.cachedAnalysis(for: item)?.songRange, SongRange(mixInSeconds: 64, mixOutSeconds: nil))
    }

    func testAnExplicitMixInBeatsTheHotCueHintAndAMixOutIsKept() {
        let store = makeStore()
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: gridAnalysis(duration: 240))
        store.setHotCue(trackID: item.trackID, title: "T", artist: "A", cue: HotCue(slot: 0, positionSeconds: 30))
        let service = makeService(store: store)

        // Only a mix-out is set: the hot cue still hints the mix-in.
        store.setSongRange(trackID: item.trackID, title: "T", artist: "A", range: SongRange(mixOutSeconds: 190))
        XCTAssertEqual(service.cachedAnalysis(for: item)?.songRange, SongRange(mixInSeconds: 30, mixOutSeconds: 190))

        // An explicit mix-in wins.
        store.setSongRange(trackID: item.trackID, title: "T", artist: "A", range: SongRange(mixInSeconds: 8, mixOutSeconds: 190))
        XCTAssertEqual(service.cachedAnalysis(for: item)?.songRange, SongRange(mixInSeconds: 8, mixOutSeconds: 190))
    }

    func testResolvedRangeRules() {
        let cues = [HotCue(slot: 1, positionSeconds: 100), HotCue(slot: 4, positionSeconds: 20), HotCue(slot: 0, positionSeconds: 130)]
        // Duration 240: first half is up to 120 s. Slot 0 is at 130 (second half), so slot 1 (100 s) is the lowest eligible.
        XCTAssertEqual(SongRange.resolved(explicit: nil, hotCues: cues, durationSeconds: 240)?.mixInSeconds, 100)
        // The boundary is inclusive.
        XCTAssertEqual(SongRange.resolved(explicit: nil, hotCues: [HotCue(slot: 0, positionSeconds: 120)], durationSeconds: 240)?.mixInSeconds, 120)
        XCTAssertNil(SongRange.resolved(explicit: nil, hotCues: [HotCue(slot: 0, positionSeconds: 121)], durationSeconds: 240))
        XCTAssertNil(SongRange.resolved(explicit: nil, hotCues: cues, durationSeconds: 0), "unknown duration: no hint")
        XCTAssertNil(SongRange.resolved(explicit: nil, hotCues: [HotCue(slot: 0, positionSeconds: 0)], durationSeconds: 240),
                     "a cue at the very start says nothing")
        XCTAssertNil(SongRange.resolved(explicit: SongRange(mixInSeconds: -3, mixOutSeconds: .nan), hotCues: [], durationSeconds: 240))
        XCTAssertEqual(SongRange.resolved(explicit: SongRange(mixInSeconds: 5), hotCues: cues, durationSeconds: 240)?.mixInSeconds, 5)
    }

    func testAStreamWithOnlyAUserRangeGetsADurationOnlyAnalysisButAFileStaysNil() {
        let store = makeStore()
        store.setSongRange(trackID: item.trackID, title: "T", artist: "A", range: SongRange(mixInSeconds: 20))
        store.setSongRange(trackID: localItem.trackID, title: "L", artist: "A", range: SongRange(mixInSeconds: 20))
        let service = makeService(store: store)
        let stream = service.cachedAnalysis(for: item)
        XCTAssertEqual(stream?.songRange?.mixInSeconds, 20)
        XCTAssertNil(stream?.grid)
        XCTAssertEqual(stream?.durationSeconds, 240)
        XCTAssertNil(service.cachedAnalysis(for: localItem), "a file with no analysis must stay nil so it is analysed")
    }
}
