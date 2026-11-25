import Foundation
import GlassDeckCore

/// Stereo FX unit: tempo-synced echo, Freeverb-style reverb, rhythmic gate.
/// All buffers pre-allocated in init; processBuffer allocates nothing.
public final class DeckFXUnit: @unchecked Sendable {
    private var sampleRate: Double

    // Echo delay: up to 2.0 s @ 96 kHz stereo.
    private let delayCapacityFrames: Int = 192_000
    private let delayStorage: UnsafeMutablePointer<Float>
    private var delayWritePos: Int = 0
    private var fbStateL: Double = 0
    private var fbStateR: Double = 0

    // Reverb: 4 combs + 2 allpasses per channel.
    private let combSizesBase: [Int] = [1557, 1617, 1491, 1422]
    private let allpassSizesBase: [Int] = [556, 441]
    private var combBuffers: [UnsafeMutablePointer<Float>] = []
    private var combCapacities: [Int] = []
    private var combIndices: [Int] = [] // 8: 4 per channel
    private var combFilterState: [Double] = []
    private var allpassBuffers: [UnsafeMutablePointer<Float>] = []
    private var allpassCapacities: [Int] = []
    private var allpassIndices: [Int] = [] // 4: 2 per channel

    // Gate state.
    private var gatePhase: Double = 0
    private var gateEnv: Double = 1

    public init(sampleRate: Double = 48000) {
        self.sampleRate = Swift.max(8000, sampleRate)
        self.delayStorage = UnsafeMutablePointer<Float>.allocate(capacity: delayCapacityFrames * 2)
        self.delayStorage.initialize(repeating: 0, count: delayCapacityFrames * 2)

        // Allocate reverb lines sized for 96 kHz max (scale factor 2 over 44.1k base).
        let scale = 2.2
        for ch in 0..<2 {
            _ = ch
            for size in combSizesBase {
                let cap = Int(Double(size) * scale) + 64
                let p = UnsafeMutablePointer<Float>.allocate(capacity: cap)
                p.initialize(repeating: 0, count: cap)
                combBuffers.append(p)
                combCapacities.append(cap)
            }
        }
        combIndices = Array(repeating: 0, count: combBuffers.count)
        combFilterState = Array(repeating: 0, count: combBuffers.count)
        for _ in 0..<2 {
            for size in allpassSizesBase {
                let cap = Int(Double(size) * scale) + 64
                let p = UnsafeMutablePointer<Float>.allocate(capacity: cap)
                p.initialize(repeating: 0, count: cap)
                allpassBuffers.append(p)
                allpassCapacities.append(cap)
            }
        }
        allpassIndices = Array(repeating: 0, count: allpassBuffers.count)
    }

    deinit {
        delayStorage.deallocate()
        for p in combBuffers { p.deallocate() }
        for p in allpassBuffers { p.deallocate() }
    }

    public func setSampleRate(_ sampleRate: Double) {
        self.sampleRate = Swift.max(8000, sampleRate)
        reset()
    }

    public func reset() {
        delayStorage.initialize(repeating: 0, count: delayCapacityFrames * 2)
        delayWritePos = 0
        fbStateL = 0; fbStateR = 0
        for i in combBuffers.indices {
            combBuffers[i].initialize(repeating: 0, count: combCapacities[i])
            combIndices[i] = 0
            combFilterState[i] = 0
        }
        for i in allpassBuffers.indices {
            allpassBuffers[i].initialize(repeating: 0, count: allpassCapacities[i])
            allpassIndices[i] = 0
        }
        gatePhase = 0; gateEnv = 1
    }

    public func processBuffer(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int, mode: DeckFXMode, wet: Float, enabled: Bool, bpm: Double, beatFraction: Double) {
        guard frameCount > 0 else { return }
        guard enabled else { return } // Pure bypass; dry signal untouched.
        let wetD = Double(Swift.min(Swift.max(wet, 0), 1))
        let dryD = 1.0 - wetD
        let safeBPM = Swift.min(Swift.max(bpm, 40), 240)

        switch mode {
        case .echoOut:
            let beats = Swift.max(0.0625, beatFraction)
            let delaySeconds = (60.0 / safeBPM) * beats
            var delayFrames = Int(delaySeconds * sampleRate)
            delayFrames = Swift.min(Swift.max(delayFrames, 1), delayCapacityFrames - 1)
            let feedback = 0.62
            for i in 0..<frameCount {
                let inL = Double(left[i]); let inR = Double(right[i])
                var readPos = delayWritePos - delayFrames
                if readPos < 0 { readPos += delayCapacityFrames }
                let dL = Double(delayStorage[readPos * 2])
                let dR = Double(delayStorage[readPos * 2 + 1])
                // Gentle lowpass in feedback path (tape character) + ping-pong cross-feed.
                fbStateL += 0.35 * (dL - fbStateL)
                fbStateR += 0.35 * (dR - fbStateR)
                delayStorage[delayWritePos * 2] = Float(inL + fbStateR * feedback)
                delayStorage[delayWritePos * 2 + 1] = Float(inR + fbStateL * feedback)
                delayWritePos += 1
                if delayWritePos >= delayCapacityFrames { delayWritePos = 0 }
                var oL = dryD * inL + wetD * dL
                var oR = dryD * inR + wetD * dR
                if !oL.isFinite { oL = 0 }; if !oR.isFinite { oR = 0 }
                left[i] = Float(oL); right[i] = Float(oR)
            }
        case .reverb:
            let scale = sampleRate / 44100.0
            let combFeedback = 0.84
            let damp = 0.20
            for i in 0..<frameCount {
                let inL = Double(left[i]) * 0.015
                let inR = Double(right[i]) * 0.015
                var accL: Double = 0; var accR: Double = 0
                for c in 0..<4 {
                    // Left combs 0..<4, right combs 4..<8 (offset sizes for stereo width).
                    let li = c
                    let ri = 4 + c
                    let lCap = Swift.min(combCapacities[li], Swift.max(16, Int(Double(combSizesBase[c]) * scale)))
                    let rCap = Swift.min(combCapacities[ri], Swift.max(16, Int(Double(combSizesBase[c]) * scale) + 23))
                    let lIdx = combIndices[li] % lCap
                    let yL = Double(combBuffers[li][lIdx])
                    combFilterState[li] += damp * (yL - combFilterState[li])
                    combBuffers[li][lIdx] = Float(inL + combFilterState[li] * combFeedback)
                    combIndices[li] = lIdx + 1
                    accL += yL
                    let rIdx = combIndices[ri] % rCap
                    let yR = Double(combBuffers[ri][rIdx])
                    combFilterState[ri] += damp * (yR - combFilterState[ri])
                    combBuffers[ri][rIdx] = Float(inR + combFilterState[ri] * combFeedback)
                    combIndices[ri] = rIdx + 1
                    accR += yR
                }
                var vL = accL; var vR = accR
                for a in 0..<2 {
                    let li = a; let ri = 2 + a
                    let lCap = Swift.min(allpassCapacities[li], Swift.max(16, Int(Double(allpassSizesBase[a]) * scale)))
                    let rCap = Swift.min(allpassCapacities[ri], Swift.max(16, Int(Double(allpassSizesBase[a]) * scale) + 23))
                    let lIdx = allpassIndices[li] % lCap
                    let bufL = Double(allpassBuffers[li][lIdx])
                    let outL = -vL + bufL
                    allpassBuffers[li][lIdx] = Float(vL + bufL * 0.5)
                    allpassIndices[li] = lIdx + 1
                    vL = outL
                    let rIdx = allpassIndices[ri] % rCap
                    let bufR = Double(allpassBuffers[ri][rIdx])
                    let outR = -vR + bufR
                    allpassBuffers[ri][rIdx] = Float(vR + bufR * 0.5)
                    allpassIndices[ri] = rIdx + 1
                    vR = outR
                }
                // Freeverb output is sum of combs (~x4); scale to usable level.
                var oL = dryD * Double(left[i]) + wetD * vL * 0.6
                var oR = dryD * Double(right[i]) + wetD * vR * 0.6
                if !oL.isFinite { oL = 0 }; if !oR.isFinite { oR = 0 }
                left[i] = Float(oL); right[i] = Float(oR)
            }
        case .gate:
            // beatFraction <= 0.25 -> 16th note, otherwise 8th note.
            let gateBeats = beatFraction <= 0.25 ? 0.25 : 0.5
            let periodSamples = (60.0 / safeBPM) * gateBeats * sampleRate
            let phaseInc = periodSamples > 0 ? 1.0 / periodSamples : 0
            let envCoeff = 1.0 - exp(-1.0 / (0.004 * sampleRate)) // 4 ms edges
            for i in 0..<frameCount {
                gatePhase += phaseInc
                if gatePhase >= 1 { gatePhase -= 1 }
                let target: Double = gatePhase < 0.5 ? 1.0 : 0.0
                gateEnv += envCoeff * (target - gateEnv)
                let g = (1.0 - wetD) + wetD * gateEnv
                left[i] = Float(Double(left[i]) * g)
                right[i] = Float(Double(right[i]) * g)
            }
        }
    }
}
