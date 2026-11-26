import Foundation
import Synchronization

/// Real-time-safe reader that drains a process-tap `SPSCRingBuffer` at a
/// *slightly adjusted* rate so the ring's backlog stays at a fixed target,
/// instead of discarding audio whenever the backlog grows.
///
/// A tapped stream (YouTube in a WebKit process) is clocked by a different
/// device clock than the master output. Their rates differ by a few hundred
/// ppm and wander with stream jitter. The old strategy (drop 1000 frames when
/// the backlog exceeded ~60 ms) produced an audible skip every few seconds
/// and a latency that sawtoothed. This reader instead:
///
/// - keeps the backlog at `targetFillFrames` (960 = 20 ms) with a PI
///   controller acting on a low-passed backlog measurement;
/// - realises the controller output as a read ratio clamped to
///   `1 ± maxRatioDeviation` (±0.5 %, below the pitch-audibility threshold),
///   using 4-point cubic Hermite interpolation, so output is continuous;
/// - only falls back to a hard action when the stream is genuinely broken:
///   a backlog above `resyncThresholdFrames` (200 ms) is trimmed with a short
///   cross-fade (emergency resync), and an underrun fades out, outputs silence
///   and re-primes to the target fill before resuming.
///
/// Threading: `read` must be called from exactly one thread (the render
/// thread). It performs no allocation, takes no locks, makes no Foundation
/// calls other than libm math, and touches only pre-allocated memory. The
/// statistics accessors are atomic and safe from any thread.
public final class DriftCompensatedReader: @unchecked Sendable {

    /// Snapshot of the reader's counters, safe to read from any thread.
    public struct Stats: Sendable, Equatable {
        /// Backlog (input frames ahead of the read position) measured at the start of the last block.
        public var fillFrames: Int
        /// Read ratio in effect for the last block (1.0 = no correction).
        public var ratio: Double
        /// Emergency resyncs performed (backlog above the resync threshold).
        public var resyncCount: Int
        /// Underruns (ring ran dry mid-block).
        public var underrunCount: Int
        /// Total input frames thrown away by emergency resyncs.
        public var discardedFrames: Int
    }

    public let targetFillFrames: Int
    public let maxRatioDeviation: Double
    public let resyncThresholdFrames: Int
    public let sampleRate: Double
    public let maxBlockFrames: Int

    // MARK: Controller constants

    /// Loop natural frequency (rad/s) and damping of the PI backlog controller.
    private static let loopOmega = 0.35
    private static let loopZeta = 1.0
    /// Time constant of the backlog low-pass that rejects producer-chunk sawtooth.
    private static let fillFilterSeconds = 0.2
    /// Cross-fade length used after an emergency resync or a re-prime.
    private static let blendFrames = 96
    /// Fade-out length when the ring runs dry.
    private static let tailFrames = 48

    private let kp: Double          // ratio per frame of backlog error
    private let ki: Double          // ratio per (frame * second) of integrated backlog error
    private let integralLimit: Double

    // MARK: Render-thread state

    private let stage: UnsafeMutablePointer<Float>   // interleaved stereo input staging, `stageCapacity` frames
    private let stageCapacity: Int
    private var stageCount = 1
    /// Fractional read position inside `stage` (frames). Always >= 1 so the
    /// cubic kernel has one frame of history.
    private var phase = 1.0
    private var primed = false
    private var ratio = 1.0
    private var integral = 0.0
    private var fillEMA = 0.0
    private var fillEMAValid = false
    private var lastOutL: Float = 0
    private var lastOutR: Float = 0
    private var blendRemaining = 0
    private var blendFromL: Float = 0
    private var blendFromR: Float = 0
    private var tailGain: Float = 0
    private var tailL: Float = 0
    private var tailR: Float = 0

    // MARK: Cross-thread statistics

    private let fillStat = Atomic<Int>(0)
    private let ratioBits = Atomic<UInt64>(1.0.bitPattern)
    private let resyncStat = Atomic<Int>(0)
    private let underrunStat = Atomic<Int>(0)
    private let discardedStat = Atomic<Int>(0)

    public init(
        targetFillFrames: Int = 960,
        maxRatioDeviation: Double = 0.005,
        resyncThresholdFrames: Int = 9600,
        sampleRate: Double = 48000,
        maxBlockFrames: Int = 4096
    ) {
        self.targetFillFrames = Swift.max(64, targetFillFrames)
        self.maxRatioDeviation = Swift.min(0.05, Swift.max(0, maxRatioDeviation))
        self.resyncThresholdFrames = Swift.max(self.targetFillFrames * 2, resyncThresholdFrames)
        self.sampleRate = Swift.max(8000, sampleRate)
        self.maxBlockFrames = Swift.max(64, maxBlockFrames)

        // Plant: d(backlog)/dt = fs * (drift - u). With u = kp*e + ki*integral(e):
        // s^2 + fs*kp*s + fs*ki = 0  =>  kp = 2*zeta*omega/fs, ki = omega^2/fs.
        self.kp = 2 * Self.loopZeta * Self.loopOmega / self.sampleRate
        self.ki = Self.loopOmega * Self.loopOmega / self.sampleRate
        self.integralLimit = self.maxRatioDeviation / self.ki

        self.stageCapacity = Int(Double(self.maxBlockFrames) * (1 + self.maxRatioDeviation)) + 64
        self.stage = UnsafeMutablePointer<Float>.allocate(capacity: stageCapacity * 2)
        self.stage.initialize(repeating: 0, count: stageCapacity * 2)
    }

    deinit { stage.deallocate() }

    // MARK: Statistics

    public var stats: Stats {
        Stats(
            fillFrames: fillStat.load(ordering: .relaxed),
            ratio: Double(bitPattern: ratioBits.load(ordering: .relaxed)),
            resyncCount: resyncStat.load(ordering: .relaxed),
            underrunCount: underrunStat.load(ordering: .relaxed),
            discardedFrames: discardedStat.load(ordering: .relaxed)
        )
    }

    /// Input frames currently buffered ahead of the read position (staging
    /// plus `ring`). Render thread only (or any thread while no `read` is running).
    public func backlogFrames(in ring: SPSCRingBuffer) -> Int {
        Int(Swift.max(0, Double(stageCount) - phase)) + Swift.max(0, ring.availableToReadFrames)
    }

    /// Forgets the staged audio and controller state. Control thread, while
    /// the render thread is not reading (for example around a tap re-attach).
    public func reset() {
        stageCount = 1
        phase = 1
        stage[0] = 0; stage[1] = 0
        primed = false
        ratio = 1
        integral = 0
        fillEMA = 0
        fillEMAValid = false
        blendRemaining = 0
        tailGain = 0
        lastOutL = 0; lastOutR = 0
        ratioBits.store(1.0.bitPattern, ordering: .relaxed)
    }

    // MARK: Real-time read

    /// Fills `left`/`right` with `frameCount` frames drained from `ring` at the
    /// drift-compensated rate. Real-time safe.
    public func read(
        ring: SPSCRingBuffer,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        var done = 0
        while done < frameCount {
            let n = Swift.min(maxBlockFrames, frameCount - done)
            readBlock(ring: ring, left: left + done, right: right + done, n: n)
            done += n
        }
    }

    private func readBlock(
        ring: SPSCRingBuffer,
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        n: Int
    ) {
        var avail = Swift.max(0, ring.availableToReadFrames)
        let effectiveTarget = Swift.max(targetFillFrames, n + 128)
        var fill = Swift.max(0, Double(stageCount) - phase) + Double(avail)
        fillStat.store(Int(fill), ordering: .relaxed)

        // Priming: wait for a full target backlog before (re)starting playback.
        if !primed {
            if Int(fill) >= effectiveTarget {
                primed = true
                beginBlend()
                fillEMAValid = false
            } else {
                writeTail(left: left, right: right, from: 0, to: n)
                return
            }
        }

        // Emergency resync: a stream that stalled and then burst, or a long
        // hiccup. Jump forward to the target backlog behind a short cross-fade.
        if Int(fill) > resyncThresholdFrames {
            let keep = effectiveTarget
            let drop = Swift.max(0, avail - keep)
            ring.discard(frames: drop)
            discardedStat.add(drop + Int(Swift.max(0, Double(stageCount) - phase)), ordering: .relaxed)
            resyncStat.add(1, ordering: .relaxed)
            stageCount = 1
            stage[0] = lastOutL; stage[1] = lastOutR
            phase = 1
            avail = Swift.max(0, ring.availableToReadFrames)
            fill = Double(avail)
            beginBlend()
            fillEMAValid = false
        }

        // Backlog low-pass + PI controller (positive error = too much backlog = read faster).
        if !fillEMAValid {
            fillEMA = fill
            fillEMAValid = true
        } else {
            let alpha = 1 - exp(-Double(n) / (Self.fillFilterSeconds * sampleRate))
            fillEMA += alpha * (fill - fillEMA)
        }
        let err = fillEMA - Double(effectiveTarget)
        let dt = Double(n) / sampleRate
        var newIntegral = integral + err * dt
        newIntegral = Swift.min(integralLimit, Swift.max(-integralLimit, newIntegral))
        let unclamped = kp * err + ki * newIntegral
        let saturated = abs(unclamped) > maxRatioDeviation
        // Anti-windup: freeze the integrator while saturated in the error's direction.
        if !(saturated && (unclamped > 0) == (err > 0)) {
            integral = newIntegral
        }
        let control = Swift.min(maxRatioDeviation, Swift.max(-maxRatioDeviation, kp * err + ki * integral))
        let r0 = ratio
        let r1 = 1 + control
        ratio = r1
        ratioBits.store(r1.bitPattern, ordering: .relaxed)

        // Stage enough input for the whole block (ratio ramps linearly r0 -> r1).
        let rMax = Swift.max(r0, r1)
        let needCount = Int(phase + Double(n) * rMax) + 3
        let missing = Swift.min(needCount, stageCapacity) - stageCount
        if missing > 0 {
            let toPull = Swift.min(missing, avail)
            if toPull > 0 {
                ring.readInterleaved(into: stage + stageCount * 2, frameCount: toPull)
                stageCount += toPull
            }
        }

        // Cubic Hermite (Catmull-Rom) resampling.
        var ph = phase
        var r = r0
        let dr = (r1 - r0) / Double(n)
        var produced = 0
        var outL = lastOutL
        var outR = lastOutR
        while produced < n {
            let i = Int(ph)
            if i + 2 >= stageCount { break }
            let f = Float(ph - Double(i))
            let p = stage + (i - 1) * 2
            let l0 = p[0], l1 = p[2], l2 = p[4], l3 = p[6]
            let r0s = p[1], r1s = p[3], r2s = p[5], r3s = p[7]
            var yL = l1 + 0.5 * f * (l2 - l0 + f * (2 * l0 - 5 * l1 + 4 * l2 - l3 + f * (3 * (l1 - l2) + l3 - l0)))
            var yR = r1s + 0.5 * f * (r2s - r0s + f * (2 * r0s - 5 * r1s + 4 * r2s - r3s + f * (3 * (r1s - r2s) + r3s - r0s)))
            if blendRemaining > 0 {
                let w = 1 - Float(blendRemaining) / Float(Self.blendFrames)
                yL = blendFromL * (1 - w) + yL * w
                yR = blendFromR * (1 - w) + yR * w
                blendRemaining -= 1
            }
            left[produced] = yL
            right[produced] = yR
            outL = yL
            outR = yR
            produced += 1
            r += dr
            ph += r
        }
        lastOutL = outL
        lastOutR = outR

        // Retire consumed input, keeping one frame of history for the kernel.
        let drop = Swift.max(0, Swift.min(Int(ph) - 1, stageCount - 1))
        if drop > 0 {
            let remaining = stageCount - drop
            memmove(stage, stage + drop * 2, remaining * 2 * MemoryLayout<Float>.size)
            stageCount = remaining
            ph -= Double(drop)
        }
        phase = ph

        if produced < n {
            // Underrun: fade the last value out, stay silent, re-prime to target.
            underrunStat.add(1, ordering: .relaxed)
            primed = false
            fillEMAValid = false
            tailL = outL
            tailR = outR
            tailGain = 1
            writeTail(left: left, right: right, from: produced, to: n)
        }
    }

    /// Starts a short cross-fade from the last emitted sample to the new stream.
    @inline(__always)
    private func beginBlend() {
        blendFromL = lastOutL
        blendFromR = lastOutR
        blendRemaining = Self.blendFrames
    }

    /// Writes the decaying hold of the last emitted sample, then zeros.
    @inline(__always)
    private func writeTail(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        from: Int,
        to: Int
    ) {
        var index = from
        let step = 1 / Float(Self.tailFrames)
        while index < to {
            if tailGain > 0 {
                tailGain = Swift.max(0, tailGain - step)
                left[index] = tailL * tailGain
                right[index] = tailR * tailGain
            } else {
                left[index] = 0
                right[index] = 0
            }
            index += 1
        }
        lastOutL = left[to - 1]
        lastOutR = right[to - 1]
    }
}
