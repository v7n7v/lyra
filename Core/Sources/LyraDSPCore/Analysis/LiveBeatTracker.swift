import Foundation
#if canImport(Accelerate)
import Accelerate
#endif
import Synchronization

// MARK: - Estimate

/// A live tempo and beat-phase estimate for a tapped (YouTube) deck.
///
/// Time is the tracker's own frame clock: the number of 48 kHz frames the
/// render thread has pushed through the tracker since it was created. That is
/// the deck's *output* timeline (after drift compensation), so two decks'
/// estimates are comparable after both are advanced to the same instant.
public struct LiveBeatEstimate: Sendable, Equatable {
    /// Tempo in beats per minute.
    public var bpm: Double
    /// Beat phase at a frame of the tracker's clock. `beatIndexFraction` is the
    /// position inside the current beat in `[0, 1)`: 0 means a beat lands on
    /// `frame`, 0.5 means halfway between beats. There is no downbeat or bar
    /// information; only the fractional part carries meaning.
    public var beatPhaseAtFrame: (frame: UInt64, beatIndexFraction: Double)
    /// 0...1. Below about 0.35 the estimate should not be used to beat-match.
    public var confidence: Double

    public init(bpm: Double, frame: UInt64, beatIndexFraction: Double, confidence: Double) {
        self.bpm = bpm
        self.beatPhaseAtFrame = (frame, beatIndexFraction)
        self.confidence = confidence
    }

    public static func == (lhs: LiveBeatEstimate, rhs: LiveBeatEstimate) -> Bool {
        lhs.bpm == rhs.bpm
            && lhs.beatPhaseAtFrame.frame == rhs.beatPhaseAtFrame.frame
            && lhs.beatPhaseAtFrame.beatIndexFraction == rhs.beatPhaseAtFrame.beatIndexFraction
            && lhs.confidence == rhs.confidence
    }

    /// Frames per beat at the estimated tempo.
    public func framesPerBeat(sampleRate: Double = 48000) -> Double {
        bpm > 0 ? sampleRate * 60 / bpm : 0
    }

    /// Beat phase in `[0, 1)` extrapolated to `frame` (which may be before or after the estimate).
    public func beatPhase(atFrame frame: UInt64, sampleRate: Double = 48000) -> Double {
        let fpb = framesPerBeat(sampleRate: sampleRate)
        guard fpb > 0 else { return 0 }
        let delta = Double(Int64(bitPattern: frame &- beatPhaseAtFrame.frame))
        let raw = beatPhaseAtFrame.beatIndexFraction + delta / fpb
        return raw - raw.rounded(.down)
    }

    /// Frames from `frame` until the next beat (0 when a beat lands exactly on `frame`).
    public func framesToNextBeat(fromFrame frame: UInt64, sampleRate: Double = 48000) -> Double {
        let phase = beatPhase(atFrame: frame, sampleRate: sampleRate)
        return phase == 0 ? 0 : (1 - phase) * framesPerBeat(sampleRate: sampleRate)
    }
}

// MARK: - Tracker

/// Live tempo/phase tracker for a tap deck.
///
/// Render thread (`process`): computes a log-compressed spectral-flux onset
/// value every 512 frames (1024-point Hann FFT, 50 % overlap) into a
/// lock-free ring. It allocates nothing and takes no locks.
///
/// Background (`DispatchSourceTimer`, about 4 Hz): drains the ring into a
/// rolling 12 s history, estimates the tempo by autocorrelation with a fine
/// comb-fold refinement, estimates the beat phase from the folded onset
/// profile, and publishes the result atomically.
public final class LiveBeatTracker: @unchecked Sendable {

    public static let hopFrames = 512
    public static let windowFrames = 1024
    private static let ringCapacity = 8192          // hops (about 87 s)
    private static let ringMask = ringCapacity - 1
    /// Fixed offset (frames) between the centre of the analysis window that
    /// produced an onset value and the audible onset it reports, calibrated
    /// against synthetic kick/hat material in `LiveBeatTrackingTests`.
    static let onsetLatencyFrames = 0

    public let sampleRate: Double
    public let windowSeconds: Double
    private let hopRate: Double
    private let maxHistoryHops: Int
    private let minAnalysisHops: Int

    // MARK: Render-thread state

    private let onsetRing: UnsafeMutablePointer<Float>
    private let hopWrite = Atomic<Int>(0)
    private let framesProcessed = Atomic<UInt64>(0)

    private let monoWindow: UnsafeMutablePointer<Float>     // 1024
    private var monoFill = 0
    private let hann: UnsafeMutablePointer<Float>           // 1024
    private let windowed: UnsafeMutablePointer<Float>       // 1024
    private let splitReal: UnsafeMutablePointer<Float>      // 512
    private let splitImag: UnsafeMutablePointer<Float>      // 512
    private let power: UnsafeMutablePointer<Float>          // 512
    private let logSpec: UnsafeMutablePointer<Float>        // 512
    private let prevLogSpec: UnsafeMutablePointer<Float>    // 512
    private let diff: UnsafeMutablePointer<Float>           // 512
    private let binWeights: UnsafeMutablePointer<Float>     // 512
    private var hasPrevSpectrum = false
    private let fftSetup: FFTSetup?
    private let powerScale: Float

    // MARK: Background state (confined to `queue`)

    private let queue = DispatchQueue(label: "app.lyra.livebeat", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var history: [Float] = []
    private var historyFirstHop = 0
    private var readHop = 0
    private var idleTicks = 0
    private var lastEstimate: LiveBeatEstimate?
    private var tempoLock = TempoLock()
    /// Song seconds per second of tap audio (pre-scan, feature/prescan): 1 for live play, 2 while a pre-scan plays
    /// the song at 2x. The onset history stays on the tap clock (hops of 512 frames); the analysis reads it at the
    /// SONG hop rate (`hopRate / timeScale`), so its tempo search (70...180 BPM) and octave prior look at the song's
    /// own tempo instead of the doubled one. The published estimate keeps its contract: tempo in playing time (song
    /// tempo x scale) on the tap frame clock, which `AnalysisService` divides by the deck's rate as before.
    private var timeScale: Double = 1

    private let published = Mutex<LiveBeatEstimate?>(nil)

    /// - Parameters:
    ///   - sampleRate: engine sample rate.
    ///   - windowSeconds: analysis history length (the plan specifies 12 s).
    ///   - startTimer: pass `false` in tests to drive `analyzeNow()` deterministically.
    public init(sampleRate: Double = 48000, windowSeconds: Double = 12, startTimer: Bool = true) {
        self.sampleRate = Swift.max(8000, sampleRate)
        self.windowSeconds = Swift.max(4, windowSeconds)
        self.hopRate = self.sampleRate / Double(Self.hopFrames)
        self.maxHistoryHops = Int(self.windowSeconds * hopRate)
        self.minAnalysisHops = Int(4 * hopRate)

        onsetRing = UnsafeMutablePointer<Float>.allocate(capacity: Self.ringCapacity)
        onsetRing.initialize(repeating: 0, count: Self.ringCapacity)
        monoWindow = Self.makeBuffer(Self.windowFrames)
        hann = Self.makeBuffer(Self.windowFrames)
        windowed = Self.makeBuffer(Self.windowFrames)
        splitReal = Self.makeBuffer(512)
        splitImag = Self.makeBuffer(512)
        power = Self.makeBuffer(512)
        logSpec = Self.makeBuffer(512)
        prevLogSpec = Self.makeBuffer(512)
        diff = Self.makeBuffer(512)
        binWeights = Self.makeBuffer(512)
        vDSP_hann_window(hann, vDSP_Length(Self.windowFrames), Int32(vDSP_HANN_DENORM))
        fftSetup = vDSP_create_fftsetup(10, FFTRadix(kFFTRadix2))
        // |X|^2 of a full-scale sine is about (N/2)^2 with this window/FFT scaling; normalise to amplitude^2 and
        // apply a soft knee near -40 dBFS before the logarithm.
        powerScale = 1e4 / Float(512 * 512)

        // Kick-heavy weighting: sub/bass bins count double, then everything up to about 9 kHz.
        let binHz = self.sampleRate / Double(Self.windowFrames)
        let lowBins = Swift.max(2, Int(300 / binHz))
        let highBins = Swift.min(511, Int(9000 / binHz))
        for bin in 1...highBins { binWeights[bin] = bin <= lowBins ? 2 : 1 }

        if startTimer { startBackgroundTimer() }
    }

    deinit {
        timer?.cancel()
        if let fftSetup { vDSP_destroy_fftsetup(fftSetup) }
        onsetRing.deallocate()
        for pointer in [monoWindow, hann, windowed, splitReal, splitImag, power, logSpec, prevLogSpec, diff, binWeights] {
            pointer.deallocate()
        }
    }

    private static func makeBuffer(_ count: Int) -> UnsafeMutablePointer<Float> {
        let pointer = UnsafeMutablePointer<Float>.allocate(capacity: count)
        pointer.initialize(repeating: 0, count: count)
        return pointer
    }

    // MARK: Public surface

    /// The latest published estimate, or `nil` when there is none yet, the
    /// stream went silent/stale, or `reset()` was called.
    public var estimate: LiveBeatEstimate? {
        published.withLock { $0 }
    }

    /// Frames pushed through the tracker so far (the clock `estimate` is expressed in).
    public var currentFrame: UInt64 {
        framesProcessed.load(ordering: .acquiring)
    }

    /// Drops all history and the published estimate. Safe from any thread; the
    /// frame clock keeps running so previously returned frames stay comparable.
    public func reset() {
        queue.sync { resetOnQueue() }
    }

    /// Sets the song-seconds-per-tap-second ratio of the audio that follows and drops the history (onsets heard at
    /// another ratio would mix two tempos). Any thread except the render thread.
    public func setTimeScale(_ scale: Double) {
        let clamped = scale.isFinite ? Swift.min(4, Swift.max(0.25, scale)) : 1
        queue.sync {
            timeScale = clamped
            resetOnQueue()
        }
    }

    /// Drains pending onsets and re-analyses synchronously. The timer does the
    /// same at about 4 Hz; this entry point exists for tests and for callers
    /// that need a result on demand.
    @discardableResult
    public func analyzeNow() -> LiveBeatEstimate? {
        queue.sync { tick() }
    }

    // MARK: Render-thread entry point

    /// Feeds a block of the deck's post-drift-reader audio. Real-time safe.
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        var index = 0
        while index < frameCount {
            let take = Swift.min(Self.windowFrames - monoFill, frameCount - index)
            let base = monoWindow + monoFill
            for j in 0..<take {
                base[j] = 0.5 * (left[index + j] + right[index + j])
            }
            monoFill += take
            index += take
            if monoFill == Self.windowFrames {
                computeOnset()
                // Slide by one hop.
                memmove(monoWindow, monoWindow + Self.hopFrames, Self.hopFrames * MemoryLayout<Float>.size)
                monoFill = Self.hopFrames
            }
        }
        framesProcessed.store(framesProcessed.load(ordering: .relaxed) &+ UInt64(frameCount), ordering: .releasing)
    }

    /// One hop: windowed FFT, log-compressed spectral flux (half-wave rectified).
    private func computeOnset() {
        var flux: Float = 0
        vDSP_vmul(monoWindow, 1, hann, 1, windowed, 1, vDSP_Length(Self.windowFrames))
        var split = DSPSplitComplex(realp: splitReal, imagp: splitImag)
        UnsafeRawPointer(windowed).withMemoryRebound(to: DSPComplex.self, capacity: 512) { complex in
            vDSP_ctoz(complex, 2, &split, 1, 512)
        }
        if let fftSetup {
            vDSP_fft_zrip(fftSetup, &split, 1, 10, FFTDirection(kFFTDirection_Forward))
        }
        vDSP_zvmags(&split, 1, power, 1, 512)
        var scale = powerScale
        vDSP_vsmul(power, 1, &scale, power, 1, 512)
        var count: Int32 = 512
        vvlog1pf(logSpec, power, &count)
        if hasPrevSpectrum {
            vDSP_vsub(prevLogSpec, 1, logSpec, 1, diff, 1, 512)
            var zero: Float = 0
            vDSP_vthres(diff, 1, &zero, diff, 1, 512)
            vDSP_dotpr(diff, 1, binWeights, 1, &flux, 512)
            if !flux.isFinite { flux = 0 }
        }
        memcpy(prevLogSpec, logSpec, 512 * MemoryLayout<Float>.size)
        hasPrevSpectrum = true

        let hop = hopWrite.load(ordering: .relaxed)
        onsetRing[hop & Self.ringMask] = flux
        hopWrite.store(hop &+ 1, ordering: .releasing)
    }

    // MARK: Background analysis

    private func startBackgroundTimer() {
        let source = DispatchSource.makeTimerSource(flags: [], queue: queue)
        source.schedule(deadline: .now() + 0.25, repeating: 0.25, leeway: .milliseconds(40))
        source.setEventHandler { [weak self] in
            self?.tick()
        }
        timer = source
        source.resume()
    }

    private func resetOnQueue() {
        history.removeAll(keepingCapacity: true)
        readHop = hopWrite.load(ordering: .acquiring)
        historyFirstHop = readHop
        idleTicks = 0
        lastEstimate = nil
        tempoLock = TempoLock()
        published.withLock { $0 = nil }
    }

    /// Runs on `queue`.
    @discardableResult
    private func tick() -> LiveBeatEstimate? {
        let writeCount = hopWrite.load(ordering: .acquiring)
        if writeCount == readHop {
            // No new audio: a deck that stopped feeding must not keep reporting a stale lock.
            idleTicks += 1
            if idleTicks >= 8, !history.isEmpty || lastEstimate != nil {
                resetOnQueue()
            }
            return published.withLock { $0 }
        }
        idleTicks = 0

        var start = readHop
        if writeCount - start > Self.ringCapacity - 64 {
            // The consumer fell too far behind; resume from recent hops only.
            history.removeAll(keepingCapacity: true)
            start = writeCount - maxHistoryHops
        }
        if history.isEmpty { historyFirstHop = start }
        history.reserveCapacity(maxHistoryHops + 64)
        for hop in start..<writeCount {
            history.append(onsetRing[hop & Self.ringMask])
        }
        // Validate that the producer did not lap the region we just copied.
        let writeAfter = hopWrite.load(ordering: .acquiring)
        if writeAfter - start > Self.ringCapacity {
            history.removeAll(keepingCapacity: true)
            readHop = writeAfter
            historyFirstHop = writeAfter
            return published.withLock { $0 }
        }
        readHop = writeCount
        if history.count > maxHistoryHops {
            let excess = history.count - maxHistoryHops
            history.removeFirst(excess)
            historyFirstHop += excess
        }
        guard history.count >= minAnalysisHops else { return published.withLock { $0 } }

        // The history is on the tap clock; at a pre-scan's 2x each hop holds twice the song time.
        let songHopRate = hopRate / timeScale
        guard let free = LiveBeatAnalyzer.analyze(onsets: history, firstHop: historyFirstHop, hopRate: songHopRate) else {
            lastEstimate = nil
            published.withLock { $0 = nil }
            return nil
        }
        // The same analysis on the history as it was `stabilityHops` ago (only when the lock needs it).
        let stabilityHops = Int(TempoLock.stabilitySeconds * hopRate)
        let history = self.history, firstHop = historyFirstHop, rate = songHopRate
        let minHops = minAnalysisHops
        let decision = tempoLock.decide(
            free: free,
            earlier: {
                guard history.count - stabilityHops >= minHops else { return nil }
                return LiveBeatAnalyzer.analyze(onsets: Array(history.dropLast(stabilityHops)),
                                                firstHop: firstHop, hopRate: rate)
            },
            anchored: { bpm in
                LiveBeatAnalyzer.analyze(onsets: history, firstHop: firstHop, hopRate: rate, anchorBPM: bpm)
            })
        let estimate = makeEstimate(from: decision)
        lastEstimate = estimate
        published.withLock { $0 = estimate }
        return estimate
    }

    /// Converts an analysis result into an estimate on the frame clock, lightly
    /// smoothing against the previous estimate when the tempo agrees.
    private func makeEstimate(from result: LiveBeatAnalyzer.Result) -> LiveBeatEstimate {
        let lastHop = historyFirstHop + history.count - 1
        let frame = Swift.max(0, (lastHop + 1) * Self.hopFrames - Self.onsetLatencyFrames)
        var phase = (Double(lastHop) - result.beatHop) / result.periodHops
        phase -= phase.rounded(.down)
        // The analysis ran on the song clock; the estimate is published in playing time (see `timeScale`).
        var bpm = result.bpm * timeScale
        var confidence = result.confidence

        if let previous = lastEstimate, previous.confidence > 0.3, abs(previous.bpm - bpm) < 0.6 {
            let predicted = previous.beatPhase(atFrame: UInt64(frame), sampleRate: sampleRate)
            var delta = phase - predicted
            delta -= delta.rounded()
            phase = predicted + 0.45 * delta
            phase -= phase.rounded(.down)
            bpm = 0.55 * previous.bpm + 0.45 * bpm
            confidence = 0.5 * previous.confidence + 0.5 * confidence
        }
        return LiveBeatEstimate(bpm: bpm, frame: UInt64(frame), beatIndexFraction: phase, confidence: confidence)
    }
}

// MARK: - Tempo lock

/// Decides which tempo the tracker reports, so a beatless intro or a passing syncopation never produces a
/// confident wrong tempo (live: 161-179 BPM on a quiet intro; 140 BPM, i.e. 4/3, on a 105 BPM song).
///
/// - Unlocked: a tempo is trusted only when the analysis of the history as it was `stabilitySeconds` ago
///   agrees with the current one (within `agreement`) and both are at least `lockConfidence`. Until then
///   the estimate is published with its confidence capped at `unlockedConfidenceCap`, below every
///   threshold that beat-matches (0.35 / 0.5) or stores a grid (0.75).
/// - Locked: a reading that agrees with the lock follows it (tempo drift). A different tempo replaces the
///   lock only when it is itself stable (current and earlier analyses agree, both confident); until then
///   the tracker keeps following the locked tempo (anchored analysis), at slightly reduced confidence.
struct TempoLock {
    static let stabilitySeconds = 2.0
    static let agreement = 0.02
    static let lockConfidence = 0.6
    static let unlockedConfidenceCap = 0.3
    static let challengedConfidenceScale = 0.85

    private(set) var lockedBPM: Double?

    static func agrees(_ a: Double, _ b: Double) -> Bool {
        a > 0 && b > 0 && abs(a / b - 1) <= agreement
    }

    mutating func decide(
        free: LiveBeatAnalyzer.Result,
        earlier: () -> LiveBeatAnalyzer.Result?,
        anchored: (Double) -> LiveBeatAnalyzer.Result?
    ) -> LiveBeatAnalyzer.Result {
        func isStable() -> Bool {
            guard free.confidence >= Self.lockConfidence, let previous = earlier() else { return false }
            return previous.confidence >= Self.lockConfidence && Self.agrees(previous.bpm, free.bpm)
        }
        if let locked = lockedBPM {
            if Self.agrees(free.bpm, locked) {
                lockedBPM = free.bpm
                return free
            }
            if isStable() {
                lockedBPM = free.bpm
                return free
            }
            if var held = anchored(locked) {
                held.confidence *= Self.challengedConfidenceScale
                return held
            }
            var capped = free
            capped.confidence = min(capped.confidence, Self.unlockedConfidenceCap)
            return capped
        }
        if isStable() {
            lockedBPM = free.bpm
            return free
        }
        var capped = free
        capped.confidence = min(capped.confidence, Self.unlockedConfidenceCap)
        return capped
    }
}

// MARK: - Analysis (background, allocating is fine)

enum LiveBeatAnalyzer {
    struct Result {
        var bpm: Double
        /// Absolute hop index (fractional) of one beat inside the analysed window.
        var beatHop: Double
        var periodHops: Double
        var confidence: Double
    }

    static let minBPM = 70.0
    static let maxBPM = 180.0
    /// Centre and width (octaves) of the log-tempo prior that resolves octave ambiguity.
    static let priorCentreBPM = 128.0
    static let priorWidthOctaves = 0.7
    private static let binsPerHop = 4.0

    /// - Parameter anchorBPM: when set, skips the free tempo search and refines tempo, phase and confidence
    ///   around this tempo only (used to keep following a locked tempo while a competing one is unconfirmed).
    static func analyze(onsets: [Float], firstHop: Int, hopRate: Double, anchorBPM: Double? = nil) -> Result? {
        let count = onsets.count
        guard count >= Int(3 * hopRate) else { return nil }

        // 1. Detrend: subtract a centred 0.6 s moving average, half-wave rectify.
        let half = Swift.max(2, Int(0.3 * hopRate))
        var prefix = [Double](repeating: 0, count: count + 1)
        for i in 0..<count { prefix[i + 1] = prefix[i] + Double(onsets[i]) }
        var x = [Double](repeating: 0, count: count)
        var energy = 0.0
        for i in 0..<count {
            let lo = Swift.max(0, i - half), hi = Swift.min(count, i + half + 1)
            let mean = (prefix[hi] - prefix[lo]) / Double(hi - lo)
            let value = Swift.max(0, Double(onsets[i]) - mean)
            x[i] = value
            energy += value * value
        }
        guard energy > 1e-9 else { return nil }

        // Light triangular smoothing for the autocorrelation only: widens onset pulses to ~2.5 hops so an
        // integer lag that is half a hop off the true (fractional) period does not lose a third of its score
        // relative to its 2x multiple, which otherwise biases the pick toward half tempo.
        var smooth = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let a = i > 0 ? x[i - 1] : 0, c = i + 1 < count ? x[i + 1] : 0
            smooth[i] = 0.25 * a + 0.5 * x[i] + 0.25 * c
        }
        // Remove the mean: half-wave-rectified flux has a positive DC level that would otherwise
        // make every lag of a noisy, beat-less signal look strongly periodic.
        let smoothMean = smooth.reduce(0, +) / Double(count)
        var smoothEnergy = 0.0
        for i in 0..<count {
            smooth[i] -= smoothMean
            smoothEnergy += smooth[i] * smooth[i]
        }
        guard smoothEnergy > 1e-12 else { return nil }

        // 2. Autocorrelation over the lags needed for tempo plus its 2x and 4x multiples.
        let minLag = Int((60 / maxBPM * hopRate).rounded(.up))
        let maxBeatLag = Int((60 / minBPM * hopRate).rounded(.down))
        let maxLag = Swift.min(count / 2, 4 * maxBeatLag + 2)
        guard maxLag > minLag + 4 else { return nil }
        var acf = [Double](repeating: 0, count: maxLag + 2)
        let norm = smoothEnergy / Double(count)
        smooth.withUnsafeBufferPointer { px in
            for lag in max(1, minLag - 2)...maxLag {
                var sum = 0.0
                let n = count - lag
                for i in 0..<n { sum += px[i] * px[i + lag] }
                acf[lag] = sum / Double(n) / norm
            }
        }

        // 3. Octave-aware coarse tempo: ACF at the beat lag plus its multiples, weighted by a log-tempo prior.
        //    An anchored analysis takes the anchor as the coarse tempo instead.
        if let anchor = anchorBPM, anchor.isFinite, anchor >= minBPM * 0.97, anchor <= maxBPM * 1.03 {
            let anchorLag = 60 * hopRate / anchor
            return finish(x: x, acf: acf, coarseBPM: anchor, fractionalLag: anchorLag,
                          minLag: minLag, maxLag: maxLag, firstHop: firstHop, hopRate: hopRate)
        }
        var bestLag = minLag
        var bestScore = -Double.infinity
        var scores = [Double](repeating: 0, count: maxBeatLag + 2)
        for lag in minLag...maxBeatLag {
            var score = acf[lag]
            if 2 * lag <= maxLag { score += 0.5 * acf[2 * lag] }
            if 4 * lag <= maxLag { score += 0.25 * acf[4 * lag] }
            let bpm = 60 * hopRate / Double(lag)
            let octaves = log2(bpm / priorCentreBPM) / priorWidthOctaves
            score *= exp(-0.5 * octaves * octaves)
            scores[lag] = score
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        guard bestScore > 0 else { return nil }
        var fractionalLag = Double(bestLag)
        if bestLag > minLag, bestLag < maxBeatLag {
            let a = scores[bestLag - 1], b = scores[bestLag], c = scores[bestLag + 1]
            let denom = a - 2 * b + c
            if denom < 0 { fractionalLag += Swift.max(-0.5, Swift.min(0.5, 0.5 * (a - c) / denom)) }
        }
        let coarseBPM = 60 * hopRate / fractionalLag
        return finish(x: x, acf: acf, coarseBPM: coarseBPM, fractionalLag: fractionalLag,
                      minLag: minLag, maxLag: maxLag, firstHop: firstHop, hopRate: hopRate)
    }

    /// Steps 4-5: fine tempo around `coarseBPM`, then phase and confidence.
    private static func finish(x: [Double], acf: [Double], coarseBPM: Double, fractionalLag: Double,
                               minLag: Int, maxLag: Int, firstHop: Int, hopRate: Double) -> Result? {
        // 4. Fine tempo: scan the comb-fold sharpness around the coarse tempo.
        let span = Swift.max(1.2, coarseBPM * 0.02)
        let step = 0.03
        let stepCount = Int((2 * span / step).rounded())
        var metrics = [Double](repeating: 0, count: stepCount + 1)
        var bestIndex = 0
        for k in 0...stepCount {
            let bpm = coarseBPM - span + Double(k) * step
            metrics[k] = fold(x, bpm: bpm, hopRate: hopRate).peakValue
            if metrics[k] > metrics[bestIndex] { bestIndex = k }
        }
        var refinedBPM = coarseBPM - span + Double(bestIndex) * step
        if bestIndex > 0, bestIndex < stepCount {
            let a = metrics[bestIndex - 1], b = metrics[bestIndex], c = metrics[bestIndex + 1]
            let denom = a - 2 * b + c
            if denom < 0 { refinedBPM += step * Swift.max(-0.5, Swift.min(0.5, 0.5 * (a - c) / denom)) }
        }

        // 5. Phase and confidence from the fold at the refined tempo.
        let folded = fold(x, bpm: refinedBPM, hopRate: hopRate)
        guard folded.total > 0, folded.period > 0 else { return nil }
        let beatHop = Double(firstHop) + folded.peakPosition

        let concentration = folded.peakMass / folded.total
        let chance = 3.0 / folded.period
        let concentrationScore = Swift.min(1, Swift.max(0, (concentration - chance) / (0.5 - chance)))
        let lagIndex = Swift.min(maxLag, Swift.max(minLag, Int(fractionalLag.rounded())))
        let periodicity = Swift.min(1, Swift.max(0, acf[lagIndex] / 0.4))
        let confidence = Swift.min(1, Swift.max(0, 0.65 * concentrationScore + 0.35 * periodicity))
        return Result(bpm: refinedBPM, beatHop: beatHop, periodHops: folded.period, confidence: confidence)
    }

    struct Fold {
        var peakValue: Double
        /// Position in hops, relative to the first onset sample, of the strongest phase.
        var peakPosition: Double
        /// Smoothed mass within +-1.5 hops of the peak.
        var peakMass: Double
        var total: Double
        var period: Double
    }

    /// Folds the onset curve modulo the beat period into 0.25-hop bins (linear
    /// split between neighbours, newest hops weighted up to 2x), smooths it
    /// with a +-1 hop triangle and locates its peak with parabolic interpolation.
    static func fold(_ x: [Double], bpm: Double, hopRate: Double) -> Fold {
        let period = 60 * hopRate / bpm
        let binCount = Swift.max(16, Int((period * binsPerHop).rounded()))
        let binWidth = period / Double(binCount)
        var profile = [Double](repeating: 0, count: binCount)
        let count = x.count
        var position = 0.0
        for i in 0..<count {
            let value = x[i]
            if value > 0 {
                let weight = value * (0.5 + 0.5 * Double(i) / Double(count))
                let b = position / binWidth
                let b0 = Int(b)
                let frac = b - Double(b0)
                profile[b0 % binCount] += weight * (1 - frac)
                profile[(b0 + 1) % binCount] += weight * frac
            }
            position += 1
            if position >= period { position -= period }
        }
        // Triangular smoothing (+-4 bins = +-1 hop), circular.
        let radius = Int(binsPerHop)
        var smoothed = [Double](repeating: 0, count: binCount)
        var total = 0.0
        for b in 0..<binCount {
            var sum = 0.0
            for k in -radius...radius {
                let weight = Double(radius + 1 - abs(k))
                sum += weight * profile[((b + k) % binCount + binCount) % binCount]
            }
            smoothed[b] = sum / Double((radius + 1) * (radius + 1))
            total += profile[b]
        }
        var peak = 0
        for b in 1..<binCount where smoothed[b] > smoothed[peak] { peak = b }
        let a = smoothed[(peak - 1 + binCount) % binCount]
        let c = smoothed[(peak + 1) % binCount]
        let b = smoothed[peak]
        var offset = 0.0
        let denom = a - 2 * b + c
        if denom < 0 { offset = Swift.max(-0.5, Swift.min(0.5, 0.5 * (a - c) / denom)) }
        let peakPosition = (Double(peak) + offset) * binWidth
        var mass = 0.0
        let massRadius = Int((1.5 * binsPerHop).rounded())
        for k in -massRadius...massRadius {
            mass += smoothed[((peak + k) % binCount + binCount) % binCount]
        }
        // `mass` is a sum of smoothed bins; convert to the same units as `total` (profile mass).
        return Fold(peakValue: b, peakPosition: peakPosition, peakMass: mass, total: total, period: period)
    }
}
