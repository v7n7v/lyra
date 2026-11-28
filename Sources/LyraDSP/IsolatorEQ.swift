import Foundation

/// One 2nd-order Butterworth section (Q = 1/sqrt 2), normalised so a0 = 1. Two of these in cascade make one
/// 4th-order Linkwitz-Riley half.
public struct LR4Section: Equatable, Sendable {
    public var b0: Double
    public var b1: Double
    public var b2: Double
    public var a1: Double
    public var a2: Double

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    /// The Butterworth low-pass or high-pass section at `frequency`.
    public static func butterworth(frequency: Double, highpass: Bool, sampleRate: Double) -> LR4Section {
        let w = 2.0 * Double.pi * frequency / sampleRate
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
        return LR4Section(b0: b0, b1: b1, b2: b2, a1: (-2.0 * cosw) / a0, a2: (1.0 - alpha) / a0)
    }
}

/// The isolator's two crossovers as filter sections. The isolator EQ and the waveform analysis (and its live
/// learner) both read their coefficients from here, so the colours on screen follow exactly what the EQ knobs do.
public struct IsolatorCrossover: Equatable, Sendable {
    /// Sampling rate floor the isolator has always used.
    public static let minimumSampleRate: Double = 8000

    public var lowpass250: LR4Section
    public var highpass250: LR4Section
    public var lowpass2500: LR4Section
    public var highpass2500: LR4Section

    /// Topology (each LR4 is two identical sections in cascade): low = LP250(x); rest = HP250(x);
    /// mid = LP2500(rest); high = HP2500(rest).
    public init(sampleRate: Double) {
        let rate = Swift.max(Self.minimumSampleRate, sampleRate)
        lowpass250 = .butterworth(frequency: 250, highpass: false, sampleRate: rate)
        highpass250 = .butterworth(frequency: 250, highpass: true, sampleRate: rate)
        lowpass2500 = .butterworth(frequency: 2500, highpass: false, sampleRate: rate)
        highpass2500 = .butterworth(frequency: 2500, highpass: true, sampleRate: rate)
    }
}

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

    private func updateCoefficients() {
        let c = IsolatorCrossover(sampleRate: sampleRate)
        let table = [c.lowpass250, c.lowpass250, c.highpass250, c.highpass250,
                     c.lowpass2500, c.lowpass2500, c.highpass2500, c.highpass2500]
        for i in 0..<8 {
            let s = table[i]
            filtersL[i].b0 = s.b0; filtersL[i].b1 = s.b1; filtersL[i].b2 = s.b2; filtersL[i].a1 = s.a1; filtersL[i].a2 = s.a2
            filtersR[i].b0 = s.b0; filtersR[i].b1 = s.b1; filtersR[i].b2 = s.b2; filtersR[i].a1 = s.a1; filtersR[i].a2 = s.a2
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
