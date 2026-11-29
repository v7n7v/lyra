#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// Real-time, pitch-preserving tempo change for an in-memory stereo clip (key lock for local decks).
///
/// Algorithm: WSOLA (waveform-similarity overlap-add). The output is built from Hann-windowed grains of
/// `grainFrames` taken from the source at 50 % overlap (`hopFrames` output frames apart). Each grain starts near
/// the source position the playhead is at, then slides by up to `searchRadius` frames to the offset whose waveform
/// best continues the previous grain (normalised cross-correlation on a 4x decimated mono mix, refined at full
/// rate), so grain joins stay phase-coherent and the pitch does not change.
///
/// What it guarantees, and why the deck's beat maths is untouched:
/// - The playhead (`position`, in source frames) advances by exactly `rate` per output frame, by repeated addition,
///   the same arithmetic `LocalDeckPlayer`'s varispeed uses. The grain search never feeds back into it, so the
///   position is exact at every block boundary whatever the rate does.
/// - Grains are placed so that, at a constant rate, the audio heard at output frame n is the source around
///   `position(n)` (the grain's centre sits on the playhead). While the rate is changing the audible content can
///   lag the playhead by up to about `(grainFrames / 2) * |1 - rate|` frames (about 1.7 ms at +/-8 %), which is
///   inaudible against the 10 ms tolerance the scheduler works to.
/// - The rate is read once per `render` call and again at every grain, so a rate lane that changes every block
///   (the TransitionScheduler's `playbackRate` lanes) is followed without re-priming.
/// - After `reset()` (a seek, a hot cue, a loop jump, a new file, switching key lock on) the first `render` primes
///   the overlap buffer with the tail of a virtual grain that ends exactly on the playhead, so the output starts at
///   full level on `source[position]` with no fade-in dip.
///
/// Real-time safety: every buffer is allocated in `init`; `render` does no allocation, locking, Objective-C or
/// Swift-runtime-blocking work. One instance belongs to one render thread: it is not thread-safe, and `reset()` must
/// be called from that thread (or while it is not rendering).
///
/// Range: tuned for rates `minimumRate`...1.5 (WSOLA repeats or skips whole grains below that, which sounds like a
/// stutter); `LocalDeckPlayer` falls back to varispeed below `minimumRate`, which is also what a spinback or brake
/// wants. Cost: one grain per 1024 output frames, about 150 k multiply-adds per grain, roughly 7 MFLOP/s per deck
/// (well under 1 % of one core).
public final class TimeStretcher: @unchecked Sendable {
    public static let grainFrames = 2048
    public static let hopFrames = 1024
    /// Largest shift of a grain away from its nominal start, in source frames.
    public static let searchRadius = 768
    /// Lowest rate the stretcher is meant for.
    public static let minimumRate = 0.5

    private let n = TimeStretcher.grainFrames
    private let h = TimeStretcher.hopFrames
    private let radius = TimeStretcher.searchRadius
    private let decimation = 4

    // Overlap-add accumulators (one per channel) and the grain window.
    private let olaL: UnsafeMutablePointer<Float>
    private let olaR: UnsafeMutablePointer<Float>
    private let window: UnsafeMutablePointer<Float>
    private let grain: UnsafeMutablePointer<Float>
    // Search scratch.
    private let candMono: UnsafeMutablePointer<Float>
    private let targetMono: UnsafeMutablePointer<Float>
    private let cand4: UnsafeMutablePointer<Float>
    private let target4: UnsafeMutablePointer<Float>
    private let candLength: Int
    private let cand4Length: Int
    private let target4Length: Int

    // Render-thread state.
    private var primed = false
    /// Output frames of `ola[0..<h]` already handed out; `h` means the next hop needs a new grain.
    private var readIndex = 0
    private var prevStart = 0
    /// True between `prime` and the first hop: the overlap buffer already holds the virtual grain's tail in
    /// `[0..<h]`, so the first hop must not shift it away.
    private var hasPendingFirstGrain = false

    /// Free for the owner's use (`LocalDeckPlayer` stores the seek epoch it last saw here).
    public var seenEpoch: UInt64 = 0

    public init() {
        olaL = .allocate(capacity: n)
        olaR = .allocate(capacity: n)
        window = .allocate(capacity: n)
        grain = .allocate(capacity: n)
        candLength = 2 * radius + h
        cand4Length = candLength / decimation
        target4Length = h / decimation
        candMono = .allocate(capacity: candLength)
        targetMono = .allocate(capacity: h)
        cand4 = .allocate(capacity: cand4Length)
        target4 = .allocate(capacity: target4Length)
        for buffer in [olaL, olaR, grain] { buffer.initialize(repeating: 0, count: n) }
        candMono.initialize(repeating: 0, count: candLength)
        targetMono.initialize(repeating: 0, count: h)
        cand4.initialize(repeating: 0, count: cand4Length)
        target4.initialize(repeating: 0, count: target4Length)
        for j in 0..<n { window[j] = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(j) / Double(n))) }
    }

    deinit {
        olaL.deallocate(); olaR.deallocate(); window.deallocate(); grain.deallocate()
        candMono.deallocate(); targetMono.deallocate(); cand4.deallocate(); target4.deallocate()
    }

    /// True once `render` has primed the stretcher, until the next `reset()`.
    public var isPrimed: Bool { primed }

    /// Forgets the overlap state: the next `render` starts afresh at whatever position it is given.
    public func reset() {
        primed = false
        readIndex = 0
        prevStart = 0
        hasPendingFirstGrain = false
    }

    /// Renders up to `frameCount` frames into `left`/`right`, advancing `position` (source frames) by `rate` per
    /// frame. Stops early, returning the frames produced, when `position` reaches `sourceFrames`.
    ///
    /// - Parameters:
    ///   - source: interleaved stereo Float32, `sourceFrames` frames.
    ///   - rate: playback rate; values outside `0.1...4` are clamped (the stretcher is only good in
    ///     `minimumRate...1.5`).
    @discardableResult
    public func render(source: UnsafePointer<Float>, sourceFrames: Int, position: inout Double, rate requested: Double,
                       left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) -> Int {
        guard frameCount > 0, sourceFrames > 0 else { return 0 }
        let rate = requested.isFinite ? min(4, max(0.1, requested)) : 1
        let total = Double(sourceFrames)
        guard position < total else { return 0 }
        if !primed { prime(source: source, sourceFrames: sourceFrames, position: position) }

        var produced = 0
        while produced < frameCount {
            if position >= total { break }
            if readIndex >= h {
                advanceHop(source: source, sourceFrames: sourceFrames, position: position, rate: rate)
            }
            let chunk = min(h - readIndex, frameCount - produced)
            // Same per-frame arithmetic and end test as LocalDeckPlayer's varispeed.
            var count = 0
            while count < chunk && position < total {
                position += rate
                count += 1
            }
            (left + produced).update(from: olaL + readIndex, count: count)
            (right + produced).update(from: olaR + readIndex, count: count)
            produced += count
            readIndex += count
            if count < chunk { break }
        }
        return produced
    }

    // MARK: - Grains

    /// Starts the overlap buffer with the second half of a virtual grain that ends on the playhead, then adds the
    /// first real grain, so output frame 0 is `source[position]` at full level.
    private func prime(source: UnsafePointer<Float>, sourceFrames: Int, position: Double) {
        for j in 0..<n { olaL[j] = 0; olaR[j] = 0 }
        let virtualStart = Int(position.rounded()) - h
        addGrain(source: source, sourceFrames: sourceFrames, start: virtualStart, firstFrame: h)
        prevStart = virtualStart
        primed = true
        // The caller's first rate is applied by the grain the loop generates next (readIndex == h).
        readIndex = h
        hasPendingFirstGrain = true
    }

    /// Moves to the next hop: shifts the overlap buffer by one hop and adds a grain near the playhead.
    private func advanceHop(source: UnsafePointer<Float>, sourceFrames: Int, position: Double, rate: Double) {
        if hasPendingFirstGrain {
            hasPendingFirstGrain = false   // the tail of the virtual grain is already in [0..<h]
        } else {
            (olaL).update(from: olaL + h, count: n - h)
            (olaR).update(from: olaR + h, count: n - h)
            for j in (n - h)..<n { olaL[j] = 0; olaR[j] = 0 }
        }
        let nominal = Int((position - Double(h) * (1 - rate)).rounded())
        let start = bestStart(source: source, sourceFrames: sourceFrames, nominal: nominal, target: prevStart + h)
        addGrain(source: source, sourceFrames: sourceFrames, start: start, firstFrame: 0)
        prevStart = start
        readIndex = 0
    }

    /// Adds `window * source[start ..< start + n]` into the overlap buffers, starting at the buffers' first frame,
    /// from grain frame `firstFrame` on (frames before it are left out: the virtual grain contributes only its tail). Source frames outside the clip
    /// read as silence.
    private func addGrain(source: UnsafePointer<Float>, sourceFrames: Int, start: Int, firstFrame: Int) {
        let count = n - firstFrame
        let begin = start + firstFrame
        let w = window + firstFrame
        for channel in 0..<2 {
            let ola = channel == 0 ? olaL : olaR   // a grain's tail lands at the buffer's start
            if begin >= 0 && begin + count <= sourceFrames {
                vDSP_vmul(source + 2 * begin + channel, 2, w, 1, grain, 1, vDSP_Length(count))
            } else {
                for j in 0..<count {
                    let index = begin + j
                    grain[j] = (index >= 0 && index < sourceFrames) ? source[2 * index + channel] * w[j] : 0
                }
            }
            vDSP_vadd(ola, 1, grain, 1, ola, 1, vDSP_Length(count))
        }
    }

    // MARK: - Waveform-similarity search

    /// Picks the grain start in `nominal - radius ... nominal + radius` whose first `hopFrames` best match
    /// `source[target ..< target + hopFrames]` (the natural continuation of the previous grain).
    private func bestStart(source: UnsafePointer<Float>, sourceFrames: Int, nominal: Int, target: Int) -> Int {
        let base = nominal - radius
        fetchMono(source: source, sourceFrames: sourceFrames, from: base, count: candLength, into: candMono)
        fetchMono(source: source, sourceFrames: sourceFrames, from: target, count: h, into: targetMono)

        // 4x decimation by block averaging (also a crude low-pass for the coarse search).
        let q: Float = 1.0 / Float(decimation)
        for i in 0..<cand4Length {
            let k = i * decimation
            cand4[i] = (candMono[k] + candMono[k + 1] + candMono[k + 2] + candMono[k + 3]) * q
        }
        for i in 0..<target4Length {
            let k = i * decimation
            target4[i] = (targetMono[k] + targetMono[k + 1] + targetMono[k + 2] + targetMono[k + 3]) * q
        }

        var targetEnergy: Float = 0
        vDSP_svesq(target4, 1, &targetEnergy, vDSP_Length(target4Length))
        guard targetEnergy > 1e-12 else { return nominal }   // silent continuation: nothing to align to

        // Coarse pass.
        let coarseSteps = (2 * radius) / decimation
        var energy: Float = 0
        vDSP_svesq(cand4, 1, &energy, vDSP_Length(target4Length))
        var bestScore = -Float.greatestFiniteMagnitude
        var bestCoarse = coarseSteps / 2
        let radiusF = Float(radius)
        for step in 0...coarseSteps {
            if step > 0 {
                let leaving = cand4[step - 1]
                let entering = cand4[step - 1 + target4Length]
                energy = max(0, energy - leaving * leaving + entering * entering)
            }
            var dot: Float = 0
            vDSP_dotpr(target4, 1, cand4 + step, 1, &dot, vDSP_Length(target4Length))
            let distance = abs(Float(step * decimation) - radiusF) / radiusF
            let score = dot / sqrtf(energy + 1e-9) - 0.002 * distance
            if score > bestScore { bestScore = score; bestCoarse = step }
        }

        // Fine pass around the coarse winner, at full rate.
        var best = bestCoarse * decimation
        var fineBest = -Float.greatestFiniteMagnitude
        let lower = max(0, bestCoarse * decimation - decimation + 1)
        let upper = min(2 * radius, bestCoarse * decimation + decimation - 1)
        if lower <= upper {
            for offset in lower...upper {
                var dot: Float = 0
                var energyFull: Float = 0
                vDSP_dotpr(targetMono, 1, candMono + offset, 1, &dot, vDSP_Length(h))
                vDSP_svesq(candMono + offset, 1, &energyFull, vDSP_Length(h))
                let distance = abs(Float(offset) - radiusF) / radiusF
                let score = dot / sqrtf(energyFull + 1e-9) - 0.002 * distance
                if score > fineBest { fineBest = score; best = offset }
            }
        }
        return base + best
    }

    /// Mono mix `(L + R) / 2` of `count` source frames from `from` (silence outside the clip).
    private func fetchMono(source: UnsafePointer<Float>, sourceFrames: Int, from: Int, count: Int,
                           into out: UnsafeMutablePointer<Float>) {
        if from >= 0 && from + count <= sourceFrames {
            vDSP_vadd(source + 2 * from, 2, source + 2 * from + 1, 2, out, 1, vDSP_Length(count))
            var half: Float = 0.5
            vDSP_vsmul(out, 1, &half, out, 1, vDSP_Length(count))
        } else {
            for i in 0..<count {
                let index = from + i
                out[i] = (index >= 0 && index < sourceFrames)
                    ? 0.5 * (source[2 * index] + source[2 * index + 1]) : 0
            }
        }
    }
}
