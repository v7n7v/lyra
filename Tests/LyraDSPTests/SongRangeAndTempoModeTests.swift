import XCTest
@testable import LyraCore
@testable import LyraDSP

// M7 engine logic: the exact-BPM override and the song range (mix-in / mix-out, hot cue hint) as
// `AnalysisService` hands them out, `MixPointFinder` honouring them, the Autopilot tempo modes
// (hold native / sync / sync then glide) and blends of 8 and 64 beats.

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

// MARK: - BeatGrid.withTempo

final class BeatGridOverrideTests: XCTestCase {
    func testWithTempoKeepsPhaseAndDropsPerBeatTimes() {
        let g = BeatGrid(bpm: 120, firstBeatSeconds: 0.37, beatsPerBar: 4, downbeatPhase: 2, confidence: 0.83,
                         beatTimes: (0..<64).map { 0.37 + Double($0) * 0.5 })
        let o = g.withTempo(124.5)
        XCTAssertEqual(o.bpm, 124.5, accuracy: 1e-12)
        XCTAssertEqual(o.firstBeatSeconds, 0.37, accuracy: 1e-12)
        XCTAssertEqual(o.downbeatPhase, 2)
        XCTAssertEqual(o.beatsPerBar, 4)
        XCTAssertEqual(o.confidence, 0.83, accuracy: 1e-12)
        XCTAssertNil(o.beatTimes, "a constant grid at the exact tempo")
        // The anchor beat is still a beat, and beats are exactly 60 / 124.5 s apart.
        XCTAssertEqual(o.time(ofBeat: 0), 0.37, accuracy: 1e-12)
        XCTAssertEqual(o.time(ofBeat: 100) - o.time(ofBeat: 99), 60 / 124.5, accuracy: 1e-9)
        XCTAssertTrue(o.isDownbeat(2))
    }

    func testWithTempoRejectsUnusableTempos() {
        let g = BeatGrid(bpm: 120, firstBeatSeconds: 0.2, confidence: 0.9)
        for bad in [0, -5, 39.9, 250.1, .nan, .infinity] as [Double] {
            XCTAssertEqual(g.withTempo(bad), g, "\(bad)")
        }
        XCTAssertEqual(g.withTempo(40).bpm, 40)
        XCTAssertEqual(g.withTempo(250).bpm, 250)
    }

    func testAnalysisOverrideKeepsEverythingButTheGrid() {
        // Same octave as the raw grid: the phrase indices stay as they are.
        let same = gridAnalysis(bpm: 100, beats: 16)
        let s = same.applyingBPMOverride(101)
        XCTAssertEqual(s.grid?.bpm ?? 0, 101, accuracy: 1e-12)
        XCTAssertEqual(s.phrases, same.phrases, "same-octave override keeps the phrase indices")
        XCTAssertEqual(s.grid?.firstBeatSeconds, same.grid?.firstBeatSeconds)

        // Other octave (a x2-corrected track nudged): the phrase map is read at x2 first.
        let a = gridAnalysis(bpm: 64, beats: 16)
        let o = a.applyingBPMOverride(128.4)
        XCTAssertEqual(o.grid?.bpm ?? 0, 128.4, accuracy: 1e-12)
        XCTAssertEqual(o.phrases, a.applyingTempoMultiplier(2).phrases, "phrase indices follow the octave")
        XCTAssertNotEqual(o.phrases, a.phrases)
        let h = gridAnalysis(bpm: 130, beats: 16).applyingBPMOverride(65.2)
        XCTAssertEqual(h.phrases, gridAnalysis(bpm: 130, beats: 16).applyingTempoMultiplier(0.5).phrases)
        XCTAssertEqual(o.key, a.key)
        XCTAssertEqual(o.loudness, a.loudness)
        XCTAssertEqual(o.grid?.confidence, a.grid?.confidence)
        XCTAssertEqual(a.applyingBPMOverride(nil), a)
        let gridless = TrackAnalysis(source: .manual, durationSeconds: 100)
        XCTAssertNil(gridless.applyingBPMOverride(120).grid, "an override needs a phase: no grid stays no grid")
    }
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

// MARK: - MixPointFinder with a song range

final class MixPointFinderSongRangeTests: XCTestCase {
    private let spb = 60.0 / 128

    private func outgoing(_ range: SongRange?, duration: Double = 300) -> TrackAnalysis {
        var a = makeAnalysis(bpm: 128, duration: duration)   // first beat 0.2 s, phrases every 32 beats
        a.songRange = range
        return a
    }

    private func incoming(_ range: SongRange?, loudness: LoudnessInfo? = nil) -> TrackAnalysis {
        var a = makeAnalysis(bpm: 128, duration: 300)
        a.songRange = range
        a.loudness = loudness
        return a
    }

    private func beatMatched(_ p: MixPoint) -> (outBeat: Int, outSeconds: Double, inBeat: Int, inSeconds: Double)? {
        if case .beatMatched(let ob, let os, let ib, let isec) = p { return (ob, os, ib, isec) }
        return nil
    }

    func testMixOutBecomesBeatZeroOnTheNearestBar() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let p = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(SongRange(mixOutSeconds: 150.0)),
                                                              incoming: incoming(nil), layout: layout)))
        // Beat 320 sits at 0.2 + 320 * spb = 150.2 s, a bar line.
        XCTAssertEqual(p.outBeat, 320)
        XCTAssertEqual(p.outSeconds, 0.2 + 320 * spb, accuracy: 1e-9)
        // 150.9 s is beat 321.3: the nearest bar line (within two beats) is 320.
        let q = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(SongRange(mixOutSeconds: 150.9)),
                                                              incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(q.outBeat, 320)
        // 152.0 s is beat 323.8: the bar line at 324.
        let r = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(SongRange(mixOutSeconds: 152.0)),
                                                              incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(r.outBeat, 324)
    }

    func testAnOverrideInAnotherOctaveStillMixesOutNearTheRealOutro() throws {
        // Raw grid 64 BPM (half-time detection), outro marker at raw beat 97 = 1.0 + 96 * 0.9375 = 91 s.
        let raw = gridAnalysis(bpm: 64, first: 1.0, phase: 1, duration: 160)
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let override = raw.applyingBPMOverride(128.4)
        let p = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: override, incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(p.outSeconds, 91, accuracy: 6, "the mix-out stays at the real outro, not at half of it: \(p.outSeconds)")
        // The old mistake (raw indices on the doubled grid) would have put it near 46 s.
        XCTAssertGreaterThan(p.outSeconds, 70)
    }

    func testMixOutForASlamKindStartsTheRunUpThere() throws {
        let layout = RecipeFactory.layout(kind: .echoOut, lengthBeats: 16)
        XCTAssertGreaterThan(layout.audibleEntryBeat, 0)
        let p = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(SongRange(mixOutSeconds: 150.2)),
                                                              incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(Double(p.outBeat), 320 + layout.audibleEntryBeat, "the user's point is transition beat 0, the drop comes later")
    }

    func testMixOutThatDoesNotFitFallsBackToTheNormalSearch() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let normal = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(nil), incoming: incoming(nil), layout: layout)))
        // 295 s leaves less than a 32-beat blend before the end of a 300 s track.
        let late = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(SongRange(mixOutSeconds: 295)),
                                                                 incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(late.outBeat, normal.outBeat)
        // The audible end counts too: a silent tail (audible end 200 s) makes 190 s not fit a 32-beat (15 s) blend.
        var silentTail = outgoing(SongRange(mixOutSeconds: 190))
        silentTail.loudness = LoudnessInfo(integratedLUFS: -9, peakDBFS: -1, audibleStartSeconds: 0, audibleEndSeconds: 200)
        var silentTailNormal = silentTail
        silentTailNormal.songRange = nil
        let cut = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: silentTail, incoming: incoming(nil), layout: layout)))
        let cutNormal = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: silentTailNormal, incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(cut.outBeat, cutNormal.outBeat)
        // ... while 180 s fits and is honoured.
        silentTail.songRange = SongRange(mixOutSeconds: 180)
        let fits = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: silentTail, incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(fits.outBeat, 384, "180 s is beat 383.6, nearest bar line 384")
    }

    func testMixInReplacesThePhraseBasedEntry() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        // 61 s is beat 129.7 -> 130, which is not a phrase start.
        let p = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(nil), incoming: incoming(SongRange(mixInSeconds: 61)),
                                                              layout: layout)))
        XCTAssertEqual(p.inBeat, 130)
        XCTAssertEqual(p.inSeconds, 0.2 + 130 * spb, accuracy: 1e-9)
        let normal = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(nil), incoming: incoming(nil), layout: layout)))
        XCTAssertEqual(normal.inBeat, 0)
    }

    func testMixInIsNeverBeforeTheAudibleStartOrTheStreamLeadMinimum() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let audible = LoudnessInfo(integratedLUFS: -9, peakDBFS: -1, audibleStartSeconds: 10, audibleEndSeconds: 290)
        let p = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(nil),
                                                              incoming: incoming(SongRange(mixInSeconds: 2), loudness: audible),
                                                              layout: layout)))
        XCTAssertGreaterThanOrEqual(p.inSeconds, 10 - MixPointFinder.audibleStartSlackSeconds - 1e-9)
        XCTAssertLessThan(p.inSeconds, 10 + spb + 1e-9, "the first beat at or after the audible start")

        let lead = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(nil), incoming: incoming(SongRange(mixInSeconds: 2)),
                                                                 layout: layout, minimumIncomingEntrySeconds: 20)))
        XCTAssertGreaterThanOrEqual(lead.inSeconds, 20)
    }

    func testMixInTooCloseToTheEndIsIgnored() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let p = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: outgoing(nil), incoming: incoming(SongRange(mixInSeconds: 299)),
                                                              layout: layout)))
        XCTAssertEqual(p.inBeat, 0, "less than 8 beats of the track would remain: the hint is dropped")
    }

    func testGridlessPlansUseTheSecondsDirectly() {
        var out = outgoing(SongRange(mixOutSeconds: 100))
        out.grid?.confidence = 0.2                       // not beat-matchable
        var inc = incoming(SongRange(mixInSeconds: 45))
        inc.grid = nil
        let fade = RecipeFactory.layout(kind: .crossfade, lengthBeats: 16)
        guard case .nonBeatmatched(let outSeconds, let inSeconds) = MixPointFinder.find(outgoing: out, incoming: inc, layout: fade) else {
            return XCTFail("expected a non-beat-matched mix point")
        }
        XCTAssertEqual(outSeconds, 100, accuracy: 1e-9)
        XCTAssertEqual(inSeconds, 45, accuracy: 1e-9)

        // Slam kind: the drop is the entry beats later.
        let echo = RecipeFactory.layout(kind: .echoOut, lengthBeats: 16)
        guard case .nonBeatmatched(let echoOut, _) = MixPointFinder.find(outgoing: out, incoming: inc, layout: echo) else {
            return XCTFail("expected a non-beat-matched mix point")
        }
        XCTAssertEqual(echoOut, 100 + echo.audibleEntryBeat * spb, accuracy: 1e-9)

        // Does not fit before the end: the usual placement.
        var late = out
        late.songRange = SongRange(mixOutSeconds: 299)
        guard case .nonBeatmatched(let lateSeconds, _) = MixPointFinder.find(outgoing: late, incoming: inc, layout: fade) else {
            return XCTFail("expected a non-beat-matched mix point")
        }
        XCTAssertLessThan(lateSeconds, 299)
        XCTAssertLessThanOrEqual(lateSeconds, 300 - 16 * spb)
    }

    func testPlansCarryTheUserMixInAsTheIncomingStart() {
        // A crossfade between gridless tracks: the plan starts the incoming deck at the user's mix-in.
        var out = TrackAnalysis(source: .manual, durationSeconds: 240)
        out.songRange = SongRange(mixOutSeconds: 120)
        var inc = TrackAnalysis(source: .manual, durationSeconds: 240)
        inc.songRange = SongRange(mixInSeconds: 33)
        let plan = TransitionSelector.plan(
            from: PlannerTrack(id: "o", title: "o", artist: "a", durationSeconds: 240, analysis: out),
            to: PlannerTrack(id: "i", title: "i", artist: "a", durationSeconds: 240, analysis: inc), style: .crossfade)
        XCTAssertEqual(plan.choice.kind, .crossfade)
        XCTAssertEqual(plan.incomingStartSeconds, 33, accuracy: 1e-9)
        XCTAssertEqual(plan.outgoingStartSeconds, 120, accuracy: 1e-6)
        XCTAssertTrue(plan.issues.isEmpty)
    }

    func testABeatMatchedPlanHonoursBothPoints() throws {
        let plan = TransitionSelector.plan(
            from: PlannerTrack(id: "o", title: "o", artist: "a", durationSeconds: 300,
                               analysis: outgoing(SongRange(mixOutSeconds: 150.2))),
            to: PlannerTrack(id: "i", title: "i", artist: "a", durationSeconds: 300,
                             analysis: incoming(SongRange(mixInSeconds: 61))), style: .smart)
        XCTAssertTrue(plan.issues.isEmpty)
        XCTAssertTrue(plan.mixPoint.isBeatMatched)
        XCTAssertEqual(plan.outgoingStartSeconds, 0.2 + 320 * spb, accuracy: 1e-6)
        if case .beatMatched(_, _, let inBeat, _) = plan.mixPoint { XCTAssertEqual(inBeat, 130) }
    }

    func testGridlessRePlansKeepTheUserMixPoints() throws {
        // The retime fallback and the streaming spinback re-plan distrust the grids; the mix points stay.
        var out = gridAnalysis(bpm: 128, duration: 240)
        out.songRange = SongRange(mixOutSeconds: 150)
        let gridless = try XCTUnwrap(AutopilotController.gridless(out))
        XCTAssertEqual(gridless.grid?.confidence, 0)
        XCTAssertEqual(gridless.songRange, SongRange(mixOutSeconds: 150))

        var inc = gridAnalysis(bpm: 124, duration: 240)
        inc.songRange = SongRange(mixInSeconds: 33)
        let reduced = try XCTUnwrap(AutopilotController.mixPointsOnly(inc))
        XCTAssertNil(reduced.grid)
        XCTAssertEqual(reduced.songRange, SongRange(mixInSeconds: 33))
        XCTAssertNil(AutopilotController.mixPointsOnly(gridAnalysis()))
        XCTAssertNil(AutopilotController.mixPointsOnly(nil))

        let plan = TransitionSelector.plan(
            from: PlannerTrack(id: "o", title: "o", artist: "a", durationSeconds: 240, analysis: gridless),
            to: PlannerTrack(id: "i", title: "i", artist: "a", durationSeconds: 240, analysis: reduced), style: .crossfade)
        XCTAssertEqual(plan.incomingStartSeconds, 33, accuracy: 1e-9)
    }
}

// MARK: - Tempo modes

final class TempoModeTests: XCTestCase {
    private func track(_ id: String, _ a: TrackAnalysis) -> PlannerTrack {
        PlannerTrack(id: id, title: id, artist: "A", durationSeconds: a.durationSeconds, analysis: a)
    }

    private func plan(_ out: Double, _ inc: Double, _ mode: AutopilotTempoMode, style: TransitionStyle = .smart,
                      key: String = "8A", maxLength: Double = 32) -> TransitionPlan {
        var c = TransitionConstraints()
        c.tempoMode = mode
        c.maxLengthBeats = maxLength
        return TransitionSelector.plan(from: track("o", makeAnalysis(bpm: out, key: key, duration: 300)),
                                       to: track("i", makeAnalysis(bpm: inc, key: key, duration: 300)),
                                       style: style, constraints: c)
    }

    func testDefaultModeIsTheOldBehaviour() {
        XCTAssertEqual(TransitionConstraints().tempoMode, .syncThenGlide)
        XCTAssertEqual(AutopilotSettings().tempoMode, .syncThenGlide)
        let p = plan(124, 126, .syncThenGlide)
        XCTAssertEqual(p.choice.kind, .eqBlend)
        XCTAssertEqual(p.recipe.tempo.incomingRate, 124.0 / 126, accuracy: 1e-9)
        XCTAssertEqual(p.recipe.tempo.returnToNativeBeats, 32, "a 1.6% change glides back over 32 beats")
        let wide = plan(120, 123, .syncThenGlide)
        XCTAssertEqual(wide.recipe.tempo.returnToNativeBeats, 64, "more than 2%: 64 beats")
    }

    func testSyncKeepsTheMatchedTempo() {
        for (out, inc) in [(124.0, 126.0), (120, 123), (128, 125)] {
            let p = plan(out, inc, .sync)
            XCTAssertEqual(p.choice.kind, .eqBlend, "\(out) -> \(inc)")
            XCTAssertEqual(p.recipe.tempo.incomingRate, out / inc, accuracy: 1e-9)
            XCTAssertEqual(p.recipe.tempo.returnToNativeBeats, 0, "no glide back")
            XCTAssertTrue(p.issues.isEmpty)
        }
        // Filter sweeps too.
        let sweep = RecipeFactory.make(RecipeRequest(kind: .filterSweep, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                     incomingRate: 0.97, tempoMode: .sync))
        XCTAssertEqual(sweep.tempo.returnToNativeBeats, 0)
        XCTAssertEqual(sweep.tempo.incomingRate, 0.97, accuracy: 1e-12)
    }

    func testSyncNeverRampsTheTempo() {
        for (out, inc) in [(120.0, 126.0), (126, 120), (120, 130), (100, 108)] {
            for style in [TransitionStyle.smart, .classic, .variety] {
                let p = plan(out, inc, .sync, style: style)
                XCTAssertNotEqual(p.choice.kind, .tempoRampBlend, "\(out) -> \(inc) \(style)")
                XCTAssertNil(p.recipe.tempo.rampOutgoingToRate, "\(out) -> \(inc) \(style)")
                XCTAssertEqual(p.recipe.tempo.returnToNativeBeats, 0)
            }
        }
    }

    func testHoldNativeBlendsOnlyPairsWithinHalfAPercentAtRateOne() {
        let near = plan(126, 126.4, .holdNative)          // 0.32%
        XCTAssertEqual(near.choice.kind, .eqBlend)
        XCTAssertEqual(near.recipe.tempo.incomingRate, 1.0)
        XCTAssertEqual(near.recipe.tempo.returnToNativeBeats, 0)
        XCTAssertNil(near.recipe.tempo.rampOutgoingToRate)
        XCTAssertTrue(near.issues.isEmpty, "the validator's tempo-lock check passes at rate 1.0: \(near.issues)")

        let identical = plan(126, 126, .holdNative)
        XCTAssertEqual(identical.choice.kind, .eqBlend)
        XCTAssertEqual(identical.recipe.tempo.incomingRate, 1.0)

        for (out, inc) in [(126.0, 127.0), (124, 126), (120, 126), (128, 100)] {
            for style in [TransitionStyle.smart, .classic, .variety] {
                let p = plan(out, inc, .holdNative, style: style)
                XCTAssertFalse([.eqBlend, .filterSweep, .tempoRampBlend].contains(p.choice.kind),
                               "\(out) -> \(inc) \(style): \(p.choice.kind) would re-pitch a track")
                XCTAssertEqual(p.recipe.tempo.incomingRate, 1.0)
                XCTAssertEqual(p.recipe.tempo.returnToNativeBeats, 0)
                XCTAssertNil(p.recipe.tempo.rampOutgoingToRate)
                XCTAssertTrue(p.issues.isEmpty, "\(p.issues)")
                XCTAssertTrue([.crossfade, .echoOut, .quickCut, .riserBuild, .spinback, .reverbWash, .loopRoll].contains(p.choice.kind),
                              "\(p.choice.kind)")
            }
        }
        // Smooth blend with a gap that is not already in sync: the honest crossfade.
        XCTAssertEqual(plan(124, 126, .holdNative, style: .classic).choice.kind, .crossfade)
    }

    func testHoldNativeNeverOffersATempoRampAndKeepsTheCandidateListHealthy() {
        var c = TransitionConstraints()
        c.tempoMode = .holdNative
        for (out, inc) in [(120.0, 126.0), (126, 126.2), (124, 126), (128, 64), (100, 128)] {
            let a = makeAnalysis(bpm: out, key: "8A", duration: 300)
            let b = makeAnalysis(bpm: inc, key: "8A", duration: 300)
            let features = TransitionSelector.pairFeatures(from: track("o", a), to: track("i", b), constraints: c, outgoingPlaybackRate: 1)
            let candidates = TransitionSelector.candidates(for: features, constraints: c)
            XCTAssertFalse(candidates.isEmpty)
            XCTAssertFalse(candidates.contains { $0.kind == .tempoRampBlend }, "\(out) -> \(inc)")
            if abs(inc / out - 1) >= TransitionConstraints.holdNativeTolerance {
                XCTAssertFalse(candidates.contains { TransitionSelector.isBlend($0.kind) }, "\(out) -> \(inc)")
            }
        }
        // Under default settings the same wide pair does get the ramp (so the mode is what removes it).
        let wide = TransitionSelector.pairFeatures(from: track("o", makeAnalysis(bpm: 120, key: "8A", duration: 300)),
                                                   to: track("i", makeAnalysis(bpm: 126, key: "8A", duration: 300)),
                                                   constraints: TransitionConstraints(), outgoingPlaybackRate: 1)
        XCTAssertTrue(TransitionSelector.candidates(for: wide, constraints: TransitionConstraints()).contains { $0.kind == .tempoRampBlend })
    }

    func testHoldNativeKeepsVarietysNoRepeatGuaranteeAndNoOverlap() {
        var c = TransitionConstraints()
        c.tempoMode = .holdNative
        let from = track("o", makeAnalysis(bpm: 124, key: "8A", duration: 300))
        let to = track("i", makeAnalysis(bpm: 126, key: "8A", duration: 300))
        var history: [TransitionSignature] = []
        for _ in 0..<12 {
            let choice = TransitionSelector.choose(from: from, to: to, style: .variety, history: history, constraints: c)
            if history.count >= 2, history[history.count - 1] == history[history.count - 2] {
                XCTAssertNotEqual(choice.signature, history[history.count - 1], "no third identical transition")
            }
            history.append(choice.signature)
        }
        c.noOverlap = true
        for style in [TransitionStyle.smart, .classic, .variety, .crossfade, .cut] {
            let p = TransitionSelector.plan(from: from, to: to, style: style, constraints: c)
            XCTAssertTrue([.echoOut, .quickCut].contains(p.choice.kind), "\(style): \(p.choice.kind)")
            XCTAssertTrue(p.issues.isEmpty)
        }
    }

    func testTempoModeChangesDoNotAffectNonSyncedKinds() {
        for mode in AutopilotTempoMode.allCases {
            let r = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: 16, incomingRate: 1.02, tempoMode: mode))
            XCTAssertEqual(r.tempo, TempoPlan(incomingRate: 1.0))
            let e = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32, tempoMode: mode))
            XCTAssertEqual(e.tempo, TempoPlan(incomingRate: 1.0))
        }
    }

    func testHoldNativeRecipeForcesRateOne() {
        let r = RecipeFactory.make(RecipeRequest(kind: .eqBlend, lengthBeats: 32, incomingPhraseStartBeat: 32,
                                                 incomingRate: 0.97, tempoMode: .holdNative))
        XCTAssertEqual(r.tempo, TempoPlan(incomingRate: 1.0))
    }
}

// MARK: - Blends of 8 and 64 beats

final class BlendLengthTests: XCTestCase {
    func testLayoutsHonourEightAndSixtyFour() {
        for kind in [TransitionKind.eqBlend, .filterSweep] {
            for length in [8.0, 16, 32, 64] {
                let l = RecipeFactory.layout(kind: kind, lengthBeats: length)
                XCTAssertEqual(l.lengthBeats, length, "\(kind) \(length)")
                XCTAssertEqual(l.audibleEntryBeat, 0)
                XCTAssertEqual(l.outgoingSourceTailBeats, length)
            }
        }
        XCTAssertEqual(RecipeFactory.layout(kind: .tempoRampBlend, lengthBeats: 64).lengthBeats, 64)
        XCTAssertEqual(RecipeFactory.layout(kind: .tempoRampBlend, lengthBeats: 8).lengthBeats, 16, "a ramp is at least 16 beats")
    }

    func testEightAndSixtyFourBeatRecipesAreValid() {
        for kind in [TransitionKind.eqBlend, .filterSweep, .tempoRampBlend] {
            for length in [8.0, 64] {
                for midsCut in [false, true] {
                    for phrase in [0, 32, 128] {
                        let r = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: length, incomingPhraseStartBeat: phrase,
                                                                 incomingRate: 1.0, outgoingBPM: 126, incomingBPM: 126,
                                                                 midsCut: midsCut))
                        let expected = kind == .tempoRampBlend ? max(16, length) : length
                        XCTAssertEqual(r.lengthBeats, expected)
                        XCTAssertEqual(RecipeValidator.validate(r, outgoingBPM: 126, incomingBPM: 126), [],
                                       "\(kind) L\(length) mids\(midsCut) P\(phrase)")
                    }
                }
            }
        }
        for length in [8.0, 16, 32, 64] {   // crossfade stays 8...32
            let r = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: length))
            XCTAssertEqual(RecipeValidator.validate(r), [])
            XCTAssertLessThanOrEqual(r.lengthBeats, 32)
        }
    }

    func testCrossfadeIsThePreferenceClampedToEightToThirtyTwo() {
        for (preferred, expected) in [(8.0, 8.0), (12, 12), (16, 16), (24, 24), (32, 32), (64, 32)] {
            var c = TransitionConstraints()
            c.maxLengthBeats = preferred
            XCTAssertEqual(TransitionSelector.crossfadeLength(c), expected, "preferred \(preferred)")
            let choice = TransitionSelector.choose(from: PlannerTrack(id: "o", title: "o", artist: "a", durationSeconds: 300),
                                                   to: PlannerTrack(id: "i", title: "i", artist: "a", durationSeconds: 300),
                                                   style: .crossfade, constraints: c)
            XCTAssertEqual(choice.lengthBeats, expected)
        }
    }

    private func plan(maxLength: Double, duration: Double = 400, key: String = "8A",
                      style: TransitionStyle = .smart) -> TransitionPlan {
        var c = TransitionConstraints()
        c.maxLengthBeats = maxLength
        let out = makeAnalysis(bpm: 126, key: key, duration: duration)
        let inc = makeAnalysis(bpm: 126, key: key, duration: duration)
        return TransitionSelector.plan(from: PlannerTrack(id: "o", title: "o", artist: "a", durationSeconds: duration, analysis: out),
                                       to: PlannerTrack(id: "i", title: "i", artist: "a", durationSeconds: duration, analysis: inc),
                                       style: style, constraints: c)
    }

    func testThePlannerPlaysAnEightBeatBlendWhenThatIsTheLimit() {
        let p = plan(maxLength: 8)
        XCTAssertTrue([.eqBlend, .filterSweep].contains(p.choice.kind), "\(p.choice.kind)")
        XCTAssertEqual(p.recipe.lengthBeats, 8)
        XCTAssertTrue(p.issues.isEmpty)
        XCTAssertTrue(p.mixPoint.isBeatMatched)
        // A ramp blend is at least 16 beats, so with an 8-beat limit a tempo gap gets a non-blend instead.
        var c = TransitionConstraints()
        c.maxLengthBeats = 8
        let gap = TransitionSelector.plan(from: PlannerTrack(id: "o", title: "o", artist: "a", durationSeconds: 400,
                                                             analysis: makeAnalysis(bpm: 120, key: "8A", duration: 400)),
                                          to: PlannerTrack(id: "i", title: "i", artist: "a", durationSeconds: 400,
                                                           analysis: makeAnalysis(bpm: 126, key: "8A", duration: 400)),
                                          style: .smart, constraints: c)
        XCTAssertNotEqual(gap.choice.kind, .tempoRampBlend)
        XCTAssertTrue(gap.issues.isEmpty)
    }

    func testThePlannerPlaysASixtyFourBeatBlendWhenThereIsRoom() {
        let p = plan(maxLength: 64)
        XCTAssertEqual(p.choice.kind, .eqBlend)
        XCTAssertEqual(p.recipe.lengthBeats, 64)
        XCTAssertEqual(p.layout.lengthBeats, 64)
        XCTAssertTrue(p.issues.isEmpty)
        XCTAssertTrue(p.mixPoint.isBeatMatched)
        // The whole blend fits before the end of the outgoing track.
        XCTAssertLessThanOrEqual(p.outgoingStartSeconds + 64 * 60.0 / 126, 400)

        // Not enough track (200 s): the 32-beat room rule applies, never a 64.
        let short = plan(maxLength: 64, duration: 200)
        XCTAssertLessThanOrEqual(short.recipe.lengthBeats, 32)
        XCTAssertTrue(short.issues.isEmpty)
        // The 32 limit never yields a 64.
        XCTAssertLessThanOrEqual(plan(maxLength: 32).recipe.lengthBeats, 32)
    }

    func testASixtyFourBeatBlendThatDoesNotFitIsShortenedStepwise() {
        // A 70 s track: 64 beats at 126 BPM is 30 s, but the tracks are not long enough for the long blend at all.
        let p = plan(maxLength: 64, duration: 70)
        XCTAssertTrue(p.issues.isEmpty)
        XCTAssertLessThanOrEqual(p.recipe.lengthBeats, 32)
    }
}

// MARK: - Controller

@MainActor
final class TempoModeControllerTests: XCTestCase {
    private func pair(_ rig: Rig, outBPM: Double, inBPM: Double, duration: Double = 300) -> (QueueItem, QueueItem) {
        let a = rig.add("Alpha", duration: duration, analysis: makeAnalysis(bpm: outBPM, key: "8A", duration: duration, loudness: -8))
        let b = rig.add("Bravo", duration: duration, analysis: makeAnalysis(bpm: inBPM, key: "8A", duration: duration, firstPhrase: 32, loudness: -9))
        return (a, b)
    }

    private func firstArm(_ rig: Rig, position: Double = 200) async throws -> FakeHost.ArmRecord {
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = position
        let armed = await rig.run(timeout: 90) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "log: \(rig.host.log.suffix(8))")
        return try XCTUnwrap(rig.host.armRecords.first)
    }

    private func settings(_ mode: AutopilotTempoMode, length: Double = 32) -> AutopilotSettings {
        var s = AutopilotSettings()
        s.style = .smart
        s.tempoMode = mode
        s.preferredLengthBeats = length
        return s
    }

    func testSyncModeArmsABlendThatStaysAtTheMatchedTempo() async throws {
        let rig = Rig(settings: settings(.sync))
        _ = pair(rig, outBPM: 120, inBPM: 123)
        let arm = try await firstArm(rig)
        XCTAssertEqual(arm.recipe.kind, .eqBlend)
        XCTAssertEqual(arm.recipe.tempo.returnToNativeBeats, 0)
        XCTAssertEqual(arm.recipe.tempo.incomingRate, 120.0 / 123, accuracy: 1e-9)
    }

    func testDefaultModeStillGlidesBack() async throws {
        let rig = Rig(settings: settings(.syncThenGlide))
        _ = pair(rig, outBPM: 120, inBPM: 123)
        let arm = try await firstArm(rig)
        XCTAssertEqual(arm.recipe.kind, .eqBlend)
        XCTAssertGreaterThan(arm.recipe.tempo.returnToNativeBeats, 0)
    }

    func testHoldNativeNeverChangesATempo() async throws {
        let rig = Rig(settings: settings(.holdNative))
        _ = pair(rig, outBPM: 120, inBPM: 123)
        let arm = try await firstArm(rig)
        XCTAssertFalse([.eqBlend, .filterSweep, .tempoRampBlend].contains(arm.recipe.kind), "\(arm.recipe.kind)")
        XCTAssertEqual(arm.recipe.tempo.incomingRate, 1.0)
        XCTAssertEqual(arm.recipe.tempo.returnToNativeBeats, 0)
    }

    func testHoldNativeStillBlendsPairsAlreadyInSync() async throws {
        let rig = Rig(settings: settings(.holdNative))
        _ = pair(rig, outBPM: 126, inBPM: 126.2)
        let arm = try await firstArm(rig)
        XCTAssertEqual(arm.recipe.kind, .eqBlend)
        XCTAssertEqual(arm.recipe.tempo.incomingRate, 1.0)
    }

    func testChangingTheTempoModeReplansTheTransition() async throws {
        let rig = Rig(settings: settings(.syncThenGlide))
        _ = pair(rig, outBPM: 120, inBPM: 123)
        await rig.startAndPlayFirst()
        let before = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertTrue(before.contains("EQ blend"), before)
        rig.controller.settings.tempoMode = .holdNative
        await rig.step(0.1)
        let after = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertFalse(after.contains("EQ blend"), "the plan follows the new mode: \(after)")
    }

    func testASixtyFourBeatPreferenceArmsA64BeatBlend() async throws {
        let rig = Rig(settings: settings(.syncThenGlide, length: 64))
        _ = pair(rig, outBPM: 126, inBPM: 126, duration: 400)
        let arm = try await firstArm(rig, position: 300)
        XCTAssertEqual(arm.recipe.kind, .eqBlend)
        XCTAssertEqual(arm.recipe.lengthBeats, 64)
    }

    func testAnEightBeatPreferenceArmsAnEightBeatBlend() async throws {
        let rig = Rig(settings: settings(.syncThenGlide, length: 8))
        _ = pair(rig, outBPM: 126, inBPM: 126)
        let arm = try await firstArm(rig)
        XCTAssertEqual(arm.recipe.lengthBeats, 8)
    }

    private final class Box { var outcome: MixNowOutcome? }

    private func mixNowLength(preferred: Double) async throws -> Double {
        let rig = Rig(settings: settings(.syncThenGlide, length: preferred))
        let (a, b) = pair(rig, outBPM: 126, inBPM: 126)
        rig.host.put(a, on: .a, position: 60, playing: true)
        rig.host.put(b, on: .b)
        let box = Box()
        XCTAssertTrue(rig.controller.mixLoadedNow { box.outcome = $0 })
        let armed = await rig.run(timeout: 120) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "log: \(rig.host.log.suffix(8))")
        return try XCTUnwrap(rig.host.armRecords.first).recipe.lengthBeats
    }

    func testMixNowUsesTheChosenLengthAndHonoursAnEightBeatPreference() async throws {
        let sixtyFour = try await mixNowLength(preferred: 64)
        XCTAssertGreaterThan(sixtyFour, 16, "Mix now starts now but lasts as long as the user chose (planner may shorten)")
        XCTAssertLessThanOrEqual(sixtyFour, 64)
        let eight = try await mixNowLength(preferred: 8)
        XCTAssertEqual(eight, 8)
    }
}
