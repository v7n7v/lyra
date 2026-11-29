import Foundation
import LyraCore

/// Integrated loudness per ITU-R BS.1770-4 / EBU R128 (offline, whole-track).
///
/// Pipeline: K-weighting (stage 1 high-shelf "pre-filter" + stage 2 RLB high-pass),
/// mean-square per 400 ms block with 75 % overlap (100 ms step), channel-summed
/// (L and R both weight 1.0), absolute gate at -70 LUFS, relative gate 10 LU below
/// the absolute-gated mean. Sample peak is reported in dBFS.
///
/// Alongside loudness it finds the track's audible range (M6, silence trim): the first and last moment
/// the louder channel's 50 ms RMS is above -60 dBFS, ignoring isolated blips shorter than 100 ms.
///
/// Level reference (useful when writing tests): a full-scale 1 kHz sine in ONE
/// channel measures -3.01 LUFS; the same sine in both channels (L = R) measures
/// 0 LUFS, because BS.1770 sums the channel powers.
public enum LoudnessMeter {
    /// - Parameters:
    ///   - interleaved: stereo samples `L0 R0 L1 R1 …`.
    ///   - frameCount: number of stereo frames to analyze (clamped to what `interleaved` holds).
    ///   - sampleRate: Hz. The standard's 48 kHz coefficients are used verbatim at 48 kHz;
    ///     other rates get the same filters redesigned via the bilinear transform.
    /// - Returns: integrated loudness (floored at -70 LUFS for silent input) and the sample peak.
    public static func measure(interleaved: [Float], frameCount: Int, sampleRate: Double) -> LoudnessInfo {
        let frames = max(0, min(frameCount, interleaved.count / 2))
        guard frames > 0, sampleRate > 0, sampleRate.isFinite else {
            return LoudnessInfo(integratedLUFS: silenceFloorLUFS, peakDBFS: peakFloorDBFS)
        }

        var shelfL = kWeightingStages(sampleRate: sampleRate).shelf
        var rlbL = kWeightingStages(sampleRate: sampleRate).highpass
        var shelfR = shelfL
        var rlbR = rlbL

        // 100 ms sub-blocks; a 400 ms gating block is four consecutive sub-blocks.
        let step = max(1, Int((0.1 * sampleRate).rounded()))
        let subCount = frames / step
        var subSums = [Double](repeating: 0, count: subCount)
        var peak: Float = 0
        var shortSum = 0.0   // used only when the whole input is shorter than one block

        // 10 ms hops of raw (unweighted) square sums per channel, for the audible-range search.
        let hopFrames = max(1, Int((audibleHopSeconds * sampleRate).rounded()))
        let hopCount = frames / hopFrames
        var hopL = [Double](repeating: 0, count: hopCount)
        var hopR = [Double](repeating: 0, count: hopCount)

        interleaved.withUnsafeBufferPointer { src in
            var sub = 0
            var inSub = 0
            var acc = 0.0
            var hop = 0
            var inHop = 0
            var accL = 0.0, accR = 0.0
            for i in 0..<frames {
                let l = src[2 * i], r = src[2 * i + 1]
                let la = abs(l), ra = abs(r)
                if la.isFinite, la > peak { peak = la }
                if ra.isFinite, ra > peak { peak = ra }
                let xl = l.isFinite ? Double(l) : 0
                let xr = r.isFinite ? Double(r) : 0
                let yl = rlbL.process(shelfL.process(xl))
                let yr = rlbR.process(shelfR.process(xr))
                let p = yl * yl + yr * yr
                shortSum += p
                acc += p
                accL += xl * xl
                accR += xr * xr
                inHop += 1
                if inHop == hopFrames {
                    if hop < hopCount { hopL[hop] = accL; hopR[hop] = accR }
                    hop += 1
                    inHop = 0
                    accL = 0
                    accR = 0
                }
                inSub += 1
                if inSub == step {
                    if sub < subCount { subSums[sub] = acc }
                    sub += 1
                    inSub = 0
                    acc = 0
                }
            }
        }

        var blockPowers: [Double] = []
        if subCount >= 4 {
            blockPowers.reserveCapacity(subCount - 3)
            let denom = Double(4 * step)
            var window = subSums[0] + subSums[1] + subSums[2] + subSums[3]
            blockPowers.append(window / denom)
            if subCount > 4 {
                for j in 4..<subCount {
                    window += subSums[j] - subSums[j - 4]
                    blockPowers.append(max(0, window) / denom)
                }
            }
        } else {
            // Shorter than 400 ms: one block over whatever exists.
            blockPowers.append(shortSum / Double(frames))
        }

        let peakDB = peak > 0 ? max(peakFloorDBFS, 20 * log10(Double(peak))) : peakFloorDBFS
        let range = audibleRange(hopSumsLeft: hopL, hopSumsRight: hopR, hopFrames: hopFrames, sampleRate: sampleRate,
                                 durationSeconds: Double(frames) / sampleRate)
        return LoudnessInfo(integratedLUFS: gatedIntegratedLUFS(blockPowers: blockPowers), peakDBFS: peakDB,
                            audibleStartSeconds: range?.start, audibleEndSeconds: range?.end)
    }

    // MARK: - Audible range (silence trim)

    /// Level (dBFS RMS of the louder channel over a 50 ms window) below which audio counts as silence.
    public static let audibleThresholdDBFS = -60.0
    /// Window length for the RMS test.
    static let audibleWindowSeconds = 0.05
    /// Hop between windows (the windows overlap by 40 ms).
    static let audibleHopSeconds = 0.01
    /// A loud stretch shorter than this is a blip (click, dither burst), not music.
    static let audibleMinimumRunSeconds = 0.1

    /// First and last moment the track is audible, or nil when no stretch qualifies (silent or all blips).
    ///
    /// A 50 ms window (evaluated every 10 ms) is loud when the louder channel's RMS is above -60 dBFS. A run
    /// of loud windows counts when it covers at least 100 ms of sound: a lone sound lasting `d` seconds
    /// lights up `d + 40 ms` worth of window positions, so the run must span `100 ms + 40 ms` of positions.
    /// `start` is the start of the first qualifying run's first window, `end` the end of the last run's last
    /// window (each within 50 ms of the true edge), clamped to the track.
    static func audibleRange(hopSumsLeft: [Double], hopSumsRight: [Double], hopFrames: Int, sampleRate: Double,
                             durationSeconds: Double) -> (start: Double, end: Double)? {
        let hopSeconds = Double(hopFrames) / sampleRate
        let windowHops = max(1, Int((audibleWindowSeconds / hopSeconds).rounded()))
        let count = min(hopSumsLeft.count, hopSumsRight.count)
        guard count >= windowHops, hopFrames > 0, sampleRate > 0 else { return nil }
        let minRun = max(1, Int(((audibleMinimumRunSeconds + audibleWindowSeconds - hopSeconds) / hopSeconds).rounded()))
        let threshold = pow(10.0, audibleThresholdDBFS / 10.0)          // mean square
        let denom = Double(windowHops * hopFrames)

        var sumL = 0.0, sumR = 0.0
        for i in 0..<windowHops { sumL += hopSumsLeft[i]; sumR += hopSumsRight[i] }
        var first: Int?
        var lastEnd: Int?
        var runStart: Int?
        let windows = count - windowHops + 1
        for w in 0..<windows {
            if w > 0 {
                // Recompute exactly (a handful of adds) so the rolling sum cannot drift over a long track.
                sumL = 0; sumR = 0
                for k in w..<(w + windowHops) { sumL += hopSumsLeft[k]; sumR += hopSumsRight[k] }
            }
            let loud = max(sumL, sumR) / denom > threshold
            if loud {
                if runStart == nil { runStart = w }
            }
            if let start = runStart, !loud || w == windows - 1 {
                let endWindow = loud ? w : w - 1
                if endWindow - start + 1 >= minRun {
                    if first == nil { first = start }
                    lastEnd = endWindow
                }
                runStart = nil
            }
        }
        guard let first, let lastEnd else { return nil }
        let start = Double(first) * hopSeconds
        let end = min(durationSeconds, Double(lastEnd + windowHops) * hopSeconds)
        return (max(0, start), max(start, end))
    }

    // MARK: - Gating

    static let silenceFloorLUFS = -70.0
    static let peakFloorDBFS = -120.0
    private static let lufsOffset = -0.691

    static func gatedIntegratedLUFS(blockPowers: [Double]) -> Double {
        // Absolute gate: block loudness > -70 LUFS  <=>  power > 10^((-70 + 0.691) / 10).
        let absThreshold = pow(10.0, (silenceFloorLUFS - lufsOffset) / 10.0)
        var sumAbs = 0.0
        var countAbs = 0
        for z in blockPowers where z > absThreshold {
            sumAbs += z
            countAbs += 1
        }
        guard countAbs > 0 else { return silenceFloorLUFS }

        // Relative gate: 10 LU below the loudness of the absolute-gated blocks.
        let relThreshold = (sumAbs / Double(countAbs)) * 0.1   // -10 LU == x0.1 in power
        var sumRel = 0.0
        var countRel = 0
        for z in blockPowers where z > absThreshold && z > relThreshold {
            sumRel += z
            countRel += 1
        }
        guard countRel > 0 else { return silenceFloorLUFS }
        let lufs = lufsOffset + 10 * log10(sumRel / Double(countRel))
        return max(silenceFloorLUFS, lufs)
    }

    // MARK: - K-weighting

    /// Direct-form-II-transposed biquad in Double (the 38 Hz high-pass needs the headroom).
    struct Biquad {
        var b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        var z1 = 0.0, z2 = 0.0

        init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
            self.b0 = b0; self.b1 = b1; self.b2 = b2; self.a1 = a1; self.a2 = a2
        }

        @inline(__always)
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        /// Magnitude response in dB at `frequency` Hz (test/diagnostic helper).
        func magnitudeDB(at frequency: Double, sampleRate: Double) -> Double {
            let w = 2 * Double.pi * frequency / sampleRate
            let c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w)
            let nr = b0 + b1 * c1 + b2 * c2, ni = -(b1 * s1 + b2 * s2)
            let dr = 1 + a1 * c1 + a2 * c2, di = -(a1 * s1 + a2 * s2)
            let mag = sqrt((nr * nr + ni * ni) / (dr * dr + di * di))
            return 20 * log10(mag)
        }
    }

    /// The two BS.1770-4 K-weighting stages for `sampleRate`.
    static func kWeightingStages(sampleRate: Double) -> (shelf: Biquad, highpass: Biquad) {
        if sampleRate == 48000 {
            // Coefficients printed in ITU-R BS.1770-4 (Tables 1 and 2) for 48 kHz.
            return (
                Biquad(b0: 1.53512485958697, b1: -2.69169618940638, b2: 1.19839281085285,
                       a1: -1.69065929318241, a2: 0.73248077421585),
                Biquad(b0: 1.0, b1: -2.0, b2: 1.0, a1: -1.99004745483398, a2: 0.99007225036621)
            )
        }
        return designKWeighting(sampleRate: sampleRate)
    }

    /// Bilinear-transform design that reproduces the standard 48 kHz coefficients
    /// (verified in tests) and extends the same analog prototypes to other rates.
    static func designKWeighting(sampleRate fs: Double) -> (shelf: Biquad, highpass: Biquad) {
        // Stage 1: high shelf, +4 dB, f0 ~ 1682 Hz.
        let g = 3.999843853973347, q1 = 0.7071752369554196, f1 = 1681.974450955533
        let k1 = tan(Double.pi * f1 / fs)
        let vh = pow(10.0, g / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1 + k1 / q1 + k1 * k1
        let shelf = Biquad(
            b0: (vh + vb * k1 / q1 + k1 * k1) / a0,
            b1: 2 * (k1 * k1 - vh) / a0,
            b2: (vh - vb * k1 / q1 + k1 * k1) / a0,
            a1: 2 * (k1 * k1 - 1) / a0,
            a2: (1 - k1 / q1 + k1 * k1) / a0)

        // Stage 2: RLB high-pass, f0 ~ 38 Hz.
        let q2 = 0.5003270373238773, f2 = 38.13547087602444
        let k2 = tan(Double.pi * f2 / fs)
        let d0 = 1 + k2 / q2 + k2 * k2
        let highpass = Biquad(b0: 1, b1: -2, b2: 1,
                              a1: 2 * (k2 * k2 - 1) / d0,
                              a2: (1 - k2 / q2 + k2 * k2) / d0)
        return (shelf, highpass)
    }
}
