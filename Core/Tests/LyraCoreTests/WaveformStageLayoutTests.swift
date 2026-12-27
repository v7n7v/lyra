import XCTest
import Foundation
@testable import LyraCore

/// The waveform stage's pure logic (U4, waveform plan §2 and §5): bar / phrase line positions, the shared time scale,
/// mix window geometry, zoom maths, breakdowns, overview seeking and the end strip.
final class WaveformStageLayoutTests: XCTestCase {
    // 120 BPM: a beat every 0.5 s. First beat at 0.5 s; the first downbeat is the second beat (phase 1), so bars
    // start at 1.0 s, 3.0 s, 5.0 s ...
    private let grid = BeatGrid(bpm: 120, firstBeatSeconds: 0.5, beatsPerBar: 4, downbeatPhase: 1, confidence: 0.9)

    // MARK: Lines and bar numbers

    func testBarNumbersCountFromTheFirstDownbeat() {
        XCTAssertNil(StageGridLines.barNumber(atBeat: 0, grid: grid), "before the first downbeat")
        XCTAssertEqual(StageGridLines.barNumber(atBeat: 1, grid: grid), 1)
        XCTAssertEqual(StageGridLines.barNumber(atBeat: 4, grid: grid), 1)
        XCTAssertEqual(StageGridLines.barNumber(atBeat: 5, grid: grid), 2)
        XCTAssertEqual(StageGridLines.barNumber(atSeconds: 3.2, grid: grid), 2)
        XCTAssertNil(StageGridLines.barNumber(atSeconds: 0.6, grid: grid))
    }

    func testLinePositionsAndKinds() {
        let lines = StageGridLines.lines(grid: grid, phrases: nil, range: 0...6, duration: 0)
        // Beats at 0.0 (the beat before the first one), 0.5, 1.0, ... 6.0.
        XCTAssertEqual(lines.map(\.time), (0...12).map { Double($0) * 0.5 })
        let bars = lines.filter { $0.kind != .beat }
        XCTAssertEqual(bars.map(\.time), [1.0, 3.0, 5.0])
        XCTAssertEqual(bars.compactMap(\.barNumber), [1, 2, 3])
        // Without a phrase map every 8th bar is a phrase start: bar 1 only, here.
        XCTAssertEqual(bars.map(\.kind), [.phrase, .bar, .bar])
        XCTAssertTrue(lines.filter { $0.kind == .beat }.allSatisfy { $0.barNumber == nil })
    }

    func testLinesStayInsideTheRangeAndTheSong() {
        let lines = StageGridLines.lines(grid: grid, phrases: nil, range: -3...20, duration: 4)
        XCTAssertEqual(lines.first?.time, 0.0)
        XCTAssertLessThanOrEqual(lines.last?.time ?? 0, 4)
        XCTAssertTrue(StageGridLines.lines(grid: grid, phrases: nil, range: 10...10, duration: 4).isEmpty, "after the end of the song")
        XCTAssertTrue(StageGridLines.lines(grid: BeatGrid(bpm: 0, firstBeatSeconds: 0, confidence: 1), phrases: nil,
                                           range: 0...10, duration: 0).isEmpty)
    }

    func testRealPhrasesOverrideTheProjectedOnes() {
        // Phrases start at beats 1 and 9 (bars 1 and 3).
        let phrases = PhraseMap(phraseStartBeats: [1, 9])
        let lines = StageGridLines.lines(grid: grid, phrases: phrases, range: 0...10, duration: 0).filter { $0.kind != .beat }
        XCTAssertEqual(lines.map(\.kind), [.phrase, .bar, .phrase, .bar, .bar])
        XCTAssertEqual(lines.compactMap(\.barNumber), [1, 2, 3, 4, 5])
    }

    func testPhrasePositionsEveryEightBarsAndBarNumbersAcrossAPhrase() {
        let lines = StageGridLines.lines(grid: grid, phrases: nil, range: 0...40, duration: 0).filter { $0.kind == .phrase }
        // 8 bars of 2 s = 16 s between phrases: bars 1, 9, 17 at 1 s, 17 s, 33 s.
        XCTAssertEqual(lines.map(\.time), [1, 17, 33])
        XCTAssertEqual(lines.compactMap(\.barNumber), [1, 9, 17])
    }

    func testBeatTimesFollowTempoDrift() {
        // A song that speeds up: beat times drift away from the constant grid.
        let beats: [Double] = (0..<64).map { (n: Int) -> Double in
            let k = Double(n)
            return 0.5 + k * 0.5 - k * k * 0.001
        }
        let drifting = BeatGrid(bpm: 120, firstBeatSeconds: 0.5, beatsPerBar: 4, downbeatPhase: 0, confidence: 0.9, beatTimes: beats)
        let lines = StageGridLines.lines(grid: drifting, phrases: nil, range: 10...12, duration: 0)
        for line in lines {
            XCTAssertEqual(line.time, beats[line.beatIndex], accuracy: 1e-9)
        }
        XCTAssertFalse(lines.isEmpty)
    }

    func testProjectedPhraseTicksForAnUnlearnedSong() {
        let projected = StageGridLines.phraseTimes(grid: grid, phrases: nil, duration: 100)
        XCTAssertTrue(projected.projected)
        XCTAssertEqual(Array(projected.times.prefix(3)), [1, 17, 33])
        XCTAssertLessThanOrEqual(projected.times.last ?? 0, 100)
        let real = StageGridLines.phraseTimes(grid: grid, phrases: PhraseMap(phraseStartBeats: [1, 41]), duration: 100)
        XCTAssertFalse(real.projected)
        XCTAssertEqual(real.times, [1, 21])
        XCTAssertTrue(StageGridLines.phraseTimes(grid: nil, phrases: nil, duration: 100).times.isEmpty)
    }

    func testSecondsRulerWithoutATempo() {
        XCTAssertEqual(StageGridLines.tickInterval(visibleSeconds: 4), 1)
        XCTAssertEqual(StageGridLines.tickInterval(visibleSeconds: 16), 1)
        XCTAssertEqual(StageGridLines.tickInterval(visibleSeconds: 32), 2)
        let ticks = StageGridLines.timeTicks(range: 0...16, visibleSeconds: 16, duration: 0)
        XCTAssertEqual(ticks.count, 17)
        XCTAssertEqual(ticks.filter(\.isMajor).map(\.time), [0, 4, 8, 12, 16])
        XCTAssertEqual(ticks.first(where: { $0.time == 8 })?.label, "0:08")
        XCTAssertNil(ticks.first(where: { $0.time == 3 })?.label)
    }

    // MARK: The shared time scale

    func testZoomBarsAtTheReferenceTempo() {
        // 8 bars at 128 BPM: 8 x 4 x 60/128 = 15 s of song across the lane.
        XCTAssertEqual(WaveformStageMath.visibleSongSeconds(zoom: .bars8, referenceEffectiveBPM: 128, rate: 1), 15, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.visibleSongSeconds(zoom: .bars2, referenceEffectiveBPM: 128, rate: 1), 3.75, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.visibleSongSeconds(zoom: .bars16, referenceEffectiveBPM: 128, rate: 1), 30, accuracy: 1e-9)
    }

    func testSyncedDecksShowTheSameBarsAcrossBothLanes() {
        // A: 128 BPM at rate 1. B: native 120 BPM at rate 1.0667 (synced to 128). Both lanes show 8 bars.
        let a = StageTempoInput(bpm: 128, rate: 1, isPlaying: true)
        let b = StageTempoInput(bpm: 120, rate: 128 / 120, isPlaying: true)
        let reference = WaveformStageMath.referenceEffectiveBPM(a: a, b: b)
        XCTAssertEqual(reference ?? 0, 128, accuracy: 1e-9)
        let songA = WaveformStageMath.visibleSongSeconds(zoom: .bars8, referenceEffectiveBPM: reference, rate: a.rate)
        let songB = WaveformStageMath.visibleSongSeconds(zoom: .bars8, referenceEffectiveBPM: reference, rate: b.rate)
        XCTAssertEqual(songA / (4 * 60 / 128), 8, accuracy: 1e-9, "8 bars of deck A")
        XCTAssertEqual(songB / (4 * 60 / 120), 8, accuracy: 1e-9, "8 bars of deck B: the beats line up")
    }

    func testAnUnsyncedDeckKeepsTheSharedRealTimeWindow() {
        // B plays at its own 100 BPM while the lanes are zoomed to A's 128: B shows fewer bars, honestly.
        let songB = WaveformStageMath.visibleSongSeconds(zoom: .bars8, referenceEffectiveBPM: 128, rate: 1)
        XCTAssertEqual(songB / (4 * 60 / 100), 15 / 2.4, accuracy: 1e-9)
    }

    func testReferenceTempoPrefersThePlayingDeck() {
        let a = StageTempoInput(bpm: 100, rate: 1, isPlaying: false)
        let b = StageTempoInput(bpm: 130, rate: 1, isPlaying: true)
        XCTAssertEqual(WaveformStageMath.referenceEffectiveBPM(a: a, b: b), 130)
        XCTAssertEqual(WaveformStageMath.referenceEffectiveBPM(a: StageTempoInput(bpm: 100, isPlaying: true), b: b), 100)
        XCTAssertEqual(WaveformStageMath.referenceEffectiveBPM(a: StageTempoInput(bpm: nil), b: StageTempoInput(bpm: 90)), 90)
        XCTAssertNil(WaveformStageMath.referenceEffectiveBPM(a: StageTempoInput(bpm: nil), b: StageTempoInput(bpm: 0)))
    }

    func testSecondsWithoutATempo() {
        XCTAssertEqual(WaveformStageMath.visibleSongSeconds(zoom: .bars8, referenceEffectiveBPM: nil, rate: 1), 16)
        XCTAssertEqual(WaveformStageMath.visibleSongSeconds(zoom: .bars2, referenceEffectiveBPM: nil, rate: 1), 4)
        // Rate still maps real seconds to song seconds.
        XCTAssertEqual(WaveformStageMath.visibleSongSeconds(zoom: .bars8, referenceEffectiveBPM: nil, rate: 1.25), 20)
    }

    func testZoomStepsStopAtTheEnds() {
        XCTAssertEqual(WaveformZoom.bars8.stepped(by: 1), .bars4)
        XCTAssertEqual(WaveformZoom.bars8.stepped(by: -1), .bars16)
        XCTAssertEqual(WaveformZoom.bars2.stepped(by: 5), .bars2)
        XCTAssertEqual(WaveformZoom.bars16.stepped(by: -5), .bars16)
        XCTAssertEqual(WaveformZoom.bars16.stepped(by: 3), .bars2)
    }

    func testScrollAndPinchStepOncePerGestureStep() {
        var zoom = ZoomGestureAccumulator()
        XCTAssertEqual(zoom.scroll(delta: 10, precise: true, now: 0), 0)
        XCTAssertEqual(zoom.scroll(delta: 25, precise: true, now: 0.01), 1, "35 pt of trackpad scroll is one step in")
        XCTAssertEqual(zoom.scroll(delta: 40, precise: true, now: 0.05), 0, "a fling does not run through every level")
        XCTAssertEqual(zoom.scroll(delta: -40, precise: true, now: 0.30), -1)
        XCTAssertEqual(zoom.scroll(delta: 1, precise: false, now: 1.0), 1, "one wheel notch is one step")
        XCTAssertEqual(zoom.magnify(delta: 0.1, now: 2.0), 0)
        XCTAssertEqual(zoom.magnify(delta: 0.1, now: 2.01), 1)
        zoom.endGesture()
        XCTAssertEqual(zoom.magnify(delta: -0.2, now: 3.0), -1)
        XCTAssertEqual(zoom.scroll(delta: .nan, precise: true, now: 4), 0)
    }

    // MARK: Pointer mapping

    func testTimeUnderThePointer() {
        // 1000 pt wide, 20 s across, playhead in the middle at 50 s.
        XCTAssertEqual(WaveformStageMath.time(atX: 500, width: 1000, currentTime: 50, visibleSongSeconds: 20), 50, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.time(atX: 0, width: 1000, currentTime: 50, visibleSongSeconds: 20), 40, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.time(atX: 1000, width: 1000, currentTime: 50, visibleSongSeconds: 20), 60, accuracy: 1e-9)
    }

    func testDraggingTheLaneMovesTheSongUnderThePlayhead() {
        // Dragging right by a quarter of the lane pulls 5 s of earlier music under the playhead.
        XCTAssertEqual(WaveformStageMath.dragTarget(startTime: 50, dx: 250, width: 1000, visibleSongSeconds: 20, duration: 200), 45, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.dragTarget(startTime: 50, dx: -250, width: 1000, visibleSongSeconds: 20, duration: 200), 55, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.dragTarget(startTime: 2, dx: 900, width: 1000, visibleSongSeconds: 20, duration: 200), 0)
        XCTAssertEqual(WaveformStageMath.dragTarget(startTime: 195, dx: -900, width: 1000, visibleSongSeconds: 20, duration: 200), 200)
    }

    func testStreamDragTargetUsesThePlayheadAtRelease() {
        // Mouse-down at 50 s; 2 s of the stream played during the gesture; dragged left a quarter of the lane (5 s).
        // The target is relative to the live playhead (52 s): 57 s, not 55 s.
        XCTAssertEqual(WaveformStageMath.releaseTarget(currentTime: 52, dx: -250, width: 1000, visibleSongSeconds: 20, duration: 200), 57, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.releaseTarget(currentTime: 52, dx: 250, width: 1000, visibleSongSeconds: 20, duration: 200), 47, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.releaseTarget(currentTime: 199, dx: -900, width: 1000, visibleSongSeconds: 20, duration: 200), 200)
    }

    func testLocalGrabKeepsTheGrabbedTimeUnderThePointer() {
        // Grabbed 60 s at the centre: with the pointer still at the centre the playhead is at 60 s, whatever played.
        XCTAssertEqual(WaveformStageMath.grabTarget(grabbedTime: 60, x: 500, width: 1000, visibleSongSeconds: 20, duration: 200), 60, accuracy: 1e-9)
        // Pointer moved right a quarter lane: earlier music comes under the playhead (60 - 5).
        XCTAssertEqual(WaveformStageMath.grabTarget(grabbedTime: 60, x: 750, width: 1000, visibleSongSeconds: 20, duration: 200), 55, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.grabTarget(grabbedTime: 60, x: 250, width: 1000, visibleSongSeconds: 20, duration: 200), 65, accuracy: 1e-9)
        XCTAssertEqual(WaveformStageMath.grabTarget(grabbedTime: 2, x: 1000, width: 1000, visibleSongSeconds: 20, duration: 200), 0)
        XCTAssertEqual(WaveformStageMath.grabTarget(grabbedTime: 199, x: 0, width: 1000, visibleSongSeconds: 20, duration: 200), 200)
    }

    func testHoverReadout() {
        XCTAssertEqual(WaveformStageMath.hoverReadout(seconds: 102.4, grid: nil), "1:42")
        // At 120 BPM bar 1 starts at 1.0 s and a bar lasts 2 s: 102.4 s is in bar 51.
        XCTAssertEqual(WaveformStageMath.hoverReadout(seconds: 102.4, grid: grid), "1:42 · bar 51")
        XCTAssertEqual(WaveformStageMath.hoverReadout(seconds: 0.2, grid: grid), "0:00")
        XCTAssertEqual(WaveformStageMath.clock(-4), "0:00")
        XCTAssertEqual(WaveformStageMath.clock(.nan), "0:00")
    }

    // MARK: Layout metrics

    func testStageMetricsFitTheConsole() {
        let standard = WaveformStageMath.metrics(for: .standard)
        let expanded = WaveformStageMath.metrics(for: .expanded)
        let overviews = WaveformStageMath.metrics(for: .overviewsOnly)
        // The old two-row stage was about 137 pt tall in the standard layout and 250 pt expanded.
        XCTAssertLessThanOrEqual(standard.totalHeight, 145)
        XCTAssertGreaterThanOrEqual(standard.laneHeight, 44, "room for the label, the numbers and the tag")
        XCTAssertLessThanOrEqual(expanded.totalHeight, 255)
        XCTAssertGreaterThan(expanded.totalHeight, standard.totalHeight)
        XCTAssertFalse(overviews.showsLanes)
        XCTAssertLessThan(overviews.totalHeight, standard.totalHeight / 2)
        let expectedStandard: Double = 92 + 3 + 6 + 36 + 3
        XCTAssertEqual(standard.totalHeight, expectedStandard)
    }

    func testCompactStageMetrics() {
        let standard = WaveformStageMath.metrics(for: .standard)
        // Too little room for two 14 pt lanes: not drawn.
        XCTAssertNil(WaveformStageMath.compactMetrics(height: 30))
        XCTAssertNil(WaveformStageMath.compactMetrics(height: 0))
        XCTAssertNil(WaveformStageMath.compactMetrics(height: .nan))
        // Lanes only, both on one time scale: no overviews below the threshold.
        let short = WaveformStageMath.compactMetrics(height: 36)
        XCTAssertEqual(short?.laneHeight, 16)
        XCTAssertEqual(short?.showsOverviews, false)
        XCTAssertEqual(short?.showsLanes, true)
        XCTAssertEqual(short?.totalHeight, 35)
        // The lanes never grow past the standard lanes while the overviews are dropped.
        XCTAssertEqual(WaveformStageMath.compactMetrics(height: 104)?.laneHeight, standard.laneHeight)
        XCTAssertEqual(WaveformStageMath.compactMetrics(height: 104)?.showsOverviews, false)
        // Thin overviews come back once the lanes keep 40 pt next to them.
        let thin = WaveformStageMath.compactMetrics(height: 108)
        XCTAssertEqual(thin?.laneHeight, 40)
        XCTAssertEqual(thin?.overviewHeight, 8)
        // The standard stage from its own height up.
        XCTAssertEqual(WaveformStageMath.compactMetrics(height: standard.totalHeight), standard)
        XCTAssertEqual(WaveformStageMath.compactMetrics(height: 400), standard)
        // Never taller than the room, and the lanes never shrink as the room grows within one arrangement.
        var previousLane = 0.0
        var previousOverviews = false
        for height in stride(from: 31.0, through: 160, by: 0.5) {
            guard let metrics = WaveformStageMath.compactMetrics(height: height) else {
                return XCTFail("drawn at \(height)")
            }
            XCTAssertLessThanOrEqual(metrics.totalHeight, height, "fits \(height)")
            XCTAssertGreaterThanOrEqual(metrics.laneHeight, WaveformStageMath.compactMinLaneHeight)
            if metrics.showsOverviews == previousOverviews {
                XCTAssertGreaterThanOrEqual(metrics.laneHeight, previousLane, "at \(height)")
            }
            previousLane = metrics.laneHeight
            previousOverviews = metrics.showsOverviews
        }
    }

    // MARK: Mix window

    private let decks: [DeckID: MixDeckSnapshot] = [
        .a: MixDeckSnapshot(position: 100, rate: 1, bpm: 128, duration: 240, isPlaying: true),
        .b: MixDeckSnapshot(position: 8, rate: 1, bpm: 128, duration: 200, isPlaying: false)
    ]

    func testPlanLengthComesFromThePlanLine() {
        XCTAssertEqual(MixWindowPlanner.lengthBeats(fromSummary: "32-beat EQ blend · bass swap on 17"), 32)
        XCTAssertEqual(MixWindowPlanner.lengthBeats(fromSummary: "16-beat crossfade"), 16)
        XCTAssertNil(MixWindowPlanner.lengthBeats(fromSummary: "Quick cut · 8A → 9A"))
        XCTAssertNil(MixWindowPlanner.lengthBeats(fromSummary: "9999-beat blend"))
        XCTAssertNil(MixWindowPlanner.lengthBeats(fromSummary: nil))
    }

    func testMixWindowGeometryBeforeTheTransition() {
        // 12 s to go, 32 beats (8 bars) at 128 BPM = 15 s.
        let windows = MixWindowPlanner.planWindows(phase: .playing(secondsToMix: 12), summary: "32-beat EQ blend",
                                                   outgoing: .a, decks: decks, fallbackBeats: 16)
        let out = try? XCTUnwrap(windows[.a])
        XCTAssertEqual(out?.role, .outgoing)
        XCTAssertEqual(out?.startSeconds ?? 0, 112, accuracy: 1e-9)
        XCTAssertEqual(out?.endSeconds ?? 0, 127, accuracy: 1e-9)
        XCTAssertEqual(out?.lengthBars, 8)
        let inc = windows[.b]
        XCTAssertEqual(inc?.role, .incoming)
        XCTAssertEqual(inc?.startSeconds ?? 0, 8, accuracy: 1e-9, "a cued, paused incoming deck starts where it is")
        XCTAssertEqual(inc?.endSeconds ?? 0, 23, accuracy: 1e-9)
    }

    func testMixWindowScalesCountdownByRateAndFollowsAPreRollingDeck() {
        var snapshot = decks
        snapshot[.a] = MixDeckSnapshot(position: 100, rate: 1.05, bpm: 128, duration: 240, isPlaying: true)
        snapshot[.b] = MixDeckSnapshot(position: 4, rate: 1.0, bpm: 128, duration: 200, isPlaying: true)
        let windows = MixWindowPlanner.planWindows(phase: .armed(secondsToStart: 10), summary: nil, outgoing: .a,
                                                   decks: snapshot, fallbackBeats: 16)
        XCTAssertEqual(windows[.a]?.startSeconds ?? 0, 110.5, accuracy: 1e-9)
        XCTAssertEqual(windows[.a]?.lengthBars, 4, "no plan line: the settings' preferred length (16 beats)")
        XCTAssertEqual(windows[.b]?.startSeconds ?? 0, 14, accuracy: 1e-9, "the muted pre-roll keeps playing until the start")
    }

    func testRunningTransitionAnchorsTheWindowAtBeatZero() {
        // 8 beats into a 32-beat blend: the window began 8 beats (3.75 s) ago and lasts 32 beats (15 s).
        let windows = MixWindowPlanner.planWindows(phase: .transitioning(beat: 8, lengthBeats: 32), summary: nil, outgoing: .a,
                                                   decks: decks, fallbackBeats: 16)
        XCTAssertEqual(windows[.a]?.startSeconds ?? 0, 100 - 3.75, accuracy: 1e-9)
        XCTAssertEqual(windows[.a]?.endSeconds ?? 0, 100 - 3.75 + 15, accuracy: 1e-9)
        XCTAssertEqual(windows[.b]?.startSeconds ?? 0, 8 - 3.75, accuracy: 1e-9)
    }

    func testTheComingSongsWindowStartsWhereItIsFirstHeard() {
        // The song waits at 8 s, two silent bars (3.75 s at 128 BPM) before the place where it comes in.
        let waiting = MixWindowPlanner.planWindows(phase: .armed(secondsToStart: 5), summary: "32-beat EQ blend", outgoing: .a,
                                                   decks: decks, fallbackBeats: 16, entry: (seconds: 11.75, beat: 0))
        XCTAssertEqual(waiting[.b]?.startSeconds ?? 0, 11.75, accuracy: 1e-9)
        XCTAssertEqual(waiting[.b]?.endSeconds ?? 0, 26.75, accuracy: 1e-9)
        XCTAssertEqual(waiting[.a]?.startSeconds ?? 0, 105, accuracy: 1e-9, "the song that leaves is not concerned")
        // It drops in on beat 24 of 32: its part of the mix is the last 8 beats, also while the mix runs.
        let dropping = MixWindowPlanner.planWindows(phase: .transitioning(beat: 26, lengthBeats: 32), summary: nil, outgoing: .a,
                                                    decks: decks, fallbackBeats: 16, entry: (seconds: 11.75, beat: 24))
        XCTAssertEqual(dropping[.b]?.startSeconds ?? 0, 11.75, accuracy: 1e-9)
        XCTAssertEqual(dropping[.b]?.endSeconds ?? 0, 15.5, accuracy: 1e-9)
    }

    func testNothingPlannedMeansNoWindow() {
        for phase: AutopilotPhase in [.off, .waitingForTracks, .playing(secondsToMix: nil), .preparing(nextTitle: "x"), .recovering(reason: "r")] {
            XCTAssertTrue(MixWindowPlanner.planWindows(phase: phase, summary: nil, outgoing: .a, decks: decks, fallbackBeats: 16).isEmpty)
        }
        XCTAssertTrue(MixWindowPlanner.planWindows(phase: .armed(secondsToStart: 5), summary: nil, outgoing: .a,
                                                   decks: [.a: decks[.a]!], fallbackBeats: 16).isEmpty)
    }

    func testWindowEndsAtTheEndOfTheSong() {
        var snapshot = decks
        snapshot[.a] = MixDeckSnapshot(position: 225, rate: 1, bpm: 128, duration: 240, isPlaying: true)
        let windows = MixWindowPlanner.planWindows(phase: .armed(secondsToStart: 3), summary: "64-beat blend", outgoing: .a,
                                                   decks: snapshot, fallbackBeats: 16)
        XCTAssertEqual(windows[.a]?.endSeconds, 240)
    }

    func testJitterInTheCountdownKeepsTheWindow() {
        let first = MixWindowPlanner.planWindows(phase: .playing(secondsToMix: 12.0), summary: "32-beat blend", outgoing: .a,
                                                 decks: decks, fallbackBeats: 16)
        let jittered = MixWindowPlanner.planWindows(phase: .playing(secondsToMix: 12.3), summary: "32-beat blend", outgoing: .a,
                                                    decks: decks, fallbackBeats: 16)
        XCTAssertNotEqual(first, jittered)
        XCTAssertEqual(MixWindowPlanner.stabilised(jittered, previous: first), first)
        let moved = MixWindowPlanner.planWindows(phase: .playing(secondsToMix: 20), summary: "32-beat blend", outgoing: .a,
                                                 decks: decks, fallbackBeats: 16)
        XCTAssertEqual(MixWindowPlanner.stabilised(moved, previous: first), moved)
    }

    func testUserPointsBecomeWindowsOnlyWhereThePlanDoesNotCoverThem() {
        let user = MixWindowPlanner.userWindows(range: SongRange(mixInSeconds: 16, mixOutSeconds: 200), duration: 240, bpm: 128,
                                                fallbackBeats: 32)
        XCTAssertEqual(user.count, 2)
        XCTAssertEqual(user.first(where: { $0.role == .outgoing })?.startSeconds, 200)
        XCTAssertEqual(user.first(where: { $0.role == .outgoing })?.endSeconds ?? 0, 215, accuracy: 1e-9)
        XCTAssertTrue(MixWindowPlanner.userWindows(range: nil, duration: 240, bpm: 128, fallbackBeats: 32).isEmpty)
        let plan = LaneMixWindow(role: .outgoing, source: .plan, startSeconds: 200.3, endSeconds: 215, lengthBars: 4)
        let merged = MixWindowPlanner.merged(plan: plan, user: user)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged.first(where: { $0.role == .outgoing })?.source, .plan)
        XCTAssertEqual(merged.first(where: { $0.role == .incoming })?.source, .userPoint)
        // A plan that has not caught up with a point the user just moved gives way to the point.
        let stale = LaneMixWindow(role: .outgoing, source: .plan, startSeconds: 150, endSeconds: 165, lengthBars: 4)
        let afterDrag = MixWindowPlanner.merged(plan: stale, user: user)
        XCTAssertEqual(afterDrag.first(where: { $0.role == .outgoing })?.source, .userPoint)
        XCTAssertEqual(afterDrag.first(where: { $0.role == .outgoing })?.startSeconds, 200)
    }

    func testMixWindowTags() {
        let out = LaneMixWindow(role: .outgoing, source: .plan, startSeconds: 112, endSeconds: 127, lengthBars: 16)
        XCTAssertEqual(MixWindowPlanner.tag(for: out, deck: .a, position: 100, rate: 1), "MIX 16 BARS · IN 0:12")
        XCTAssertEqual(MixWindowPlanner.tag(for: out, deck: .a, position: 100, rate: 2), "MIX 16 BARS · IN 0:06")
        XCTAssertEqual(MixWindowPlanner.tag(for: out, deck: .a, position: 115, rate: 1), "MIXING OUT · 16 BARS")
        let incoming = LaneMixWindow(role: .incoming, source: .plan, startSeconds: 8, endSeconds: 23, lengthBars: 16)
        XCTAssertEqual(MixWindowPlanner.tag(for: incoming, deck: .b, position: 8, rate: 1), "MIX WINDOW · B BLENDS IN")
        let userOut = LaneMixWindow(role: .outgoing, source: .userPoint, startSeconds: 161, endSeconds: 176)
        XCTAssertEqual(MixWindowPlanner.tag(for: userOut, deck: .a, position: 0, rate: 1), "MIX OUT · 2:41")
        let userIn = LaneMixWindow(role: .incoming, source: .userPoint, startSeconds: 12, endSeconds: 27)
        XCTAssertEqual(MixWindowPlanner.tag(for: userIn, deck: .a, position: 0, rate: 1), "MIX IN · 0:12")
    }

    func testDraggedEdgesSnapToBarLines() {
        // Bars start at 1, 3, 5 ... (2 s apart).
        XCTAssertEqual(MixWindowPlanner.snappedEdge(seconds: 3.7, grid: grid, duration: 240, free: false), 3.0, accuracy: 1e-9)
        XCTAssertEqual(MixWindowPlanner.snappedEdge(seconds: 4.2, grid: grid, duration: 240, free: false), 5.0, accuracy: 1e-9)
        XCTAssertEqual(MixWindowPlanner.snappedEdge(seconds: 3.7, grid: grid, duration: 240, free: true), 3.7, accuracy: 1e-9)
        XCTAssertEqual(MixWindowPlanner.snappedEdge(seconds: 3.77, grid: nil, duration: 240, free: false), 3.8, accuracy: 1e-9)
        XCTAssertEqual(MixWindowPlanner.snappedEdge(seconds: 400, grid: grid, duration: 240, free: false), 239, accuracy: 2.1)
        XCTAssertEqual(MixWindowPlanner.snappedEdge(seconds: -5, grid: nil, duration: 240, free: false), 0)
    }

    func testDraggingAnEdgeMakesTheSameEditAsTheMixPointKeys() {
        // The app maps outgoing -> mix-out and incoming -> mix-in, then `DeckControlMath.applying` orders and clamps them.
        let range = SongRange(mixInSeconds: 20, mixOutSeconds: 200)
        let moved = DeckControlMath.applying(.setMixOut(150), to: range, duration: 240)
        XCTAssertEqual(moved.range?.mixOutSeconds, 150)
        XCTAssertEqual(moved.range?.mixInSeconds, 20)
        let past = DeckControlMath.applying(.setMixIn(210), to: range, duration: 240)
        XCTAssertTrue(past.clearedOther, "dragging the mix-in past the mix-out clears the mix-out")
    }

    // MARK: Breakdowns

    func testBreakdownIsFoundWhereTheBassDropsOut() {
        // The shared synthetic house loop: no kick and no clap in bars 5 and 6, a swelling pad stays.
        let song = WaveformRenderTestSupport.syntheticSong(seconds: 40, bpm: 128)
        let bar = 4 * 60.0 / 128
        let barGrid = BeatGrid(bpm: 128, firstBeatSeconds: 0, beatsPerBar: 4, downbeatPhase: 0, confidence: 0.9)
        let found = BreakdownDetector.detect(data: song, grid: barGrid)
        XCTAssertEqual(found.count, 1, "\(found)")
        guard let breakdown = found.first else { return }
        XCTAssertEqual(breakdown.startSeconds, 5 * bar, accuracy: 0.01)
        XCTAssertEqual(breakdown.endSeconds, 7 * bar, accuracy: 0.01)
        XCTAssertEqual(breakdown.bars, 2)
        XCTAssertEqual(breakdown.tag, "BREAKDOWN · NO BASS FOR 2 BARS")
    }

    func testBreakdownWithoutAGridIsInSeconds() {
        let song = WaveformRenderTestSupport.syntheticSong(seconds: 40, bpm: 128)
        let found = BreakdownDetector.detect(data: song, grid: nil)
        XCTAssertEqual(found.count, 1)
        XCTAssertNil(found.first?.bars)
        XCTAssertTrue(found.first?.tag.hasSuffix(" S") ?? false)
    }

    func testNoBreakdownInASteadySongOrAnIntroWithoutBass() {
        func steady(bass: (Double) -> Float) -> WaveformData {
            let cps = WaveformData.columnsPerSecond
            let columns = (0..<Int(40 * cps)).map { i -> WaveformColumn in
                WaveformRenderTestSupport.column(low: bass(Double(i) / cps), mid: 0.08, high: 0.05)
            }
            return WaveformData(duration: 40, columns: columns)
        }
        XCTAssertTrue(BreakdownDetector.detect(data: steady { _ in 0.3 }, grid: nil).isEmpty)
        // Bass only from 10 s on: the quiet start is an intro, not a breakdown.
        XCTAssertTrue(BreakdownDetector.detect(data: steady { $0 < 10 ? 0.001 : 0.3 }, grid: nil).isEmpty)
        // A song with no bass at all has none to lose.
        XCTAssertTrue(BreakdownDetector.detect(data: steady { _ in 0.0005 }, grid: nil).isEmpty)
        XCTAssertTrue(BreakdownDetector.detect(data: .empty, grid: nil).isEmpty)
    }

    func testBassDroppingOutForOneBeatIsNotABreakdown() {
        let cps = WaveformData.columnsPerSecond
        let columns = (0..<Int(40 * cps)).map { i -> WaveformColumn in
            let t = Double(i) / cps
            return WaveformRenderTestSupport.column(low: (t > 20 && t < 20.4) ? 0.001 : 0.3, mid: 0.08, high: 0.05)
        }
        XCTAssertTrue(BreakdownDetector.detect(data: WaveformData(duration: 40, columns: columns), grid: nil).isEmpty)
    }

    // MARK: Overviews

    func testOverviewSeeksLikeTheProgressBar() {
        XCTAssertEqual(StageOverviewMath.seekSeconds(x: 250, width: 1000, duration: 200) ?? -1, 50, accuracy: 1e-9)
        XCTAssertEqual(StageOverviewMath.seekSeconds(x: -30, width: 1000, duration: 200), 0)
        XCTAssertEqual(StageOverviewMath.seekSeconds(x: 5000, width: 1000, duration: 200), 200)
        XCTAssertNil(StageOverviewMath.seekSeconds(x: 100, width: 1000, duration: 0), "no duration, no seek")
        XCTAssertEqual(StageOverviewMath.fraction(x: .nan, width: 1000), 0)
    }

    func testEndStripIsTheLastThirtySecondsAndTheTriangleBlinksInTheLastFifteen() {
        XCTAssertEqual(StageOverviewMath.endStrip(duration: 240), 210...240)
        XCTAssertEqual(StageOverviewMath.endStrip(duration: 40), 20...40, "never more than the last half of a short song")
        XCTAssertNil(StageOverviewMath.endStrip(duration: 0))
        XCTAssertFalse(StageOverviewMath.isBlinking(position: 100, duration: 240, isPlaying: true))
        XCTAssertFalse(StageOverviewMath.isBlinking(position: 224, duration: 240, isPlaying: true))
        XCTAssertTrue(StageOverviewMath.isBlinking(position: 226, duration: 240, isPlaying: true))
        XCTAssertFalse(StageOverviewMath.isBlinking(position: 226, duration: 240, isPlaying: false), "paused: steady")
        XCTAssertFalse(StageOverviewMath.isBlinking(position: 240, duration: 240, isPlaying: true))
        XCTAssertFalse(StageOverviewMath.isBlinking(position: 20, duration: 25, isPlaying: true), "a very short clip never blinks")
    }

    func testFractionSpans() {
        let span = StageFractionSpan(startSeconds: 60, endSeconds: 120, duration: 240)
        XCTAssertEqual(span?.start, 0.25)
        XCTAssertEqual(span?.end, 0.5)
        XCTAssertEqual(StageFractionSpan(startSeconds: -10, endSeconds: 500, duration: 240)?.end, 1)
        XCTAssertNil(StageFractionSpan(startSeconds: 0, endSeconds: 10, duration: 0))
    }

    // MARK: Colours and loops

    func testCueFlagsUseTheDeckPadColours() {
        XCTAssertEqual(StageCuePalette.rgb(slot: 0), StageCuePalette.rgb(slot: 4))
        XCTAssertNotEqual(StageCuePalette.rgb(slot: 0), StageCuePalette.rgb(slot: 1))
        XCTAssertGreaterThan(StageCuePalette.rgb(slot: 1).g, StageCuePalette.rgb(slot: 1).r, "slot 2 is green")
    }

    func testLoopRegionNeedsLength() {
        XCTAssertNotNil(WaveformLoopRegion(startSeconds: 10, endSeconds: 14))
        XCTAssertNil(WaveformLoopRegion(startSeconds: 10, endSeconds: 10))
        XCTAssertNil(WaveformLoopRegion(startSeconds: -1, endSeconds: 4))
        XCTAssertNil(WaveformLoopRegion(startSeconds: .nan, endSeconds: 4))
    }

    func testSettingsKeepTheDefaultsAndOldFiles() throws {
        let defaults = WaveformDisplaySettings()
        XCTAssertEqual(defaults.style, .rgb)
        XCTAssertEqual(defaults.defaultZoom, .bars8)
        XCTAssertTrue(defaults.showBarNumbers)
        XCTAssertTrue(defaults.showMixWindow)
        let old = try JSONDecoder().decode(WaveformDisplaySettings.self, from: Data(#"{"style":"simple","defaultZoom":16}"#.utf8))
        XCTAssertEqual(old.style, .simple)
        XCTAssertEqual(old.defaultZoom, .bars16)
        XCTAssertTrue(old.showBarNumbers, "fields missing from an older file keep their default")
    }
}
