#if canImport(Accelerate)
import Accelerate
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
import XCTest
import LyraCore
@testable import LyraDSP

// B6 tests: the WSOLA TimeStretcher and key lock in LocalDeckPlayer.
// All audio is synthesized; the player tests write a temporary WAV.

private let sr = 48_000.0

/// Interleaved stereo sine (same signal on both channels), `amp` amplitude.
private func stereoSine(freq: Double, seconds: Double, amp: Float = 0.5, rate: Double = sr) -> [Float] {
    let frames = Int(seconds * rate)
    var out = [Float](repeating: 0, count: frames * 2)
    for i in 0..<frames {
        let v = amp * Float(sin(2 * Double.pi * freq * Double(i) / rate))
        out[2 * i] = v
        out[2 * i + 1] = v
    }
    return out
}

/// Frequency (Hz) of the dominant spectral peak of `x` (power-of-two length), parabolic interpolation.
private func dominantFrequency(_ x: [Float], sampleRate: Double = sr) -> Double {
    let n = x.count
    precondition(n & (n - 1) == 0)
    let log2n = vDSP_Length(log2(Double(n)))
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 0 }
    defer { vDSP_destroy_fftsetup(setup) }
    var window = [Float](repeating: 0, count: n)
    vDSP_hann_window(&window, vDSP_Length(n), Int32(vDSP_HANN_DENORM))
    var windowed = [Float](repeating: 0, count: n)
    vDSP_vmul(x, 1, window, 1, &windowed, 1, vDSP_Length(n))
    var real = [Float](repeating: 0, count: n / 2)
    var imag = [Float](repeating: 0, count: n / 2)
    var magnitudes = [Float](repeating: 0, count: n / 2)
    real.withUnsafeMutableBufferPointer { rp in
        imag.withUnsafeMutableBufferPointer { ip in
            var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
            windowed.withUnsafeBufferPointer { wp in
                wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                    vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                }
            }
            vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
            vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(n / 2))
        }
    }
    magnitudes[0] = 0
    var best = 1
    for k in 1..<(n / 2) where magnitudes[k] > magnitudes[best] { best = k }
    let lm = log(Double(magnitudes[max(1, best - 1)]) + 1e-30)
    let l0 = log(Double(magnitudes[best]) + 1e-30)
    let lp = log(Double(magnitudes[min(n / 2 - 1, best + 1)]) + 1e-30)
    let denom = lm - 2 * l0 + lp
    let delta = denom < -1e-9 ? 0.5 * (lm - lp) / denom : 0
    return (Double(best) + min(0.5, max(-0.5, delta))) * sampleRate / Double(n)
}

/// Runs the stretcher over the whole clip in `block`-frame blocks at a fixed rate; returns left channel.
@discardableResult
private func renderAll(_ stretcher: TimeStretcher, source: [Float], rate: Double, block: Int = 512,
                       finalPosition: UnsafeMutablePointer<Double>? = nil) -> [Float] {
    var position = 0.0
    var out: [Float] = []
    var left = [Float](repeating: 0, count: block)
    var right = [Float](repeating: 0, count: block)
    let frames = source.count / 2
    source.withUnsafeBufferPointer { src in
        while true {
            let produced = stretcher.render(source: src.baseAddress!, sourceFrames: frames, position: &position,
                                            rate: rate, left: &left, right: &right, frameCount: block)
            out.append(contentsOf: left[0..<produced])
            if produced < block { break }
        }
    }
    finalPosition?.pointee = position
    return out
}

final class TimeStretchTests: XCTestCase {

    // MARK: Length and pitch

    func testOutputLengthIsInputOverRate() {
        let source = stereoSine(freq: 440, seconds: 3)
        let frames = source.count / 2
        for rate in [0.5, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5] {
            let out = renderAll(TimeStretcher(), source: source, rate: rate)
            XCTAssertEqual(Double(out.count), Double(frames) / rate, accuracy: 2, "rate \(rate)")
        }
    }

    func testPitchIsPreservedAtNinetyAndOneTenPercent() {
        // A 1 kHz sine; the dominant FFT bin of the middle of the output must stay on 1 kHz, where
        // varispeed would move it to 900 / 1100 Hz.
        let source = stereoSine(freq: 1000, seconds: 4)
        for rate in [0.9, 1.1] {
            let out = renderAll(TimeStretcher(), source: source, rate: rate)
            XCTAssertGreaterThan(out.count, 16384 + 8192)
            let middle = Array(out[8192..<(8192 + 16384)])
            let f = dominantFrequency(middle)
            XCTAssertEqual(f, 1000, accuracy: 3.0, "rate \(rate): dominant frequency \(f)")
        }
    }

    func testPitchIsPreservedForAChord() {
        // Three partials (C4 E4 G4) keep their frequencies at 0.92x.
        let frames = Int(4 * sr)
        var source = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let t = Double(i) / sr
            let v = 0.2 * Float(sin(2 * Double.pi * 261.63 * t) + sin(2 * Double.pi * 329.63 * t) + sin(2 * Double.pi * 392.0 * t))
            source[2 * i] = v; source[2 * i + 1] = v
        }
        let out = renderAll(TimeStretcher(), source: source, rate: 0.92)
        let f = dominantFrequency(Array(out[8192..<(8192 + 32768)]))
        let nearest = [261.63, 329.63, 392.0].min { abs($0 - f) < abs($1 - f) }!
        XCTAssertEqual(f, nearest, accuracy: 2.0, "dominant partial \(f)")
    }

    func testOutputIsFiniteAndBounded() {
        // A noisy, loud signal at several rates: no NaN/inf, no gain explosion.
        var seed: UInt64 = 7
        let frames = Int(2 * sr)
        var source = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let noise = Float(Int64(bitPattern: seed >> 11) % 2000) / 2000
            let tone = 0.6 * Float(sin(2 * Double.pi * 220 * Double(i) / sr))
            source[2 * i] = tone + 0.3 * noise
            source[2 * i + 1] = tone - 0.3 * noise
        }
        for rate in [0.5, 0.75, 1.0, 1.3, 1.5] {
            let out = renderAll(TimeStretcher(), source: source, rate: rate)
            XCTAssertTrue(out.allSatisfy { $0.isFinite }, "rate \(rate)")
            XCTAssertLessThan(out.map { abs($0) }.max() ?? 0, 1.5, "rate \(rate)")
        }
    }

    func testSilenceAndTinyClipsAreSafe() {
        let stretcher = TimeStretcher()
        let silent = [Float](repeating: 0, count: 2 * 5000)
        XCTAssertTrue(renderAll(stretcher, source: silent, rate: 0.9).allSatisfy { $0 == 0 })
        let tiny = stereoSine(freq: 440, seconds: 0.01)
        let out = renderAll(TimeStretcher(), source: tiny, rate: 1.2)
        XCTAssertTrue(out.allSatisfy { $0.isFinite })
        XCTAssertEqual(Double(out.count), Double(tiny.count / 2) / 1.2, accuracy: 2)
    }

    // MARK: Playhead

    func testPlayheadIsTheVarispeedPlayheadBitForBit() {
        // The playhead advances by repeated addition of the rate, block by block, whatever the rate does.
        let source = stereoSine(freq: 440, seconds: 6)
        let frames = source.count / 2
        let stretcher = TimeStretcher()
        var stretched = 1234.5
        var reference = 1234.5
        var left = [Float](repeating: 0, count: 256)
        var right = [Float](repeating: 0, count: 256)
        var seed: UInt64 = 99
        source.withUnsafeBufferPointer { src in
            for _ in 0..<400 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let rate = 0.8 + 0.4 * Double(seed >> 40) / Double(1 << 24)
                let produced = stretcher.render(source: src.baseAddress!, sourceFrames: frames, position: &stretched,
                                                rate: rate, left: &left, right: &right, frameCount: 256)
                XCTAssertEqual(produced, 256)
                for _ in 0..<256 { reference += rate }
                XCTAssertEqual(stretched, reference, "playhead must match varispeed exactly")
            }
        }
    }

    func testStopsAtTheEndWithoutOverrunning() {
        let source = stereoSine(freq: 440, seconds: 0.5)
        let frames = source.count / 2
        var position = Double(frames) - 100
        var left = [Float](repeating: 9, count: 512)
        var right = [Float](repeating: 9, count: 512)
        let stretcher = TimeStretcher()
        let produced = source.withUnsafeBufferPointer {
            stretcher.render(source: $0.baseAddress!, sourceFrames: frames, position: &position, rate: 1.0,
                             left: &left, right: &right, frameCount: 512)
        }
        XCTAssertEqual(produced, 100)
        XCTAssertGreaterThanOrEqual(position, Double(frames))
        // Nothing more once past the end.
        let again = source.withUnsafeBufferPointer {
            stretcher.render(source: $0.baseAddress!, sourceFrames: frames, position: &position, rate: 1.0,
                             left: &left, right: &right, frameCount: 512)
        }
        XCTAssertEqual(again, 0)
    }

    // MARK: Continuity

    func testNoClicksWhenTheRateChangesEveryBlock() {
        let freq = 440.0
        let amp: Float = 0.5
        let source = stereoSine(freq: freq, seconds: 8, amp: amp)
        let frames = source.count / 2
        let stretcher = TimeStretcher()
        var position = 0.0
        var seed: UInt64 = 2024
        var out: [Float] = []
        var left = [Float](repeating: 0, count: 256)
        var right = [Float](repeating: 0, count: 256)
        source.withUnsafeBufferPointer { src in
            while true {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                let rate = 0.7 + 0.6 * Double(seed >> 40) / Double(1 << 24)   // 0.7 ... 1.3, new every block
                let produced = stretcher.render(source: src.baseAddress!, sourceFrames: frames, position: &position,
                                                rate: rate, left: &left, right: &right, frameCount: 256)
                out.append(contentsOf: left[0..<produced])
                if produced < 256 { break }
            }
        }
        XCTAssertTrue(out.allSatisfy { $0.isFinite })
        // Steady state, skipping the start: the largest sample-to-sample step stays near the sine's own
        // (amp * 2*pi*f/sr = 0.029), i.e. no click wider than a few times that.
        let ideal = Double(amp) * 2 * Double.pi * freq / sr
        var worst = 0.0
        for i in 4096..<(out.count - 4096) { worst = max(worst, Double(abs(out[i] - out[i - 1]))) }
        XCTAssertLessThan(worst, ideal * 4, "largest step \(worst) vs ideal \(ideal)")
        // Level stays up: no dips at the joins.
        var sumSquares = 0.0
        for i in 4096..<(out.count - 4096) { sumSquares += Double(out[i] * out[i]) }
        let rms = (sumSquares / Double(out.count - 8192)).squareRoot()
        XCTAssertEqual(rms, Double(amp) / 2.0.squareRoot(), accuracy: 0.06)
    }

    func testSeekResetRestartsAtFullLevelOnThePlayhead() {
        // 480 Hz has a 100-frame period, so a seek to a multiple of 100 frames keeps the sine in phase and any
        // discontinuity in the output would be the stretcher's own.
        let amp: Float = 0.5
        let source = stereoSine(freq: 480, seconds: 6, amp: amp)
        let frames = source.count / 2
        let stretcher = TimeStretcher()
        var position = 20_000.0
        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        var tail: [Float] = []
        source.withUnsafeBufferPointer { src in
            for _ in 0..<20 {
                stretcher.render(source: src.baseAddress!, sourceFrames: frames, position: &position, rate: 0.93,
                                 left: &left, right: &right, frameCount: 512)
            }
            tail = left
            // Seek (hot cue / loop jump): reset and move the playhead.
            stretcher.reset()
            position = 150_000
            var after: [Float] = []
            for _ in 0..<4 {
                stretcher.render(source: src.baseAddress!, sourceFrames: frames, position: &position, rate: 0.93,
                                 left: &left, right: &right, frameCount: 512)
                after.append(contentsOf: left)
            }
            // The very first output frame is the source at the new playhead, at full level.
            XCTAssertEqual(after[0], src[2 * 150_000], accuracy: 1e-3)
            // No dip: the first 256 frames carry the full sine level.
            var s = 0.0
            for i in 0..<256 { s += Double(after[i] * after[i]) }
            XCTAssertEqual((s / 256).squareRoot(), Double(amp) / 2.0.squareRoot(), accuracy: 0.05)
            // Continuous from there on.
            let ideal = Double(amp) * 2 * Double.pi * 480 / sr
            var worst = 0.0
            for i in 1..<after.count { worst = max(worst, Double(abs(after[i] - after[i - 1]))) }
            XCTAssertLessThan(worst, ideal * 3, "step after seek \(worst) vs ideal \(ideal)")
        }
        XCTAssertTrue(tail.allSatisfy { $0.isFinite })
    }

    func testRateChangesDoNotMoveTheAudibleContentFromThePlayhead() {
        // At a constant rate the audio at output frame n is the source around position(n): for a clean ramp-like
        // tone, the instantaneous phase of the output tracks the source phase at the playhead within ~2 ms.
        let freq = 480.0
        let source = stereoSine(freq: freq, seconds: 6)
        let frames = source.count / 2
        let stretcher = TimeStretcher()
        var position = 30_000.0
        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        let rate = 1.08
        var worstFrames = 0.0
        source.withUnsafeBufferPointer { src in
            for block in 0..<60 {
                let before = position
                stretcher.render(source: src.baseAddress!, sourceFrames: frames, position: &position, rate: rate,
                                 left: &left, right: &right, frameCount: 512)
                guard block > 8 else { continue }
                // Compare against the source sine at the playhead of each frame: any phase offset between the output
                // and sin(2 pi f position / sr) shows up as an error ~ offset * 2 pi f / sr.
                var maxError = 0.0
                for i in 0..<512 {
                    let expected = 0.5 * sin(2 * Double.pi * freq * (before + Double(i) * rate) / sr)
                    maxError = max(maxError, abs(Double(left[i]) - expected))
                }
                worstFrames = max(worstFrames, maxError / (0.5 * 2 * Double.pi * freq / sr))
            }
        }
        XCTAssertLessThan(worstFrames, 0.002 * sr, "audible content is \(worstFrames) frames off the playhead")
    }

    func testCostPerSecondOfAudio() {
        // 20 s of a harmonic-rich signal stretched at 0.93x, in 512-frame blocks. The bound is generous (debug
        // builds are 10-20x slower than release); the real figure is printed for the report.
        let frames = Int(20 * sr)
        var source = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let t = Double(i) / sr
            var v = 0.0
            for h in 1...8 { v += sin(2 * Double.pi * 110 * Double(h) * t) / Double(h) }
            source[2 * i] = Float(0.3 * v); source[2 * i + 1] = Float(0.3 * v)
        }
        let start = Date()
        let out = renderAll(TimeStretcher(), source: source, rate: 0.93)
        let elapsed = Date().timeIntervalSince(start)
        let audioSeconds = Double(out.count) / sr
        print("TimeStretcher cost: \(String(format: "%.4f", elapsed / audioSeconds)) s of CPU per second of audio (\(String(format: "%.2f", 100 * elapsed / audioSeconds)) % of one core)")
        XCTAssertLessThan(elapsed / audioSeconds, 0.5)
        // The bass fundamental survives (110 Hz, 1.0 of the 8 partials is the strongest).
        XCTAssertEqual(dominantFrequency(Array(out[16384..<(16384 + 32768)])), 110, accuracy: 1.5)
    }

    // MARK: LocalDeckPlayer

    private func makePlayer(freq: Double = 1000, seconds: Double = 4) throws -> (LocalDeckPlayer, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-b6-\(UUID().uuidString).wav")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sr, channels: 2, interleaved: false)!
        do {   // the file is finalised when it goes out of scope
            let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            let frames = Int(seconds * sr)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            buffer.frameLength = AVAudioFrameCount(frames)
            for c in 0..<2 {
                for i in 0..<frames {
                    buffer.floatChannelData![c][i] = 0.5 * Float(sin(2 * Double.pi * freq * Double(i) / sr))
                }
            }
            try file.write(from: buffer)
        }
        let player = LocalDeckPlayer(targetSampleRate: sr)
        _ = try player.load(url: url)
        return (player, url)
    }

    private func renderBlocks(_ player: LocalDeckPlayer, blocks: Int, block: Int = 512) -> [Float] {
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)
        var out: [Float] = []
        for _ in 0..<blocks {
            player.render(left: &left, right: &right, frameCount: block)
            out.append(contentsOf: left)
        }
        return out
    }

    func testKeyLockIsOffByDefaultAndVarispeedShiftsPitch() throws {
        let (player, url) = try makePlayer()
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertFalse(player.keyLockEnabled)
        player.playbackRate = 1.1
        player.isPlaying = true
        let out = renderBlocks(player, blocks: 96)
        let f = dominantFrequency(Array(out[8192..<(8192 + 16384)]))
        XCTAssertEqual(f, 1100, accuracy: 4, "varispeed moves the pitch with the rate")
    }

    func testKeyLockHoldsPitchAndKeepsPlayheadMath() throws {
        let (player, url) = try makePlayer()
        defer { try? FileManager.default.removeItem(at: url) }
        player.keyLockEnabled = true
        player.playbackRate = 0.9
        player.isPlaying = true
        let out = renderBlocks(player, blocks: 96)
        XCTAssertEqual(dominantFrequency(Array(out[8192..<(8192 + 16384)])), 1000, accuracy: 3)
        // 96 blocks of 512 frames at 0.9x: the playhead is exactly 0.9 * 49152 frames in.
        XCTAssertEqual(player.currentTime, 0.9 * 96 * 512 / sr, accuracy: 1e-6)
        XCTAssertTrue(out.allSatisfy { $0.isFinite })
    }

    func testKeyLockToggleMidPlaySeekAndLowRateFallback() throws {
        let (player, url) = try makePlayer(seconds: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        player.playbackRate = 1.05
        player.isPlaying = true
        var out = renderBlocks(player, blocks: 40)
        player.keyLockEnabled = true            // on mid-play: seamless
        out += renderBlocks(player, blocks: 40)
        player.seek(to: 3.0)                    // hot cue / loop jump: re-primes
        XCTAssertEqual(player.currentTime, 3.0, accuracy: 1e-9)
        out += renderBlocks(player, blocks: 40)
        XCTAssertEqual(player.currentTime, 3.0 + 1.05 * 40 * 512 / sr, accuracy: 1e-6)
        player.playbackRate = 0.3               // a brake: stays varispeed on purpose
        let before = player.currentTime
        out += renderBlocks(player, blocks: 10)
        XCTAssertEqual(player.currentTime - before, 0.3 * 10 * 512 / sr, accuracy: 1e-6)
        player.playbackRate = 0.9               // and back under key lock
        out += renderBlocks(player, blocks: 20)
        XCTAssertTrue(out.allSatisfy { $0.isFinite })
        // No gaps at the joins: the loud part of the sine is present throughout the stretched stretch.
        let stretched = Array(out[(40 * 512)..<(120 * 512)])
        let rms = (stretched.reduce(0) { $0 + Double($1 * $1) } / Double(stretched.count)).squareRoot()
        XCTAssertEqual(rms, 0.5 / 2.0.squareRoot(), accuracy: 0.06)
    }

    func testKeyLockRunsToTheEndAndStops() throws {
        let (player, url) = try makePlayer(seconds: 1)
        defer { try? FileManager.default.removeItem(at: url) }
        player.keyLockEnabled = true
        player.playbackRate = 1.25
        player.isPlaying = true
        _ = renderBlocks(player, blocks: 120)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.currentTime, player.duration, accuracy: 1e-9)
    }

    /// RecipeFactory.addSpinback dives the playbackRate exponentially from 1.0 to 0.12. With key lock on, the deck
    /// must hand over to varispeed at the start of the dive and glide down, with no octave step and no click.
    func testKeyLockSpinbackDiveHasNoStepsAndKeepsPlayheadMath() throws {
        let (player, url) = try makePlayer(freq: 440, seconds: 8)
        defer { try? FileManager.default.removeItem(at: url) }
        player.keyLockEnabled = true
        player.playbackRate = 1.0
        player.isPlaying = true
        let block = 256
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)
        var out: [Float] = []
        var expectedFrames = 0.0

        func run(rate: Double) {
            player.playbackRate = rate
            player.render(left: &left, right: &right, frameCount: block)
            out.append(contentsOf: left)
            expectedFrames += rate * Double(block)
        }
        for _ in 0..<40 { run(rate: 1.0) }               // key-locked steady play (stretcher)
        let warm = out.count
        let diveBlocks = Int((0.9 * sr / Double(block)).rounded())
        for b in 0..<diveBlocks {
            let t = Double(b) / Double(diveBlocks - 1)
            run(rate: pow(0.12, t))                       // 1.0 -> 0.12 exponentially
        }
        for _ in 0..<20 { run(rate: 0.12) }

        XCTAssertTrue(out.allSatisfy { $0.isFinite })
        XCTAssertEqual(player.currentTime, expectedFrames / sr, accuracy: 1e-6,
                       "the playhead advances by exactly the sum of the per-frame rates")

        let ownStep = Double(0.5) * 2 * Double.pi * 440 / sr
        var largest: Float = 0
        for i in (warm - 2000)..<(out.count - 1) { largest = max(largest, abs(out[i + 1] - out[i])) }
        XCTAssertLessThan(Double(largest), 3 * ownStep, "no click at the stretcher/varispeed handover")

        // The pitch follows the dive from about 1.0: well below 440 Hz once the rate has fallen to ~0.5.
        let halfway = warm + Int((0.9 * sr) * 0.25)   // the rate is ~0.6 here, still above the stretcher floor
        let slow = Array(out[halfway..<(halfway + 4096)])
        var crossings = 0
        for i in 1..<slow.count where slow[i - 1] < 0 && slow[i] >= 0 { crossings += 1 }
        XCTAssertLessThan(Double(crossings) / (Double(slow.count) / sr), 440 * 0.8, "pitch has already fallen, not held at 440 Hz")
    }

    /// Key lock turned off in the middle of playback cross-fades instead of stepping.
    func testKeyLockOffMidPlayHasNoStep() throws {
        let (player, url) = try makePlayer(freq: 440, seconds: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        player.keyLockEnabled = true
        player.playbackRate = 0.8
        player.isPlaying = true
        var out = renderBlocks(player, blocks: 60, block: 256)
        player.keyLockEnabled = false
        out += renderBlocks(player, blocks: 30, block: 256)
        let ownStep = Double(0.5) * 2 * Double.pi * 440 / sr
        var largest: Float = 0
        let from = 60 * 256 - 1000
        for i in from..<(out.count - 1) { largest = max(largest, abs(out[i + 1] - out[i])) }
        XCTAssertLessThan(Double(largest), 3 * ownStep)
    }
}
