import Foundation
import GlassDeckCore

/// Real-time stereo FX unit supporting all 20 Studio DJ FX modes.
/// All buffers and filter states are pre-allocated in `init`; `processBuffer` performs zero heap allocations.
public final class DeckFXUnit: @unchecked Sendable {
    private var sampleRate: Double

    // Long stereo delay: up to 2.0 s @ 96 kHz (echoOut, tapeDelay, dubDelay, spiral).
    private let delayCapacityFrames: Int = 192_000
    private let delayStorage: UnsafeMutablePointer<Float>
    private var delayWritePos: Int = 0
    private var fbStateL: Double = 0
    private var fbStateR: Double = 0
    private var fbBPStateL: Double = 0
    private var fbBPStateR: Double = 0

    // Short modulated stereo delay: 16,384 frames (flanger, chorus, darkHall pre-delay).
    private let modDelayCapacityFrames: Int = 16_384
    private let modDelayStorage: UnsafeMutablePointer<Float>
    private var modWritePos: Int = 0

    // Dedicated beat-repeat loop capture buffer: up to 2.0 s @ 96 kHz stereo.
    private let beatRepeatStorage: UnsafeMutablePointer<Float>
    private var beatRepeatWritePos: Int = 0
    private var beatRepeatPlayPos: Int = 0
    private var beatRepeatCaptured: Int = 0
    private var beatRepeatActive: Bool = false

    // Freeverb-style reverb: 4 combs + 2 allpasses per channel.
    private let combSizesBase: [Int] = [1557, 1617, 1491, 1422]
    private let allpassSizesBase: [Int] = [556, 441]
    private var combBuffers: [UnsafeMutablePointer<Float>] = []
    private var combCapacities: [Int] = []
    private var combIndices: [Int] = [] // 8: 4 per channel
    private var combFilterState: [Double] = []
    private var allpassBuffers: [UnsafeMutablePointer<Float>] = []
    private var allpassCapacities: [Int] = []
    private var allpassIndices: [Int] = [] // 4: 2 per channel

    // Modulation, gate, and filter states.
    private var gatePhase: Double = 0
    private var gateEnv: Double = 1
    private var lfoPhase: Double = 0
    private var lfoPhase2: Double = 0

    // 4-stage cascaded allpass phaser states.
    private var phaserL0: Double = 0, phaserL1: Double = 0, phaserL2: Double = 0, phaserL3: Double = 0
    private var phaserR0: Double = 0, phaserR1: Double = 0, phaserR2: Double = 0, phaserR3: Double = 0
    private var phaserFbL: Double = 0, phaserFbR: Double = 0

    // One-pole / SVF tone-shaping filter states.
    private var lpL: Double = 0, lpR: Double = 0
    private var hpL: Double = 0, hpR: Double = 0
    private var hpPrevInL: Double = 0, hpPrevInR: Double = 0
    private var svfLowL: Double = 0, svfBandL: Double = 0
    private var svfLowR: Double = 0, svfBandR: Double = 0

    // Bit-crusher hold state.
    private var crushCounter: Int = 0
    private var crushHoldL: Double = 0
    private var crushHoldR: Double = 0

    // Deterministic fast PRNG for White Riser.
    private var prngState: UInt32 = 0x9E3779B9

    public init(sampleRate: Double = 48000) {
        self.sampleRate = Swift.max(8000, sampleRate)
        self.delayStorage = UnsafeMutablePointer<Float>.allocate(capacity: delayCapacityFrames * 2)
        self.delayStorage.initialize(repeating: 0, count: delayCapacityFrames * 2)

        self.modDelayStorage = UnsafeMutablePointer<Float>.allocate(capacity: modDelayCapacityFrames * 2)
        self.modDelayStorage.initialize(repeating: 0, count: modDelayCapacityFrames * 2)

        self.beatRepeatStorage = UnsafeMutablePointer<Float>.allocate(capacity: delayCapacityFrames * 2)
        self.beatRepeatStorage.initialize(repeating: 0, count: delayCapacityFrames * 2)

        let scale = 2.2
        for _ in 0..<2 {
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
        modDelayStorage.deallocate()
        beatRepeatStorage.deallocate()
        for p in combBuffers { p.deallocate() }
        for p in allpassBuffers { p.deallocate() }
    }

    public func setSampleRate(_ sampleRate: Double) {
        self.sampleRate = Swift.max(8000, sampleRate)
        reset()
    }

    public func reset() {
        delayStorage.initialize(repeating: 0, count: delayCapacityFrames * 2)
        modDelayStorage.initialize(repeating: 0, count: modDelayCapacityFrames * 2)
        beatRepeatStorage.initialize(repeating: 0, count: delayCapacityFrames * 2)
        delayWritePos = 0
        modWritePos = 0
        beatRepeatWritePos = 0
        beatRepeatPlayPos = 0
        beatRepeatCaptured = 0
        beatRepeatActive = false
        fbStateL = 0; fbStateR = 0
        fbBPStateL = 0; fbBPStateR = 0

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
        lfoPhase = 0; lfoPhase2 = 0
        phaserL0 = 0; phaserL1 = 0; phaserL2 = 0; phaserL3 = 0
        phaserR0 = 0; phaserR1 = 0; phaserR2 = 0; phaserR3 = 0
        phaserFbL = 0; phaserFbR = 0
        lpL = 0; lpR = 0; hpL = 0; hpR = 0; hpPrevInL = 0; hpPrevInR = 0
        svfLowL = 0; svfBandL = 0; svfLowR = 0; svfBandR = 0
        crushCounter = 0; crushHoldL = 0; crushHoldR = 0
    }

    public func processBuffer(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        mode: DeckFXMode,
        wet: Float,
        enabled: Bool,
        bpm: Double,
        beatFraction: Double
    ) {
        guard frameCount > 0 else { return }
        guard enabled else {
            beatRepeatActive = false
            beatRepeatCaptured = 0
            return
        }

        let wetD = Double(Swift.min(Swift.max(wet, 0), 1))
        let dryD = 1.0 - wetD
        let safeBPM = Swift.min(Swift.max(bpm, 40), 240)
        let beats = Swift.max(0.0625, beatFraction)

        if mode != .beatRepeat {
            beatRepeatActive = false
            beatRepeatCaptured = 0
        }

        switch mode {
        case .echoOut:
            processEchoOut(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD, bpm: safeBPM, beats: beats)
        case .tapeDelay:
            processTapeDelay(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD, bpm: safeBPM, beats: beats)
        case .dubDelay:
            processDubDelay(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD, bpm: safeBPM, beats: beats)
        case .reverb:
            processFreeverb(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD, combFeedback: 0.84, damp: 0.20, preDelayFrames: 0)
        case .darkHall:
            let preDelay = Swift.min(modDelayCapacityFrames - 2, Int(0.035 * sampleRate))
            processFreeverb(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD, combFeedback: 0.89, damp: 0.48, preDelayFrames: preDelay)
        case .gate:
            processGate(left: left, right: right, frameCount: frameCount, wet: wetD, bpm: safeBPM, beatFraction: beats)
        case .beatRepeat:
            processBeatRepeat(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD, bpm: safeBPM, beats: beats)
        case .autoPan:
            processAutoPan(left: left, right: right, frameCount: frameCount, wet: wetD, bpm: safeBPM, beats: beats)
        case .tremolo:
            processTremolo(left: left, right: right, frameCount: frameCount, wet: wetD, bpm: safeBPM, beats: beats)
        case .spiral:
            processSpiral(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD, bpm: safeBPM, beats: beats)
        case .flanger:
            processFlanger(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD)
        case .phaser:
            processPhaser(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD)
        case .chorus:
            processChorus(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD)
        case .vinylWarmth:
            processVinylWarmth(left: left, right: right, frameCount: frameCount, wet: wetD)
        case .radioFilter:
            processRadioFilter(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD)
        case .bitCrush:
            processBitCrush(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD)
        case .overdrive:
            processOverdrive(left: left, right: right, frameCount: frameCount, dry: dryD, wet: wetD)
        case .subBoost:
            processSubBoost(left: left, right: right, frameCount: frameCount, wet: wetD)
        case .noiseSweep:
            processNoiseSweep(left: left, right: right, frameCount: frameCount, wet: wetD, bpm: safeBPM, beats: beats)
        case .hpWash:
            processHPWash(left: left, right: right, frameCount: frameCount, wet: wetD)
        }
    }

    // MARK: - 1-5: Time & Space

    private func processEchoOut(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let delayFrames = Swift.min(Swift.max(Int((60.0 / bpm) * beats * sampleRate), 1), delayCapacityFrames - 1)
        let feedback = 0.62
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            var readPos = delayWritePos - delayFrames
            if readPos < 0 { readPos += delayCapacityFrames }
            let dL = Double(delayStorage[readPos * 2])
            let dR = Double(delayStorage[readPos * 2 + 1])
            fbStateL += 0.35 * (dL - fbStateL)
            fbStateR += 0.35 * (dR - fbStateR)
            delayStorage[delayWritePos * 2] = Self.clampFloat(inL + fbStateR * feedback)
            delayStorage[delayWritePos * 2 + 1] = Self.clampFloat(inR + fbStateL * feedback)
            delayWritePos = (delayWritePos + 1) % delayCapacityFrames
            left[i] = Self.clampFloat(dry * inL + wet * dL)
            right[i] = Self.clampFloat(dry * inR + wet * dR)
        }
    }

    private func processTapeDelay(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let baseFrames = Double(Swift.min(Swift.max(Int((60.0 / bpm) * beats * sampleRate), 32), delayCapacityFrames - 64))
        let lfoInc = (2.0 * Double.pi * 1.4) / sampleRate
        let feedback = 0.58
        for i in 0..<frameCount {
            lfoPhase += lfoInc
            if lfoPhase >= 2.0 * Double.pi { lfoPhase -= 2.0 * Double.pi }
            let wow = sin(lfoPhase) * (0.0018 * sampleRate)
            let delayOffset = Swift.max(1.0, Swift.min(Double(delayCapacityFrames - 2), baseFrames + wow))
            let (dL, dR) = readLinearDelay(offsetFrames: delayOffset)

            let inL = Double(left[i]); let inR = Double(right[i])
            fbStateL += 0.24 * (dL - fbStateL)
            fbStateR += 0.24 * (dR - fbStateR)
            let satL = tanh((inL + fbStateL * feedback) * 1.05)
            let satR = tanh((inR + fbStateR * feedback) * 1.05)
            delayStorage[delayWritePos * 2] = Self.clampFloat(satL)
            delayStorage[delayWritePos * 2 + 1] = Self.clampFloat(satR)
            delayWritePos = (delayWritePos + 1) % delayCapacityFrames
            left[i] = Self.clampFloat(dry * inL + wet * dL)
            right[i] = Self.clampFloat(dry * inR + wet * dR)
        }
    }

    private func processDubDelay(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let delayFrames = Swift.min(Swift.max(Int((60.0 / bpm) * beats * sampleRate), 1), delayCapacityFrames - 1)
        let f = 2.0 * sin(Double.pi * Swift.min(1300.0, sampleRate * 0.4) / sampleRate)
        let q = 0.55
        let feedback = 0.72
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            var readPos = delayWritePos - delayFrames
            if readPos < 0 { readPos += delayCapacityFrames }
            let dL = Double(delayStorage[readPos * 2])
            let dR = Double(delayStorage[readPos * 2 + 1])

            // Resonant bandpass inside feedback path.
            let hpFbL = dL - fbStateL - q * fbBPStateL
            fbBPStateL += f * hpFbL
            fbStateL += f * fbBPStateL

            let hpFbR = dR - fbStateR - q * fbBPStateR
            fbBPStateR += f * hpFbR
            fbStateR += f * fbBPStateR

            delayStorage[delayWritePos * 2] = Self.clampFloat(tanh(inL + fbBPStateR * feedback))
            delayStorage[delayWritePos * 2 + 1] = Self.clampFloat(tanh(inR + fbBPStateL * feedback))
            delayWritePos = (delayWritePos + 1) % delayCapacityFrames
            left[i] = Self.clampFloat(dry * inL + wet * fbBPStateL * 1.15)
            right[i] = Self.clampFloat(dry * inR + wet * fbBPStateR * 1.15)
        }
    }

    private func processFreeverb(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double,
        combFeedback: Double,
        damp: Double,
        preDelayFrames: Int
    ) {
        let scale = sampleRate / 44100.0
        for i in 0..<frameCount {
            let rawL = Double(left[i])
            let rawR = Double(right[i])

            var srcL = rawL
            var srcR = rawR
            if preDelayFrames > 0 {
                modDelayStorage[modWritePos * 2] = Float(rawL)
                modDelayStorage[modWritePos * 2 + 1] = Float(rawR)
                var prePos = modWritePos - preDelayFrames
                if prePos < 0 { prePos += modDelayCapacityFrames }
                srcL = Double(modDelayStorage[prePos * 2])
                srcR = Double(modDelayStorage[prePos * 2 + 1])
                modWritePos = (modWritePos + 1) % modDelayCapacityFrames
            }

            let inL = srcL * 0.015
            let inR = srcR * 0.015
            var accL: Double = 0; var accR: Double = 0
            for c in 0..<4 {
                let li = c; let ri = 4 + c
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
            left[i] = Self.clampFloat(dry * rawL + wet * vL * 0.6)
            right[i] = Self.clampFloat(dry * rawR + wet * vR * 0.6)
        }
    }

    // MARK: - 6-10: Rhythmic

    private func processGate(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        wet: Double,
        bpm: Double,
        beatFraction: Double
    ) {
        let gateBeats = beatFraction <= 0.25 ? 0.25 : 0.5
        let periodSamples = (60.0 / bpm) * gateBeats * sampleRate
        let phaseInc = periodSamples > 0 ? 1.0 / periodSamples : 0
        let envCoeff = 1.0 - exp(-1.0 / (0.004 * sampleRate))
        for i in 0..<frameCount {
            gatePhase += phaseInc
            if gatePhase >= 1 { gatePhase -= 1 }
            let target: Double = gatePhase < 0.5 ? 1.0 : 0.0
            gateEnv += envCoeff * (target - gateEnv)
            let g = (1.0 - wet) + wet * gateEnv
            left[i] = Self.clampFloat(Double(left[i]) * g)
            right[i] = Self.clampFloat(Double(right[i]) * g)
        }
    }

    private func processBeatRepeat(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let loopLen = Swift.min(Swift.max(Int((60.0 / bpm) * beats * sampleRate), 512), delayCapacityFrames - 1)
        if !beatRepeatActive {
            beatRepeatActive = true
            beatRepeatWritePos = 0
            beatRepeatPlayPos = 0
            beatRepeatCaptured = 0
        }

        let xfadeSamples = Swift.min(128, loopLen / 8)
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            if beatRepeatCaptured < loopLen {
                beatRepeatStorage[beatRepeatWritePos * 2] = Float(inL)
                beatRepeatStorage[beatRepeatWritePos * 2 + 1] = Float(inR)
                beatRepeatWritePos += 1
                beatRepeatCaptured += 1
            } else {
                let idx = beatRepeatPlayPos % loopLen
                var loopL = Double(beatRepeatStorage[idx * 2])
                var loopR = Double(beatRepeatStorage[idx * 2 + 1])

                // Smooth 3 ms micro-envelope at loop edge + subtle rhythmic pulse.
                var env = 1.0
                if idx < xfadeSamples {
                    env = Double(idx) / Double(xfadeSamples)
                } else if idx > loopLen - xfadeSamples {
                    env = Double(loopLen - idx) / Double(xfadeSamples)
                }
                loopL *= env * 0.92
                loopR *= env * 0.92

                beatRepeatPlayPos = (idx + 1) % loopLen
                left[i] = Self.clampFloat(dry * inL + wet * loopL)
                right[i] = Self.clampFloat(dry * inR + wet * loopR)
            }
        }
    }

    private func processAutoPan(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let periodSamples = (60.0 / bpm) * (beats * 2.0) * sampleRate
        let phaseInc = periodSamples > 0 ? (2.0 * Double.pi) / periodSamples : 0
        for i in 0..<frameCount {
            lfoPhase += phaseInc
            if lfoPhase >= 2.0 * Double.pi { lfoPhase -= 2.0 * Double.pi }
            let pan = 0.5 + 0.5 * sin(lfoPhase) // 0..1
            let theta = pan * (Double.pi * 0.5)
            let gL = (1.0 - wet) + wet * (cos(theta) * 1.35)
            let gR = (1.0 - wet) + wet * (sin(theta) * 1.35)
            left[i] = Self.clampFloat(Double(left[i]) * gL)
            right[i] = Self.clampFloat(Double(right[i]) * gR)
        }
    }

    private func processTremolo(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let periodSamples = (60.0 / bpm) * beats * sampleRate
        let phaseInc = periodSamples > 0 ? (2.0 * Double.pi) / periodSamples : 0
        for i in 0..<frameCount {
            lfoPhase += phaseInc
            if lfoPhase >= 2.0 * Double.pi { lfoPhase -= 2.0 * Double.pi }
            let modL = 0.15 + 0.85 * (0.5 + 0.5 * sin(lfoPhase))
            let modR = 0.15 + 0.85 * (0.5 + 0.5 * sin(lfoPhase + 0.45))
            let gL = (1.0 - wet) + wet * modL
            let gR = (1.0 - wet) + wet * modR
            left[i] = Self.clampFloat(Double(left[i]) * gL)
            right[i] = Self.clampFloat(Double(right[i]) * gR)
        }
    }

    private func processSpiral(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let maxDelay = Swift.min(Double(delayCapacityFrames - 8), (60.0 / bpm) * beats * sampleRate)
        let lfoInc = (2.0 * Double.pi * 0.75) / sampleRate
        let f = 2.0 * sin(Double.pi * Swift.min(2400.0, sampleRate * 0.4) / sampleRate)
        let feedback = 0.68
        for i in 0..<frameCount {
            lfoPhase += lfoInc
            if lfoPhase >= 2.0 * Double.pi { lfoPhase -= 2.0 * Double.pi }
            let swept = Swift.max(64.0, maxDelay * (0.55 + 0.40 * sin(lfoPhase)))
            let (dL, dR) = readLinearDelay(offsetFrames: swept)

            let inL = Double(left[i]); let inR = Double(right[i])
            let hpL = dL - fbStateL - 0.5 * fbBPStateL
            fbBPStateL += f * hpL
            fbStateL += f * fbBPStateL

            let hpR = dR - fbStateR - 0.5 * fbBPStateR
            fbBPStateR += f * hpR
            fbStateR += f * fbBPStateR

            delayStorage[delayWritePos * 2] = Self.clampFloat(inL + fbBPStateR * feedback)
            delayStorage[delayWritePos * 2 + 1] = Self.clampFloat(inR + fbBPStateL * feedback)
            delayWritePos = (delayWritePos + 1) % delayCapacityFrames
            left[i] = Self.clampFloat(dry * inL + wet * dL)
            right[i] = Self.clampFloat(dry * inR + wet * dR)
        }
    }

    // MARK: - 11-15: Modulation

    private func processFlanger(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double
    ) {
        let minDelay = 0.0004 * sampleRate
        let maxDelay = 0.0070 * sampleRate
        let lfoInc = (2.0 * Double.pi * 0.42) / sampleRate
        let feedback = 0.58
        for i in 0..<frameCount {
            lfoPhase += lfoInc
            if lfoPhase >= 2.0 * Double.pi { lfoPhase -= 2.0 * Double.pi }
            let sweepL = minDelay + (maxDelay - minDelay) * (0.5 + 0.5 * sin(lfoPhase))
            let sweepR = minDelay + (maxDelay - minDelay) * (0.5 + 0.5 * sin(lfoPhase + 0.6))
            let dL = readLinearModDelayChannel(offsetFrames: sweepL, channel: 0)
            let dR = readLinearModDelayChannel(offsetFrames: sweepR, channel: 1)

            let inL = Double(left[i]); let inR = Double(right[i])
            modDelayStorage[modWritePos * 2] = Self.clampFloat(inL + dL * feedback)
            modDelayStorage[modWritePos * 2 + 1] = Self.clampFloat(inR + dR * feedback)
            modWritePos = (modWritePos + 1) % modDelayCapacityFrames

            left[i] = Self.clampFloat((dry + 0.5 * wet) * inL + wet * 0.72 * dL)
            right[i] = Self.clampFloat((dry + 0.5 * wet) * inR + wet * 0.72 * dR)
        }
    }

    private func processPhaser(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double
    ) {
        let lfoInc = (2.0 * Double.pi * 0.55) / sampleRate
        let minHz = 280.0
        let maxHz = 3600.0
        let feedback = 0.45
        for i in 0..<frameCount {
            lfoPhase += lfoInc
            if lfoPhase >= 2.0 * Double.pi { lfoPhase -= 2.0 * Double.pi }
            let freqL = minHz + (maxHz - minHz) * (0.5 + 0.5 * sin(lfoPhase))
            let freqR = minHz + (maxHz - minHz) * (0.5 + 0.5 * sin(lfoPhase + 0.8))
            let aL = phaserCoeff(freq: freqL)
            let aR = phaserCoeff(freq: freqR)

            let inL = Double(left[i]); let inR = Double(right[i])
            var yL = inL + phaserFbL * feedback
            yL = allpassStep(yL, coeff: aL, state: &phaserL0)
            yL = allpassStep(yL, coeff: aL, state: &phaserL1)
            yL = allpassStep(yL, coeff: aL, state: &phaserL2)
            yL = allpassStep(yL, coeff: aL, state: &phaserL3)
            phaserFbL = tanh(yL)

            var yR = inR + phaserFbR * feedback
            yR = allpassStep(yR, coeff: aR, state: &phaserR0)
            yR = allpassStep(yR, coeff: aR, state: &phaserR1)
            yR = allpassStep(yR, coeff: aR, state: &phaserR2)
            yR = allpassStep(yR, coeff: aR, state: &phaserR3)
            phaserFbR = tanh(yR)

            left[i] = Self.clampFloat(dry * inL + wet * (inL + yL) * 0.55)
            right[i] = Self.clampFloat(dry * inR + wet * (inR + yR) * 0.55)
        }
    }

    private func processChorus(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double
    ) {
        let minDelay = 0.012 * sampleRate
        let maxDelay = 0.024 * sampleRate
        let lfoInc = (2.0 * Double.pi * 0.85) / sampleRate
        for i in 0..<frameCount {
            lfoPhase += lfoInc
            if lfoPhase >= 2.0 * Double.pi { lfoPhase -= 2.0 * Double.pi }
            let d1 = minDelay + (maxDelay - minDelay) * (0.5 + 0.5 * sin(lfoPhase))
            let d2 = minDelay + (maxDelay - minDelay) * (0.5 + 0.5 * cos(lfoPhase))

            let inL = Double(left[i]); let inR = Double(right[i])
            modDelayStorage[modWritePos * 2] = Self.clampFloat(inL)
            modDelayStorage[modWritePos * 2 + 1] = Self.clampFloat(inR)

            let vL = readLinearModDelayChannel(offsetFrames: d1, channel: 0)
            let vR = readLinearModDelayChannel(offsetFrames: d2, channel: 1)
            modWritePos = (modWritePos + 1) % modDelayCapacityFrames

            left[i] = Self.clampFloat((dry + 0.5 * wet) * inL + wet * 0.72 * vL)
            right[i] = Self.clampFloat((dry + 0.5 * wet) * inR + wet * 0.72 * vR)
        }
    }

    private func processVinylWarmth(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        wet: Double
    ) {
        let cutoff = 7500.0
        let alpha = 1.0 - exp(-2.0 * Double.pi * cutoff / sampleRate)
        let drive = 1.0 + wet * 2.2
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            let satL = tanh(inL * drive) / tanh(drive)
            let satR = tanh(inR * drive) / tanh(drive)
            lpL += alpha * (satL - lpL)
            lpR += alpha * (satR - lpR)
            left[i] = Self.clampFloat((1.0 - wet) * inL + wet * lpL)
            right[i] = Self.clampFloat((1.0 - wet) * inR + wet * lpR)
        }
    }

    private func processRadioFilter(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double
    ) {
        let hpAlpha = exp(-2.0 * Double.pi * 350.0 / sampleRate)
        let lpAlpha = 1.0 - exp(-2.0 * Double.pi * 3400.0 / sampleRate)
        let drive = 1.0 + wet * 2.4
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            hpL = hpAlpha * (hpL + inL - hpPrevInL)
            hpPrevInL = inL
            hpR = hpAlpha * (hpR + inR - hpPrevInR)
            hpPrevInR = inR

            lpL += lpAlpha * (hpL - lpL)
            lpR += lpAlpha * (hpR - lpR)

            let shapedL = tanh(lpL * drive) * 0.9
            let shapedR = tanh(lpR * drive) * 0.9
            left[i] = Self.clampFloat(dry * inL + wet * shapedL)
            right[i] = Self.clampFloat(dry * inR + wet * shapedR)
        }
    }

    // MARK: - 16-20: Club Power

    private func processBitCrush(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double
    ) {
        let holdFrames = Swift.max(1, 1 + Int(wet * 14.0))
        let bits = Swift.max(3.5, 16.0 - wet * 11.5)
        let levels = pow(2.0, bits)
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            if crushCounter <= 0 {
                crushHoldL = (inL * levels).rounded() / levels
                crushHoldR = (inR * levels).rounded() / levels
                crushCounter = holdFrames
            }
            crushCounter -= 1
            left[i] = Self.clampFloat(dry * inL + wet * crushHoldL)
            right[i] = Self.clampFloat(dry * inR + wet * crushHoldR)
        }
    }

    private func processOverdrive(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        dry: Double,
        wet: Double
    ) {
        let drive = 1.0 + wet * 7.5
        let norm = 1.0 / tanh(drive * 0.75)
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            let dL = (inL >= 0 ? tanh(inL * drive) : tanh(inL * drive * 0.85)) * norm
            let dR = (inR >= 0 ? tanh(inR * drive) : tanh(inR * drive * 0.85)) * norm
            left[i] = Self.clampFloat(dry * inL + wet * dL)
            right[i] = Self.clampFloat(dry * inR + wet * dR)
        }
    }

    private func processSubBoost(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        wet: Double
    ) {
        let f = 2.0 * sin(Double.pi * Swift.min(85.0, sampleRate * 0.4) / sampleRate)
        let q = 0.72
        let boost = wet * 2.2
        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            let hpSubL = inL - svfLowL - q * svfBandL
            svfBandL += f * hpSubL
            svfLowL += f * svfBandL

            let hpSubR = inR - svfLowR - q * svfBandR
            svfBandR += f * hpSubR
            svfLowR += f * svfBandR

            let outL = tanh(inL + svfLowL * boost + svfBandL * wet * 0.35)
            let outR = tanh(inR + svfLowR * boost + svfBandR * wet * 0.35)
            left[i] = Self.clampFloat(outL)
            right[i] = Self.clampFloat(outR)
        }
    }

    private func processNoiseSweep(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        wet: Double,
        bpm: Double,
        beats: Double
    ) {
        let cycleSamples = (60.0 / bpm) * (beats * 4.0) * sampleRate
        let phaseInc = cycleSamples > 0 ? 1.0 / cycleSamples : 0
        let centerHz = 250.0 + wet * 6000.0
        let f = 2.0 * sin(Double.pi * Swift.min(centerHz, sampleRate * 0.42) / sampleRate)
        let q = 0.32
        for i in 0..<frameCount {
            lfoPhase += phaseInc
            if lfoPhase >= 1.0 { lfoPhase -= 1.0 }
            let whiteL = nextWhiteNoise()
            let whiteR = nextWhiteNoise()

            let hpNL = whiteL - svfLowL - q * svfBandL
            svfBandL += f * hpNL
            svfLowL += f * svfBandL

            let hpNR = whiteR - svfLowR - q * svfBandR
            svfBandR += f * hpNR
            svfLowR += f * svfBandR

            let riserGain = wet * (0.14 + 0.16 * lfoPhase)
            left[i] = Self.clampFloat(Double(left[i]) + svfBandL * riserGain)
            right[i] = Self.clampFloat(Double(right[i]) + svfBandR * riserGain)
        }
    }

    private func processHPWash(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int,
        wet: Double
    ) {
        let cutoff = 30.0 * pow(75.0, wet) // 30 Hz -> ~2250 Hz
        let hpAlpha = exp(-2.0 * Double.pi * Swift.min(cutoff, sampleRate * 0.42) / sampleRate)
        let scale = sampleRate / 44100.0
        let combFeedback = 0.86
        let damp = 0.24

        for i in 0..<frameCount {
            let inL = Double(left[i]); let inR = Double(right[i])
            hpL = hpAlpha * (hpL + inL - hpPrevInL)
            hpPrevInL = inL
            hpR = hpAlpha * (hpR + inR - hpPrevInR)
            hpPrevInR = inR

            let washInL = hpL * 0.015
            let washInR = hpR * 0.015
            var accL: Double = 0; var accR: Double = 0
            for c in 0..<4 {
                let li = c; let ri = 4 + c
                let lCap = Swift.min(combCapacities[li], Swift.max(16, Int(Double(combSizesBase[c]) * scale)))
                let rCap = Swift.min(combCapacities[ri], Swift.max(16, Int(Double(combSizesBase[c]) * scale) + 23))
                let lIdx = combIndices[li] % lCap
                let yL = Double(combBuffers[li][lIdx])
                combFilterState[li] += damp * (yL - combFilterState[li])
                combBuffers[li][lIdx] = Float(washInL + combFilterState[li] * combFeedback)
                combIndices[li] = lIdx + 1
                accL += yL

                let rIdx = combIndices[ri] % rCap
                let yR = Double(combBuffers[ri][rIdx])
                combFilterState[ri] += damp * (yR - combFilterState[ri])
                combBuffers[ri][rIdx] = Float(washInR + combFilterState[ri] * combFeedback)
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
            left[i] = Self.clampFloat((1.0 - wet * 0.65) * hpL + wet * vL * 0.68)
            right[i] = Self.clampFloat((1.0 - wet * 0.65) * hpR + wet * vR * 0.68)
        }
    }

    // MARK: - Helpers (RT-safe, zero allocations)

    @inline(__always)
    private func readLinearDelay(offsetFrames: Double) -> (Double, Double) {
        let baseIdx = Int(offsetFrames)
        let frac = offsetFrames - Double(baseIdx)
        var pos0 = delayWritePos - baseIdx
        if pos0 < 0 { pos0 += delayCapacityFrames }
        var pos1 = pos0 - 1
        if pos1 < 0 { pos1 += delayCapacityFrames }

        let l0 = Double(delayStorage[pos0 * 2])
        let l1 = Double(delayStorage[pos1 * 2])
        let r0 = Double(delayStorage[pos0 * 2 + 1])
        let r1 = Double(delayStorage[pos1 * 2 + 1])
        return (l0 + (l1 - l0) * frac, r0 + (r1 - r0) * frac)
    }

    @inline(__always)
    private func readLinearModDelayChannel(offsetFrames: Double, channel: Int) -> Double {
        let baseIdx = Int(offsetFrames)
        let frac = offsetFrames - Double(baseIdx)
        var pos0 = modWritePos - baseIdx
        if pos0 < 0 { pos0 += modDelayCapacityFrames }
        var pos1 = pos0 - 1
        if pos1 < 0 { pos1 += modDelayCapacityFrames }
        let s0 = Double(modDelayStorage[pos0 * 2 + channel])
        let s1 = Double(modDelayStorage[pos1 * 2 + channel])
        return s0 + (s1 - s0) * frac
    }

    @inline(__always)
    private func phaserCoeff(freq: Double) -> Double {
        let t = tan(Double.pi * Swift.min(freq, sampleRate * 0.42) / sampleRate)
        return (1.0 - t) / (1.0 + t)
    }

    @inline(__always)
    private func allpassStep(_ input: Double, coeff: Double, state: inout Double) -> Double {
        let y = -coeff * input + state
        state = input + coeff * y
        return y
    }

    @inline(__always)
    private func nextWhiteNoise() -> Double {
        var x = prngState
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        prngState = x
        return (Double(x) / Double(UInt32.max)) * 2.0 - 1.0
    }

    @inline(__always)
    private static func clampFloat(_ x: Double) -> Float {
        guard x.isFinite else { return 0 }
        return Float(Swift.min(Swift.max(x, -4.0), 4.0))
    }
}
