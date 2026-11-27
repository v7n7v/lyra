import Foundation
import Accelerate
import LyraCore

/// Real-time analyzer: peak/RMS via vDSP, 3-band FFT energy, lightweight BPM estimate.
public final class LiveAnalyzer: @unchecked Sendable {
    private let sampleRate: Double
    private let fftSize: Int
    private let log2n: vDSP_Length
    private let fftSetup: FFTSetup?

    private var ring: [Float] // mono ring, fftSize
    private var ringWrite: Int = 0
    private var ringFilled: Int = 0
    private var window: [Float]
    private var windowed: [Float]
    private var realPart: [Float]
    private var imagPart: [Float]

    private var peakL: Float = 0, peakR: Float = 0
    private var rmsL: Float = 0, rmsR: Float = 0
    private var lowE: Float = 0, midE: Float = 0, highE: Float = 0

    // Onset-flux BPM estimation.
    private var prevEnergy: Double = 0
    private var fluxHistory: [Float]
    private var orderedFlux: [Float]
    private var fluxWrite: Int = 0
    private var fluxCount: Int = 0
    private var bpmProcessCounter: Int = 0
    private var hopSeconds: Double = 512.0 / 48000.0
    private var estimatedBPM: Double = 120

    /// Key and energy of the music passing through (B6). Fed from `process`, analysed on a background queue;
    /// `AnalysisService` merges its result into the track's live analysis once it is confident.
    public let keyEnergy: LiveKeyEnergyAnalyzer

    public init(sampleRate: Double = 48000, fftSize: Int = 1024) {
        self.sampleRate = Swift.max(8000, sampleRate)
        var size = 16
        while size < Swift.max(16, fftSize) { size <<= 1 }
        self.fftSize = size
        self.log2n = vDSP_Length(log2(Double(size)))
        self.fftSetup = vDSP_create_fftsetup(self.log2n, FFTRadix(kFFTRadix2))
        self.ring = Array(repeating: 0, count: size)
        self.windowed = Array(repeating: 0, count: size)
        var win = [Float](repeating: 0, count: size)
        vDSP_hann_window(&win, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        self.window = win
        self.realPart = Array(repeating: 0, count: size / 2)
        self.imagPart = Array(repeating: 0, count: size / 2)
        self.fluxHistory = Array(repeating: 0, count: 1024)
        self.orderedFlux = Array(repeating: 0, count: 1024)
        self.keyEnergy = LiveKeyEnergyAnalyzer(sampleRate: self.sampleRate)
        self.keyEnergy.startPolling()
    }

    deinit {
        keyEnergy.stopPolling()
        if let s = fftSetup { vDSP_destroy_fftsetup(s) }
    }

    public func reset() {
        for i in ring.indices { ring[i] = 0 }
        ringWrite = 0; ringFilled = 0
        peakL = 0; peakR = 0; rmsL = 0; rmsR = 0
        lowE = 0; midE = 0; highE = 0
        prevEnergy = 0; fluxCount = 0; fluxWrite = 0; bpmProcessCounter = 0
        estimatedBPM = 120
        for i in fluxHistory.indices { fluxHistory[i] = 0 }
        for i in orderedFlux.indices { orderedFlux[i] = 0 }
        keyEnergy.reset()
    }

    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        keyEnergy.process(left: left, right: right, frameCount: frameCount)
        let n = vDSP_Length(frameCount)
        var pL: Float = 0, pR: Float = 0, rL: Float = 0, rR: Float = 0
        vDSP_maxmgv(left, 1, &pL, n)
        vDSP_maxmgv(right, 1, &pR, n)
        vDSP_rmsqv(left, 1, &rL, n)
        vDSP_rmsqv(right, 1, &rR, n)
        peakL = pL; peakR = pR; rmsL = rL; rmsR = rR

        hopSeconds = Double(frameCount) / sampleRate
        var energy: Double = 0
        for i in 0..<frameCount {
            let mono = 0.5 * (left[i] + right[i])
            ring[ringWrite] = mono
            ringWrite = (ringWrite + 1) % fftSize
            if ringFilled < fftSize { ringFilled += 1 }
            energy += Double(mono * mono)
        }
        energy /= Double(frameCount)

        // Onset flux.
        let flux = Float(Swift.max(0, energy - prevEnergy))
        prevEnergy = energy
        fluxHistory[fluxWrite] = flux
        fluxWrite = (fluxWrite + 1) % fluxHistory.count
        if fluxCount < fluxHistory.count { fluxCount += 1 }
        bpmProcessCounter &+= 1
        if bpmProcessCounter % 16 == 0 {
            updateBPMEstimate()
        }

        computeBands()
    }

    private func computeBands() {
        guard let setup = fftSetup, ringFilled > 0 else { return }
        // Ordered mono history into windowed buffer.
        let start = (ringWrite - ringFilled + fftSize) % fftSize
        for i in 0..<fftSize {
            let v: Float = i < ringFilled ? ring[(start + i) % fftSize] : 0
            windowed[i] = v * window[i]
        }
        let half = fftSize / 2
        realPart.withUnsafeMutableBufferPointer { rp in
            imagPart.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                // Magnitudes squared per bin.
                var low: Double = 0, mid: Double = 0, high: Double = 0, total: Double = 0
                let binHz = sampleRate / Double(fftSize)
                for bin in 0..<half {
                    let re = Double(rp.baseAddress![bin])
                    let im = Double(ip.baseAddress![bin])
                    let mag2 = re * re + im * im
                    total += mag2
                    let freq = Double(bin) * binHz
                    if freq < 250 { low += mag2 }
                    else if freq < 2500 { mid += mag2 }
                    else if freq <= 16000 { high += mag2 }
                }
                guard total > 1e-20 else {
                    lowE = smoothBand(current: lowE, target: 0)
                    midE = smoothBand(current: midE, target: 0)
                    highE = smoothBand(current: highE, target: 0)
                    return
                }
                let rms = 0.5 * (rmsL + rmsR)
                if rms < 0.0015 {
                    lowE = smoothBand(current: lowE, target: 0)
                    midE = smoothBand(current: midE, target: 0)
                    highE = smoothBand(current: highE, target: 0)
                    return
                }
                let amp = Swift.min(Float(1.0), powf(Swift.max(0, rms), 0.62) * 2.1)
                let targetLow = Float(sqrt(low / total)) * amp
                let targetMid = Float(sqrt(mid / total)) * amp
                let targetHigh = Float(sqrt(high / total)) * amp
                lowE = smoothBand(current: lowE, target: targetLow)
                midE = smoothBand(current: midE, target: targetMid)
                highE = smoothBand(current: highE, target: targetHigh)
            }
        }
    }

    @inline(__always)
    private func smoothBand(current: Float, target: Float) -> Float {
        let alpha: Float = target >= current ? 0.55 : 0.22
        return current + (target - current) * alpha
    }

    private func updateBPMEstimate() {
        guard fluxCount >= 128, hopSeconds > 0 else { return }
        // Autocorrelate flux history over lags for 75...165 BPM.
        let periodMin = 60.0 / 165.0, periodMax = 60.0 / 75.0
        let lagMin = Swift.max(1, Int(periodMin / hopSeconds))
        let lagMax = Swift.min(fluxCount - 1, Int(periodMax / hopSeconds))
        guard lagMax > lagMin else { return }
        // Copy ordered flux into pre-allocated scratch buffer (zero RT heap allocation).
        let count = Swift.min(fluxCount, orderedFlux.count)
        let s = (fluxWrite - count + fluxHistory.count) % fluxHistory.count
        for i in 0..<count { orderedFlux[i] = fluxHistory[(s + i) % fluxHistory.count] }
        var bestLag = lagMin; var bestVal: Double = -1
        for lag in lagMin...lagMax {
            var sum: Double = 0
            let limit = count - lag
            if limit <= 0 { continue }
            for i in 0..<limit { sum += Double(orderedFlux[i] * orderedFlux[i + lag]) }
            sum /= Double(limit)
            if sum > bestVal { bestVal = sum; bestLag = lag }
        }
        guard bestVal > 0 else { return }
        let bpm = 60.0 / (Double(bestLag) * hopSeconds)
        let clamped = Swift.min(165, Swift.max(75, bpm))
        estimatedBPM = estimatedBPM * 0.85 + clamped * 0.15
    }

    public func snapshot(isTapActive: Bool) -> (meter: DeckMeterSnapshot, slice: WaveformSlice) {
        let peak = Swift.max(peakL, peakR)
        let slice = WaveformSlice(low: lowE, mid: midE, high: highE, peak: peak)
        let meter = DeckMeterSnapshot(
            peakLeft: peakL, peakRight: peakR,
            rmsLeft: rmsL, rmsRight: rmsR,
            lowEnergy: lowE, midEnergy: midE, highEnergy: highE,
            estimatedBPM: estimatedBPM,
            isTapActive: isTapActive
        )
        return (meter, slice)
    }
}
