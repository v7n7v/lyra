import Foundation
import Synchronization

/// Streaming integrated loudness (ITU-R BS.1770-4) plus sample peak, for a stream deck (M6).
///
/// Same measurement as `LoudnessMeter.measure` (K-weighting, 400 ms blocks with 75 % overlap, absolute gate at
/// -70 LUFS, relative gate 10 LU below the absolute-gated mean) but incremental and bounded in memory: block
/// loudnesses go into a fixed 0.1 LU histogram instead of an ever-growing array, so a deck can be measured for
/// hours without allocating.
///
/// Threading:
/// - `process` runs on the audio render thread: no locks, no allocation, no Objective-C. All storage is allocated
///   in `init`. It publishes a snapshot through a sequence-locked set of atomics after every 100 ms.
/// - `snapshot` can be read from any thread without blocking the render thread (it retries on a torn read).
/// - `reset` can be called from any thread: it only raises a flag that the render thread honours at its next
///   block, and readers see "no measurement" immediately.
public final class LiveLoudnessMeter: @unchecked Sendable {
    /// What a reader sees.
    public struct Snapshot: Equatable, Sendable {
        /// Gated integrated loudness so far.
        public var lufs: Double
        /// Sample peak since the last reset, dBFS (pre-trim, as measured).
        public var peakDBFS: Double
        /// Seconds of program material measured: the audio that passed the absolute gate (silence and a paused
        /// deck do not count).
        public var seconds: Double
    }

    // Histogram of block loudness: 0.1 LU bins from -70 LUFS up to +10 LUFS.
    static let binWidth = 0.1
    static let floorLUFS = -70.0
    static let binCount = 800
    private static let lufsOffset = -0.691

    private let sampleRate: Double
    private let subBlockFrames: Int   // 100 ms

    // Render-thread state (touched only by `process`, and by `clearState` which it calls).
    private var shelfL: LoudnessMeter.Biquad
    private var rlbL: LoudnessMeter.Biquad
    private var shelfR: LoudnessMeter.Biquad
    private var rlbR: LoudnessMeter.Biquad
    private let subSums: UnsafeMutablePointer<Double>      // ring of the last 4 sub-block power sums
    private var subWrite = 0
    private var subCompleted = 0
    private var inSub = 0
    private var acc = 0.0
    private let binSum: UnsafeMutablePointer<Double>       // summed block power per bin
    private let binCountStore: UnsafeMutablePointer<UInt32>
    private var gatedBlocks = 0
    private var gatedPowerSum = 0.0
    private var peak: Float = 0

    // Cross-thread.
    /// Reset handshake: `reset()` bumps `requestedGen`; the render thread clears its state, publishes the zeroed
    /// snapshot and only then sets `handledGen = requestedGen`. Readers see "no measurement" while they differ.
    private let requestedGen = Atomic<UInt64>(0)
    private let handledGen = Atomic<UInt64>(0)
    private let sequence = Atomic<UInt64>(0)
    private let publishedLUFS = Atomic<UInt64>(0)
    private let publishedPeak = Atomic<UInt64>(0)
    private let publishedSeconds = Atomic<UInt64>(0)

    public init(sampleRate: Double = 48_000) {
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
        self.sampleRate = rate
        subBlockFrames = max(1, Int((0.1 * rate).rounded()))
        let stages = LoudnessMeter.kWeightingStages(sampleRate: rate)
        shelfL = stages.shelf
        rlbL = stages.highpass
        shelfR = stages.shelf
        rlbR = stages.highpass
        subSums = .allocate(capacity: 4)
        subSums.initialize(repeating: 0, count: 4)
        binSum = .allocate(capacity: Self.binCount)
        binSum.initialize(repeating: 0, count: Self.binCount)
        binCountStore = .allocate(capacity: Self.binCount)
        binCountStore.initialize(repeating: 0, count: Self.binCount)
        publish(lufs: Self.floorLUFS, peak: -120, seconds: 0)
    }

    deinit {
        subSums.deallocate()
        binSum.deallocate()
        binCountStore.deallocate()
    }

    // MARK: Reader API

    /// The current measurement, or nil when nothing has been measured since the last reset (or the deck only
    /// delivered silence).
    public var snapshot: Snapshot? {
        // A pending reset hides everything published before it, even though the render thread has not run yet.
        let handled = handledGen.load(ordering: .acquiring)
        if requestedGen.load(ordering: .acquiring) != handled { return nil }
        for _ in 0..<8 {
            let before = sequence.load(ordering: .acquiring)
            if before & 1 == 1 { continue }   // a write is in progress
            let lufs = Double(bitPattern: publishedLUFS.load(ordering: .relaxed))
            let peak = Double(bitPattern: publishedPeak.load(ordering: .relaxed))
            let seconds = Double(bitPattern: publishedSeconds.load(ordering: .relaxed))
            atomicMemoryFence(ordering: .acquiring)   // the data loads above complete before the re-check below
            if sequence.load(ordering: .relaxed) == before {
                // A reset requested while we read: the data may belong to the previous track.
                if requestedGen.load(ordering: .acquiring) != handled { return nil }
                return seconds > 0 ? Snapshot(lufs: lufs, peakDBFS: peak, seconds: seconds) : nil
            }
        }
        return nil
    }

    /// Discards everything measured (a new track loaded). Safe from any thread.
    public func reset() {
        requestedGen.wrappingAdd(1, ordering: .acquiringAndReleasing)
    }

    // MARK: Render thread

    /// Feeds one block of the deck's audio. Real-time safe.
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        let requested = requestedGen.load(ordering: .acquiring)
        if requested != handledGen.load(ordering: .relaxed) {
            clearState()   // publishes the zeroed snapshot first
            handledGen.store(requested, ordering: .releasing)
        }
        guard frameCount > 0 else { return }
        // Hot-loop state lives in locals (no exclusivity checks per sample) and is written back at the end.
        var shelfL = self.shelfL, rlbL = self.rlbL, shelfR = self.shelfR, rlbR = self.rlbR
        var peak = self.peak
        var acc = self.acc
        var inSub = self.inSub
        var publishNeeded = false
        for i in 0..<frameCount {
            let l = left[i], r = right[i]
            let la = abs(l), ra = abs(r)
            if la.isFinite, la > peak { peak = la }
            if ra.isFinite, ra > peak { peak = ra }
            let xl = l.isFinite ? Double(l) : 0
            let xr = r.isFinite ? Double(r) : 0
            let yl = rlbL.process(shelfL.process(xl))
            let yr = rlbR.process(shelfR.process(xr))
            acc += yl * yl + yr * yr
            inSub += 1
            if inSub == subBlockFrames {
                completeSubBlock(sum: acc)
                acc = 0
                inSub = 0
                publishNeeded = true
            }
        }
        self.shelfL = shelfL; self.rlbL = rlbL; self.shelfR = shelfR; self.rlbR = rlbR
        self.peak = peak
        self.acc = acc
        self.inSub = inSub
        if publishNeeded { publishCurrent() }
    }

    /// One 100 ms step: feeds the 400 ms block that ends here into the histogram.
    private func completeSubBlock(sum: Double) {
        subSums[subWrite & 3] = sum
        subWrite &+= 1
        subCompleted += 1
        guard subCompleted >= 4 else { return }
        let power = (subSums[0] + subSums[1] + subSums[2] + subSums[3]) / Double(4 * subBlockFrames)
        guard power > 0 else { return }
        let lufs = Self.lufsOffset + 10 * log10(power)
        guard lufs > Self.floorLUFS else { return }   // absolute gate
        let index = min(Self.binCount - 1, max(0, Int((lufs - Self.floorLUFS) / Self.binWidth)))
        binSum[index] += power
        binCountStore[index] &+= 1
        gatedBlocks += 1
        gatedPowerSum += power
    }

    private func publishCurrent() {
        guard gatedBlocks > 0 else {
            publish(lufs: Self.floorLUFS, peak: peakDB(), seconds: 0)
            return
        }
        // Relative gate: 10 LU below the loudness of the absolute-gated blocks. Bins whose lower edge is at or
        // above it count.
        let mean = gatedPowerSum / Double(gatedBlocks)
        let relativeLUFS = Self.lufsOffset + 10 * log10(mean) - 10
        let first = min(Self.binCount, max(0, Int(((relativeLUFS - Self.floorLUFS) / Self.binWidth).rounded(.up))))
        var sum = 0.0
        var count = 0
        var bin = first
        while bin < Self.binCount {
            sum += binSum[bin]
            count += Int(binCountStore[bin])
            bin += 1
        }
        let lufs = count > 0 ? Self.lufsOffset + 10 * log10(sum / Double(count)) : Self.floorLUFS
        // Each counted block advances the clock by one 100 ms step.
        publish(lufs: max(Self.floorLUFS, lufs), peak: peakDB(), seconds: Double(gatedBlocks) * 0.1)
    }

    private func peakDB() -> Double {
        peak > 0 ? max(-120, 20 * log10(Double(peak))) : -120
    }

    private func clearState() {
        let stages = LoudnessMeter.kWeightingStages(sampleRate: sampleRate)
        shelfL = stages.shelf
        rlbL = stages.highpass
        shelfR = stages.shelf
        rlbR = stages.highpass
        for i in 0..<4 { subSums[i] = 0 }
        subWrite = 0
        subCompleted = 0
        inSub = 0
        acc = 0
        for i in 0..<Self.binCount {
            binSum[i] = 0
            binCountStore[i] = 0
        }
        gatedBlocks = 0
        gatedPowerSum = 0
        peak = 0
        publish(lufs: Self.floorLUFS, peak: -120, seconds: 0)
    }

    /// Sequence-locked write (single writer): odd while in progress.
    private func publish(lufs: Double, peak: Double, seconds: Double) {
        let start = sequence.load(ordering: .relaxed)
        sequence.store(start | 1, ordering: .relaxed)
        atomicMemoryFence(ordering: .releasing)   // the odd marker is visible before any data store below
        publishedLUFS.store(lufs.bitPattern, ordering: .relaxed)
        publishedPeak.store(peak.bitPattern, ordering: .relaxed)
        publishedSeconds.store(seconds.bitPattern, ordering: .relaxed)
        sequence.store((start | 1) &+ 1, ordering: .releasing)
    }
}

// MARK: - First-play trim correction

/// The pure part of the "first-play correction" (M6): while a stream plays with no stored loudness, nudge its
/// trim toward the loudness target, slowly and within bounds. The app decides when to call it.
public enum LiveLoudnessTrim {
    /// Seconds of measured program material before the correction starts.
    public static let startAfterSeconds = 15.0
    /// Seconds of measured material before the loudness is stored for the track.
    public static let recordAfterSeconds = 30.0
    /// Fastest the trim may move.
    public static let maxRateDBPerSecond = 0.5
    /// The correction never goes beyond this many dB either way.
    public static let limitDB = 6.0

    /// Trim that would bring `measuredLUFS` to `targetLUFS`, within ±`limitDB`.
    public static func targetTrim(measuredLUFS: Double, targetLUFS: Double) -> Double {
        guard measuredLUFS.isFinite, targetLUFS.isFinite else { return 0 }
        return min(limitDB, max(-limitDB, targetLUFS - measuredLUFS))
    }

    /// The next trim value: `current` moved toward `target` by at most `maxRateDBPerSecond * dt`.
    public static func nextTrim(current: Double, target: Double, dt: Double) -> Double {
        let step = maxRateDBPerSecond * min(max(0, dt), 1)
        return current + min(step, max(-step, target - current))
    }
}
