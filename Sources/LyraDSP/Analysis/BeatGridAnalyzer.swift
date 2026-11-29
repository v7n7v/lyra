#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore

// Offline beat-grid analysis for whole decoded tracks (WP1).
//
// Pipeline:
//   1. Kick-weighted log-energy flux at a 256-sample hop (`HopEnergies`).
//   2. Tempo: autocorrelation over 85...175 BPM with harmonic enhancement, then a
//      comb (harmonic-sum spectrum) refinement over ±1 BPM in 0.01 BPM steps.
//   3. Beats: Ellis-style dynamic-programming beat tracker (onset strength minus a
//      log-tempo-deviation penalty), refined to sub-hop precision.
//   4. Grid: least-squares line through the strong tracked beats gives the BPM;
//      `beatTimes` is populated only when those beats deviate persistently (> 15 ms,
//      averaged over ±8 beats) from the line. For a constant grid the first beat is
//      the global phase maximizing summed onset strength at offset + k * period.
//   5. Downbeat: low-band accent per beat-in-bar plus the dominant arrangement-change peaks.
//   6. Confidence: autocorrelation prominence x chance-corrected fraction of beats that
//      carry an onset (best 70% of 8-beat blocks).
//
// Everything here runs on background threads; none of it is render-thread code.

public enum BeatGridAnalyzer {
    /// Mono float samples of the whole track.
    public static func analyze(mono: [Float], sampleRate: Double) -> BeatGrid? {
        analyzeWithDiagnostics(mono: mono, sampleRate: sampleRate)?.grid
    }

    /// Confidence ingredients, exposed to tests.
    struct Diagnostics {
        var tempoPeak: Float
        var prominence: Double
        var consistency: Double
    }

    static func analyzeWithDiagnostics(mono: [Float], sampleRate: Double) -> (grid: BeatGrid, diagnostics: Diagnostics)? {
        guard sampleRate >= 8_000, mono.count >= Int(minimumSeconds * sampleRate) else { return nil }
        guard let env = HopEnergies(mono: mono, sampleRate: sampleRate),
              let onset = env.onsetStrength() else { return nil }
        let hopSeconds = env.hopSeconds
        let duration = Double(mono.count) / sampleRate

        guard let tempo = estimateTempo(onset: onset, hopSeconds: hopSeconds) else { return nil }
        let periodHops = 60.0 / tempo.bpm / hopSeconds
        let local = smoothedForTracking(onset)
        guard let chain = trackBeats(local: local, periodHops: periodHops), chain.positions.count >= 8 else { return nil }
        let chainSeconds = chain.positions.map { ($0 + onsetTimeOffsetHops) * hopSeconds }
        guard var fit = fitBeats(chainSeconds: chainSeconds, strengths: chain.strengths,
                                 nominalPeriod: 60.0 / tempo.bpm, duration: duration) else { return nil }

        if !fit.drifts {
            // Constant tempo: the tracker's slope is precise, but its phase is a greedy local
            // choice. Re-derive the phase globally: the offset whose beat lattice collects
            // the most onset strength over the whole track.
            let period = 60.0 / fit.bpm
            let phaseHops = foldedPhase(onset: onset, periodHops: period / hopSeconds)
            var start = (phaseHops + onsetTimeOffsetHops) * hopSeconds
            start = start.truncatingRemainder(dividingBy: period)
            if start < 0 { start += period }
            var beats: [Double] = []
            var t = start
            while t < duration { beats.append(t); t += period }
            if beats.count >= 8 { fit.beatTimes = beats }
        }

        let phase = estimateDownbeatPhase(env: env, beatTimes: fit.beatTimes, beatsPerBar: 4)
        let consistency = phaseConsistency(onset: onset, env: env, beatTimes: fit.beatTimes)
        let prominence = clamp01((Double(tempo.peak) - prominenceFloor) / (prominenceFull - prominenceFloor))
        let confidence = prominence * consistency

        let grid = BeatGrid(bpm: fit.bpm, firstBeatSeconds: fit.beatTimes[0], beatsPerBar: 4, downbeatPhase: phase,
                            confidence: confidence, beatTimes: fit.drifts ? fit.beatTimes : nil)
        // No evidence of a beat at all (noise, a steady tone, ambient drone): report no grid.
        guard confidence >= minimumReportedConfidence else { return nil }
        return (grid, Diagnostics(tempoPeak: tempo.peak, prominence: prominence, consistency: consistency))
    }

    // MARK: - Tunables

    static let minimumSeconds = 8.0
    /// Grids with less confidence than this carry no beat evidence at all and are not returned.
    static let minimumReportedConfidence = 0.02
    static let minTempo = 85.0
    static let maxTempo = 175.0
    /// Tracker tightness (Ellis 2007): weight of the tempo-deviation penalty.
    static let trackerTightness = 2000.0
    /// Position of an onset inside its hop, as a fraction of the hop. The flux at hop h
    /// reports energy that arrived during hop h (half a hop on average), minus the
    /// delay the low-pass and peak follower add before the rise registers. Calibrated on
    /// synthetic kicks with a 0.5 ms attack and on Apple Loops drum tracks, where it puts
    /// the first beat within a few milliseconds of the true onset (≤ 1 ms synthetic, ≤ 6 ms on the loops).
    static let onsetTimeOffsetHops = 0.0
    /// A constant grid is replaced by explicit `beatTimes` when tracked beats deviate
    /// from it by more than this (seconds).
    static let driftThreshold = 0.015
    /// Normalized autocorrelation mapped to prominence 0 at `prominenceFloor`, 1 at `prominenceFull`.
    static let prominenceFloor = 0.08
    static let prominenceFull = 0.40

    // MARK: - Tempo

    struct TempoEstimate {
        var bpm: Double
        /// Normalized (r[0] = 1) smoothed autocorrelation at the chosen lag or its 2x / 4x multiple (whichever is strongest).
        var peak: Float
    }

    static func estimateTempo(onset: [Float], hopSeconds: Double) -> TempoEstimate? {
        let n = onset.count
        let lagMin = max(2, Int((60.0 / (maxTempo * 1.02) / hopSeconds).rounded(.down)))
        let lagMax = Int((60.0 / (minTempo * 0.98) / hopSeconds).rounded(.up))
        let needed = 4 * lagMax + 4
        guard n > 2 * needed, lagMax > lagMin + 2 else { return nil }

        // Local-mean-removed copy for correlation: slow level changes (swells, breakdowns)
        // are strongly self-similar at any lag and would masquerade as periodicity.
        let centered = removeLocalMean(onset, window: max(8, Int((0.5 / hopSeconds).rounded())))
        let r = normalizedAutocorrelation(centered, maxLag: needed)
        guard r.count == needed + 1 else { return nil }

        // 3-tap smoothing tolerates hop quantization of the beat period.
        var smooth = [Float](repeating: 0, count: needed + 1)
        for l in 1..<needed { smooth[l] = 0.25 * r[l - 1] + 0.5 * r[l] + 0.25 * r[l + 1] }

        func neighbourhoodMax(_ centre: Int, _ radius: Int) -> Float {
            var best: Float = -.greatestFiniteMagnitude
            for l in max(1, centre - radius)...min(needed - 1, centre + radius) { best = max(best, smooth[l]) }
            return best
        }

        var bestLag = lagMin
        var bestScore = -Float.greatestFiniteMagnitude
        for lag in lagMin...lagMax {
            let bpm = 60.0 / (Double(lag) * hopSeconds)
            let octaves = log2(bpm / 125.0) / 0.65
            let prior = Float(exp(-0.5 * octaves * octaves))
            let score = (smooth[lag] + 0.5 * neighbourhoodMax(2 * lag, 1) + 0.25 * neighbourhoodMax(4 * lag, 2)) * prior
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        // Prominence uses the strongest of beat / 2-beat / bar-level correlation: patterns
        // with a 2- or 4-beat accent structure correlate better at the longer lags.
        let peak = max(smooth[bestLag], neighbourhoodMax(2 * bestLag, 1), neighbourhoodMax(4 * bestLag, 2))
        guard peak > 0 else { return nil }

        // Parabolic interpolation for a sub-hop lag.
        let left = smooth[bestLag - 1], centre = smooth[bestLag], right = smooth[bestLag + 1]
        let denominator = left - 2 * centre + right
        let offset = denominator < 0 ? Double(0.5 * (left - right) / denominator) : 0
        let lagFine = Double(bestLag) + max(-0.5, min(0.5, offset))
        let coarseBPM = 60.0 / (lagFine * hopSeconds)

        let refined = combRefine(centered, hopSeconds: hopSeconds, around: coarseBPM)
        return TempoEstimate(bpm: refined, peak: peak)
    }

    /// Subtracts a centred moving average of `window` samples (edges use the available samples).
    static func removeLocalMean(_ x: [Float], window: Int) -> [Float] {
        let n = x.count
        var prefix = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + Double(x[i]) }
        let half = window / 2
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let lo = max(0, i - half), hi = min(n, i + half + 1)
            out[i] = x[i] - Float((prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        return out
    }

    /// Unbiased autocorrelation normalized so r[0] = 1, lags 0...maxLag.
    static func normalizedAutocorrelation(_ x: [Float], maxLag: Int) -> [Float] {
        let n = x.count
        var out = [Float](repeating: 0, count: maxLag + 1)
        x.withUnsafeBufferPointer { p in
            guard let base = p.baseAddress else { return }
            var r0: Float = 0
            vDSP_dotpr(base, 1, base, 1, &r0, vDSP_Length(n))
            guard r0 > 0 else { return }
            let norm = r0 / Float(n)
            for lag in 0...maxLag where n - lag > 1 {
                var d: Float = 0
                vDSP_dotpr(base, 1, base + lag, 1, &d, vDSP_Length(n - lag))
                out[lag] = d / Float(n - lag) / norm
            }
        }
        return out
    }

    /// Comb refinement: evaluates a weighted harmonic sum of the onset-envelope
    /// magnitude spectrum for every 0.01 BPM in ±1 BPM around `center`.
    static func combRefine(_ centered: [Float], hopSeconds: Double, around center: Double) -> Double {
        let n = centered.count
        var fftSize = 1 << 16
        while fftSize < 4 * n { fftSize <<= 1 }
        let magnitudes = magnitudeSpectrum(centered, fftSize: fftSize)
        guard magnitudes.count == fftSize / 2 else { return center }

        let binsPerBPM = hopSeconds * Double(fftSize) / 60.0     // spectrum bin per (1 BPM = 1/60 Hz)
        let weights: [Double] = [1.0, 0.6, 0.4]
        func magnitude(at position: Double) -> Double {
            let k = Int(position)
            guard k >= 1, k + 1 < magnitudes.count else { return 0 }
            let f = position - Double(k)
            return Double(magnitudes[k]) * (1 - f) + Double(magnitudes[k + 1]) * f
        }
        var bestBPM = center
        var bestScore = -Double.infinity
        for step in -100...100 {
            let bpm = center + Double(step) * 0.01
            guard bpm > 30 else { continue }
            var score = 0.0
            for (i, w) in weights.enumerated() { score += w * magnitude(at: Double(i + 1) * bpm * binsPerBPM) }
            if score > bestScore { bestScore = score; bestBPM = bpm }
        }
        return bestBPM
    }

    /// Magnitude spectrum of a Hann-windowed, zero-padded real signal (bins 0..<fftSize/2).
    static func magnitudeSpectrum(_ x: [Float], fftSize: Int) -> [Float] {
        let log2n = vDSP_Length(log2(Double(fftSize)).rounded())
        guard x.count <= fftSize, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        var windowed = [Float](repeating: 0, count: fftSize)
        var window = [Float](repeating: 0, count: x.count)
        vDSP_hann_window(&window, vDSP_Length(x.count), Int32(vDSP_HANN_NORM))
        vDSP_vmul(x, 1, window, 1, &windowed, 1, vDSP_Length(x.count))

        let half = fftSize / 2
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var magnitudes = [Float](repeating: 0, count: half)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }
        return magnitudes
    }

    // MARK: - Dynamic-programming beat tracking

    /// Light Gaussian smoothing so the tracker locks to the centre of an onset peak.
    static func smoothedForTracking(_ onset: [Float]) -> [Float] {
        let kernel: [Float] = [0.054, 0.244, 0.403, 0.244, 0.054]
        let n = onset.count
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var acc: Float = 0
            for k in 0..<5 {
                let j = i + k - 2
                if j >= 0 && j < n { acc += kernel[k] * onset[j] }
            }
            out[i] = acc
        }
        return out
    }

    /// Ellis (2007) beat tracking. Returns fractional hop positions of the beat chain and the
    /// smoothed onset strength found at each beat.
    static func trackBeats(local: [Float], periodHops p: Double) -> (positions: [Double], strengths: [Float])? {
        let n = local.count
        let dMin = max(1, Int((p * 0.5).rounded(.up)))
        let dMax = Int((p * 2.0).rounded(.down))
        guard p > 4, n > 4 * dMax else { return nil }

        var penalty = [Float](repeating: 0, count: dMax + 1)
        for d in dMin...dMax {
            let ratio = log(Double(d) / p)
            penalty[d] = Float(-trackerTightness * ratio * ratio)
        }
        var cumulative = [Float](repeating: 0, count: n)
        var back = [Int32](repeating: -1, count: n)

        local.withUnsafeBufferPointer { loc in
            penalty.withUnsafeBufferPointer { pen in
                cumulative.withUnsafeMutableBufferPointer { cum in
                    back.withUnsafeMutableBufferPointer { bk in
                        for t in 0..<n {
                            let hi = t - dMin
                            var best: Float = 0
                            var bestIndex: Int32 = -1
                            if hi >= 0 {
                                let lo = max(0, t - dMax)
                                for tau in lo...hi {
                                    let v = cum[tau] + pen[t - tau]
                                    if v > best { best = v; bestIndex = Int32(tau) }
                                }
                            }
                            cum[t] = loc[t] + best
                            bk[t] = bestIndex
                        }
                    }
                }
            }
        }

        // Last beat: final local maximum of the cumulative score above half the median
        // of all local maxima (handles silent or fading tails).
        var maxima: [Float] = []
        for t in 1..<(n - 1) where cumulative[t] >= cumulative[t - 1] && cumulative[t] >= cumulative[t + 1] {
            maxima.append(cumulative[t])
        }
        guard !maxima.isEmpty else { return nil }
        let threshold = 0.5 * maxima.sorted()[maxima.count / 2]
        var last = -1
        var t = n - 2
        while t >= 1 {
            if cumulative[t] >= cumulative[t - 1] && cumulative[t] >= cumulative[t + 1] && cumulative[t] >= threshold {
                last = t
                break
            }
            t -= 1
        }
        guard last > 0 else { return nil }

        var chain: [Int] = []
        var cursor = last
        while cursor >= 0 {
            chain.append(cursor)
            let b = Int(back[cursor])
            cursor = b
        }
        chain.reverse()

        // The tracker is free to squeeze extra beats onto stray onsets at the two ends of
        // the chain (nothing constrains the next/previous interval there); trim them.
        let tolerance = 0.12 * p
        while chain.count > 8, abs(Double(chain[chain.count - 1] - chain[chain.count - 2]) - p) > tolerance { chain.removeLast() }
        while chain.count > 8, abs(Double(chain[1] - chain[0]) - p) > tolerance { chain.removeFirst() }

        // Sub-hop refinement by parabolic interpolation of the smoothed onset peak.
        let positions: [Double] = chain.map { hop in
            guard hop >= 1, hop + 1 < n else { return Double(hop) }
            let a = local[hop - 1], b = local[hop], c = local[hop + 1]
            let d = a - 2 * b + c
            let offset = d < 0 ? Double(0.5 * (a - c) / d) : 0
            return Double(hop) + max(-0.5, min(0.5, offset))
        }
        return (positions, chain.map { local[$0] })
    }

    /// Phase (in hops, 0..<periodHops) maximizing the summed onset strength at phase + k * period.
    /// Onset values are folded into 1/8-hop bins with linear splitting, smoothed over ±1 hop,
    /// and the peak is refined by parabolic interpolation.
    static func foldedPhase(onset: [Float], periodHops: Double) -> Double {
        let binsPerHop = 8
        let bins = max(8, Int((periodHops * Double(binsPerHop)).rounded()))
        let binWidth = periodHops / Double(bins)
        var histogram = [Double](repeating: 0, count: bins)
        for (n, value) in onset.enumerated() where value > 0 {
            let position = (Double(n).truncatingRemainder(dividingBy: periodHops)) / binWidth
            let lower = Int(position)
            let fraction = position - Double(lower)
            histogram[lower % bins] += Double(value) * (1 - fraction)
            histogram[(lower + 1) % bins] += Double(value) * fraction
        }
        // Circular triangular smoothing, half-width one hop.
        let half = binsPerHop
        var smoothed = [Double](repeating: 0, count: bins)
        for b in 0..<bins {
            var acc = 0.0
            for k in -half...half {
                let weight = Double(half + 1 - abs(k))
                acc += weight * histogram[((b + k) % bins + bins) % bins]
            }
            smoothed[b] = acc
        }
        var best = 0
        for b in 1..<bins where smoothed[b] > smoothed[best] { best = b }
        let left = smoothed[(best + bins - 1) % bins], centre = smoothed[best], right = smoothed[(best + 1) % bins]
        let denominator = left - 2 * centre + right
        let offset = denominator < 0 ? max(-0.5, min(0.5, 0.5 * (left - right) / denominator)) : 0
        return (Double(best) + offset) * binWidth
    }

    // MARK: - Grid fitting

    struct BeatFit {
        var bpm: Double
        /// Beat times from the first beat at or after 0 s through the end of the track.
        var beatTimes: [Double]
        var drifts: Bool
    }

    /// Fits the tracked beats. Beats whose onset strength is under 35% of the chain median
    /// ("weak": a breakdown, a missing kick) follow the tracker's guess rather than evidence,
    /// so they take no part in the line fit or the drift decision, and in explicit `beatTimes`
    /// they are interpolated between the strong beats around them.
    static func fitBeats(chainSeconds times: [Double], strengths: [Float], nominalPeriod: Double,
                         duration: Double) -> BeatFit? {
        let count = times.count
        guard count >= 8, strengths.count == count, nominalPeriod > 0 else { return nil }

        // Integer beat index for every tracked beat (a skipped beat shows as a double interval).
        var index = [Int](repeating: 0, count: count)
        for i in 1..<count {
            index[i] = index[i - 1] + max(1, Int(((times[i] - times[i - 1]) / nominalPeriod).rounded()))
        }
        let medianStrength = strengths.sorted()[count / 2]
        let strong = (0..<count).filter { strengths[$0] >= 0.35 * medianStrength }
        guard strong.count >= 8 else { return nil }
        let m = strong.count

        func lineFit(_ values: [Double]) -> (a: Double, b: Double)? {
            var sx = 0.0, sy = 0.0, sxx = 0.0, sxy = 0.0
            for j in 0..<m {
                let x = Double(index[strong[j]]), y = values[j]
                sx += x; sy += y; sxx += x * x; sxy += x * y
            }
            let denom = Double(m) * sxx - sx * sx
            guard denom > 0 else { return nil }
            let slope = (Double(m) * sxy - sx * sy) / denom
            return ((sy - slope * sx) / Double(m), slope)
        }

        let strongTimes = strong.map { times[$0] }
        guard let first = lineFit(strongTimes), first.b > 0 else { return nil }
        let residual = (0..<m).map { strongTimes[$0] - (first.a + first.b * Double(index[strong[$0]])) }

        // Despike: an isolated beat that disagrees with its neighbours by > 12 ms is
        // a mis-tracked ghost onset, not tempo drift.
        var despiked = residual
        for j in 0..<m {
            let lo = max(0, j - 2), hi = min(m - 1, j + 2)
            let median = residual[lo...hi].sorted()[(hi - lo + 1) / 2]
            if abs(residual[j] - median) > 0.012 { despiked[j] = median }
        }
        let cleaned = (0..<m).map { first.a + first.b * Double(index[strong[$0]]) + despiked[$0] }
        guard let second = lineFit(cleaned), second.b > 0 else { return nil }

        // Persistent deviation: mean residual of the strong beats within ±8 beats against the
        // line. Syncopated patterns make the tracker wander within a bar or two; only a
        // sustained offset (tempo drift, a live player) survives that averaging.
        var drifts = false
        var lo = 0, hi = 0
        for j in 0..<m {
            while index[strong[lo]] < index[strong[j]] - 8 { lo += 1 }
            while hi + 1 < m && index[strong[hi + 1]] <= index[strong[j]] + 8 { hi += 1 }
            var acc = 0.0
            for q in lo...hi { acc += cleaned[q] - (second.a + second.b * Double(index[strong[q]])) }
            if abs(acc / Double(hi - lo + 1)) > driftThreshold { drifts = true; break }
        }

        if !drifts {
            let period = second.b
            var start = second.a.truncatingRemainder(dividingBy: period)
            if start < 0 { start += period }
            var beats: [Double] = []
            var t = start
            while t < duration { beats.append(t); t += period }
            guard beats.count >= 8 else { return nil }
            return BeatFit(bpm: 60.0 / period, beatTimes: beats, drifts: false)
        }

        // Explicit beats: strong beats as tracked, gaps (skipped or weak beats) interpolated.
        var byIndex: [Double] = []
        var cursor = 0
        for step in index[strong[0]]...index[strong[m - 1]] {
            while cursor + 1 < m && index[strong[cursor + 1]] <= step { cursor += 1 }
            if index[strong[cursor]] == step {
                byIndex.append(cleaned[cursor])
            } else {
                let next = cursor + 1
                let f = Double(step - index[strong[cursor]]) / Double(index[strong[next]] - index[strong[cursor]])
                byIndex.append(cleaned[cursor] + (cleaned[next] - cleaned[cursor]) * f)
            }
        }
        func meanInterval(_ slice: ArraySlice<Double>) -> Double {
            guard slice.count >= 2 else { return second.b }
            return (slice.last! - slice.first!) / Double(slice.count - 1)
        }
        let headInterval = meanInterval(byIndex.prefix(5))
        let tailInterval = meanInterval(byIndex.suffix(5))
        var head: [Double] = []
        var back = byIndex[0] - headInterval
        while back >= 0 && headInterval > 0.05 { head.append(back); back -= headInterval }
        var beats = Array(head.reversed()) + byIndex
        var forward = beats[beats.count - 1] + tailInterval
        while forward < duration && tailInterval > 0.05 { beats.append(forward); forward += tailInterval }
        beats = beats.filter { $0 >= 0 }
        guard beats.count >= 8 else { return nil }
        return BeatFit(bpm: 60.0 / second.b, beatTimes: beats, drifts: true)
    }

    // MARK: - Downbeat

    /// Phase (0..<beatsPerBar) of the first downbeat, counted from `beatTimes[0]`.
    /// Score per phase = low-band accent of its beats + arrangement-change peaks on its beats.
    static func estimateDownbeatPhase(env: HopEnergies, beatTimes: [Double], beatsPerBar: Int) -> Int {
        let beats = beatTimes.count
        guard beats >= 2 * beatsPerBar else { return 0 }
        let hopsPerSecond = env.sampleRate / Double(HopEnergies.hop)
        let hopIndex = beatTimes.map { Int(($0 * hopsPerSecond).rounded(.down)) }
        let count = env.count

        // Per-beat low accent (peak low-band energy just after the beat) and band levels.
        var accent = [Double](repeating: 0, count: beats)
        var levels = [[Double]](repeating: [0, 0, 0], count: beats)   // 0.5*ln energy: low, full, high
        for k in 0..<beats {
            let start = max(0, min(count - 1, hopIndex[k]))
            let end = max(start + 1, min(count, k + 1 < beats ? hopIndex[k + 1] : start + 1))
            var peak: Float = 0
            for h in max(0, start - 1)..<min(count, start + 9) { peak = max(peak, env.low[h]) }
            accent[k] = Double(peak)
            var lowMean: Float = 0, fullMean: Float = 0, highMean: Float = 0
            for h in start..<end { lowMean += env.low[h]; fullMean += env.full[h]; highMean += env.high[h] }
            let len = Float(end - start)
            levels[k] = [0.5 * log(1e-9 + Double(lowMean / len)),
                         0.5 * log(1e-9 + Double(fullMean / len)),
                         0.5 * log(1e-9 + Double(highMean / len))]
        }
        let meanAccent = max(1e-12, accent.reduce(0, +) / Double(beats))

        // Arrangement novelty: change of the 2-beat level before vs after each beat,
        // kept only where it is a local peak (so it votes for exactly one phase).
        var novelty = [Double](repeating: 0, count: beats)
        if beats > 4 {
            for k in 2..<(beats - 2) {
                var change = 0.0
                for band in 0..<3 {
                    let after = 0.5 * (levels[k][band] + levels[k + 1][band])
                    let before = 0.5 * (levels[k - 2][band] + levels[k - 1][band])
                    change += abs(after - before)
                }
                novelty[k] = change
            }
        }

        // Only the dominant arrangement changes vote: bar-to-bar pattern wobble produces many
        // small peaks on every phase and would drown the few real section boundaries.
        var strongestPeak = 0.0
        for k in 1..<max(1, beats - 1) where novelty[k] >= novelty[k - 1] && novelty[k] > novelty[k + 1] {
            strongestPeak = max(strongestPeak, novelty[k])
        }
        let peakFloor = max(0.15, 0.7 * strongestPeak)

        var accentSum = [Double](repeating: 0, count: beatsPerBar)
        var noveltySum = [Double](repeating: 0, count: beatsPerBar)
        var perPhase = [Double](repeating: 0, count: beatsPerBar)
        for k in 0..<beats {
            let phase = k % beatsPerBar
            accentSum[phase] += accent[k] / meanAccent - 1
            perPhase[phase] += 1
            let isPeak = k > 0 && k + 1 < beats && novelty[k] >= novelty[k - 1] && novelty[k] > novelty[k + 1]
            if isPeak && novelty[k] >= peakFloor { noveltySum[phase] += novelty[k] }
        }
        var bestPhase = 0
        var bestScore = -Double.infinity
        for phase in 0..<beatsPerBar where perPhase[phase] > 0 {
            let score = accentSum[phase] / perPhase[phase] + 0.5 * noveltySum[phase] / perPhase[phase]
            if score > bestScore + 1e-9 { bestScore = score; bestPhase = phase }
        }
        return bestPhase
    }

    // MARK: - Confidence

    /// Fraction of beats (excluding silent stretches; best 70% of 8-beat blocks) with a clear onset within ±30 ms,
    /// corrected for chance: the share of *any* position whose ±30 ms window holds such an
    /// onset is subtracted, so dense or random onset fields score ~0 while a steady pulse scores ~1.
    static func phaseConsistency(onset: [Float], env: HopEnergies, beatTimes: [Double]) -> Double {
        let count = onset.count
        guard count > 16, !beatTimes.isEmpty else { return 0 }
        let sorted = onset.sorted()
        let median = sorted[count / 2]
        let deviations = onset.map { abs($0 - median) }.sorted()
        let mad = deviations[count / 2]
        let p995 = sorted[min(count - 1, Int(Double(count) * 0.995))]
        let threshold = max(median + 4 * 1.4826 * mad, 0.2 * p995)

        let hopsPerSecond = env.sampleRate / Double(HopEnergies.hop)
        let window = Int((0.030 * hopsPerSecond).rounded())

        // Chance level: fraction of positions with an above-threshold onset inside the window.
        var above = [Int32](repeating: 0, count: count + 1)
        for i in 0..<count { above[i + 1] = above[i] + (onset[i] >= threshold ? 1 : 0) }
        func hasOnset(_ h: Int) -> Bool {
            let lo = max(0, h - window), hi = min(count - 1, h + window)
            return above[hi + 1] - above[lo] > 0
        }
        var chanceHits = 0
        for h in 0..<count where hasOnset(h) { chanceHits += 1 }
        let chance = Double(chanceHits) / Double(count)

        let meanFull = env.full.reduce(0, +) / Float(max(1, env.count))
        // Hit rate per block of 8 beats; the track is scored by its best 70% of blocks so a
        // breakdown or two (no kick, so no onset on the beat) doesn't sink a steady track.
        let blockBeats = 8
        var blockRates: [Double] = []
        var hits = 0
        var counted = 0
        func closeBlock() {
            if counted >= blockBeats / 2 { blockRates.append(Double(hits) / Double(counted)) }
            hits = 0
            counted = 0
        }
        for (i, t) in beatTimes.enumerated() {
            if i > 0 && i % blockBeats == 0 { closeBlock() }
            let h = Int((t * hopsPerSecond).rounded())
            guard h >= 0, h < count else { continue }
            let lo = max(0, h - window), hi = min(count - 1, h + window)
            // Skip stretches of digital silence: they carry no evidence either way.
            var energy: Float = 0
            for q in lo...hi { energy += env.full[q] }
            if energy / Float(hi - lo + 1) < 1e-3 * meanFull { continue }
            counted += 1
            if hasOnset(h) { hits += 1 }
        }
        closeBlock()
        guard !blockRates.isEmpty, chance < 0.95 else { return 0 }
        blockRates.sort(by: >)
        let used = max(1, Int((Double(blockRates.count) * 0.7).rounded(.up)))
        let fraction = blockRates.prefix(used).reduce(0, +) / Double(used)
        return clamp01((fraction - chance) / (1 - chance))
    }

    static func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }
}

// MARK: - Shared band energies

/// Per-hop mean-square energies of the analysis bands, shared by the beat grid
/// analyzer and the phrase detector.
struct HopEnergies {
    static let hop = 256
    /// Weight of the broadband flux relative to the low-band flux in the onset function.
    static let fullBandWeight: Float = 0.25

    let sampleRate: Double
    let count: Int
    /// Below ~140 Hz (two cascaded one-pole low-passes at 220 Hz), peak-held with a 20 ms release.
    let low: [Float]
    /// First-difference energy: emphasizes content above a few kHz (hats, air).
    let high: [Float]
    /// Broadband.
    let full: [Float]

    var hopSeconds: Double { Double(Self.hop) / sampleRate }

    /// Returns nil when the input is too short or (near-)silent.
    init?(mono: [Float], sampleRate: Double) {
        let hop = Self.hop
        let n = mono.count / hop
        guard n >= 64, sampleRate > 0 else { return nil }
        var lowOut = [Float](repeating: 0, count: n)
        var highOut = [Float](repeating: 0, count: n)
        var fullOut = [Float](repeating: 0, count: n)
        let alpha = Float(1 - exp(-2 * Double.pi * 220 / sampleRate))
        // Peak-hold follower on the squared low band: a sustained 40-100 Hz tone makes the
        // per-hop energy ripple at twice its frequency (aliased by the 188 Hz hop rate),
        // which would swamp the kick flux. Holding peaks (20 ms release) removes the ripple
        // but keeps the attack instantaneous.
        let release = Float(exp(-1 / (0.020 * sampleRate)))
        var s1: Float = 0, s2: Float = 0, follower: Float = 0
        var diff = [Float](repeating: 0, count: hop)
        let invHop = 1 / Float(hop)

        mono.withUnsafeBufferPointer { x in
            guard let base = x.baseAddress else { return }
            diff.withUnsafeMutableBufferPointer { d in
                for h in 0..<n {
                    let offset = h * hop
                    var lowAcc: Float = 0
                    for i in 0..<hop {
                        s1 += alpha * (base[offset + i] - s1)
                        s2 += alpha * (s1 - s2)
                        let squared = s2 * s2
                        follower = squared > follower ? squared : follower * release
                        lowAcc += follower
                    }
                    var fullAcc: Float = 0
                    vDSP_svesq(base + offset, 1, &fullAcc, vDSP_Length(hop))
                    var highAcc: Float = 0
                    if h == 0 {
                        vDSP_vsub(base, 1, base + 1, 1, d.baseAddress!, 1, vDSP_Length(hop - 1))
                        vDSP_svesq(d.baseAddress!, 1, &highAcc, vDSP_Length(hop - 1))
                    } else {
                        vDSP_vsub(base + offset - 1, 1, base + offset, 1, d.baseAddress!, 1, vDSP_Length(hop))
                        vDSP_svesq(d.baseAddress!, 1, &highAcc, vDSP_Length(hop))
                    }
                    if lowAcc.isFinite && fullAcc.isFinite && highAcc.isFinite {
                        lowOut[h] = lowAcc * invHop
                        fullOut[h] = fullAcc * invHop
                        highOut[h] = highAcc * invHop
                    } else {
                        // NaN/inf in the input: drop this hop and reset the filters.
                        s1 = 0; s2 = 0; follower = 0
                    }
                }
            }
        }
        var meanFull: Float = 0
        vDSP_meanv(fullOut, 1, &meanFull, vDSP_Length(n))
        guard meanFull > 1e-10 else { return nil }   // below about -100 dBFS RMS

        self.sampleRate = sampleRate
        self.count = n
        self.low = lowOut
        self.high = highOut
        self.full = fullOut
    }

    /// Kick-weighted log-energy flux, half-wave rectified and scaled to unit standard
    /// deviation. Returns nil when the envelope is flat.
    func onsetStrength() -> [Float]? {
        var lowMean: Float = 0, fullMean: Float = 0
        vDSP_meanv(low, 1, &lowMean, vDSP_Length(count))
        vDSP_meanv(full, 1, &fullMean, vDSP_Length(count))
        let lowScale = 100 / max(lowMean, 1e-12)
        let fullScale = 100 / max(fullMean, 1e-12)
        var out = [Float](repeating: 0, count: count)
        var prevLow = log1pf(low[0] * lowScale)
        var prevFull = log1pf(full[0] * fullScale)
        for h in 1..<count {
            let l = log1pf(low[h] * lowScale)
            let f = log1pf(full[h] * fullScale)
            out[h] = max(0, l - prevLow) + Self.fullBandWeight * max(0, f - prevFull)
            prevLow = l
            prevFull = f
        }
        var mean: Float = 0, meanSquare: Float = 0
        vDSP_meanv(out, 1, &mean, vDSP_Length(count))
        vDSP_measqv(out, 1, &meanSquare, vDSP_Length(count))
        let std = sqrt(max(0, meanSquare - mean * mean))
        guard std > 0.005 else { return nil }   // flat envelope: nothing to track (e.g. a steady tone)
        var inv = 1 / std
        var scaled = [Float](repeating: 0, count: count)
        vDSP_vsmul(out, 1, &inv, &scaled, 1, vDSP_Length(count))
        return scaled
    }
}
