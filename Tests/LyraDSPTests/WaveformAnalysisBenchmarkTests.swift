#if canImport(AVFoundation)
import AVFoundation
#endif
import XCTest
import LyraCore
@testable import LyraDSP

/// Speed of the waveform analysis (waveform plan §3: a 4-minute song in under 1 second on an M1).
///
/// The budgets here are generous so a busy CI machine does not flake: the plan's 1 s applies when
/// `LYRA_STRICT_BENCHMARKS=1` is set (run it on an idle M1). Measured times are printed.
final class WaveformAnalysisBenchmarkTests: XCTestCase {
    private typealias S = WaveformTestSignals

    private var strict: Bool { ProcessInfo.processInfo.environment["LYRA_STRICT_BENCHMARKS"] == "1" }
    private var isCI: Bool { ProcessInfo.processInfo.environment["CI"] != nil }

    /// Seconds allowed for `strictBudget` of work: the plan's number when strict, 4x on a normal run, 8x on CI.
    private func budget(_ strictBudget: Double) -> Double { strict ? strictBudget : strictBudget * (isCI ? 8 : 4) }

    /// Kicks, hats, a pad and noise for 4 minutes. The steady parts are one second tiled (440 cycles per second
    /// repeat exactly), which keeps building the song far cheaper than measuring it.
    private static let songLock = NSLock()
    nonisolated(unsafe) private static var songs: [Double: [Float]] = [:]

    private func fourMinuteSong(rate: Double) -> [Float] {
        Self.songLock.lock()
        defer { Self.songLock.unlock() }
        if let cached = Self.songs[rate] { return cached }
        let oneSecond = S.sum(S.tone(440, seconds: 1, rate: rate, amplitude: 0.15), S.noise(seconds: 1, rate: rate, amplitude: 0.05))
        let n = Int(240 * rate)
        var steady = [Float](repeating: 0, count: n)
        for i in 0..<n { steady[i] = oneSecond[i % oneSecond.count] }
        var song = S.sum(S.kicks(seconds: 240, rate: rate), S.hats(seconds: 240, rate: rate))
        for i in 0..<min(n, song.count) { song[i] += steady[i] }
        Self.songs[rate] = song
        return song
    }

    private func seconds(_ block: () -> Void) -> Double {
        let start = ContinuousClock.now
        block()
        let d = ContinuousClock.now - start
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    func testAFourMinuteSongIsAnalysedInUnderASecond() {
        let rate = 48_000.0
        let song = fourMinuteSong(rate: rate)
        var result = WaveformData.empty
        let elapsed = seconds {
            result = song.withUnsafeBufferPointer { WaveformAnalyzer.analyze(mono: $0, sampleRate: rate) }
        }
        print("waveform analysis, 4 min mono @48 kHz: \(String(format: "%.3f", elapsed)) s (cores: \(ProcessInfo.processInfo.activeProcessorCount))")
        XCTAssertEqual(result.columnCount, 36_000)
        XCTAssertEqual(result.duration, 240, accuracy: 1e-6)
        XCTAssertLessThan(elapsed, budget(1.0), "4-minute analysis took \(elapsed) s")
    }

    func testAnInterleavedStereoFourMinuteSongIsAnalysedInUnderASecond() {
        let rate = 44_100.0
        let mono = fourMinuteSong(rate: rate)
        var stereo = [Float](repeating: 0, count: mono.count * 2)
        for i in 0..<mono.count { stereo[2 * i] = mono[i]; stereo[2 * i + 1] = mono[i] * 0.9 }
        var result = WaveformData.empty
        let elapsed = seconds {
            result = stereo.withUnsafeBufferPointer { WaveformAnalyzer.analyze(interleavedStereo: $0, sampleRate: rate) }
        }
        print("waveform analysis, 4 min stereo @44.1 kHz: \(String(format: "%.3f", elapsed)) s")
        XCTAssertEqual(result.columnCount, 36_000)
        XCTAssertLessThan(elapsed, budget(1.0))
    }

    func testAFourMinuteFileIsDecodedAndAnalysedWithinAFewSeconds() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-wfbench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rate = 44_100.0
        let song = fourMinuteSong(rate: rate)
        let url = dir.appendingPathComponent("four-minutes.wav")
        do {      // the file is finished (header written) when it goes out of scope
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 1 << 16
        var position = 0
        while position < song.count {
            let n = min(chunk, song.count - position)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(n))!
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n {
                buffer.floatChannelData![0][i] = song[position + i]
                buffer.floatChannelData![1][i] = song[position + i] * 0.8
            }
            try file.write(from: buffer)
            position += n
        }
        }

        let start = ContinuousClock.now
        let result = try await WaveformAnalyzer().analyze(fileURL: url, progress: { _ in })
        let d = ContinuousClock.now - start
        let elapsed = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        print("waveform analysis, 4 min WAV file (decode + analysis): \(String(format: "%.3f", elapsed)) s")
        XCTAssertEqual(result.columnCount, 36_000, accuracy: 1)
        XCTAssertLessThan(elapsed, budget(2.0))
    }

    func testTheRenderSideOfTheLiveLearnerIsJustACopyAndItsWorkerIsFast() {
        let rate = 48_000.0
        let song = fourMinuteSong(rate: rate)
        let capture = LiveWaveformCapture(sampleRate: rate, ringSeconds: 300, autoStart: false, pendingColumnLimit: 40_000)
        let callback = 512
        var worst = 0.0
        var total = 0.0
        var calls = 0
        var position = 0
        song.withUnsafeBufferPointer { p in
            while position + callback <= p.count {
                let t = seconds { capture.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: callback) }
                worst = max(worst, t)
                total += t
                calls += 1
                position += callback
            }
        }
        let average = total / Double(calls)
        let period = Double(callback) / rate       // 10.7 ms: all the render thread has per callback
        print("live waveform capture, render side: average \(String(format: "%.1f", average * 1e6)) us, worst \(String(format: "%.0f", worst * 1e6)) us per \(callback)-frame callback (budget \(String(format: "%.1f", period * 1e3)) ms)")
        XCTAssertLessThan(average, period * 0.02, "the render side must use about a percent of one callback")
        XCTAssertEqual(capture.droppedFrames, 0)
        // The background worker measures the whole 4 minutes far faster than they played.
        let measured = seconds { capture.flush() }
        print("live waveform capture, worker: 4 min of tap audio measured in \(String(format: "%.3f", measured)) s")
        XCTAssertLessThan(measured, budget(1.0))
        XCTAssertEqual(capture.drain().count, 36_000, accuracy: 4)
    }

    func testFeedingAndDrainingTheLearnerForTenMinutesDoesNotGrowTheProcess() {
        // A coarse guard against per-callback allocations that pile up.
        let capture = LiveWaveformCapture(sampleRate: 48_000, ringSeconds: 8)
        let block = [Float](repeating: 0.2, count: 512)
        let before = residentBytes()
        block.withUnsafeBufferPointer { p in
            for i in 0..<(48_000 * 600 / 512) {
                capture.process(left: p.baseAddress!, right: p.baseAddress!, frameCount: 512)
                if i % 64 == 0 { _ = capture.drain() }
            }
        }
        capture.flush()
        _ = capture.drain()
        let grown = residentBytes() - before
        XCTAssertLessThan(grown, 32 * 1024 * 1024, "grew by \(grown) bytes")
    }

    private func residentBytes() -> Int {
#if os(Windows)
        return lyraResidentBytes()
#else
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : 0
#endif
    }
}
