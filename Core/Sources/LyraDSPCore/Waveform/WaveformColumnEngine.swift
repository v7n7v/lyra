#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore

/// The waveform measuring core: a mono signal goes through the isolator's 4th-order Linkwitz-Riley crossovers
/// (250 Hz / 2.5 kHz, coefficients from `IsolatorCrossover`) and comes out as 8-byte columns
/// (`WaveformColumn.bytes` order: peak and RMS of the low, mid and high bands, then of the whole signal) at
/// `WaveformData.columnsPerSecond`.
///
/// One engine serves both the offline file analysis (`WaveformAnalyzer`) and the live learner on the tap
/// (`LiveWaveformCapture`), so a song measured either way looks the same. It is not thread-safe: one thread
/// drives one engine.
///
/// Render-thread rules: every buffer is allocated in `init`; `process` only calls vDSP and arithmetic (no locks,
/// no allocation, no Objective-C messaging, no Swift runtime calls that can block).
final class WaveformColumnEngine: @unchecked Sendable {
    /// Largest run one filter pass handles; longer inputs are split.
    static let scratchFrames = 4096
    /// Pre-roll that settles the filters (4th order at 250 Hz settles in well under 100 ms).
    static let warmUpSeconds = 0.3

    let sampleRate: Double
    /// Frames per column (fractional: 320 at 48 kHz, 294 at 44.1 kHz, 213.33 at 32 kHz). Divided by the time scale
    /// on the live learner during a pre-scan (`setTimeScale`).
    private(set) var framesPerColumn: Double

    // vDSP biquad cascades (two identical sections each) and their delay lines.
    private var lowSetup: vDSP_biquad_SetupD?
    private var restSetup: vDSP_biquad_SetupD?
    private var midSetup: vDSP_biquad_SetupD?
    private var highSetup: vDSP_biquad_SetupD?
    private let delays: UnsafeMutablePointer<Double>   // 4 delay lines of `delayStride` values
    private static let delayStride = 6                  // 2 * sections + 2

    // Scratch (Double, `scratchFrames` each): input, low, rest, mid, high.
    private let input: UnsafeMutablePointer<Double>
    private let low: UnsafeMutablePointer<Double>
    private let rest: UnsafeMutablePointer<Double>
    private let mid: UnsafeMutablePointer<Double>
    private let high: UnsafeMutablePointer<Double>

    // Column accumulation: [low, mid, high, full] sums of squares and peaks.
    private var sumSquares: (Double, Double, Double, Double) = (0, 0, 0, 0)
    private var peaks: (Double, Double, Double, Double) = (0, 0, 0, 0)
    private var framesInColumn = 0
    private var columnIndex: Int
    private var globalFrame: Int
    private var nextBoundary: Int

    /// Starts at column `startColumn` (its first frame is `boundary(startColumn)`), so parallel segments of
    /// one song cut it at exactly the same frames a single pass would.
    init(sampleRate: Double, startColumn: Int = 0) {
        let rate = sampleRate.isFinite && sampleRate >= IsolatorCrossover.minimumSampleRate ? sampleRate : 48_000
        self.sampleRate = rate
        self.framesPerColumn = rate / WaveformData.columnsPerSecond
        let n = Self.scratchFrames
        input = .allocate(capacity: n); low = .allocate(capacity: n); rest = .allocate(capacity: n)
        mid = .allocate(capacity: n); high = .allocate(capacity: n)
        delays = .allocate(capacity: 4 * Self.delayStride)
        delays.initialize(repeating: 0, count: 4 * Self.delayStride)
        columnIndex = max(0, startColumn)
        globalFrame = 0
        nextBoundary = 0
        globalFrame = boundary(columnIndex)
        nextBoundary = boundary(columnIndex + 1)

        let crossover = IsolatorCrossover(sampleRate: rate)
        func setup(_ s: LR4Section) -> vDSP_biquad_SetupD? {
            let c = [s.b0, s.b1, s.b2, s.a1, s.a2, s.b0, s.b1, s.b2, s.a1, s.a2]
            return c.withUnsafeBufferPointer { vDSP_biquad_CreateSetupD($0.baseAddress!, 2) }
        }
        lowSetup = setup(crossover.lowpass250)
        restSetup = setup(crossover.highpass250)
        midSetup = setup(crossover.lowpass2500)
        highSetup = setup(crossover.highpass2500)
    }

    deinit {
        if let s = lowSetup { vDSP_biquad_DestroySetupD(s) }
        if let s = restSetup { vDSP_biquad_DestroySetupD(s) }
        if let s = midSetup { vDSP_biquad_DestroySetupD(s) }
        if let s = highSetup { vDSP_biquad_DestroySetupD(s) }
        input.deallocate(); low.deallocate(); rest.deallocate(); mid.deallocate(); high.deallocate()
        delays.deallocate()
    }

    /// First frame of column `c` (global frame count from the start of the song).
    @inline(__always)
    func boundary(_ c: Int) -> Int { Int((Double(c) * framesPerColumn).rounded()) }

    /// The most columns `frames` input frames can finish in one `process` call (plus one for a boundary the
    /// previous call stopped at).
    func maximumColumns(forFrames frames: Int) -> Int { Int((Double(frames) / framesPerColumn).rounded(.up)) + 2 }

    /// Pre-scan (feature/prescan): measures audio that plays `scale` song seconds per second, so each column still
    /// covers 1/150 s of SONG (at 2x a column is cut every 160 frames at 48 kHz instead of 320). Clears the engine
    /// like `reset()`. Only the live learner uses this; file analysis always runs at 1.
    func setTimeScale(_ scale: Double) {
        let clamped = scale.isFinite ? min(Self.maximumTimeScale, max(0.25, scale)) : 1
        framesPerColumn = sampleRate / (WaveformData.columnsPerSecond * clamped)
        reset()
    }

    /// The largest time scale `setTimeScale` accepts (buffers sized from `maximumColumns` must allow for it).
    static let maximumTimeScale: Double = 4

    /// Clears the filters and the running column, as if the engine had just been created at column 0.
    func reset() {
        delays.update(repeating: 0, count: 4 * Self.delayStride)
        columnIndex = 0
        globalFrame = 0
        framesInColumn = 0
        sumSquares = (0, 0, 0, 0)
        peaks = (0, 0, 0, 0)
        nextBoundary = boundary(1)
    }

    /// Runs `count` frames through the filters without measuring them (the pre-roll before a segment).
    func prime(_ mono: UnsafePointer<Float>, count: Int) {
        var done = 0
        while done < count {
            let run = min(count - done, Self.scratchFrames)
            filter(mono + done, run)
            done += run
        }
    }

    /// Measures `count` frames. Every column that completes is written to `out` (8 bytes each, at most
    /// `capacity` columns, extra ones are dropped) and the number written is returned.
    @discardableResult
    func process(_ mono: UnsafePointer<Float>, count: Int, out: UnsafeMutablePointer<UInt8>, capacity: Int) -> Int {
        var pos = 0
        var written = 0
        while pos < count {
            let run = min(count - pos, nextBoundary - globalFrame, Self.scratchFrames)
            guard run > 0 else {
                // Cannot happen (boundaries strictly increase); never spin on the render thread.
                break
            }
            filter(mono + pos, run)
            accumulate(run)
            pos += run
            globalFrame += run
            if globalFrame >= nextBoundary {
                if written < capacity {
                    writeColumn(to: out + written * WaveformData.bytesPerColumn)
                    written += 1
                }
                clearAccumulators()
                columnIndex += 1
                nextBoundary = boundary(columnIndex + 1)
            }
        }
        return written
    }

    /// Writes the partly measured column at the end of a file (nothing when no frame is pending).
    func flush(out: UnsafeMutablePointer<UInt8>) -> Bool {
        guard framesInColumn > 0 else { return false }
        writeColumn(to: out)
        clearAccumulators()
        return true
    }

    // MARK: Filtering and measuring

    @inline(__always)
    private func filter(_ src: UnsafePointer<Float>, _ n: Int) {
        let length = vDSP_Length(n)
        vDSP_vspdp(src, 1, input, 1, length)
        guard let lowSetup, let restSetup, let midSetup, let highSetup else { return }
        vDSP_biquadD(lowSetup, delays, input, 1, low, 1, length)
        vDSP_biquadD(restSetup, delays + Self.delayStride, input, 1, rest, 1, length)
        vDSP_biquadD(midSetup, delays + 2 * Self.delayStride, rest, 1, mid, 1, length)
        vDSP_biquadD(highSetup, delays + 3 * Self.delayStride, rest, 1, high, 1, length)
    }

    @inline(__always)
    private func accumulate(_ n: Int) {
        let length = vDSP_Length(n)
        var p: Double = 0
        var s: Double = 0
        vDSP_maxmgvD(low, 1, &p, length); vDSP_svesqD(low, 1, &s, length)
        peaks.0 = max(peaks.0, p); sumSquares.0 += s
        vDSP_maxmgvD(mid, 1, &p, length); vDSP_svesqD(mid, 1, &s, length)
        peaks.1 = max(peaks.1, p); sumSquares.1 += s
        vDSP_maxmgvD(high, 1, &p, length); vDSP_svesqD(high, 1, &s, length)
        peaks.2 = max(peaks.2, p); sumSquares.2 += s
        vDSP_maxmgvD(input, 1, &p, length); vDSP_svesqD(input, 1, &s, length)
        peaks.3 = max(peaks.3, p); sumSquares.3 += s
        framesInColumn += n
    }

    @inline(__always)
    private func writeColumn(to out: UnsafeMutablePointer<UInt8>) {
        let n = Double(max(1, framesInColumn))
        out[0] = WaveformData.encode(Float(peaks.0))
        out[1] = WaveformData.encode(Float((sumSquares.0 / n).squareRoot()))
        out[2] = WaveformData.encode(Float(peaks.1))
        out[3] = WaveformData.encode(Float((sumSquares.1 / n).squareRoot()))
        out[4] = WaveformData.encode(Float(peaks.2))
        out[5] = WaveformData.encode(Float((sumSquares.2 / n).squareRoot()))
        out[6] = WaveformData.encode(Float(peaks.3))
        out[7] = WaveformData.encode(Float((sumSquares.3 / n).squareRoot()))
    }

    @inline(__always)
    private func clearAccumulators() {
        sumSquares = (0, 0, 0, 0)
        peaks = (0, 0, 0, 0)
        framesInColumn = 0
    }
}
