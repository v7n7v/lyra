import Synchronization
import XCTest
import LyraCore
@testable import LyraDSPCore

/// The tap's half of stream learning: the render thread only hands audio over, a background queue measures it.
final class LiveWaveformCaptureTests: XCTestCase {
    private typealias S = WaveformTestSignals

    /// Feeds `samples` (mono, copied to both channels) through the render-side entry point in callback-sized pieces.
    private static func feed(_ capture: LiveWaveformCapture, _ samples: [Float], callback: Int = 480) {
        var position = 0
        while position < samples.count {
            let n = min(callback, samples.count - position)
            samples.withUnsafeBufferPointer { p in
                capture.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: n)
            }
            position += n
        }
    }

    /// A capture whose worker only runs when the test says so.
    private func manual(ringSeconds: Double = 20, sampleRate: Double = 48_000, pendingLimit: Int = 100_000) -> LiveWaveformCapture {
        LiveWaveformCapture(sampleRate: sampleRate, ringSeconds: ringSeconds, autoStart: false, pendingColumnLimit: pendingLimit)
    }

    func testTheTapMeasuresTheSameWaveformTheFileAnalysisDoes() {
        let rate = 48_000.0
        let song = S.sum(S.kicks(seconds: 12, rate: rate), S.hats(seconds: 12, rate: rate), S.tone(700, seconds: 12, rate: rate, amplitude: 0.15))
        let capture = manual()
        Self.feed(capture, song)
        capture.flush()
        let live = capture.drain()
        let reference = S.analyze(song, rate: rate, parallelism: 1)
        XCTAssertEqual(live.count, reference.columnCount, accuracy: 1)
        var worst = 0
        for i in 0..<min(live.count, reference.columnCount) {
            let a = live[i].bytes, b = reference.levels[0].column(at: i).bytes
            for k in 0..<8 { worst = max(worst, abs(Int(a[k]) - Int(b[k]))) }
        }
        XCTAssertLessThanOrEqual(worst, 1, "live learning and file analysis must agree")
        XCTAssertEqual(capture.droppedColumns, 0)
        XCTAssertEqual(capture.droppedFrames, 0)
    }

    func testColumnsAreMadeAtOneHundredFiftyPerSecondWhateverTheCallbackSize() {
        for callback in [64, 480, 512, 1000, 4096, 9000] {
            let capture = manual()
            Self.feed(capture, S.tone(200, seconds: 10, rate: 48_000, amplitude: 0.4), callback: callback)
            capture.flush()
            XCTAssertEqual(capture.drain().count, 1500, "callback \(callback)")
        }
    }

    func testOtherSampleRatesKeepTheColumnRate() {
        for rate in [44_100.0, 32_000, 96_000] {
            let capture = manual(sampleRate: rate)
            Self.feed(capture, S.tone(200, seconds: 6, rate: rate, amplitude: 0.4))
            capture.flush()
            XCTAssertEqual(capture.drain().count, 900, accuracy: 1, "\(rate)")
        }
    }

    func testDrainHandsOverEachColumnOnceInOrder() {
        let capture = manual()
        // A DC ramp: its full-band RMS rises with time, so order is visible.
        let n = 48_000 * 8
        let ramp = (0..<n).map { 0.05 + 0.9 * Float($0) / Float(n) }
        Self.feed(capture, Array(ramp[0..<(n / 2)]))
        capture.flush()
        let first = capture.drain()
        XCTAssertEqual(first.count, 600)
        XCTAssertTrue(capture.drain().isEmpty)
        Self.feed(capture, Array(ramp[(n / 2)...]))
        capture.flush()
        let second = capture.drain()
        XCTAssertEqual(second.count, 600)
        let all = first + second
        for i in 1..<all.count { XCTAssertGreaterThanOrEqual(all[i].rms, all[i - 1].rms, "column \(i)") }
        XCTAssertGreaterThan(all.last!.rms, all.first!.rms)
    }

    func testDrainLimitLeavesTheRestForLater() {
        let capture = manual()
        Self.feed(capture, S.tone(200, seconds: 2, rate: 48_000, amplitude: 0.4))
        capture.flush()
        XCTAssertEqual(capture.drain(limit: 100).count, 100)
        XCTAssertEqual(capture.drain().count, 200)
        XCTAssertTrue(capture.drain(limit: 0).isEmpty)
    }

    func testNothingIsMeasuredOnTheRenderThread() {
        // `process` only hands audio over: until the worker runs there are no columns at all.
        let capture = manual()
        Self.feed(capture, S.tone(200, seconds: 3, rate: 48_000, amplitude: 0.4))
        XCTAssertTrue(capture.drain().isEmpty)
        capture.flush()
        XCTAssertEqual(capture.drain().count, 450)
    }

    func testResetStartsTheNextSongFromSilenceAndDropsWhatWasMeasuredBefore() {
        let capture = manual()
        Self.feed(capture, S.tone(200, seconds: 2, rate: 48_000, amplitude: 0.6))
        capture.flush()
        Self.feed(capture, S.tone(200, seconds: 1, rate: 48_000, amplitude: 0.6))   // audio still waiting in the ring
        capture.reset()
        XCTAssertTrue(capture.drain().isEmpty, "while a reset is pending nothing old is handed out")
        capture.flush()                                                              // the worker takes the reset
        XCTAssertTrue(capture.drain().isEmpty, "measured and waiting audio of the old song is gone")
        Self.feed(capture, [Float](repeating: 0, count: 24_000))
        capture.flush()
        let after = capture.drain()
        XCTAssertEqual(after.count, 75)
        XCTAssertTrue(after.allSatisfy { $0 == .silent }, "the old tone's filter tail must not leak into the new song")
        // A reset before anything was measured is harmless, and the column grid restarts at once.
        capture.reset()
        capture.flush()
        Self.feed(capture, S.tone(200, seconds: 1, rate: 48_000, amplitude: 0.6))
        capture.flush()
        XCTAssertEqual(capture.drain().count, 150)
    }

    func testAStalledWorkerDropsAudioInsteadOfBlockingTheRenderThread() {
        let capture = manual(ringSeconds: 1)                // 65,536 frames
        Self.feed(capture, S.tone(200, seconds: 4, rate: 48_000, amplitude: 0.4))
        XCTAssertEqual(capture.droppedFrames, 4 * 48_000 - 65_536)
        capture.flush()
        XCTAssertEqual(capture.drain().count, 204, accuracy: 1, "what fitted is measured")
        Self.feed(capture, S.tone(200, seconds: 1, rate: 48_000, amplitude: 0.4))     // the ring has room again
        capture.flush()
        XCTAssertEqual(capture.drain().count, 150, accuracy: 1)
    }

    func testTheMainThreadNotDrainingDropsTheOldestColumnsAndCountsThem() {
        let capture = manual(pendingLimit: 100)
        Self.feed(capture, S.tone(200, seconds: 4, rate: 48_000, amplitude: 0.4))
        capture.flush()
        XCTAssertEqual(capture.drain().count, 100)
        XCTAssertEqual(capture.droppedColumns, 500)
    }

    func testTheBackgroundWorkerRunsOnItsOwnWhileTheMainThreadDrains() {
        let capture = LiveWaveformCapture(sampleRate: 48_000, ringSeconds: 120)       // timer-driven
        let n = 48_000 * 20
        let ramp = (0..<n).map { 0.02 + 0.95 * Float($0) / Float(n) }
        _ = capture.drain()                                                           // wakes the worker
        let finished = Atomic<Bool>(false)
        let producer = Thread {
            // Real time would take 20 s: feed in 1 s steps spaced 20 ms apart, which is still far faster.
            for second in 0..<20 {
                LiveWaveformCaptureTests.feed(capture, Array(ramp[(second * 48_000)..<((second + 1) * 48_000)]))
                usleep(20_000)
            }
            finished.store(true, ordering: .releasing)
        }
        producer.start()
        var all: [WaveformColumn] = []
        let deadline = Date().addingTimeInterval(20)
        while !finished.load(ordering: .acquiring), Date() < deadline {
            all.append(contentsOf: capture.drain())
            usleep(2_000)
        }
        XCTAssertTrue(finished.load(ordering: .acquiring))
        // The timer gets the rest without any flush.
        let settle = Date().addingTimeInterval(5)
        while all.count < 20 * 150 - 1, Date() < settle {
            all.append(contentsOf: capture.drain())
            usleep(5_000)
        }
        XCTAssertEqual(all.count, 20 * 150, accuracy: 1)
        XCTAssertEqual(capture.droppedColumns, 0)
        XCTAssertEqual(capture.droppedFrames, 0)
        var ordered = true
        for i in 1..<all.count where all[i].rms < all[i - 1].rms { ordered = false }
        XCTAssertTrue(ordered)
    }

    func testEngineStopsWritingAtItsCapacityAndKeepsCounting() {
        let engine = WaveformColumnEngine(sampleRate: 48_000)
        let samples = S.tone(300, seconds: 1, rate: 48_000, amplitude: 0.5)
        var out = [UInt8](repeating: 0, count: 10 * 8)
        let written = samples.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { engine.process(s.baseAddress!, count: s.count, out: $0.baseAddress!, capacity: 10) }
        }
        XCTAssertEqual(written, 10)
        let next = samples.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { engine.process(s.baseAddress!, count: 320, out: $0.baseAddress!, capacity: 10) }
        }
        XCTAssertEqual(next, 1, "the column grid continues where the last call stopped")
    }

    func testTheSampleRingKeepsOrderAcrossTheWrapAndNeverOverwrites() {
        let ring = MonoSampleRing(minimumCapacity: 1024)
        XCTAssertEqual(ring.capacity, 1024)
        var out = [Float](repeating: 0, count: 1024)
        var produced: Float = 0       // samples accepted so far, numbered 0, 1, 2 ...
        var expected: Float = 0
        for round in 0..<60 {
            let chunk = (0..<(300 + round % 7)).map { Float($0) + produced }
            let written = chunk.withUnsafeBufferPointer { ring.write($0.baseAddress!, count: chunk.count) }
            produced += Float(written)
            let read = out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maximum: 250) }
            for i in 0..<read {
                XCTAssertEqual(out[i], expected)
                expected += 1
            }
        }
        XCTAssertGreaterThan(expected, 1024, "the indices wrapped past the capacity")
        ring.discardAll()
        XCTAssertEqual(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, maximum: 100) }, 0)
    }
}
