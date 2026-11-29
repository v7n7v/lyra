import XCTest
import LyraCore
@testable import LyraDSPCore

// B6 tests: live key/energy on the tap audio, the merge rules, and what AnalysisService remembers.
// All audio is synthesized; no network, no engine, no app.

private let rate = 48_000.0

private enum LiveSynth {
    /// A triad (root + intervals) with a bass root and three harmonics per note, a steady pad. Mono.
    static func chord(rootMidi: Int, intervals: [Int], seconds: Double, amp: Float = 0.12) -> [Float] {
        let count = Int(seconds * rate)
        var out = [Float](repeating: 0, count: count)
        var notes: [(Double, Float)] = []
        for interval in intervals {
            let f = 440 * pow(2, (Double(rootMidi + interval) - 69) / 12)
            for (h, a) in [(1.0, 1.0), (2.0, 0.5), (3.0, 0.25)] as [(Double, Double)] { notes.append((f * h, amp * Float(a))) }
        }
        let bass = 440 * pow(2, (Double(rootMidi - 24) - 69) / 12)
        notes.append((bass, amp * 1.5))
        for (f, a) in notes where f < rate / 2 {
            let step = 2 * Double.pi * f / rate
            for i in 0..<count { out[i] += a * Float(sin(step * Double(i))) }
        }
        return out
    }

    /// Kick-like thumps `perSecond` times a second at level `amp`, over a quiet bed.
    static func thumps(seconds: Double, perSecond: Double, amp: Float) -> [Float] {
        let count = Int(seconds * rate)
        var out = [Float](repeating: 0, count: count)
        let period = Int(rate / perSecond)
        var start = 0
        while start < count {
            let length = min(Int(0.12 * rate), count - start)
            for j in 0..<length {
                let t = Double(j) / rate
                out[start + j] += amp * Float(exp(-t * 28)) * Float(sin(2 * Double.pi * (50 + 80 * exp(-t * 40)) * t))
            }
            start += period
        }
        return out
    }

    static func feed(_ analyzer: LiveKeyEnergyAnalyzer, mono: [Float], block: Int = 512) {
        var position = 0
        while position < mono.count {
            let n = min(block, mono.count - position)
            mono.withUnsafeBufferPointer { p in
                analyzer.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: n)
            }
            position += n
            // Keep the 2 s ring from overflowing, as the 0.5 s timer does in the app.
            if analyzer.pendingFrames > 48_000 { analyzer.drain() }
        }
        analyzer.drain()
    }
}

private final class FinishedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

final class LiveKeyEnergyTests: XCTestCase {

    private func makeAnalyzer() -> LiveKeyEnergyAnalyzer {
        LiveKeyEnergyAnalyzer(sampleRate: rate, checkpointSeconds: 21, analysisSeconds: 24)
    }

    // MARK: Key

    #if os(Windows)
    func testCMajorTriadIsCMajor() async throws {
        let analyzer = makeAnalyzer()
        // C3 root: C-E-G.
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 22))
        let result = try XCTUnwrap(analyzer.result)
        let key = try XCTUnwrap(result.key)
        XCTAssertEqual(key.pitchClass, 0)
        XCTAssertFalse(key.isMinor)
        XCTAssertEqual(key.camelot, "8B")
        XCTAssertGreaterThanOrEqual(key.confidence, LiveAnalysisMerge.minimumKeyConfidence, "a clean triad is merge-confident")
        XCTAssertEqual(result.analyzedSeconds, 21, accuracy: 0.5, "the first checkpoint, at 21 s")
    }
    #else
    func testCMajorTriadIsCMajor() throws {
        let analyzer = makeAnalyzer()
        // C3 root: C-E-G.
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 22))
        let result = try XCTUnwrap(analyzer.result)
        let key = try XCTUnwrap(result.key)
        XCTAssertEqual(key.pitchClass, 0)
        XCTAssertFalse(key.isMinor)
        XCTAssertEqual(key.camelot, "8B")
        XCTAssertGreaterThanOrEqual(key.confidence, LiveAnalysisMerge.minimumKeyConfidence, "a clean triad is merge-confident")
        XCTAssertEqual(result.analyzedSeconds, 21, accuracy: 0.5, "the first checkpoint, at 21 s")
    }
    #endif

    #if os(Windows)
    func testAMinorTriadIsAMinor() async throws {
        let analyzer = makeAnalyzer()
        // A2 root: A-C-E.
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 45, intervals: [0, 3, 7], seconds: 22))
        let key = try XCTUnwrap(analyzer.result?.key)
        XCTAssertEqual(key.pitchClass, 9)
        XCTAssertTrue(key.isMinor)
        XCTAssertEqual(key.camelot, "8A")
        XCTAssertGreaterThanOrEqual(key.confidence, LiveAnalysisMerge.minimumKeyConfidence)
    }
    #else
    func testAMinorTriadIsAMinor() throws {
        let analyzer = makeAnalyzer()
        // A2 root: A-C-E.
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 45, intervals: [0, 3, 7], seconds: 22))
        let key = try XCTUnwrap(analyzer.result?.key)
        XCTAssertEqual(key.pitchClass, 9)
        XCTAssertTrue(key.isMinor)
        XCTAssertEqual(key.camelot, "8A")
        XCTAssertGreaterThanOrEqual(key.confidence, LiveAnalysisMerge.minimumKeyConfidence)
    }
    #endif

    #if os(Windows)
    func testEveryTonicOfAMajorTriadIsFound() async throws {
        for tonic in [2, 7] {   // D, G
            let analyzer = makeAnalyzer()
            LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48 + tonic, intervals: [0, 4, 7], seconds: 22))
            let key = try XCTUnwrap(analyzer.result?.key)
            XCTAssertEqual(key.pitchClass, tonic)
            XCTAssertFalse(key.isMinor)
        }
    }
    #else
    func testEveryTonicOfAMajorTriadIsFound() throws {
        for tonic in [2, 7] {   // D, G
            let analyzer = makeAnalyzer()
            LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48 + tonic, intervals: [0, 4, 7], seconds: 22))
            let key = try XCTUnwrap(analyzer.result?.key)
            XCTAssertEqual(key.pitchClass, tonic)
            XCTAssertFalse(key.isMinor)
        }
    }
    #endif

    func testNothingIsPublishedBeforeTheFirstCheckpointOrFromSilence() {
        let early = makeAnalyzer()
        LiveSynth.feed(early, mono: LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 15))
        XCTAssertNil(early.result)

        let silent = makeAnalyzer()
        LiveSynth.feed(silent, mono: [Float](repeating: 0, count: Int(30 * rate)))
        XCTAssertNil(silent.result, "silence (a paused deck) is not program material")
    }

    #if os(Windows)
    func testSilenceDoesNotCountTowardTheAnalysisWindow() async throws {
        let analyzer = makeAnalyzer()
        // 10 s of music, 40 s of silence (paused), 12 s of music: the checkpoint needs 21 s of music.
        var signal = LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 10)
        signal += [Float](repeating: 0, count: Int(40 * rate))
        signal += LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 12)
        LiveSynth.feed(analyzer, mono: signal)
        let result = try XCTUnwrap(analyzer.result)
        XCTAssertEqual(result.analyzedSeconds, 21, accuracy: 0.6, "the pause is not counted")
        XCTAssertEqual(result.key?.pitchClass, 0)
    }
    #else
    func testSilenceDoesNotCountTowardTheAnalysisWindow() throws {
        let analyzer = makeAnalyzer()
        // 10 s of music, 40 s of silence (paused), 12 s of music: the checkpoint needs 21 s of music.
        var signal = LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 10)
        signal += [Float](repeating: 0, count: Int(40 * rate))
        signal += LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 12)
        LiveSynth.feed(analyzer, mono: signal)
        let result = try XCTUnwrap(analyzer.result)
        XCTAssertEqual(result.analyzedSeconds, 21, accuracy: 0.6, "the pause is not counted")
        XCTAssertEqual(result.key?.pitchClass, 0)
    }
    #endif

    #if os(Windows)
    func testResetForgetsTheOldTrack() async throws {
        let analyzer = makeAnalyzer()
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 22))
        XCTAssertNotNil(analyzer.result)
        analyzer.reset()
        XCTAssertNil(analyzer.result, "a reset clears the result at once")
        analyzer.drain()
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 45, intervals: [0, 3, 7], seconds: 22))
        XCTAssertEqual(analyzer.result?.key?.pitchClass, 9)
        XCTAssertEqual(analyzer.result?.key?.isMinor, true)
    }
    #else
    func testResetForgetsTheOldTrack() throws {
        let analyzer = makeAnalyzer()
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 22))
        XCTAssertNotNil(analyzer.result)
        analyzer.reset()
        XCTAssertNil(analyzer.result, "a reset clears the result at once")
        analyzer.drain()
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 45, intervals: [0, 3, 7], seconds: 22))
        XCTAssertEqual(analyzer.result?.key?.pitchClass, 9)
        XCTAssertEqual(analyzer.result?.key?.isMinor, true)
    }
    #endif

    #if os(Windows)
    func testStopsCollectingOnceTheWindowIsFull() async throws {
        let analyzer = makeAnalyzer()
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 30))
        let result = try XCTUnwrap(analyzer.result)
        XCTAssertEqual(result.analyzedSeconds, 24, accuracy: 0.2, "capped at analysisSeconds")
        // The audio thread now skips the copy altogether.
        let silence = [Float](repeating: 0.1, count: 1024)
        silence.withUnsafeBufferPointer { analyzer.process(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: 1024) }
        XCTAssertEqual(analyzer.pendingFrames, 0)
    }
    #else
    func testStopsCollectingOnceTheWindowIsFull() throws {
        let analyzer = makeAnalyzer()
        LiveSynth.feed(analyzer, mono: LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 30))
        let result = try XCTUnwrap(analyzer.result)
        XCTAssertEqual(result.analyzedSeconds, 24, accuracy: 0.2, "capped at analysisSeconds")
        // The audio thread now skips the copy altogether.
        let silence = [Float](repeating: 0.1, count: 1024)
        silence.withUnsafeBufferPointer { analyzer.process(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: 1024) }
        XCTAssertEqual(analyzer.pendingFrames, 0)
    }
    #endif

    // MARK: Ring handoff

    #if os(Windows)
    func testRingHandoffAcrossThreadsLosesNothing() async throws {
        // The audio thread writes odd-sized blocks while another thread drains: the analysis sees every frame,
        // so the result equals the single-threaded one.
        let analyzer = makeAnalyzer()
        let signal = LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 22)
        let producerDone = expectation(description: "producer finished")
        let finished = FinishedFlag()
        let producer = Thread {
            var position = 0
            var seed: UInt64 = 5
            while position < signal.count {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n = min(1 + Int(seed >> 52) % 1500, signal.count - position)
                // Never outrun the 2 s ring: wait for the consumer (a real tap overwrites instead, which is fine).
                while analyzer.pendingFrames > 60_000 { usleep(200) }
                signal.withUnsafeBufferPointer { p in
                    analyzer.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: n)
                }
                position += n
            }
            finished.set()
            producerDone.fulfill()
        }
        producer.start()
        while !finished.isSet || analyzer.pendingFrames > 0 {
            analyzer.drain()
            usleep(500)
        }
        await fulfillment(of: [producerDone], timeout: 30)
        analyzer.drain()
        let result = try XCTUnwrap(analyzer.result)
        XCTAssertEqual(result.analyzedSeconds, 22, accuracy: 0.05, "no frame was dropped or duplicated")
        XCTAssertEqual(result.key?.pitchClass, 0)
        XCTAssertEqual(result.key?.isMinor, false)
    }
    #else
    func testRingHandoffAcrossThreadsLosesNothing() throws {
        // The audio thread writes odd-sized blocks while another thread drains: the analysis sees every frame,
        // so the result equals the single-threaded one.
        let analyzer = makeAnalyzer()
        let signal = LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 22)
        let producerDone = expectation(description: "producer finished")
        let finished = FinishedFlag()
        let producer = Thread {
            var position = 0
            var seed: UInt64 = 5
            while position < signal.count {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let n = min(1 + Int(seed >> 52) % 1500, signal.count - position)
                // Never outrun the 2 s ring: wait for the consumer (a real tap overwrites instead, which is fine).
                while analyzer.pendingFrames > 60_000 { usleep(200) }
                signal.withUnsafeBufferPointer { p in
                    analyzer.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: n)
                }
                position += n
            }
            finished.set()
            producerDone.fulfill()
        }
        producer.start()
        while !finished.isSet || analyzer.pendingFrames > 0 {
            analyzer.drain()
            usleep(500)
        }
        wait(for: [producerDone], timeout: 30)
        analyzer.drain()
        let result = try XCTUnwrap(analyzer.result)
        XCTAssertEqual(result.analyzedSeconds, 22, accuracy: 0.05, "no frame was dropped or duplicated")
        XCTAssertEqual(result.key?.pitchClass, 0)
        XCTAssertEqual(result.key?.isMinor, false)
    }
    #endif

    func testRingDropsInsteadOfBlockingWhenTheConsumerIsAbsent() {
        let analyzer = makeAnalyzer()
        let block = [Float](repeating: 0.1, count: 4096)
        for _ in 0..<100 {   // 8.5 s into a 2 s ring, never drained: must return promptly
            block.withUnsafeBufferPointer { analyzer.process(left: $0.baseAddress!, right: $0.baseAddress!, frameCount: 4096) }
        }
        XCTAssertLessThanOrEqual(analyzer.pendingFrames, 131_072)
    }

    // MARK: Energy

    #if os(Windows)
    func testEnergyRisesWithLoudnessAndOnsetDensity() async throws {
        func energy(perSecond: Double, amp: Float) throws -> Double {
            let analyzer = makeAnalyzer()
            // A steady quiet bed so the key detector has something, plus the thumps.
            var signal = LiveSynth.thumps(seconds: 24, perSecond: perSecond, amp: amp)
            let bed = LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 24, amp: 0.02)
            for i in 0..<signal.count { signal[i] += bed[i] }
            LiveSynth.feed(analyzer, mono: signal)
            return try XCTUnwrap(analyzer.result?.energyScore)
        }
        let quietSparse = try energy(perSecond: 1, amp: 0.15)
        let louderSparse = try energy(perSecond: 1, amp: 0.8)
        let loudDense = try energy(perSecond: 4, amp: 0.8)
        XCTAssertLessThan(quietSparse, louderSparse, "louder is more energetic")
        XCTAssertLessThan(louderSparse, loudDense, "denser onsets are more energetic")
        for e in [quietSparse, louderSparse, loudDense] { XCTAssertTrue((1.0...10.0).contains(e)) }
    }
    #else
    func testEnergyRisesWithLoudnessAndOnsetDensity() throws {
        func energy(perSecond: Double, amp: Float) throws -> Double {
            let analyzer = makeAnalyzer()
            // A steady quiet bed so the key detector has something, plus the thumps.
            var signal = LiveSynth.thumps(seconds: 24, perSecond: perSecond, amp: amp)
            let bed = LiveSynth.chord(rootMidi: 48, intervals: [0, 4, 7], seconds: 24, amp: 0.02)
            for i in 0..<signal.count { signal[i] += bed[i] }
            LiveSynth.feed(analyzer, mono: signal)
            return try XCTUnwrap(analyzer.result?.energyScore)
        }
        let quietSparse = try energy(perSecond: 1, amp: 0.15)
        let louderSparse = try energy(perSecond: 1, amp: 0.8)
        let loudDense = try energy(perSecond: 4, amp: 0.8)
        XCTAssertLessThan(quietSparse, louderSparse, "louder is more energetic")
        XCTAssertLessThan(louderSparse, loudDense, "denser onsets are more energetic")
        for e in [quietSparse, louderSparse, loudDense] { XCTAssertTrue((1.0...10.0).contains(e)) }
    }
    #endif

    #if os(Windows)
    func testEnergyAnalyzerScaleMatchesTheOfflineAnalyzer() async throws {
        // The live number is EnergyAnalyzer's own score for the audio heard.
        let analyzer = makeAnalyzer()
        let signal = LiveSynth.thumps(seconds: 24, perSecond: 2, amp: 0.6)
        LiveSynth.feed(analyzer, mono: signal)
        let live = try XCTUnwrap(analyzer.result?.energyScore)
        let offline = EnergyAnalyzer.analyze(mono: Array(signal[0..<Int(24 * rate)]), sampleRate: rate, grid: nil).score
        XCTAssertEqual(live, offline, accuracy: 0.05)
    }
    #else
    func testEnergyAnalyzerScaleMatchesTheOfflineAnalyzer() throws {
        // The live number is EnergyAnalyzer's own score for the audio heard.
        let analyzer = makeAnalyzer()
        let signal = LiveSynth.thumps(seconds: 24, perSecond: 2, amp: 0.6)
        LiveSynth.feed(analyzer, mono: signal)
        let live = try XCTUnwrap(analyzer.result?.energyScore)
        let offline = EnergyAnalyzer.analyze(mono: Array(signal[0..<Int(24 * rate)]), sampleRate: rate, grid: nil).score
        XCTAssertEqual(live, offline, accuracy: 0.05)
    }
    #endif
}

// MARK: - Merge rules

final class LiveAnalysisMergeTests: XCTestCase {
    private let key = MusicalKey(pitchClass: 0, isMinor: false, confidence: 0.8)
    private func result(seconds: Double = 60, key: MusicalKey? = MusicalKey(pitchClass: 0, isMinor: false, confidence: 0.8),
                        energy: Double? = 7) -> LiveKeyEnergyResult {
        LiveKeyEnergyResult(key: key, energyScore: energy, analyzedSeconds: seconds)
    }

    func testConfidentThreshold() {
        XCTAssertTrue(LiveAnalysisMerge.isConfident(result()))
        XCTAssertFalse(LiveAnalysisMerge.isConfident(nil))
        XCTAssertFalse(LiveAnalysisMerge.isConfident(result(seconds: 29)), "needs 30 s of audio")
        XCTAssertFalse(LiveAnalysisMerge.isConfident(result(key: MusicalKey(pitchClass: 0, isMinor: false, confidence: 0.3), energy: nil)),
                       "a weak key alone is not confident")
        XCTAssertTrue(LiveAnalysisMerge.isConfident(result(key: nil, energy: 5)), "energy alone is")
    }

    func testLiveNeverOverwritesOfflineOrManualAnalysis() {
        let offlineKey = MusicalKey(pitchClass: 9, isMinor: true, confidence: 0.2)
        let offline = TrackAnalysis(source: .offline, durationSeconds: 200, key: offlineKey,
                                    energy: EnergyProfile(score: 3, curve: [0.1], vocalPresence: [0], curveIsPerBar: false))
        XCTAssertEqual(LiveAnalysisMerge.merging(result(), into: offline), offline)

        let manual = TrackAnalysis(source: .manual, durationSeconds: 200)
        XCTAssertEqual(LiveAnalysisMerge.merging(result(), into: manual), manual)
    }

    func testLiveFillsAnEmptyLiveAnalysis() {
        let merged = LiveAnalysisMerge.merging(result(), into: TrackAnalysis(source: .live, durationSeconds: 200))
        XCTAssertEqual(merged.key, key)
        XCTAssertEqual(merged.energy?.score, 7)
        XCTAssertEqual(merged.energy?.curve, [], "the first minute is not the whole track: score only")
        XCTAssertEqual(merged.source, .live)
    }

    func testLiveKeyReplacesOnlyWhenAtLeastAsConfident() {
        let stored = TrackAnalysis(source: .live, durationSeconds: 200,
                                   key: MusicalKey(pitchClass: 7, isMinor: false, confidence: 0.9))
        let weaker = LiveAnalysisMerge.merging(result(), into: stored)   // 0.8 < 0.9
        XCTAssertEqual(weaker.key?.pitchClass, 7)
        let stronger = LiveAnalysisMerge.merging(
            result(key: MusicalKey(pitchClass: 2, isMinor: true, confidence: 0.95)), into: stored)
        XCTAssertEqual(stronger.key?.pitchClass, 2)
        // An unconfident key never lands, even on an empty analysis; energy still does.
        let unsure = LiveAnalysisMerge.merging(
            result(key: MusicalKey(pitchClass: 4, isMinor: false, confidence: 0.2)),
            into: TrackAnalysis(source: .live, durationSeconds: 200))
        XCTAssertNil(unsure.key)
        XCTAssertEqual(unsure.energy?.score, 7)
    }

    func testTooLittleAudioMergesNothing() {
        let base = TrackAnalysis(source: .live, durationSeconds: 200)
        XCTAssertEqual(LiveAnalysisMerge.merging(result(seconds: 12), into: base), base)
        XCTAssertEqual(LiveAnalysisMerge.merging(nil, into: base), base)
    }
}

// MARK: - AnalysisService remembers live analysis

@MainActor
final class LiveRememberingTests: XCTestCase {
    private let item = QueueItem(source: .youtube(videoID: "abcdefghijk"), title: "Stream", artist: "Art", durationSeconds: 200)

    private func makeStore() -> CueStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b6-store-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return CueStore(storageURL: url)
    }

    private func makeService(store: CueStore, estimate: LiveBeatEstimate? = nil, heard: LiveKeyEnergyResult? = nil,
                             position: Double = 90) -> AnalysisService {
        let service = AnalysisService(cueStore: store, sampleRate: 48_000, liveEstimate: { _ in estimate }, liveFrame: { _ in 0 })
        service.trackPositionProvider = { _ in position }
        service.liveKeyEnergySource = { _ in heard }
        return service
    }

    private let heard = LiveKeyEnergyResult(key: MusicalKey(pitchClass: 2, isMinor: true, confidence: 0.9),
                                            energyScore: 6.5, analyzedSeconds: 60)

    func testConfidentLiveGridKeyEnergyAreStoredAndReturnedNextTime() async throws {
        let store = makeStore()
        let estimate = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.9)
        let service = makeService(store: store, estimate: estimate, heard: heard)
        let live = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(live.key?.camelot, "7A")
        XCTAssertEqual(live.energy?.score, 6.5)
        XCTAssertEqual(live.grid?.bpm ?? 0, 120, accuracy: 1e-9)

        let stored = try XCTUnwrap(store.analysis(for: item.trackID))
        XCTAssertEqual(stored.source, .live)
        XCTAssertEqual(stored.key, heard.key)
        XCTAssertEqual(stored.energy?.score, 6.5)
        XCTAssertEqual(stored.grid?.bpm ?? 0, 120, accuracy: 1e-9)

        // The next time the song is incoming (a fresh service, nothing live), analyze() returns it.
        let later = makeService(store: store)
        let again = await later.analyze(item)
        XCTAssertEqual(again?.key, heard.key)
        XCTAssertEqual(again?.grid?.bpm ?? 0, 120, accuracy: 1e-9)
        XCTAssertEqual(later.cachedAnalysis(for: item)?.energy?.score, 6.5)
    }

    #if os(Windows)
    func testKeyAndEnergyAreRememberedEvenWithoutAGrid() async throws {
        let store = makeStore()
        let service = makeService(store: store, heard: heard)
        _ = service.liveAnalysis(for: item, on: .a)
        let stored = try XCTUnwrap(store.analysis(for: item.trackID))
        XCTAssertEqual(stored.key, heard.key)
        XCTAssertNil(stored.grid)
    }
    #else
    func testKeyAndEnergyAreRememberedEvenWithoutAGrid() throws {
        let store = makeStore()
        let service = makeService(store: store, heard: heard)
        _ = service.liveAnalysis(for: item, on: .a)
        let stored = try XCTUnwrap(store.analysis(for: item.trackID))
        XCTAssertEqual(stored.key, heard.key)
        XCTAssertNil(stored.grid)
    }
    #endif

    #if os(Windows)
    func testAnUnconfidentGridIsNotPersistedByTheKeyPath() async throws {
        let store = makeStore()
        let weakGrid = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.4)
        let service = makeService(store: store, estimate: weakGrid, heard: heard)
        let live = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(live.grid?.confidence ?? 0, 0.4, accuracy: 1e-9, "handed out to the caller")
        XCTAssertNil(try XCTUnwrap(store.analysis(for: item.trackID)).grid, "but not kept")
    }
    #else
    func testAnUnconfidentGridIsNotPersistedByTheKeyPath() throws {
        let store = makeStore()
        let weakGrid = LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.4)
        let service = makeService(store: store, estimate: weakGrid, heard: heard)
        let live = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(live.grid?.confidence ?? 0, 0.4, accuracy: 1e-9, "handed out to the caller")
        XCTAssertNil(try XCTUnwrap(store.analysis(for: item.trackID)).grid, "but not kept")
    }
    #endif

    #if os(Windows)
    func testLiveNeverOverwritesOfflineAnalysisInTheService() async throws {
        let store = makeStore()
        let offline = TrackAnalysis(source: .offline, durationSeconds: 200,
                                    grid: BeatGrid(bpm: 128, firstBeatSeconds: 0.1, confidence: 0.95),
                                    key: MusicalKey(pitchClass: 9, isMinor: true, confidence: 0.3))
        store.setAnalysis(trackID: item.trackID, title: "", artist: "", analysis: offline)
        let service = makeService(store: store, estimate: LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.9),
                                  heard: heard)
        let served = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(served.key, offline.key)
        XCTAssertEqual(store.analysis(for: item.trackID), offline)
    }
    #else
    func testLiveNeverOverwritesOfflineAnalysisInTheService() throws {
        let store = makeStore()
        let offline = TrackAnalysis(source: .offline, durationSeconds: 200,
                                    grid: BeatGrid(bpm: 128, firstBeatSeconds: 0.1, confidence: 0.95),
                                    key: MusicalKey(pitchClass: 9, isMinor: true, confidence: 0.3))
        store.setAnalysis(trackID: item.trackID, title: "", artist: "", analysis: offline)
        let service = makeService(store: store, estimate: LiveBeatEstimate(bpm: 120, frame: 0, beatIndexFraction: 0, confidence: 0.9),
                                  heard: heard)
        let served = try XCTUnwrap(service.liveAnalysis(for: item, on: .a))
        XCTAssertEqual(served.key, offline.key)
        XCTAssertEqual(store.analysis(for: item.trackID), offline)
    }
    #endif

    func testResultFromAnotherTrackIsRefusedUntilItPlausiblyBelongsHere() {
        // 60 s of audio analysed but the deck is only 10 s into the new track: the analyzer was not reset.
        let store = makeStore()
        let service = makeService(store: store, heard: heard, position: 10)
        XCTAssertNil(service.liveAnalysis(for: item, on: .a)?.key)
        XCTAssertNil(store.analysis(for: item.trackID))
    }

    func testTheAnalyzerIsResetWhenANewTrackAppearsOnADeck() {
        let store = makeStore()
        var resets: [DeckID] = []
        let service = makeService(store: store, heard: heard)
        service.liveKeyEnergyReset = { resets.append($0) }
        // First sight of the track: reset, and the (possibly stale) result is not merged on this call.
        XCTAssertNil(service.liveAnalysis(for: item, on: .a)?.key)
        XCTAssertEqual(resets, [.a])
        // Same track again: merged, no further reset.
        XCTAssertEqual(service.liveAnalysis(for: item, on: .a)?.key, heard.key)
        XCTAssertEqual(resets, [.a])
        // A different track on the same deck resets again.
        let other = QueueItem(source: .youtube(videoID: "zzzzzzzzzzz"), title: "Other", artist: "Art")
        XCTAssertNil(service.liveAnalysis(for: other, on: .a)?.key)
        XCTAssertEqual(resets, [.a, .a])
        XCTAssertNil(store.analysis(for: other.trackID))
    }

    func testNothingIsRememberedWhenNotConfident() {
        let store = makeStore()
        let thin = LiveKeyEnergyResult(key: MusicalKey(pitchClass: 2, isMinor: true, confidence: 0.9),
                                       energyScore: 6, analyzedSeconds: 20)
        let service = makeService(store: store, heard: thin)
        XCTAssertNil(service.liveAnalysis(for: item, on: .a)?.key)
        XCTAssertNil(store.analysis(for: item.trackID))
    }

    #if os(Windows)
    func testRepeatedTicksDoNotRewriteTheStore() async throws {
        let store = makeStore()
        let service = makeService(store: store, heard: heard)
        _ = service.liveAnalysis(for: item, on: .a)
        let first = try XCTUnwrap(store.analysis(for: item.trackID))
        for _ in 0..<5 { _ = service.liveAnalysis(for: item, on: .a) }
        XCTAssertEqual(store.analysis(for: item.trackID), first)
    }
    #else
    func testRepeatedTicksDoNotRewriteTheStore() throws {
        let store = makeStore()
        let service = makeService(store: store, heard: heard)
        _ = service.liveAnalysis(for: item, on: .a)
        let first = try XCTUnwrap(store.analysis(for: item.trackID))
        for _ in 0..<5 { _ = service.liveAnalysis(for: item, on: .a) }
        XCTAssertEqual(store.analysis(for: item.trackID), first)
    }
    #endif
}

// MARK: - End to end: engine stream path -> AnalysisService -> CueStore

@MainActor
final class LiveKeyEnergyEngineWiringTests: XCTestCase {
    /// Streams `mono` through a deck's tap ring and the engine's render path, one second at a time.
    private func stream(_ engine: DualDeckAudioEngine, _ mono: [Float], deck: DeckID = .a) {
        let second = Int(rate)
        var position = 0
        while position + second <= mono.count {
            let slice = Array(mono[position..<(position + second)])
            engine.pushTapAudioForTesting(deck, left: slice, right: slice)
            _ = engine.renderOfflineForTesting(frames: second)
            engine.drainLiveKeyEnergyForTesting(deck)
            position += second
        }
    }

    #if os(Windows)
    func testStreamTapFeedReachesLiveAnalysisAndASecondTrackIsAnalysedAfterReset() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b6-wiring-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = CueStore(storageURL: url)
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        let service = AnalysisService(cueStore: store, engine: engine)
        service.trackPositionProvider = { _ in 120 }
        let first = QueueItem(source: .youtube(videoID: "firstfirst1"), title: "First", artist: "A", durationSeconds: 200)
        let second = QueueItem(source: .youtube(videoID: "secondsecon"), title: "Second", artist: "B", durationSeconds: 200)

        // Nothing heard yet.
        XCTAssertNil(engine.liveKeyEnergy(for: .a))
        XCTAssertNil(service.liveAnalysis(for: first, on: .a)?.key)

        // D minor pad for 40 s through the stream path.
        stream(engine, LiveSynth.chord(rootMidi: 62, intervals: [0, 3, 7], seconds: 40))
        let heardFirst = try XCTUnwrap(engine.liveKeyEnergy(for: .a), "the stream tap never fed the analyzer")
        XCTAssertGreaterThanOrEqual(heardFirst.analyzedSeconds, LiveAnalysisMerge.minimumSeconds)
        let live = try XCTUnwrap(service.liveAnalysis(for: first, on: .a))
        XCTAssertEqual(live.key?.pitchClass, 2)
        XCTAssertEqual(live.key?.isMinor, true)
        XCTAssertNotNil(live.energy)
        XCTAssertEqual(store.analysis(for: first.trackID)?.key?.pitchClass, 2, "remembered for next time")

        // A new track loads on the same deck: the app resets live analysis; the listener starts afresh.
        engine.resetLiveAnalysis(for: .a)
        engine.drainLiveKeyEnergyForTesting(.a)
        XCTAssertNil(engine.liveKeyEnergy(for: .a))
        stream(engine, LiveSynth.chord(rootMidi: 60, intervals: [0, 4, 7], seconds: 40))
        let liveSecond = try XCTUnwrap(service.liveAnalysis(for: second, on: .a))
        XCTAssertEqual(liveSecond.key?.pitchClass, 0)
        XCTAssertEqual(liveSecond.key?.isMinor, false)
        XCTAssertEqual(store.analysis(for: second.trackID)?.key?.pitchClass, 0)
        XCTAssertEqual(store.analysis(for: first.trackID)?.key?.pitchClass, 2, "first track's memory is untouched")
    }
    #else
    func testStreamTapFeedReachesLiveAnalysisAndASecondTrackIsAnalysedAfterReset() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b6-wiring-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = CueStore(storageURL: url)
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        let service = AnalysisService(cueStore: store, engine: engine)
        service.trackPositionProvider = { _ in 120 }
        let first = QueueItem(source: .youtube(videoID: "firstfirst1"), title: "First", artist: "A", durationSeconds: 200)
        let second = QueueItem(source: .youtube(videoID: "secondsecon"), title: "Second", artist: "B", durationSeconds: 200)

        // Nothing heard yet.
        XCTAssertNil(engine.liveKeyEnergy(for: .a))
        XCTAssertNil(service.liveAnalysis(for: first, on: .a)?.key)

        // D minor pad for 40 s through the stream path.
        stream(engine, LiveSynth.chord(rootMidi: 62, intervals: [0, 3, 7], seconds: 40))
        let heardFirst = try XCTUnwrap(engine.liveKeyEnergy(for: .a), "the stream tap never fed the analyzer")
        XCTAssertGreaterThanOrEqual(heardFirst.analyzedSeconds, LiveAnalysisMerge.minimumSeconds)
        let live = try XCTUnwrap(service.liveAnalysis(for: first, on: .a))
        XCTAssertEqual(live.key?.pitchClass, 2)
        XCTAssertEqual(live.key?.isMinor, true)
        XCTAssertNotNil(live.energy)
        XCTAssertEqual(store.analysis(for: first.trackID)?.key?.pitchClass, 2, "remembered for next time")

        // A new track loads on the same deck: the app resets live analysis; the listener starts afresh.
        engine.resetLiveAnalysis(for: .a)
        engine.drainLiveKeyEnergyForTesting(.a)
        XCTAssertNil(engine.liveKeyEnergy(for: .a))
        stream(engine, LiveSynth.chord(rootMidi: 60, intervals: [0, 4, 7], seconds: 40))
        let liveSecond = try XCTUnwrap(service.liveAnalysis(for: second, on: .a))
        XCTAssertEqual(liveSecond.key?.pitchClass, 0)
        XCTAssertEqual(liveSecond.key?.isMinor, false)
        XCTAssertEqual(store.analysis(for: second.trackID)?.key?.pitchClass, 0)
        XCTAssertEqual(store.analysis(for: first.trackID)?.key?.pitchClass, 2, "first track's memory is untouched")
    }
    #endif

    func testLocalDeckIsNotListenedTo() {
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: true)
        stream(engine, LiveSynth.chord(rootMidi: 62, intervals: [0, 3, 7], seconds: 35))
        XCTAssertNil(engine.liveKeyEnergy(for: .a))
    }
}
