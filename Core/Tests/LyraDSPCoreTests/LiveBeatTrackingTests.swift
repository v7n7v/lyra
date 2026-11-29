import XCTest
@testable import LyraDSPCore
import LyraCore

/// WP4 tests: drift-compensated tap reading, live beat tracking, phase lock.
final class LiveBeatTrackingTests: XCTestCase {

    private let sampleRate = 48000.0

    // MARK: - Synthetic material

    /// Deterministic noise source for hats and noise tests.
    private struct LCG {
        var state: UInt64
        mutating func next() -> Float {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Float(Int64(bitPattern: state) >> 33) / Float(1 << 30)
        }
    }

    /// Kick on every beat plus off-beat and 16th hats, like a four-on-the-floor loop.
    /// Returns mono samples; beat k starts at `offsetSeconds + k * 60 / bpm`.
    private func makeBeatSignal(
        bpm: Double,
        seconds: Double,
        offsetSeconds: Double,
        withHats: Bool = true,
        seed: UInt64 = 7
    ) -> [Float] {
        let frames = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: frames)
        let beatFrames = 60 / bpm * sampleRate
        var rng = LCG(state: seed)
        var k = 0
        while true {
            let start = Int((offsetSeconds * sampleRate + Double(k) * beatFrames).rounded())
            if start >= frames { break }
            // Kick: pitch-dropping sine with a decaying envelope.
            let kickLength = Int(0.18 * sampleRate)
            for j in 0..<Swift.min(kickLength, frames - start) {
                let t = Double(j) / sampleRate
                let phase = 2 * Double.pi * (45 * t + 120 * 0.025 * (1 - exp(-t / 0.025)))
                let env = exp(-t / 0.09)
                out[start + j] += Float(0.8 * env * sin(phase))
            }
            if withHats {
                // Off-beat open hat (half a beat later) and softer 16ths.
                for (fraction, amp, length) in [(0.5, Float(0.22), 0.03), (0.25, Float(0.08), 0.012), (0.75, Float(0.08), 0.012)] {
                    let hatStart = Int((offsetSeconds * sampleRate + (Double(k) + fraction) * beatFrames).rounded())
                    let hatLength = Int(length * sampleRate)
                    var previous: Float = 0
                    for j in 0..<hatLength where hatStart + j < frames && hatStart >= 0 {
                        let n = rng.next()
                        let highpassed = n - previous
                        previous = n
                        out[hatStart + j] += amp * highpassed * Float(exp(-Double(j) / (0.35 * Double(hatLength))))
                    }
                }
            }
            k += 1
        }
        return out
    }

    /// Kick on beats 1 and 3, snare on 2 and 4 (noise burst plus a 190 Hz body), 8th-note hats.
    private func makeBackbeatSignal(bpm: Double, seconds: Double, offsetSeconds: Double) -> [Float] {
        let frames = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: frames)
        let beatFrames = 60 / bpm * sampleRate
        var rng = LCG(state: 11)
        var k = 0
        while true {
            let start = Int((offsetSeconds * sampleRate + Double(k) * beatFrames).rounded())
            if start >= frames { break }
            if k % 2 == 0 {
                for j in 0..<Swift.min(Int(0.18 * sampleRate), frames - start) {
                    let t = Double(j) / sampleRate
                    let phase = 2 * Double.pi * (45 * t + 120 * 0.025 * (1 - exp(-t / 0.025)))
                    out[start + j] += Float(0.8 * exp(-t / 0.09) * sin(phase))
                }
            } else {
                for j in 0..<Swift.min(Int(0.14 * sampleRate), frames - start) {
                    let t = Double(j) / sampleRate
                    out[start + j] += Float(exp(-t / 0.05)) * (0.35 * rng.next() + 0.3 * Float(sin(2 * Double.pi * 190 * t)))
                }
            }
            for fraction in [0.0, 0.5] {
                let hatStart = Int((offsetSeconds * sampleRate + (Double(k) + fraction) * beatFrames).rounded())
                var previous: Float = 0
                for j in 0..<Int(0.015 * sampleRate) where hatStart + j < frames {
                    let n = rng.next()
                    out[hatStart + j] += 0.1 * (n - previous) * Float(exp(-Double(j) / 150))
                    previous = n
                }
            }
            k += 1
        }
        return out
    }

    private func feed(_ tracker: LiveBeatTracker, _ mono: [Float], from: Int = 0, to: Int? = nil, chunk: Int = 512) {
        let end = to ?? mono.count
        mono.withUnsafeBufferPointer { buffer in
            var position = from
            while position < end {
                let n = Swift.min(chunk, end - position)
                let p = buffer.baseAddress! + position
                tracker.process(left: p, right: p, frameCount: n)
                position += n
            }
        }
    }

    /// Phase error in milliseconds between an estimate and the synthetic truth.
    private func phaseErrorMs(_ estimate: LiveBeatEstimate, bpm: Double, offsetSeconds: Double, atFrame frame: UInt64) -> Double {
        let beatFrames = 60 / bpm * sampleRate
        let truth = ((Double(frame) - offsetSeconds * sampleRate) / beatFrames).truncatingRemainder(dividingBy: 1)
        let truthPhase = truth < 0 ? truth + 1 : truth
        var delta = estimate.beatPhase(atFrame: frame, sampleRate: sampleRate) - truthPhase
        delta -= delta.rounded()
        return delta * beatFrames / sampleRate * 1000
    }

    // MARK: - LiveBeatTracker

    func testTrackerLocksTo126BPMWithin12Seconds() throws {
        let bpm = 126.0, offset = 0.337
        let signal = makeBeatSignal(bpm: bpm, seconds: 12, offsetSeconds: offset)
        let tracker = LiveBeatTracker(startTimer: false)
        var estimate: LiveBeatEstimate?
        let step = Int(0.25 * sampleRate)
        var position = 0
        while position < signal.count {
            let end = Swift.min(position + step, signal.count)
            feed(tracker, signal, from: position, to: end)
            estimate = tracker.analyzeNow() ?? estimate
            position = end
        }
        let final = try XCTUnwrap(tracker.analyzeNow())
        XCTAssertEqual(final.bpm, bpm, accuracy: 0.5, "BPM \(final.bpm)")
        let errorMs = phaseErrorMs(final, bpm: bpm, offsetSeconds: offset, atFrame: final.beatPhaseAtFrame.frame)
        XCTAssertLessThan(abs(errorMs), 15, "phase error \(errorMs) ms")
        XCTAssertGreaterThan(final.confidence, 0.6, "confidence \(final.confidence)")
        // The extrapolated phase must stay right a second later.
        let later = final.beatPhaseAtFrame.frame + 48000
        let laterError = phaseErrorMs(final, bpm: bpm, offsetSeconds: offset, atFrame: later)
        XCTAssertLessThan(abs(laterError), 15, "extrapolated phase error \(laterError) ms")
        _ = estimate
    }

    func testTrackerAcrossTemposAndOffsets() throws {
        for (bpm, offset) in [(90.0, 0.11), (100.0, 0.5), (118.0, 0.05), (128.0, 0.29), (135.0, 0.41), (150.0, 0.2), (174.0, 0.07)] {
            let signal = makeBeatSignal(bpm: bpm, seconds: 12, offsetSeconds: offset)
            let tracker = LiveBeatTracker(startTimer: false)
            feed(tracker, signal)
            let estimate = try XCTUnwrap(tracker.analyzeNow(), "no estimate at \(bpm)")
            XCTAssertEqual(estimate.bpm, bpm, accuracy: 0.5, "BPM at \(bpm): \(estimate.bpm)")
            let errorMs = phaseErrorMs(estimate, bpm: bpm, offsetSeconds: offset, atFrame: estimate.beatPhaseAtFrame.frame)
            XCTAssertLessThan(abs(errorMs), 15, "phase error at \(bpm) BPM: \(errorMs) ms")
        }
    }

    func testTrackerKickOnlyMaterial() throws {
        let bpm = 124.0, offset = 0.2
        let signal = makeBeatSignal(bpm: bpm, seconds: 12, offsetSeconds: offset, withHats: false)
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, signal)
        let estimate = try XCTUnwrap(tracker.analyzeNow())
        XCTAssertEqual(estimate.bpm, bpm, accuracy: 0.5)
        let errorMs = phaseErrorMs(estimate, bpm: bpm, offsetSeconds: offset, atFrame: estimate.beatPhaseAtFrame.frame)
        XCTAssertLessThan(abs(errorMs), 15, "phase error \(errorMs) ms")
    }

    func testTrackerFollowsPhaseAsAudioContinues() throws {
        let bpm = 126.0, offset = 0.13
        let signal = makeBeatSignal(bpm: bpm, seconds: 24, offsetSeconds: offset)
        let tracker = LiveBeatTracker(startTimer: false)
        let step = Int(0.25 * sampleRate)
        var position = 0
        var worst = 0.0
        while position < signal.count {
            let end = Swift.min(position + step, signal.count)
            feed(tracker, signal, from: position, to: end)
            if let estimate = tracker.analyzeNow(), end >= 12 * 48000 {
                let errorMs = phaseErrorMs(estimate, bpm: bpm, offsetSeconds: offset, atFrame: estimate.beatPhaseAtFrame.frame)
                worst = Swift.max(worst, abs(errorMs))
                XCTAssertEqual(estimate.bpm, bpm, accuracy: 0.5)
            }
            position = end
        }
        XCTAssertLessThan(worst, 15, "worst phase error after 12 s: \(worst) ms")
    }

    func testTrackerReportsNothingForSilence() {
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, [Float](repeating: 0, count: 12 * 48000))
        XCTAssertNil(tracker.analyzeNow())
        XCTAssertNil(tracker.estimate)
    }

    func testTrackerLowConfidenceOnNoise() {
        var rng = LCG(state: 99)
        let noise = (0..<(12 * 48000)).map { _ in 0.3 * rng.next() }
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, noise)
        let estimate = tracker.analyzeNow()
        if let estimate {
            XCTAssertLessThan(estimate.confidence, 0.35, "noise reported confidence \(estimate.confidence)")
        }
    }

    func testTrackerNeedsAFewSecondsBeforeReporting() {
        let signal = makeBeatSignal(bpm: 126, seconds: 2, offsetSeconds: 0.1)
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, signal)
        XCTAssertNil(tracker.analyzeNow())
    }

    func testTrackerResetClearsEstimate() throws {
        let signal = makeBeatSignal(bpm: 126, seconds: 12, offsetSeconds: 0.1)
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, signal)
        XCTAssertNotNil(tracker.analyzeNow())
        tracker.reset()
        XCTAssertNil(tracker.estimate)
        XCTAssertGreaterThan(tracker.currentFrame, 0, "the frame clock keeps running across a reset")
    }

    func testTrackerBackgroundTimerPublishesEstimate() throws {
        let signal = makeBeatSignal(bpm: 126, seconds: 12, offsetSeconds: 0.25)
        let tracker = LiveBeatTracker()   // real 4 Hz timer
        feed(tracker, signal)
        let deadline = Date().addingTimeInterval(3)
        var estimate: LiveBeatEstimate?
        while estimate == nil, Date() < deadline {
            estimate = tracker.estimate
            if estimate == nil { Thread.sleep(forTimeInterval: 0.05) }
        }
        let published = try XCTUnwrap(estimate, "timer never published")
        XCTAssertEqual(published.bpm, 126, accuracy: 0.5)
    }

    func testEstimateExtrapolatesPhaseAcrossFrames() {
        let estimate = LiveBeatEstimate(bpm: 120, frame: 100_000, beatIndexFraction: 0.25, confidence: 1)
        // 120 BPM at 48 kHz = 24000 frames per beat.
        XCTAssertEqual(estimate.beatPhase(atFrame: 100_000), 0.25, accuracy: 1e-9)
        XCTAssertEqual(estimate.beatPhase(atFrame: 106_000), 0.5, accuracy: 1e-9)
        XCTAssertEqual(estimate.beatPhase(atFrame: 124_000), 0.25, accuracy: 1e-9)
        XCTAssertEqual(estimate.beatPhase(atFrame: 94_000), 0.0, accuracy: 1e-9)
        XCTAssertEqual(estimate.framesToNextBeat(fromFrame: 100_000), 18_000, accuracy: 1e-6)
    }

    func testEngineExposesLiveEstimateAPI() {
        let engine = DualDeckAudioEngine()
        XCTAssertNil(engine.liveBeatEstimate(for: .a))
        XCTAssertNil(engine.liveBeatEstimate(for: .b))
        XCTAssertEqual(engine.liveFrameCounter(for: .a), 0)
        XCTAssertEqual(engine.tapStreamStats(for: .a).resyncCount, 0)
    }

    // MARK: - DriftCompensatedReader

    /// Event-driven simulation of a producer whose clock runs `drift` fast
    /// against a consumer reading `block` frames per callback. The producer
    /// writes a continuous sine, so any glitch shows up as a sample jump.
    private struct ReaderRun {
        var fills: [Int] = []
        var ratios: [Double] = []
        var maxStep: Float = 0
        var maxStepIndex = 0
        var output: [Float] = []
    }

    private func simulateReader(
        drift: Double,
        seconds: Double,
        producerChunk: Int = 480,
        block: Int = 512,
        sineHz: Double = 1000,
        prefill: Int = 480,
        reader: DriftCompensatedReader,
        ring: SPSCRingBuffer,
        keepOutput: Bool = false,
        producerGate: ((Double) -> Bool)? = nil
    ) -> ReaderRun {
        var run = ReaderRun()
        var producedFrames = 0
        func produce(_ count: Int) {
            var chunk = [Float](repeating: 0, count: count * 2)
            for i in 0..<count {
                let v = Float(0.5 * sin(2 * Double.pi * sineHz * Double(producedFrames + i) / sampleRate))
                chunk[i * 2] = v; chunk[i * 2 + 1] = v
            }
            producedFrames += count
            chunk.withUnsafeBufferPointer { _ = ring.writeInterleaved($0.baseAddress!, frameCount: count) }
        }
        produce(prefill)

        let producerRate = sampleRate * (1 + drift)
        var nextProducer = Double(producerChunk) / producerRate
        var nextConsumer = Double(block) / sampleRate
        let end = seconds
        var left = [Float](repeating: 0, count: block)
        var right = [Float](repeating: 0, count: block)
        var previous: Float?
        var sampleIndex = 0
        while Swift.min(nextProducer, nextConsumer) < end {
            if nextProducer <= nextConsumer {
                if producerGate?(nextProducer) ?? true { produce(producerChunk) }
                nextProducer += Double(producerChunk) / producerRate
            } else {
                // "Fill" is the backlog the reader sees at the start of each callback.
                run.fills.append(reader.backlogFrames(in: ring))
                reader.read(ring: ring, left: &left, right: &right, frameCount: block)
                run.ratios.append(reader.stats.ratio)
                for i in 0..<block {
                    if let previous {
                        let step = abs(left[i] - previous)
                        if step > run.maxStep { run.maxStep = step; run.maxStepIndex = sampleIndex }
                    }
                    previous = left[i]
                    sampleIndex += 1
                }
                if keepOutput { run.output.append(contentsOf: left) }
                nextConsumer += Double(block) / sampleRate
            }
        }
        return run
    }

    func testReaderAbsorbsProducerRunning0Point2PercentFastFor60Seconds() {
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader()
        let run = simulateReader(drift: 0.002, seconds: 60, producerChunk: 240, prefill: 480, reader: reader, ring: ring)
        let stats = reader.stats
        XCTAssertEqual(stats.resyncCount, 0, "no discards")
        XCTAssertEqual(stats.discardedFrames, 0)
        XCTAssertEqual(stats.underrunCount, 0)
        let lo = run.fills.min() ?? 0, hi = run.fills.max() ?? 0
        XCTAssertGreaterThanOrEqual(lo, 960 - 240, "fill dipped to \(lo)")
        XCTAssertLessThanOrEqual(hi, 960 + 240, "fill rose to \(hi)")
        // A 1 kHz, 0.5 amplitude sine steps at most 0.0654 per sample (x1.005 for the rate trim).
        XCTAssertLessThan(run.maxStep, 0.0654 * 1.006, "max sample step \(run.maxStep) at output sample \(run.maxStepIndex)")
        let settled = run.ratios.suffix(2000)   // last ~21 s
        let meanRatio = settled.reduce(0, +) / Double(settled.count)
        XCTAssertEqual(meanRatio, 1.002, accuracy: 0.0002, "mean ratio over the last 20 s \(meanRatio)")
        XCTAssertLessThanOrEqual(run.ratios.max() ?? 0, 1.005 + 1e-12)
    }

    func testReaderAbsorbsProducerRunning0Point2PercentSlow() {
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader()
        let run = simulateReader(drift: -0.002, seconds: 60, producerChunk: 240, prefill: 480, reader: reader, ring: ring)
        let stats = reader.stats
        XCTAssertEqual(stats.resyncCount, 0)
        XCTAssertEqual(stats.underrunCount, 0, "must slow down instead of starving")
        XCTAssertGreaterThanOrEqual(run.fills.min() ?? 0, 960 - 240)
        XCTAssertLessThanOrEqual(run.fills.max() ?? 0, 960 + 240)
        XCTAssertLessThan(run.maxStep, 0.0654 * 1.006)
    }

    func testReaderWithLargeProducerChunksKeepsMeanFillAndNeverDiscards() {
        // Producer chunks as big as the callback (480/512 frames) make the *measured* backlog saw-tooth by a
        // full chunk, which is inherent in chunked delivery: the band is wider than +-240 but the mean must
        // still sit on the 960-frame target and nothing may be discarded or skipped.
        for chunk in [480, 512] {
            let ring = SPSCRingBuffer(capacityFrames: 96_000)
            let reader = DriftCompensatedReader()
            let run = simulateReader(drift: 0.002, seconds: 60, producerChunk: chunk, prefill: 960 - chunk, reader: reader, ring: ring)
            let steady = run.fills.dropFirst(2000)
            let mean = Double(steady.reduce(0, +)) / Double(steady.count)
            XCTAssertEqual(mean, 960, accuracy: 80, "chunk \(chunk): mean fill \(mean)")
            XCTAssertGreaterThanOrEqual(steady.min() ?? 0, 960 - chunk, "chunk \(chunk)")
            XCTAssertLessThanOrEqual(steady.max() ?? 0, 960 + chunk, "chunk \(chunk)")
            XCTAssertEqual(reader.stats.resyncCount, 0)
            XCTAssertEqual(reader.stats.underrunCount, 0)
            XCTAssertLessThan(run.maxStep, 0.0654 * 1.006, "chunk \(chunk)")
        }
    }

    func testReaderIsBitExactAtUnityRatio() {
        // With the correction disabled the cubic kernel sits on the sample grid, so the output must be
        // the input delayed by a whole number of frames, exactly.
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader(maxRatioDeviation: 0)
        let run = simulateReader(drift: 0, seconds: 2, reader: reader, ring: ring, keepOutput: true)
        XCTAssertEqual(reader.stats.ratio, 1.0)
        let base = run.output.count - 48_000
        var bestDelay = 0
        var bestError = Float.infinity
        for delay in 0..<4000 {
            var e: Float = 0
            for i in 0..<64 {
                let expect = Float(0.5 * sin(2 * Double.pi * 1000 * Double(base + i - delay) / sampleRate))
                e += abs(run.output[base + i] - expect)
            }
            if e < bestError { bestError = e; bestDelay = delay }
        }
        var maxDeviation: Float = 0
        for offset in 0..<48_000 {
            let idx = base + offset
            let expect = Float(0.5 * sin(2 * Double.pi * 1000 * Double(idx - bestDelay) / sampleRate))
            maxDeviation = Swift.max(maxDeviation, abs(run.output[idx] - expect))
        }
        XCTAssertLessThan(maxDeviation, 1e-5, "max deviation from the delayed input \(maxDeviation) (delay \(bestDelay))")
    }

    func testReaderWithoutDriftHoldsPitchAndLatencySteady() {
        // At 0 ppm the controller only trims out its own start-up offset: pitch stays within 0.5 %.
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader()
        let run = simulateReader(drift: 0, seconds: 30, producerChunk: 240, prefill: 480, reader: reader, ring: ring)
        XCTAssertEqual(reader.stats.resyncCount, 0)
        XCTAssertEqual(reader.stats.underrunCount, 0)
        XCTAssertLessThan(abs(run.ratios.suffix(1000).reduce(0, +) / 1000 - 1), 0.0005)
        XCTAssertGreaterThanOrEqual(run.fills.min() ?? 0, 960 - 240)
        XCTAssertLessThanOrEqual(run.fills.max() ?? 0, 960 + 240)
    }

    func testReaderEmergencyResyncOnLargeBacklogIsContinuous() {
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader()
        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        var produced = 0
        func produce(_ n: Int) {
            var chunk = [Float](repeating: 0, count: n * 2)
            for i in 0..<n {
                let v = Float(0.5 * sin(2 * Double.pi * 1000 * Double(produced + i) / sampleRate))
                chunk[i * 2] = v; chunk[i * 2 + 1] = v
            }
            produced += n
            chunk.withUnsafeBufferPointer { _ = ring.writeInterleaved($0.baseAddress!, frameCount: n) }
        }
        produce(960)
        var previous: Float?
        var maxStep: Float = 0
        for blockIndex in 0..<200 {
            // Steady 512 frames per callback, except one +500 ms burst at block 100 (a stalled stream catching up).
            produce(blockIndex == 100 ? 512 + 24_000 : 512)
            reader.read(ring: ring, left: &left, right: &right, frameCount: 512)
            for i in 0..<512 {
                if let previous { maxStep = Swift.max(maxStep, abs(left[i] - previous)) }
                previous = left[i]
            }
        }
        let stats = reader.stats
        XCTAssertEqual(stats.resyncCount, 1, "exactly one emergency resync")
        XCTAssertGreaterThan(stats.discardedFrames, 20_000)
        XCTAssertLessThan(reader.backlogFrames(in: ring), 960 + 600, "backlog returned to target")
        // The cross-fade keeps the jump far below a hard cut between two points of a 0.5-amplitude sine.
        XCTAssertLessThan(maxStep, 0.25, "resync discontinuity \(maxStep)")
    }

    func testReaderBurstBelow200msDoesNotDiscardAnything() {
        // A 150 ms burst is absorbed by a temporary +0.5 % catch-up, not by dropping audio.
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader()
        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        var produced = 0
        func produce(_ n: Int) {
            var chunk = [Float](repeating: 0, count: n * 2)
            for i in 0..<n {
                let v = Float(0.5 * sin(2 * Double.pi * 1000 * Double(produced + i) / sampleRate))
                chunk[i * 2] = v; chunk[i * 2 + 1] = v
            }
            produced += n
            chunk.withUnsafeBufferPointer { _ = ring.writeInterleaved($0.baseAddress!, frameCount: n) }
        }
        produce(960)
        var maxStep: Float = 0
        var previous: Float?
        for blockIndex in 0..<2000 {
            produce(blockIndex == 100 ? 512 + 7_200 : 512)
            reader.read(ring: ring, left: &left, right: &right, frameCount: 512)
            for i in 0..<512 {
                if let previous { maxStep = Swift.max(maxStep, abs(left[i] - previous)) }
                previous = left[i]
            }
        }
        XCTAssertEqual(reader.stats.resyncCount, 0)
        XCTAssertEqual(reader.stats.discardedFrames, 0)
        XCTAssertLessThan(maxStep, 0.0654 * 1.006)
    }

    func testReaderUnderrunFadesToSilenceThenRecoversWithoutClicks() {
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader()
        // Producer disappears from 1.0 s to 1.5 s, then returns.
        let run = simulateReader(drift: 0, seconds: 3, reader: reader, ring: ring, keepOutput: true) { time in
            !(time > 1.0 && time < 1.5)
        }
        let stats = reader.stats
        XCTAssertGreaterThanOrEqual(stats.underrunCount, 1)
        XCTAssertEqual(stats.resyncCount, 0)
        // Sample steps stay below roughly twice the sine's own slope: fade-out and blend-in are click free.
        XCTAssertLessThan(run.maxStep, 0.0654 * 1.5, "max step \(run.maxStep) at \(run.maxStepIndex)")
        // Silent during the outage, playing again afterwards.
        let outage = run.output[(Int(1.2 * sampleRate))..<(Int(1.4 * sampleRate))]
        XCTAssertEqual(outage.map { abs($0) }.max() ?? 1, 0, accuracy: 1e-6)
        let after = run.output[(Int(2.5 * sampleRate))...]
        XCTAssertGreaterThan(after.map { abs($0) }.max() ?? 0, 0.4)
        XCTAssertFalse(run.output.contains { !$0.isFinite })
    }

    func testReaderLargerBlocksStillPrimeAndNeverUnderrun() {
        // 1024-frame callbacks need more than the 960-frame target; the reader raises its effective target.
        let ring = SPSCRingBuffer(capacityFrames: 96_000)
        let reader = DriftCompensatedReader()
        let run = simulateReader(drift: 0.001, seconds: 20, producerChunk: 512, block: 1024, prefill: 2048, reader: reader, ring: ring)
        XCTAssertEqual(reader.stats.underrunCount, 0)
        XCTAssertEqual(reader.stats.resyncCount, 0)
        XCTAssertLessThan(run.maxStep, 0.0654 * 1.006)
    }

    func testTrackerHandlesBackbeatPatternAndBackgroundNoise() throws {
        // Kick on beats 1 and 3, snare on 2 and 4, 8th hats, plus a noise bed 14 dB below the drums.
        let bpm = 98.0, offset = 0.21
        var signal = makeBackbeatSignal(bpm: bpm, seconds: 14, offsetSeconds: offset)
        var rng = LCG(state: 1234)
        for i in signal.indices { signal[i] += 0.07 * rng.next() }
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, signal)
        let estimate = try XCTUnwrap(tracker.analyzeNow())
        XCTAssertEqual(estimate.bpm, bpm, accuracy: 0.5, "BPM \(estimate.bpm)")
        let errorMs = phaseErrorMs(estimate, bpm: bpm, offsetSeconds: offset, atFrame: estimate.beatPhaseAtFrame.frame)
        XCTAssertLessThan(abs(errorMs), 15, "phase error \(errorMs) ms")
    }

    /// A beatless pad: a slowly changing chord, soft noise and a few clicks at random times.
    private func makePadSignal(seconds: Double, seed: UInt64 = 21) -> [Float] {
        let frames = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: frames)
        var rng = LCG(state: seed)
        let chords: [[Double]] = [[220, 277.2, 329.6], [196, 246.9, 293.7], [174.6, 220, 261.6], [233.1, 293.7, 349.2]]
        for i in 0..<frames {
            let t = Double(i) / sampleRate
            let chord = chords[Int(t / 3.7) % chords.count]
            let swell = 0.5 + 0.5 * sin(2 * Double.pi * 0.11 * t)
            var v = 0.0
            for f in chord { v += sin(2 * Double.pi * f * t) }
            out[i] = Float(0.06 * swell * v) + 0.01 * rng.next()
        }
        // Sparse clicks with irregular spacing (0.3-1.9 s): onsets with no tempo.
        var t = 0.4
        while t < seconds {
            let start = Int(t * sampleRate)
            for j in 0..<Swift.min(Int(0.02 * sampleRate), frames - start) {
                out[start + j] += 0.25 * rng.next() * Float(exp(-Double(j) / 200))
            }
            t += 0.3 + 1.6 * Double(abs(rng.next()))
        }
        return out
    }

    /// 105 BPM with a tresillo (3+3+2 sixteenths) bass and rim pattern on top of kick/snare/hats: the
    /// syncopation that made the live tracker read 140 BPM (4/3) on a 105 BPM song.
    private func makeTresilloSignal(bpm: Double, seconds: Double, offsetSeconds: Double) -> [Float] {
        var out = makeBackbeatSignal(bpm: bpm, seconds: seconds, offsetSeconds: offsetSeconds)
        let beatFrames = 60 / bpm * sampleRate
        var rng = LCG(state: 77)
        var bar = 0
        while true {
            // Accents at sixteenths 0, 3, 6 of each two-beat cell (3+3+2).
            var placed = false
            for cell in 0..<2 {
                for sixteenth in [0, 3, 6] {
                    let beat = Double(bar * 4 + cell * 2) + Double(sixteenth) / 4
                    let start = Int((offsetSeconds * sampleRate + beat * beatFrames).rounded())
                    guard start < out.count else { continue }
                    placed = true
                    for j in 0..<Swift.min(Int(0.05 * sampleRate), out.count - start) {
                        let tt = Double(j) / sampleRate
                        out[start + j] += Float(exp(-tt / 0.02)) * (0.25 * rng.next() + 0.3 * Float(sin(2 * Double.pi * 330 * tt)))
                    }
                }
            }
            if !placed { break }
            bar += 1
        }
        return out
    }

    func testTrackerStaysUnconfidentThroughABeatlessIntroThenLocks() throws {
        let intro = makePadSignal(seconds: 16)
        let beats = makeBackbeatSignal(bpm: 105, seconds: 14, offsetSeconds: 0.12)
        var signal = intro
        signal.append(contentsOf: beats)
        let tracker = LiveBeatTracker(startTimer: false)
        let step = Int(0.25 * sampleRate)
        var position = 0
        var lockedAt: Double?
        while position < signal.count {
            let end = Swift.min(position + step, signal.count)
            feed(tracker, signal, from: position, to: end)
            let estimate = tracker.analyzeNow()
            let seconds = Double(end) / sampleRate
            if seconds <= 16, let estimate {
                XCTAssertLessThan(estimate.confidence, 0.35,
                                  "intro at \(seconds) s: \(estimate.bpm) BPM with confidence \(estimate.confidence)")
            }
            if seconds > 16, lockedAt == nil, let estimate, estimate.confidence >= 0.5 {
                XCTAssertEqual(estimate.bpm, 105, accuracy: 0.8, "first confident tempo \(estimate.bpm) at \(seconds) s")
                lockedAt = seconds - 16
            }
            position = end
        }
        let final = try XCTUnwrap(tracker.analyzeNow())
        XCTAssertEqual(final.bpm, 105, accuracy: 0.5)
        XCTAssertGreaterThan(final.confidence, 0.6)
        let after = try XCTUnwrap(lockedAt, "never locked after the beats started")
        XCTAssertLessThan(after, 9, "locked \(after) s after the beats started")
    }

    func testTrackerDoesNotReadTresilloSyncopationAsFourThirds() throws {
        let signal = makeTresilloSignal(bpm: 105, seconds: 14, offsetSeconds: 0.2)
        let tracker = LiveBeatTracker(startTimer: false)
        let step = Int(0.25 * sampleRate)
        var position = 0
        while position < signal.count {
            let end = Swift.min(position + step, signal.count)
            feed(tracker, signal, from: position, to: end)
            if let estimate = tracker.analyzeNow(), estimate.confidence >= 0.5 {
                XCTAssertEqual(estimate.bpm, 105, accuracy: 0.8, "confident \(estimate.bpm) BPM at \(Double(end) / sampleRate) s")
            }
            position = end
        }
        XCTAssertEqual(try XCTUnwrap(tracker.analyzeNow()).bpm, 105, accuracy: 0.5)
    }

    func testUnlockedTempoIsPublishedBelowEveryUseThreshold() throws {
        // 5 s of clean beats: enough to estimate, not enough history to confirm the tempo is stable.
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, makeBeatSignal(bpm: 126, seconds: 5, offsetSeconds: 0.1))
        let estimate = try XCTUnwrap(tracker.analyzeNow())
        XCTAssertEqual(estimate.bpm, 126, accuracy: 1)
        XCTAssertLessThanOrEqual(estimate.confidence, TempoLock.unlockedConfidenceCap)
    }

    func testTempoLockHoldsTheLockAgainstAnUnconfirmedChallenger() {
        func result(_ bpm: Double, _ confidence: Double) -> LiveBeatAnalyzer.Result {
            LiveBeatAnalyzer.Result(bpm: bpm, beatHop: 0, periodHops: 60 * 93.75 / bpm, confidence: confidence)
        }
        var lock = TempoLock()
        // Locks only when the earlier window agrees.
        XCTAssertEqual(lock.decide(free: result(140, 0.9), earlier: { result(105, 0.9) }, anchored: { _ in nil }).confidence,
                       TempoLock.unlockedConfidenceCap)
        XCTAssertNil(lock.lockedBPM)
        _ = lock.decide(free: result(105, 0.9), earlier: { result(105.3, 0.8) }, anchored: { _ in nil })
        XCTAssertEqual(lock.lockedBPM ?? 0, 105, accuracy: 0.01)
        // A confident 4/3 reading that the earlier window does not confirm: keep following 105.
        let held = lock.decide(free: result(140, 0.95), earlier: { result(105, 0.9) }, anchored: { result($0, 0.8) })
        XCTAssertEqual(held.bpm, 105, accuracy: 0.01)
        XCTAssertEqual(held.confidence, 0.8 * TempoLock.challengedConfidenceScale, accuracy: 1e-9)
        // A beatless stretch (low confidence everywhere) does not move the lock either.
        _ = lock.decide(free: result(171, 0.45), earlier: { result(171, 0.45) }, anchored: { result($0, 0.2) })
        XCTAssertEqual(lock.lockedBPM ?? 0, 105, accuracy: 0.01)
        // Small drift follows.
        _ = lock.decide(free: result(106, 0.9), earlier: { nil }, anchored: { _ in nil })
        XCTAssertEqual(lock.lockedBPM ?? 0, 106, accuracy: 0.01)
    }

    func testTempoLockSwitchesWhenTheNewTempoIsStable() {
        func result(_ bpm: Double, _ confidence: Double) -> LiveBeatAnalyzer.Result {
            LiveBeatAnalyzer.Result(bpm: bpm, beatHop: 0, periodHops: 60 * 93.75 / bpm, confidence: confidence)
        }
        var lock = TempoLock()
        _ = lock.decide(free: result(124, 0.9), earlier: { result(124, 0.9) }, anchored: { _ in nil })
        let switched = lock.decide(free: result(128, 0.85), earlier: { result(128.2, 0.8) }, anchored: { result($0, 0.5) })
        XCTAssertEqual(switched.bpm, 128, accuracy: 0.01)
        XCTAssertEqual(lock.lockedBPM ?? 0, 128, accuracy: 0.01)
    }

    func testTrackerFollowsATempoChange() throws {
        // 124 BPM for 14 s, then 128 BPM: the estimate must follow within the 12 s window.
        let first = makeBeatSignal(bpm: 124, seconds: 14, offsetSeconds: 0.1)
        let second = makeBeatSignal(bpm: 128, seconds: 16, offsetSeconds: 0.3)
        let tracker = LiveBeatTracker(startTimer: false)
        feed(tracker, first)
        XCTAssertEqual(try XCTUnwrap(tracker.analyzeNow()).bpm, 124, accuracy: 0.5)
        let step = Int(0.25 * sampleRate)
        var position = 0
        while position < second.count {
            let end = Swift.min(position + step, second.count)
            feed(tracker, second, from: position, to: end)
            _ = tracker.analyzeNow()
            position = end
        }
        let final = try XCTUnwrap(tracker.analyzeNow())
        XCTAssertEqual(final.bpm, 128, accuracy: 0.5, "BPM after change \(final.bpm)")
    }

    // MARK: - PhaseLockController

    private struct LockSimulation {
        var errorsMs: [Double] = []
        var rates: [Double] = []
        var timeToUnder5ms: Double?
    }

    /// Plant: both decks at `bpm`, incoming `initialErrorMs` ahead, controlled at 20 Hz.
    private func simulateLock(
        bpm: Double,
        initialErrorMs: Double,
        incomingBPM: Double? = nil,
        seconds: Double,
        configuration: PhaseLockController.Configuration = .init(),
        measurementNoiseMs: Double = 0
    ) -> LockSimulation {
        let dt = 0.05
        let incBPM = incomingBPM ?? bpm
        var controller = PhaseLockController(configuration: configuration, initialRate: bpm / incBPM)
        var outPhase = 0.0
        var inPhase = initialErrorMs / 1000 * bpm / 60
        var rng = LCG(state: 5)
        var sim = LockSimulation()
        var t = 0.0
        while t < seconds {
            let noise = measurementNoiseMs / 1000 * bpm / 60 * Double(rng.next())
            let rate = controller.update(outgoingPhase: outPhase, incomingPhase: inPhase + noise,
                                         outgoingBPM: bpm, incomingBPM: incBPM, dt: dt)
            outPhase += bpm / 60 * dt
            inPhase += incBPM / 60 * rate * dt
            t += dt
            let errorMs = PhaseLockController.wrappedBeatError(inPhase - outPhase) * 60 / bpm * 1000
            sim.errorsMs.append(errorMs)
            sim.rates.append(rate)
            if sim.timeToUnder5ms == nil, abs(errorMs) < 5 { sim.timeToUnder5ms = t }
        }
        return sim
    }

    func testPhaseLockConvergesFrom40msWithin8BeatsWhenPhysicallyPossible() throws {
        // The +-0.6 % clamp bounds the correction speed to 6 ms per second, so 40 ms -> 5 ms
        // needs at least 5.83 s: 8 beats only fit at or below ~82 BPM. Assert the 8-beat target there.
        let bpm = 72.0
        let sim = simulateLock(bpm: bpm, initialErrorMs: 40, seconds: 20)
        let time = try XCTUnwrap(sim.timeToUnder5ms)
        let beats = time * bpm / 60
        XCTAssertLessThanOrEqual(beats, 8, "took \(beats) beats (\(time) s)")
        // It stays converged and never overshoots past 5 ms the other way.
        let afterwards = sim.errorsMs.drop { abs($0) >= 5 }
        XCTAssertLessThan(afterwards.map { abs($0) }.max() ?? 0, 5, "left the 5 ms band after converging")
        XCTAssertGreaterThan(sim.errorsMs.min() ?? 0, -5, "overshoot beyond 5 ms")
    }

    func testPhaseLockAt126BPMConvergesAtTheClampLimitWithoutOvershoot() throws {
        let bpm = 126.0
        let sim = simulateLock(bpm: bpm, initialErrorMs: 40, seconds: 30)
        let time = try XCTUnwrap(sim.timeToUnder5ms)
        let beats = time * bpm / 60
        let physicalMinimum = (40.0 - 5.0) / 6.0 * bpm / 60   // beats at the 0.6 % clamp
        XCTAssertGreaterThanOrEqual(beats, physicalMinimum - 0.1, "faster than the clamp allows: bug in the simulation")
        XCTAssertLessThanOrEqual(beats, physicalMinimum * 1.15, "took \(beats) beats, physical minimum \(physicalMinimum)")
        XCTAssertGreaterThan(sim.errorsMs.min() ?? 0, -5, "overshoot beyond 5 ms")
        XCTAssertLessThan((sim.errorsMs.suffix(200)).map { abs($0) }.max() ?? 0, 3.5)
    }

    func testPhaseLockNegativeErrorAndWraparound() throws {
        let sim = simulateLock(bpm: 100, initialErrorMs: -30, seconds: 20)
        XCTAssertNotNil(sim.timeToUnder5ms)
        XCTAssertLessThan(sim.errorsMs.max() ?? 0, 5, "overshoot")
        // Phase difference of 0.99 beats is the same as -0.01 beats.
        XCTAssertEqual(PhaseLockController.wrappedBeatError(0.99), -0.01, accuracy: 1e-12)
        XCTAssertEqual(PhaseLockController.wrappedBeatError(-0.75), 0.25, accuracy: 1e-12)
        XCTAssertEqual(PhaseLockController.wrappedBeatError(12.0), 0, accuracy: 1e-12)
    }

    func testPhaseLockTrimIsClampedAndSlowsAheadDeck() {
        var controller = PhaseLockController()
        // Incoming is 100 ms ahead of the outgoing deck at 120 BPM (0.2 beats).
        let rate = controller.update(outgoingPhase: 0, incomingPhase: 0.2, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
        XCTAssertEqual(rate, 1 - 0.006, accuracy: 1e-12)
        var behind = PhaseLockController()
        let rate2 = behind.update(outgoingPhase: 0.2, incomingPhase: 0, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
        XCTAssertEqual(rate2, 1 + 0.006, accuracy: 1e-12)
    }

    func testPhaseLockDeadbandHoldsRateAndDoesNotChatter() {
        var controller = PhaseLockController()
        // 2 ms inside the 3 ms deadband: no trim at all.
        let beatsPerSecond = 120.0 / 60
        let rate = controller.update(outgoingPhase: 0, incomingPhase: 0.002 * beatsPerSecond,
                                     outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
        XCTAssertEqual(rate, 1.0, accuracy: 1e-12)
        // Noisy measurements within +-2.5 ms around perfect lock never move the rate.
        var rng = LCG(state: 3)
        var minRate = 2.0, maxRate = 0.0
        for _ in 0..<400 {
            let noise = Double(rng.next()) * 0.0025 * beatsPerSecond
            let r = controller.update(outgoingPhase: 0, incomingPhase: noise, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
            minRate = Swift.min(minRate, r); maxRate = Swift.max(maxRate, r)
        }
        XCTAssertEqual(minRate, 1.0, accuracy: 1e-12)
        XCTAssertEqual(maxRate, 1.0, accuracy: 1e-12)
    }

    func testPhaseLockRateIsContinuousAtTheDeadbandEdge() {
        var controller = PhaseLockController()
        let bps = 2.0
        let just = controller.update(outgoingPhase: 0, incomingPhase: 0.003001 * bps, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
        var other = PhaseLockController()
        let inside = other.update(outgoingPhase: 0, incomingPhase: 0.002999 * bps, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
        XCTAssertLessThan(abs(just - inside), 1e-5, "trim jumped across the deadband edge")
    }

    func testPhaseLockAntiWindupRecoversQuicklyAfterLongSaturation() {
        var controller = PhaseLockController()
        // 60 s of a huge error that saturates the trim.
        for _ in 0..<1200 {
            controller.update(outgoingPhase: 0, incomingPhase: 0.3, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
        }
        XCTAssertLessThanOrEqual(abs(controller.integral * controller.configuration.ki), controller.configuration.maxTrim * 1.001)
        // Error flips sign: the trim must follow within a couple of seconds rather than unwinding for minutes.
        var flipped = false
        for _ in 0..<60 {
            let rate = controller.update(outgoingPhase: 0, incomingPhase: -0.3, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
            if rate > 1 { flipped = true; break }
        }
        XCTAssertTrue(flipped, "integrator wound up and kept the trim negative")
    }

    func testPhaseLockTempoChangeSlewsSmoothly() {
        // Incoming track is 3 % slower than the outgoing one: rate must glide to 1.03.
        var controller = PhaseLockController(initialRate: 1.0)
        let bpm = 126.0, incoming = bpm / 1.03
        var previous = 1.0
        var maxStep = 0.0
        var final = 1.0
        for _ in 0..<400 {
            // Phase locked exactly so only the tempo term acts.
            final = controller.update(outgoingPhase: 0, incomingPhase: 0, outgoingBPM: bpm, incomingBPM: incoming, dt: 0.05)
            maxStep = Swift.max(maxStep, abs(final - previous))
            previous = final
        }
        XCTAssertEqual(final, 1.03, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(maxStep, 0.02 * 0.05 + 1e-12, "rate stepped faster than the slew limit")
    }

    func testPhaseLockTracksIncomingTempoMismatchWithoutOffsetLoop() {
        // Incoming file is 124 BPM, outgoing live deck 126: tempo term matches them, phase stays locked.
        let sim = simulateLock(bpm: 126, initialErrorMs: 25, incomingBPM: 124, seconds: 40)
        XCTAssertLessThan((sim.errorsMs.suffix(100)).map { abs($0) }.max() ?? 99, 4, "did not hold lock through the tempo slew")
    }

    func testPhaseLockWithNoisyPhaseMeasurementsStaysQuiet() {
        // +-5 ms of measurement noise (YouTube-grade) must not cause large rate chatter.
        let sim = simulateLock(bpm: 126, initialErrorMs: 0, seconds: 60, measurementNoiseMs: 5)
        let rates = sim.rates.suffix(600)
        let span = (rates.max() ?? 1) - (rates.min() ?? 1)
        XCTAssertLessThan(span, 0.003, "rate span \(span) under noisy measurements")
        XCTAssertLessThan((sim.errorsMs.suffix(600)).map { abs($0) }.max() ?? 99, 6)
    }

    func testPhaseLockIgnoresInvalidInput() {
        var controller = PhaseLockController()
        let baseline = controller.update(outgoingPhase: 0, incomingPhase: 0.1, outgoingBPM: 120, incomingBPM: 120, dt: 0.05)
        XCTAssertEqual(controller.update(outgoingPhase: .nan, incomingPhase: 0, outgoingBPM: 120, incomingBPM: 120, dt: 0.05), baseline)
        XCTAssertEqual(controller.update(outgoingPhase: 0, incomingPhase: 0, outgoingBPM: 0, incomingBPM: 120, dt: 0.05), baseline)
        XCTAssertEqual(controller.update(outgoingPhase: 0, incomingPhase: 0, outgoingBPM: 120, incomingBPM: 120, dt: 0), baseline)
    }
}
