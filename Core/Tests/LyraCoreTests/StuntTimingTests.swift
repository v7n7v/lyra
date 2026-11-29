import XCTest
import LyraCore

final class StuntTimingTests: XCTestCase {
    // MARK: Durations

    func testBassDropIsFourBeats() {
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 120), 2.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 128), 1.875, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 174), 4 * 60.0 / 174, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 60), 4.0, accuracy: 1e-9)
    }

    func testEchoFreezeIsFourBeatsAndBrakeIsTwo() {
        XCTAssertEqual(StuntTiming.duration(for: .echoFreeze, bpm: 120), 2.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .vinylBrake, bpm: 120), 1.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .vinylBrake, bpm: 128), 0.9375, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .vinylBrake, bpm: 60), 2.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .vinylBrake, bpm: 174), 120.0 / 174, accuracy: 1e-9)
    }

    func testRateScalesTheEffectiveTempo() {
        // 120 BPM at 1.5x is heard as 180 BPM: 4 beats take 4/3 s.
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 120, rate: 1.5), 4.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .vinylBrake, bpm: 120, rate: 0.5), 2.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.effectiveBPM(bpm: 128, rate: 0.9) ?? 0, 115.2, accuracy: 1e-9)
    }

    func testDurationsAreClamped() {
        // 4 beats at 40 BPM is 6 s -> 4 s; 2 beats at 600 BPM is 0.2 s -> 0.4 s.
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 40), StuntTiming.maximumDuration)
        XCTAssertEqual(StuntTiming.duration(for: .echoFreeze, bpm: 30), StuntTiming.maximumDuration)
        XCTAssertEqual(StuntTiming.duration(for: .vinylBrake, bpm: 600), StuntTiming.minimumDuration)
    }

    func testUnknownBPMFallsBackToTheOldSeconds() {
        for bpm in [nil, 0, -90, .nan, .infinity] as [Double?] {
            XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: bpm), 1.6)
            XCTAssertEqual(StuntTiming.duration(for: .echoFreeze, bpm: bpm), 2.25)
            XCTAssertEqual(StuntTiming.duration(for: .vinylBrake, bpm: bpm), 1.2)
        }
        XCTAssertNil(StuntTiming.effectiveBPM(bpm: nil, rate: 1))
    }

    func testBadRateCountsAsOne() {
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 120, rate: 0), 2.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 120, rate: .nan), 2.0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.duration(for: .bassDrop, bpm: 120, rate: nil), 2.0, accuracy: 1e-9)
    }

    func testEchoPhasesAddUpAndKeepTheOldProportions() {
        let p = StuntTiming.echoPhases(total: 2.25)
        XCTAssertEqual(p.fadeOut, 0.65, accuracy: 1e-9)
        XCTAssertEqual(p.float, 1.15, accuracy: 1e-9)
        XCTAssertEqual(p.restore, 0.45, accuracy: 1e-9)
        let q = StuntTiming.echoPhases(total: 2.0)
        XCTAssertEqual(q.fadeOut + q.float + q.restore, 2.0, accuracy: 1e-9)
    }

    // MARK: Start delay

    private func grid(bpm: Double = 120, first: Double = 0, confidence: Double = 0.9) -> BeatGrid {
        BeatGrid(bpm: bpm, firstBeatSeconds: first, confidence: confidence)
    }

    func testDelayExactlyOnABeatIsZero() {
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: 10.0), 0, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(first: 0.25), positionSeconds: 10.25), 0, accuracy: 1e-9)
    }

    func testDelayJustAfterABeatWaitsAlmostAFullBeat() {
        // 0.1 s after a beat at 120 BPM (0.5 s beats): 0.4 s to the next one.
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: 10.1), 0.4, accuracy: 1e-9)
        // 0.03 s after: past the on-the-beat grace.
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: 10.03), 0.47, accuracy: 1e-9)
    }

    func testDelayWithinGraceAfterABeatIsZero() {
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: 10.01), 0, accuracy: 1e-9)
    }

    func testDelayJustBeforeABeatIsSmall() {
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: 9.95), 0.05, accuracy: 1e-9)
    }

    func testDelayIsNeverMoreThanOneBeatAndScalesWithRate() {
        for pos in stride(from: 0.0, to: 5.0, by: 0.037) {
            let d = StuntTiming.startDelay(grid: grid(bpm: 128, first: 0.3), positionSeconds: pos)
            XCTAssertGreaterThanOrEqual(d, 0)
            XCTAssertLessThanOrEqual(d, 60.0 / 128 + 1e-9)
        }
        // 0.1 s of track after a beat at 1.25x: 0.4 s of track left = 0.32 s of real time.
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: 10.1, rate: 1.25), 0.32, accuracy: 1e-9)
    }

    func testDelayBeforeTheFirstBeat() {
        // First beat at 1.0 s; playhead at 0.8 s -> 0.2 s to wait.
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(first: 1.0), positionSeconds: 0.8), 0.2, accuracy: 1e-9)
    }

    func testNoConfidentGridStartsImmediately() {
        XCTAssertEqual(StuntTiming.startDelay(grid: nil, positionSeconds: 10.1), 0)
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(confidence: 0.59), positionSeconds: 10.1), 0)
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(bpm: 0), positionSeconds: 10.1), 0)
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: .nan), 0)
        XCTAssertEqual(StuntTiming.startDelay(grid: grid(), positionSeconds: 10.1, rate: 0), 0)
        XCTAssertEqual(
            StuntTiming.startDelay(grid: grid(confidence: BeatGrid.minimumConfidenceForBeatmatch), positionSeconds: 10.1),
            0.4, accuracy: 1e-9)
    }

    func testDelayFollowsPerBeatTimesWhenPresent() {
        // Drifting grid: beats at 0, 0.5, 1.1, 1.6. Position 0.8 is in the 0.5...1.1 beat -> 0.3 s to go.
        let g = BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 0.9, beatTimes: [0, 0.5, 1.1, 1.6])
        XCTAssertEqual(StuntTiming.startDelay(grid: g, positionSeconds: 0.8), 0.3, accuracy: 1e-9)
    }

    func testPhaseDelayForLiveBeats() {
        // 0.25 of a 0.5 s beat gone -> 0.375 s left.
        XCTAssertEqual(StuntTiming.delayToNextBeat(phase: 7.25, beatSeconds: 0.5), 0.375, accuracy: 1e-9)
        XCTAssertEqual(StuntTiming.delayToNextBeat(phase: 3.0, beatSeconds: 0.5), 0)
        XCTAssertEqual(StuntTiming.delayToNextBeat(phase: 0.99999999999, beatSeconds: 0.5), 0, accuracy: 1e-6)
        XCTAssertEqual(StuntTiming.delayToNextBeat(phase: .nan, beatSeconds: 0.5), 0)
        XCTAssertEqual(StuntTiming.delayToNextBeat(phase: 0.5, beatSeconds: 0), 0)
    }
}
