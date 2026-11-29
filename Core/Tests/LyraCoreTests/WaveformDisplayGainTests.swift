import XCTest
@testable import LyraCore

/// Stream waveform display (2026-11-28): the per-song display gain, the tile invalidation and throttle rules, the
/// not-learned-yet placeholder and the lane presentation decision.
final class WaveformDisplayGainTests: XCTestCase {
    private typealias S = WaveformRenderTestSupport

    /// `data` with every non-silent byte moved by `db` (what the tap delivers for a page playing quieter).
    private func scaled(_ data: WaveformData, db: Float) -> WaveformData {
        let steps = db * 254 / WaveformData.curveRangeDB
        let bytes = data.levels[0].bytes.map { b -> UInt8 in
            guard b > 0 else { return 0 }
            let v = (Float(b) + steps).rounded()
            return v < 1 ? 0 : UInt8(min(255, v))
        }
        return WaveformData(duration: data.duration, columnsPerSecond: data.columnsPerSecond, bytes: bytes)
    }

    /// A stream learned up to `seconds` out of `total`: the full song's columns with the unheard part silent.
    private func learned(_ data: WaveformData, upTo seconds: Double) -> WaveformData {
        let keep = Int(seconds * data.columnsPerSecond) * WaveformData.bytesPerColumn
        var bytes = data.levels[0].bytes
        for i in min(keep, bytes.count)..<bytes.count { bytes[i] = 0 }
        return WaveformData(duration: data.duration, columnsPerSecond: data.columnsPerSecond, bytes: bytes)
    }

    /// The tallest drawn half height (pixels from the centre) across a bitmap.
    private func maxHalfHeight(_ bitmap: WaveformBitmap) -> Int {
        var best = 0
        for x in 0..<bitmap.width {
            for y in 0..<(bitmap.height / 2) where bitmap.pixel(x: x, y: y).a > 24 {
                best = max(best, bitmap.height / 2 - y)
                break
            }
        }
        return best
    }

    // MARK: Gain

    func testLocalLoudMasterStaysAtOne() {
        let song = S.syntheticSong(seconds: 30)
        XCTAssertEqual(WaveformDisplayGain.gain(for: song), 1, accuracy: 0.001, "a loud local file is drawn exactly as before")
        XCTAssertNil(WaveformDisplayGain.table(forGain: 1))
    }

    func testQuietStreamIsScaledSoItsLoudPartsFillAboutNinetyPercent() throws {
        let song = S.syntheticSong(seconds: 30)
        let quiet = scaled(song, db: -26)
        let gain = WaveformDisplayGain.gain(for: quiet)
        XCTAssertGreaterThan(gain, 10, "a stream 26 dB down is scaled up a lot")
        let reference = try XCTUnwrap(WaveformDisplayGain.referencePeak(of: quiet))
        XCTAssertEqual(reference * gain, WaveformDisplayGain.targetPeakLinear, accuracy: 0.01)

        // Drawn: the raw envelope is a sliver; the scaled one reaches about 90 % of the half height.
        let height = 180
        let columns = quiet.slice(from: 0, to: 30, pixels: 600)
        let raw = WaveformTileRasterizer.bitmap(columns: columns, height: height, style: .rgb, tint: .deckA)
        let shown = WaveformTileRasterizer.bitmap(columns: columns, height: height, style: .rgb, tint: .deckA,
                                                  display: WaveformDisplayOptions(gain: gain))
        S.dump(raw, named: "stream-raw-tap-level")
        S.dump(shown, named: "stream-display-gain")
        // Half learned, with the placeholder in the part not heard yet.
        let partial = learned(quiet, upTo: 15).slice(from: 0, to: 30, pixels: 600)
        S.dump(WaveformTileRasterizer.bitmap(columns: partial, height: height, style: .rgb, tint: .deckA,
                                             display: WaveformDisplayOptions(gain: gain, unknownPlaceholder: true)),
               named: "stream-half-learned")
        let half = Float(height) / 2
        XCTAssertLessThan(Float(maxHalfHeight(raw)) / half, 0.35, "the raw tap level is thin")
        XCTAssertGreaterThan(Float(maxHalfHeight(shown)) / half, 0.84)
        XCTAssertLessThanOrEqual(Float(maxHalfHeight(shown)) / half, 0.96)
    }

    func testScaledStreamIsAsBrightAsTheLocalFile() {
        let song = S.syntheticSong(seconds: 20)
        let quiet = scaled(song, db: -24)
        let gain = WaveformDisplayGain.gain(for: quiet)
        // The loudest column of the first 8 s (a kick).
        let index = (0..<(150 * 8)).max { song.levels[0].column(at: $0).rms < song.levels[0].column(at: $1).rms } ?? 0
        var c = [quiet.levels[0].column(at: index)]
        let rawAlpha = WaveformColorMath.color(for: c[0], style: .rgb, tint: .deckA).alpha
        WaveformDisplayGain.apply(WaveformDisplayGain.table(forGain: gain)!, to: &c)
        let shownAlpha = WaveformColorMath.color(for: c[0], style: .rgb, tint: .deckA).alpha
        let localAlpha = WaveformColorMath.color(for: song.levels[0].column(at: index), style: .rgb, tint: .deckA).alpha
        XCTAssertLessThan(rawAlpha, 0.5, "drawn at the raw level the stream is faint")
        XCTAssertEqual(shownAlpha, localAlpha, accuracy: 0.08, "scaled, it is as bright as the file")
    }

    func testSilenceFloor() {
        XCTAssertEqual(WaveformDisplayGain.gain(for: nil), 1)
        XCTAssertEqual(WaveformDisplayGain.gain(for: WaveformData(duration: 10, columns: Array(repeating: .silent, count: 1500))), 1,
                       "nothing known: no scaling")
        // Near-silence (peaks around -45 dBFS) is scaled by at most the floor's gain, not up to full height.
        let hiss = WaveformData(duration: 10, columns: Array(repeating: WaveformColumn(peak: WaveformData.encode(0.0056),
                                                                                       rms: WaveformData.encode(0.003)), count: 1500))
        let gain = WaveformDisplayGain.gain(for: hiss)
        let floorGain = WaveformDisplayGain.targetPeakLinear / powf(10, WaveformDisplayGain.referenceFloorDB / 20)
        XCTAssertEqual(gain, min(floorGain, powf(10, WaveformDisplayGain.maximumGainDB / 20)), accuracy: 0.01)
        XCTAssertLessThan(0.0056 * gain, 0.4, "hiss stays well below the lane's loud level")
        // Too little known yet: no scaling.
        var few = Array(repeating: WaveformColumn.silent, count: 1500)
        for i in 0..<5 { few[i] = WaveformColumn(peak: 100, rms: 90) }
        XCTAssertEqual(WaveformDisplayGain.gain(for: WaveformData(duration: 10, columns: few)), 1)
    }

    func testTableKeepsSilenceAndShiftsByTheGain() throws {
        let table = try XCTUnwrap(WaveformDisplayGain.table(forGain: powf(10, 12 / 20)))
        XCTAssertEqual(table[0], 0)
        XCTAssertEqual(Int(table[100]) - 100, Int((12 * 254 / WaveformData.curveRangeDB).rounded()))
        XCTAssertEqual(table[255], 255)
        XCTAssertEqual(WaveformData.decode(table[120]) / WaveformData.decode(120), powf(10, 12 / 20), accuracy: 0.05)
    }

    func testGainIsStableWhileAStreamIsLearned() {
        // A quiet stream with a quieter intro: the reference grows as more is heard; the gain in use only steps when
        // the change is worth a redraw, and ends within 10 % of the whole song's gain.
        let song = scaled(S.syntheticSong(seconds: 120), db: -22)
        var bytes = song.levels[0].bytes
        let introColumns = 150 * 12
        for i in 0..<(introColumns * WaveformData.bytesPerColumn) where bytes[i] > 0 {
            bytes[i] = UInt8(max(1, Int(bytes[i]) - 40))   // intro about 7.5 dB down
        }
        let withIntro = WaveformData(duration: 120, bytes: bytes)
        var tracker = WaveformDisplayGain.Tracker()
        var changes = 0
        var t = 1.0
        while t <= 120 {
            let before = tracker.applied
            if tracker.update(proposed: WaveformDisplayGain.gain(for: learned(withIntro, upTo: t))) {
                changes += 1
                if changes > 1 { XCTAssertLessThan(tracker.applied, before, "as the reference grows the gain only steps down: no flapping") }
            }
            t += 2.5   // the live learner publishes every 2.5 s
        }
        let full = WaveformDisplayGain.gain(for: withIntro)
        XCTAssertLessThanOrEqual(changes, 7, "48 updates, a handful of redraws: the gain does not chase every update")
        XCTAssertEqual(tracker.applied / full, 1, accuracy: WaveformDisplayGain.changeThreshold + 0.001)

        // Small moves never redraw.
        var steady = WaveformDisplayGain.Tracker()
        XCTAssertTrue(steady.update(proposed: 10))
        XCTAssertFalse(steady.update(proposed: 10.8))
        XCTAssertFalse(steady.update(proposed: 9.2))
        XCTAssertTrue(steady.update(proposed: 8.5))
        XCTAssertEqual(steady.applied, 8.5)
        // A local file proposes 1 from the start: nothing to redo.
        var local = WaveformDisplayGain.Tracker()
        XCTAssertFalse(local.update(proposed: 1))
    }

    // MARK: Invalidation

    func testDifferingColumnRangeIsTheChangedRun() {
        let song = S.syntheticSong(seconds: 60)
        let a = learned(song, upTo: 20)
        let b = learned(song, upTo: 22.5)
        let range = b.differingColumnRange(from: a)
        XCTAssertNotNil(range)
        XCTAssertGreaterThanOrEqual(range!.lowerBound, 20 * 150 - 1)
        XCTAssertLessThanOrEqual(range!.upperBound, Int(22.5 * 150))
        XCTAssertNil(a.differingColumnRange(from: a))
    }

    func testOnlyTheTilesOverTheChangeAreRedone() {
        let layout = WaveformTileLayout(widthPoints: 800, visibleSeconds: 16, scale: 2)
        let tile = layout.tileSeconds
        // A change in the middle of tile 3 touches tile 3 only.
        let mid = Int((3.5 * tile) * 150)
        XCTAssertEqual(WaveformTileInvalidation.affectedTiles(columns: mid...(mid + 40), columnsPerSecond: 150, layout: layout), 3...3)
        // A change at the edge of tile 3 also touches tile 4 (the mip slack), but nothing further.
        let edge = Int((4 * tile) * 150) - 10
        let touched = WaveformTileInvalidation.affectedTiles(columns: edge...(edge + 5), columnsPerSecond: 150, layout: layout)
        XCTAssertEqual(touched, 3...4)
        let range = WaveformTileInvalidation.secondsRange(ofColumns: mid...(mid + 40), columnsPerSecond: 150)
        XCTAssertFalse(WaveformTileInvalidation.tileIsAffected(tileStart: 5 * tile, tileSpan: tile, changed: range))
        XCTAssertTrue(WaveformTileInvalidation.tileIsAffected(tileStart: 3 * tile, tileSpan: tile, changed: range))
    }

    func testATileIsRedoneAtMostFourTimesASecond() {
        var throttle = WaveformTileInvalidation.Throttle()
        XCTAssertTrue(throttle.canStart(2, now: 10, hasImage: true))
        throttle.didStart(2, now: 10)
        XCTAssertFalse(throttle.canStart(2, now: 10.1, hasImage: true), "held back while it was drawn 0.1 s ago")
        XCTAssertEqual(throttle.nextAllowed(2, now: 10.1) ?? 0, 10.25, accuracy: 1e-9)
        XCTAssertTrue(throttle.canStart(2, now: 10.1, hasImage: false), "a tile with no image yet is never held back")
        XCTAssertTrue(throttle.canStart(3, now: 10.1, hasImage: true), "other tiles are independent")
        XCTAssertTrue(throttle.canStart(2, now: 10.26, hasImage: true))
        // Updates arriving at 30 Hz for two seconds start at most 9 renders of one tile.
        var t = 0.0, starts = 0
        var busy = WaveformTileInvalidation.Throttle()
        while t < 2 {
            if busy.canStart(0, now: t, hasImage: true) { busy.didStart(0, now: t); starts += 1 }
            t += 1.0 / 30
        }
        XCTAssertLessThanOrEqual(starts, 9)
    }

    // MARK: Placeholder

    func testUnknownColumnsGetAQuietCentreLineOnlyForStreams() {
        let loud = S.column(low: 0.4, mid: 0.1, high: 0.05)
        let columns: [WaveformColumn] = [.silent, loud, .silent]
        let height = 60
        let stream = WaveformTileRasterizer.bitmap(columns: columns, height: height, style: .rgb, tint: .deckA,
                                                   display: WaveformDisplayOptions(unknownPlaceholder: true))
        let centre = stream.pixel(x: 0, y: height / 2)
        XCTAssertGreaterThan(centre.a, 20, "the unknown column shows the line")
        XCTAssertLessThan(centre.a, 60, "quietly")
        XCTAssertEqual(stream.pixel(x: 0, y: height / 2 - 4).a, 0, "a thin line, nothing above it")
        let local = WaveformTileRasterizer.bitmap(columns: columns, height: height, style: .rgb, tint: .deckA)
        XCTAssertEqual(local.pixel(x: 0, y: height / 2).a, 0, "a local file's silence stays transparent")
        for y in 0..<height {
            let a = stream.pixel(x: 1, y: y), b = local.pixel(x: 1, y: y)
            XCTAssertTrue(a.r == b.r && a.g == b.g && a.b == b.b && a.a == b.a, "known columns are untouched")
        }
    }

    func testPlaceholderStopsAtTheEndOfTheSong() {
        let rasterizer = WaveformTileRasterizer()
        let data = WaveformData(duration: 2, columns: Array(repeating: .silent, count: 300))
        let request = WaveformTileRequest(tileIndex: 0, secondsPerPixel: 0.01, widthPixels: 400, heightPixels: 40,
                                          style: .rgb, tint: .deckA)
        let b = rasterizer.bitmap(for: request, data: data, display: WaveformDisplayOptions(unknownPlaceholder: true))
        XCTAssertGreaterThan(b.pixel(x: 100, y: 20).a, 0, "inside the song: the line")
        XCTAssertEqual(b.pixel(x: 300, y: 20).a, 0, "after the song's end: nothing")
    }

    func testLanePresentationDecision() {
        // A cued stream that has not been heard: the placeholder and the grid, never the blank old lane.
        let cued = WaveformLanePresentation(hasWaveform: false, isStream: true, isLocal: false, isPlaying: false, tapActive: false)
        XCTAssertFalse(cued.showsLiveFallback)
        XCTAssertTrue(cued.showsUnknownPlaceholder)
        XCTAssertTrue(cued.showsMarkings)
        // A stream being learned (data partly known): tiles with the placeholder in the unknown part.
        let learning = WaveformLanePresentation(hasWaveform: true, isStream: true, isLocal: false, isPlaying: true, tapActive: true)
        XCTAssertFalse(learning.showsLiveFallback)
        XCTAssertTrue(learning.showsUnknownPlaceholder)
        XCTAssertTrue(learning.showsMarkings)
        // Playing with the tap on but nothing published yet: the placeholder, data arrives in a moment.
        let starting = WaveformLanePresentation(hasWaveform: false, isStream: true, isLocal: false, isPlaying: true, tapActive: true)
        XCTAssertTrue(starting.showsUnknownPlaceholder)
        // Playing without the tap: nothing will be learned, the live meter lane stands in.
        let noTap = WaveformLanePresentation(hasWaveform: false, isStream: true, isLocal: false, isPlaying: true, tapActive: false)
        XCTAssertTrue(noTap.showsLiveFallback)
        XCTAssertFalse(noTap.showsMarkings)
        // A local file being analysed keeps its coarse overview; analysed, no placeholder.
        let analysing = WaveformLanePresentation(hasWaveform: false, isStream: false, isLocal: true, isPlaying: false, tapActive: false)
        XCTAssertTrue(analysing.showsLiveFallback)
        XCTAssertFalse(analysing.showsUnknownPlaceholder)
        let analysed = WaveformLanePresentation(hasWaveform: true, isStream: false, isLocal: true, isPlaying: true, tapActive: false)
        XCTAssertFalse(analysed.showsUnknownPlaceholder)
        XCTAssertTrue(analysed.showsMarkings)
        // An empty deck: unchanged.
        let empty = WaveformLanePresentation(hasWaveform: false, isStream: false, isLocal: false, isPlaying: false, tapActive: false)
        XCTAssertTrue(empty.showsLiveFallback)
        XCTAssertFalse(empty.showsMarkings)
    }

    #if canImport(CoreGraphics)
    func testGainedTileStaysQuickToRasterize() {
        let song = scaled(S.syntheticSong(seconds: 60), db: -24)
        let gain = WaveformDisplayGain.gain(for: song)
        let rasterizer = WaveformTileRasterizer()
        let request = WaveformTileRequest(tileIndex: 2, secondsPerPixel: 1.0 / 150, heightPixels: 180, style: .rgb, tint: .deckA)
        let display = WaveformDisplayOptions(gain: gain, unknownPlaceholder: true)
        _ = rasterizer.render(request, data: song, display: display)
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<10 { XCTAssertNotNil(rasterizer.render(request, data: song, display: display)) }
        let each = (CFAbsoluteTimeGetCurrent() - start) / 10
        XCTAssertLessThan(each, 0.05, "a tile with the gain and placeholder still renders far off any frame budget")
        // Reading the reference is cheap enough for the main thread on a whole song.
        let refStart = CFAbsoluteTimeGetCurrent()
        _ = WaveformDisplayGain.gain(for: song)
        XCTAssertLessThan(CFAbsoluteTimeGetCurrent() - refStart, 0.01)
    }
    #endif
}
