#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore

/// Track energy (1...10 score + per-bar curve) and a vocal-presence estimate.
///
/// Features come from a 2048-point STFT (hop 1024):
/// - loudness proxy: mean-square level of the window, mapped from -38...-10 dBFS RMS to 0...1
///   (absolute, so quiet ambient material scores low and loud masters score high);
/// - low-band ratio: share of energy below 150 Hz;
/// - spectral flux: half-wave-rectified frame-to-frame rise of log-compressed magnitudes,
///   squashed to 0...1.
///
/// `curve[i] = loudness * (1 + lowRatio) / 2 * flux`, one value per bar when a grid is given
/// (bar 0 = the grid's first downbeat) or per 2 s otherwise. `score` maps the 75th percentile
/// of the curve (robust against a long intro/outro) onto 1...10; the mapping is calibrated on
/// synthetic references so quiet ambient lands around 2-3, club tracks around 6-8 and
/// peak-time material near 9 (see `scoreMapping`).
///
/// HEURISTIC, NOT A VOICE DETECTOR. `vocalPresence` measures how much of the 300 Hz-3.4 kHz
/// band is harmonic: per frame, the share of band energy that sits in spectral peaks standing
/// well above their local neighbourhood, gated by how many such peaks there are (a harmonic
/// stack) and by how much of the whole spectrum the band carries. Tonal sustained content is
/// smoothed in time (a short rolling minimum, then a 0.5 s average), so drums and noise bursts
/// fall out. Sung or spoken vocals score high, but so do sustained leads, pads and strings.
/// Treat it as "a harmonic mid-range voice is probably present", good for avoiding vocal-on-vocal
/// overlaps, not for transcription.
public enum EnergyAnalyzer {
    /// `bandwidth` (Hz): nothing is recorded above it (a scan at 4x has no top octaves); the empty bins do not count
    /// as calm ones.
    public static func analyze(mono: [Float], sampleRate: Double, grid: BeatGrid?, bandwidth: Double = .infinity) -> EnergyProfile {
        compute(mono: mono, sampleRate: sampleRate, grid: grid, bandwidth: bandwidth).profile
    }

    // MARK: - Detailed result (tests / calibration)

    struct Result {
        var profile: EnergyProfile
        /// 75th percentile of the raw curve before the score mapping.
        var curveP75: Double
    }

    // MARK: - Parameters

    static let fftLog2 = 11
    static let fftSize = 1 << fftLog2
    static let hop = 1024
    static let fallbackWindowSeconds = 2.0

    /// -38 dBFS RMS -> 0, -10 dBFS RMS -> 1.
    static let loudFloorDB = -38.0
    static let loudSpanDB = 28.0
    /// Flux (mean log-magnitude rise per bin) that maps to 1 - 1/e.
    static let fluxReference = 0.10

    /// Piecewise-linear map from the curve's 75th percentile to the 1...10 score.
    /// Anchors were fitted on the synthetic references in KeyEnergyLoudnessTests
    /// (ambient pad, club track, peak-time track).
    static let scoreMapping: [(x: Double, score: Double)] = [
        (0.000, 1.0), (0.008, 2.5), (0.050, 3.8), (0.200, 5.5), (0.415, 7.0), (0.600, 8.2), (0.770, 9.0), (0.950, 10.0),
    ]

    static func mapScore(_ p75: Double) -> Double {
        let table = scoreMapping
        if p75 <= table[0].x { return table[0].score }
        for i in 1..<table.count where p75 <= table[i].x {
            let a = table[i - 1], b = table[i]
            return a.score + (b.score - a.score) * (p75 - a.x) / (b.x - a.x)
        }
        return table[table.count - 1].score
    }

    // MARK: - Analysis

    static func compute(mono: [Float], sampleRate: Double, grid: BeatGrid?, bandwidth: Double = .infinity) -> Result {
        let useBars = grid.map { $0.bpm >= 40 && $0.bpm <= 250 && $0.secondsPerBeat > 0 } ?? false
        let empty = Result(profile: EnergyProfile(score: 1, curve: [], vocalPresence: [], curveIsPerBar: useBars), curveP75: 0)
        guard sampleRate >= 8000, sampleRate.isFinite, mono.count >= fftSize,
              let fft = AnalysisRealFFT(log2n: fftLog2) else { return empty }

        let n = fftSize
        let half = n / 2
        let binHz = sampleRate / Double(n)
        let frameCount = (mono.count - n) / hop + 1
        let hopSeconds = Double(hop) / sampleRate

        // Bin ranges.
        let kTotalLo = max(1, Int((20.0 / binHz).rounded(.up)))
        let kLowHi = max(kTotalLo + 1, Int((150.0 / binHz).rounded(.down)))
        let kFluxLo = max(1, Int((40.0 / binHz).rounded(.up)))
        let kFluxHi = min(half - 2, Int((min(16000.0, bandwidth) / binHz).rounded(.down)))
        let kBandLo = max(3, Int((300.0 / binHz).rounded(.up)))
        let kBandHi = min(half - 4, Int((3400.0 / binHz).rounded(.down)))
        guard kFluxHi > kFluxLo + 8, kBandHi > kBandLo + 16 else { return empty }

        let power = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let logMag = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let prevLog = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let diff = UnsafeMutablePointer<Float>.allocate(capacity: half)
        let localSum = UnsafeMutablePointer<Float>.allocate(capacity: half + 1)
        let marked = UnsafeMutablePointer<Bool>.allocate(capacity: half)
        defer {
            power.deallocate(); logMag.deallocate(); prevLog.deallocate(); diff.deallocate()
            localSum.deallocate(); marked.deallocate()
        }
        prevLog.initialize(repeating: 0, count: half)
        marked.initialize(repeating: false, count: half)

        var framePower = [Float](repeating: 0, count: frameCount)    // mean square of the hop block
        var frameLow = [Float](repeating: 0, count: frameCount)
        var frameFlux = [Float](repeating: 0, count: frameCount)
        var frameVocal = [Float](repeating: 0, count: frameCount)

        let localHalf = 8   // +/- bins for the local mean around each candidate peak
        mono.withUnsafeBufferPointer { xp in
            let base = xp.baseAddress!
            for f in 0..<frameCount {
                let start = f * hop
                var ms: Float = 0
                vDSP_svesq(base + start + (n - hop) / 2, 1, &ms, vDSP_Length(hop))
                framePower[f] = ms / Float(hop)

                fft.powerSpectrum(of: base + start, into: power)

                // Totals and low-band ratio.
                var total: Float = 0
                vDSP_sve(power + kTotalLo, 1, &total, vDSP_Length(half - kTotalLo))
                var low: Float = 0
                vDSP_sve(power + kTotalLo, 1, &low, vDSP_Length(kLowHi - kTotalLo + 1))
                frameLow[f] = total > 1e-14 ? min(1, low / total) : 0

                // Spectral flux on log-compressed magnitudes.
                var count = Int32(half)
                vvsqrtf(logMag, power, &count)
                var gain: Float = 1000
                vDSP_vsmul(logMag, 1, &gain, logMag, 1, vDSP_Length(half))
                vvlog1pf(logMag, logMag, &count)
                if f > 0 {
                    vDSP_vsub(prevLog + kFluxLo, 1, logMag + kFluxLo, 1, diff + kFluxLo, 1, vDSP_Length(kFluxHi - kFluxLo + 1))
                    var zero: Float = 0
                    vDSP_vthres(diff + kFluxLo, 1, &zero, diff + kFluxLo, 1, vDSP_Length(kFluxHi - kFluxLo + 1))
                    var sum: Float = 0
                    vDSP_sve(diff + kFluxLo, 1, &sum, vDSP_Length(kFluxHi - kFluxLo + 1))
                    frameFlux[f] = sum / Float(kFluxHi - kFluxLo + 1)
                }
                memcpy(prevLog, logMag, half * MemoryLayout<Float>.size)

                // Vocal-band harmonicity (heuristic, see type docs).
                localSum[0] = 0
                var running: Float = 0
                for k in 0..<half {
                    running += power[k]
                    localSum[k + 1] = running
                }
                var bandPow: Float = 0
                var tonalPow: Float = 0
                var peaks = 0
                for k in kBandLo...kBandHi { bandPow += power[k]; marked[k] = false }
                if bandPow > 1e-12 {
                    for k in kBandLo...kBandHi {
                        let p = power[k]
                        guard p >= power[k - 1], p > power[k + 1] else { continue }
                        let lo = max(0, k - localHalf), hi = min(half, k + localHalf + 1)
                        let mean = (localSum[hi] - localSum[lo]) / Float(hi - lo)
                        guard p > 4 * mean, p > 1e-9 else { continue }
                        peaks += 1
                        for j in max(kBandLo, k - 2)...min(kBandHi, k + 2) where !marked[j] {
                            marked[j] = true
                            tonalPow += power[j]
                        }
                    }
                    let share = min(1, tonalPow / bandPow)
                    let stack = min(1, Float(peaks) / 5)
                    let presence = min(1, max(0, (bandPow / max(total, 1e-14) - 0.02) / 0.13))
                    frameVocal[f] = share * stack * presence
                }
            }
        }

        // Sustained-tone smoothing: rolling minimum (~120 ms) then moving average (~0.5 s).
        let minRadius = max(1, Int((0.06 / hopSeconds).rounded()))
        let avgRadius = max(1, Int((0.25 / hopSeconds).rounded()))
        let sustained = rollingMinimum(frameVocal, radius: minRadius)
        let vocalSmooth = movingAverage(sustained, radius: avgRadius)

        // Window layout.
        let durationSeconds = Double(mono.count) / sampleRate
        var starts: [Double] = []
        var ends: [Double] = []
        var perBar = false
        if useBars, let g = grid {
            let bpb = Double(g.beatsPerBar)
            let barSeconds = g.secondsPerBeat * bpb
            if barSeconds >= 0.4, barSeconds <= 12 {
                var bar = 0
                while true {
                    let s = max(0, g.time(ofBeat: Double(g.downbeatPhase) + Double(bar) * bpb))
                    let e = g.time(ofBeat: Double(g.downbeatPhase) + Double(bar + 1) * bpb)
                    if s >= durationSeconds - 0.25 * barSeconds { break }
                    if e > durationSeconds + 0.5 * barSeconds { break }
                    starts.append(s); ends.append(e)
                    bar += 1
                    if bar > 20000 { break }
                }
                perBar = !starts.isEmpty
            }
        }
        if !perBar {
            starts.removeAll(); ends.removeAll()
            let count = max(1, Int((durationSeconds / fallbackWindowSeconds).rounded(.down)))
            for i in 0..<count {
                starts.append(Double(i) * fallbackWindowSeconds)
                ends.append(Double(i + 1) * fallbackWindowSeconds)
            }
            // A trailing remainder of at least one second becomes its own window.
            let tail = durationSeconds - Double(count) * fallbackWindowSeconds
            if tail >= 1.0 { starts.append(Double(count) * fallbackWindowSeconds); ends.append(durationSeconds) }
        }

        // Aggregate frames into windows by frame-centre time.
        let centreOffset = Double(n) / 2 / sampleRate
        var curve = [Float](repeating: 0, count: starts.count)
        var vocal = [Float](repeating: 0, count: starts.count)
        var cursor = 0
        for w in 0..<starts.count {
            while cursor < frameCount, Double(cursor) * hopSeconds + centreOffset < starts[w] { cursor += 1 }
            var j = cursor
            var sumPower = 0.0, sumLow = 0.0, sumFlux = 0.0, sumVocal = 0.0
            var m = 0
            while j < frameCount, Double(j) * hopSeconds + centreOffset < ends[w] {
                sumPower += Double(framePower[j]); sumLow += Double(frameLow[j])
                sumFlux += Double(frameFlux[j]); sumVocal += Double(vocalSmooth[j])
                m += 1; j += 1
            }
            guard m > 0 else { continue }
            let inv = 1.0 / Double(m)
            let rmsDB = 10 * log10(sumPower * inv + 1e-12)
            let loud = min(1, max(0, (rmsDB - loudFloorDB) / loudSpanDB))
            let lowRatio = sumLow * inv
            let flux = 1 - exp(-(sumFlux * inv) / fluxReference)
            let c = loud * (1 + lowRatio) / 2 * flux
            let v = sumVocal * inv
            // Non-finite input (NaN samples) must not poison the profile.
            curve[w] = c.isFinite ? Float(min(1, max(0, c))) : 0
            vocal[w] = v.isFinite ? Float(min(1, max(0, v))) : 0
        }

        let p75 = percentile(curve, 0.75)
        let profile = EnergyProfile(score: mapScore(p75), curve: curve, vocalPresence: vocal, curveIsPerBar: perBar)
        return Result(profile: profile, curveP75: p75)
    }

    // MARK: - Helpers

    static func percentile(_ values: [Float], _ q: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let pos = q * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down)), hi = Int(pos.rounded(.up))
        let frac = pos - Double(lo)
        return Double(sorted[lo]) * (1 - frac) + Double(sorted[hi]) * frac
    }

    /// Centered rolling minimum (edges use the available samples).
    static func rollingMinimum(_ x: [Float], radius: Int) -> [Float] {
        guard !x.isEmpty else { return [] }
        var out = x
        for i in 0..<x.count {
            var m = x[i]
            let lo = max(0, i - radius), hi = min(x.count - 1, i + radius)
            for j in lo...hi where x[j] < m { m = x[j] }
            out[i] = m
        }
        return out
    }

    /// Centered moving average via prefix sums.
    static func movingAverage(_ x: [Float], radius: Int) -> [Float] {
        guard !x.isEmpty else { return [] }
        var prefix = [Double](repeating: 0, count: x.count + 1)
        for i in 0..<x.count { prefix[i + 1] = prefix[i] + Double(x[i]) }
        var out = x
        for i in 0..<x.count {
            let lo = max(0, i - radius), hi = min(x.count, i + radius + 1)
            out[i] = Float((prefix[hi] - prefix[lo]) / Double(hi - lo))
        }
        return out
    }
}
