import Foundation

/// 3-band isolator: 4th-order Linkwitz-Riley crossovers at 250 Hz / 2500 Hz.
/// Topology: low = LP4-250(x); rest = HP4-250(x);
/// mid = LP4-2500(rest); high = HP4-2500(rest).
/// Each LR4 is two cascaded 2nd-order Butterworth biquads, so at unity
/// Low+Mid+High sums flat (allpass magnitude) and a killed band is
/// attenuated by the complementary 24 dB/oct crossover.
public final class IsolatorEQ: @unchecked Sendable {
    private struct Biquad {
        var b0: Double = 1, b1: Double = 0, b2: Double = 0
        var a1: Double = 0, a2: Double = 0
        var x1: Double = 0, x2: Double = 0, y1: Double = 0, y2: Double = 0
        @inline(__always) mutating func process(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
        mutating func reset() { x1 = 0; x2 = 0; y1 = 0; y2 = 0 }
    }

    private var sampleRate: Double
    // Per channel indices: 0-1 LP250, 2-3 HP250, 4-5 LP2500, 6-7 HP2500.
    private var filtersL: [Biquad]
    private var filtersR: [Biquad]
    private var smoothLow: Double = 1
    private var smoothMid: Double = 1
    private var smoothHigh: Double = 1
    private var smoothCoeff: Double = 0.005

    public init(sampleRate: Double = 48000) {
        self.sampleRate = Swift.max(8000, sampleRate)
        self.filtersL = Array(repeating: Biquad(), count: 8)
        self.filtersR = Array(repeating: Biquad(), count: 8)
        updateCoefficients()
    }

    public func setSampleRate(_ sampleRate: Double) {
        self.sampleRate = Swift.max(8000, sampleRate)
        updateCoefficients()
        reset()
    }

    public func reset() {
        for i in filtersL.indices { filtersL[i].reset(); filtersR[i].reset() }
        smoothLow = 1; smoothMid = 1; smoothHigh = 1
    }

    private func coeffs(freq: Double, highpass: Bool) -> (Double, Double, Double, Double, Double) {
        let w = 2.0 * Double.pi * freq / sampleRate
        let cosw = cos(w)
        let q = 0.7071067811865476
        let alpha = sin(w) / (2.0 * q)
        let a0 = 1.0 + alpha
        let b0: Double, b1: Double, b2: Double
        if highpass {
            b0 = ((1.0 + cosw) * 0.5) / a0; b1 = (-(1.0 + cosw)) / a0; b2 = b0
        } else {
            b0 = ((1.0 - cosw) * 0.5) / a0; b1 = (1.0 - cosw) / a0; b2 = b0
        }
        return (b0, b1, b2, (-2.0 * cosw) / a0, (1.0 - alpha) / a0)
    }

    private func updateCoefficients() {
        let lp250 = coeffs(freq: 250, highpass: false)
        let hp250 = coeffs(freq: 250, highpass: true)
        let lp2500 = coeffs(freq: 2500, highpass: false)
        let hp2500 = coeffs(freq: 2500, highpass: true)
        let table = [lp250, lp250, hp250, hp250, lp2500, lp2500, hp2500, hp2500]
        for i in 0..<8 {
            let c = table[i]
            filtersL[i].b0 = c.0; filtersL[i].b1 = c.1; filtersL[i].b2 = c.2; filtersL[i].a1 = c.3; filtersL[i].a2 = c.4
            filtersR[i].b0 = c.0; filtersR[i].b1 = c.1; filtersR[i].b2 = c.2; filtersR[i].a1 = c.3; filtersR[i].a2 = c.4
        }
        smoothCoeff = 1.0 - exp(-1.0 / (0.008 * sampleRate))
    }

    @inline(__always)
    private func processChannel(_ input: Double, filters: inout [Biquad]) -> (Double, Double, Double) {
        var low = filters[0].process(input)
        low = filters[1].process(low)
        var rest = filters[2].process(input)
        rest = filters[3].process(rest)
        var mid = filters[4].process(rest)
        mid = filters[5].process(mid)
        var high = filters[6].process(rest)
        high = filters[7].process(high)
        return (low, mid, high)
    }

    public func processSample(left: inout Float, right: inout Float, lowGain: Float, midGain: Float, highGain: Float) {
        smoothLow += smoothCoeff * (Double(Swift.min(Swift.max(lowGain, 0), 4)) - smoothLow)
        smoothMid += smoothCoeff * (Double(Swift.min(Swift.max(midGain, 0), 4)) - smoothMid)
        smoothHigh += smoothCoeff * (Double(Swift.min(Swift.max(highGain, 0), 4)) - smoothHigh)
        let (loL, miL, hiL) = processChannel(Double(left), filters: &filtersL)
        let (loR, miR, hiR) = processChannel(Double(right), filters: &filtersR)
        let outL = loL * smoothLow + miL * smoothMid + hiL * smoothHigh
        let outR = loR * smoothLow + miR * smoothMid + hiR * smoothHigh
        left = outL.isFinite ? Float(outL) : 0
        right = outR.isFinite ? Float(outR) : 0
    }

    public func processBuffer(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int, lowGain: Float, midGain: Float, highGain: Float) {
        guard frameCount > 0 else { return }
        for i in 0..<frameCount {
            var l = left[i]
            var r = right[i]
            processSample(left: &l, right: &r, lowGain: lowGain, midGain: midGain, highGain: highGain)
            left[i] = l
            right[i] = r
        }
    }
}
