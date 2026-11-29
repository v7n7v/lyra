import XCTest
import LyraCore
@testable import LyraDSPCore

/// Beat grid + phrase detection on synthetic signals generated here. Nothing is
/// loaded from disk; every track is rendered from kick / hat / clap / bass / pad
/// voices at known times, so the expected grid is exact.
final class BeatGridAnalyzerTests: XCTestCase {
    private let sampleRate = 48_000.0

    // MARK: - Synthesis

    /// Deterministic xorshift noise in -1...1.
    private struct Noise {
        var state: UInt64
        init(seed: UInt64) { state = seed | 1 }
        mutating func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(Double(state % 2_000_001) / 1_000_000.0 - 1.0)
        }
    }

    private struct Voices {
        var kick: [Float]
        var hat: [Float]
        var clap: [Float]
        init(sampleRate: Double) {
            var rng = Noise(seed: 0x9E3779B97F4A7C15)
            // Kick: 160 -> 45 Hz sweep, 0.5 ms attack, ~90 ms decay constant.
            let kickLength = Int(0.25 * sampleRate)
            var phase = 0.0
            kick = (0..<kickLength).map { i in
                let t = Double(i) / sampleRate
                let freq = 45.0 + 115.0 * exp(-t / 0.03)
                phase += 2 * Double.pi * freq / sampleRate
                let attack = min(1.0, t / 0.0005)
                return Float(attack * exp(-t / 0.09) * sin(phase))
            }
            // Hat: first-differenced noise burst, 10 ms decay.
            let hatLength = Int(0.05 * sampleRate)
            var prev: Float = 0
            hat = (0..<hatLength).map { i in
                let t = Double(i) / sampleRate
                let n = rng.next()
                defer { prev = n }
                return Float(exp(-t / 0.010)) * (n - prev) * 0.5
            }
            // Clap: noise burst, 35 ms decay, coarse low-pass by averaging.
            let clapLength = Int(0.12 * sampleRate)
            var smooth: Float = 0
            clap = (0..<clapLength).map { i in
                let t = Double(i) / sampleRate
                smooth += 0.35 * (rng.next() - smooth)
                return Float(exp(-t / 0.035)) * smooth * 1.6
            }
        }
    }

    private struct BeatPattern {
        var kick: Float = 0
        var hatOff: Float = 0
        var hatOn: Float = 0
        var clap: Float = 0
        var bass: Float = 0     // sustained 55 Hz note over the beat
        var pad: Float = 0      // sustained chord over the beat
    }

    private func render(beatTimes: [Double], duration: Double, jitter: Double = 0, seed: UInt64 = 7,
                        pattern: (Int) -> BeatPattern) -> [Float] {
        let voices = Voices(sampleRate: sampleRate)
        var rng = Noise(seed: seed)
        var out = [Float](repeating: 0, count: Int(duration * sampleRate))
        func add(_ sample: [Float], at time: Double, gain: Float) {
            guard gain != 0 else { return }
            let start = Int((time * sampleRate).rounded())
            guard start >= 0 else { return }
            let end = min(out.count, start + sample.count)
            guard start < end else { return }
            for i in start..<end { out[i] += sample[i - start] * gain }
        }
        // Bass and pad are continuous oscillators gated per beat with 5 ms ramps (no retrigger clicks).
        var bassGate = [(start: Int, gain: Float)]()
        var padGate = [(start: Int, gain: Float)]()
        for k in 0..<beatTimes.count where beatTimes[k] < duration {
            let p = pattern(k)
            let s = Int(beatTimes[k] * sampleRate)
            if bassGate.last?.gain != p.bass { bassGate.append((s, p.bass)) }
            if padGate.last?.gain != p.pad { padGate.append((s, p.pad)) }
        }
        func addGated(freqs: [Double], gates: [(start: Int, gain: Float)]) {
            guard gates.contains(where: { $0.gain != 0 }) else { return }
            let ramp = Int(0.005 * sampleRate)
            for (index, gate) in gates.enumerated() where gate.gain != 0 {
                let from = max(0, gate.start)
                let to = min(out.count, index + 1 < gates.count ? gates[index + 1].start : out.count)
                guard from < to else { continue }
                let prevGain = index > 0 ? gates[index - 1].gain : 0
                let nextGain = index + 1 < gates.count ? gates[index + 1].gain : 0
                for i in from..<to {
                    var g = gate.gain
                    if i - from < ramp { g = prevGain + (gate.gain - prevGain) * Float(i - from) / Float(ramp) }
                    else if to - i <= ramp, nextGain != gate.gain { g = nextGain + (gate.gain - nextGain) * Float(to - i) / Float(ramp) }
                    let t = Double(i) / sampleRate
                    var v = 0.0
                    for f in freqs { v += sin(2 * Double.pi * f * t) }
                    out[i] += g * Float(v / Double(freqs.count))
                }
            }
        }
        addGated(freqs: [55], gates: bassGate)
        addGated(freqs: [261.6, 329.6, 392.0], gates: padGate)
        for k in 0..<beatTimes.count {
            let t = beatTimes[k]
            if t >= duration { break }
            let p = pattern(k)
            let next = k + 1 < beatTimes.count ? beatTimes[k + 1] : t + (t - beatTimes[max(0, k - 1)])
            let j = { jitter > 0 ? Double(rng.next()) * jitter : 0 }
            add(voices.kick, at: t + j(), gain: p.kick)
            add(voices.hat, at: t + j(), gain: p.hatOn)
            add(voices.hat, at: t + (next - t) / 2 + j(), gain: p.hatOff)
            add(voices.clap, at: t + j(), gain: p.clap)
        }
        return out
    }

    private func constantBeats(bpm: Double, first: Double, duration: Double) -> [Double] {
        let period = 60.0 / bpm
        var beats: [Double] = []
        var t = first
        while t < duration + period { beats.append(t); t += period }
        return beats
    }

    private func kickOnly(bpm: Double, first: Double, duration: Double) -> [Float] {
        render(beatTimes: constantBeats(bpm: bpm, first: first, duration: duration), duration: duration) { _ in
            BeatPattern(kick: 0.9)
        }
    }

    /// A house-style groove: kick every beat, clap on 2 and 4, 8th hats, bass and pad.
    private func fullMix(bpm: Double, first: Double, duration: Double, jitter: Double = 0) -> [Float] {
        render(beatTimes: constantBeats(bpm: bpm, first: first, duration: duration), duration: duration,
               jitter: jitter) { k in
            BeatPattern(kick: 0.8, hatOff: 0.35, hatOn: k % 2 == 0 ? 0.12 : 0.0,
                        clap: k % 2 == 1 ? 0.4 : 0, bass: 0.18, pad: 0.06)
        }
    }

    // MARK: - Tempo and phase

    func testConstant124BPMKickTrack() throws {
        let mono = kickOnly(bpm: 124, first: 0.37, duration: 60)
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        print("[WP1] 124 BPM kick-only: bpm=\(grid.bpm) first=\(grid.firstBeatSeconds) conf=\(grid.confidence) beatTimes=\(grid.beatTimes != nil)")
        XCTAssertEqual(grid.bpm, 124, accuracy: 0.1)
        XCTAssertEqual(grid.firstBeatSeconds, 0.37, accuracy: 0.010)
        XCTAssertNil(grid.beatTimes, "a constant track must not carry explicit beat times")
        XCTAssertGreaterThanOrEqual(grid.confidence, BeatGrid.minimumConfidenceForBeatmatch)
        // Late beats stay on the grid too (no tempo-error accumulation).
        let lateIndex = 100.0
        let expected = 0.37 + lateIndex * 60.0 / 124
        XCTAssertEqual(grid.time(ofBeat: lateIndex), expected, accuracy: 0.010)
    }

    func testFullMixWithHumanJitter() throws {
        let mono = fullMix(bpm: 126, first: 0.123, duration: 90, jitter: 0.003)
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        print("[WP1] 126 BPM full mix +-3 ms jitter: bpm=\(grid.bpm) first=\(grid.firstBeatSeconds) conf=\(grid.confidence)")
        XCTAssertEqual(grid.bpm, 126, accuracy: 0.1)
        XCTAssertEqual(grid.firstBeatSeconds, 0.123, accuracy: 0.010)
        XCTAssertGreaterThanOrEqual(grid.confidence, BeatGrid.minimumConfidenceForBeatmatch)
        XCTAssertNil(grid.beatTimes)
    }

    func testNonIntegerTempoPrecision() throws {
        let mono = kickOnly(bpm: 123.457, first: 0.25, duration: 120)
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        print("[WP1] 123.457 BPM: bpm=\(grid.bpm) first=\(grid.firstBeatSeconds)")
        XCTAssertEqual(grid.bpm, 123.457, accuracy: 0.05)
        XCTAssertEqual(grid.firstBeatSeconds, 0.25, accuracy: 0.010)
    }

    func testTempoAcrossTheDJRange() throws {
        for bpm in [88.0, 100.0, 140.0, 174.0] {
            let mono = fullMix(bpm: bpm, first: 0.21, duration: 45)
            let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate), "bpm \(bpm)")
            print("[WP1] range \(bpm): bpm=\(grid.bpm) first=\(grid.firstBeatSeconds) conf=\(grid.confidence)")
            XCTAssertEqual(grid.bpm, bpm, accuracy: 0.1, "bpm \(bpm)")
            XCTAssertEqual(grid.firstBeatSeconds, 0.21, accuracy: 0.010, "bpm \(bpm)")
        }
    }

    func testDownbeatPhase() throws {
        // Accent (louder kick, bass note and clap-free) on beat 1 of each bar; the
        // track starts 0..3 beats before a downbeat.
        let bpm = 128.0
        for accentBeat in 0..<4 {
            let beats = constantBeats(bpm: bpm, first: 0.21, duration: 60)
            let mono = render(beatTimes: beats, duration: 60) { k in
                let isDownbeat = k % 4 == accentBeat
                return BeatPattern(kick: isDownbeat ? 0.95 : 0.55, hatOff: 0.15, bass: isDownbeat ? 0.3 : 0.0)
            }
            let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
            print("[WP1] downbeat accent on beat \(accentBeat): phase=\(grid.downbeatPhase) bpm=\(grid.bpm) conf=\(grid.confidence)")
            XCTAssertEqual(grid.bpm, bpm, accuracy: 0.1)
            XCTAssertEqual(grid.downbeatPhase, accentBeat, "accent on beat index \(accentBeat)")
        }
    }

    func testSlowDriftIsTrackedBeatByBeat() throws {
        // Linear tempo ramp 120 -> 122 BPM over 90 s.
        let duration = 90.0
        var truth: [Double] = []
        var t = 0.25
        while t < duration {
            truth.append(t)
            let bpm = 120.0 + 2.0 * min(1, t / duration)
            t += 60.0 / bpm
        }
        let mono = render(beatTimes: truth + [t], duration: duration) { _ in
            BeatPattern(kick: 0.85, hatOff: 0.2)
        }
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        let beatTimes = try XCTUnwrap(grid.beatTimes, "drift larger than 15 ms must produce explicit beat times")
        XCTAssertGreaterThan(grid.confidence, BeatGrid.minimumConfidenceForBeatmatch)
        XCTAssertEqual(grid.firstBeatSeconds, 0.25, accuracy: 0.010)
        XCTAssertGreaterThanOrEqual(beatTimes.count, truth.count - 1)
        var worst = 0.0
        for (i, expected) in truth.enumerated() where i < beatTimes.count {
            worst = max(worst, abs(beatTimes[i] - expected))
        }
        print("[WP1] drift 120->122: bpm=\(grid.bpm) beats=\(beatTimes.count)/\(truth.count) worst error \(worst * 1000) ms")
        XCTAssertLessThan(worst, 0.015)
        // The BeatGrid contract lookups agree with the truth between beats as well.
        XCTAssertEqual(grid.time(ofBeat: 50.5), (truth[50] + truth[51]) / 2, accuracy: 0.015)
    }

    func testGridSurvivesKicklessBreakdowns() throws {
        // 128 BPM, kick-less 8-bar breakdowns (pad + off-beat hats only) in the middle and near the end.
        let bpm = 128.0
        let duration = 100.0
        let beats = constantBeats(bpm: bpm, first: 0.31, duration: duration)
        let mono = render(beatTimes: beats, duration: duration) { k in
            let inBreak = (64..<96).contains(k) || (160..<192).contains(k)
            return BeatPattern(kick: inBreak ? 0 : 0.85, hatOff: 0.3, clap: !inBreak && k % 2 == 1 ? 0.4 : 0,
                               bass: inBreak ? 0 : 0.2, pad: inBreak ? 0.15 : 0.05)
        }
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        print("[WP1] kick-less breakdowns: bpm=\(grid.bpm) first=\(grid.firstBeatSeconds) conf=\(grid.confidence) explicit=\(grid.beatTimes != nil)")
        XCTAssertEqual(grid.bpm, bpm, accuracy: 0.1)
        XCTAssertEqual(grid.firstBeatSeconds, 0.31, accuracy: 0.010)
        XCTAssertGreaterThanOrEqual(grid.confidence, BeatGrid.minimumConfidenceForBeatmatch,
                                    "breakdowns must not push a steady track under the beatmatch threshold")
        // Beats after a breakdown still sit on the original lattice.
        let beat200 = grid.time(ofBeat: 200)
        XCTAssertEqual(beat200, 0.31 + 200 * 60.0 / bpm, accuracy: 0.015)
    }

    func testLeadingSilenceDoesNotShiftTheLattice() throws {
        // 2.1 s of digital silence, then a 124 BPM kick track.
        let body = kickOnly(bpm: 124, first: 0.0, duration: 50)
        let mono = [Float](repeating: 0, count: Int(2.1 * sampleRate)) + body
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        XCTAssertEqual(grid.bpm, 124, accuracy: 0.1)
        // The grid is expressed from the first beat at/after 0 s; it must still be on the 2.1 s + k * period lattice.
        let period = 60.0 / 124
        var offset = (grid.firstBeatSeconds - 2.1).truncatingRemainder(dividingBy: period)
        if offset > period / 2 { offset -= period }
        if offset < -period / 2 { offset += period }
        XCTAssertEqual(offset, 0, accuracy: 0.010)
        XCTAssertGreaterThanOrEqual(grid.firstBeatSeconds, 0)
        XCTAssertLessThan(grid.firstBeatSeconds, period)
    }

    // MARK: - Rejection

    func testWhiteNoiseHasNoConfidentGrid() {
        var rng = Noise(seed: 42)
        let mono = (0..<Int(60 * sampleRate)).map { _ in rng.next() * 0.3 }
        let grid = BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate)
        print("[WP1] white noise: \(grid.map { "conf=\($0.confidence) bpm=\($0.bpm)" } ?? "nil")")
        if let grid { XCTAssertLessThan(grid.confidence, 0.4) }
    }

    func testRandomTransientsHaveNoConfidentGrid() {
        // Kicks at random (non-periodic) times: loud onsets but no tempo.
        var rng = Noise(seed: 1234)
        let voices = Voices(sampleRate: sampleRate)
        var mono = [Float](repeating: 0, count: Int(60 * sampleRate))
        var time = 0.2
        while time < 58 {
            let start = Int(time * sampleRate)
            for i in 0..<voices.kick.count where start + i < mono.count { mono[start + i] += voices.kick[i] * 0.8 }
            time += 0.25 + 0.6 * Double((rng.next() + 1) / 2)
        }
        let grid = BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate)
        print("[WP1] random transients: \(grid.map { "conf=\($0.confidence) bpm=\($0.bpm)" } ?? "nil")")
        if let grid { XCTAssertLessThan(grid.confidence, 0.4) }
    }

    func testAmbientPadHasNoConfidentGrid() {
        // Slowly evolving drone: detuned sines with a slow amplitude swell and a little noise.
        var rng = Noise(seed: 99)
        let mono: [Float] = (0..<Int(60 * sampleRate)).map { i in
            let t = Double(i) / sampleRate
            let swell = 0.6 + 0.4 * sin(2 * Double.pi * 0.07 * t)
            let tone = sin(2 * Double.pi * 110 * t) + 0.7 * sin(2 * Double.pi * 164.8 * t + 1) + 0.5 * sin(2 * Double.pi * 220.4 * t)
            return Float(0.12 * swell * tone) + 0.004 * rng.next()
        }
        let grid = BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate)
        print("[WP1] ambient pad: \(grid.map { "conf=\($0.confidence) bpm=\($0.bpm)" } ?? "nil")")
        if let grid { XCTAssertLessThan(grid.confidence, 0.4) }
    }

    func testDegenerateInputsReturnNil() {
        XCTAssertNil(BeatGridAnalyzer.analyze(mono: [], sampleRate: sampleRate))
        XCTAssertNil(BeatGridAnalyzer.analyze(mono: [Float](repeating: 0, count: Int(30 * sampleRate)), sampleRate: sampleRate))
        XCTAssertNil(BeatGridAnalyzer.analyze(mono: kickOnly(bpm: 124, first: 0.2, duration: 5), sampleRate: sampleRate),
                     "5 s is too short for a trustworthy grid")
        XCTAssertNil(BeatGridAnalyzer.analyze(mono: kickOnly(bpm: 124, first: 0.2, duration: 20), sampleRate: 100))
        // A constant tone has no onsets at all.
        let tone = (0..<Int(30 * sampleRate)).map { Float(0.3 * sin(2 * Double.pi * 440 * Double($0) / sampleRate)) }
        XCTAssertNil(BeatGridAnalyzer.analyze(mono: tone, sampleRate: sampleRate))
    }

    func testNonFiniteSamplesDoNotCrash() throws {
        var mono = kickOnly(bpm: 124, first: 0.37, duration: 30)
        mono[48_000] = .nan
        mono[200_000] = .infinity
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        XCTAssertEqual(grid.bpm, 124, accuracy: 0.2)
    }

    // MARK: - Phrases

    private func phraseTrack(introBeats: Int, bpm: Double, phrases: Int, first: Double) -> (mono: [Float], duration: Double) {
        let totalBeats = introBeats + phrases * 32
        let duration = first + Double(totalBeats) * 60.0 / bpm
        let beats = constantBeats(bpm: bpm, first: first, duration: duration)
        let mono = render(beatTimes: beats, duration: duration) { k in
            guard k >= introBeats else { return BeatPattern(kick: 0.8) }       // intro: kick only
            let section = ((k - introBeats) / 32) % 4
            var p = BeatPattern(kick: 0.8)
            if section >= 1 { p.hatOff = 0.3; p.hatOn = 0.1 }                  // add hats
            if section >= 2 { p.bass = 0.25 }                                  // then bass
            if section >= 3 { p.clap = k % 2 == 1 ? 0.35 : 0; p.pad = 0.12 }   // then clap + pad
            return p
        }
        return (mono, duration)
    }

    func testPhraseStartsLandOn32BeatMultiples() throws {
        let (mono, _) = phraseTrack(introBeats: 0, bpm: 128, phrases: 7, first: 0.37)
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        XCTAssertGreaterThanOrEqual(grid.confidence, BeatGrid.minimumConfidenceForBeatmatch)
        XCTAssertEqual(grid.downbeatPhase, 0)
        let map = PhraseDetector.detect(mono: mono, sampleRate: sampleRate, grid: grid)
        print("[WP1] phrase starts (arrangement every 32 beats): \(map.phraseStartBeats) intro=\(String(describing: map.introEndBeat)) outro=\(String(describing: map.outroStartBeat))")
        XCTAssertFalse(map.phraseStartBeats.isEmpty)
        for start in map.phraseStartBeats {
            let nearest = Int((Double(start) / 32).rounded()) * 32
            XCTAssertLessThanOrEqual(abs(start - nearest), 1, "start \(start) is not a 32-beat multiple")
            XCTAssertTrue(grid.isDownbeat(start), "start \(start) must be a downbeat")
        }
        // Every real arrangement change is reported as a phrase start.
        for expected in stride(from: 0, to: 7 * 32, by: 32) {
            XCTAssertTrue(map.phraseStartBeats.contains { abs($0 - expected) <= 1 }, "missing phrase start near beat \(expected)")
        }
    }

    func testPhraseLatticeFollowsOffsetArrangement() throws {
        // 16-beat (4-bar) kick-only intro, then arrangement changes every 32 beats: the
        // lattice is anchored at beat 16, not at the track start.
        let (mono, _) = phraseTrack(introBeats: 16, bpm: 126, phrases: 6, first: 0.2)
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        XCTAssertEqual(grid.downbeatPhase, 0)
        let map = PhraseDetector.detect(mono: mono, sampleRate: sampleRate, grid: grid)
        print("[WP1] phrase starts (16-beat intro): \(map.phraseStartBeats) intro=\(String(describing: map.introEndBeat))")
        for expected in [16, 48, 80, 112, 144] {
            XCTAssertTrue(map.phraseStartBeats.contains { abs($0 - expected) <= 1 }, "missing phrase start near beat \(expected)")
        }
        for start in map.phraseStartBeats where start >= 16 {
            XCTAssertLessThanOrEqual(abs((start - 16) - Int((Double(start - 16) / 32).rounded()) * 32), 1,
                                     "start \(start) is off the 16 + 32n lattice")
        }
    }

    func testIntroEndAndOutroStart() throws {
        // 16 bars quiet intro, 32 bars at full level, 8 bars quiet outro (128 BPM).
        let bpm = 128.0
        let totalBeats = (16 + 32 + 8) * 4
        let first = 0.3
        let duration = first + Double(totalBeats) * 60.0 / bpm
        let beats = constantBeats(bpm: bpm, first: first, duration: duration)
        let mono = render(beatTimes: beats, duration: duration) { k in
            let bar = k / 4
            if bar < 16 { return BeatPattern(kick: 0.3, hatOff: 0.04) }
            if bar < 48 { return BeatPattern(kick: 0.85, hatOff: 0.25, clap: k % 2 == 1 ? 0.4 : 0, bass: 0.25, pad: 0.1) }
            return BeatPattern(kick: 0.3, hatOff: 0.04)
        }
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        let map = PhraseDetector.detect(mono: mono, sampleRate: sampleRate, grid: grid)
        print("[WP1] intro/outro: intro=\(String(describing: map.introEndBeat)) outro=\(String(describing: map.outroStartBeat)) starts=\(map.phraseStartBeats)")
        let intro = try XCTUnwrap(map.introEndBeat)
        let outro = try XCTUnwrap(map.outroStartBeat)
        XCTAssertLessThanOrEqual(abs(intro - 64), 4, "intro should end at the first full-level bar (beat 64)")
        XCTAssertLessThanOrEqual(abs(outro - 192), 4, "outro should start where the level drops (beat 192)")
    }

    func testPhraseDetectorHandlesDegenerateInput() {
        let grid = BeatGrid(bpm: 128, firstBeatSeconds: 0.1, confidence: 1)
        XCTAssertEqual(PhraseDetector.detect(mono: [], sampleRate: sampleRate, grid: grid).phraseStartBeats, [])
        let silent = [Float](repeating: 0, count: Int(30 * sampleRate))
        XCTAssertEqual(PhraseDetector.detect(mono: silent, sampleRate: sampleRate, grid: grid).phraseStartBeats, [])
        let short = kickOnly(bpm: 128, first: 0.1, duration: 4)
        let map = PhraseDetector.detect(mono: short, sampleRate: sampleRate, grid: grid)
        XCTAssertLessThanOrEqual(map.phraseStartBeats.count, 1)
        let badGrid = BeatGrid(bpm: 0, firstBeatSeconds: 0, confidence: 1)
        XCTAssertEqual(PhraseDetector.detect(mono: short, sampleRate: sampleRate, grid: badGrid).phraseStartBeats, [])
    }

    // MARK: - Performance (reported, not a CI gate)

    func testSixMinuteTrackAnalysisTime() throws {
        // Tile a rendered 8-bar loop (125 BPM = 23040 samples per beat) to six minutes.
        let bpm = 125.0
        let loopBeats = 32
        let loopDuration = Double(loopBeats) * 60.0 / bpm
        let loop = render(beatTimes: constantBeats(bpm: bpm, first: 0.0, duration: loopDuration), duration: loopDuration) { k in
            BeatPattern(kick: 0.8, hatOff: 0.3, hatOn: k % 2 == 0 ? 0.1 : 0, clap: k % 2 == 1 ? 0.4 : 0, bass: 0.2, pad: 0.06)
        }
        var mono: [Float] = []
        mono.reserveCapacity(Int(360 * sampleRate) + loop.count)
        while mono.count < Int(360 * sampleRate) { mono.append(contentsOf: loop) }
        mono.removeLast(mono.count - Int(360 * sampleRate))

        let start = Date()
        let grid = try XCTUnwrap(BeatGridAnalyzer.analyze(mono: mono, sampleRate: sampleRate))
        let gridTime = Date().timeIntervalSince(start)
        let phraseStart = Date()
        let map = PhraseDetector.detect(mono: mono, sampleRate: sampleRate, grid: grid)
        let phraseTime = Date().timeIntervalSince(phraseStart)
        #if DEBUG
        let configuration = "debug"
        #else
        let configuration = "release"
        #endif
        print("[WP1][perf][\(configuration)] 6-minute track: grid \(String(format: "%.3f", gridTime)) s, phrases \(String(format: "%.3f", phraseTime)) s, total \(String(format: "%.3f", gridTime + phraseTime)) s; bpm=\(grid.bpm) conf=\(grid.confidence) phrases=\(map.phraseStartBeats.count)")
        XCTAssertEqual(grid.bpm, 125, accuracy: 0.1)
        #if !DEBUG
        // Plan target (release, Apple Silicon). Reported above; asserted only in release builds.
        XCTAssertLessThan(gridTime + phraseTime, 1.5)
        #endif
    }
}
