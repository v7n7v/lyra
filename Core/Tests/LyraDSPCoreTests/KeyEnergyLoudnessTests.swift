#if canImport(Accelerate)
import Accelerate
#endif
import XCTest
import LyraCore
@testable import LyraDSPCore

// WP2 tests: KeyDetector, EnergyAnalyzer, LoudnessMeter.
// All audio is synthesized here; no fixtures. Synthesis uses vDSP/vForce so debug-mode
// test runs stay fast.

// MARK: - Synthesis helpers

private enum Synth {
    static func midiToHz(_ midi: Double) -> Double { 440.0 * pow(2.0, (midi - 69.0) / 12.0) }

    /// Adds `amp * sin(2π f t + phase)` for `count` samples at `offset` into `out`.
    static func addSine(_ out: inout [Float], offset: Int, count: Int, freq: Double, amp: Float,
                        sampleRate: Double, phase: Double = 0, envelope: [Float]? = nil) {
        guard count > 0, offset >= 0, offset + count <= out.count, freq < sampleRate / 2 else { return }
        var phases = vDSP.ramp(withInitialValue: Float(phase), increment: Float(2 * Double.pi * freq / sampleRate), count: count)
        phases = vForce.sin(phases)
        if let env = envelope {
            phases = vDSP.multiply(phases, env)
        }
        phases = vDSP.multiply(amp, phases)
        out.withUnsafeMutableBufferPointer { op in
            phases.withUnsafeBufferPointer { pp in
                vDSP_vadd(op.baseAddress! + offset, 1, pp.baseAddress!, 1, op.baseAddress! + offset, 1, vDSP_Length(count))
            }
        }
    }

    /// Attack / release envelope.
    static func envelope(count: Int, attack: Int, release: Int) -> [Float] {
        var env = [Float](repeating: 1, count: count)
        for i in 0..<min(attack, count) { env[i] = Float(i) / Float(attack) }
        for i in 0..<min(release, count) { env[count - 1 - i] = min(env[count - 1 - i], Float(i) / Float(release)) }
        return env
    }

    /// A chord: bass root two octaves under the chord, triad voicing with a sawtooth-like
    /// partial series (1/h amplitudes) and a slightly detuned second voice for chorus.
    static func renderChord(rootMidi: Int, intervals: [Int], seconds: Double, sampleRate: Double,
                            detuneCents: Double = 0, into out: inout [Float], at offset: Int) {
        let count = Int(seconds * sampleRate)
        let env = envelope(count: count, attack: Int(0.02 * sampleRate), release: Int(0.08 * sampleRate))
        let tune = pow(2.0, detuneCents / 1200.0)
        // Bass: root at MIDI 36...47 range (C2 = 65 Hz), first 4 partials.
        let bassMidi = 36 + (rootMidi % 12)
        let bassF = midiToHz(Double(bassMidi)) * tune
        for h in 1...4 {
            addSine(&out, offset: offset, count: count, freq: bassF * Double(h), amp: 0.30 / Float(h),
                    sampleRate: sampleRate, envelope: env)
        }
        // Chord tones: root position starting around MIDI 60.
        let base = 60 + (rootMidi % 12)
        for iv in intervals {
            let f0 = midiToHz(Double(base + iv)) * tune
            for h in 1...7 {
                for (detune, gain) in [(0.0, Float(1.0)), (6.0, Float(0.7))] {
                    let f = f0 * Double(h) * pow(2.0, detune / 1200.0)
                    addSine(&out, offset: offset, count: count, freq: f, amp: 0.05 * gain / Float(h),
                            sampleRate: sampleRate, phase: Double(h) * 0.7, envelope: env)
                }
            }
        }
    }

    /// Four-on-the-floor kick (sine sweep 130 -> 48 Hz) every `beatSeconds`.
    static func addKicks(_ out: inout [Float], sampleRate: Double, beatSeconds: Double, amp: Float,
                         from startSec: Double = 0, to endSec: Double? = nil) {
        let length = Int(0.18 * sampleRate)
        var kick = [Float](repeating: 0, count: length)
        var phase = 0.0
        for i in 0..<length {
            let t = Double(i) / sampleRate
            let f = 48 + 82 * exp(-t * 28)
            phase += 2 * Double.pi * f / sampleRate
            kick[i] = Float(sin(phase) * exp(-t * 16))
        }
        let end = endSec ?? Double(out.count) / sampleRate
        var t = startSec
        while t < end {
            let pos = Int(t * sampleRate)
            for i in 0..<min(length, out.count - pos) { out[pos + i] += amp * kick[i] }
            t += beatSeconds
        }
    }

    /// Short noise bursts (closed hats) on the off-beats.
    static func addHats(_ out: inout [Float], sampleRate: Double, beatSeconds: Double, amp: Float,
                        from startSec: Double = 0, to endSec: Double? = nil, seed: UInt64 = 7) {
        var rng = SplitMix(seed: seed)
        let length = Int(0.05 * sampleRate)
        let end = endSec ?? Double(out.count) / sampleRate
        var t = startSec + beatSeconds / 2
        while t < end {
            let pos = Int(t * sampleRate)
            var prev: Float = 0
            for i in 0..<min(length, out.count - pos) {
                let n = rng.nextFloat() * 2 - 1
                let hp = n - prev          // crude high-pass
                prev = n
                out[pos + i] += amp * hp * Float(exp(-Double(i) / sampleRate * 90))
            }
            t += beatSeconds
        }
    }

    /// Off-beat bass: saw-ish note (partials 1...6) of `noteSeconds` on every off-beat.
    static func addBass(_ out: inout [Float], sampleRate: Double, beatSeconds: Double, midi: Int, amp: Float,
                        noteSeconds: Double = 0.22, from startSec: Double = 0, to endSec: Double? = nil) {
        let end = endSec ?? Double(out.count) / sampleRate
        let count = Int(noteSeconds * sampleRate)
        let env = envelope(count: count, attack: Int(0.004 * sampleRate), release: Int(0.05 * sampleRate))
        var note = [Float](repeating: 0, count: count)
        let f0 = midiToHz(Double(midi))
        for h in 1...6 { addSine(&note, offset: 0, count: count, freq: f0 * Double(h), amp: amp / Float(h), sampleRate: sampleRate, envelope: env) }
        var t = startSec + beatSeconds / 2
        while t < end {
            let pos = Int(t * sampleRate)
            for i in 0..<min(count, out.count - pos) { out[pos + i] += note[i] }
            t += beatSeconds
        }
    }

    /// Claps / snares: band-limited noise burst on beats 2 and 4 of each bar.
    static func addClaps(_ out: inout [Float], sampleRate: Double, beatSeconds: Double, amp: Float,
                         from startSec: Double = 0, to endSec: Double? = nil, seed: UInt64 = 21) {
        var rng = SplitMix(seed: seed)
        let end = endSec ?? Double(out.count) / sampleRate
        let length = Int(0.12 * sampleRate)
        var t = startSec + beatSeconds
        var beat = 1
        while t < end {
            if beat % 2 == 1 {
                let pos = Int(t * sampleRate)
                var lp: Float = 0
                for i in 0..<min(length, out.count - pos) {
                    let n = rng.nextFloat() * 2 - 1
                    lp += 0.45 * (n - lp)      // darker noise
                    out[pos + i] += amp * lp * Float(exp(-Double(i) / sampleRate * 28))
                }
            }
            t += beatSeconds
            beat += 1
        }
    }

    /// Sustained chord pad across [start, end): no drums.
    static func addPad(_ out: inout [Float], sampleRate: Double, rootMidi: Int, intervals: [Int], amp: Float,
                       from startSec: Double, to endSec: Double) {
        let offset = Int(startSec * sampleRate)
        let count = min(out.count - offset, Int((endSec - startSec) * sampleRate))
        let env = envelope(count: count, attack: Int(1.5 * sampleRate), release: Int(1.5 * sampleRate))
        for iv in intervals {
            let f0 = midiToHz(Double(rootMidi + iv))
            for h in 1...3 { addSine(&out, offset: offset, count: count, freq: f0 * Double(h), amp: amp / Float(h), sampleRate: sampleRate, envelope: env) }
        }
    }

    /// Vowel-like voice: 14 harmonics of f0 with formant peaks at ~700/1200/2600 Hz, vibrato 5.5 Hz.
    static func addVoice(_ out: inout [Float], sampleRate: Double, f0: Double, amp: Float,
                         from startSec: Double, to endSec: Double) {
        let offset = Int(startSec * sampleRate)
        let count = min(out.count - offset, Int((endSec - startSec) * sampleRate))
        guard count > 0 else { return }
        var phaseInc = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let vib = 1 + 0.012 * sin(2 * Double.pi * 5.5 * Double(i) / sampleRate)
            phaseInc[i] = Float(2 * Double.pi * f0 * vib / sampleRate)
        }
        var phase = [Float](repeating: 0, count: count)
        var acc: Float = 0
        for i in 0..<count { acc += phaseInc[i]; phase[i] = acc }
        let env = envelope(count: count, attack: Int(0.05 * sampleRate), release: Int(0.1 * sampleRate))
        for h in 1...14 {
            let f = f0 * Double(h)
            if f > 3600 { break }
            let formant = exp(-pow((f - 700) / 300, 2)) + 0.6 * exp(-pow((f - 1200) / 350, 2)) + 0.3 * exp(-pow((f - 2600) / 400, 2))
            let g = Float(formant) * amp / Float(h).squareRoot()
            var scaled = vDSP.multiply(Float(h), phase)
            scaled = vForce.sin(scaled)
            for i in 0..<count { out[offset + i] += g * env[i] * scaled[i] }
        }
    }

    /// Random-walk lead line over the key's scale (includes non-chord tones), 0.25 s notes.
    static func addMelody(_ out: inout [Float], sampleRate: Double, tonic: Int, minor: Bool, amp: Float, seed: UInt64) {
        var rng = SplitMix(seed: seed)
        let scale = minor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]
        let noteLen = Int(0.25 * sampleRate)
        let env = envelope(count: noteLen, attack: Int(0.01 * sampleRate), release: Int(0.06 * sampleRate))
        var degree = 0
        var pos = 0
        while pos + noteLen <= out.count {
            let step = Int(rng.next() % 3) - 1            // -1, 0, +1 scale steps
            degree = max(0, min(13, degree + step + (rng.next() % 5 == 0 ? 2 : 0)))
            let semis = scale[degree % 7] + 12 * (degree / 7)
            let f0 = midiToHz(Double(72 + tonic + semis))
            for h in 1...4 { addSine(&out, offset: pos, count: noteLen, freq: f0 * Double(h), amp: amp / Float(h), sampleRate: sampleRate, envelope: env) }
            pos += noteLen
        }
    }

    /// Soft saturation / limiter (what masters do to loud dance music).
    static func softClip(_ x: inout [Float], drive: Float) {
        for i in x.indices { x[i] = tanhf(x[i] * drive) / tanhf(drive) }
    }

    static func whiteNoise(count: Int, amp: Float, seed: UInt64) -> [Float] {
        var rng = SplitMix(seed: seed)
        return (0..<count).map { _ in (rng.nextFloat() * 2 - 1) * amp }
    }

    /// Full progression track: kicks + hats + chords, repeated until `seconds`.
    static func progressionTrack(tonic: Int, minor: Bool, progression: [(degreeSemitones: Int, minorChord: Bool)],
                                 seconds: Double, sampleRate: Double, chordSeconds: Double = 2.0,
                                 detuneCents: Double = 0, withDrums: Bool = true) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * sampleRate))
        var t = 0.0
        var i = 0
        while t + chordSeconds <= seconds + 1e-9 {
            let chord = progression[i % progression.count]
            let root = tonic + chord.degreeSemitones
            renderChord(rootMidi: root, intervals: chord.minorChord ? [0, 3, 7] : [0, 4, 7],
                        seconds: chordSeconds, sampleRate: sampleRate, detuneCents: detuneCents,
                        into: &out, at: Int(t * sampleRate))
            t += chordSeconds
            i += 1
        }
        if withDrums {
            addKicks(&out, sampleRate: sampleRate, beatSeconds: 0.5, amp: 0.35)
            addHats(&out, sampleRate: sampleRate, beatSeconds: 0.5, amp: 0.05)
        }
        return out
    }

    // Progressions as (semitones above tonic, chord is minor).
    static let majorIIVV: [(degreeSemitones: Int, minorChord: Bool)] = [(0, false), (5, false), (7, false), (0, false)]
    /// i - iv - V - i (harmonic minor: major dominant).
    static let minorIVV: [(degreeSemitones: Int, minorChord: Bool)] = [(0, true), (5, true), (7, false), (0, true)]
    /// i - iv - v - i (natural minor).
    static let minorNatural: [(degreeSemitones: Int, minorChord: Bool)] = [(0, true), (5, true), (7, true), (0, true)]
}

/// Small deterministic RNG for repeatable noise.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextFloat() -> Float { Float(next() >> 40) / Float(1 << 24) }
}

final class KeyEnergyLoudnessTests: XCTestCase {

    private func interleaved(left: [Float], right: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: left.count * 2)
        for i in left.indices { out[2 * i] = left[i]; out[2 * i + 1] = right[i] }
        return out
    }

    private func sine(freq: Double, amp: Float, seconds: Double, sampleRate: Double) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * sampleRate))
        Synth.addSine(&out, offset: 0, count: out.count, freq: freq, amp: amp, sampleRate: sampleRate)
        return out
    }

    // MARK: - Loudness (BS.1770-4)

    func testLoudnessSineMinus20dBFSSingleChannelIsMinus23LUFS() {
        // MANDATORY reference test. BS.1770 sums channel powers, so a 0 dBFS 1 kHz sine in
        // ONE channel is -3.01 LUFS and -20 dBFS in one channel is -23.01 LUFS.
        // (The same sine in both channels is -20.0 LUFS; see the next test.)
        for rate in [48000.0, 44100.0] {
            let s = sine(freq: 1000, amp: 0.1, seconds: 10, sampleRate: rate)
            let silent = [Float](repeating: 0, count: s.count)
            let info = LoudnessMeter.measure(interleaved: interleaved(left: s, right: silent),
                                             frameCount: s.count, sampleRate: rate)
            XCTAssertEqual(info.integratedLUFS, -23.0, accuracy: 0.2, "rate \(rate)")
            XCTAssertEqual(info.peakDBFS, -20.0, accuracy: 0.05)
        }
    }

    func testLoudnessSineBothChannelsSumsPower() {
        // L = R = -23 dBFS 1 kHz  ->  -23.0 LUFS (EBU Tech 3341 case 1).
        let s = sine(freq: 1000, amp: Float(pow(10.0, -23.0 / 20.0)), seconds: 10, sampleRate: 48000)
        let info = LoudnessMeter.measure(interleaved: interleaved(left: s, right: s), frameCount: s.count, sampleRate: 48000)
        XCTAssertEqual(info.integratedLUFS, -23.0, accuracy: 0.2)
        // L = R = -20 dBFS -> -20.0 LUFS (two channels double the power: +3 dB over single channel).
        let t = sine(freq: 1000, amp: 0.1, seconds: 10, sampleRate: 48000)
        let info2 = LoudnessMeter.measure(interleaved: interleaved(left: t, right: t), frameCount: t.count, sampleRate: 48000)
        XCTAssertEqual(info2.integratedLUFS, -20.0, accuracy: 0.2)
    }

    func testLoudnessKWeightingIsFrequencyDependent() {
        // K-weighting: low frequencies (RLB high-pass) are attenuated, ~+4 dB shelf above ~2 kHz.
        func lufs(_ f: Double) -> Double {
            let s = sine(freq: f, amp: 0.1, seconds: 8, sampleRate: 48000)
            return LoudnessMeter.measure(interleaved: interleaved(left: s, right: s), frameCount: s.count, sampleRate: 48000).integratedLUFS
        }
        let ref = lufs(1000)
        XCTAssertLessThan(lufs(40), ref - 1.5)          // 38 Hz high-pass corner
        XCTAssertEqual(lufs(10000) - ref, 4.0, accuracy: 0.7)   // shelf ~ +4 dB at HF
    }

    func testKWeightingDesignMatchesPublished48kCoefficients() {
        let published = LoudnessMeter.kWeightingStages(sampleRate: 48000)
        let designed = LoudnessMeter.designKWeighting(sampleRate: 48000)
        for (a, b) in [(published.shelf, designed.shelf), (published.highpass, designed.highpass)] {
            XCTAssertEqual(a.b0, b.b0, accuracy: 1e-6); XCTAssertEqual(a.b1, b.b1, accuracy: 1e-6)
            XCTAssertEqual(a.b2, b.b2, accuracy: 1e-6); XCTAssertEqual(a.a1, b.a1, accuracy: 1e-6)
            XCTAssertEqual(a.a2, b.a2, accuracy: 1e-6)
        }
    }

    func testLoudnessAbsoluteGateIgnoresSilence() {
        // 10 s silence + 12 s tone (single channel -20 dBFS) + 10 s silence.
        // Ungated, the mean would be about 4.3 dB lower (-27.3 LUFS). The few 400 ms blocks
        // straddling the tone edges are legitimately inside the relative gate, which is
        // why the tolerance is not tighter than 0.2 dB.
        let rate = 48000.0
        let tone = sine(freq: 1000, amp: 0.1, seconds: 12, sampleRate: rate)
        let silence = [Float](repeating: 0, count: Int(10 * rate))
        let left = silence + tone + silence
        let right = [Float](repeating: 0, count: left.count)
        let info = LoudnessMeter.measure(interleaved: interleaved(left: left, right: right), frameCount: left.count, sampleRate: rate)
        XCTAssertEqual(info.integratedLUFS, -23.0, accuracy: 0.2, "silence must be gated out")
    }

    func testLoudnessRelativeGateIgnoresQuietSection() {
        // 10 s at -20 dBFS then 10 s at -40 dBFS (20 LU lower, below the -10 LU relative gate).
        let rate = 48000.0
        let loud = sine(freq: 1000, amp: 0.1, seconds: 10, sampleRate: rate)
        let quiet = sine(freq: 1000, amp: 0.01, seconds: 10, sampleRate: rate)
        let left = loud + quiet
        let right = [Float](repeating: 0, count: left.count)
        let info = LoudnessMeter.measure(interleaved: interleaved(left: left, right: right), frameCount: left.count, sampleRate: rate)
        XCTAssertEqual(info.integratedLUFS, -23.0, accuracy: 0.2, "section 20 LU down must be relative-gated")
        // A section only 6 LU down is above the relative gate and does lower the average.
        let mid = sine(freq: 1000, amp: 0.05, seconds: 10, sampleRate: rate)
        let l2 = loud + mid
        let info2 = LoudnessMeter.measure(interleaved: interleaved(left: l2, right: [Float](repeating: 0, count: l2.count)),
                                          frameCount: l2.count, sampleRate: rate)
        // Mean power of (1.0, 0.25) = 0.625 -> -2.04 dB below the loud section.
        XCTAssertEqual(info2.integratedLUFS, -23.0 + 10 * log10(0.625), accuracy: 0.25)
    }

    func testLoudnessSilenceAndDegenerateInput() {
        let rate = 48000.0
        let zeros = [Float](repeating: 0, count: Int(rate) * 2 * 3)
        let info = LoudnessMeter.measure(interleaved: zeros, frameCount: Int(rate) * 3, sampleRate: rate)
        XCTAssertEqual(info.integratedLUFS, -70.0, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(info.peakDBFS, -100)
        let empty = LoudnessMeter.measure(interleaved: [], frameCount: 0, sampleRate: rate)
        XCTAssertEqual(empty.integratedLUFS, -70.0, accuracy: 1e-9)
        // frameCount larger than the buffer is clamped, not a crash.
        let clamped = LoudnessMeter.measure(interleaved: [0.1, 0.1, 0.1, 0.1], frameCount: 1000, sampleRate: rate)
        XCTAssertTrue(clamped.integratedLUFS.isFinite)
        // Shorter than one 400 ms block still measures.
        let short = sine(freq: 1000, amp: 0.1, seconds: 0.2, sampleRate: rate)
        let shortInfo = LoudnessMeter.measure(interleaved: interleaved(left: short, right: short), frameCount: short.count, sampleRate: rate)
        XCTAssertEqual(shortInfo.integratedLUFS, -20.0, accuracy: 1.0)
        // NaN samples are treated as silence.
        let nan = [Float](repeating: .nan, count: Int(rate) * 2)
        XCTAssertTrue(LoudnessMeter.measure(interleaved: nan, frameCount: Int(rate), sampleRate: rate).integratedLUFS.isFinite)
    }

    func testLoudnessMeasureReportsTheAudibleRangeAndLeavesTheLoudnessAlone() {
        // M6: 3 s of silence, 8 s of tone, 4 s of silence. The range is found and the loudness is the tone's.
        let rate = 48000.0
        let silenceA = [Float](repeating: 0, count: Int(3 * rate))
        let tone = sine(freq: 1000, amp: 0.1, seconds: 8, sampleRate: rate)
        let silenceB = [Float](repeating: 0, count: Int(4 * rate))
        let s = silenceA + tone + silenceB
        let info = LoudnessMeter.measure(interleaved: interleaved(left: s, right: s), frameCount: s.count, sampleRate: rate)
        XCTAssertEqual(info.audibleStartSeconds ?? -1, 3, accuracy: 0.06)
        XCTAssertEqual(info.audibleEndSeconds ?? -1, 11, accuracy: 0.06)
        XCTAssertEqual(info.integratedLUFS, -20, accuracy: 0.3, "the gate ignores the silence")
        XCTAssertEqual(info.peakDBFS, -20, accuracy: 0.05)
    }

    func testLoudnessTrimHelper() {
        let info = LoudnessInfo(integratedLUFS: -14, peakDBFS: -1)
        XCTAssertEqual(info.trimDB(toTarget: -10), 4, accuracy: 1e-4)
    }

    // MARK: - Key detection

    private struct KeyCase { let name: String; let tonic: Int; let minor: Bool; let progression: [(degreeSemitones: Int, minorChord: Bool)] }

    /// Relationship of the detected key to the expected one.
    private func relation(expected: MusicalKey, got: MusicalKey) -> String {
        if expected.pitchClass == got.pitchClass && expected.isMinor == got.isMinor { return "exact" }
        let eN = expected.camelotNumber, gN = got.camelotNumber
        if eN == gN { return "relative (\(got.camelot))" }
        let diff = ((gN - eN) % 12 + 12) % 12
        if got.isMinor == expected.isMinor && (diff == 1 || diff == 11) { return "neighbor fifth (\(got.camelot))" }
        return "WRONG (\(got.camelot))"
    }

    private func isAcceptableNeighbor(_ r: String) -> Bool { !r.hasPrefix("WRONG") }

    func testKeyMandatoryProgressionsWithBass() throws {
        let rate = 48000.0
        let cases = [
            KeyCase(name: "C major I-IV-V-I", tonic: 0, minor: false, progression: Synth.majorIIVV),
            KeyCase(name: "A minor i-iv-V-i", tonic: 9, minor: true, progression: Synth.minorIVV),
            KeyCase(name: "F# minor i-iv-V-i", tonic: 6, minor: true, progression: Synth.minorIVV),
        ]
        let expectedCamelot = ["8B", "8A", "11A"]
        for (i, c) in cases.enumerated() {
            let audio = Synth.progressionTrack(tonic: c.tonic, minor: c.minor, progression: c.progression, seconds: 40, sampleRate: rate)
            let detail = try XCTUnwrap(KeyDetector.analyze(mono: audio, sampleRate: rate))
            let expected = MusicalKey(pitchClass: c.tonic, isMinor: c.minor)
            XCTAssertEqual(expected.camelot, expectedCamelot[i])
            let rel = relation(expected: expected, got: detail.key)
            print("KEYTEST \(c.name): expected \(expected.camelot) got \(detail.key.camelot) -> \(rel); margin \(String(format: "%.3f", detail.margin)) conf \(String(format: "%.2f", detail.key.confidence)) tuning \(String(format: "%.1f", detail.tuningCents)) c")
            XCTAssertTrue(isAcceptableNeighbor(rel), "\(c.name): got \(detail.key.camelot) (\(rel))")
            XCTAssertEqual(detail.key.camelot, expected.camelot, "\(c.name) should be exact on clean synthetic input (\(rel), margin \(detail.margin))")
        }
    }

    func testKeySweepAllTwentyFourKeys() throws {
        // Harder than the clean progressions: lead melody wandering over the whole scale
        // (non-chord tones), a noise floor, drums, odd chord length, 22.05 kHz input.
        let rate = 22050.0
        var exact = 0, relative = 0, neighbor = 0, wrong = 0
        var lines: [String] = []
        for minor in [false, true] {
            for tonic in 0..<12 {
                let prog = minor ? (tonic % 2 == 0 ? Synth.minorIVV : Synth.minorNatural) : Synth.majorIIVV
                var audio = Synth.progressionTrack(tonic: tonic, minor: minor, progression: prog,
                                                   seconds: 28, sampleRate: rate, chordSeconds: 1.75)
                Synth.addMelody(&audio, sampleRate: rate, tonic: tonic, minor: minor, amp: 0.05, seed: UInt64(tonic * 2 + (minor ? 1 : 0)))
                let noise = Synth.whiteNoise(count: audio.count, amp: 0.005, seed: 99)
                for i in audio.indices { audio[i] += noise[i] }
                let detail = try XCTUnwrap(KeyDetector.analyze(mono: audio, sampleRate: rate))
                let expected = MusicalKey(pitchClass: tonic, isMinor: minor)
                let rel = relation(expected: expected, got: detail.key)
                if rel == "exact" { exact += 1 } else if rel.hasPrefix("relative") { relative += 1 }
                else if rel.hasPrefix("neighbor") { neighbor += 1 } else { wrong += 1 }
                lines.append("\(expected.camelot) \(expected.displayName): \(rel) m=\(String(format: "%.3f", detail.margin))")
            }
        }
        print("KEYSWEEP exact=\(exact) relative=\(relative) neighbor=\(neighbor) wrong=\(wrong)\n" + lines.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(exact, 20, "exact detections out of 24 (relative/neighbor/wrong are logged above)")
        XCTAssertEqual(wrong, 0)
    }

    func testKeyAmbiguousPopProgressionsReportRelativeConfusions() throws {
        // I-V-vi-IV and i-VI-III-VII spend as much time on the relative key's tonic as on the
        // home tonic, so relative-key confusions are expected here. Measured and logged; the
        // assertion only demands exact-or-relative for most keys.
        let rate = 22050.0
        let majorPop: [(degreeSemitones: Int, minorChord: Bool)] = [(0, false), (7, false), (9, true), (5, false)]
        let minorPop: [(degreeSemitones: Int, minorChord: Bool)] = [(0, true), (8, false), (3, false), (10, false)]
        var exact = 0, relative = 0, neighbor = 0, wrong = 0
        var detail: [String] = []
        for minor in [false, true] {
            for tonic in 0..<12 {
                var audio = Synth.progressionTrack(tonic: tonic, minor: minor, progression: minor ? minorPop : majorPop,
                                                   seconds: 28, sampleRate: rate, chordSeconds: 1.75)
                Synth.addMelody(&audio, sampleRate: rate, tonic: tonic, minor: minor, amp: 0.05, seed: UInt64(100 + tonic))
                let d = try XCTUnwrap(KeyDetector.analyze(mono: audio, sampleRate: rate))
                let expected = MusicalKey(pitchClass: tonic, isMinor: minor)
                let rel = relation(expected: expected, got: d.key)
                if rel == "exact" { exact += 1 } else if rel.hasPrefix("relative") { relative += 1 }
                else if rel.hasPrefix("neighbor") { neighbor += 1 } else { wrong += 1; detail.append("\(expected.camelot) became \(d.key.camelot)") }
            }
        }
        print("KEYPOP exact=\(exact) relative=\(relative) neighbor=\(neighbor) wrong=\(wrong) \(detail)")
        XCTAssertGreaterThanOrEqual(exact + relative, 20, "exact or relative on at least 20 of 24")
    }

    func testKeyIsRobustToMistuning() throws {
        let rate = 48000.0
        // +35 cents sharp: tuning compensation must keep the key correct.
        let audio = Synth.progressionTrack(tonic: 2, minor: false, progression: Synth.majorIIVV,
                                           seconds: 36, sampleRate: rate, detuneCents: 35)
        let detail = try XCTUnwrap(KeyDetector.analyze(mono: audio, sampleRate: rate))
        print("KEYTEST mistuned +35c D major: got \(detail.key.camelot), tuning est \(detail.tuningCents)")
        XCTAssertEqual(detail.key.camelot, "10B")
        XCTAssertEqual(detail.tuningCents, 35, accuracy: 12)
    }

    func testKeyRejectsShortSilentAndNoise() {
        let rate = 48000.0
        let short = Synth.progressionTrack(tonic: 0, minor: false, progression: Synth.majorIIVV, seconds: 15, sampleRate: rate)
        XCTAssertNil(KeyDetector.detect(mono: short, sampleRate: rate), "< 20 s must return nil")
        XCTAssertNil(KeyDetector.detect(mono: [Float](repeating: 0, count: Int(rate) * 30), sampleRate: rate), "silence")
        XCTAssertNil(KeyDetector.detect(mono: Synth.whiteNoise(count: Int(rate) * 30, amp: 1e-6, seed: 3), sampleRate: rate), "near-silent")
        XCTAssertNil(KeyDetector.detect(mono: [], sampleRate: rate))
        // Broadband noise at normal level: either nil or low confidence, never confidently wrong.
        let noise = Synth.whiteNoise(count: Int(rate) * 30, amp: 0.3, seed: 11)
        if let k = KeyDetector.detect(mono: noise, sampleRate: rate) {
            print("KEYTEST noise -> \(k.camelot) conf \(k.confidence)")
            XCTAssertLessThan(k.confidence, 0.5)
        }
    }

    func testKeyConfidenceIsHigherForClearTonalityThanForNoiseLike() throws {
        let rate = 48000.0
        let clear = Synth.progressionTrack(tonic: 7, minor: false, progression: Synth.majorIIVV, seconds: 36, sampleRate: rate)
        let clearKey = try XCTUnwrap(KeyDetector.detect(mono: clear, sampleRate: rate))
        XCTAssertGreaterThan(clearKey.confidence, 0.3)
        XCTAssertEqual(clearKey.camelot, "9B")
    }

    func testKeyDecimationFactorsForCommonRates() throws {
        // 22.05 kHz and 96 kHz inputs take other decimation paths.
        for rate in [22050.0, 96000.0] {
            let audio = Synth.progressionTrack(tonic: 4, minor: true, progression: Synth.minorIVV,
                                               seconds: 30, sampleRate: rate, withDrums: false)
            let key = try XCTUnwrap(KeyDetector.detect(mono: audio, sampleRate: rate))
            XCTAssertEqual(key.camelot, "9A", "rate \(rate)")
        }
    }
}

// MARK: - Energy

extension KeyEnergyLoudnessTests {
    /// Calibration references.
    fileprivate static func ambient(rate: Double, seconds: Double) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * rate))
        var t = 0.0
        let chords: [(Int, [Int])] = [(57, [0, 3, 7, 10]), (53, [0, 4, 7, 11]), (55, [0, 4, 7, 10]), (52, [0, 3, 7, 10])]
        var i = 0
        while t < seconds - 1 {
            let end = min(seconds, t + 8)
            Synth.addPad(&out, sampleRate: rate, rootMidi: chords[i % 4].0, intervals: chords[i % 4].1, amp: 0.02, from: t, to: end)
            t += 6; i += 1
        }
        let noise = Synth.whiteNoise(count: out.count, amp: 0.0005, seed: 5)
        for k in out.indices { out[k] += noise[k] }
        return out
    }

    fileprivate static func club(rate: Double, seconds: Double, bpm: Double = 124) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * rate))
        let beat = 60.0 / bpm
        Synth.addKicks(&out, sampleRate: rate, beatSeconds: beat, amp: 0.7)
        Synth.addBass(&out, sampleRate: rate, beatSeconds: beat, midi: 33, amp: 0.30)
        Synth.addHats(&out, sampleRate: rate, beatSeconds: beat, amp: 0.10)
        Synth.addClaps(&out, sampleRate: rate, beatSeconds: beat, amp: 0.2)
        return out
    }

    fileprivate static func peakTime(rate: Double, seconds: Double, bpm: Double = 130) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * rate))
        let beat = 60.0 / bpm
        Synth.addKicks(&out, sampleRate: rate, beatSeconds: beat, amp: 1.0)
        Synth.addBass(&out, sampleRate: rate, beatSeconds: beat / 2, midi: 31, amp: 0.45, noteSeconds: 0.12)
        Synth.addHats(&out, sampleRate: rate, beatSeconds: beat / 2, amp: 0.18)
        Synth.addClaps(&out, sampleRate: rate, beatSeconds: beat, amp: 0.45)
        var t = 0.0
        while t < seconds - 2 {   // supersaw-ish stabs
            Synth.renderChord(rootMidi: 57 + Int(t / 4) % 3 * 2, intervals: [0, 3, 7], seconds: 0.45, sampleRate: rate, into: &out, at: Int(t * rate))
            t += beat * 2
        }
        Synth.softClip(&out, drive: 2.2)
        return out
    }
}

extension KeyEnergyLoudnessTests {
    private func rmsDB(_ x: [Float]) -> Float {
        var r: Float = 0
        vDSP_rmsqv(x, 1, &r, vDSP_Length(x.count))
        return 20 * log10(r)
    }

    private func mean(_ x: ArraySlice<Float>) -> Float { x.reduce(0, +) / Float(max(1, x.count)) }

    func testEnergyScoreCalibrationAmbientClubPeak() {
        let rate = 48000.0
        let ambient = EnergyAnalyzer.analyze(mono: Self.ambient(rate: rate, seconds: 60), sampleRate: rate, grid: nil)
        let clubAudio = Self.club(rate: rate, seconds: 64)
        let club = EnergyAnalyzer.analyze(mono: clubAudio, sampleRate: rate,
                                          grid: BeatGrid(bpm: 124, firstBeatSeconds: 0, confidence: 1))
        let peakAudio = Self.peakTime(rate: rate, seconds: 64)
        let peak = EnergyAnalyzer.analyze(mono: peakAudio, sampleRate: rate,
                                          grid: BeatGrid(bpm: 130, firstBeatSeconds: 0, confidence: 1))
        print("ENERGYCAL ambient \(ambient.score) club \(club.score) (rms \(rmsDB(clubAudio)) dB) peak \(peak.score) (rms \(rmsDB(peakAudio)) dB)")
        XCTAssertTrue((2.0...3.0).contains(ambient.score), "quiet ambient should land at 2-3, got \(ambient.score)")
        XCTAssertTrue((6.0...8.0).contains(club.score), "club track should land at 6-8, got \(club.score)")
        XCTAssertGreaterThanOrEqual(peak.score, 8.5, "peak-time should be ~9, got \(peak.score)")
        XCTAssertLessThan(ambient.score, club.score)
        XCTAssertLessThan(club.score, peak.score)
    }

    func testEnergySparseKickScoresBelowDenseAndCurveRises() throws {
        let rate = 48000.0
        let beat = 0.5                       // 120 BPM -> 2 s bars
        let bars = 16
        let total = Double(bars) * 4 * beat  // 32 s
        let grid = BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 1)

        // Sparse kick for 8 bars, then kick + bass + hats + claps for 8 bars.
        var track = [Float](repeating: 0, count: Int(total * rate))
        Synth.addKicks(&track, sampleRate: rate, beatSeconds: beat, amp: 0.6)
        Synth.addBass(&track, sampleRate: rate, beatSeconds: beat, midi: 33, amp: 0.3, from: total / 2)
        Synth.addHats(&track, sampleRate: rate, beatSeconds: beat / 2, amp: 0.12, from: total / 2)
        Synth.addClaps(&track, sampleRate: rate, beatSeconds: beat, amp: 0.25, from: total / 2)
        let profile = EnergyAnalyzer.analyze(mono: track, sampleRate: rate, grid: grid)

        XCTAssertTrue(profile.curveIsPerBar)
        XCTAssertEqual(profile.curve.count, bars)
        XCTAssertEqual(profile.vocalPresence.count, bars)
        let sparse = mean(profile.curve[0..<7])
        let dense = mean(profile.curve[9..<16])
        print("ENERGYSPARSE sparse mean \(sparse) dense mean \(dense); curve \(profile.curve.map { String(format: "%.2f", $0) })")
        XCTAssertGreaterThan(dense, sparse * 1.5, "curve must rise across the change")
        // Every dense bar (excluding the transition bar) is above every sparse bar.
        XCTAssertGreaterThan(profile.curve[9..<16].min()!, profile.curve[0..<8].max()!)

        // Separate whole-track scores.
        var kickOnly = [Float](repeating: 0, count: Int(total * rate))
        Synth.addKicks(&kickOnly, sampleRate: rate, beatSeconds: beat, amp: 0.6)
        var dense2 = kickOnly
        Synth.addBass(&dense2, sampleRate: rate, beatSeconds: beat, midi: 33, amp: 0.3)
        Synth.addHats(&dense2, sampleRate: rate, beatSeconds: beat / 2, amp: 0.12)
        Synth.addClaps(&dense2, sampleRate: rate, beatSeconds: beat, amp: 0.25)
        let sparseScore = EnergyAnalyzer.analyze(mono: kickOnly, sampleRate: rate, grid: grid).score
        let denseScore = EnergyAnalyzer.analyze(mono: dense2, sampleRate: rate, grid: grid).score
        print("ENERGYSPARSE kick-only score \(sparseScore), dense score \(denseScore)")
        XCTAssertLessThan(sparseScore, denseScore - 1.0)
    }

    func testEnergyWindowsPerBarOrPerTwoSeconds() {
        let rate = 48000.0
        let audio = Self.club(rate: rate, seconds: 41)
        let noGrid = EnergyAnalyzer.analyze(mono: audio, sampleRate: rate, grid: nil)
        XCTAssertFalse(noGrid.curveIsPerBar)
        XCTAssertEqual(noGrid.curve.count, 20 + 1 - 0, "20 full 2 s windows + a 1 s tail window")
        XCTAssertEqual(noGrid.vocalPresence.count, noGrid.curve.count)
        XCTAssertTrue(noGrid.curve.allSatisfy { $0 >= 0 && $0 <= 1 })

        // First downbeat at 0.37 s + phase 1 beat: bars start at 0.37 + 0.5 = 0.87 s.
        let grid = BeatGrid(bpm: 120, firstBeatSeconds: 0.37, beatsPerBar: 4, downbeatPhase: 1, confidence: 0.9)
        let withGrid = EnergyAnalyzer.analyze(mono: audio, sampleRate: rate, grid: grid)
        XCTAssertTrue(withGrid.curveIsPerBar)
        // bars of 2 s starting at 0.87 s: bar k ends at 0.87 + 2(k+1) <= 41 + 1 s tolerance
        XCTAssertEqual(withGrid.curve.count, 20)
        // An unusable grid (bpm 0) falls back to 2 s windows.
        let bad = EnergyAnalyzer.analyze(mono: audio, sampleRate: rate, grid: BeatGrid(bpm: 0, firstBeatSeconds: 0, confidence: 1))
        XCTAssertFalse(bad.curveIsPerBar)
    }

    func testEnergyDegenerateInputs() {
        let rate = 48000.0
        let empty = EnergyAnalyzer.analyze(mono: [], sampleRate: rate, grid: nil)
        XCTAssertEqual(empty.score, 1)
        XCTAssertTrue(empty.curve.isEmpty)
        let tiny = EnergyAnalyzer.analyze(mono: [Float](repeating: 0.1, count: 500), sampleRate: rate, grid: nil)
        XCTAssertEqual(tiny.score, 1)
        let silence = EnergyAnalyzer.analyze(mono: [Float](repeating: 0, count: Int(rate) * 10), sampleRate: rate, grid: nil)
        XCTAssertEqual(silence.score, 1, accuracy: 1e-9)
        XCTAssertTrue(silence.curve.allSatisfy { $0 == 0 })
        XCTAssertTrue(silence.vocalPresence.allSatisfy { $0 == 0 })
        let loudNoise = EnergyAnalyzer.analyze(mono: Synth.whiteNoise(count: Int(rate) * 10, amp: 1, seed: 2), sampleRate: rate, grid: nil)
        XCTAssertTrue(loudNoise.curve.allSatisfy { $0.isFinite && $0 <= 1 })
        // NaN samples must not poison the profile.
        var poisoned = Self.club(rate: rate, seconds: 10)
        poisoned[20000] = .nan
        let nanProfile = EnergyAnalyzer.analyze(mono: poisoned, sampleRate: rate, grid: nil)
        XCTAssertTrue(nanProfile.curve.allSatisfy { $0.isFinite } && nanProfile.score.isFinite)
        // Other sample rates work.
        let at44 = EnergyAnalyzer.analyze(mono: Self.club(rate: 44100, seconds: 20), sampleRate: 44100,
                                          grid: BeatGrid(bpm: 124, firstBeatSeconds: 0, confidence: 1))
        XCTAssertGreaterThan(at44.score, 5)
    }

    func testVocalPresenceHeuristicSeparatesVoiceFromDrumsAndBass() {
        let rate = 48000.0
        let beat = 0.5
        var track = [Float](repeating: 0, count: Int(32 * rate))
        Synth.addKicks(&track, sampleRate: rate, beatSeconds: beat, amp: 0.6)
        Synth.addBass(&track, sampleRate: rate, beatSeconds: beat, midi: 33, amp: 0.3)
        Synth.addHats(&track, sampleRate: rate, beatSeconds: beat / 2, amp: 0.1)
        // Sung phrases (sustained vowels, 2 s on / 0.5 s gap) in the second half.
        var t = 16.0
        let notes: [Double] = [220, 247, 262, 247, 220, 196]
        var i = 0
        while t + 2 <= 32 {
            Synth.addVoice(&track, sampleRate: rate, f0: notes[i % notes.count], amp: 0.12, from: t, to: t + 2)
            t += 2.5; i += 1
        }
        let profile = EnergyAnalyzer.analyze(mono: track, sampleRate: rate, grid: BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 1))
        let before = mean(profile.vocalPresence[0..<7])
        let during = mean(profile.vocalPresence[9..<15])
        print("VOCALHEURISTIC instrumental \(before) with voice \(during); \(profile.vocalPresence.map { String(format: "%.2f", $0) })")
        XCTAssertLessThan(before, 0.1, "kick + bass + hats must not read as vocals")
        XCTAssertGreaterThan(during, 0.3, "sustained harmonic mid-range voice should register")
        XCTAssertTrue(profile.vocalPresence.allSatisfy { $0 >= 0 && $0 <= 1 })
    }

    func testAnalyzersPerformanceSixMinuteTrack() throws {
        // Reported, not a CI gate (debug builds are an order of magnitude slower than release).
        let rate = 48000.0
        let minute = Self.club(rate: rate, seconds: 60)
        var track: [Float] = []
        track.reserveCapacity(minute.count * 6)
        for _ in 0..<6 { track += minute }
        let grid = BeatGrid(bpm: 124, firstBeatSeconds: 0, confidence: 1)
        let stereo = interleaved(left: track, right: track)

        func time(_ label: String, _ body: () -> Void) {
            let t0 = Date()
            body()
            print(String(format: "PERF 6-min track: %@ %.2f s", label, Date().timeIntervalSince(t0)))
        }
        time("KeyDetector") { _ = KeyDetector.detect(mono: track, sampleRate: rate) }
        time("EnergyAnalyzer") { _ = EnergyAnalyzer.analyze(mono: track, sampleRate: rate, grid: grid) }
        time("LoudnessMeter") { _ = LoudnessMeter.measure(interleaved: stereo, frameCount: track.count, sampleRate: rate) }
    }
}
