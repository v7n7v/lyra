#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Accelerate)
import Accelerate
#endif
import XCTest
import LyraCore
@testable import LyraDSP

/// Synthetic songs for the waveform tests: deterministic, band-limited, cheap to make.
enum WaveformTestSignals {
    /// A 55 Hz kick every `period` seconds (decaying sine), `amplitude` at its peak.
    static func kicks(seconds: Double, rate: Double, period: Double = 0.5, amplitude: Float = 0.9) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        let hit = Int(0.3 * rate)
        var start = 0.0
        while Int(start * rate) < n {
            let s0 = Int(start * rate)
            for i in 0..<min(hit, n - s0) {
                let t = Double(i) / rate
                out[s0 + i] += amplitude * Float(exp(-t / 0.08) * sin(2 * Double.pi * 55 * t))
            }
            start += period
        }
        return out
    }

    /// 9 kHz hat ticks (short decaying bursts) every `period` seconds, offset by half a period.
    static func hats(seconds: Double, rate: Double, period: Double = 0.25, amplitude: Float = 0.5) -> [Float] {
        let n = Int(seconds * rate)
        var out = [Float](repeating: 0, count: n)
        let hit = Int(0.06 * rate)
        var start = period / 2
        while Int(start * rate) < n {
            let s0 = Int(start * rate)
            for i in 0..<min(hit, n - s0) {
                let t = Double(i) / rate
                out[s0 + i] += amplitude * Float(exp(-t / 0.012) * sin(2 * Double.pi * 9000 * t))
            }
            start += period
        }
        return out
    }

    /// A steady sine.
    static func tone(_ frequency: Double, seconds: Double, rate: Double, amplitude: Float) -> [Float] {
        let n = Int(seconds * rate)
        return (0..<n).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
    }

    static func sum(_ parts: [Float]...) -> [Float] {
        let n = parts.map(\.count).max() ?? 0
        var out = [Float](repeating: 0, count: n)
        for p in parts { for i in 0..<p.count { out[i] += p[i] } }
        return out
    }

    /// Pseudo-random noise (a fixed LCG), `amplitude` peak.
    static func noise(seconds: Double, rate: Double, amplitude: Float) -> [Float] {
        var state: UInt32 = 0x1234_5678
        return (0..<Int(seconds * rate)).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return amplitude * (Float(state >> 8) / Float(1 << 24) * 2 - 1)
        }
    }

    /// Mean decoded RMS of `band` over the columns `range` of level 0.
    static func meanRMS(_ data: WaveformData, _ band: WaveformBand, columns range: Range<Int>) -> Float {
        var sum: Float = 0
        for i in range { sum += WaveformData.decode(data.levels[0].column(at: i).rms(band)) }
        return sum / Float(max(1, range.count))
    }

    static func analyze(_ mono: [Float], rate: Double, parallelism: Int = 4) -> WaveformData {
        mono.withUnsafeBufferPointer { WaveformAnalyzer.analyze(mono: $0, sampleRate: rate, parallelism: parallelism) }
    }
}

final class WaveformAnalyzerTests: XCTestCase {
    private typealias S = WaveformTestSignals

    // MARK: Bands

    func testKickLandsInTheLowBand() {
        let data = S.analyze(S.kicks(seconds: 8, rate: 48_000), rate: 48_000)
        let low = S.meanRMS(data, .low, columns: 150..<1000)
        XCTAssertGreaterThan(low, 0.05)
        XCTAssertGreaterThan(low, 10 * S.meanRMS(data, .mid, columns: 150..<1000), "a 55 Hz kick must not light the mids")
        XCTAssertGreaterThan(low, 10 * S.meanRMS(data, .high, columns: 150..<1000), "a 55 Hz kick must not light the highs")
    }

    func testHatsLandInTheHighBand() {
        let data = S.analyze(S.hats(seconds: 8, rate: 48_000), rate: 48_000)
        let high = S.meanRMS(data, .high, columns: 150..<1000)
        XCTAssertGreaterThan(high, 0.01)
        XCTAssertGreaterThan(high, 10 * S.meanRMS(data, .low, columns: 150..<1000))
        XCTAssertGreaterThan(high, 10 * S.meanRMS(data, .mid, columns: 150..<1000))
    }

    func testPadLandsInTheMidBand() {
        let data = S.analyze(S.tone(800, seconds: 6, rate: 48_000, amplitude: 0.4), rate: 48_000)
        let mid = S.meanRMS(data, .mid, columns: 100..<800)
        XCTAssertEqual(mid, Float(0.4 / 2.0.squareRoot()), accuracy: 0.03)
        XCTAssertGreaterThan(mid, 20 * S.meanRMS(data, .low, columns: 100..<800))
        XCTAssertGreaterThan(mid, 20 * S.meanRMS(data, .high, columns: 100..<800))
    }

    func testAMixKeepsEachInstrumentInItsOwnBand() {
        let rate = 48_000.0
        let mix = S.sum(S.kicks(seconds: 10, rate: rate), S.hats(seconds: 10, rate: rate),
                        S.tone(800, seconds: 10, rate: rate, amplitude: 0.2))
        let data = S.analyze(mix, rate: rate)
        // Just before the next kick the low band is quiet; on the kick it is loud.
        let onKick = data.levels[0].column(at: Int(4.0 * 150) + 3)       // 4.0 s is a kick onset
        let beforeKick = data.levels[0].column(at: Int(4.0 * 150) - 4)
        XCTAssertGreaterThan(WaveformData.decode(onKick.lowPeak), 0.4)
        XCTAssertGreaterThan(WaveformData.decode(onKick.lowPeak), 4 * WaveformData.decode(beforeKick.lowPeak))
        // The pad is there all the time in the mids; the hats show up in the highs at their ticks.
        XCTAssertGreaterThan(WaveformData.decode(beforeKick.midRMS), 0.1)
        let onHat = data.levels[0].column(at: Int(4.125 * 150) + 2)
        XCTAssertGreaterThan(WaveformData.decode(onHat.highPeak), 0.2)
    }

    func testBandLevelsAreAbsoluteNotNormalised() {
        let loud = S.analyze(S.tone(800, seconds: 3, rate: 48_000, amplitude: 0.8), rate: 48_000)
        let quiet = S.analyze(S.tone(800, seconds: 3, rate: 48_000, amplitude: 0.1), rate: 48_000)
        XCTAssertGreaterThan(S.meanRMS(loud, .full, columns: 50..<400), 6 * S.meanRMS(quiet, .full, columns: 50..<400))
    }

    // MARK: The crossovers are the isolator's

    func testCrossoverPointsAreAtTheIsolatorsFrequencies() {
        let rate = 48_000.0
        for (hz, lower, upper) in [(250.0, WaveformBand.low, WaveformBand.mid), (2500.0, WaveformBand.mid, WaveformBand.high)] {
            let data = S.analyze(S.tone(hz, seconds: 3, rate: rate, amplitude: 0.5), rate: rate)
            let a = S.meanRMS(data, lower, columns: 60..<400)
            let b = S.meanRMS(data, upper, columns: 60..<400)
            let expected = Float(0.5 / 2.0.squareRoot() * 0.5)     // LR4: -6 dB on each side of the crossover
            XCTAssertEqual(a, expected, accuracy: expected * 0.1, "\(hz) Hz, \(lower)")
            XCTAssertEqual(b, expected, accuracy: expected * 0.1, "\(hz) Hz, \(upper)")
        }
    }

    func testLowBandMatchesWhatTheIsolatorKeepsWithOnlyTheLowKnobUp() {
        let rate = 48_000.0
        let tone = S.tone(180, seconds: 2, rate: rate, amplitude: 0.5)
        let eq = IsolatorEQ(sampleRate: rate)
        var left = tone, right = tone
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                eq.processBuffer(left: l.baseAddress!, right: r.baseAddress!, frameCount: tone.count,
                                 lowGain: 1, midGain: 0, highGain: 0)
            }
        }
        var isolatorRMS: Float = 0
        left[24_000..<96_000].withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress!, 1, &isolatorRMS, 72_000) }
        let data = S.analyze(tone, rate: rate)
        let analysed = S.meanRMS(data, .low, columns: 40..<290)
        XCTAssertEqual(analysed, isolatorRMS, accuracy: isolatorRMS * 0.04)
    }

    func testIsolatorCrossoverSharesItsCoefficientsWithTheEQ() {
        // The analysis reads `IsolatorCrossover`, the same source the isolator filters are built from.
        let c = IsolatorCrossover(sampleRate: 48_000)
        let direct = LR4Section.butterworth(frequency: 250, highpass: false, sampleRate: 48_000)
        XCTAssertEqual(c.lowpass250, direct)
        XCTAssertEqual(IsolatorCrossover(sampleRate: 100).lowpass250,
                       LR4Section.butterworth(frequency: 250, highpass: false, sampleRate: IsolatorCrossover.minimumSampleRate))
    }

    // MARK: Shape of the result

    func testColumnCountAndDurationFollowTheSampleRate() {
        for rate in [48_000.0, 44_100, 32_000, 22_050, 16_000, 11_025] {
            let data = S.analyze(S.tone(440, seconds: 5, rate: rate, amplitude: 0.3), rate: rate)
            XCTAssertEqual(data.columnCount, 750, "\(rate)")
            XCTAssertEqual(data.duration, 5, accuracy: 1e-6)
            XCTAssertEqual(data.columnsPerSecond, 150)
            XCTAssertEqual(data.version, WaveformData.formatVersion)
        }
    }

    func testKicksSitAtTheSameTimeAtEverySampleRate() {
        for rate in [48_000.0, 44_100, 32_000, 22_050] {
            let data = S.analyze(S.kicks(seconds: 4, rate: rate), rate: rate)
            // Kick onsets are every 0.5 s: the loudest low peak in each half second is within 3 columns of it.
            for beat in 1..<7 {
                let start = beat * 75
                var best = start, bestValue: UInt8 = 0
                for i in (start - 5)..<(start + 40) where data.levels[0].column(at: i).lowPeak > bestValue {
                    bestValue = data.levels[0].column(at: i).lowPeak
                    best = i
                }
                XCTAssertEqual(best, start, accuracy: 6, "beat \(beat) at \(rate) Hz")
            }
        }
    }

    func testMipLevelsOfAnAnalysisAreConsistent() {
        let data = S.analyze(S.sum(S.kicks(seconds: 60, rate: 22_050), S.hats(seconds: 60, rate: 22_050)), rate: 22_050)
        XCTAssertEqual(data.columnCount, 9000)
        XCTAssertGreaterThan(data.levels.count, 3)
        XCTAssertLessThanOrEqual(data.levels.last!.columnCount, WaveformData.minimumMipColumns)
        for k in 1..<data.levels.count {
            XCTAssertEqual(data.levels[k].columnsPerSecond, data.levels[k - 1].columnsPerSecond / 2, accuracy: 1e-9)
            XCTAssertEqual(data.levels[k].columnCount, (data.levels[k - 1].columnCount + 1) / 2)
        }
        // Every mip peak is the larger of its two children, in every band.
        for i in stride(from: 0, to: data.levels[1].columnCount, by: 37) {
            let a = data.levels[0].column(at: 2 * i), b = data.levels[0].column(at: 2 * i + 1)
            let m = data.levels[1].column(at: i)
            XCTAssertEqual(m.lowPeak, max(a.lowPeak, b.lowPeak))
            XCTAssertEqual(m.highPeak, max(a.highPeak, b.highPeak))
            XCTAssertEqual(m.peak, max(a.peak, b.peak))
        }
        // The overview is the whole song, with the kick still visible.
        let overview = data.overview(pixels: 300)
        XCTAssertEqual(overview.count, 300)
        XCTAssertGreaterThan(overview.map(\.lowPeak).max() ?? 0, WaveformData.encode(0.5))
    }

    func testPeakIsNeverBelowRMSAndRMSNeverAbovePeakPerBand() {
        let data = S.analyze(S.sum(S.kicks(seconds: 6, rate: 48_000), S.noise(seconds: 6, rate: 48_000, amplitude: 0.2)), rate: 48_000)
        for i in 0..<data.columnCount {
            let c = data.levels[0].column(at: i)
            for band in WaveformBand.allCases {
                XCTAssertGreaterThanOrEqual(c.peak(band), c.rms(band), "column \(i) \(band)")
            }
        }
    }

    func testSilenceGivesSilentColumns() {
        let data = S.analyze([Float](repeating: 0, count: 48_000 * 2), rate: 48_000)
        XCTAssertEqual(data.columnCount, 300)
        XCTAssertTrue(data.levels[0].bytes.allSatisfy { $0 == 0 })
    }

    func testEmptyAndTinyInputs() {
        XCTAssertTrue(S.analyze([], rate: 48_000).isEmpty)
        XCTAssertTrue(S.analyze([0.5, 0.5], rate: 48_000).isEmpty)            // under a quarter column
        XCTAssertEqual(S.analyze([Float](repeating: 0.5, count: 100), rate: 48_000).columnCount, 1)
        XCTAssertEqual(S.analyze([Float](repeating: 0.5, count: 320), rate: 48_000).columnCount, 1)
        XCTAssertEqual(S.analyze([Float](repeating: 0.5, count: 321), rate: 48_000).columnCount, 1)
        XCTAssertEqual(S.analyze([Float](repeating: 0.5, count: 640 + 100), rate: 48_000).columnCount, 3)
    }

    func testNonFiniteSampleRatesAreRefused() {
        let tone = S.tone(440, seconds: 1, rate: 48_000, amplitude: 0.3)
        for rate in [0.0, -1, .nan, .infinity] {
            XCTAssertTrue(S.analyze(tone, rate: rate).isEmpty, "\(rate)")
        }
    }

    // MARK: Chunking

    func testParallelSegmentsMatchASinglePass() {
        let rate = 44_100.0
        let song = S.sum(S.kicks(seconds: 40, rate: rate), S.hats(seconds: 40, rate: rate),
                         S.noise(seconds: 40, rate: rate, amplitude: 0.1), S.tone(700, seconds: 40, rate: rate, amplitude: 0.1))
        let one = S.analyze(song, rate: rate, parallelism: 1)
        let many = S.analyze(song, rate: rate, parallelism: 8)
        XCTAssertEqual(one.columnCount, many.columnCount)
        var worst = 0
        for (a, b) in zip(one.levels[0].bytes, many.levels[0].bytes) { worst = max(worst, abs(Int(a) - Int(b))) }
        XCTAssertLessThanOrEqual(worst, 1, "the 0.3 s pre-roll must settle the filters")
    }

    func testInterleavedStereoIsMixedToMono() {
        let rate = 48_000.0
        let tone = S.tone(800, seconds: 3, rate: rate, amplitude: 0.6)
        func stereo(_ l: [Float], _ r: [Float]) -> [Float] {
            var out = [Float](repeating: 0, count: l.count * 2)
            for i in 0..<l.count { out[2 * i] = l[i]; out[2 * i + 1] = r[i] }
            return out
        }
        func analyse(_ samples: [Float]) -> WaveformData {
            samples.withUnsafeBufferPointer { WaveformAnalyzer.analyze(interleavedStereo: $0, sampleRate: rate, parallelism: 2) }
        }
        let both = S.meanRMS(analyse(stereo(tone, tone)), .mid, columns: 50..<400)
        let leftOnly = S.meanRMS(analyse(stereo(tone, [Float](repeating: 0, count: tone.count))), .mid, columns: 50..<400)
        XCTAssertEqual(both, Float(0.6 / 2.0.squareRoot()), accuracy: 0.03)
        XCTAssertEqual(leftOnly, both / 2, accuracy: both * 0.05)
        let opposite = S.meanRMS(analyse(stereo(tone, tone.map { -$0 })), .mid, columns: 50..<400)
        XCTAssertLessThan(opposite, 0.001, "out-of-phase material cancels in the mono mix, as it does in a mono speaker")
    }

    // MARK: Files

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    /// Writes a Float32 WAV (channels are given as arrays) and returns its URL.
    private func writeWAV(_ channels: [[Float]], rate: Double, in dir: URL, name: String = "song.wav") throws -> URL {
        let url = dir.appendingPathComponent(name)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels.count, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let frames = channels[0].count
        let chunk = 1 << 15
        let format = file.processingFormat
        var position = 0
        while position < frames {
            let n = min(chunk, frames - position)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            for (c, samples) in channels.enumerated() {
                for i in 0..<n { buffer.floatChannelData![c][i] = samples[position + i] }
            }
            try file.write(from: buffer)
            position += n
        }
        return url
    }

    private final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Double] = []
        func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
        var all: [Double] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testAFileAnalysisMatchesTheInMemoryAnalysisAcrossBlockBoundaries() async throws {
        let dir = try makeTempDirectory()
        let rate = 16_000.0
        let song = S.sum(S.kicks(seconds: 75, rate: rate), S.hats(seconds: 75, rate: rate),
                         S.tone(500, seconds: 75, rate: rate, amplitude: 0.1))
        let url = try writeWAV([song], rate: rate, in: dir)
        let log = ProgressLog()
        let fromFile = try await WaveformAnalyzer().analyze(fileURL: url) { log.add($0) }
        let inMemory = S.analyze(song, rate: rate, parallelism: 1)
        XCTAssertEqual(fromFile.duration, 75, accuracy: 0.001)
        XCTAssertEqual(fromFile.columnCount, inMemory.columnCount)
        var worst = 0
        for (a, b) in zip(fromFile.levels[0].bytes, inMemory.levels[0].bytes) { worst = max(worst, abs(Int(a) - Int(b))) }
        XCTAssertLessThanOrEqual(worst, 1, "block seams must be invisible")
        let progress = log.all
        XCTAssertFalse(progress.isEmpty)
        XCTAssertEqual(progress.last ?? 0, 1, accuracy: 1e-9)
        XCTAssertEqual(progress, progress.sorted(), "progress never goes backwards")
    }

    func testAStereoFileIsMixedToMono() async throws {
        let dir = try makeTempDirectory()
        let rate = 44_100.0
        let left = S.kicks(seconds: 30, rate: rate)
        let right = S.tone(800, seconds: 30, rate: rate, amplitude: 0.4)
        let url = try writeWAV([left, right], rate: rate, in: dir)
        let data = try await WaveformAnalyzer().analyze(fileURL: url, progress: { _ in })
        var interleaved = [Float](repeating: 0, count: left.count * 2)
        for i in 0..<left.count { interleaved[2 * i] = left[i]; interleaved[2 * i + 1] = right[i] }
        let reference = interleaved.withUnsafeBufferPointer {
            WaveformAnalyzer.analyze(interleavedStereo: $0, sampleRate: rate, parallelism: 1)
        }
        XCTAssertEqual(data.columnCount, reference.columnCount)
        var worst = 0
        for (a, b) in zip(data.levels[0].bytes, reference.levels[0].bytes) { worst = max(worst, abs(Int(a) - Int(b))) }
        XCTAssertLessThanOrEqual(worst, 1)
        XCTAssertGreaterThan(S.meanRMS(data, .low, columns: 100..<4000), 0.02)
        XCTAssertGreaterThan(S.meanRMS(data, .mid, columns: 100..<4000), 0.05)
    }

    func testUnreadableFilesThrowUnreadable() async throws {
        let dir = try makeTempDirectory()
        let missing = dir.appendingPathComponent("nope.wav")
        do {
            _ = try await WaveformAnalyzer().analyze(fileURL: missing, progress: { _ in })
            XCTFail("a missing file must throw")
        } catch {
            XCTAssertEqual(error as? WaveformAnalysisError, .unreadable)
        }
        let garbage = dir.appendingPathComponent("garbage.wav")
        try Data(repeating: 0x41, count: 4096).write(to: garbage)
        do {
            _ = try await WaveformAnalyzer().analyze(fileURL: garbage, progress: { _ in })
            XCTFail("garbage must throw")
        } catch {
            XCTAssertEqual(error as? WaveformAnalysisError, .unreadable)
        }
    }

    func testCancellingStopsTheAnalysis() async throws {
        let dir = try makeTempDirectory()
        let url = try writeWAV([S.tone(300, seconds: 40, rate: 16_000, amplitude: 0.3)], rate: 16_000, in: dir)
        let task = Task { () -> WaveformData in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await WaveformAnalyzer().analyze(fileURL: url, progress: { _ in })
        }
        do {
            _ = try await task.value
            XCTFail("a cancelled analysis must throw")
        } catch {
            XCTAssertEqual(error as? WaveformAnalysisError, .cancelled)
        }
    }

    // MARK: Cache use

    private final class SpyCache: WaveformCaching, @unchecked Sendable {
        static let maximumBytes: Int64 = 1
        private let lock = NSLock()
        private var storage: [WaveformCacheKey: WaveformData] = [:]
        private(set) var lookups = 0
        private(set) var stores = 0
        func waveform(for key: WaveformCacheKey) -> WaveformData? {
            lock.lock(); defer { lock.unlock() }
            lookups += 1
            return storage[key]
        }
        func store(_ waveform: WaveformData, for key: WaveformCacheKey) {
            lock.lock(); defer { lock.unlock() }
            stores += 1
            storage[key] = waveform
        }
        func trim(toBytes bytes: Int64) {}
    }

    func testAnalysisUsesTheCacheAndForceReplacesIt() async throws {
        let dir = try makeTempDirectory()
        let url = try writeWAV([S.tone(300, seconds: 8, rate: 16_000, amplitude: 0.3)], rate: 16_000, in: dir)
        let cache = SpyCache()
        let analyzer = WaveformAnalyzer()
        let first = try await analyzer.analyze(fileURL: url, cache: cache)
        XCTAssertEqual(cache.stores, 1)
        let second = try await analyzer.analyze(fileURL: url, cache: cache)
        XCTAssertEqual(cache.stores, 1, "the second load must come from the cache")
        XCTAssertEqual(first, second)
        _ = try await analyzer.analyze(fileURL: url, cache: cache, force: true)
        XCTAssertEqual(cache.stores, 2, "analyse again bypasses and replaces the cached copy")
    }

    func testCacheKeyFollowsTheFileContent() throws {
        let dir = try makeTempDirectory()
        let a = dir.appendingPathComponent("a.bin"), b = dir.appendingPathComponent("b.bin")
        try Data((0..<5000).map { UInt8($0 % 251) }).write(to: a)
        try Data((0..<5000).map { UInt8($0 % 251) }).write(to: b)
        let keyA = try XCTUnwrap(WaveformAnalyzer.cacheKey(for: a))
        let keyB = try XCTUnwrap(WaveformAnalyzer.cacheKey(for: b))
        XCTAssertEqual(keyA.contentHash, keyB.contentHash, "same bytes, same fingerprint")
        XCTAssertEqual(keyA.byteSize, 5000)
        XCTAssertEqual(keyA.formatVersion, WaveformData.formatVersion)
        XCTAssertEqual(keyA.contentHash.count, 64)
        try Data((0..<5000).map { UInt8(($0 + 1) % 251) }).write(to: b)
        XCTAssertNotEqual(try XCTUnwrap(WaveformAnalyzer.cacheKey(for: b)).contentHash, keyA.contentHash)
        XCTAssertNil(WaveformAnalyzer.cacheKey(for: dir.appendingPathComponent("missing.bin")))
    }
}
