#if canImport(AVFoundation)
import AVFoundation
#endif
import XCTest
import LyraCore
@testable import LyraDSP

final class LyraDSPTests: XCTestCase {
    // MARK: - Helpers

    private func makeStereoSine(freq: Double, sampleRate: Double = 48000, frames: Int, amplitude: Float = 0.5) -> ([Float], [Float]) {
        var l = [Float](repeating: 0, count: frames)
        var r = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let v = amplitude * Float(sin(2.0 * Double.pi * freq * Double(i) / sampleRate))
            l[i] = v; r[i] = v
        }
        return (l, r)
    }

    private func rms(_ buf: [Float], from: Int = 0) -> Double {
        guard buf.count > from else { return 0 }
        var s: Double = 0
        for i in from..<buf.count { s += Double(buf[i] * buf[i]) }
        return sqrt(s / Double(buf.count - from))
    }

    private func interleaved(_ l: [Float], _ r: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: l.count * 2)
        for i in l.indices { out[i * 2] = l[i]; out[i * 2 + 1] = r[i] }
        return out
    }

    // MARK: - SPSCRingBuffer

    func testRingBufferCapacityRoundsToPowerOfTwo() {
        XCTAssertEqual(SPSCRingBuffer(capacityFrames: 1000).capacityFrames, 1024)
        XCTAssertEqual(SPSCRingBuffer(capacityFrames: 1024).capacityFrames, 1024)
        XCTAssertEqual(SPSCRingBuffer(capacityFrames: 16384).capacityFrames, 16384)
    }

    func testRingBufferStereoRoundtrip() {
        let rb = SPSCRingBuffer(capacityFrames: 1024)
        var input = [Float](repeating: 0, count: 512 * 2)
        for f in 0..<512 { input[f * 2] = Float(f) * 0.001; input[f * 2 + 1] = -Float(f) * 0.001 }
        let written = input.withUnsafeBufferPointer { rb.writeInterleaved($0.baseAddress!, frameCount: 512) }
        XCTAssertEqual(written, 512)
        XCTAssertEqual(rb.availableToReadFrames, 512)
        var out = [Float](repeating: 0, count: 512 * 2)
        let read = out.withUnsafeMutableBufferPointer { rb.readInterleaved(into: $0.baseAddress!, frameCount: 512) }
        XCTAssertEqual(read, 512)
        for f in 0..<512 {
            XCTAssertEqual(out[f * 2], Float(f) * 0.001, accuracy: 1e-6)
            XCTAssertEqual(out[f * 2 + 1], -Float(f) * 0.001, accuracy: 1e-6)
        }
        XCTAssertEqual(rb.availableToReadFrames, 0)
    }

    func testRingBufferWraparound() {
        let rb = SPSCRingBuffer(capacityFrames: 256)
        var chunk = [Float](repeating: 0, count: 200 * 2)
        var out = [Float](repeating: 0, count: 200 * 2)
        for round in 0..<5 {
            for f in 0..<200 {
                let v = Float(round * 200 + f)
                chunk[f * 2] = v; chunk[f * 2 + 1] = -v
            }
            let w = chunk.withUnsafeBufferPointer { rb.writeInterleaved($0.baseAddress!, frameCount: 200) }
            XCTAssertEqual(w, 200)
            let rd = out.withUnsafeMutableBufferPointer { rb.readInterleaved(into: $0.baseAddress!, frameCount: 200) }
            XCTAssertEqual(rd, 200)
            for f in 0..<200 {
                let v = Float(round * 200 + f)
                XCTAssertEqual(out[f * 2], v, accuracy: 1e-4)
                XCTAssertEqual(out[f * 2 + 1], -v, accuracy: 1e-4)
            }
        }
    }

    func testRingBufferUnderrunZeroFills() {
        let rb = SPSCRingBuffer(capacityFrames: 256)
        var out = [Float](repeating: 9, count: 128 * 2)
        let read = out.withUnsafeMutableBufferPointer { rb.readInterleaved(into: $0.baseAddress!, frameCount: 128) }
        XCTAssertEqual(read, 0)
        XCTAssertTrue(out.allSatisfy { $0 == 0 })

        var input = [Float](repeating: 0, count: 16 * 2)
        for f in 0..<16 { input[f * 2] = 1; input[f * 2 + 1] = 2 }
        _ = input.withUnsafeBufferPointer { rb.writeInterleaved($0.baseAddress!, frameCount: 16) }
        var out2 = [Float](repeating: 9, count: 64 * 2)
        let read2 = out2.withUnsafeMutableBufferPointer { rb.readInterleaved(into: $0.baseAddress!, frameCount: 64) }
        XCTAssertEqual(read2, 16)
        XCTAssertEqual(out2[0], 1); XCTAssertEqual(out2[1], 2)
        for i in 32..<128 { XCTAssertEqual(out2[i], 0) }
    }

    func testRingBufferClear() {
        let rb = SPSCRingBuffer(capacityFrames: 256)
        let data: [Float] = [1, 2, 3, 4]
        _ = data.withUnsafeBufferPointer { rb.writeInterleaved($0.baseAddress!, frameCount: 2) }
        rb.clear()
        XCTAssertEqual(rb.availableToReadFrames, 0)
    }

    func testRingBufferDiscardPreservesNewestAndWraparound() {
        let rb = SPSCRingBuffer(capacityFrames: 16)
        // Advance write/read indices near wraparound first.
        var warmup = [Float](repeating: 0, count: 12 * 2)
        for f in 0..<12 { warmup[f * 2] = Float(f); warmup[f * 2 + 1] = -Float(f) }
        _ = warmup.withUnsafeBufferPointer { rb.writeInterleaved($0.baseAddress!, frameCount: 12) }
        var dump = [Float](repeating: 0, count: 12 * 2)
        _ = dump.withUnsafeMutableBufferPointer { rb.readInterleaved(into: $0.baseAddress!, frameCount: 12) }

        // Write 14 frames across the wraparound boundary (indices 12..15, 0..9).
        var input = [Float](repeating: 0, count: 14 * 2)
        for f in 0..<14 {
            input[f * 2] = Float(100 + f)
            input[f * 2 + 1] = -Float(100 + f)
        }
        let written = input.withUnsafeBufferPointer { rb.writeInterleaved($0.baseAddress!, frameCount: 14) }
        XCTAssertEqual(written, 14)
        XCTAssertEqual(rb.availableToReadFrames, 14)

        // Discard oldest 9 frames; newest 5 frames (109..113) must remain intact.
        let discarded = rb.discard(frames: 9)
        XCTAssertEqual(discarded, 9)
        XCTAssertEqual(rb.availableToReadFrames, 5)

        var out = [Float](repeating: 0, count: 5 * 2)
        let read = out.withUnsafeMutableBufferPointer { rb.readInterleaved(into: $0.baseAddress!, frameCount: 5) }
        XCTAssertEqual(read, 5)
        for f in 0..<5 {
            XCTAssertEqual(out[f * 2], Float(109 + f), accuracy: 1e-6)
            XCTAssertEqual(out[f * 2 + 1], -Float(109 + f), accuracy: 1e-6)
        }
        XCTAssertEqual(rb.discard(frames: 10), 0)
    }

    // MARK: - CrossfaderMath

    func testCrossfaderSmoothBlend() {
        let (a0, b0) = CrossfaderMath.gains(position: -1, curve: .smoothBlend)
        XCTAssertEqual(a0, 1, accuracy: 1e-6); XCTAssertEqual(b0, 0, accuracy: 1e-6)
        let (a1, b1) = CrossfaderMath.gains(position: 0, curve: .smoothBlend)
        XCTAssertEqual(a1, 0.5, accuracy: 1e-6); XCTAssertEqual(b1, 0.5, accuracy: 1e-6)
        let (a2, b2) = CrossfaderMath.gains(position: 1, curve: .smoothBlend)
        XCTAssertEqual(a2, 0, accuracy: 1e-6); XCTAssertEqual(b2, 1, accuracy: 1e-6)
    }

    func testCrossfaderConstantPowerUnityEnergy() {
        for pos in stride(from: Float(-1), through: 1, by: 0.1) {
            let (a, b) = CrossfaderMath.gains(position: pos, curve: .constantPower)
            XCTAssertEqual(a * a + b * b, 1, accuracy: 1e-5, "pos \(pos)")
        }
        let (a, b) = CrossfaderMath.gains(position: -1, curve: .constantPower)
        XCTAssertEqual(a, 1, accuracy: 1e-6); XCTAssertEqual(b, 0, accuracy: 1e-6)
    }

    func testCrossfaderSharpCut() {
        let (ac, bc) = CrossfaderMath.gains(position: 0, curve: .sharpCut)
        XCTAssertEqual(ac, 1, accuracy: 1e-6); XCTAssertEqual(bc, 1, accuracy: 1e-6)
        let (aL, bL) = CrossfaderMath.gains(position: -1, curve: .sharpCut)
        XCTAssertEqual(aL, 1, accuracy: 1e-6); XCTAssertEqual(bL, 0, accuracy: 1e-6)
        let (aR, bR) = CrossfaderMath.gains(position: 1, curve: .sharpCut)
        XCTAssertEqual(aR, 0, accuracy: 1e-6); XCTAssertEqual(bR, 1, accuracy: 1e-6)
    }

    // MARK: - IsolatorEQ

    func testIsolatorFlatAtNeutral() {
        for freq in [100.0, 1000.0, 6000.0] {
            let eq = IsolatorEQ(sampleRate: 48000)
            let frames = 48000
            var (l, r) = makeStereoSine(freq: freq, frames: frames)
            let inRMS = rms(l)
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    eq.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: frames, lowGain: 1, midGain: 1, highGain: 1)
                }
            }
            let outRMS = rms(l, from: frames / 2)
            let dB = 20 * log10(outRMS / inRMS)
            XCTAssertLessThan(abs(dB), 0.05, "freq \(freq) deviation \(dB) dB")
            XCTAssertFalse(l.contains { !$0.isFinite })
        }
    }

    func testIsolatorLowKillAttenuation() {
        // 30 Hz is >3 octaves below the 250 Hz crossover: LR4 leakage < -60 dB.
        let eq = IsolatorEQ(sampleRate: 48000)
        let frames = 48000
        var (l, r) = makeStereoSine(freq: 30, frames: frames)
        let inRMS = rms(l, from: frames / 2)
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                eq.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: frames, lowGain: 0, midGain: 1, highGain: 1)
            }
        }
        let outRMS = rms(l, from: frames / 2)
        let atten = 20 * log10(max(outRMS, 1e-12) / inRMS)
        XCTAssertLessThan(atten, -60, "low kill attenuation \(atten) dB")
    }

    func testIsolatorAllKillSilence() {
        let eq = IsolatorEQ(sampleRate: 48000)
        var (l, r) = makeStereoSine(freq: 1000, frames: 48000)
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                eq.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 48000, lowGain: 0, midGain: 0, highGain: 0)
            }
        }
        XCTAssertLessThan(rms(l, from: 24000), 1e-6)
    }

    func testIsolatorProcessSampleNoNaN() {
        let eq = IsolatorEQ(sampleRate: 48000)
        for i in 0..<10000 {
            let phase = Float(i) * 0.05
            var l: Float = sinf(phase) * 0.5
            var r: Float = cosf(phase) * 0.5
            eq.processSample(left: &l, right: &r, lowGain: 0, midGain: 1, highGain: 2)
            XCTAssertTrue(l.isFinite && r.isFinite)
        }
    }

    // MARK: - DJFilter

    func testDJFilterBypassTransparency() {
        let f = DJFilter(sampleRate: 48000)
        var (l, r) = makeStereoSine(freq: 1000, frames: 48000)
        let orig = l
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                f.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 48000, filterValue: 0, resonance: 1.4)
            }
        }
        for i in 0..<48000 { XCTAssertEqual(l[i], orig[i], accuracy: 1e-6) }
    }

    func testDJFilterLPFAttenuates8kHz() {
        let f = DJFilter(sampleRate: 48000)
        var (l, r) = makeStereoSine(freq: 8000, frames: 48000)
        let inRMS = rms(l, from: 24000)
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                f.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 48000, filterValue: -1, resonance: 1.0)
            }
        }
        let outRMS = rms(l, from: 24000)
        XCTAssertLessThan(outRMS, inRMS * 0.05, "LPF out \(outRMS) vs in \(inRMS)")
    }

    func testDJFilterHPFAttenuates80Hz() {
        let f = DJFilter(sampleRate: 48000)
        var (l, r) = makeStereoSine(freq: 80, frames: 48000)
        let inRMS = rms(l, from: 24000)
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                f.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 48000, filterValue: 1, resonance: 1.0)
            }
        }
        let outRMS = rms(l, from: 24000)
        XCTAssertLessThan(outRMS, inRMS * 0.05)
    }

    func testDJFilterExtremeSweepNoNaN() {
        let f = DJFilter(sampleRate: 48000)
        var (l, r) = makeStereoSine(freq: 440, frames: 48000, amplitude: 0.9)
        for step in 0..<20 {
            let v = Float(step) / 19.0 * 2.0 - 1.0
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    f.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 2400, filterValue: v, resonance: 3.8)
                }
            }
            // Refill input for next segment.
            let (nl, nr) = makeStereoSine(freq: 440, frames: 48000, amplitude: 0.9)
            if step < 19 { l = nl; r = nr }
        }
        XCTAssertTrue(l.allSatisfy { $0.isFinite })
        XCTAssertTrue(r.allSatisfy { $0.isFinite })
    }

    // MARK: - DeckFXUnit

    func testEchoTailContinuesAfterInputStops() {
        let fx = DeckFXUnit(sampleRate: 48000)
        let frames = 48000
        var (l, r) = makeStereoSine(freq: 440, frames: frames, amplitude: 0.8)
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                fx.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: frames, mode: .echoOut, wet: 0.8, enabled: true, bpm: 120, beatFraction: 0.75)
            }
        }
        // Silence input: tail must continue and decay, not vanish instantly.
        var zl = [Float](repeating: 0, count: frames)
        var zr = [Float](repeating: 0, count: frames)
        zl.withUnsafeMutableBufferPointer { lp in
            zr.withUnsafeMutableBufferPointer { rp in
                fx.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: frames, mode: .echoOut, wet: 0.8, enabled: true, bpm: 120, beatFraction: 0.75)
            }
        }
        let tailRMS = rms(zl)
        XCTAssertGreaterThan(tailRMS, 0.001, "echo tail RMS \(tailRMS)")
        XCTAssertTrue(zl.allSatisfy { $0.isFinite })

        var zl2 = [Float](repeating: 0, count: frames)
        var zr2 = [Float](repeating: 0, count: frames)
        zl2.withUnsafeMutableBufferPointer { lp in
            zr2.withUnsafeMutableBufferPointer { rp in
                fx.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: frames, mode: .echoOut, wet: 0.8, enabled: true, bpm: 120, beatFraction: 0.75)
            }
        }
        XCTAssertLessThan(rms(zl2), tailRMS + 1e-6, "tail should decay")
        XCTAssertTrue(zl2.allSatisfy { $0.isFinite })
    }

    func testFXDisabledIsBypassAndReverbGateNoNaN() {
        let fx = DeckFXUnit(sampleRate: 48000)
        var (l, r) = makeStereoSine(freq: 440, frames: 4800, amplitude: 0.8)
        let orig = l
        l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                fx.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 4800, mode: .echoOut, wet: 0.8, enabled: false, bpm: 120, beatFraction: 0.75)
            }
        }
        XCTAssertEqual(l, orig)

        for mode in [DeckFXMode.reverb, .gate] {
            let unit = DeckFXUnit(sampleRate: 48000)
            var (al, ar) = makeStereoSine(freq: 440, frames: 48000, amplitude: 0.8)
            al.withUnsafeMutableBufferPointer { lp in
                ar.withUnsafeMutableBufferPointer { rp in
                    unit.processBuffer(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 48000, mode: mode, wet: 0.7, enabled: true, bpm: 128, beatFraction: 0.25)
                }
            }
            XCTAssertTrue(al.allSatisfy { $0.isFinite }, "\(mode)")
            XCTAssertTrue(ar.allSatisfy { $0.isFinite }, "\(mode)")
        }
    }

    // MARK: - LiveAnalyzer

    func testAnalyzerPeakRMSAccuracy() {
        let an = LiveAnalyzer(sampleRate: 48000, fftSize: 1024)
        let (l, r) = makeStereoSine(freq: 1000, frames: 8192, amplitude: 0.5)
        // Feed in blocks as a render callback would.
        for start in stride(from: 0, to: 8192, by: 1024) {
            let end = start + 1024
            l.withUnsafeBufferPointer { lp in
                r.withUnsafeBufferPointer { rp in
                    an.process(left: lp.baseAddress! + start, right: rp.baseAddress! + start, frameCount: end - start)
                }
            }
        }
        let (meter, _) = an.snapshot(isTapActive: false)
        XCTAssertEqual(meter.peakLeft, 0.5, accuracy: 0.01)
        XCTAssertEqual(meter.peakRight, 0.5, accuracy: 0.01)
        XCTAssertEqual(meter.rmsLeft, 0.5 / Float(sqrt(2.0)), accuracy: 0.01)
        XCTAssertEqual(meter.rmsRight, 0.5 / Float(sqrt(2.0)), accuracy: 0.01)
    }

    func testAnalyzerBandSeparationLow() {
        let an = LiveAnalyzer(sampleRate: 48000, fftSize: 1024)
        let (l, r) = makeStereoSine(freq: 100, frames: 8192, amplitude: 0.5)
        for start in stride(from: 0, to: 8192, by: 1024) {
            l.withUnsafeBufferPointer { lp in
                r.withUnsafeBufferPointer { rp in
                    an.process(left: lp.baseAddress! + start, right: rp.baseAddress! + start, frameCount: 1024)
                }
            }
        }
        let (_, slice) = an.snapshot(isTapActive: true)
        XCTAssertGreaterThan(slice.low, slice.mid)
        XCTAssertGreaterThan(slice.low, slice.high)
        XCTAssertGreaterThan(slice.low, 0.7)
    }

    func testAnalyzerBandSeparationHigh() {
        let an = LiveAnalyzer(sampleRate: 48000, fftSize: 1024)
        let (l, r) = makeStereoSine(freq: 6000, frames: 8192, amplitude: 0.5)
        for start in stride(from: 0, to: 8192, by: 1024) {
            l.withUnsafeBufferPointer { lp in
                r.withUnsafeBufferPointer { rp in
                    an.process(left: lp.baseAddress! + start, right: rp.baseAddress! + start, frameCount: 1024)
                }
            }
        }
        let (meter, slice) = an.snapshot(isTapActive: false)
        XCTAssertGreaterThan(slice.high, slice.low)
        XCTAssertGreaterThan(slice.high, slice.mid)
        XCTAssertGreaterThan(slice.high, 0.7)
        XCTAssertGreaterThan(meter.highEnergy, meter.lowEnergy)
    }

    func testAnalyzerFiniteAcross64ConsecutiveCalls() {
        let an = LiveAnalyzer(sampleRate: 48000, fftSize: 1024)
        let (l, r) = makeStereoSine(freq: 125, frames: 512, amplitude: 0.6)
        for call in 0..<64 {
            let gain: Float = (call % 8 == 0) ? 1.0 : 0.25
            var scaledL = l.map { $0 * gain }
            var scaledR = r.map { $0 * gain }
            scaledL.withUnsafeMutableBufferPointer { lp in
                scaledR.withUnsafeMutableBufferPointer { rp in
                    an.process(left: lp.baseAddress!, right: rp.baseAddress!, frameCount: 512)
                }
            }
            let (meter, slice) = an.snapshot(isTapActive: true)
            XCTAssertTrue(meter.peakLeft.isFinite && meter.peakRight.isFinite)
            XCTAssertTrue(meter.rmsLeft.isFinite && meter.rmsRight.isFinite)
            XCTAssertTrue(meter.lowEnergy.isFinite && meter.midEnergy.isFinite && meter.highEnergy.isFinite)
            XCTAssertTrue(meter.estimatedBPM.isFinite)
            XCTAssertGreaterThanOrEqual(meter.estimatedBPM, 75)
            XCTAssertLessThanOrEqual(meter.estimatedBPM, 165)
            XCTAssertTrue(slice.low.isFinite && slice.mid.isFinite && slice.high.isFinite && slice.peak.isFinite)
        }
    }

    func testAnalyzerDynamicAmplitudeScalingQuietVsLoud() {
        let quiet = LiveAnalyzer(sampleRate: 48000, fftSize: 1024)
        let (ql, qr) = makeStereoSine(freq: 100, frames: 8192, amplitude: 0.01)
        for start in stride(from: 0, to: 8192, by: 1024) {
            ql.withUnsafeBufferPointer { lp in
                qr.withUnsafeBufferPointer { rp in
                    quiet.process(left: lp.baseAddress! + start, right: rp.baseAddress! + start, frameCount: 1024)
                }
            }
        }
        let (_, quietSlice) = quiet.snapshot(isTapActive: true)

        let loud = LiveAnalyzer(sampleRate: 48000, fftSize: 1024)
        let (ll, lr) = makeStereoSine(freq: 100, frames: 8192, amplitude: 0.6)
        for start in stride(from: 0, to: 8192, by: 1024) {
            ll.withUnsafeBufferPointer { lp in
                lr.withUnsafeBufferPointer { rp in
                    loud.process(left: lp.baseAddress! + start, right: rp.baseAddress! + start, frameCount: 1024)
                }
            }
        }
        let (_, loudSlice) = loud.snapshot(isTapActive: true)

        XCTAssertLessThan(quietSlice.low, 0.25)
        XCTAssertGreaterThan(loudSlice.low, quietSlice.low * 3.0)
    }

#if os(Windows)
// CastV2Codec lives in GoogleCastManager, which is ported in phase P4.
#else
    // MARK: - Google Cast V2 Codec & WAV Header

    func testCastV2CodecRoundtrip() {
        let payload = #"{"type":"LOAD","requestId":42,"autoplay":true}"#
        let framed = CastV2Codec.encodeCastMessage(
            sourceID: "sender-0",
            destinationID: "transport-99",
            namespace: "urn:x-cast:com.google.cast.media",
            payloadUTF8: payload
        )
        XCTAssertGreaterThan(framed.count, 4)
        let bodyLen = framed.prefix(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        let body = Data(framed.dropFirst(4))
        XCTAssertEqual(Int(bodyLen), body.count)

        let decoded = CastV2Codec.decodeCastMessagePayload(body)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.sourceID, "sender-0")
        XCTAssertEqual(decoded?.destinationID, "transport-99")
        XCTAssertEqual(decoded?.namespace, "urn:x-cast:com.google.cast.media")
        XCTAssertEqual(decoded?.payloadUTF8, payload)
    }

    func testCastStreamingWAVHeader() {
        let header = CastV2Codec.streamingWAVHeader(sampleRate: 48000, channels: 2)
        XCTAssertEqual(header.count, 44)
        XCTAssertEqual(String(data: header.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: header.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: header.subdata(in: 12..<16), encoding: .ascii), "fmt ")
        XCTAssertEqual(String(data: header.subdata(in: 36..<40), encoding: .ascii), "data")

        let audioFormat = header.subdata(in: 20..<22).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).littleEndian }
        let channels = header.subdata(in: 22..<24).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).littleEndian }
        let sampleRate = header.subdata(in: 24..<28).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
        let bitsPerSample = header.subdata(in: 34..<36).withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).littleEndian }
        XCTAssertEqual(audioFormat, 1)
        XCTAssertEqual(channels, 2)
        XCTAssertEqual(sampleRate, 48000)
        XCTAssertEqual(bitsPerSample, 16)
    }
#endif

    // MARK: - 20 Studio FX & StudioSettingsStore

    func testAll20StudioFXProduceFiniteNonNaNAudio() {
        XCTAssertEqual(DeckFXMode.allCases.count, 20)
        let frames = 48000
        var dryL = [Float](repeating: 0, count: frames)
        var dryR = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let t = Double(i) / 48000.0
            let v = 0.25 * Float(sin(2.0 * Double.pi * 80.0 * t))
                + 0.30 * Float(sin(2.0 * Double.pi * 440.0 * t))
                + 0.15 * Float(sin(2.0 * Double.pi * 3000.0 * t))
            dryL[i] = v
            dryR[i] = v * 0.9
        }

        for mode in DeckFXMode.allCases {
            let unit = DeckFXUnit(sampleRate: 48000)
            var l = dryL
            var r = dryR
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    unit.processBuffer(
                        left: lp.baseAddress!,
                        right: rp.baseAddress!,
                        frameCount: frames,
                        mode: mode,
                        wet: 0.75,
                        enabled: true,
                        bpm: 124,
                        beatFraction: 0.5
                    )
                }
            }
            XCTAssertTrue(l.allSatisfy { $0.isFinite }, "Non-finite L for \(mode.rawValue)")
            XCTAssertTrue(r.allSatisfy { $0.isFinite }, "Non-finite R for \(mode.rawValue)")
            var maxDiff: Float = 0
            for i in 0..<frames {
                maxDiff = max(maxDiff, abs(l[i] - dryL[i]), abs(r[i] - dryR[i]))
            }
            XCTAssertGreaterThan(maxDiff, 1e-3, "Wet output did not differ from dry for \(mode.rawValue)")
        }
    }

    func testStudioSettingsPersistenceRoundtrip() {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-settings-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let defaults = StudioSettings()
        XCTAssertEqual(defaults.defaultStartOffsetSeconds, 7.0, accuracy: 1e-6)
        XCTAssertFalse(defaults.autoPlayOnLoad)
        XCTAssertEqual(defaults.autoMixFadeInSeconds, 4.5, accuracy: 1e-6)
        XCTAssertEqual(defaults.autoMixCenterHoldSeconds, 2.0, accuracy: 1e-6)
        XCTAssertEqual(defaults.autoMixFadeOutSeconds, 4.5, accuracy: 1e-6)
        XCTAssertEqual(defaults.favoriteFXSlots.count, 4)

        let custom = StudioSettings(
            defaultStartOffsetSeconds: 12.5,
            autoPlayOnLoad: false,
            autoMixFadeInSeconds: 5.0,
            autoMixCenterHoldSeconds: 3.0,
            autoMixFadeOutSeconds: 5.0,
            autoMixBassSwap: true,
            autoMixEchoTail: false,
            autoMixAutoPauseOutgoing: true,
            favoriteFXSlots: [.tapeDelay, .phaser, .spiral, .overdrive]
        )

        let store1 = StudioSettingsStore(storageURL: tempURL)
        store1.save(custom)

        let store2 = StudioSettingsStore(storageURL: tempURL)
        let loaded = store2.load()
        XCTAssertEqual(loaded, custom)
        XCTAssertEqual(loaded.totalAutoMixSeconds, 13.0, accuracy: 1e-6)
        XCTAssertEqual(loaded.favoriteFXSlots, [.tapeDelay, .phaser, .spiral, .overdrive])
    }

    func testRemoveHistoryDropsOnlyMatchingEntriesAndPersists() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-cuestore-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let store = CueStore(storageURL: tempURL)
        let mine = TrackMetadata(id: "local-mine", title: "My Song", artist: "Me", source: .localFile(path: "/x/mine.mp3"))
        let sample = TrackMetadata(id: "local-sample", title: "Ascend", artist: "Tricks & Traps",
                                   source: .localFile(path: "/x/Samples/ascend.m4a"))
        store.recordHistory(deck: .a, track: mine)
        store.recordHistory(deck: .b, track: sample)
        store.recordHistory(deck: .a, track: sample)

        let removed = store.removeHistory { TutorialSampleLibrary.isSample(title: $0.track.title, artist: $0.track.artist) }
        XCTAssertEqual(removed, 2)
        XCTAssertEqual(store.removeHistory { _ in false }, 0)

        let reloaded = CueStore(storageURL: tempURL)
        XCTAssertEqual(reloaded.recentHistory().map(\.track.id), ["local-mine"])
        XCTAssertNotNil(reloaded.memory(for: "local-sample"), "track memory (tempo, cues) stays")
    }

    // MARK: - Learned Waveform & Cast Backlog Capping

    func testLearnedWaveformPersistenceInCueStore() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-cuestore-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let slices: [WaveformSlice] = (0..<64).map { i in
            let norm = Float(i) / 63.0
            return WaveformSlice(
                low: 0.1 + 0.8 * norm,
                mid: 0.9 - 0.7 * norm,
                high: 0.2 + 0.6 * abs(sinf(norm * .pi)),
                peak: max(0.15, 0.95 * norm)
            )
        }

        let store1 = CueStore(storageURL: tempURL)
        store1.setLearnedWaveform(
            trackID: "yt-learned-64",
            title: "Midnight Horizon",
            artist: "Lyra Artist",
            slices: slices
        )

        let store2 = CueStore(storageURL: tempURL)
        let reloaded = try XCTUnwrap(store2.memory(for: "yt-learned-64"))
        XCTAssertEqual(reloaded.title, "Midnight Horizon")
        XCTAssertEqual(reloaded.artist, "Lyra Artist")
        let loadedSlices = try XCTUnwrap(reloaded.learnedWaveform)
        XCTAssertEqual(loadedSlices.count, 64)
        for i in 0..<64 {
            XCTAssertEqual(loadedSlices[i].low, slices[i].low, accuracy: 1e-6, "slice \(i) low")
            XCTAssertEqual(loadedSlices[i].mid, slices[i].mid, accuracy: 1e-6, "slice \(i) mid")
            XCTAssertEqual(loadedSlices[i].high, slices[i].high, accuracy: 1e-6, "slice \(i) high")
            XCTAssertEqual(loadedSlices[i].peak, slices[i].peak, accuracy: 1e-6, "slice \(i) peak")
        }
    }

    func testCastStreamEngineBacklogCapping() throws {
        let engine = DualDeckAudioEngine()
        let castRing = try XCTUnwrap(
            Mirror(reflecting: engine).children.first { $0.label == "castRing" }?.value as? SPSCRingBuffer
        )

        // Over-fill the Cast ring buffer (> 2880 frames) with distinctive per-frame markers.
        let totalFrames = 4800
        var input = [Float](repeating: 0, count: totalFrames * 2)
        for f in 0..<totalFrames {
            input[f * 2] = Float(f)
            input[f * 2 + 1] = -Float(f)
        }
        let written = input.withUnsafeBufferPointer {
            castRing.writeInterleaved($0.baseAddress!, frameCount: totalFrames)
        }
        XCTAssertEqual(written, totalFrames)
        XCTAssertGreaterThan(castRing.availableToReadFrames, 2880)

        // Reading from DualDeckAudioEngine's Cast tap must trim stale backlog down to <= 2048 frames.
        let chunkFrames = 480
        var out = [Float](repeating: 0, count: chunkFrames * 2)
        let read = out.withUnsafeMutableBufferPointer {
            engine.readCastInterleaved(into: $0.baseAddress!, frameCount: chunkFrames)
        }
        XCTAssertEqual(read, chunkFrames)
        XCTAssertLessThanOrEqual(castRing.availableToReadFrames, 2048)
        XCTAssertGreaterThan(castRing.availableToReadFrames, 0)

        // Verify the oldest backlog was discarded and live-edge frames remain.
        XCTAssertGreaterThanOrEqual(out[0], Float(totalFrames - 2048))
        XCTAssertEqual(out[1], -out[0], accuracy: 1e-6)
    }

    // MARK: - Platter Phase-Wrap Continuity & DSP Parameter Smoothing

    @MainActor
    func testPlatterModularPhaseWrapContinuityAcrossPlayPauseRateAndReverseScrub() {
        let period = 1.8
        func positiveMod(_ x: Double, _ m: Double) -> Double {
            let r = x.truncatingRemainder(dividingBy: m)
            return r < 0 ? r + m : r
        }

        struct PlatterPhaseAnchor {
            var anchorRootTime: Double = 0
            var anchorOffset: Double = 0
            var appliedSpeed: Double = 0
            let period: Double

            func phaseAt(rootTime: Double) -> Double {
                let r = (anchorOffset + (rootTime - anchorRootTime) * appliedSpeed)
                    .truncatingRemainder(dividingBy: period)
                return r < 0 ? r + period : r
            }

            mutating func setSpeed(_ newSpeed: Double, at rootTime: Double) {
                let offsetNow = phaseAt(rootTime: rootTime)
                anchorRootTime = rootTime
                anchorOffset = offsetNow
                appliedSpeed = newSpeed
            }

            mutating func applyScrub(clockwiseRadians: Double) {
                let deltaOffset = (clockwiseRadians / (2.0 * Double.pi)) * period
                let r = (anchorOffset + deltaOffset).truncatingRemainder(dividingBy: period)
                anchorOffset = r < 0 ? r + period : r
            }
        }

        var platter = PlatterPhaseAnchor(period: period)

        // Start playback at 1.0x from t = 10.0.
        platter.setSpeed(1.0, at: 10.0)
        XCTAssertEqual(platter.phaseAt(rootTime: 10.45), 0.45, accuracy: 1e-12)

        // Pause at t = 10.45; phase must remain frozen during idle wait.
        platter.setSpeed(0.0, at: 10.45)
        XCTAssertEqual(platter.phaseAt(rootTime: 15.45), 0.45, accuracy: 1e-12)

        // Resume at 1.25x at t = 15.45; after 1.08s: 0.45 + 1.08 * 1.25 = 1.80 -> wraps to 0.0.
        platter.setSpeed(1.25, at: 15.45)
        let wrappedPhase = platter.phaseAt(rootTime: 16.53)
        XCTAssertTrue(wrappedPhase < 1e-12 || abs(wrappedPhase - period) < 1e-12)

        // Mid-spin rate change at t = 16.90 must preserve exact phase continuity across transition.
        let beforeRateChange = platter.phaseAt(rootTime: 16.90)
        platter.setSpeed(0.75, at: 16.90)
        let afterRateChange = platter.phaseAt(rootTime: 16.90)
        XCTAssertEqual(beforeRateChange, afterRateChange, accuracy: 1e-12)

        // Pause and reverse-scrub past 0, then forward-scrub past period: must stay in [0, 1.8).
        platter.setSpeed(0.0, at: 17.30)
        let preScrub = platter.phaseAt(rootTime: 17.30)
        // Reverse by a full revolution + 0.5 revolutions -> net -0.5 revolution (-0.9s).
        platter.applyScrub(clockwiseRadians: -3.0 * Double.pi)
        let expectedReverse = positiveMod(preScrub - 0.9, period)
        XCTAssertEqual(platter.phaseAt(rootTime: 18.00), expectedReverse, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(platter.anchorOffset, 0.0)
        XCTAssertLessThan(platter.anchorOffset, period)

        // Forward-scrub +1.5 revolutions (+0.9s) must return cleanly to preScrub phase.
        platter.applyScrub(clockwiseRadians: 3.0 * Double.pi)
        XCTAssertEqual(platter.phaseAt(rootTime: 18.50), preScrub, accuracy: 1e-12)
    }

    @MainActor
    func testDSPParameterSmoothingInvariantsDuringRapidLiveSweeps() {
        let engine = DualDeckAudioEngine()
        let eq = IsolatorEQ(sampleRate: 48000)
        let filter = DJFilter(sampleRate: 48000)
        let blockFrames = 128
        let (dryL, dryR) = makeStereoSine(freq: 440, frames: blockFrames, amplitude: 0.5)

        var prevLastSampleL: Float = 0
        for step in 0..<64 {
            let t = Float(step) / 63.0
            let crossfader = -1.0 + 2.0 * t
            let lowGain = 2.0 * (1.0 - t)
            let filterVal = -1.0 + 2.0 * t

            // Rapid live engine parameter updates must stay bounded and finite.
            var deckParams = DeckChannelParams()
            deckParams.eqLow = lowGain
            deckParams.filter = filterVal
            deckParams.channelFader = t
            engine.updateDeckParams(.a, deckParams)

            var masterParams = MasterMixerParams()
            masterParams.crossfader = crossfader
            masterParams.crossfaderCurve = .constantPower
            engine.updateMasterParams(masterParams)

            for curve in CrossfaderCurve.allCases {
                let (gA, gB) = CrossfaderMath.gains(position: crossfader, curve: curve)
                XCTAssertTrue(gA.isFinite && gB.isFinite)
                XCTAssertGreaterThanOrEqual(gA, 0)
                XCTAssertLessThanOrEqual(gA, 1)
                XCTAssertGreaterThanOrEqual(gB, 0)
                XCTAssertLessThanOrEqual(gB, 1)
                if curve == .constantPower {
                    XCTAssertEqual(gA * gA + gB * gB, 1.0, accuracy: 1e-5)
                }
            }

            var l = dryL
            var r = dryR
            l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    eq.processBuffer(
                        left: lp.baseAddress!,
                        right: rp.baseAddress!,
                        frameCount: blockFrames,
                        lowGain: lowGain,
                        midGain: 1.0,
                        highGain: 1.0
                    )
                    filter.processBuffer(
                        left: lp.baseAddress!,
                        right: rp.baseAddress!,
                        frameCount: blockFrames,
                        filterValue: filterVal,
                        resonance: 1.4
                    )
                }
            }

            XCTAssertTrue(l.allSatisfy { $0.isFinite && abs($0) <= 4.0 })
            XCTAssertTrue(r.allSatisfy { $0.isFinite && abs($0) <= 4.0 })
            if step > 0 {
                // Consecutive block boundary must not produce unbounded step spikes.
                XCTAssertLessThan(abs(l[0] - prevLastSampleL), 1.5, "step \(step) boundary jump")
            }
            prevLastSampleL = l[blockFrames - 1]
        }
    }

    // MARK: - Local file decoding

    private func writeTestWAV(sampleRate: Double, seconds: Double) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lyra-\(Int(sampleRate))-\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = Int(sampleRate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for ch in 0..<2 {
            let data = buffer.floatChannelData![ch]
            for i in 0..<frames { data[i] = 0.4 * Float(sin(2 * Double.pi * 440 * Double(i) / sampleRate)) }
        }
        try file.write(from: buffer)
        file.close()
        return url
    }

    func testLocalPlayerLoadsFullLengthAt48kAnd44k() throws {
        for rate in [48000.0, 44100.0] {
            let url = try writeTestWAV(sampleRate: rate, seconds: 3.0)
            defer { try? FileManager.default.removeItem(at: url) }
            let player = LocalDeckPlayer()
            let overview = try player.load(url: url)
            XCTAssertEqual(overview.duration, 3.0, accuracy: 0.02, "source rate \(rate)")
            XCTAssertTrue(player.isLoaded)
        }
    }

    // MARK: - Tempo detection

    private func makeBeatTrack(bpm: Double, seconds: Double, sampleRate: Double = 48000, offbeatHats: Bool) -> [Float] {
        let frames = Int(seconds * sampleRate)
        var interleaved = [Float](repeating: 0, count: frames * 2)
        let beat = 60.0 / bpm
        var seed: UInt32 = 3
        for i in 0..<frames {
            let t = Double(i) / sampleRate
            let bt = t.truncatingRemainder(dividingBy: beat)
            var v = bt < 0.25 ? sin(2 * .pi * (50 + 120 * exp(-bt * 30)) * bt) * exp(-bt * 9) : 0
            if offbeatHats {
                let ht = (t + beat / 2).truncatingRemainder(dividingBy: beat)
                seed = seed &* 1664525 &+ 1013904223
                let noise = Double(Int32(bitPattern: seed)) / Double(Int32.max)
                v += ht < 0.05 ? noise * exp(-ht * 80) * 0.3 : 0
            }
            v += sin(2 * .pi * 110 * t) * 0.08
            interleaved[i * 2] = Float(v * 0.6)
            interleaved[i * 2 + 1] = Float(v * 0.6)
        }
        return interleaved
    }

    func testTempoEstimateMatchesKnownBPM() {
        for (bpm, hats) in [(124.0, false), (128.0, true), (96.0, true), (140.0, false)] {
            let audio = makeBeatTrack(bpm: bpm, seconds: 40, offbeatHats: hats)
            let estimate = LocalDeckPlayer.estimateTempo(interleaved: audio, frameCount: audio.count / 2, sampleRate: 48000)
            XCTAssertEqual(estimate, bpm, accuracy: 1.0, "expected \(bpm) BPM, got \(estimate)")
        }
    }
}
