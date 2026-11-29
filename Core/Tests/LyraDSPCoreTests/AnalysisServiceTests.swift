import XCTest
import LyraCore
@testable import LyraDSPCore

// B1 tests: TrackAnalyzer, AnalysisService, CueStore/TrackMemory persistence.
// All audio is synthesized and written to temp files; no fixtures.

// MARK: - Helpers

private enum TestAudio {
    static let tempo = 124.0
    static let firstBeat = 0.37

    /// Kick on every beat, offbeat hats, a sustained C major pad with a C bass.
    /// Mono samples at `sampleRate`.
    static func track(seconds: Double, sampleRate: Double) -> [Float] {
        let count = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: count)
        let spb = 60.0 / tempo
        let pad: [(Double, Float)] = [(65.41, 0.10), (130.81, 0.05), (261.63, 0.05), (329.63, 0.05), (392.0, 0.05)]
        for i in 0..<count {
            let t = Double(i) / sampleRate
            var v: Float = 0
            for (f, a) in pad { v += a * Float(sin(2 * Double.pi * f * t)) }
            out[i] = v
        }
        var seed: UInt32 = 12345
        var beat = 0
        while true {
            let start = Int((firstBeat + Double(beat) * spb) * sampleRate)
            if start >= count { break }
            let kickLen = min(Int(0.18 * sampleRate), count - start)
            for j in 0..<kickLen {
                let t = Double(j) / sampleRate
                let env = Float(exp(-t * 22))
                out[start + j] += 0.7 * env * Float(sin(2 * Double.pi * (52 + 70 * exp(-t * 40)) * t))
            }
            let hat = start + Int(spb / 2 * sampleRate)
            let hatLen = min(Int(0.03 * sampleRate), max(0, count - hat))
            for j in 0..<hatLen {
                seed = seed &* 1664525 &+ 1013904223
                let noise = Float(Int32(bitPattern: seed)) / Float(Int32.max)
                out[hat + j] += 0.12 * noise * Float(exp(-Double(j) / (0.008 * sampleRate)))
            }
            beat += 1
        }
        return out
    }

    /// Writes a stereo 32-bit float WAV to a fresh temp file.
    static func writeWAV(_ mono: [Float], sampleRate: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-b1-\(UUID().uuidString).wav")
        try WAVFixtureWriter.writeStereo(mono: mono, sampleRate: sampleRate, to: url)
        return url
    }

    static func interleaved(_ mono: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: mono.count * 2)
        for i in 0..<mono.count { out[2 * i] = mono[i]; out[2 * i + 1] = mono[i] }
        return out
    }
}

private func tempStoreURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b1-store-\(UUID().uuidString).json")
}

@MainActor
private func makeService(store: CueStore,
                         estimate: LiveBeatEstimate? = nil,
                         frame: UInt64 = 0) -> AnalysisService {
    AnalysisService(cueStore: store, sampleRate: 48_000,
                    liveEstimate: { _ in estimate }, liveFrame: { _ in frame })
}

// MARK: - TrackAnalyzer

final class TrackAnalyzerTests: XCTestCase {
    func testAnalyzesSyntheticTrackAtNonEngineRate() {
        let sr = 44_100.0
        let mono = TestAudio.track(seconds: 24, sampleRate: sr)
        let analysis = TrackAnalyzer.analyze(interleaved: TestAudio.interleaved(mono), frameCount: mono.count, sampleRate: sr)

        XCTAssertEqual(analysis.version, TrackAnalysis.currentVersion)
        XCTAssertEqual(analysis.source, .offline)
        XCTAssertEqual(analysis.durationSeconds, 24, accuracy: 0.01)
        let grid = try? XCTUnwrap(analysis.grid)
        XCTAssertEqual(grid?.bpm ?? 0, TestAudio.tempo, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(grid?.confidence ?? 0, BeatGrid.minimumConfidenceForBeatmatch)
        XCTAssertNotNil(analysis.phrases, "a phrase map accompanies a grid")
        XCTAssertNotNil(analysis.energy)
        XCTAssertNotNil(analysis.key, "24 s is long enough for key detection")
        XCTAssertNotNil(analysis.loudness)
        if let l = analysis.loudness {
            XCTAssertTrue(l.integratedLUFS.isFinite)
            XCTAssertLessThan(l.integratedLUFS, 0)
            XCTAssertGreaterThan(l.integratedLUFS, -40)
        }
    }

    func testEmptyAndInvalidInputReturnBareAnalysis() {
        let empty = TrackAnalyzer.analyze(interleaved: [], frameCount: 0, sampleRate: 48_000)
        XCTAssertEqual(empty.durationSeconds, 0)
        XCTAssertNil(empty.grid)
        XCTAssertNil(empty.loudness)
        let badRate = TrackAnalyzer.analyze(interleaved: [0, 0, 0, 0], frameCount: 2, sampleRate: 0)
        XCTAssertNil(badRate.grid)
        // frameCount larger than the buffer is clamped, not trusted.
        let short = TrackAnalyzer.analyze(interleaved: [Float](repeating: 0, count: 2000), frameCount: 10_000_000, sampleRate: 48_000)
        XCTAssertEqual(short.durationSeconds, 1000.0 / 48_000.0, accuracy: 1e-9)
    }

    func testShortSilentTrackDoesNotCrash() {
        let analysis = TrackAnalyzer.analyze(interleaved: [Float](repeating: 0, count: 48_000 * 2 * 3),
                                             frameCount: 48_000 * 3, sampleRate: 48_000)
        XCTAssertNil(analysis.key)
        XCTAssertNotNil(analysis.energy)
        XCTAssertNotNil(analysis.loudness)
    }

    func testMonoMixdownAverages() {
        let mono = TrackAnalyzer.monoMixdown(interleaved: [1, 0, 0.5, 0.5, -1, 1], frameCount: 3)
        XCTAssertEqual(mono, [0.5, 0.5, 0])
    }
}

// MARK: - Persistence

final class TrackMemoryAnalysisPersistenceTests: XCTestCase {
    private func sample(version: Int = TrackAnalysis.currentVersion) -> TrackAnalysis {
        TrackAnalysis(version: version, source: .offline, durationSeconds: 200,
                      grid: BeatGrid(bpm: 126, firstBeatSeconds: 0.2, downbeatPhase: 1, confidence: 0.9),
                      phrases: PhraseMap(phraseStartBeats: [1, 33, 65], introEndBeat: 33, outroStartBeat: 300),
                      key: MusicalKey(pitchClass: 9, isMinor: true, confidence: 0.7),
                      energy: EnergyProfile(score: 6, curve: [0.2, 0.5], vocalPresence: [0, 0.1], curveIsPerBar: true),
                      loudness: LoudnessInfo(integratedLUFS: -9.5, peakDBFS: -0.3))
    }

    #if os(Windows)
    func testOldJSONWithoutAnalysisDecodes() async throws {
        let memory = TrackMemory(trackID: "/a.mp3", title: "A", artist: "B", savedBPM: 120)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(memory)) as? [String: Any])
        object.removeValue(forKey: "analysis")
        XCTAssertNil(object["analysis"])
        let oldData = try JSONSerialization.data(withJSONObject: object)

        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TrackMemory.self, from: oldData)
        XCTAssertEqual(decoded.trackID, "/a.mp3")
        XCTAssertEqual(decoded.savedBPM, 120)
        XCTAssertNil(decoded.analysis)
    }
    #else
    func testOldJSONWithoutAnalysisDecodes() throws {
        let memory = TrackMemory(trackID: "/a.mp3", title: "A", artist: "B", savedBPM: 120)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(memory)) as? [String: Any])
        object.removeValue(forKey: "analysis")
        XCTAssertNil(object["analysis"])
        let oldData = try JSONSerialization.data(withJSONObject: object)

        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TrackMemory.self, from: oldData)
        XCTAssertEqual(decoded.trackID, "/a.mp3")
        XCTAssertEqual(decoded.savedBPM, 120)
        XCTAssertNil(decoded.analysis)
    }
    #endif

    #if os(Windows)
    func testOldLibraryFileLoadsAndGainsAnalysisWithoutLosingMemory() async throws {
        let url = tempStoreURL()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let old = CueStore(storageURL: url)   // never touches analysis, so the file is the old schema
            old.setHotCue(trackID: "t1", title: "T", artist: "Ar", cue: HotCue(slot: 1, positionSeconds: 12, label: "drop"))
            old.setSavedBPM(trackID: "t1", bpm: 128)
        }
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("\"analysis\""))

        let store = CueStore(storageURL: url)
        XCTAssertEqual(store.memory(for: "t1")?.savedBPM, 128)
        XCTAssertNil(store.analysis(for: "t1"))
        store.setAnalysis(trackID: "t1", title: "", artist: "", analysis: sample())
        XCTAssertEqual(store.memory(for: "t1")?.hotCues[1]?.label, "drop")
        XCTAssertEqual(store.memory(for: "t1")?.title, "T", "empty title must not erase the stored one")

        let reloaded = CueStore(storageURL: url)
        XCTAssertEqual(reloaded.analysis(for: "t1"), sample())
    }
    #else
    func testOldLibraryFileLoadsAndGainsAnalysisWithoutLosingMemory() throws {
        let url = tempStoreURL()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let old = CueStore(storageURL: url)   // never touches analysis, so the file is the old schema
            old.setHotCue(trackID: "t1", title: "T", artist: "Ar", cue: HotCue(slot: 1, positionSeconds: 12, label: "drop"))
            old.setSavedBPM(trackID: "t1", bpm: 128)
        }
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("\"analysis\""))

        let store = CueStore(storageURL: url)
        XCTAssertEqual(store.memory(for: "t1")?.savedBPM, 128)
        XCTAssertNil(store.analysis(for: "t1"))
        store.setAnalysis(trackID: "t1", title: "", artist: "", analysis: sample())
        XCTAssertEqual(store.memory(for: "t1")?.hotCues[1]?.label, "drop")
        XCTAssertEqual(store.memory(for: "t1")?.title, "T", "empty title must not erase the stored one")

        let reloaded = CueStore(storageURL: url)
        XCTAssertEqual(reloaded.analysis(for: "t1"), sample())
    }
    #endif

    func testSetAnalysisCreatesMemoryWithoutMarkingPlayed() {
        let url = tempStoreURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CueStore(storageURL: url)
        store.setAnalysis(trackID: "new", title: "N", artist: "A", analysis: sample())
        let memory = store.memory(for: "new")
        XCTAssertEqual(memory?.title, "N")
        XCTAssertEqual(memory?.lastPlayed, Date(timeIntervalSince1970: 0))
        store.setAnalysis(trackID: "", title: "x", artist: "y", analysis: sample())
        XCTAssertNil(store.memory(for: ""))
    }
}

// MARK: - AnalysisService

@MainActor
final class AnalysisServiceTests: XCTestCase {
    private var cleanup: [URL] = []
    override func tearDown() async throws {
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
        cleanup = []
    }

    private func makeItem(url: URL, title: String = "Synth", artist: String = "Test") -> QueueItem {
        QueueItem(source: .local(path: url.path), title: title, artist: artist)
    }

    private func makeSyntheticFile(seconds: Double = 24, sampleRate: Double = 44_100) throws -> URL {
        let url = try TestAudio.writeWAV(TestAudio.track(seconds: seconds, sampleRate: sampleRate), sampleRate: sampleRate)
        cleanup.append(url)
        return url
    }

    private func makeStore() -> CueStore {
        let url = tempStoreURL()
        cleanup.append(url)
        return CueStore(storageURL: url)
    }

    func testAnalyzesFileOnDiskAndPersists() async throws {
        let file = try makeSyntheticFile()
        let store = makeStore()
        let service = makeService(store: store)
        let item = makeItem(url: file)

        XCTAssertNil(service.cachedAnalysis(for: item))
        let result = await service.analyze(item)
        let analysis = try XCTUnwrap(result)
        XCTAssertEqual(analysis.source, .offline)
        XCTAssertEqual(analysis.durationSeconds, 24, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(analysis.grid).bpm, TestAudio.tempo, accuracy: 0.5)
        XCTAssertEqual(try XCTUnwrap(analysis.grid).firstBeatSeconds, TestAudio.firstBeat, accuracy: 0.02)
        XCTAssertNotNil(analysis.key)
        XCTAssertNotNil(analysis.loudness)

        XCTAssertEqual(service.cachedAnalysis(for: item), analysis)
        XCTAssertEqual(store.analysis(for: item.trackID), analysis, "result is persisted in CueStore")
        XCTAssertEqual(store.memory(for: item.trackID)?.title, "Synth")
    }

    func testConcurrentRequestsShareOneDecodeAndLaterCallsHitCache() async throws {
        let file = try makeSyntheticFile()
        let service = makeService(store: makeStore())
        let item = makeItem(url: file)

        async let first = service.analyze(item)
        async let second = service.analyze(item)
        let (a, b) = await (first, second)
        XCTAssertNotNil(a)
        XCTAssertEqual(a, b)
        XCTAssertEqual(service.decodeCount, 1, "two concurrent calls must decode once")

        let third = await service.analyze(item)
        XCTAssertEqual(third, a)
        XCTAssertEqual(service.decodeCount, 1, "a cached result must not decode again")
    }

    func testDistinctTracksRunOneAtATimeInOrder() async throws {
        let f1 = try makeSyntheticFile(seconds: 12)
        let f2 = try makeSyntheticFile(seconds: 12)
        let service = makeService(store: makeStore())
        let item1 = makeItem(url: f1), item2 = makeItem(url: f2)
        async let r1 = service.analyze(item1)
        async let r2 = service.analyze(item2)
        let (a, b) = await (r1, r2)
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        XCTAssertEqual(service.decodeCount, 2)
    }

    func testSecondServiceReadsPersistedResultWithoutDecoding() async throws {
        let file = try makeSyntheticFile(seconds: 12)
        let store = makeStore()
        let item = makeItem(url: file)
        let first = makeService(store: store)
        let computed = await first.analyze(item)
        XCTAssertNotNil(computed)

        let second = makeService(store: store)
        XCTAssertEqual(second.cachedAnalysis(for: item), computed)
        let again = await second.analyze(item)
        XCTAssertEqual(again, computed)
        XCTAssertEqual(second.decodeCount, 0)
    }

    func testStaleVersionIsIgnoredAndRecomputed() async throws {
        let file = try makeSyntheticFile(seconds: 12)
        let store = makeStore()
        let item = makeItem(url: file)
        let stale = TrackAnalysis(version: TrackAnalysis.currentVersion - 1, source: .offline, durationSeconds: 1,
                                  grid: BeatGrid(bpm: 90, firstBeatSeconds: 0, confidence: 1))
        store.setAnalysis(trackID: item.trackID, title: "", artist: "", analysis: stale)

        let service = makeService(store: store)
        XCTAssertNil(service.cachedAnalysis(for: item), "stale version must not be served")
        let fresh = await service.analyze(item)
        XCTAssertEqual(fresh?.version, TrackAnalysis.currentVersion)
        XCTAssertEqual(service.decodeCount, 1)
        XCTAssertEqual(store.analysis(for: item.trackID)?.version, TrackAnalysis.currentVersion,
                       "the stale record is replaced on disk")
        XCTAssertNotEqual(fresh?.grid?.bpm, 90)
    }

    func testMissingOrUndecodableFileReturnsNilAndIsNotCached() async throws {
        let service = makeService(store: makeStore())
        let missing = QueueItem(source: .local(path: "/nonexistent/lyra-b1.wav"), title: "x", artist: "y")
        let none = await service.analyze(missing)
        XCTAssertNil(none)

        let garbage = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b1-\(UUID().uuidString).wav")
        try Data(repeating: 7, count: 4096).write(to: garbage)
        cleanup.append(garbage)
        let bad = await service.analyze(makeItem(url: garbage))
        XCTAssertNil(bad)
        XCTAssertNil(service.cachedAnalysis(for: makeItem(url: garbage)))
        // The in-flight table must be clear so a later retry runs.
        let again = await service.analyze(makeItem(url: garbage))
        XCTAssertNil(again)
        XCTAssertEqual(service.decodeCount, 3)
    }

    func testYouTubeItemsAreNotDecoded() async {
        let service = makeService(store: makeStore())
        let item = QueueItem(source: .youtube(videoID: "dQw4w9WgXcQ"), title: "t", artist: "a")
        let result = await service.analyze(item)
        XCTAssertNil(result)
        XCTAssertEqual(service.decodeCount, 0)
    }

    // MARK: Live analysis

    private let ytItem = QueueItem(source: .youtube(videoID: "abcdefghijk"), title: "Stream", artist: "Art",
                                   durationSeconds: 200)

    #if os(Windows)
    func testLiveGridIsPlacedOnTheTrackTimeline() async throws {
        // 120 BPM (0.5 s/beat). The estimate was taken at frame 480000 with the beat 0.25 of the way
        // through. One second (48000 frames) later the deck sits at 61.0 s, so at estimate time it
        // was at 60.0 s, and the beat before that landed 0.125 s earlier: 59.875 s.
        let estimate = LiveBeatEstimate(bpm: 120, frame: 480_000, beatIndexFraction: 0.25, confidence: 0.82)
        let service = makeService(store: makeStore(), estimate: estimate, frame: 528_000)
        service.trackPositionProvider = { _ in 61.0 }

        let analysis = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .b))
        let grid = try XCTUnwrap(analysis.grid)
        XCTAssertEqual(analysis.source, .live)
        XCTAssertEqual(grid.bpm, 120, accuracy: 1e-9)
        XCTAssertEqual(grid.confidence, 0.82, accuracy: 1e-9)
        XCTAssertEqual(grid.firstBeatSeconds, 0.375, accuracy: 1e-9)
        XCTAssertEqual(analysis.durationSeconds, 200)
        XCTAssertNil(analysis.phrases)
        // The beat at 59.875 s is on the grid, and so is the next one now.
        let index = grid.beatIndex(at: 59.875)
        XCTAssertEqual(index, index.rounded(), accuracy: 1e-9)
        XCTAssertEqual(grid.time(ofBeat: index + 2), 60.875, accuracy: 1e-9)
        // Right now (61.0 s) the deck is 1.125 s past that beat, which is 2.25 beats.
        XCTAssertEqual(grid.beatIndex(at: 61.0) - index, 2.25, accuracy: 1e-9)
    }
    #else
    func testLiveGridIsPlacedOnTheTrackTimeline() throws {
        // 120 BPM (0.5 s/beat). The estimate was taken at frame 480000 with the beat 0.25 of the way
        // through. One second (48000 frames) later the deck sits at 61.0 s, so at estimate time it
        // was at 60.0 s, and the beat before that landed 0.125 s earlier: 59.875 s.
        let estimate = LiveBeatEstimate(bpm: 120, frame: 480_000, beatIndexFraction: 0.25, confidence: 0.82)
        let service = makeService(store: makeStore(), estimate: estimate, frame: 528_000)
        service.trackPositionProvider = { _ in 61.0 }

        let analysis = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .b))
        let grid = try XCTUnwrap(analysis.grid)
        XCTAssertEqual(analysis.source, .live)
        XCTAssertEqual(grid.bpm, 120, accuracy: 1e-9)
        XCTAssertEqual(grid.confidence, 0.82, accuracy: 1e-9)
        XCTAssertEqual(grid.firstBeatSeconds, 0.375, accuracy: 1e-9)
        XCTAssertEqual(analysis.durationSeconds, 200)
        XCTAssertNil(analysis.phrases)
        // The beat at 59.875 s is on the grid, and so is the next one now.
        let index = grid.beatIndex(at: 59.875)
        XCTAssertEqual(index, index.rounded(), accuracy: 1e-9)
        XCTAssertEqual(grid.time(ofBeat: index + 2), 60.875, accuracy: 1e-9)
        // Right now (61.0 s) the deck is 1.125 s past that beat, which is 2.25 beats.
        XCTAssertEqual(grid.beatIndex(at: 61.0) - index, 2.25, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testLiveGridCompensatesPlaybackRate() async throws {
        // Deck plays at 1.02x, so the stream measures 122.4 BPM; the track grid is 120 BPM at 1.0x.
        let estimate = LiveBeatEstimate(bpm: 122.4, frame: 96_000, beatIndexFraction: 0, confidence: 0.9)
        let service = makeService(store: makeStore(), estimate: estimate, frame: 96_000)
        service.trackPositionProvider = { _ in 10.25 }
        service.trackRateProvider = { _ in 1.02 }
        let grid = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a)?.grid)
        XCTAssertEqual(grid.bpm, 120, accuracy: 1e-9)
        // A beat lands exactly at the deck's current position (10.25 s), so with 0.5 s beats the
        // first beat is at 0.25 s and the current position is beat index 20 exactly.
        XCTAssertEqual(grid.firstBeatSeconds, 0.25, accuracy: 1e-9)
        XCTAssertEqual(grid.beatIndex(at: 10.25), 20.0, accuracy: 1e-9)
    }
    #else
    func testLiveGridCompensatesPlaybackRate() throws {
        // Deck plays at 1.02x, so the stream measures 122.4 BPM; the track grid is 120 BPM at 1.0x.
        let estimate = LiveBeatEstimate(bpm: 122.4, frame: 96_000, beatIndexFraction: 0, confidence: 0.9)
        let service = makeService(store: makeStore(), estimate: estimate, frame: 96_000)
        service.trackPositionProvider = { _ in 10.25 }
        service.trackRateProvider = { _ in 1.02 }
        let grid = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a)?.grid)
        XCTAssertEqual(grid.bpm, 120, accuracy: 1e-9)
        // A beat lands exactly at the deck's current position (10.25 s), so with 0.5 s beats the
        // first beat is at 0.25 s and the current position is beat index 20 exactly.
        XCTAssertEqual(grid.firstBeatSeconds, 0.25, accuracy: 1e-9)
        XCTAssertEqual(grid.beatIndex(at: 10.25), 20.0, accuracy: 1e-9)
    }
    #endif

    func testLiveGridRequiresPositionAndEstimate() {
        let estimate = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.9)
        let noPosition = makeService(store: makeStore(), estimate: estimate)
        XCTAssertNil(noPosition.liveAnalysis(for: ytItem, on: .a))

        let noEstimate = makeService(store: makeStore(), estimate: nil)
        noEstimate.trackPositionProvider = { _ in 5 }
        XCTAssertNil(noEstimate.liveAnalysis(for: ytItem, on: .a))
    }

    #if os(Windows)
    func testLiveMergesCachedKeyEnergyLoudnessAndStoresConfidentGrid() async throws {
        let store = makeStore()
        let key = MusicalKey(pitchClass: 2, isMinor: true, confidence: 0.6)
        let loudness = LoudnessInfo(integratedLUFS: -12, peakDBFS: -1)
        let energy = EnergyProfile(score: 5, curve: [0.4], vocalPresence: [0], curveIsPerBar: false)
        store.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                          analysis: TrackAnalysis(source: .manual, durationSeconds: 199, key: key, energy: energy, loudness: loudness))

        let estimate = LiveBeatEstimate(bpm: 128, frame: 1000, beatIndexFraction: 0.5, confidence: 0.8)
        let service = makeService(store: store, estimate: estimate, frame: 1000)
        service.trackPositionProvider = { _ in 30 }
        let merged = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(merged.key, key)
        XCTAssertEqual(merged.loudness, loudness)
        XCTAssertEqual(merged.energy, energy)
        XCTAssertEqual(merged.durationSeconds, 199, "cached duration is kept")
        XCTAssertEqual(merged.grid?.bpm ?? 0, 128, accuracy: 1e-9)

        // Confidence 0.8 >= 0.75: the improved grid is stored, merged with the cached fields.
        XCTAssertEqual(store.analysis(for: ytItem.trackID), merged)
        XCTAssertEqual(service.cachedAnalysis(for: ytItem), merged)
    }
    #else
    func testLiveMergesCachedKeyEnergyLoudnessAndStoresConfidentGrid() throws {
        let store = makeStore()
        let key = MusicalKey(pitchClass: 2, isMinor: true, confidence: 0.6)
        let loudness = LoudnessInfo(integratedLUFS: -12, peakDBFS: -1)
        let energy = EnergyProfile(score: 5, curve: [0.4], vocalPresence: [0], curveIsPerBar: false)
        store.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                          analysis: TrackAnalysis(source: .manual, durationSeconds: 199, key: key, energy: energy, loudness: loudness))

        let estimate = LiveBeatEstimate(bpm: 128, frame: 1000, beatIndexFraction: 0.5, confidence: 0.8)
        let service = makeService(store: store, estimate: estimate, frame: 1000)
        service.trackPositionProvider = { _ in 30 }
        let merged = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(merged.key, key)
        XCTAssertEqual(merged.loudness, loudness)
        XCTAssertEqual(merged.energy, energy)
        XCTAssertEqual(merged.durationSeconds, 199, "cached duration is kept")
        XCTAssertEqual(merged.grid?.bpm ?? 0, 128, accuracy: 1e-9)

        // Confidence 0.8 >= 0.75: the improved grid is stored, merged with the cached fields.
        XCTAssertEqual(store.analysis(for: ytItem.trackID), merged)
        XCTAssertEqual(service.cachedAnalysis(for: ytItem), merged)
    }
    #endif

    #if os(Windows)
    func testLowConfidenceLiveGridIsReturnedButNotStored() async throws {
        let store = makeStore()
        let estimate = LiveBeatEstimate(bpm: 126, frame: 0, beatIndexFraction: 0, confidence: 0.5)
        let service = makeService(store: store, estimate: estimate)
        service.trackPositionProvider = { _ in 12 }
        let analysis = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(analysis.grid?.confidence ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertNil(store.analysis(for: ytItem.trackID))
        XCTAssertNil(service.cachedAnalysis(for: ytItem))
    }
    #else
    func testLowConfidenceLiveGridIsReturnedButNotStored() throws {
        let store = makeStore()
        let estimate = LiveBeatEstimate(bpm: 126, frame: 0, beatIndexFraction: 0, confidence: 0.5)
        let service = makeService(store: store, estimate: estimate)
        service.trackPositionProvider = { _ in 12 }
        let analysis = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(analysis.grid?.confidence ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertNil(store.analysis(for: ytItem.trackID))
        XCTAssertNil(service.cachedAnalysis(for: ytItem))
    }
    #endif

    #if os(Windows)
    func testConfidentLiveTempoReplacesAContradictedStoredLiveGrid() async throws {
        // A wrong early live reading (140 BPM, i.e. 4/3 of a 105 BPM song) was stored at 0.9.
        let store = makeStore()
        let wrong = BeatGrid(bpm: 140, firstBeatSeconds: 0.2, confidence: 0.9)
        store.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                          analysis: TrackAnalysis(source: .live, durationSeconds: 200, grid: wrong))
        let locked = LiveBeatEstimate(bpm: 105, frame: 0, beatIndexFraction: 0, confidence: 0.8)
        let service = makeService(store: store, estimate: locked)
        service.trackPositionProvider = { _ in 12 }
        let analysis = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(analysis.grid?.bpm ?? 0, 105, accuracy: 1e-9)
        XCTAssertEqual(store.analysis(for: ytItem.trackID)?.grid?.bpm ?? 0, 105, accuracy: 1e-9, "the wrong grid is replaced")

        // An offline grid is never overridden this way, and an unconfident live reading never replaces anything.
        let offlineStore = makeStore()
        let offline = BeatGrid(bpm: 140, firstBeatSeconds: 0.2, confidence: 0.9)
        offlineStore.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                                 analysis: TrackAnalysis(source: .offline, durationSeconds: 200, grid: offline))
        let offlineService = makeService(store: offlineStore, estimate: locked)
        offlineService.trackPositionProvider = { _ in 12 }
        XCTAssertEqual(try XCTUnwrap(offlineService.liveAnalysis(for: ytItem, on: .a)).grid, offline)

        let unsureStore = makeStore()
        unsureStore.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                                analysis: TrackAnalysis(source: .live, durationSeconds: 200, grid: wrong))
        let unsure = makeService(store: unsureStore,
                                 estimate: LiveBeatEstimate(bpm: 105, frame: 0, beatIndexFraction: 0, confidence: 0.3))
        unsure.trackPositionProvider = { _ in 12 }
        XCTAssertEqual(try XCTUnwrap(unsure.liveAnalysis(for: ytItem, on: .a)).grid?.bpm ?? 0, 140, accuracy: 1e-9)
    }
    #else
    func testConfidentLiveTempoReplacesAContradictedStoredLiveGrid() throws {
        // A wrong early live reading (140 BPM, i.e. 4/3 of a 105 BPM song) was stored at 0.9.
        let store = makeStore()
        let wrong = BeatGrid(bpm: 140, firstBeatSeconds: 0.2, confidence: 0.9)
        store.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                          analysis: TrackAnalysis(source: .live, durationSeconds: 200, grid: wrong))
        let locked = LiveBeatEstimate(bpm: 105, frame: 0, beatIndexFraction: 0, confidence: 0.8)
        let service = makeService(store: store, estimate: locked)
        service.trackPositionProvider = { _ in 12 }
        let analysis = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(analysis.grid?.bpm ?? 0, 105, accuracy: 1e-9)
        XCTAssertEqual(store.analysis(for: ytItem.trackID)?.grid?.bpm ?? 0, 105, accuracy: 1e-9, "the wrong grid is replaced")

        // An offline grid is never overridden this way, and an unconfident live reading never replaces anything.
        let offlineStore = makeStore()
        let offline = BeatGrid(bpm: 140, firstBeatSeconds: 0.2, confidence: 0.9)
        offlineStore.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                                 analysis: TrackAnalysis(source: .offline, durationSeconds: 200, grid: offline))
        let offlineService = makeService(store: offlineStore, estimate: locked)
        offlineService.trackPositionProvider = { _ in 12 }
        XCTAssertEqual(try XCTUnwrap(offlineService.liveAnalysis(for: ytItem, on: .a)).grid, offline)

        let unsureStore = makeStore()
        unsureStore.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                                analysis: TrackAnalysis(source: .live, durationSeconds: 200, grid: wrong))
        let unsure = makeService(store: unsureStore,
                                 estimate: LiveBeatEstimate(bpm: 105, frame: 0, beatIndexFraction: 0, confidence: 0.3))
        unsure.trackPositionProvider = { _ in 12 }
        XCTAssertEqual(try XCTUnwrap(unsure.liveAnalysis(for: ytItem, on: .a)).grid?.bpm ?? 0, 140, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testMoreConfidentStoredGridBeatsLiveAndTinyImprovementsAreNotRewritten() async throws {
        let store = makeStore()
        let offline = BeatGrid(bpm: 125, firstBeatSeconds: 0.1, confidence: 0.95)
        store.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                          analysis: TrackAnalysis(source: .offline, durationSeconds: 200, grid: offline,
                                                  phrases: PhraseMap(phraseStartBeats: [0, 32])))
        let weaker = LiveBeatEstimate(bpm: 126, frame: 0, beatIndexFraction: 0, confidence: 0.8)
        let service = makeService(store: store, estimate: weaker)
        service.trackPositionProvider = { _ in 12 }
        let kept = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(kept.grid, offline)
        XCTAssertEqual(kept.source, .offline)
        XCTAssertNotNil(kept.phrases)

        // A stored live grid at 0.80 is not rewritten for 0.81, but is for 0.85.
        let item2 = QueueItem(source: .youtube(videoID: "zzzzzzzzzzz"), title: "t", artist: "a", durationSeconds: 100)
        var current = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.80)
        let service2 = AnalysisService(cueStore: store, sampleRate: 48_000, liveEstimate: { _ in current }, liveFrame: { _ in 0 })
        service2.trackPositionProvider = { _ in 8 }
        _ = service2.liveAnalysis(for: item2, on: .a)
        XCTAssertEqual(store.analysis(for: item2.trackID)?.grid?.confidence ?? 0, 0.80, accuracy: 1e-9)
        current = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.81)
        let returned = service2.liveAnalysis(for: item2, on: .a)
        XCTAssertEqual(returned?.grid?.confidence ?? 0, 0.81, accuracy: 1e-9, "fresh grid is still returned")
        XCTAssertEqual(store.analysis(for: item2.trackID)?.grid?.confidence ?? 0, 0.80, accuracy: 1e-9, "but not rewritten")
        current = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.85)
        _ = service2.liveAnalysis(for: item2, on: .a)
        XCTAssertEqual(store.analysis(for: item2.trackID)?.grid?.confidence ?? 0, 0.85, accuracy: 1e-9)
    }
    #else
    func testMoreConfidentStoredGridBeatsLiveAndTinyImprovementsAreNotRewritten() throws {
        let store = makeStore()
        let offline = BeatGrid(bpm: 125, firstBeatSeconds: 0.1, confidence: 0.95)
        store.setAnalysis(trackID: ytItem.trackID, title: "", artist: "",
                          analysis: TrackAnalysis(source: .offline, durationSeconds: 200, grid: offline,
                                                  phrases: PhraseMap(phraseStartBeats: [0, 32])))
        let weaker = LiveBeatEstimate(bpm: 126, frame: 0, beatIndexFraction: 0, confidence: 0.8)
        let service = makeService(store: store, estimate: weaker)
        service.trackPositionProvider = { _ in 12 }
        let kept = try XCTUnwrap(service.liveAnalysis(for: ytItem, on: .a))
        XCTAssertEqual(kept.grid, offline)
        XCTAssertEqual(kept.source, .offline)
        XCTAssertNotNil(kept.phrases)

        // A stored live grid at 0.80 is not rewritten for 0.81, but is for 0.85.
        let item2 = QueueItem(source: .youtube(videoID: "zzzzzzzzzzz"), title: "t", artist: "a", durationSeconds: 100)
        var current = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.80)
        let service2 = AnalysisService(cueStore: store, sampleRate: 48_000, liveEstimate: { _ in current }, liveFrame: { _ in 0 })
        service2.trackPositionProvider = { _ in 8 }
        _ = service2.liveAnalysis(for: item2, on: .a)
        XCTAssertEqual(store.analysis(for: item2.trackID)?.grid?.confidence ?? 0, 0.80, accuracy: 1e-9)
        current = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.81)
        let returned = service2.liveAnalysis(for: item2, on: .a)
        XCTAssertEqual(returned?.grid?.confidence ?? 0, 0.81, accuracy: 1e-9, "fresh grid is still returned")
        XCTAssertEqual(store.analysis(for: item2.trackID)?.grid?.confidence ?? 0, 0.80, accuracy: 1e-9, "but not rewritten")
        current = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.85)
        _ = service2.liveAnalysis(for: item2, on: .a)
        XCTAssertEqual(store.analysis(for: item2.trackID)?.grid?.confidence ?? 0, 0.85, accuracy: 1e-9)
    }
    #endif
}

// MARK: - Player clamp

final class LocalDeckPlayerRateClampTests: XCTestCase {
    func testPlaybackRateAllowsAutomationRange() {
        let player = LocalDeckPlayer()
        player.playbackRate = 0.1
        XCTAssertEqual(player.playbackRate, 0.1, accuracy: 1e-12)
        player.playbackRate = 0.02
        XCTAssertEqual(player.playbackRate, 0.1, accuracy: 1e-12)
        player.playbackRate = 3
        XCTAssertEqual(player.playbackRate, 1.5, accuracy: 1e-12)
        player.playbackRate = 0.75
        XCTAssertEqual(player.playbackRate, 0.75, accuracy: 1e-12)
    }
}
