import XCTest
import LyraCore
@testable import LyraDSPCore

// M1: half/double-time tempo fix. Pure grid/analysis scaling, CueStore persistence, and the
// AnalysisService contract (stored raw, returned corrected).

private func tempURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("lyra-m1-store-\(UUID().uuidString).json")
}

private func sampleGrid(bpm: Double = 64, first: Double = 1.0, phase: Int = 1, beats: Int? = nil) -> BeatGrid {
    var times: [Double]?
    if let beats {
        let spb = 60 / bpm
        times = (0..<beats).map { first + Double($0) * spb }
    }
    return BeatGrid(bpm: bpm, firstBeatSeconds: first, beatsPerBar: 4, downbeatPhase: phase,
                    confidence: 0.9, beatTimes: times)
}

private func sampleAnalysis(grid: BeatGrid? = sampleGrid(), source: AnalysisSource = .offline) -> TrackAnalysis {
    TrackAnalysis(
        source: source, durationSeconds: 240, grid: grid,
        phrases: PhraseMap(phraseStartBeats: [1, 33, 65, 97], introEndBeat: 33, outroStartBeat: 97),
        key: MusicalKey(pitchClass: 9, isMinor: true, confidence: 0.8),
        energy: EnergyProfile(score: 7, curve: [0.1, 0.5, 0.9], vocalPresence: [0, 0.2, 0], curveIsPerBar: true),
        loudness: LoudnessInfo(integratedLUFS: -9.5, peakDBFS: -0.3))
}

/// Audio time of the first `count` downbeats of a grid.
private func downbeatTimes(_ grid: BeatGrid, count: Int, startingAt time: Double = 0) -> [Double] {
    var out: [Double] = []
    var index = grid.nextDownbeat(atOrAfter: grid.beatIndex(at: time))
    while out.count < count {
        out.append(grid.time(ofBeat: Double(index)))
        index += grid.beatsPerBar
    }
    return out
}

final class BeatGridTempoTests: XCTestCase {
    func testIdentityAndUnsupportedFactors() {
        let g = sampleGrid(beats: 16)
        XCTAssertEqual(g.scaled(by: 1), g)
        XCTAssertEqual(g.scaled(by: 3), g)
        XCTAssertEqual(g.scaled(by: 0), g)
        XCTAssertEqual(BeatGrid(bpm: 0, firstBeatSeconds: 0, confidence: 1).scaled(by: 2).bpm, 0)
    }

    #if os(Windows)
    func testDoubleInsertsMidpointsAndKeepsAnOriginalBeat() async throws {
        let g = sampleGrid(bpm: 60, first: 1.0, phase: 0, beats: 5)   // beats at 1,2,3,4,5
        let d = g.scaled(by: 2)
        XCTAssertEqual(d.bpm, 120, accuracy: 1e-9)
        // Room before the first beat: grid starts half a beat earlier, on the inserted beat.
        XCTAssertEqual(d.firstBeatSeconds, 0.5, accuracy: 1e-9)
        assertClose(try XCTUnwrap(d.beatTimes), [0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5], accuracy: 1e-9)
        // Every original beat is still a beat.
        for t in try! XCTUnwrap(g.beatTimes) {
            XCTAssertEqual(d.time(ofBeat: d.beatIndex(at: t).rounded()), t, accuracy: 1e-9)
        }
    }
    #else
    func testDoubleInsertsMidpointsAndKeepsAnOriginalBeat() throws {
        let g = sampleGrid(bpm: 60, first: 1.0, phase: 0, beats: 5)   // beats at 1,2,3,4,5
        let d = g.scaled(by: 2)
        XCTAssertEqual(d.bpm, 120, accuracy: 1e-9)
        // Room before the first beat: grid starts half a beat earlier, on the inserted beat.
        XCTAssertEqual(d.firstBeatSeconds, 0.5, accuracy: 1e-9)
        assertClose(try XCTUnwrap(d.beatTimes), [0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5], accuracy: 1e-9)
        // Every original beat is still a beat.
        for t in try! XCTUnwrap(g.beatTimes) {
            XCTAssertEqual(d.time(ofBeat: d.beatIndex(at: t).rounded()), t, accuracy: 1e-9)
        }
    }
    #endif

    func testDoubleKeepsFirstBeatWhenNoRoomBefore() {
        let g = sampleGrid(bpm: 60, first: 0.2, phase: 0)   // half a beat earlier would be negative
        let d = g.scaled(by: 2)
        XCTAssertEqual(d.firstBeatSeconds, 0.2, accuracy: 1e-9)
        XCTAssertEqual(d.time(ofBeat: 2), 1.2, accuracy: 1e-9)   // original beat 1
        XCTAssertEqual(d.downbeatPhase, 0)
        let early = sampleGrid(bpm: 60, first: 0.5, phase: 0).scaled(by: 2)
        XCTAssertEqual(early.firstBeatSeconds, 0, accuracy: 1e-9, "exactly zero is still >= 0")
    }

    func testDoubleKeepsDownbeatsOnTheSameAudio() {
        for first in [0.1, 1.0] {
            for phase in 0..<4 {
                let g = sampleGrid(bpm: 64, first: first, phase: phase)
                let d = g.scaled(by: 2)
                let original = downbeatTimes(g, count: 6, startingAt: first + 0.01)
                for t in original {
                    let index = d.beatIndex(at: t)
                    XCTAssertEqual(index, index.rounded(), accuracy: 1e-9, "downbeat at \(t) must be on a beat")
                    XCTAssertTrue(d.isDownbeat(Int(index.rounded())), "first \(first) phase \(phase): \(t) lost its downbeat")
                }
            }
        }
    }

    func testHalveKeepsOnlyDownbeatParityBeatsAndKeepsDownbeats() {
        for phase in 0..<4 {
            let g = sampleGrid(bpm: 128, first: 0.4, phase: phase, beats: 40)
            let h = g.scaled(by: 0.5)
            XCTAssertEqual(h.bpm, 64, accuracy: 1e-9)
            let beats = try! XCTUnwrap(h.beatTimes)
            XCTAssertEqual(beats.count, 20)
            XCTAssertEqual(h.firstBeatSeconds, beats[0], accuracy: 1e-9)
            // Every kept beat is an original beat of the downbeat's parity.
            let original = try! XCTUnwrap(g.beatTimes)
            for (j, t) in beats.enumerated() {
                XCTAssertEqual(t, original[phase % 2 + 2 * j], accuracy: 1e-9)
            }
            // Original downbeats are still beats; those that fall on the new bar lines are downbeats.
            for t in downbeatTimes(g, count: 6, startingAt: original[phase % 2] ) {
                let index = h.beatIndex(at: t)
                XCTAssertEqual(index, index.rounded(), accuracy: 1e-9)
            }
            // Original bar lines that are two bars apart are exactly the new bar lines.
            let kept = downbeatTimes(h, count: 4, startingAt: h.firstBeatSeconds)
            let origDownbeats = downbeatTimes(g, count: 12, startingAt: 0)
            for t in kept {
                XCTAssertTrue(origDownbeats.contains { abs($0 - t) < 1e-9 }, "phase \(phase): new downbeat \(t) is not an original downbeat")
            }
        }
    }

    func testHalveConstantGridWithoutBeatTimes() {
        let g = sampleGrid(bpm: 128, first: 0.4, phase: 3)
        let h = g.scaled(by: 0.5)
        XCTAssertNil(h.beatTimes)
        // Phase 3 -> keeps odd beats, so the first kept beat is original beat 1.
        XCTAssertEqual(h.firstBeatSeconds, 0.4 + 60.0 / 128, accuracy: 1e-9)
        XCTAssertEqual(h.downbeatPhase, 1)
        // The original downbeat (beat 3) is new beat 1, which is a downbeat of the new grid.
        XCTAssertTrue(h.isDownbeat(1))
        XCTAssertEqual(h.time(ofBeat: 1), g.time(ofBeat: 3), accuracy: 1e-9)
    }

    func testDoubleThenHalveRoundTrips() {
        for first in [0.1, 1.0] {
            for phase in 0...1 {
                for beats in [nil, 24] as [Int?] {
                    let g = sampleGrid(bpm: 64, first: first, phase: phase, beats: beats)
                    let back = g.scaled(by: 2).scaled(by: 0.5)
                    XCTAssertEqual(back.bpm, g.bpm, accuracy: 1e-9)
                    XCTAssertEqual(back.firstBeatSeconds, g.firstBeatSeconds, accuracy: 1e-9)
                    XCTAssertEqual(back.downbeatPhase, g.downbeatPhase)
                    XCTAssertEqual(back.beatsPerBar, g.beatsPerBar)
                    XCTAssertEqual(back.confidence, g.confidence)
                    XCTAssertEqual(back.beatTimes?.count, g.beatTimes?.count)
                    if let a = g.beatTimes, let b = back.beatTimes {
                        for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-9) }
                    }
                }
            }
        }
    }

    func testDoubleThenHalveKeepsBpmAndBeatsForAnyPhase() {
        for phase in 0..<4 {
            let g = sampleGrid(bpm: 70, first: 0.7, phase: phase)
            let back = g.scaled(by: 2).scaled(by: 0.5)
            XCTAssertEqual(back.bpm, 70, accuracy: 1e-9)
            XCTAssertEqual(back.firstBeatSeconds, 0.7, accuracy: 1e-9)
        }
    }

    func testHalveThenDoubleKeepsBpm() {
        let g = sampleGrid(bpm: 140, first: 0.3, phase: 2)
        let back = g.scaled(by: 0.5).scaled(by: 2)
        XCTAssertEqual(back.bpm, 140, accuracy: 1e-9)
    }
}

final class TrackAnalysisTempoTests: XCTestCase {
    func testDoublePhraseIndicesStayOnBarBoundaries() {
        let a = sampleAnalysis(grid: sampleGrid(bpm: 64, first: 1.0, phase: 1))   // room before first beat: shift 1
        let d = a.applyingTempoMultiplier(2)
        let grid = try! XCTUnwrap(d.grid)
        let phrases = try! XCTUnwrap(d.phrases)
        XCTAssertEqual(grid.bpm, 128, accuracy: 1e-9)
        XCTAssertEqual(phrases.phraseStartBeats, [3, 67, 131, 195])   // 2i + 1
        XCTAssertEqual(phrases.introEndBeat, 67)
        XCTAssertEqual(phrases.outroStartBeat, 195)
        for b in phrases.phraseStartBeats + [67, 195] { XCTAssertTrue(grid.isDownbeat(b), "\(b)") }
        // Same audio: phrase 1 sat at beat 1 of the old grid.
        XCTAssertEqual(grid.time(ofBeat: 3), a.grid!.time(ofBeat: 1), accuracy: 1e-9)
        XCTAssertEqual(grid.time(ofBeat: 67), a.grid!.time(ofBeat: 33), accuracy: 1e-9)
    }

    func testDoublePhraseIndicesWithoutShift() {
        let d = sampleAnalysis(grid: sampleGrid(bpm: 64, first: 0.1, phase: 1)).applyingTempoMultiplier(2)
        XCTAssertEqual(d.phrases?.phraseStartBeats, [2, 66, 130, 194])
        XCTAssertEqual(d.phrases?.introEndBeat, 66)
    }

    func testHalvePhraseIndices() {
        // 128 BPM grid, phase 1, phrases every 32 beats starting at beat 1.
        let a = sampleAnalysis(grid: sampleGrid(bpm: 128, first: 0.5, phase: 1))
        let h = a.applyingTempoMultiplier(0.5)
        let grid = try! XCTUnwrap(h.grid)
        XCTAssertEqual(grid.bpm, 64, accuracy: 1e-9)
        XCTAssertEqual(h.phrases?.phraseStartBeats, [0, 16, 32, 48])
        XCTAssertEqual(h.phrases?.introEndBeat, 16)
        XCTAssertEqual(h.phrases?.outroStartBeat, 48)
        for b in h.phrases!.phraseStartBeats { XCTAssertTrue(grid.isDownbeat(b), "\(b)") }
        // Same audio.
        XCTAssertEqual(grid.time(ofBeat: 16), a.grid!.time(ofBeat: 33), accuracy: 1e-9)
    }

    func testHalveDropsPhraseStartsThatWouldLeaveTheBarLine() {
        var a = sampleAnalysis(grid: sampleGrid(bpm: 128, first: 0.5, phase: 0))
        a.phrases = PhraseMap(phraseStartBeats: [0, 4, 8, 12], introEndBeat: 4, outroStartBeat: 12)
        let h = a.applyingTempoMultiplier(0.5)
        let grid = h.grid!
        XCTAssertEqual(h.phrases?.phraseStartBeats, [0, 4])   // beats 0 and 8; 4 and 12 sit between new bar lines
        XCTAssertEqual(h.phrases?.introEndBeat, 0, "snaps down to a bar line")
        XCTAssertEqual(h.phrases?.outroStartBeat, 4)
        for b in h.phrases!.phraseStartBeats { XCTAssertTrue(grid.isDownbeat(b)) }
    }

    func testKeyEnergyLoudnessAndMetadataAreUntouched() {
        let a = sampleAnalysis()
        for m in [0.5, 2.0] {
            let s = a.applyingTempoMultiplier(m)
            XCTAssertEqual(s.key, a.key)
            XCTAssertEqual(s.energy, a.energy)
            XCTAssertEqual(s.loudness, a.loudness)
            XCTAssertEqual(s.source, a.source)
            XCTAssertEqual(s.durationSeconds, a.durationSeconds)
            XCTAssertEqual(s.version, a.version)
        }
    }

    func testIdentityAndNoGridAreUnchanged() {
        let a = sampleAnalysis()
        XCTAssertEqual(a.applyingTempoMultiplier(1), a)
        XCTAssertEqual(a.applyingTempoMultiplier(7), a)
        let bare = sampleAnalysis(grid: nil)
        XCTAssertEqual(bare.applyingTempoMultiplier(2), bare)
    }

    func testDoubleThenHalveRoundTripsAnalysis() {
        let a = sampleAnalysis(grid: sampleGrid(bpm: 64, first: 1.0, phase: 1))
        let back = a.applyingTempoMultiplier(2).applyingTempoMultiplier(0.5)
        XCTAssertEqual(back.grid, a.grid)
        XCTAssertEqual(back.phrases, a.phrases)
    }
}

// MARK: - CueStore persistence

final class TempoMultiplierStoreTests: XCTestCase {
    func testDefaultsToOneAndPersists() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CueStore(storageURL: url)
        XCTAssertEqual(store.tempoMultiplier(for: "t"), 1)
        store.setTempoMultiplier(trackID: "t", title: "Title", artist: "Artist", multiplier: 2)
        XCTAssertEqual(store.tempoMultiplier(for: "t"), 2)
        XCTAssertEqual(store.memory(for: "t")?.title, "Title")

        let reloaded = CueStore(storageURL: url)
        XCTAssertEqual(reloaded.tempoMultiplier(for: "t"), 2)
        reloaded.setTempoMultiplier(trackID: "t", title: "", artist: "", multiplier: 0.5)
        XCTAssertEqual(CueStore(storageURL: url).tempoMultiplier(for: "t"), 0.5)
        XCTAssertEqual(CueStore(storageURL: url).memory(for: "t")?.title, "Title", "empty title must not erase")

        reloaded.setTempoMultiplier(trackID: "t", title: "", artist: "", multiplier: 1)
        XCTAssertEqual(CueStore(storageURL: url).tempoMultiplier(for: "t"), 1)
        XCTAssertNil(CueStore(storageURL: url).memory(for: "t")?.tempoMultiplier, "1 is stored as no correction")
    }

    func testOddValuesAreIgnoredAndOtherMemorySurvives() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CueStore(storageURL: url)
        store.setSavedBPM(trackID: "t", bpm: 123)
        store.setHotCue(trackID: "t", title: "T", artist: "A", cue: HotCue(slot: 1, positionSeconds: 5, label: "x"))
        store.setTempoMultiplier(trackID: "t", title: "", artist: "", multiplier: 3)
        XCTAssertEqual(store.tempoMultiplier(for: "t"), 1)
        store.setTempoMultiplier(trackID: "t", title: "", artist: "", multiplier: 2)
        XCTAssertEqual(store.memory(for: "t")?.savedBPM, 123)
        XCTAssertEqual(store.memory(for: "t")?.hotCues[1]?.label, "x")
    }

    #if os(Windows)
    func testOldMemoryFileWithoutTheKeyDecodes() async throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let old = CueStore(storageURL: url)
            old.setSavedBPM(trackID: "old", bpm: 120)
        }
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("tempoMultiplier"), "a never-corrected track writes no key")

        let store = CueStore(storageURL: url)
        XCTAssertEqual(store.memory(for: "old")?.savedBPM, 120)
        XCTAssertEqual(store.tempoMultiplier(for: "old"), 1)
        XCTAssertNil(store.memory(for: "old")?.tempoMultiplier)

        // A memory encoded by the current code, with the new key removed, decodes as "no correction".
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let withKey = TrackMemory(trackID: "/a.mp3", title: "A", artist: "B", savedBPM: 120, tempoMultiplier: 2)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(withKey)) as? [String: Any])
        XCTAssertEqual(object["tempoMultiplier"] as? Double, 2)
        object.removeValue(forKey: "tempoMultiplier")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TrackMemory.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.tempoMultiplier)
        XCTAssertEqual(decoded.savedBPM, 120)
    }
    #else
    func testOldMemoryFileWithoutTheKeyDecodes() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let old = CueStore(storageURL: url)
            old.setSavedBPM(trackID: "old", bpm: 120)
        }
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains("tempoMultiplier"), "a never-corrected track writes no key")

        let store = CueStore(storageURL: url)
        XCTAssertEqual(store.memory(for: "old")?.savedBPM, 120)
        XCTAssertEqual(store.tempoMultiplier(for: "old"), 1)
        XCTAssertNil(store.memory(for: "old")?.tempoMultiplier)

        // A memory encoded by the current code, with the new key removed, decodes as "no correction".
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let withKey = TrackMemory(trackID: "/a.mp3", title: "A", artist: "B", savedBPM: 120, tempoMultiplier: 2)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(withKey)) as? [String: Any])
        XCTAssertEqual(object["tempoMultiplier"] as? Double, 2)
        object.removeValue(forKey: "tempoMultiplier")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(TrackMemory.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.tempoMultiplier)
        XCTAssertEqual(decoded.savedBPM, 120)
    }
    #endif
}

// MARK: - AnalysisService

@MainActor
final class AnalysisServiceTempoTests: XCTestCase {
    private var cleanup: [URL] = []
    override func tearDown() async throws {
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
        cleanup = []
    }

    private func makeStore() -> CueStore {
        let url = tempURL()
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

    func testReadsAreCorrectedWhileTheStoredAnalysisStaysRaw() {
        let store = makeStore()
        let raw = sampleAnalysis(grid: sampleGrid(bpm: 64, first: 1.0, phase: 1))
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: raw)
        let service = makeService(store: store)

        XCTAssertEqual(service.cachedAnalysis(for: item)?.grid?.bpm ?? 0, 64, accuracy: 1e-9)
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)
        let doubled = service.cachedAnalysis(for: item)
        XCTAssertEqual(doubled?.grid?.bpm ?? 0, 128, accuracy: 1e-9)
        XCTAssertEqual(doubled?.phrases, raw.applyingTempoMultiplier(2).phrases)
        XCTAssertEqual(store.analysis(for: item.trackID), raw, "stored analysis is raw")

        store.setTempoMultiplier(trackID: item.trackID, title: "", artist: "", multiplier: 0.5)
        XCTAssertEqual(service.cachedAnalysis(for: item)?.grid?.bpm ?? 0, 32, accuracy: 1e-9)
        store.setTempoMultiplier(trackID: item.trackID, title: "", artist: "", multiplier: 1)
        XCTAssertEqual(service.cachedAnalysis(for: item), raw)
    }

    func testAnalyzeReturnsCorrectedCachedAnalysis() async {
        let store = makeStore()
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: sampleAnalysis())
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)
        let service = makeService(store: store)
        let result = await service.analyze(item)
        XCTAssertEqual(result?.grid?.bpm ?? 0, 128, accuracy: 1e-9)
        XCTAssertEqual(store.analysis(for: item.trackID)?.grid?.bpm ?? 0, 64, accuracy: 1e-9)
    }

    #if os(Windows)
    func testLiveAnalysisStoresRawAndReturnsCorrected() async throws {
        let store = makeStore()
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)
        // The tracker hears 64 BPM (half time) with high confidence; the user doubled it.
        let estimate = LiveBeatEstimate(bpm: 64, frame: 48_000, beatIndexFraction: 0, confidence: 0.9)
        let service = makeService(store: store, estimate: estimate, frame: 48_000)

        let live = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(live.grid?.bpm ?? 0, 128, accuracy: 1e-6, "returned value is corrected")
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6,
                       "stored value is the raw tracker tempo")
        // A second read does not see the corrected tempo as a contradiction of the stored raw one
        // and does not rewrite the library (hysteresis is on raw confidence).
        let again = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(again.grid?.bpm ?? 0, 128, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6)
    }
    #else
    func testLiveAnalysisStoresRawAndReturnsCorrected() throws {
        let store = makeStore()
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)
        // The tracker hears 64 BPM (half time) with high confidence; the user doubled it.
        let estimate = LiveBeatEstimate(bpm: 64, frame: 48_000, beatIndexFraction: 0, confidence: 0.9)
        let service = makeService(store: store, estimate: estimate, frame: 48_000)

        let live = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(live.grid?.bpm ?? 0, 128, accuracy: 1e-6, "returned value is corrected")
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6,
                       "stored value is the raw tracker tempo")
        // A second read does not see the corrected tempo as a contradiction of the stored raw one
        // and does not rewrite the library (hysteresis is on raw confidence).
        let again = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(again.grid?.bpm ?? 0, 128, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(store.analysis(for: item.trackID)).grid?.bpm ?? 0, 64, accuracy: 1e-6)
    }
    #endif

    #if os(Windows)
    func testLiveContradictionAndConfidenceUseRawValues() async throws {
        let store = makeStore()
        // Stored LIVE grid at 64 BPM, confidence 0.8. The user doubled the tempo.
        var stored = sampleAnalysis(grid: BeatGrid(bpm: 64, firstBeatSeconds: 0.2, downbeatPhase: 0, confidence: 0.8),
                                    source: .live)
        stored.phrases = nil
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: stored)
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)

        // The tracker still hears 64 BPM: same raw tempo, lower confidence -> the stored grid wins.
        let same = LiveBeatEstimate(bpm: 64, frame: 48_000, beatIndexFraction: 0, confidence: 0.6)
        let service = makeService(store: store, estimate: same, frame: 48_000)
        let result = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(result.grid?.bpm ?? 0, 128, accuracy: 1e-6)
        XCTAssertEqual(result.grid?.confidence ?? 0, 0.8, accuracy: 1e-9, "the more confident stored grid wins")
        XCTAssertEqual(store.analysis(for: item.trackID)?.grid?.bpm ?? 0, 64, accuracy: 1e-9)

        // A confident reading that really contradicts the stored raw tempo (not the corrected one) replaces it.
        let different = LiveBeatEstimate(bpm: 90, frame: 48_000, beatIndexFraction: 0, confidence: 0.9)
        let service2 = makeService(store: store, estimate: different, frame: 48_000)
        let replaced = try XCTUnwrap(service2.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(replaced.grid?.bpm ?? 0, 180, accuracy: 1e-6)
        XCTAssertEqual(store.analysis(for: item.trackID)?.grid?.bpm ?? 0, 90, accuracy: 1e-6)
    }
    #else
    func testLiveContradictionAndConfidenceUseRawValues() throws {
        let store = makeStore()
        // Stored LIVE grid at 64 BPM, confidence 0.8. The user doubled the tempo.
        var stored = sampleAnalysis(grid: BeatGrid(bpm: 64, firstBeatSeconds: 0.2, downbeatPhase: 0, confidence: 0.8),
                                    source: .live)
        stored.phrases = nil
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A", analysis: stored)
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)

        // The tracker still hears 64 BPM: same raw tempo, lower confidence -> the stored grid wins.
        let same = LiveBeatEstimate(bpm: 64, frame: 48_000, beatIndexFraction: 0, confidence: 0.6)
        let service = makeService(store: store, estimate: same, frame: 48_000)
        let result = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(result.grid?.bpm ?? 0, 128, accuracy: 1e-6)
        XCTAssertEqual(result.grid?.confidence ?? 0, 0.8, accuracy: 1e-9, "the more confident stored grid wins")
        XCTAssertEqual(store.analysis(for: item.trackID)?.grid?.bpm ?? 0, 64, accuracy: 1e-9)

        // A confident reading that really contradicts the stored raw tempo (not the corrected one) replaces it.
        let different = LiveBeatEstimate(bpm: 90, frame: 48_000, beatIndexFraction: 0, confidence: 0.9)
        let service2 = makeService(store: store, estimate: different, frame: 48_000)
        let replaced = try XCTUnwrap(service2.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(replaced.grid?.bpm ?? 0, 180, accuracy: 1e-6)
        XCTAssertEqual(store.analysis(for: item.trackID)?.grid?.bpm ?? 0, 90, accuracy: 1e-6)
    }
    #endif

    #if os(Windows)
    func testRecordLiveLoudnessStillWorksWithACorrection() async throws {
        let store = makeStore()
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A",
                          analysis: sampleAnalysis(source: .live))
        let service = makeService(store: store)
        service.recordLiveLoudness(LoudnessInfo(integratedLUFS: -12, peakDBFS: -1), for: item)
        XCTAssertEqual(store.analysis(for: item.trackID)?.loudness?.integratedLUFS ?? 0, -12, accuracy: 1e-9)
        XCTAssertEqual(store.analysis(for: item.trackID)?.grid?.bpm ?? 0, 64, accuracy: 1e-9, "grid stays raw")
    }
    #else
    func testRecordLiveLoudnessStillWorksWithACorrection() throws {
        let store = makeStore()
        store.setTempoMultiplier(trackID: item.trackID, title: "T", artist: "A", multiplier: 2)
        store.setAnalysis(trackID: item.trackID, title: "T", artist: "A",
                          analysis: sampleAnalysis(source: .live))
        let service = makeService(store: store)
        service.recordLiveLoudness(LoudnessInfo(integratedLUFS: -12, peakDBFS: -1), for: item)
        XCTAssertEqual(store.analysis(for: item.trackID)?.loudness?.integratedLUFS ?? 0, -12, accuracy: 1e-9)
        XCTAssertEqual(store.analysis(for: item.trackID)?.grid?.bpm ?? 0, 64, accuracy: 1e-9, "grid stays raw")
    }
    #endif
}

private func assertClose(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}
