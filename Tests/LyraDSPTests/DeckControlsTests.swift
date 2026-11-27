import XCTest
import LyraCore

// M7: SYNC beat-phase math, BPM nudge / whole number, song-range rules and transition-length helpers.

final class DeckControlsTests: XCTestCase {
    // MARK: Beat phase

    private func grid(bpm: Double, first: Double, confidence: Double = 0.9) -> BeatGrid {
        BeatGrid(bpm: bpm, firstBeatSeconds: first, confidence: confidence)
    }

    /// Where the own deck's beats land after moving by `offset`, as a fraction of the other deck's beat phase.
    private func phase(_ g: BeatGrid, at position: Double) -> Double {
        let f = g.beatIndex(at: position) - g.beatIndex(at: position).rounded(.down)
        return f
    }

    func testOffsetMovesOwnBeatsOntoOtherBeats() throws {
        let own = grid(bpm: 120, first: 0)          // beat every 0.5 s
        let other = grid(bpm: 120, first: 0.1)
        // own at 10.0 s: exactly on a beat. other at 10.0 s: 0.1 s before... its beats are at 0.1 + 0.5k.
        let offset = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: 10.0, ownRate: 1, otherGrid: other, otherPosition: 10.0, otherRate: 1))
        // other's phase: (10 - 0.1)/0.5 = 19.8 -> 0.8; own phase 0 -> delta +0.8 wraps to -0.2 beat = -0.1 s.
        XCTAssertEqual(offset, -0.1, accuracy: 1e-9)
        XCTAssertEqual(phase(own, at: 10.0 + offset), phase(other, at: 10.0), accuracy: 1e-9)
    }

    func testOffsetSignIsPositiveWhenOwnIsAheadOfOtherByLessThanHalfABeatBehind() throws {
        let own = grid(bpm: 120, first: 0)
        let other = grid(bpm: 120, first: 0)
        // own is 0.1 s after its beat, other is exactly on a beat: move earlier (negative).
        let earlier = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: 10.1, ownRate: 1, otherGrid: other, otherPosition: 20.0, otherRate: 1))
        XCTAssertEqual(earlier, -0.1, accuracy: 1e-9)
        // own is 0.1 s before its beat: move later (positive).
        let later = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: 9.9, ownRate: 1, otherGrid: other, otherPosition: 20.0, otherRate: 1))
        XCTAssertEqual(later, 0.1, accuracy: 1e-9)
    }

    func testOffsetWrapsAtHalfABeat() throws {
        let own = grid(bpm: 120, first: 0)
        let other = grid(bpm: 120, first: 0)
        // 0.3 s after a beat (phase 0.6): a half-beat is 0.25 s, so the short way is +0.2 s forward.
        let forward = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: 10.3, ownRate: 1, otherGrid: other, otherPosition: 20.0, otherRate: 1))
        XCTAssertEqual(forward, 0.2, accuracy: 1e-9)
        // 0.2 s after a beat (phase 0.4): the short way is back 0.2 s.
        let back = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: 10.2, ownRate: 1, otherGrid: other, otherPosition: 20.0, otherRate: 1))
        XCTAssertEqual(back, -0.2, accuracy: 1e-9)
        // Never more than half a beat in either direction, whatever the phases.
        for step in 0..<100 {
            let position = 10.0 + Double(step) * 0.0731
            let offset = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
                ownGrid: own, ownPosition: position, ownRate: 1, otherGrid: grid(bpm: 120, first: 0.17), otherPosition: 33.3, otherRate: 1))
            XCTAssertLessThanOrEqual(abs(offset), 0.25 + 1e-9)
        }
    }

    func testAlreadyAlignedNeedsNoMove() throws {
        let own = grid(bpm: 128, first: 0.2)
        let other = grid(bpm: 128, first: 0.2)
        let offset = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: 30.2, ownRate: 1, otherGrid: other, otherPosition: 61.0 + 0.2 - 0.0, otherRate: 1))
        // other: (61.2 - 0.2) / spb(0.46875) = 130.13... not necessarily aligned; just check the result is a valid shift.
        XCTAssertLessThanOrEqual(abs(offset), own.secondsPerBeat / 2 + 1e-9)
        let same = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: 30.2, ownRate: 1, otherGrid: other, otherPosition: 30.2, otherRate: 1))
        XCTAssertEqual(same, 0, accuracy: 1e-9)
    }

    func testSeekLandingModelKeepsBeatsAlignedAfterLatency() throws {
        // Matched tempos: 100 BPM grid at rate 1.2 = 120 effective, 120 BPM grid at 1.0.
        let own = grid(bpm: 100, first: 0)
        let other = grid(bpm: 120, first: 0)
        let ownPos = 20.2, otherPos = 40.1
        for lookahead in [0.0, 0.02, 0.12, 0.35] {
            let r = try XCTUnwrap(DeckControlMath.beatAlignedSeekTarget(
                ownGrid: own, ownPosition: ownPos, ownRate: 1.2,
                otherGrid: other, otherPosition: otherPos, otherRate: 1.0, lookahead: lookahead))
            // The seek value X is applied L seconds later, when the other deck has moved on by otherRate * L.
            XCTAssertEqual(phase(own, at: r.target), phase(other, at: otherPos + 1.0 * lookahead), accuracy: 1e-9,
                           "lookahead \(lookahead)")
            XCTAssertLessThanOrEqual(abs(r.offset), own.secondsPerBeat / 2 + 1e-9)
        }
    }

    func testDifferentRatesAndLookahead() throws {
        // Tempo-matched pair at different rates: 100 BPM grid at rate 1.2 = 120 effective, 120 BPM grid at 1.0.
        // Matched tempos keep the phase difference constant, so the move does not depend on the lookahead.
        let own = grid(bpm: 100, first: 0)
        let other = grid(bpm: 120, first: 0)
        let ownPos = 20.2, otherPos = 40.1
        let now = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: ownPos, ownRate: 1.2, otherGrid: other, otherPosition: otherPos, otherRate: 1.0))
        let later = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: own, ownPosition: ownPos, ownRate: 1.2, otherGrid: other, otherPosition: otherPos, otherRate: 1.0,
            lookahead: 0.35))
        XCTAssertEqual(now, later, accuracy: 1e-9)
        XCTAssertLessThanOrEqual(abs(now), own.secondsPerBeat / 2 + 1e-9)
        // Beats line up after the move, on the rate-advanced positions.
        XCTAssertEqual(phase(own, at: ownPos + now + 1.2 * 0.35), phase(other, at: otherPos + 1.0 * 0.35), accuracy: 1e-9)

        // Unmatched tempos (both at rate 1): the phase at the instant the seek lands is what counts, so a
        // lookahead changes the move, and the beats line up at that instant.
        let slowOwn = grid(bpm: 100, first: 0)
        let lookahead = 0.35
        let moved = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: slowOwn, ownPosition: ownPos, ownRate: 1.0, otherGrid: other, otherPosition: otherPos, otherRate: 1.0,
            lookahead: lookahead))
        let immediate = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: slowOwn, ownPosition: ownPos, ownRate: 1.0, otherGrid: other, otherPosition: otherPos, otherRate: 1.0))
        XCTAssertGreaterThan(abs(moved - immediate), 1e-3)
        XCTAssertEqual(phase(slowOwn, at: ownPos + moved + lookahead), phase(other, at: otherPos + lookahead), accuracy: 1e-9)
    }

    func testDoubledGridAlignsToTheSameBeats() throws {
        // A x2-corrected grid (e.g. detected 62 -> 124) has beats every 0.4839 s; the other deck is natively 124.
        let doubled = grid(bpm: 124, first: 0.05)
        let native = grid(bpm: 124, first: 0.05)
        let offset = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: doubled, ownPosition: 12.0, ownRate: 1, otherGrid: native, otherPosition: 55.5, otherRate: 1))
        XCTAssertEqual(phase(doubled, at: 12.0 + offset), phase(native, at: 55.5), accuracy: 1e-9)
        // A half-time deck against a normal deck: beat for beat the offset still lands on the other's beat.
        let slow = grid(bpm: 62, first: 0)        // beat every 0.9677 s
        let fast = grid(bpm: 124, first: 0)       // beat every 0.4839 s
        let result = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: fast, ownPosition: 7.77, ownRate: 1, otherGrid: slow, otherPosition: 3.3, otherRate: 1))
        XCTAssertLessThanOrEqual(abs(result), fast.secondsPerBeat / 2 + 1e-9)
        XCTAssertEqual(phase(fast, at: 7.77 + result), phase(slow, at: 3.3), accuracy: 1e-9)
    }

    func testBeatTimesGridIsHonoured() throws {
        // A drifting grid: beats at 0, 0.5, 1.02, 1.55 ...
        let drifting = BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 0.9, beatTimes: [0, 0.5, 1.02, 1.55, 2.09, 2.64])
        let steady = grid(bpm: 120, first: 0)
        let offset = try XCTUnwrap(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: drifting, ownPosition: 1.3, ownRate: 1, otherGrid: steady, otherPosition: 10.0, otherRate: 1))
        // own is between beats 2 (1.02) and 3 (1.55): phase ~0.528; the other is on a beat -> back to beat 3 (+0.25).
        XCTAssertEqual(offset, 0.25, accuracy: 1e-9)
    }

    func testUnusableInputGivesNil() {
        let good = grid(bpm: 120, first: 0)
        XCTAssertNil(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: grid(bpm: 0, first: 0), ownPosition: 1, ownRate: 1, otherGrid: good, otherPosition: 1, otherRate: 1))
        XCTAssertNil(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: good, ownPosition: .nan, ownRate: 1, otherGrid: good, otherPosition: 1, otherRate: 1))
        XCTAssertNil(DeckControlMath.beatPhaseOffsetSeconds(
            ownGrid: good, ownPosition: 1, ownRate: 0, otherGrid: good, otherPosition: 1, otherRate: 1))
    }

    // MARK: Sync mode plan

    func testSyncPlanByMode() {
        let sure = grid(bpm: 124, first: 0, confidence: 0.9)
        let unsure = grid(bpm: 124, first: 0, confidence: 0.3)

        // Tempo only: never aligns.
        XCTAssertFalse(DeckControlMath.syncPlan(mode: .tempo, ownIsLocal: true, otherIsLocal: true, ownGrid: sure, otherGrid: sure,
                                                ownIsPlaying: true, otherIsPlaying: true).alignBeats)
        // Tempo + beat: aligns two confident grids, local or not.
        XCTAssertTrue(DeckControlMath.syncPlan(mode: .tempoAndBeat, ownIsLocal: true, otherIsLocal: true, ownGrid: sure, otherGrid: sure,
                                               ownIsPlaying: true, otherIsPlaying: true).alignBeats)
        XCTAssertTrue(DeckControlMath.syncPlan(mode: .tempoAndBeat, ownIsLocal: false, otherIsLocal: true, ownGrid: sure, otherGrid: sure,
                                               ownIsPlaying: true, otherIsPlaying: true).alignBeats)
        // Auto: aligns files only.
        XCTAssertTrue(DeckControlMath.syncPlan(mode: .auto, ownIsLocal: true, otherIsLocal: true, ownGrid: sure, otherGrid: sure,
                                               ownIsPlaying: true, otherIsPlaying: true).alignBeats)
        let streamPlan = DeckControlMath.syncPlan(mode: .auto, ownIsLocal: true, otherIsLocal: false, ownGrid: sure, otherGrid: sure,
                                                  ownIsPlaying: true, otherIsPlaying: true)
        XCTAssertFalse(streamPlan.alignBeats)
        XCTAssertNotNil(streamPlan.note)

        // Missing or unsure grids: tempo only, with the reason.
        for mode in [SyncMode.auto, .tempoAndBeat] {
            let noOwn = DeckControlMath.syncPlan(mode: mode, ownIsLocal: true, otherIsLocal: true, ownGrid: nil, otherGrid: sure,
                                                 ownIsPlaying: true, otherIsPlaying: true)
            XCTAssertFalse(noOwn.alignBeats)
            XCTAssertNotNil(noOwn.note)
            let weakOther = DeckControlMath.syncPlan(mode: mode, ownIsLocal: true, otherIsLocal: true, ownGrid: sure, otherGrid: unsure,
                                                     ownIsPlaying: true, otherIsPlaying: true)
            XCTAssertFalse(weakOther.alignBeats)
            XCTAssertNotNil(weakOther.note)
        }
        // A stopped deck has no running phase.
        let stopped = DeckControlMath.syncPlan(mode: .tempoAndBeat, ownIsLocal: true, otherIsLocal: true, ownGrid: sure, otherGrid: sure,
                                               ownIsPlaying: true, otherIsPlaying: false)
        XCTAssertFalse(stopped.alignBeats)
        XCTAssertNotNil(stopped.note)
    }

    // MARK: BPM nudge

    func testNudgeStepsAndRounds() {
        XCTAssertEqual(DeckControlMath.nudgedBPM(124.0, by: 0.1) ?? 0, 124.1, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.nudgedBPM(124.0, by: -1) ?? 0, 123.0, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.nudgedBPM(124.0, by: 0.01) ?? 0, 124.01, accuracy: 1e-9)
        // Floating point drift is rounded away: 0.1 steps stay on 0.01.
        var bpm = 120.0
        for _ in 0..<30 { bpm = DeckControlMath.nudgedBPM(bpm, by: 0.1) ?? bpm }
        XCTAssertEqual(bpm, 123.0, accuracy: 1e-9)
        // A value off the 0.01 grid snaps onto it.
        XCTAssertEqual(DeckControlMath.nudgedBPM(123.456, by: 0.1) ?? 0, 123.56, accuracy: 1e-9)
    }

    func testNudgeIsClampedTo40To250() {
        XCTAssertEqual(DeckControlMath.nudgedBPM(249.5, by: 1) ?? 0, 250, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.nudgedBPM(250, by: 0.01) ?? 0, 250, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.nudgedBPM(40.4, by: -1) ?? 0, 40, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.nudgedBPM(40, by: -0.01) ?? 0, 40, accuracy: 1e-9)
        XCTAssertNil(DeckControlMath.nudgedBPM(.nan, by: 1))
        XCTAssertNil(DeckControlMath.nudgedBPM(120, by: .infinity))
    }

    func testWholeNumberRounding() {
        XCTAssertEqual(DeckControlMath.wholeNumberBPM(123.49) ?? 0, 123, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.wholeNumberBPM(123.5) ?? 0, 124, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.wholeNumberBPM(123.51) ?? 0, 124, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.wholeNumberBPM(128.0) ?? 0, 128, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.wholeNumberBPM(250.4) ?? 0, 250, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.wholeNumberBPM(39.6) ?? 0, 40, accuracy: 1e-9)
        XCTAssertEqual(DeckControlMath.wholeNumberBPM(12) ?? 0, 40, accuracy: 1e-9)
        XCTAssertNil(DeckControlMath.wholeNumberBPM(.infinity))
    }

    func testNudgedValueIsAcceptedByTheCueStore() throws {
        // The store keeps what the math produces: edge values (40, 250) round-trip.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-m7-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CueStore(storageURL: directory.appendingPathComponent("cues.json"))
        for value in [40.0, 124.01, 250.0] {
            store.setBPMOverride(trackID: "t", title: "T", artist: "A", bpm: DeckControlMath.nudgedBPM(value, by: 0))
            XCTAssertEqual(try XCTUnwrap(store.bpmOverride(for: "t")), value, accuracy: 1e-9)
        }
    }

    // MARK: Song range

    func testSettingMixInAndOutKeepsOrder() throws {
        var outcome = DeckControlMath.applying(.setMixIn(30), to: nil, duration: 240)
        XCTAssertEqual(outcome.range, SongRange(mixInSeconds: 30, mixOutSeconds: nil))
        XCTAssertFalse(outcome.clearedOther)
        outcome = DeckControlMath.applying(.setMixOut(200), to: outcome.range, duration: 240)
        XCTAssertEqual(outcome.range, SongRange(mixInSeconds: 30, mixOutSeconds: 200))
        XCTAssertFalse(outcome.clearedOther)
        XCTAssertEqual(outcome.appliedSeconds, 200)
    }

    func testSettingOnePastTheOtherClearsTheOther() {
        let range = SongRange(mixInSeconds: 30, mixOutSeconds: 200)
        // Mix-in moved after the mix-out: the mix-out goes.
        let pastOut = DeckControlMath.applying(.setMixIn(210), to: range, duration: 240)
        XCTAssertEqual(pastOut.range, SongRange(mixInSeconds: 210, mixOutSeconds: nil))
        XCTAssertTrue(pastOut.clearedOther)
        // Mix-out moved before the mix-in: the mix-in goes.
        let beforeIn = DeckControlMath.applying(.setMixOut(10), to: range, duration: 240)
        XCTAssertEqual(beforeIn.range, SongRange(mixInSeconds: nil, mixOutSeconds: 10))
        XCTAssertTrue(beforeIn.clearedOther)
        // Equal counts as "not before": the mix-in must be strictly before the mix-out.
        let equal = DeckControlMath.applying(.setMixIn(200), to: range, duration: 240)
        XCTAssertEqual(equal.range, SongRange(mixInSeconds: 200, mixOutSeconds: nil))
        XCTAssertTrue(equal.clearedOther)
        // Moving within the valid order keeps both.
        let fine = DeckControlMath.applying(.setMixIn(45), to: range, duration: 240)
        XCTAssertEqual(fine.range, SongRange(mixInSeconds: 45, mixOutSeconds: 200))
        XCTAssertFalse(fine.clearedOther)
    }

    func testSongRangeValuesAreClamped() {
        XCTAssertEqual(DeckControlMath.applying(.setMixIn(-5), to: nil, duration: 240).range?.mixInSeconds, 0)
        XCTAssertEqual(DeckControlMath.applying(.setMixOut(999), to: nil, duration: 240).range?.mixOutSeconds, 240)
        // Unknown duration: only the lower bound applies.
        XCTAssertEqual(DeckControlMath.applying(.setMixOut(999), to: nil, duration: 0).range?.mixOutSeconds, 999)
        XCTAssertEqual(DeckControlMath.applying(.setMixIn(-1), to: nil, duration: 0).range?.mixInSeconds, 0)
        // A non-finite value changes nothing.
        let unchanged = DeckControlMath.applying(.setMixIn(.nan), to: SongRange(mixInSeconds: 5), duration: 240)
        XCTAssertEqual(unchanged.range, SongRange(mixInSeconds: 5))
        XCTAssertNil(unchanged.appliedSeconds)
        // Clamping can create a collision: a mix-out beyond the end clamps onto a mix-in at the end -> cleared.
        let collide = DeckControlMath.applying(.setMixOut(500), to: SongRange(mixInSeconds: 240), duration: 240)
        XCTAssertEqual(collide.range, SongRange(mixInSeconds: nil, mixOutSeconds: 240))
        XCTAssertTrue(collide.clearedOther)
    }

    func testClearAndEmptyRange() {
        XCTAssertNil(DeckControlMath.applying(.clear, to: SongRange(mixInSeconds: 1, mixOutSeconds: 2), duration: 100).range)
        XCTAssertNil(DeckControlMath.applying(.clear, to: nil, duration: 100).range)
    }

    func testSongRangeRoundTripsThroughTheCueStore() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-m7-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("cues.json")
        let store = CueStore(storageURL: url)
        let outcome = DeckControlMath.applying(.setMixOut(180), to: DeckControlMath.applying(.setMixIn(12.5), to: nil, duration: 240).range, duration: 240)
        store.setSongRange(trackID: "t", title: "T", artist: "A", range: outcome.range)
        XCTAssertEqual(store.songRange(for: "t"), SongRange(mixInSeconds: 12.5, mixOutSeconds: 180))
        store.setSongRange(trackID: "t", title: "T", artist: "A", range: DeckControlMath.applying(.clear, to: outcome.range, duration: 240).range)
        XCTAssertNil(store.songRange(for: "t"))
    }

    func testMixPointFractionForTheProgressBar() {
        XCTAssertEqual(DeckControlMath.fraction(ofSeconds: 60, duration: 240) ?? -1, 0.25, accuracy: 1e-12)
        XCTAssertEqual(DeckControlMath.fraction(ofSeconds: 300, duration: 240) ?? -1, 1, accuracy: 1e-12)
        XCTAssertNil(DeckControlMath.fraction(ofSeconds: 60, duration: 0))
    }

    // MARK: Transition length

    func testBlendLengthOptionsAndSnapping() {
        XCTAssertEqual(DeckControlMath.blendLengthOptionsBeats, [8, 16, 32, 64])
        XCTAssertEqual(DeckControlMath.snappedBlendLength(8), 8)
        XCTAssertEqual(DeckControlMath.snappedBlendLength(64), 64)
        XCTAssertEqual(DeckControlMath.snappedBlendLength(20), 16)      // closer to 16
        XCTAssertEqual(DeckControlMath.snappedBlendLength(24), 16)      // tie: the shorter
        XCTAssertEqual(DeckControlMath.snappedBlendLength(40), 32)
        XCTAssertEqual(DeckControlMath.snappedBlendLength(1000), 64)
        XCTAssertEqual(DeckControlMath.snappedBlendLength(.nan), 32)
        XCTAssertEqual(DeckControlMath.blendLengthLegend(beats: 8), "2 BARS")
        XCTAssertEqual(DeckControlMath.blendLengthLegend(beats: 16), "4 BARS")
        XCTAssertEqual(DeckControlMath.blendLengthLegend(beats: 32), "8 BARS")
        XCTAssertEqual(DeckControlMath.blendLengthLegend(beats: 64), "16 BARS")
    }

    func testEveryOfferedLengthSurvivesSanitizing() {
        for beats in DeckControlMath.blendLengthOptionsBeats {
            let settings = StudioSettings(autopilot: AutopilotSettings(preferredLengthBeats: beats))
            XCTAssertEqual(settings.autopilot.preferredLengthBeats, beats)
        }
    }

    func testSyncModeAndTempoModeSettingsRoundTrip() throws {
        var settings = StudioSettings()
        settings.syncMode = .tempoAndBeat
        settings.autopilot.tempoMode = .holdNative
        let decoded = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.syncMode, .tempoAndBeat)
        XCTAssertEqual(decoded.autopilot.tempoMode, .holdNative)
    }
}
