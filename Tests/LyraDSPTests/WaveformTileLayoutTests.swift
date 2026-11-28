import XCTest
import Foundation
@testable import LyraCore

/// Tile strip geometry, the playhead clock and change detection (E4, waveform plan §4).
final class WaveformTileLayoutTests: XCTestCase {
    private typealias S = WaveformRenderTestSupport

    private func layout(width: Double = 1500, seconds: Double = 15, scale: Double = 2) -> WaveformTileLayout {
        WaveformTileLayout(widthPoints: width, visibleSeconds: seconds, scale: scale)
    }

    func testOneColumnPerDevicePixelAtTheExactZoom() {
        let l = layout()
        XCTAssertEqual(l.exactSecondsPerPixel, 15 / 3000, accuracy: 1e-12)
        XCTAssertEqual(l.tileWidthPoints, 256)
        // The quantised resolution is within about 2.2 % of the exact one.
        XCTAssertEqual(l.secondsPerPixel / l.exactSecondsPerPixel, 1, accuracy: 0.023)
    }

    func testQuantisationKeepsTilesWhileResizingByFractions() {
        let base = layout(width: 1500)
        let steps = Set((0..<20).map { layout(width: 1500 + Double($0) * 0.5).zoomStep })
        XCTAssertEqual(steps.count, 1, "a 10 pt resize must not re-tile")
        XCTAssertNotEqual(layout(width: 1500).zoomStep, layout(width: 1800).zoomStep)
        XCTAssertEqual(WaveformTileLayout.quantized(WaveformTileLayout.quantized(0.0046)), WaveformTileLayout.quantized(0.0046), accuracy: 1e-12)
        XCTAssertGreaterThan(base.tileSeconds, 0)
    }

    func testTilesCoverTheVisibleRangeWithMargin() {
        let l = layout()
        let time = 100.0
        let range = l.visibleRange(at: time)
        XCTAssertEqual(range.lowerBound, 100 - 7.5, accuracy: 1e-9)
        XCTAssertEqual(range.upperBound, 100 + 7.5, accuracy: 1e-9)
        let needed = l.requiredTiles(at: time, songSeconds: 300)!
        XCTAssertLessThanOrEqual(l.startSeconds(ofTile: needed.lowerBound), range.lowerBound)
        XCTAssertGreaterThanOrEqual(l.startSeconds(ofTile: needed.upperBound) + l.tileSeconds, range.upperBound)
        let wanted = l.tiles(at: time, songSeconds: 300)!
        XCTAssertEqual(wanted.lowerBound, needed.lowerBound - 1)
        XCTAssertEqual(wanted.upperBound, needed.upperBound + 2)
        // About 3000 px across: six or seven 512 px tiles plus the margin.
        XCTAssertLessThanOrEqual(wanted.count, 11)
    }

    func testTilesAreClippedToTheSong() {
        let l = layout()
        XCTAssertEqual(l.tiles(at: 0, songSeconds: 300)!.lowerBound, 0)
        let end = l.tiles(at: 300, songSeconds: 300)!
        XCTAssertEqual(end.upperBound, l.tileIndex(containing: 300 - 1e-9))
        XCTAssertNil(l.tiles(at: 1000, songSeconds: 300))
        XCTAssertNil(l.tiles(at: 10, songSeconds: 0))
        XCTAssertNil(l.tiles(at: .nan, songSeconds: 300))
    }

    func testPlayheadSitsAtTheFixedFractionAndSnapsToDevicePixels() {
        let l = layout()
        for time in [0.0, 1.234567, 77.7777, 203.141592] {
            let origin = l.stripOrigin(atTime: time, base: 0)
            XCTAssertEqual(origin * 2, (origin * 2).rounded(), accuracy: 1e-9)
            let playheadX = origin + l.stripX(forSeconds: time, base: 0)
            XCTAssertEqual(playheadX, 750, accuracy: 0.5)
        }
        let edge = WaveformTileLayout(widthPoints: 1000, visibleSeconds: 10, scale: 2, playheadFraction: 0.25)
        XCTAssertEqual(edge.stripOrigin(atTime: 5, base: 5), 250, accuracy: 0.5)
    }

    func testTilePositionsJoinExactlyByTime() {
        let l = layout()
        for index in 0..<6 {
            let right = l.stripX(forSeconds: l.startSeconds(ofTile: index) + l.tileSeconds, base: 0)
            let nextLeft = l.stripX(forSeconds: l.startSeconds(ofTile: index + 1), base: 0)
            XCTAssertEqual(right, nextLeft, accuracy: 1e-9)
        }
    }

    func testRebaseKeepsStripCoordinatesSmallOnLongSongs() {
        let l = layout(width: 1500, seconds: 3.75)     // 2 bars at 128 BPM
        XCTAssertFalse(l.needsRebase(time: 10, base: 0))
        XCTAssertTrue(l.needsRebase(time: 3600, base: 0))     // an hour in
        // Re-based, positions stay small and the playhead is unchanged.
        let origin = l.stripOrigin(atTime: 3600, base: 3600)
        XCTAssertEqual(origin, 750, accuracy: 0.5)
    }

    func testDegenerateInputsAreSanitised() {
        let l = WaveformTileLayout(widthPoints: .nan, visibleSeconds: -4, scale: 0, playheadFraction: 9, tileWidthPixels: 0)
        XCTAssertTrue(l.exactSecondsPerPixel.isFinite && l.exactSecondsPerPixel > 0)
        XCTAssertEqual(l.playheadFraction, 1)
        XCTAssertEqual(l.tileWidthPixels, 1)
        XCTAssertEqual(WaveformTileLayout.step(of: 0), 0)
        XCTAssertEqual(WaveformTileLayout.quantized(-1), 1.0 / 150, accuracy: 1e-12)
    }

    // MARK: Playhead clock

    func testClockExtrapolatesSteadyPlaybackBetweenUpdates() {
        var clock = WaveformPlayheadClock()
        // Telemetry at 30 Hz, display at 120 Hz, normal speed.
        var shown: [Double] = []
        for frame in 0..<120 {
            let now = Double(frame) / 120
            let observed = (now * 30).rounded(.down) / 30     // steps every 33 ms
            let s = clock.sample(observed: observed, now: now, rate: 1, playing: nil)
            shown.append(s.time)
        }
        // After warm-up the shown time never runs backwards by more than a hair and tracks the true time.
        for frame in 20..<120 {
            let now = Double(frame) / 120
            XCTAssertEqual(shown[frame], now, accuracy: 0.045)
            XCTAssertGreaterThanOrEqual(shown[frame] - shown[frame - 1], -0.012)
        }
        XCTAssertTrue(clock.sample(observed: 0.99, now: 1.0, rate: 1, playing: nil).isMoving)
    }

    func testClockHonoursTheOwnersPlayState() {
        var clock = WaveformPlayheadClock()
        _ = clock.sample(observed: 5, now: 0, rate: 1, playing: false)
        let paused = clock.sample(observed: 5, now: 0.2, rate: 1, playing: false)
        XCTAssertEqual(paused.time, 5)
        XCTAssertFalse(paused.isMoving)
        let playing = clock.sample(observed: 5, now: 0.3, rate: 1, playing: true)
        XCTAssertGreaterThan(playing.time, 5)
        XCTAssertLessThanOrEqual(playing.time, 5 + WaveformPlayheadClock.hintedExtrapolation * 1.0001)
        // Playback rate scales the extrapolation.
        var fast = WaveformPlayheadClock()
        _ = fast.sample(observed: 5, now: 0, rate: 1.5, playing: true)
        XCTAssertEqual(fast.sample(observed: 5, now: 0.1, rate: 1.5, playing: true).time, 5.15, accuracy: 1e-9)
    }

    func testClockDoesNotRunAheadAfterASeekOrAPause() {
        var clock = WaveformPlayheadClock()
        var t = 0.0
        for _ in 0..<10 {   // steady playback
            _ = clock.sample(observed: t, now: t, rate: 1, playing: nil)
            t += 0.033
        }
        // A seek: the observed time jumps. The clock must show the new time, not new + extrapolation.
        let seek = clock.sample(observed: 120, now: t, rate: 1, playing: nil)
        XCTAssertEqual(seek.time, 120, accuracy: 1e-9)
        XCTAssertFalse(seek.isMoving)
        let later = clock.sample(observed: 120, now: t + 0.1, rate: 1, playing: nil)
        XCTAssertEqual(later.time, 120, accuracy: 1e-9)
        // Playback stops: after the grace the time rests on the last observation.
        let paused = clock.sample(observed: 120, now: t + 1, rate: 1, playing: nil)
        XCTAssertEqual(paused.time, 120, accuracy: 1e-9)
        XCTAssertFalse(paused.isMoving)
    }

    func testClockSanitisesBadInput() {
        var clock = WaveformPlayheadClock()
        let s = clock.sample(observed: .nan, now: 1, rate: .infinity, playing: true)
        XCTAssertTrue(s.time.isFinite)
        XCTAssertGreaterThanOrEqual(s.time, 0)
        clock.reset()
        XCTAssertEqual(clock.sample(observed: -3, now: 2, rate: 1, playing: false).time, 0)
    }

    // MARK: Change detection

    func testFirstDifferingColumnFindsWhereAGrowingWaveformChanged() {
        let a = S.syntheticSong(seconds: 30)
        XCTAssertNil(a.firstDifferingColumn(from: a))
        XCTAssertNil(a.firstDifferingColumn(from: S.syntheticSong(seconds: 30)))
        // Longer: the change starts where the shorter one ended.
        let longer = S.syntheticSong(seconds: 31)
        XCTAssertEqual(longer.firstDifferingColumn(from: a), a.columnCount)
        XCTAssertEqual(a.firstDifferingColumn(from: longer), a.columnCount)
        // A single changed column in the middle.
        var columns = (0..<a.columnCount).map { a.levels[0].column(at: $0) }
        columns[4321].peak = 3
        let edited = WaveformData(duration: 30, columns: columns)
        XCTAssertEqual(edited.firstDifferingColumn(from: a), 4321)
        XCTAssertEqual(WaveformData.empty.firstDifferingColumn(from: WaveformData.empty), nil)
    }

    func testSharesStorageIsAConstantTimeSameValueCheck() {
        let a = S.syntheticSong(seconds: 10)
        let copy = a
        XCTAssertTrue(a.sharesStorage(with: copy))
        XCTAssertFalse(a.sharesStorage(with: S.syntheticSong(seconds: 10)))   // equal content, other storage
        XCTAssertFalse(a.sharesStorage(with: S.syntheticSong(seconds: 11)))
    }
}
