#if canImport(Accelerate)
import Accelerate
#endif
import Foundation
import LyraCore

/// Musical key detection: tuning-corrected, peak-based chromagram (16384-point vDSP FFT,
/// hop 4096, audio decimated to ~11 kHz) correlated against 24 rotated key profiles.
///
/// Pipeline
/// 1. Decimate to about 11 kHz (windowed-sinc FIR, `vDSP_desamp`).
/// 2. Per frame: Hann-windowed FFT, local-maximum peak picking in 55 Hz...2 kHz with
///    parabolic frequency interpolation.
/// 3. Global tuning estimate (+/-50 cents) from the circular mean of the peaks' distance
///    to the nearest semitone.
/// 4. Peaks are folded into 12 pitch classes (linear split between the two nearest
///    semitones) with a log-frequency weight that favours 100 Hz...1 kHz, so sub-bass and
///    upper harmonics count less.
/// 5. Frames dominated by the low band (kicks) or by noise (high spectral flatness) are
///    attenuated; near-silent frames are ignored.
/// 6. The weighted mean chroma is Pearson-correlated with 24 rotated profiles (Temperley
///    2005, averaged with Krumhansl-Kessler). Confidence is the best-vs-second margin.
public enum KeyDetector {
    /// Returns nil for input shorter than 20 s, near-silent input, or input with no
    /// tonal content at all.
    public static func detect(mono: [Float], sampleRate: Double) -> MusicalKey? {
        analyze(mono: mono, sampleRate: sampleRate)?.key
    }

    // MARK: - Detailed result (tests / diagnostics)

    struct Detail {
        var key: MusicalKey
        /// Pearson correlation of the best and second-best key.
        var bestCorrelation: Double
        var secondCorrelation: Double
        var secondKey: MusicalKey
        /// Estimated tuning offset in cents (-50...50).
        var tuningCents: Double
        /// Index = pitchClass for major keys 0..<12, minor keys 12..<24.
        var correlations: [Double]
        var chroma: [Double]
        var margin: Double { bestCorrelation - secondCorrelation }
    }

    // MARK: - Parameters

    static let fftLog2 = 14
    static let fftSize = 1 << fftLog2
    static let hop = 4096
    static let minimumSeconds = 20.0
    static let minFrequency = 55.0
    static let maxFrequency = 2000.0
    /// Margin (correlation difference) that maps to confidence 1.0.
    static let marginForFullConfidence = 0.10

    // Temperley 2005 (Kostka-Payne derived) and Krumhansl-Kessler profiles, tonic first.
    static let temperleyMajor: [Double] = [0.748, 0.060, 0.488, 0.082, 0.670, 0.460, 0.096, 0.715, 0.104, 0.366, 0.057, 0.400]
    static let temperleyMinor: [Double] = [0.712, 0.084, 0.474, 0.618, 0.049, 0.460, 0.105, 0.747, 0.404, 0.067, 0.133, 0.330]
    static let krumhanslMajor: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let krumhanslMinor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    static func analyze(mono: [Float], sampleRate: Double) -> Detail? {
        guard sampleRate >= 4000, sampleRate.isFinite,
              Double(mono.count) >= minimumSeconds * sampleRate else { return nil }

        // Near-silence (below -80 dBFS RMS) or non-finite data: nothing to detect.
        var rms: Float = 0
        mono.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress!, 1, &rms, vDSP_Length(mono.count)) }
        guard rms.isFinite, rms > 1e-4 else { return nil }

        // 1. Decimate to ~11 kHz.
        let factor = max(1, Int((sampleRate / 11025.0).rounded()))
        let x = factor > 1 ? decimate(mono, by: factor) : mono
        let sr = sampleRate / Double(factor)
        let n = fftSize
        guard x.count >= n, let fft = AnalysisRealFFT(log2n: fftLog2) else { return nil }

        let binHz = sr / Double(n)
        let halfBins = n / 2
        let kLo = max(2, Int((minFrequency / binHz).rounded(.up)))
        let kHi = min(halfBins - 3, Int((min(maxFrequency, 0.45 * sr) / binHz).rounded(.down)))
        guard kHi > kLo + 8 else { return nil }
        // Low band (kick / sub) edge and the 20 Hz start of the "total" energy sum.
        let kTotalLo = max(2, Int((20.0 / binHz).rounded(.up)))
        let kLowEdge = max(kTotalLo + 1, Int((120.0 / binHz).rounded(.down)))

        let frameCount = (x.count - n) / hop + 1
        let power = UnsafeMutablePointer<Float>.allocate(capacity: halfBins)
        defer { power.deallocate() }
        let logBuf = UnsafeMutablePointer<Float>.allocate(capacity: halfBins)
        defer { logBuf.deallocate() }

        // Per-frame peak lists, flattened.
        var peakFreq: [Float] = []
        var peakAmp: [Float] = []
        var frameStart: [Int] = []
        var frameEnergy: [Float] = []
        var frameLowRatio: [Float] = []
        var frameFlatness: [Float] = []
        peakFreq.reserveCapacity(frameCount * 40)
        peakAmp.reserveCapacity(frameCount * 40)

        x.withUnsafeBufferPointer { xp in
            for f in 0..<frameCount {
                fft.powerSpectrum(of: xp.baseAddress! + f * hop, into: power)

                var total: Float = 0
                var low: Float = 0
                var maxP: Float = 0
                for k in kTotalLo...kHi {
                    let p = power[k]
                    total += p
                    if k <= kLowEdge { low += p }
                    if p > maxP { maxP = p }
                }
                frameStart.append(peakFreq.count)
                frameEnergy.append(total)
                frameLowRatio.append(total > 0 ? low / total : 1)

                // Spectral flatness over the analysis band: geometric / arithmetic mean.
                var flat: Float = 0
                if maxP > 0 {
                    let floorP = maxP * 1e-9
                    let band = kHi - kLo + 1
                    var sumLog: Float = 0
                    var sum: Float = 0
                    for k in kLo...kHi {
                        let p = power[k] + floorP
                        logBuf[k] = p
                        sum += p
                    }
                    var count = Int32(band)
                    vvlogf(logBuf + kLo, logBuf + kLo, &count)
                    vDSP_sve(logBuf + kLo, 1, &sumLog, vDSP_Length(band))
                    flat = exp(sumLog / Float(band)) / (sum / Float(band))
                }
                frameFlatness.append(flat)

                // Peak picking.
                let threshold = maxP * 1e-5
                if maxP > 0 {
                    for k in kLo...kHi {
                        let p = power[k]
                        guard p > threshold, p > power[k - 1], p >= power[k + 1] else { continue }
                        let lm = log(Double(power[k - 1]) + 1e-30)
                        let l0 = log(Double(p))
                        let lp = log(Double(power[k + 1]) + 1e-30)
                        let denom = lm - 2 * l0 + lp
                        var delta = 0.0
                        if denom < -1e-9 { delta = 0.5 * (lm - lp) / denom }
                        delta = min(0.5, max(-0.5, delta))
                        peakFreq.append(Float((Double(k) + delta) * binHz))
                        peakAmp.append(sqrt(p))
                    }
                }
            }
        }
        frameStart.append(peakFreq.count)

        // Frame weights.
        let maxEnergy = frameEnergy.max() ?? 0
        guard maxEnergy > 0 else { return nil }
        var frameWeight = [Float](repeating: 0, count: frameCount)
        for f in 0..<frameCount {
            guard frameEnergy[f] > maxEnergy * 1e-3 else { continue }
            // Kick-dominated: ramp the weight down between 80 % and 97 % low-band share.
            let low = frameLowRatio[f]
            let lowW = min(1, max(0.05, (0.97 - low) / 0.17))
            // Noise-like: flatness of tonal music stays well under 0.1.
            let flat = frameFlatness[f]
            let ratio = flat / 0.15
            let noiseW = 1 / (1 + ratio * ratio * ratio)
            frameWeight[f] = lowW * noiseW
        }

        // 3. Tuning from peaks above 100 Hz (best-resolved region).
        var sumC = 0.0, sumS = 0.0, sumW = 0.0
        for f in 0..<frameCount where frameWeight[f] > 0 {
            for i in frameStart[f]..<frameStart[f + 1] {
                let freq = Double(peakFreq[i])
                guard freq >= 100, freq <= 1500 else { continue }
                let semis = 12 * log2(freq / 440.0)
                let dev = semis - semis.rounded()
                let w = Double(peakAmp[i]) * Double(frameWeight[f])
                sumC += w * cos(2 * Double.pi * dev)
                sumS += w * sin(2 * Double.pi * dev)
                sumW += w
            }
        }
        var tuning = 0.0   // semitones, -0.5...0.5
        if sumW > 0, hypot(sumC, sumS) / sumW > 0.15 {
            tuning = atan2(sumS, sumC) / (2 * Double.pi)
        }

        // 4./5. Weighted mean chroma.
        var chroma = [Double](repeating: 0, count: 12)
        var totalWeight = 0.0
        var frameChroma = [Double](repeating: 0, count: 12)
        for f in 0..<frameCount where frameWeight[f] > 0 {
            for i in 0..<12 { frameChroma[i] = 0 }
            var frameSum = 0.0
            for i in frameStart[f]..<frameStart[f + 1] {
                let freq = Double(peakFreq[i])
                let pitch = 69 + 12 * log2(freq / 440.0) - tuning
                let lower = pitch.rounded(.down)
                let frac = pitch - lower
                let w = pow(Double(peakAmp[i]), 0.5) * octaveWeight(freq)
                let a = ((Int(lower) % 12) + 12) % 12
                let b = (a + 1) % 12
                frameChroma[a] += w * (1 - frac)
                frameChroma[b] += w * frac
                frameSum += w
            }
            guard frameSum > 0 else { continue }
            let scale = Double(frameWeight[f]) / frameSum
            for i in 0..<12 { chroma[i] += frameChroma[i] * scale }
            totalWeight += Double(frameWeight[f])
        }
        guard totalWeight > 0 else { return nil }
        for i in 0..<12 { chroma[i] /= totalWeight }

        // 6. Profile correlation.
        let correlations = correlateWithProfiles(chroma)
        var best = 0, second = -1
        for i in 1..<24 where correlations[i] > correlations[best] { best = i }
        for i in 0..<24 where i != best {
            if second < 0 || correlations[i] > correlations[second] { second = i }
        }
        let margin = correlations[best] - correlations[second]
        let confidence = min(1, max(0, margin / marginForFullConfidence))
        let key = MusicalKey(pitchClass: best % 12, isMinor: best >= 12, confidence: confidence)
        let secondKey = MusicalKey(pitchClass: second % 12, isMinor: second >= 12, confidence: 0)
        return Detail(key: key, bestCorrelation: correlations[best], secondCorrelation: correlations[second],
                      secondKey: secondKey, tuningCents: tuning * 100, correlations: correlations, chroma: chroma)
    }

    // MARK: - Helpers

    /// Log-frequency weight: broad bump centred near 260 Hz, so sub-bass and the upper
    /// harmonics (which mostly fold onto fifths/thirds of the real notes) count less.
    @inline(__always)
    static func octaveWeight(_ freq: Double) -> Double {
        let d = (log2(freq) - log2(260.0)) / 1.9
        return exp(-0.5 * d * d)
    }

    static func correlateWithProfiles(_ chroma: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 24)
        let majors = [normalized(temperleyMajor), normalized(krumhanslMajor)]
        let minors = [normalized(temperleyMinor), normalized(krumhanslMinor)]
        let c = normalized(chroma)
        for tonic in 0..<12 {
            var rMaj = 0.0, rMin = 0.0
            for profile in majors { rMaj += correlation(c, rotated(profile, by: tonic)) }
            for profile in minors { rMin += correlation(c, rotated(profile, by: tonic)) }
            out[tonic] = rMaj / Double(majors.count)
            out[12 + tonic] = rMin / Double(minors.count)
        }
        return out
    }

    /// Profile whose tonic sits at pitch class `tonic`.
    private static func rotated(_ profile: [Double], by tonic: Int) -> [Double] {
        (0..<12).map { profile[(($0 - tonic) % 12 + 12) % 12] }
    }

    /// Zero-mean, unit-norm copy (so a dot product is the Pearson correlation).
    private static func normalized(_ v: [Double]) -> [Double] {
        let mean = v.reduce(0, +) / Double(v.count)
        let centered = v.map { $0 - mean }
        let norm = sqrt(centered.reduce(0) { $0 + $1 * $1 })
        return norm > 1e-12 ? centered.map { $0 / norm } : centered
    }

    private static func correlation(_ a: [Double], _ b: [Double]) -> Double {
        let nb = normalized(b)
        var s = 0.0
        for i in 0..<a.count { s += a[i] * nb[i] }
        return s
    }

    /// Anti-alias FIR (Blackman-windowed sinc) + decimation via `vDSP_desamp`.
    static func decimate(_ input: [Float], by factor: Int) -> [Float] {
        let taps = 16 * factor + 1
        let cutoff = 0.45 / Double(factor)   // cycles/sample at the input rate
        var filter = [Float](repeating: 0, count: taps)
        let mid = Double(taps - 1) / 2
        var sum = 0.0
        for i in 0..<taps {
            let t = Double(i) - mid
            let sinc = t == 0 ? 2 * cutoff : sin(2 * Double.pi * cutoff * t) / (Double.pi * t)
            let w = 0.42 - 0.5 * cos(2 * Double.pi * Double(i) / Double(taps - 1))
                + 0.08 * cos(4 * Double.pi * Double(i) / Double(taps - 1))
            let v = sinc * w
            filter[i] = Float(v)
            sum += v
        }
        for i in 0..<taps { filter[i] = Float(Double(filter[i]) / sum) }

        let outCount = (input.count - taps) / factor + 1
        guard outCount > 0 else { return [] }
        var output = [Float](repeating: 0, count: outCount)
        input.withUnsafeBufferPointer { xp in
            filter.withUnsafeBufferPointer { fp in
                vDSP_desamp(xp.baseAddress!, vDSP_Stride(factor), fp.baseAddress!, &output,
                            vDSP_Length(outCount), vDSP_Length(taps))
            }
        }
        return output
    }
}

// MARK: - Shared real FFT

/// Real-input FFT producing an amplitude-normalized power spectrum: a sine of amplitude A
/// centred on a bin yields `A²` in that bin (Hann window, coherent-gain corrected).
/// Single-threaded scratch; create one per analysis run.
final class AnalysisRealFFT {
    let n: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let window: UnsafeMutablePointer<Float>
    private let windowed: UnsafeMutablePointer<Float>
    private let realp: UnsafeMutablePointer<Float>
    private let imagp: UnsafeMutablePointer<Float>
    private let powerScale: Float

    init?(log2n: Int) {
        guard log2n >= 4, let setup = vDSP_create_fftsetup(vDSP_Length(log2n), FFTRadix(kFFTRadix2)) else { return nil }
        self.log2n = vDSP_Length(log2n)
        self.setup = setup
        n = 1 << log2n
        window = .allocate(capacity: n)
        windowed = .allocate(capacity: n)
        realp = .allocate(capacity: n / 2)
        imagp = .allocate(capacity: n / 2)
        // Standard (denormalized, unit-peak) Hann: coherent gain 0.5.
        vDSP_hann_window(window, vDSP_Length(n), Int32(vDSP_HANN_DENORM))
        // zrip returns 2x the DFT; amplitude = |zrip| / (n * 0.5).
        let denom = Float(n) * 0.5
        powerScale = 1 / (denom * denom)
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        window.deallocate(); windowed.deallocate(); realp.deallocate(); imagp.deallocate()
    }

    /// Fills `power[0..<n/2]` (amplitude² per bin) from `n` samples at `input`.
    /// Bin 0 holds DC energy; the Nyquist bin is dropped.
    func powerSpectrum(of input: UnsafePointer<Float>, into power: UnsafeMutablePointer<Float>) {
        vDSP_vmul(input, 1, window, 1, windowed, 1, vDSP_Length(n))
        var split = DSPSplitComplex(realp: realp, imagp: imagp)
        windowed.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) { complex in
            vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(n / 2))
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
        // Drop the packed Nyquist term from imagp[0] so bin 0 is pure DC.
        imagp[0] = 0
        vDSP_zvmags(&split, 1, power, 1, vDSP_Length(n / 2))
        var scale = powerScale
        vDSP_vsmul(power, 1, &scale, power, 1, vDSP_Length(n / 2))
    }
}
