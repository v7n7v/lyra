import XCTest
import LyraCore
@testable import LyraDSPCore

/// M6: silence trim. The audible range measured by `LoudnessMeter`, `MixPointFinder` honoring it, and the
/// dead-air guard. All audio is synthesized; no fixtures.
final class SilenceTrimTests: XCTestCase {
    // MARK: - Synthesis

    private let rate = 48_000.0

    /// A stereo buffer of `seconds` of silence with sound segments laid on top.
    /// Each segment is (start, length, amplitude, channels): channels 0 = both, 1 = left only, 2 = right only.
    private func buffer(seconds: Double, rate: Double? = nil,
                        segments: [(start: Double, length: Double, amp: Float, channels: Int)]) -> (samples: [Float], frames: Int) {
        let sr = rate ?? self.rate
        let frames = Int(seconds * sr)
        var out = [Float](repeating: 0, count: frames * 2)
        for seg in segments {
            let from = Int(seg.start * sr)
            let to = min(frames, Int((seg.start + seg.length) * sr))
            guard from < to else { continue }
            for i in from..<to {
                let v = seg.amp * Float(sin(2 * Double.pi * 220 * Double(i) / sr))
                if seg.channels != 2 { out[2 * i] += v }
                if seg.channels != 1 { out[2 * i + 1] += v }
            }
        }
        return (out, frames)
    }

    private func range(_ b: (samples: [Float], frames: Int), rate: Double? = nil) -> (start: Double?, end: Double?) {
        let info = LoudnessMeter.measure(interleaved: b.samples, frameCount: b.frames, sampleRate: rate ?? self.rate)
        return (info.audibleStartSeconds, info.audibleEndSeconds)
    }

    // MARK: - Audible range

    func testSilencePaddedToneIsTrimmedAtBothEnds() throws {
        let b = buffer(seconds: 20, segments: [(5, 10, 0.2, 0)])   // silence 0-5 s, tone 5-15 s, silence 15-20 s
        let r = range(b)
        XCTAssertEqual(try XCTUnwrap(r.start), 5.0, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(r.end), 15.0, accuracy: 0.06)
    }

    func testAudibleRangeAtOtherSampleRates() throws {
        for sr in [44_100.0, 96_000.0] {
            let b = buffer(seconds: 12, rate: sr, segments: [(2, 6, 0.1, 0)])
            let r = range(b, rate: sr)
            XCTAssertEqual(try XCTUnwrap(r.start), 2.0, accuracy: 0.06, "rate \(sr)")
            XCTAssertEqual(try XCTUnwrap(r.end), 8.0, accuracy: 0.06, "rate \(sr)")
        }
    }

    func testFullyAudibleTrackSpansTheWholeFile() throws {
        let b = buffer(seconds: 10, segments: [(0, 10, 0.2, 0)])
        let r = range(b)
        XCTAssertEqual(try XCTUnwrap(r.start), 0, accuracy: 0.011)
        XCTAssertEqual(try XCTUnwrap(r.end), 10, accuracy: 0.011)
    }

    func testNoiseBelowMinus60dBFSCountsAsSilence() throws {
        // A -68 dBFS peak hiss (dither) around a real tone must not extend the range.
        let b = buffer(seconds: 20, segments: [(0, 20, 0.0004, 0), (6, 8, 0.2, 0)])
        let r = range(b)
        XCTAssertEqual(try XCTUnwrap(r.start), 6.0, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(r.end), 14.0, accuracy: 0.06)
    }

    func testJustAboveTheThresholdIsAudibleAndJustBelowIsNot() {
        // RMS of a sine is amp / sqrt(2): amp 0.0018 -> -57.9 dBFS RMS (audible), amp 0.0012 -> -61.4 dBFS (silent).
        XCTAssertNotNil(range(buffer(seconds: 4, segments: [(0, 4, 0.0018, 0)])).start)
        XCTAssertNil(range(buffer(seconds: 4, segments: [(0, 4, 0.0012, 0)])).start)
    }

    func testIsolatedBlipsShorterThan100msAreIgnored() throws {
        // Clicks at 1 s (20 ms) and 2.5 s (60 ms) before the music, and one after it ends.
        let b = buffer(seconds: 20, segments: [
            (1.0, 0.02, 0.8, 0), (2.5, 0.06, 0.8, 0),
            (6.0, 8.0, 0.2, 0),
            (17.0, 0.02, 0.8, 0)
        ])
        let r = range(b)
        XCTAssertEqual(try XCTUnwrap(r.start), 6.0, accuracy: 0.06, "early blips ignored")
        XCTAssertEqual(try XCTUnwrap(r.end), 14.0, accuracy: 0.06, "late blip ignored")
    }

    func testASoundOf150msCountsButAShorterOneDoesNot() throws {
        let kept = range(buffer(seconds: 5, segments: [(2.0, 0.15, 0.5, 0)]))
        XCTAssertEqual(try XCTUnwrap(kept.start), 2.0, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(kept.end), 2.15, accuracy: 0.06)
        XCTAssertNil(range(buffer(seconds: 5, segments: [(2.0, 0.05, 0.5, 0)])).start, "a 50 ms click is a blip")
    }

    func testOnlyBlipsOrOnlySilenceGivesNoRange() {
        XCTAssertNil(range(buffer(seconds: 6, segments: [])).start)
        XCTAssertNil(range(buffer(seconds: 6, segments: [(1, 0.02, 0.9, 0), (3, 0.03, 0.9, 0)])).end)
    }

    func testTheLouderChannelDecides() throws {
        let left = range(buffer(seconds: 10, segments: [(3, 4, 0.2, 1)]))
        let right = range(buffer(seconds: 10, segments: [(3, 4, 0.2, 2)]))
        XCTAssertEqual(try XCTUnwrap(left.start), 3, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(right.end), 7, accuracy: 0.06)
    }

    func testSeparateSoundsKeepTheOutermostEdges() throws {
        // Music, a long silent gap, more music: the range spans both (a gap in the middle is not trimmed).
        let b = buffer(seconds: 30, segments: [(4, 5, 0.2, 0), (20, 5, 0.2, 0)])
        let r = range(b)
        XCTAssertEqual(try XCTUnwrap(r.start), 4, accuracy: 0.06)
        XCTAssertEqual(try XCTUnwrap(r.end), 25, accuracy: 0.06)
    }

    func testMeasurementOtherFieldsAreUnchangedAndEdgeCasesAreSafe() {
        let b = buffer(seconds: 10, segments: [(1, 8, 0.1, 0)])
        let info = LoudnessMeter.measure(interleaved: b.samples, frameCount: b.frames, sampleRate: rate)
        XCTAssertEqual(info.peakDBFS, -20, accuracy: 0.1)
        XCTAssertTrue(info.integratedLUFS.isFinite)
        let empty = LoudnessMeter.measure(interleaved: [], frameCount: 0, sampleRate: rate)
        XCTAssertNil(empty.audibleStartSeconds)
        let tiny = LoudnessMeter.measure(interleaved: [0.5, 0.5, 0.5, 0.5], frameCount: 2, sampleRate: rate)
        XCTAssertNil(tiny.audibleEndSeconds)
        let nan = [Float](repeating: .nan, count: Int(rate) * 2)
        XCTAssertNil(LoudnessMeter.measure(interleaved: nan, frameCount: Int(rate), sampleRate: rate).audibleStartSeconds)
    }

    func testAnalysisCodableRoundTripKeepsAudibleRangeAndOldFilesDecode() throws {
        let info = LoudnessInfo(integratedLUFS: -12, peakDBFS: -1, audibleStartSeconds: 1.5, audibleEndSeconds: 200)
        let decoded = try JSONDecoder().decode(LoudnessInfo.self, from: JSONEncoder().encode(info))
        XCTAssertEqual(decoded, info)
        let old = try JSONDecoder().decode(LoudnessInfo.self, from: Data(#"{"integratedLUFS":-9,"peakDBFS":-0.5}"#.utf8))
        XCTAssertNil(old.audibleStartSeconds)
        XCTAssertNil(old.audibleEndSeconds)
    }

    // MARK: - MixPointFinder

    private func analysis(bpm: Double = 128, duration: Double, audibleStart: Double? = nil, audibleEnd: Double? = nil,
                          phrases: Bool = true, hasLoudness: Bool = true) -> TrackAnalysis {
        let grid = BeatGrid(bpm: bpm, firstBeatSeconds: 0, confidence: 0.9)
        let total = Int(duration * bpm / 60)
        var a = TrackAnalysis(source: .offline, durationSeconds: duration, grid: grid)
        if phrases {
            a.phrases = PhraseMap(phraseStartBeats: Array(stride(from: 0, to: total, by: 32)),
                                  introEndBeat: 32, outroStartBeat: total - 64)
        }
        if hasLoudness {
            a.loudness = LoudnessInfo(integratedLUFS: -10, peakDBFS: -1,
                                      audibleStartSeconds: audibleStart, audibleEndSeconds: audibleEnd)
        }
        return a
    }

    private func beatMatched(_ point: MixPoint, file: StaticString = #filePath, line: UInt = #line)
        -> (outBeat: Int, outSeconds: Double, inBeat: Int, inSeconds: Double)? {
        guard case .beatMatched(let ob, let os, let ib, let isec) = point else {
            XCTFail("expected a beat-matched mix point", file: file, line: line)
            return nil
        }
        return (ob, os, ib, isec)
    }

    func testOutgoingTransitionFinishesByTheAudibleEnd() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let incoming = analysis(duration: 280)
        // 300 s track (640 beats), but the last 60 s is silence: audible end 240 s = beat 512.
        let plain = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: analysis(duration: 300), incoming: incoming, layout: layout)))
        let trimmed = try XCTUnwrap(beatMatched(MixPointFinder.find(
            outgoing: analysis(duration: 300, audibleEnd: 240), incoming: incoming, layout: layout)))
        XCTAssertEqual(plain.outBeat, 544, "without the range: unchanged behaviour")
        XCTAssertLessThanOrEqual(trimmed.outBeat + Int(layout.outgoingSourceTailBeats), 512,
                                 "the blend's outgoing audio ends before the music does")
        XCTAssertLessThanOrEqual(trimmed.outSeconds + layout.outgoingSourceTailBeats * 60 / 128, 240 + 1e-6)
        XCTAssertEqual(trimmed.outBeat, 480, "the last phrase that fits before the audible end")
        XCTAssertTrue(analysis(duration: 300).phrases!.phraseStartBeats.contains(trimmed.outBeat))
    }

    func testAudibleEndAtOrBeyondTheFileLengthChangesNothing() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let incoming = analysis(duration: 280)
        let plain = MixPointFinder.find(outgoing: analysis(duration: 300), incoming: incoming, layout: layout)
        XCTAssertEqual(plain, MixPointFinder.find(outgoing: analysis(duration: 300, audibleEnd: 300), incoming: incoming, layout: layout))
        XCTAssertEqual(plain, MixPointFinder.find(outgoing: analysis(duration: 300, hasLoudness: false), incoming: incoming, layout: layout))
    }

    func testAudibleEndWithoutAPhraseMapStillBoundsTheMix() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let out = analysis(duration: 300, audibleEnd: 200, phrases: false)
        let point = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: out, incoming: analysis(duration: 280), layout: layout)))
        XCTAssertLessThanOrEqual(point.outSeconds + layout.outgoingSourceTailBeats * 60 / 128, 200 + 1e-6)
        XCTAssertTrue(out.grid!.isDownbeat(point.outBeat))
    }

    func testIncomingNeverEntersBeforeItsAudibleStart() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let out = analysis(duration: 300)
        // Phrase starts every 32 beats = 15 s at 128 BPM. The music starts at 20 s.
        let plain = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: out, incoming: analysis(duration: 280), layout: layout)))
        let trimmed = try XCTUnwrap(beatMatched(MixPointFinder.find(
            outgoing: out, incoming: analysis(duration: 280, audibleStart: 20), layout: layout)))
        XCTAssertEqual(plain.inBeat, 0)
        XCTAssertGreaterThanOrEqual(trimmed.inSeconds, 20 - MixPointFinder.audibleStartSlackSeconds)
        XCTAssertEqual(trimmed.inBeat, 64, "the next phrase start at or after 20 s (beat 64 = 30 s)")
    }

    func testIncomingWithoutPhraseMapSnapsToTheNextDownbeat() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let inc = analysis(duration: 280, audibleStart: 20, phrases: false)
        let point = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: analysis(duration: 300), incoming: inc, layout: layout)))
        XCTAssertGreaterThanOrEqual(point.inSeconds, 20 - MixPointFinder.audibleStartSlackSeconds)
        XCTAssertTrue(inc.grid!.isDownbeat(point.inBeat))
        XCTAssertLessThan(point.inSeconds, 20 + 4 * 60 / 128 + 0.01, "the very next downbeat, not a later one")
    }

    func testAudibleStartCombinesWithTheStreamingMinimum() throws {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let inc = analysis(duration: 280, audibleStart: 20)
        // The streaming run-up wants >= 12 s; the audible start (20 s) is the stricter of the two.
        let point = try XCTUnwrap(beatMatched(MixPointFinder.find(
            outgoing: analysis(duration: 300), incoming: inc, layout: layout, minimumIncomingEntrySeconds: 12)))
        XCTAssertGreaterThanOrEqual(point.inSeconds, 20 - MixPointFinder.audibleStartSlackSeconds)
    }

    func testAnAudibleStartInTheFirstFewMillisecondsChangesNothing() {
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        let out = analysis(duration: 300)
        XCTAssertEqual(MixPointFinder.find(outgoing: out, incoming: analysis(duration: 280), layout: layout),
                       MixPointFinder.find(outgoing: out, incoming: analysis(duration: 280, audibleStart: 0.02), layout: layout))
    }

    func testNonBeatmatchedFallbackAlsoHonorsTheAudibleRange() throws {
        var out = analysis(duration: 300, audibleEnd: 240)
        out.grid = nil
        var inc = analysis(duration: 280, audibleStart: 9)
        inc.grid = nil
        let layout = RecipeFactory.layout(kind: .eqBlend, lengthBeats: 32)
        guard case .nonBeatmatched(let outSeconds, let inSeconds) = MixPointFinder.find(outgoing: out, incoming: inc, layout: layout) else {
            return XCTFail("expected the non-beatmatched fallback")
        }
        XCTAssertLessThan(outSeconds, 240)
        XCTAssertEqual(inSeconds, 9, accuracy: 1e-9)
        out.loudness = nil
        inc.loudness = nil
        guard case .nonBeatmatched(let plainOut, let plainIn) = MixPointFinder.find(outgoing: out, incoming: inc, layout: layout) else {
            return XCTFail()
        }
        XCTAssertGreaterThan(plainOut, outSeconds)
        XCTAssertEqual(plainIn, 0)
    }

    func testSlamKindsAlsoStayInsideTheAudibleEnd() throws {
        let layout = RecipeFactory.layout(kind: .quickCut, lengthBeats: 16)
        let out = analysis(duration: 300, audibleEnd: 240)
        let point = try XCTUnwrap(beatMatched(MixPointFinder.find(outgoing: out, incoming: analysis(duration: 280), layout: layout)))
        XCTAssertLessThanOrEqual(point.outSeconds, 240)
    }

    // MARK: - Dead-air guard

    /// Feeds the guard every `step` seconds from `from` to `to` (inclusive) and returns the time it fired, if it did.
    private func feed(_ guardian: inout DeadAirGuard, key: String = "t", from: Double, to: Double, step: Double = 0.5,
                      level: Double, position: Double, duration: Double, eligible: Bool = true) -> Double? {
        var t = from
        while t <= to + 1e-9 {
            if guardian.update(trackKey: key, now: t, levelDBFS: level, position: position + (t - from),
                               duration: duration, eligible: eligible) { return t }
            t += step
        }
        return nil
    }

    func testFiresOnceAfterThreeSecondsOfSilenceNearTheEnd() {
        var g = DeadAirGuard()
        let fired = feed(&g, from: 100, to: 110, level: -80, position: 200, duration: 240)
        XCTAssertEqual(fired ?? -1, 103, accuracy: 0.51, "3 s after the silence began")
        XCTAssertNil(feed(&g, from: 111, to: 130, level: -80, position: 215, duration: 240), "never twice for one track")
    }

    func testDoesNotFireBeforeThreeSecondsOrWhenAudioReturns() {
        var g = DeadAirGuard()
        XCTAssertNil(feed(&g, from: 0, to: 2.5, level: -90, position: 200, duration: 240))
        XCTAssertFalse(g.update(trackKey: "t", now: 2.9, levelDBFS: -30, position: 203, duration: 240, eligible: true),
                       "a loud reading resets the timer")
        XCTAssertNil(feed(&g, from: 3, to: 5.5, level: -90, position: 203, duration: 240), "the timer restarted at 3.0")
        XCTAssertNotNil(feed(&g, from: 6, to: 8, level: -90, position: 206, duration: 240))
    }

    func testNotInTheFirst20SecondsOrTheMiddleOfATrack() {
        var g = DeadAirGuard()
        XCTAssertNil(feed(&g, key: "intro", from: 0, to: 10, level: -90, position: 5, duration: 240), "a quiet intro is not dead air")
        XCTAssertNil(feed(&g, key: "mid", from: 0, to: 10, level: -90, position: 100, duration: 240), "mid-track silence (not near the end)")
        XCTAssertNotNil(feed(&g, key: "late", from: 0, to: 10, level: -90, position: 175, duration: 240), "past 70 % counts as the end")
        XCTAssertNotNil(feed(&g, key: "tail", from: 0, to: 10, level: -90, position: 190, duration: 240), "under 60 s left counts")
    }

    func testNeedsEligibilityAndAKnownDuration() {
        var g = DeadAirGuard()
        XCTAssertNil(feed(&g, from: 0, to: 10, level: -90, position: 200, duration: 240, eligible: false))
        XCTAssertNil(feed(&g, key: "u", from: 0, to: 10, level: -90, position: 200, duration: 0), "unknown duration")
        // Losing eligibility restarts the silence clock.
        XCTAssertNil(feed(&g, key: "e", from: 0, to: 2, level: -90, position: 200, duration: 240))
        g.restartTimer()
        XCTAssertNil(feed(&g, key: "e", from: 2.5, to: 4, level: -90, position: 202, duration: 240))
    }

    func testANewTrackResetsTheGuardAndDigitalSilenceIsSilent() {
        var g = DeadAirGuard()
        XCTAssertNotNil(feed(&g, key: "one", from: 0, to: 5, level: -.infinity, position: 200, duration: 240))
        XCTAssertNotNil(feed(&g, key: "two", from: 10, to: 15, level: -.infinity, position: 200, duration: 240))
        XCTAssertEqual(DeadAirGuard.dBFS(linear: 0), -.infinity)
        XCTAssertEqual(DeadAirGuard.dBFS(linear: 0.00316), -50, accuracy: 0.05)
    }
}
