import XCTest
import LyraCore
@testable import LyraDSPCore

/// Old builds saved a stream's upsampled 360-slice summary as if it were measured (blocky, full scale, and it made the
/// song look learned). Reading a learned waveform removes those columns and keeps every measured one.
final class LegacyUpsampleRemovalTests: XCTestCase {
    private typealias S = WaveformTestSignals
    private typealias M = LearnedWaveformMigration

    /// 360 slices that rise and fall like a song, with a never-heard stretch in the middle.
    private static func slices() -> [WaveformSlice] {
        (0..<M.legacySliceCount).map { i in
            if (150..<170).contains(i) { return WaveformSlice(low: 0, mid: 0, high: 0, peak: 0) }
            let x = Float(i) / Float(M.legacySliceCount)
            let level = 0.35 + 0.6 * abs(sinf(x * 9))
            return WaveformSlice(low: level, mid: level * 0.8, high: level * 0.35, peak: min(1, level * 1.1))
        }
    }

    private static func measuredSong(seconds: Double) -> WaveformData {
        let rate = 48_000.0
        let song = S.sum(S.kicks(seconds: seconds, rate: rate), S.hats(seconds: seconds, rate: rate),
                         S.tone(700, seconds: seconds, rate: rate, amplitude: 0.15))
        return S.analyze(song, rate: rate, parallelism: 1)
    }

    func testAnUpsampledSummaryIsRemovedCompletely() {
        let upsampled = M.waveform(fromLegacySlices: Self.slices(), duration: 200)
        XCTAssertTrue(M.hasMeasuredColumns(upsampled))
        let cleaned = M.removingLegacyUpsample(from: upsampled)
        XCTAssertFalse(M.hasMeasuredColumns(cleaned), "nothing of the summary may remain")
        XCTAssertEqual(cleaned.columnCount, upsampled.columnCount, "the song keeps its length")
    }

    func testMeasuredMusicIsUntouched() {
        let measured = Self.measuredSong(seconds: 12)
        let cleaned = M.removingLegacyUpsample(from: measured)
        XCTAssertEqual(cleaned.levels[0].bytes, measured.levels[0].bytes)
    }

    func testAMixedWaveformKeepsOnlyTheMeasuredPart() {
        let measured = Self.measuredSong(seconds: 12)
        let count = measured.columnCount
        let legacy = M.waveform(fromLegacySlices: Self.slices(), duration: measured.duration)
        let stride = WaveformData.bytesPerColumn
        var bytes = measured.levels[0].bytes
        let summaryColumns = 600..<1200
        for c in summaryColumns {
            for k in 0..<stride { bytes[c * stride + k] = legacy.levels[0].bytes[c * stride + k] }
        }
        let mixed = WaveformData(duration: measured.duration, bytes: bytes)
        let cleaned = M.removingLegacyUpsample(from: mixed).levels[0].bytes
        for c in 0..<count {
            let got = Array(cleaned[(c * stride)..<((c + 1) * stride)])
            if summaryColumns.contains(c) {
                XCTAssertEqual(got, [UInt8](repeating: 0, count: stride), "column \(c) came from the summary")
            } else {
                XCTAssertEqual(got, Array(bytes[(c * stride)..<((c + 1) * stride)]), "column \(c) was measured")
            }
        }
    }

    func testAShortSummaryShapedRunIsKept() {
        let measured = Self.measuredSong(seconds: 6)
        let legacy = M.waveform(fromLegacySlices: Self.slices(), duration: measured.duration)
        let stride = WaveformData.bytesPerColumn
        var bytes = measured.levels[0].bytes
        let run = 300..<(300 + M.legacyRunMinimumColumns - 1)
        for c in run {
            for k in 0..<stride { bytes[c * stride + k] = legacy.levels[0].bytes[c * stride + k] }
        }
        let data = WaveformData(duration: measured.duration, bytes: bytes)
        XCTAssertEqual(M.removingLegacyUpsample(from: data).levels[0].bytes, bytes,
                       "a few summary-shaped columns can be real audio and stay")
    }

    func testTheLearnedStoreReadsWithoutTheSummary() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("legacy-removal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = LearnedWaveformStore(directory: directory)

        let measured = Self.measuredSong(seconds: 8)
        let legacy = M.waveform(fromLegacySlices: Self.slices(), duration: measured.duration)
        let stride = WaveformData.bytesPerColumn
        var bytes = measured.levels[0].bytes
        for c in 400..<measured.columnCount {
            for k in 0..<stride { bytes[c * stride + k] = legacy.levels[0].bytes[c * stride + k] }
        }
        XCTAssertTrue(store.store(WaveformData(duration: measured.duration, bytes: bytes), forTrackID: "mixed"))
        let read = try XCTUnwrap(store.waveform(forTrackID: "mixed"))
        XCTAssertEqual(Array(read.levels[0].bytes[0..<(400 * stride)]), Array(measured.levels[0].bytes[0..<(400 * stride)]))
        XCTAssertTrue(read.levels[0].bytes[(400 * stride)...].allSatisfy { $0 == 0 })

        XCTAssertTrue(store.store(legacy, forTrackID: "summary-only"))
        XCTAssertNil(store.waveform(forTrackID: "summary-only"), "a file holding only a summary reads as not learned")
    }
}
