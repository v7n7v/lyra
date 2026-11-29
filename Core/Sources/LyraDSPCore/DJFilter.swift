import Foundation

/// Bi-polar resonant Cytomic state-variable DJ filter.
public final class DJFilter: @unchecked Sendable {
    private var sampleRate: Double
    // SVF integrator states per channel.
    private var ic1L: Double = 0, ic2L: Double = 0
    private var ic1R: Double = 0, ic2R: Double = 0
    private var smoothFilter: Double = 0
    private var smoothK: Double = 1.0 / 1.4
    private var smoothCoeff: Double = 0.004

    public init(sampleRate: Double = 48000) {
        self.sampleRate = Swift.max(8000, sampleRate)
        updateSmoothCoeff()
    }

    public func setSampleRate(_ sampleRate: Double) {
        self.sampleRate = Swift.max(8000, sampleRate)
        updateSmoothCoeff()
        reset()
    }

    public func reset() {
        ic1L = 0; ic2L = 0; ic1R = 0; ic2R = 0
        smoothFilter = 0
    }

    private func updateSmoothCoeff() {
        smoothCoeff = 1.0 - exp(-1.0 / (0.010 * sampleRate))
    }

    @inline(__always)
    private func softSaturateState(_ x: Double) -> Double {
        // Linear for |x| <= 2, tanh-soft beyond; prevents runaway/NaN.
        if x > 2 { return 2.0 * tanh(x * 0.5) }
        if x < -2 { return 2.0 * tanh(x * 0.5) }
        return x
    }

    public func processBuffer(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int, filterValue: Float, resonance: Float) {
        guard frameCount > 0 else { return }
        let targetFilter = Double(Swift.min(Swift.max(filterValue, -1), 1))
        let clampedQ = Double(Swift.min(Swift.max(resonance, 0.7), 3.8))
        let targetK = 1.0 / clampedQ
        let sr = sampleRate

        for i in 0..<frameCount {
            smoothFilter += smoothCoeff * (targetFilter - smoothFilter)
            smoothK += smoothCoeff * (targetK - smoothK)
            let f = smoothFilter
            let a = abs(f)

            let inL = Double(left[i])
            let inR = Double(right[i])

            if a < 1e-9 {
                left[i] = left[i]; right[i] = right[i]
                continue
            }

            // Logarithmic frequency mapping.
            let freq: Double
            if f < 0 {
                freq = 18000.0 * pow(120.0 / 18000.0, a)
            } else {
                freq = 30.0 * pow(10000.0 / 30.0, a)
            }
            let clampedFreq = Swift.min(Swift.max(freq, 10), sr * 0.45)
            let g = tan(Double.pi * clampedFreq / sr)
            let k = smoothK
            let a1 = 1.0 / (1.0 + g * (g + k))
            let a2 = g * a1
            let a3 = g * a2

            // Cytomic SVF, left.
            let v3L = inL - ic2L
            let v1L = a1 * ic1L + a2 * v3L
            let v2L = ic2L + a2 * ic1L + a3 * v3L
            ic1L = softSaturateState(2.0 * v1L - ic1L)
            ic2L = softSaturateState(2.0 * v2L - ic2L)
            let lpL = v2L
            let hpL = inL - k * v1L - v2L

            let v3R = inR - ic2R
            let v1R = a1 * ic1R + a2 * v3R
            let v2R = ic2R + a2 * ic1R + a3 * v3R
            ic1R = softSaturateState(2.0 * v1R - ic1R)
            ic2R = softSaturateState(2.0 * v2R - ic2R)
            let lpR = v2R
            let hpR = inR - k * v1R - v2R

            var filtL = f < 0 ? lpL : hpL
            var filtR = f < 0 ? lpR : hpR
            if !filtL.isFinite { filtL = 0; ic1L = 0; ic2L = 0 }
            if !filtR.isFinite { filtR = 0; ic1R = 0; ic2R = 0 }

            // Bypass crossfade below |filter| < 0.015.
            let wet: Double = a >= 0.015 ? 1.0 : (a / 0.015)
            let outL = (1.0 - wet) * inL + wet * filtL
            let outR = (1.0 - wet) * inR + wet * filtR
            left[i] = Float(Swift.min(Swift.max(outL, -4), 4))
            right[i] = Float(Swift.min(Swift.max(outR, -4), 4))
        }
    }
}
