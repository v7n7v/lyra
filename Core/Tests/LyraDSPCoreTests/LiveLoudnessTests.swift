import Synchronization
import XCTest
import LyraCore
@testable import LyraDSPCore

/// M6: the streaming loudness meter (`LiveLoudnessMeter`) against the offline `LoudnessMeter`, its gating,
/// reset behaviour and the first-play trim maths.
final class LiveLoudnessTests: XCTestCase {
    // MARK: - Helpers

    private final class Flags: @unchecked Sendable {
        let stop = Atomic<Bool>(false)
        let bad = Atomic<Int>(0)
    }

    private struct Signal {
        var left: [Float]
        var right: [Float]
        var interleaved: [Float] {
            var out = [Float](repeating: 0, count: left.count * 2)
            for i in left.indices { out[2 * i] = left[i]; out[2 * i + 1] = right[i] }
            return out
        }
    }

    /// Stereo signal built from sections: (seconds, amplitude, frequency). Amplitude 0 is silence.
    private func signal(rate: Double = 48_000, _ sections: [(seconds: Double, amp: Float, freq: Double)]) -> Signal {
        var left: [Float] = []
        for section in sections {
            let n = Int(section.seconds * rate)
            let base = left.count
            for i in 0..<n {
                left.append(section.amp == 0 ? 0 : section.amp * Float(sin(2 * Double.pi * section.freq * Double(base + i) / rate)))
            }
        }
        return Signal(left: left, right: left)
    }

    private func offline(_ s: Signal, rate: Double = 48_000) -> LoudnessInfo {
        LoudnessMeter.measure(interleaved: s.interleaved, frameCount: s.left.count, sampleRate: rate)
    }

    /// Feeds `s` through the meter in render-sized blocks.
    @discardableResult
    private func feed(_ meter: LiveLoudnessMeter, _ s: Signal, block: Int = 512) -> LiveLoudnessMeter.Snapshot? {
        var index = 0
        s.left.withUnsafeBufferPointer { l in
            s.right.withUnsafeBufferPointer { r in
                while index < l.count {
                    let n = min(block, l.count - index)
                    meter.process(left: l.baseAddress! + index, right: r.baseAddress! + index, frameCount: n)
                    index += n
                }
            }
        }
        return meter.snapshot
    }

    // MARK: - Against the offline meter

    func testSteadySignalMatchesTheOfflineMeterWithinHalfALU() throws {
        for (rate, amp) in [(48_000.0, Float(0.07)), (44_100.0, Float(0.2))] {
            let s = signal(rate: rate, [(20, amp, 1000)])
            let live = try XCTUnwrap(feed(LiveLoudnessMeter(sampleRate: rate), s), "rate \(rate)")
            let reference = offline(s, rate: rate)
            XCTAssertEqual(live.lufs, reference.integratedLUFS, accuracy: 0.5, "rate \(rate)")
            XCTAssertEqual(live.peakDBFS, reference.peakDBFS, accuracy: 0.05, "rate \(rate)")
        }
    }

    func testKnownReferenceLevel() throws {
        // L = R = -23 dBFS 1 kHz sine is -23.0 LUFS (EBU Tech 3341 case 1).
        let s = signal([(15, Float(pow(10.0, -23.0 / 20.0)), 1000)])
        let live = try XCTUnwrap(feed(LiveLoudnessMeter(), s))
        XCTAssertEqual(live.lufs, -23.0, accuracy: 0.3)
    }

    func testProgramWithQuietPassagesStillMatchesTheOfflineGating() throws {
        // Loud, a breakdown 20 dB down (below the relative gate), loud again: the gate must drop the breakdown.
        let s = signal([(8, 0.2, 440), (8, 0.02, 330), (8, 0.2, 550)])
        let live = try XCTUnwrap(feed(LiveLoudnessMeter(), s))
        XCTAssertEqual(live.lufs, offline(s).integratedLUFS, accuracy: 0.5)
        let loudOnly = signal([(16, 0.2, 440)])
        XCTAssertEqual(live.lufs, offline(loudOnly).integratedLUFS, accuracy: 0.6, "the quiet part is gated out")
    }

    func testBlockSizeDoesNotChangeTheResult() throws {
        let s = signal([(12, 0.1, 700)])
        let a = try XCTUnwrap(feed(LiveLoudnessMeter(), s, block: 64))
        let b = try XCTUnwrap(feed(LiveLoudnessMeter(), s, block: 4096))
        XCTAssertEqual(a.lufs, b.lufs, accuracy: 1e-9)
        XCTAssertEqual(a.seconds, b.seconds, accuracy: 1e-9)
    }

    func testStereoPowerSumsAndPeakIsPerChannelMaximum() throws {
        var s = signal([(10, 0.1, 1000)])
        s.right = s.left.map { $0 * 0.5 }
        let live = try XCTUnwrap(feed(LiveLoudnessMeter(), s))
        XCTAssertEqual(live.lufs, offline(s).integratedLUFS, accuracy: 0.5)
        XCTAssertEqual(live.peakDBFS, -20, accuracy: 0.1)
    }

    // MARK: - Gating and seconds

    func testSilenceAloneIsNoMeasurement() {
        let meter = LiveLoudnessMeter()
        XCTAssertNil(meter.snapshot)
        XCTAssertNil(feed(meter, signal([(10, 0, 0)])), "digital silence is below the absolute gate")
        let hiss = signal([(10, 0.00001, 1000)])   // about -100 dBFS
        XCTAssertNil(feed(meter, hiss))
    }

    func testSilenceDoesNotCountAsMeasuredSecondsOrMoveTheLoudness() throws {
        let s = signal([(6, 0, 0), (10, 0.1, 1000), (8, 0, 0)])   // a paused deck before and after the music
        let live = try XCTUnwrap(feed(LiveLoudnessMeter(), s))
        XCTAssertEqual(live.lufs, offline(signal([(10, 0.1, 1000)])).integratedLUFS, accuracy: 0.5)
        XCTAssertEqual(live.seconds, 10, accuracy: 0.8, "about the 10 s of music (the first block needs 400 ms)")
    }

    func testSecondsGrowWithAudibleMaterial() throws {
        let meter = LiveLoudnessMeter()
        let one = try XCTUnwrap(feed(meter, signal([(5, 0.1, 1000)])))
        let two = try XCTUnwrap(feed(meter, signal([(5, 0.1, 1000)])))
        XCTAssertEqual(one.seconds, 4.7, accuracy: 0.3)
        XCTAssertEqual(two.seconds, 9.7, accuracy: 0.3)
    }

    func testLongRunsStayBoundedAndStable() throws {
        // 5 minutes of audio in big blocks: no growth, no drift in the answer.
        let meter = LiveLoudnessMeter()
        let minute = signal([(60, 0.1, 1000)])
        var last: LiveLoudnessMeter.Snapshot?
        for _ in 0..<5 { last = feed(meter, minute, block: 4800) }
        let snap = try XCTUnwrap(last)
        XCTAssertEqual(snap.lufs, offline(signal([(20, 0.1, 1000)])).integratedLUFS, accuracy: 0.3)
        XCTAssertEqual(snap.seconds, 5 * 60, accuracy: 1)
    }

    // MARK: - Reset

    func testResetClearsTheMeasurementAndRestartsCleanly() throws {
        let meter = LiveLoudnessMeter()
        let loud = signal([(10, 0.3, 1000)])
        let before = try XCTUnwrap(feed(meter, loud))
        meter.reset()
        XCTAssertNil(meter.snapshot, "a reset is visible to readers immediately")
        let quiet = signal([(10, 0.03, 1000)])
        let after = try XCTUnwrap(feed(meter, quiet))
        XCTAssertEqual(after.lufs, offline(quiet).integratedLUFS, accuracy: 0.5, "nothing of the loud track remains")
        XCTAssertLessThan(after.lufs, before.lufs - 15)
        XCTAssertEqual(after.peakDBFS, offline(quiet).peakDBFS, accuracy: 0.05)
        XCTAssertEqual(after.seconds, 9.7, accuracy: 0.3)
    }

    func testReaderNeverSeesOldSignalAfterResetReturns() throws {
        let meter = LiveLoudnessMeter()
        let loud = signal([(3, 0.3, 1000)])
        let silence = signal([(1, 0, 0)])
        // Counts up. Odd: the loud signal is being fed. Even: reset() has returned and only silence is being fed.
        let phase = Atomic<Int>(0)
        let flags = Flags()
        let done = expectation(description: "reader finished")
        DispatchQueue.global().async {
            while !flags.stop.load(ordering: .acquiring) {
                let before = phase.load(ordering: .acquiring)
                guard before > 0, before % 2 == 0, meter.snapshot != nil else { continue }
                // This thread may be held up between the two reads for so long that the next loud part is on. What it
                // read then is no old signal, so only a phase that is still the same counts.
                if phase.load(ordering: .acquiring) == before { flags.bad.add(1, ordering: .relaxed) }
            }
            done.fulfill()
        }
        for round in 0..<20 {
            phase.store(2 * round + 1, ordering: .releasing)
            feed(meter, loud)
            meter.reset()
            phase.store(2 * round + 2, ordering: .releasing)
            feed(meter, silence, block: 64)
        }
        flags.stop.store(true, ordering: .releasing)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(flags.bad.load(ordering: .relaxed), 0)
    }

    func testBadInputIsHarmless() throws {
        let meter = LiveLoudnessMeter()
        var s = signal([(5, 0.1, 1000)])
        s.left[1000] = .nan
        s.right[2000] = .infinity
        let live = try XCTUnwrap(feed(meter, s))
        XCTAssertTrue(live.lufs.isFinite)
        XCTAssertTrue(live.peakDBFS.isFinite)
        let empty: [Float] = []
        empty.withUnsafeBufferPointer { p in meter.process(left: p.baseAddress ?? UnsafePointer(bitPattern: 1)!, right: p.baseAddress ?? UnsafePointer(bitPattern: 1)!, frameCount: 0) }
        XCTAssertNotNil(meter.snapshot)
    }

    func testConcurrentReadsWhileProcessingNeverSeeATornSnapshot() throws {
        let meter = LiveLoudnessMeter()
        let s = signal([(30, 0.1, 1000)])
        let expected = offline(signal([(30, 0.1, 1000)])).integratedLUFS
        let done = expectation(description: "reader finished")
        let flags = Flags()
        DispatchQueue.global().async {
            while !flags.stop.load(ordering: .acquiring) {
                if let snap = meter.snapshot, snap.seconds > 5, abs(snap.lufs - expected) > 1 {
                    flags.bad.add(1, ordering: .relaxed)
                }
            }
            done.fulfill()
        }
        feed(meter, s)
        flags.stop.store(true, ordering: .releasing)
        wait(for: [done], timeout: 5)
        XCTAssertEqual(flags.bad.load(ordering: .relaxed), 0)
    }

    // MARK: - First-play trim

    func testTargetTrimIsClampedToSixDecibels() {
        XCTAssertEqual(LiveLoudnessTrim.targetTrim(measuredLUFS: -14, targetLUFS: -10), 4, accuracy: 1e-9)
        XCTAssertEqual(LiveLoudnessTrim.targetTrim(measuredLUFS: -20, targetLUFS: -10), 6, accuracy: 1e-9)
        XCTAssertEqual(LiveLoudnessTrim.targetTrim(measuredLUFS: -3, targetLUFS: -10), -6, accuracy: 1e-9)
        XCTAssertEqual(LiveLoudnessTrim.targetTrim(measuredLUFS: .nan, targetLUFS: -10), 0)
    }

    func testTrimMovesAtMostHalfADecibelPerSecond() {
        XCTAssertEqual(LiveLoudnessTrim.nextTrim(current: 0, target: 6, dt: 0.5), 0.25, accuracy: 1e-9)
        XCTAssertEqual(LiveLoudnessTrim.nextTrim(current: 0, target: 6, dt: 1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(LiveLoudnessTrim.nextTrim(current: 0, target: 6, dt: 30), 0.5, accuracy: 1e-9, "a long gap never jumps")
        XCTAssertEqual(LiveLoudnessTrim.nextTrim(current: 0, target: -6, dt: 0.5), -0.25, accuracy: 1e-9)
        XCTAssertEqual(LiveLoudnessTrim.nextTrim(current: 5.9, target: 6, dt: 1), 6, accuracy: 1e-9, "never overshoots")
        XCTAssertEqual(LiveLoudnessTrim.nextTrim(current: 1, target: 1, dt: 1), 1)
        XCTAssertEqual(LiveLoudnessTrim.nextTrim(current: 0, target: 6, dt: -3), 0)
        // A 6 dB correction takes 12 s of ramp at the limit.
        var trim = 0.0
        var seconds = 0.0
        while trim < 6 - 1e-9 { trim = LiveLoudnessTrim.nextTrim(current: trim, target: 6, dt: 0.5); seconds += 0.5 }
        XCTAssertEqual(seconds, 12, accuracy: 0.5)
    }

    func testThresholdsMatchTheSpec() {
        XCTAssertEqual(LiveLoudnessTrim.startAfterSeconds, 15)
        XCTAssertEqual(LiveLoudnessTrim.recordAfterSeconds, 30)
        XCTAssertEqual(LiveLoudnessTrim.maxRateDBPerSecond, 0.5)
        XCTAssertEqual(LiveLoudnessTrim.limitDB, 6)
    }
}
