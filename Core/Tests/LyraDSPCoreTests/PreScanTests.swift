import XCTest
import LyraCore
@testable import LyraDSPCore

// Silent pre-scan (feature/prescan): start/stop rules, time budget, effective-rate check, the session state machine
// (seek back to the cue on finish and on abort, the gate lifting only once settled), song-time mapping at 2x, the
// engine gate, and the settings default.

// MARK: - Start and stop rules

final class PreScanPolicyTests: XCTestCase {
    private let lead = 12.0

    func testAnIdleStreamDeckBehindThePlayingDeckMayStart() {
        XCTAssertEqual(PreScanPolicy.startDecision(PreScanConditions(), streamLeadSeconds: lead), .start(budgetSeconds: nil))
    }

    func testWithNothingPlayingTheDeckMayScanWhateverItsFader() {
        let c = PreScanConditions(ownGain: 1, otherGain: 0, otherPlaying: false)
        XCTAssertEqual(PreScanPolicy.startDecision(c, streamLeadSeconds: lead), .start(budgetSeconds: nil))
    }

    func testEachStartRuleBlocks() {
        func decision(_ edit: (inout PreScanConditions) -> Void) -> PreScanStart {
            var c = PreScanConditions()
            edit(&c)
            return PreScanPolicy.startDecision(c, streamLeadSeconds: lead)
        }
        XCTAssertEqual(decision { $0.enabled = false }, .blocked(.disabled))
        XCTAssertEqual(decision { $0.isStreamingDeck = false }, .blocked(.notStreaming))
        XCTAssertEqual(decision { $0.hasTrack = false }, .blocked(.noTrack))
        XCTAssertEqual(decision { $0.durationSeconds = 8 }, .blocked(.tooShort))
        XCTAssertEqual(decision { $0.alreadyAttempted = true }, .blocked(.attempted))
        XCTAssertEqual(decision { $0.learnedInFull = true }, .blocked(.learned))
        XCTAssertEqual(decision { $0.agentConnected = false }, .blocked(.noHelper))
        XCTAssertEqual(decision { $0.loadSettled = false }, .blocked(.loading))
        XCTAssertEqual(decision { $0.isPlaying = true }, .blocked(.playing))
        XCTAssertEqual(decision { $0.tapActive = false }, .blocked(.tapInactive))
        XCTAssertEqual(decision { $0.otherPlayingSameExclusiveService = true }, .blocked(.exclusiveService))
        XCTAssertEqual(decision { $0.autopilot = .busy }, .blocked(.aiDJBusy))
    }

    func testOnAirMeansTheMixerDoesNotFavourThePlayingDeck() {
        // Crossfader centred, both faders up, the other deck playing: this deck would be heard.
        XCTAssertTrue(PreScanPolicy.isOnAir(ownGain: 0.7, otherGain: 0.7, otherPlaying: true))
        XCTAssertEqual(PreScanPolicy.startDecision(PreScanConditions(ownGain: 0.7, otherGain: 0.7), streamLeadSeconds: lead),
                       .blocked(.onAir))
        // Crossfader or fader closed on this deck, or clearly favouring the other: off air.
        XCTAssertFalse(PreScanPolicy.isOnAir(ownGain: 0.05, otherGain: 0.2, otherPlaying: true))
        XCTAssertFalse(PreScanPolicy.isOnAir(ownGain: 0.3, otherGain: 0.95, otherPlaying: true))
        XCTAssertFalse(PreScanPolicy.isOnAir(ownGain: 1, otherGain: 0, otherPlaying: false))
    }

    func testTheTimeBudgetLeavesTheRunUpAndTenSecondsBeforeTheMix() {
        XCTAssertEqual(PreScanPolicy.budget(secondsToMix: 120, streamLeadSeconds: 12), 98)
        XCTAssertNil(PreScanPolicy.budget(secondsToMix: nil, streamLeadSeconds: 12))
        let plenty = PreScanConditions(autopilot: .mixIn(secondsToMix: 120))
        XCTAssertEqual(PreScanPolicy.startDecision(plenty, streamLeadSeconds: lead), .start(budgetSeconds: 98))
        let unplanned = PreScanConditions(autopilot: .mixIn(secondsToMix: nil))
        XCTAssertEqual(PreScanPolicy.startDecision(unplanned, streamLeadSeconds: lead), .start(budgetSeconds: nil))
        // 30 s to the mix: 30 - 12 - 10 = 8 s, under the 15 s minimum.
        let tight = PreScanConditions(autopilot: .mixIn(secondsToMix: 30))
        XCTAssertEqual(PreScanPolicy.startDecision(tight, streamLeadSeconds: lead), .blocked(.notEnoughTime))
        XCTAssertEqual(PreScanPolicy.fullScanWallSeconds(duration: 240, rate: 2), 120)
    }

    func testAbortRules() {
        let steady = PreScanConditions(ownGain: 0)
        XCTAssertNil(PreScanPolicy.abortReason(steady, ownGainAtStart: 0))
        func reason(_ edit: (inout PreScanConditions) -> Void) -> PreScanAbortReason? {
            var c = steady
            edit(&c)
            return PreScanPolicy.abortReason(c, ownGainAtStart: 0)
        }
        XCTAssertEqual(reason { $0.enabled = false }, .settingOff)
        XCTAssertEqual(reason { $0.isPlaying = true }, .deckPlaying)
        XCTAssertEqual(reason { $0.tapActive = false }, .tapLost)
        XCTAssertEqual(reason { $0.hasTrack = false }, .trackChanged)
        XCTAssertEqual(reason { $0.agentConnected = false }, .helperRestarted)
        XCTAssertEqual(reason { $0.otherPlayingSameExclusiveService = true }, .otherDeckExclusive)
        XCTAssertEqual(reason { $0.ownGain = 0.15 }, .crossfader, "the crossfader moving toward the deck stops the scan")
        XCTAssertEqual(reason { $0.autopilot = .busy }, .aiDJTransition)
        // A tiny wobble of the fader is not a move toward the deck.
        XCTAssertNil(reason { $0.ownGain = 0.05 })
        // On air with nothing to favour it: the other deck at the same gain.
        XCTAssertEqual(PreScanPolicy.abortReason(PreScanConditions(ownGain: 0.6, otherGain: 0.6), ownGainAtStart: 0.6), .onAir)
    }

    func testLearnedInFullNeedsTheWaveformAGridAndAKey() {
        let grid = BeatGrid(bpm: 124, firstBeatSeconds: 0.2, confidence: 0.8)
        var analysis = TrackAnalysis(source: .live, durationSeconds: 200)
        analysis.grid = grid
        analysis.key = MusicalKey(pitchClass: 9, isMinor: true)
        XCTAssertTrue(PreScanPolicy.isLearnedInFull(waveformCoverage: 0.95, analysis: analysis))
        XCTAssertFalse(PreScanPolicy.isLearnedInFull(waveformCoverage: 0.5, analysis: analysis))
        var noKey = analysis
        noKey.key = nil
        XCTAssertFalse(PreScanPolicy.isLearnedInFull(waveformCoverage: 1, analysis: noKey))
        var weakGrid = analysis
        weakGrid.grid = BeatGrid(bpm: 124, firstBeatSeconds: 0.2, confidence: 0.4)
        XCTAssertFalse(PreScanPolicy.isLearnedInFull(waveformCoverage: 1, analysis: weakGrid))
        XCTAssertFalse(PreScanPolicy.isLearnedInFull(waveformCoverage: 1, analysis: nil))
    }

    func testCoverageCountsHeardColumns() {
        let loud = WaveformColumn(lowPeak: 200, lowRMS: 150, midPeak: 100, midRMS: 80, highPeak: 60, highRMS: 40, peak: 210, rms: 160)
        let columns = (0..<1500).map { $0 < 600 ? loud : WaveformColumn.silent }
        let waveform = WaveformData(duration: 10, columns: columns)
        XCTAssertEqual(PreScanPolicy.coverage(of: waveform, duration: 10), 0.4, accuracy: 0.001)
        XCTAssertEqual(PreScanPolicy.coverage(of: waveform, duration: 20), 0.2, accuracy: 0.001)
        XCTAssertEqual(PreScanPolicy.coverage(of: nil, duration: 10), 0)
    }
}

// MARK: - Effective rate

final class PreScanRateCheckTests: XCTestCase {
    private func check(rate: Double, seconds: Double, start: Double = 0) -> PreScanRateCheck {
        var c = PreScanRateCheck(requested: 2)
        var wall = 100.0
        var song = start
        while wall <= 100 + seconds + 1e-9 {
            c.add(wall: wall, song: song)
            wall += 0.12
            song += 0.12 * rate
        }
        return c
    }

    func testTwiceAsFastAsWallTimeIsHonoured() {
        XCTAssertEqual(check(rate: 2, seconds: 3.5).verdict, .honoured)
        XCTAssertEqual(check(rate: 2, seconds: 3.5).measuredRate ?? 0, 2, accuracy: 0.01)
    }

    func testAPageThatIgnoresTheRateIsCaught() {
        guard case .notHonoured(let measured) = check(rate: 1, seconds: 3.5).verdict else { return XCTFail() }
        XCTAssertEqual(measured, 1, accuracy: 0.02)
    }

    func testSomethingInBetweenIsUnclearAndTooShortIsStillMeasuring() {
        guard case .unclear = check(rate: 1.5, seconds: 3.5).verdict else { return XCTFail() }
        XCTAssertEqual(check(rate: 2, seconds: 2).verdict, .measuring)
    }

    func testASeekRestartsTheMeasurement() {
        var c = check(rate: 2, seconds: 3.5, start: 7)
        XCTAssertEqual(c.verdict, .honoured)
        c.add(wall: 104, song: 0.1)   // the seek to the start landed
        XCTAssertEqual(c.verdict, .measuring)
    }
}

// MARK: - Session

final class PreScanSessionTests: XCTestCase {
    /// A session started at wall time 0 for a 200 s song cued at 7 s, the deck at 1.02x.
    private func started(budget: Double? = nil) -> (PreScanSession, [PreScanCommand]) {
        var s = PreScanSession(trackID: "yt-song", duration: 200, restoreTime: 7, baseRate: 1.02)
        let commands = s.start(now: 0, budgetSeconds: budget)
        return (s, commands)
    }

    /// Reports every 0.12 s from `from` to `to` (wall) with song time advancing at `rate` from `song`.
    @discardableResult
    private func play(_ s: inout PreScanSession, from: Double, to: Double, song: Double, rate: Double,
                      reportedRate: Double = 2) -> [PreScanCommand] {
        var all: [PreScanCommand] = []
        var wall = from
        while wall <= to + 1e-9 {
            all += s.report(now: wall, songTime: song + (wall - from) * rate, isPlaying: true, reportedRate: reportedRate, duration: 200)
            all += s.tick(now: wall)
            wall += 0.12
        }
        return all
    }

    /// Verifies the rate and lands the rewind: the session is then learning from song 0 at wall `t`.
    private func scanning() -> (PreScanSession, Double) {
        var (s, _) = started()
        play(&s, from: 0.2, to: 3.6, song: 7, rate: 2)          // still at the cue, then the seek to 0 lands
        XCTAssertEqual(s.phase, .rewinding)
        _ = s.report(now: 3.8, songTime: 0.1, isPlaying: true, reportedRate: 2, duration: 200)
        XCTAssertEqual(s.phase, .scanning)
        return (s, 3.8)
    }

    func testStartGatesFirstThenPinsThePitchAndPlaysFromTheStartAtTwiceTheSpeed() {
        let (s, commands) = started()
        XCTAssertEqual(commands, [.gate(true), .pinPitch, .setRate(2), .seek(0), .play])
        XCTAssertEqual(s.phase, .verifying)
        XCTAssertNil(s.learningClock(now: 0.5), "nothing is learned before the rate is verified")
    }

    func testAVerifiedRateRestartsTheLearnersAtThatScaleAndRewinds() {
        var (s, _) = started()
        let commands = play(&s, from: 0.2, to: 3.6, song: 0, rate: 2)
        XCTAssertEqual(commands, [.setTimeScale(2), .seek(0)])
        XCTAssertEqual(s.effectiveRate, 2)
    }

    func testARateThePageIgnoresFallsBackToOneTimesFromTheStart() {
        var (s, _) = started()
        let commands = play(&s, from: 0.2, to: 3.6, song: 0, rate: 1, reportedRate: 2)
        XCTAssertEqual(commands, [.setRate(1), .setTimeScale(1), .seek(0)])
        XCTAssertEqual(s.effectiveRate, 1)
        _ = s.report(now: 3.8, songTime: 0.2, isPlaying: true, reportedRate: 1, duration: 200)
        XCTAssertEqual(s.phase, .scanning)
        XCTAssertEqual(s.learningClock(now: 3.9)?.rate, 1)
    }

    #if os(Windows)
    func testTheLearningClockIsSongTimeFromTheReportsNotWallTime() async throws {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 10, song: 0.1 + 0.24, rate: 2)
        // At wall t + 10 the song is at ~20 s (2x).
        let clock = try XCTUnwrap(s.learningClock(now: t + 10.05))
        XCTAssertEqual(clock.songTime, 0.34 + (10 - 0.12) * 2 + 0.05 * 2, accuracy: 0.13)
        XCTAssertEqual(clock.rate, 2)
        XCTAssertEqual(clock.timeScale, 2)
        XCTAssertEqual(s.progress, 20.0 / 200, accuracy: 0.01)
        XCTAssertNil(s.learningClock(now: t + 12), "a report older than 1.5 s is not extrapolated")
    }
    #else
    func testTheLearningClockIsSongTimeFromTheReportsNotWallTime() throws {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 10, song: 0.1 + 0.24, rate: 2)
        // At wall t + 10 the song is at ~20 s (2x).
        let clock = try XCTUnwrap(s.learningClock(now: t + 10.05))
        XCTAssertEqual(clock.songTime, 0.34 + (10 - 0.12) * 2 + 0.05 * 2, accuracy: 0.13)
        XCTAssertEqual(clock.rate, 2)
        XCTAssertEqual(clock.timeScale, 2)
        XCTAssertEqual(s.progress, 20.0 / 200, accuracy: 0.01)
        XCTAssertNil(s.learningClock(now: t + 12), "a report older than 1.5 s is not extrapolated")
    }
    #endif

    /// The commands that lift the gate on a paused helper (and then start it when the deck is to play).
    private let lift: [PreScanCommand] = [.discardTapBacklog, .gate(false)]

    func testFinishSavesThenSeeksBackToTheCueAtTheDecksRateAndLiftsTheGateOnlyWhenSettled() {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 98, song: 0.34, rate: 2)
        XCTAssertEqual(s.phase, .scanning)
        let end = s.report(now: t + 99.7, songTime: 199.3, isPlaying: true, reportedRate: 2, duration: 200)
        XCTAssertEqual(end, [.persist, .pause, .setRate(1.02), .restorePitch, .seek(7), .setTimeScale(1), .requestReport])
        XCTAssertEqual(s.phase, .restoring)
        XCTAssertTrue(s.isActive, "the gate is still on")

        // Still playing at 2x: not settled. Paused but elsewhere: not settled. Back at the cue but still at 2x: not settled.
        XCTAssertEqual(s.report(now: t + 99.9, songTime: 199.5, isPlaying: true, reportedRate: 2, duration: 200), [])
        XCTAssertEqual(s.report(now: t + 100.0, songTime: 199.5, isPlaying: false, reportedRate: 2, duration: 200), [])
        XCTAssertEqual(s.report(now: t + 100.1, songTime: 7, isPlaying: false, reportedRate: 2, duration: 200), [])
        XCTAssertEqual(s.tick(now: t + 100.4), [])
        // Paused at the cue at the deck's own rate: the gate lifts on that report, the tap backlog dropped first.
        XCTAssertEqual(s.report(now: t + 100.5, songTime: 7.0, isPlaying: false, reportedRate: 1.02, duration: 200), lift)
        XCTAssertEqual(s.phase, .ended(.finished))
        XCTAssertFalse(s.isActive)
        XCTAssertEqual(s.tick(now: t + 100.7), [])
    }

    func testAReportAlreadyOnItsWayCannotLiftTheGateAtOnce() {
        var (s, t) = scanning()
        _ = s.abort(.crossfader, now: t + 1)
        // A report that left the helper before it handled the restore, reading paused at the cue: too soon to trust.
        XCTAssertEqual(s.report(now: t + 1.01, songTime: 7, isPlaying: false, reportedRate: 1.02, duration: 200), [])
        XCTAssertTrue(s.isActive)
        XCTAssertEqual(s.tick(now: t + 1.13), lift, "the helper's own report after the pause is the one that counts")
    }

    func testAbortWithNoActionGoesBackToTheCuePaused() {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 5, song: 0.34, rate: 2)
        let commands = s.abort(.crossfader, now: t + 5.1)
        XCTAssertEqual(commands, [.persist, .pause, .setRate(1.02), .restorePitch, .seek(7), .setTimeScale(1), .requestReport],
                       "a partial scan keeps what it learned")
        XCTAssertEqual(s.target, PreScanRestoreTarget(time: 7, playing: false, rate: 1.02))
        XCTAssertEqual(s.report(now: t + 5.3, songTime: 7, isPlaying: false, reportedRate: 1.02, duration: 200), lift)
        XCTAssertEqual(s.phase, .ended(.aborted(.crossfader)))
    }

    func testPlayDuringAScanGoesBackToTheCuePausedFirstThenPlaysOnceTheGateIsOff() {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 20, song: 0.34, rate: 2)
        let commands = s.abort(.play, now: t + 20.1, playing: true)
        XCTAssertEqual(commands, [.persist, .pause, .setRate(1.02), .restorePitch, .seek(7), .setTimeScale(1), .requestReport],
                       "paused at the cue first: nothing plays while the gate is on")
        // A stale report from the scan position (song ~40 s, playing) never lifts the gate.
        XCTAssertEqual(s.report(now: t + 20.2, songTime: 40.3, isPlaying: true, reportedRate: 1.02, duration: 200), [])
        XCTAssertEqual(s.tick(now: t + 20.5), [])
        // Paused at the cue at the deck's rate: the gate lifts, and only then is the helper sent play (the first note
        // of the cue is heard, nothing is cut by the gate).
        XCTAssertEqual(s.report(now: t + 20.6, songTime: 7, isPlaying: false, reportedRate: 1.02, duration: 200), lift + [.play])
        XCTAssertEqual(s.phase, .ended(.aborted(.play)))
    }

    func testASeekStopsTheScanAndSettlesWhereTheUserSought() {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 3, song: 0.34, rate: 2)
        let commands = s.abort(.seek, now: t + 3.1, time: 42)
        XCTAssertTrue(commands.contains(.setTimeScale(1)))
        XCTAssertTrue(commands.contains(.seek(42)))
        XCTAssertFalse(commands.contains(.seek(7)))
        // A second seek while restoring moves the target and is sent again; play keeps it playing.
        XCTAssertEqual(s.abort(.seek, now: t + 3.2, time: 50), [.seek(50), .requestReport])
        XCTAssertEqual(s.abort(.play, now: t + 3.3, playing: true), [])
        XCTAssertEqual(s.target, PreScanRestoreTarget(time: 50, playing: true, rate: 1.02))
        _ = s.report(now: t + 3.5, songTime: 50.05, isPlaying: false, reportedRate: 1.02, duration: 200)
        XCTAssertEqual(s.phase, .ended(.aborted(.seek)))
    }

    func testATempoChangeStopsTheScanAndSettlesAtTheNewRate() {
        var (s, t) = scanning()
        _ = s.abort(.tempo, now: t + 1, rate: 1.1)
        XCTAssertEqual(s.report(now: t + 1.2, songTime: 7, isPlaying: false, reportedRate: 1.02, duration: 200), [],
                       "not at the new rate yet")
        XCTAssertEqual(s.tick(now: t + 1.5), [])
        XCTAssertEqual(s.report(now: t + 1.6, songTime: 7, isPlaying: false, reportedRate: 1.1, duration: 200), lift)
        // While restoring, a further tempo change is sent on.
        var (r, u) = scanning()
        _ = r.abort(.crossfader, now: u + 1)
        XCTAssertEqual(r.abort(.tempo, now: u + 1.1, rate: 0.95), [.setRate(0.95), .requestReport])
    }

    func testALoadStopsTheScanWithoutSeekingAndSettlesOnTheNewSong() {
        var (s, t) = scanning()
        let commands = s.abort(.load, now: t + 1, rate: 1, load: true)
        XCTAssertEqual(commands, [.persist, .pause, .setRate(1), .restorePitch, .setTimeScale(1), .requestReport])
        XCTAssertEqual(s.tick(now: t + 1.5), [])
        XCTAssertEqual(s.report(now: t + 1.6, songTime: 0, isPlaying: false, reportedRate: 1, duration: 180, trackMatches: false),
                       lift)
    }

    func testAnAdOrAStallHoldsWithTheGateOnAndLearnsNothingUntilTheSongIsBack() {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 5, song: 0.34, rate: 2)
        let at = s.learnedUpTo
        // Song time stands still (the helper reports the song's time during a YouTube ad).
        var wall = t + 5.12
        while wall < t + 8 {
            XCTAssertEqual(s.report(now: wall, songTime: at, isPlaying: true, reportedRate: 2, duration: 200), [])
            _ = s.tick(now: wall)
            wall += 0.12
        }
        XCTAssertEqual(s.phase, .holding)
        XCTAssertNil(s.learningClock(now: wall))
        XCTAssertTrue(s.isActive, "the gate stays on")
        // The song moves again: learning resumes.
        _ = s.report(now: wall, songTime: at + 0.24, isPlaying: true, reportedRate: 2, duration: 200)
        XCTAssertEqual(s.phase, .scanning)

        // A page that jumps back on its own (an ad from 0:00 on another service) holds until the song is back.
        let song = s.learnedUpTo
        _ = s.report(now: wall + 0.12, songTime: 0.5, isPlaying: true, reportedRate: 2, duration: 200)
        XCTAssertEqual(s.phase, .holding)
        _ = s.report(now: wall + 0.24, songTime: 3, isPlaying: true, reportedRate: 2, duration: 200)
        XCTAssertEqual(s.phase, .holding, "still the ad")
        _ = s.report(now: wall + 0.36, songTime: song + 0.1, isPlaying: true, reportedRate: 2, duration: 200)
        _ = s.report(now: wall + 0.48, songTime: song + 0.34, isPlaying: true, reportedRate: 2, duration: 200)
        XCTAssertEqual(s.phase, .scanning)
    }

    func testAHoldThatNeverEndsGivesUpAndRestores() {
        var (s, t) = scanning()
        _ = s.report(now: t + 0.5, songTime: 1, isPlaying: false, reportedRate: 2, duration: 200)
        XCTAssertEqual(s.phase, .holding)
        XCTAssertEqual(s.tick(now: t + 2.6), [.play], "the page paused itself: ask once to play")
        let commands = s.tick(now: t + 13)
        XCTAssertTrue(commands.contains(.seek(7)))
        XCTAssertEqual(s.phase, .restoring)
        XCTAssertEqual(s.target?.time, 7)
    }

    func testTheBudgetStopsTheScanBeforeTheMix() {
        var (s, _) = started(budget: 30)
        play(&s, from: 0.2, to: 3.6, song: 0, rate: 2)
        _ = s.report(now: 3.8, songTime: 0.1, isPlaying: true, reportedRate: 2, duration: 200)
        play(&s, from: 3.92, to: 29.9, song: 0.34, rate: 2)
        XCTAssertEqual(s.phase, .scanning)
        let commands = s.tick(now: 30.05)
        XCTAssertEqual(commands.first, .persist)
        XCTAssertTrue(commands.contains(.seek(7)))
        XCTAssertEqual(s.phase, .restoring)
        // A fresh, shorter budget (the AI DJ's plan moved) applies at once.
        var (other, _) = started(budget: 300)
        XCTAssertTrue(other.tick(now: 1, budgetSeconds: -1).contains(.seek(7)))
    }

    func testAnUnclearRateGivesUp() {
        var (s, _) = started()
        play(&s, from: 0.2, to: 12.5, song: 0, rate: 1.5, reportedRate: 1.5)
        XCTAssertEqual(s.phase, .restoring)
        XCTAssertEqual(s.target?.time, 7)
    }

    func testAPausedPageLiftsTheGateEvenIfItsSeekIsImpreciseAfterTheHardCap() {
        var (s, t) = scanning()
        _ = s.abort(.crossfader, now: t + 1)
        XCTAssertEqual(s.report(now: t + 1.2, songTime: 9.5, isPlaying: false, reportedRate: 1.02, duration: 200), [])
        XCTAssertEqual(s.tick(now: t + 5), [])
        let retry = s.tick(now: t + 7.1)
        XCTAssertEqual(retry, [.pause, .setRate(1.02), .seek(7), .requestReport],
                       "the restore is sent again, and the helper asked to report even if nothing changed")
        XCTAssertEqual(s.tick(now: t + 8.9), [], "no fresh report since the cap: still gated")
        XCTAssertEqual(s.report(now: t + 9.1, songTime: 9.5, isPlaying: false, reportedRate: 1.03, duration: 200), lift,
                       "a paused page is silent: after 8 s any paused report lifts the gate")
    }

    func testAPlayingPageNeverLiftsTheGateEvenAfterTheCap() {
        var (s, t) = scanning()
        _ = s.abort(.crossfader, now: t + 1)
        for k in 0..<100 {
            let wall = t + 1.2 + Double(k) * 0.2
            XCTAssertEqual(s.report(now: wall, songTime: 9.5 + Double(k) * 0.2, isPlaying: true, reportedRate: 1.02,
                                    duration: 200).contains(.gate(false)), false)
            _ = s.tick(now: wall)
        }
        XCTAssertTrue(s.isActive, "the helper must never be heard playing scan audio")
    }

    func testAnotherSongReportedWhileRestoringSettlesWithAPause() {
        var (s, t) = scanning()
        _ = s.abort(.play, now: t + 1, playing: true)
        // YouTube's autoplay moved on to another song: nothing of ours is left to put back. It is paused first and
        // the gate lifts only once a report says it is paused, so the other song is never heard.
        // The restore already sent a pause; while the other song still reports playing the gate stays on.
        XCTAssertEqual(s.report(now: t + 1.2, songTime: 2, isPlaying: true, reportedRate: 1, duration: 180, trackMatches: false),
                       [], "gate kept on while it still plays")
        XCTAssertTrue(s.isActive)
        XCTAssertEqual(s.report(now: t + 1.5, songTime: 2.3, isPlaying: true, reportedRate: 1, duration: 180, trackMatches: false),
                       [.pause, .requestReport], "the pause is sent again")
        XCTAssertTrue(s.isActive)
        XCTAssertEqual(s.report(now: t + 1.7, songTime: 2.4, isPlaying: false, reportedRate: 1, duration: 180, trackMatches: false),
                       lift, "lifted once paused, and not started")
        XCTAssertFalse(s.isActive)
    }

    func testPlayPressedDuringALoadRestoreStartsTheNewSong() {
        var (s, t) = scanning()
        _ = s.abort(.load, now: t + 1, load: true)
        _ = s.abort(.play, now: t + 1.1, playing: true)   // the user pressed Play while the load replaces the song
        XCTAssertEqual(s.report(now: t + 1.4, songTime: 0, isPlaying: false, reportedRate: 1, duration: 240, trackMatches: false),
                       lift + [.play], "the user's Play is not lost")
    }

    func testPlayAloneDoesNotRestartTheRestoreClock() {
        var (s, t) = scanning()
        _ = s.abort(.tapLost, now: t + 1)
        // The page paused but landed off the cue, so the restore keeps waiting (and retries).
        XCTAssertEqual(s.report(now: t + 1.3, songTime: 9.5, isPlaying: false, reportedRate: 1, duration: 200), [])
        // A Play only changes `playing`: it must not restart the clock the 8 s hard cap counts from.
        _ = s.abort(.play, now: t + 5, playing: true)
        let commands = s.tick(now: t + 1 + PreScanSession.restoreHardCapSeconds + 0.1)
        XCTAssertTrue(commands.contains(.gate(false)), "the cap still lifts on time: \(commands)")
        XCTAssertTrue(commands.contains(.play), "and the user's Play is sent")
    }

    func testEndingAtOnceGoesBackToOneTimesAndLiftsTheGate() {
        var (s, _) = scanning()   // learning at 2x
        XCTAssertEqual(s.endImmediately(.helperRestarted), [.setTimeScale(1), .discardTapBacklog, .gate(false)],
                       "the next song on the deck must not be analysed at the scan's time scale")
        XCTAssertEqual(s.phase, .ended(.aborted(.helperRestarted)))
        XCTAssertEqual(s.endImmediately(.helperRestarted), [])
        XCTAssertEqual(s.abort(.play, now: 9), [])
        // Before the rate was verified (scale still 1) and while restoring (already put back to 1): no reset.
        var (fresh, _) = started()
        XCTAssertEqual(fresh.endImmediately(.load), [.discardTapBacklog, .gate(false)])
        var (r, t) = scanning()
        _ = r.abort(.crossfader, now: t + 1)
        XCTAssertEqual(r.endImmediately(.helperRestarted), [.discardTapBacklog, .gate(false)])
    }

    func testAnAIDJRecueMovesWhereTheScanGoesBackWithoutStoppingIt() {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 5, song: 0.34, rate: 2)
        XCTAssertEqual(s.retarget(time: 31.5, now: t + 5.1), [], "nothing is sent while the scan plays")
        XCTAssertEqual(s.phase, .scanning, "the scan carries on")
        XCTAssertEqual(s.restoreTime, 31.5)
        let end = s.abort(.budget, now: t + 6)
        XCTAssertTrue(end.contains(.seek(31.5)))
        XCTAssertFalse(end.contains(.seek(7)))
        // While restoring, a re-cue sends the helper there and needs a report from after it.
        XCTAssertEqual(s.retarget(time: 29, now: t + 6.1), [.seek(29), .requestReport])
        XCTAssertEqual(s.report(now: t + 6.15, songTime: 31.5, isPlaying: false, reportedRate: 1.02, duration: 200), [])
        XCTAssertEqual(s.report(now: t + 6.4, songTime: 29, isPlaying: false, reportedRate: 1.02, duration: 200), lift)
        XCTAssertEqual(s.retarget(time: 12, now: t + 7), [], "ended: nothing to do")
    }

    func testResumingAfterAnAdRestartsTheBeatTrackerAndKeyAnalyserButAShortHiccupDoesNot() {
        var (s, t) = scanning()
        play(&s, from: t + 0.12, to: t + 5, song: 0.34, rate: 2)
        let at = s.learnedUpTo
        // A short buffering hiccup (1.5 s): learning resumes with what was heard.
        var wall = t + 5.12
        while wall < t + 6.8 {
            _ = s.report(now: wall, songTime: at, isPlaying: true, reportedRate: 2, duration: 200)
            _ = s.tick(now: wall)
            wall += 0.12
        }
        XCTAssertEqual(s.phase, .holding)
        XCTAssertEqual(s.report(now: wall, songTime: at + 0.24, isPlaying: true, reportedRate: 2, duration: 200), [])
        XCTAssertEqual(s.phase, .scanning)
        // An ad (song time stands still for 6 s): the analysers start over when the song is back.
        let at2 = at + 0.24
        wall += 0.12
        let adStart = wall
        while wall < adStart + 6 {
            _ = s.report(now: wall, songTime: at2, isPlaying: true, reportedRate: 2, duration: 200)
            _ = s.tick(now: wall)
            wall += 0.12
        }
        XCTAssertEqual(s.phase, .holding)
        XCTAssertEqual(s.report(now: wall, songTime: at2 + 0.24, isPlaying: true, reportedRate: 2, duration: 200),
                       [.restartAnalysers])
        // An ad from 0:00 (the song jumped back by itself): also a restart, however short.
        let song = s.learnedUpTo
        _ = s.report(now: wall + 0.12, songTime: song + 0.2, isPlaying: true, reportedRate: 2, duration: 200)
        _ = s.report(now: wall + 0.24, songTime: 0.5, isPlaying: true, reportedRate: 2, duration: 200)
        XCTAssertEqual(s.phase, .holding)
        XCTAssertEqual(s.report(now: wall + 0.36, songTime: 2.5, isPlaying: true, reportedRate: 2, duration: 200), [],
                       "still the ad")
        XCTAssertEqual(s.report(now: wall + 0.48, songTime: song + 0.3, isPlaying: true, reportedRate: 2, duration: 200),
                       [.restartAnalysers])
        XCTAssertEqual(s.phase, .scanning)
    }
}

// MARK: - Re-tapping a deck the scan owns

final class PreScanRetapTests: XCTestCase {
    func testNoScanOrAnEndedScanRetapsAtOnce() {
        XCTAssertEqual(PreScanPolicy.retapDecision(phase: nil, helperPaused: false, waitedSeconds: 0), .proceed)
        XCTAssertEqual(PreScanPolicy.retapDecision(phase: .ended(.finished), helperPaused: false, waitedSeconds: 0), .proceed)
    }

    func testARunningScanIsStoppedFirst() {
        for phase in [PreScanPhase.verifying, .rewinding, .scanning, .holding] {
            XCTAssertEqual(PreScanPolicy.retapDecision(phase: phase, helperPaused: false, waitedSeconds: 0), .stopScan)
            XCTAssertEqual(PreScanPolicy.retapDecision(phase: phase, helperPaused: true, waitedSeconds: 30), .stopScan,
                           "never re-tapped while the helper plays the song at 2x")
        }
    }

    func testWhileRestoringItWaitsForTheHelperToBePaused() {
        XCTAssertEqual(PreScanPolicy.retapDecision(phase: .restoring, helperPaused: false, waitedSeconds: 0.5), .wait)
        XCTAssertEqual(PreScanPolicy.retapDecision(phase: .restoring, helperPaused: true, waitedSeconds: 0.5), .proceed)
        XCTAssertEqual(PreScanPolicy.retapDecision(phase: .restoring, helperPaused: false,
                                                   waitedSeconds: PreScanPolicy.retapMaximumWaitSeconds), .proceed,
                       "a tap is not left off for ever")
    }

    func testTheSessionReportsAPausedHelperOnlyFromAFreshReport() {
        var s = PreScanSession(trackID: "yt-song", duration: 200, restoreTime: 7, baseRate: 1)
        _ = s.start(now: 0)
        _ = s.report(now: 0.2, songTime: 0, isPlaying: false, reportedRate: 2, duration: 200)
        XCTAssertFalse(s.restoreReportedPaused, "not restoring")
        _ = s.abort(.tapLost, now: 0.5)
        XCTAssertFalse(s.restoreReportedPaused, "the paused report came before the restore")
        _ = s.report(now: 0.55, songTime: 3, isPlaying: true, reportedRate: 1, duration: 200)
        XCTAssertFalse(s.restoreReportedPaused)
        _ = s.report(now: 0.6, songTime: 3, isPlaying: false, reportedRate: 1, duration: 200)
        XCTAssertTrue(s.restoreReportedPaused)
    }
}

// MARK: - Song-time mapping at 2x

final class PreScanTimeMappingTests: XCTestCase {
    private let rate = 48_000.0

    func testAtTimeScaleTwoTheCaptureCutsAColumnPerSongColumn() {
        let capture = LiveWaveformCapture(sampleRate: rate, ringSeconds: 20, autoStart: false)
        capture.setTimeScale(2)
        capture.flush()   // the worker applies the scale with the reset
        // 5 s of tap audio is 10 s of song: 1500 song columns. A click at tap time 2.0 s is song time 4.0 s.
        var audio = [Float](repeating: 0.001, count: Int(5 * rate))
        let click = Int(2.0 * rate)
        for i in click..<(click + 96) { audio[i] = 0.9 }
        audio.withUnsafeBufferPointer { p in
            var position = 0
            while position < audio.count {
                let n = min(480, audio.count - position)
                capture.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: n)
                position += n
            }
        }
        capture.flush()
        let columns = capture.drain()
        XCTAssertEqual(columns.count, 1500, accuracy: 1)
        let loudest = columns.indices.max { columns[$0].peak < columns[$1].peak } ?? -1
        XCTAssertEqual(Double(loudest) / WaveformData.columnsPerSecond, 4.0, accuracy: 1.0 / 150 + 1e-9)
    }

    func testDrainedBatchesLandAtTheirSongTimeWhenTheScanClockRunsAtTwiceWallTime() {
        // The view model's path: every telemetry frame (1/60 s) the capture hands over 300/60 = 5 song columns,
        // the scan clock has moved 2/60 song seconds, and the cursor gets rate = song rate / time scale = 1.
        var cursor = StreamLearningRules.ColumnCursor()
        var playhead = 30.0
        var placed: [StreamLearningRules.Placement] = []
        var previous: Double?
        var wall = 0.0
        for _ in 0..<600 {   // 10 s of wall time, 20 s of song
            wall += 1.0 / 60
            playhead += 2.0 / 60
            if let p = cursor.place(pending: 5, secondsSinceLastDrain: previous.map { wall - $0 }, playhead: playhead, rate: 2.0 / 2.0) {
                placed.append(p)
            }
            previous = wall
        }
        XCTAssertGreaterThan(placed.count, 590, "batches are not dropped")
        // Consecutive batches meet exactly, and the last one ends at the playhead's song column.
        for (a, b) in zip(placed, placed.dropFirst()) {
            XCTAssertEqual(a.startSeconds * 150 + Double(a.spanColumns), b.startSeconds * 150, accuracy: 0.001)
        }
        let last = placed[placed.count - 1]
        XCTAssertEqual(last.startSeconds + Double(last.spanColumns) / 150, playhead, accuracy: 0.14)
    }

    #if os(Windows)
    func testTheBeatTrackerReadsTheSongTempoAtTwiceTheSpeed() async throws {
        // A 128 BPM song played at 2x is a 256 BPM pulse on the tap. At scale 2 the tracker searches the song's
        // tempo range and publishes the playing tempo (256), which AnalysisService divides by the deck rate (2).
        func estimate(scale: Double) -> LiveBeatEstimate? {
            let tracker = LiveBeatTracker(startTimer: false)
            tracker.setTimeScale(scale)
            let signal = Self.kicks(bpm: 256, seconds: 12, rate: rate)
            var result: LiveBeatEstimate?
            signal.withUnsafeBufferPointer { p in
                var position = 0
                while position < signal.count {
                    let n = min(512, signal.count - position)
                    tracker.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: n)
                    position += n
                    if position % Int(0.25 * rate) < 512 { result = tracker.analyzeNow() ?? result }
                }
            }
            return tracker.analyzeNow() ?? result
        }
        let scanned = try XCTUnwrap(estimate(scale: 2))
        XCTAssertEqual(scanned.bpm / 2, 128, accuracy: 1, "song tempo \(scanned.bpm / 2)")
        // At scale 1 the same audio folds into the live range as 128, which divided by the rate would be 64 BPM.
        let unscaled = try XCTUnwrap(estimate(scale: 1))
        XCTAssertEqual(unscaled.bpm, 128, accuracy: 1)
    }
    #else
    func testTheBeatTrackerReadsTheSongTempoAtTwiceTheSpeed() throws {
        // A 128 BPM song played at 2x is a 256 BPM pulse on the tap. At scale 2 the tracker searches the song's
        // tempo range and publishes the playing tempo (256), which AnalysisService divides by the deck rate (2).
        func estimate(scale: Double) -> LiveBeatEstimate? {
            let tracker = LiveBeatTracker(startTimer: false)
            tracker.setTimeScale(scale)
            let signal = Self.kicks(bpm: 256, seconds: 12, rate: rate)
            var result: LiveBeatEstimate?
            signal.withUnsafeBufferPointer { p in
                var position = 0
                while position < signal.count {
                    let n = min(512, signal.count - position)
                    tracker.process(left: p.baseAddress! + position, right: p.baseAddress! + position, frameCount: n)
                    position += n
                    if position % Int(0.25 * rate) < 512 { result = tracker.analyzeNow() ?? result }
                }
            }
            return tracker.analyzeNow() ?? result
        }
        let scanned = try XCTUnwrap(estimate(scale: 2))
        XCTAssertEqual(scanned.bpm / 2, 128, accuracy: 1, "song tempo \(scanned.bpm / 2)")
        // At scale 1 the same audio folds into the live range as 128, which divided by the rate would be 64 BPM.
        let unscaled = try XCTUnwrap(estimate(scale: 1))
        XCTAssertEqual(unscaled.bpm, 128, accuracy: 1)
    }
    #endif

    /// Kick drum pulses at `bpm`.
    static func kicks(bpm: Double, seconds: Double, rate: Double) -> [Float] {
        let frames = Int(seconds * rate)
        var out = [Float](repeating: 0, count: frames)
        let beat = 60 / bpm * rate
        var k = 0
        while true {
            let start = Int((0.11 * rate + Double(k) * beat).rounded())
            if start >= frames { break }
            for j in 0..<min(Int(0.09 * rate), frames - start) {
                let t = Double(j) / rate
                let phase = 2 * Double.pi * (50 * t + 120 * 0.02 * (1 - exp(-t / 0.02)))
                out[start + j] += Float(0.8 * exp(-t / 0.04) * sin(phase))
            }
            k += 1
        }
        return out
    }
}

// MARK: - Engine gate

final class PreScanGateTests: XCTestCase {
    private func tone(_ frames: Int, amplitude: Float = 0.5) -> [Float] {
        (0..<frames).map { amplitude * sinf(2 * .pi * 440 * Float($0) / 48_000) }
    }

    private func loudest(_ x: [Float]) -> Float { x.map(abs).max() ?? 0 }

    func testTheGateSilencesTheDeckOnMasterAndCueWhateverTheMixerSaysAndLiftsCleanly() {
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        engine.setDeckMode(.b, isLocal: false)
        // Everything says "hear deck A": fader up, crossfader fully on A, headphone cue on A only, echo on.
        var params = DeckChannelParams()
        params.channelFader = 1
        params.cueEnabled = true
        params.fxEnabled = true
        params.fxWet = 0.6
        engine.updateDeckParams(.a, params)
        var master = MasterMixerParams()
        master.crossfader = -1
        master.cueMasterMix = 0
        master.cueVolume = 1
        engine.updateMasterParams(master)

        // Ungated: deck A is heard (control).
        engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
        let before = engine.renderOfflineForTesting(frames: 9600)
        XCTAssertGreaterThan(loudest(Array(before.left.suffix(4800))), 0.05)

        // Gated: exactly zero on master and cue, while the learners still hear the deck.
        engine.setPreScanGate(.a, silenced: true)
        XCTAssertTrue(engine.isPreScanGated(.a))
        let heardBefore = engine.liveFrameCounter(for: .a)
        for _ in 0..<5 {
            engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
            let out = engine.renderOfflineForTesting(frames: 9600)
            XCTAssertTrue(out.left.allSatisfy { $0 == 0 }, "master left must be exactly zero")
            XCTAssertTrue(out.right.allSatisfy { $0 == 0 }, "master right must be exactly zero")
            let cue = engine.lastCueChunkForTesting(frames: 512)
            XCTAssertTrue(cue.left.allSatisfy { $0 == 0 } && cue.right.allSatisfy { $0 == 0 }, "cue must be exactly zero")
        }
        XCTAssertGreaterThan(engine.liveFrameCounter(for: .a), heardBefore, "the learners keep hearing the gated deck")

        // Lifted: the deck comes back.
        engine.setPreScanGate(.a, silenced: false)
        engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
        let after = engine.renderOfflineForTesting(frames: 9600)
        XCTAssertGreaterThan(loudest(Array(after.left.suffix(4800))), 0.05)
        XCTAssertGreaterThan(loudest(engine.lastCueChunkForTesting(frames: 512).left), 0.01)
    }

    private func engineHearingDeckA() -> DualDeckAudioEngine {
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        engine.setDeckMode(.b, isLocal: false)
        var params = DeckChannelParams()
        params.channelFader = 1
        engine.updateDeckParams(.a, params)
        var master = MasterMixerParams()
        master.crossfader = -1
        engine.updateMasterParams(master)
        return engine
    }

    func testTheGateReleaseRampsOverAboutFiveMilliseconds() {
        let engine = engineHearingDeckA()
        engine.setPreScanGate(.a, silenced: true)
        engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
        _ = engine.renderOfflineForTesting(frames: 4800)
        engine.setPreScanGate(.a, silenced: false)
        engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
        let out = engine.renderOfflineForTesting(frames: 1440).left
        let steady = loudest(Array(out[480..<1440]))
        XCTAssertGreaterThan(steady, 0.1)
        XCTAssertLessThan(loudest(Array(out[0..<24])), steady * 0.12, "no jump from 0 to the fader value")
        XCTAssertLessThan(loudest(Array(out[0..<110])), steady * 0.6, "still rising over the first 2 ms")
        XCTAssertEqual(loudest(Array(out[250..<480])), steady, accuracy: steady * 0.05, "fully open after ~5 ms")
    }

    func testDiscardingTheBacklogDropsTheScanAudioStillQueued() {
        let engine = engineHearingDeckA()
        engine.setPreScanGate(.a, silenced: true)
        engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
        _ = engine.renderOfflineForTesting(frames: 480)
        // The scan's audio is still queued when the gate lifts on a paused helper: it is dropped, nothing leaks.
        engine.discardTapBacklog(.a)
        engine.setPreScanGate(.a, silenced: false)
        XCTAssertTrue(engine.renderOfflineForTesting(frames: 4800).left.allSatisfy { $0 == 0 })
        // What the helper plays next is heard.
        engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
        XCTAssertGreaterThan(loudest(Array(engine.renderOfflineForTesting(frames: 9600).left.suffix(4800))), 0.05)
    }

    func testTheGateOnOneDeckLeavesTheOtherDeckAlone() {
        let engine = DualDeckAudioEngine()
        engine.setDeckMode(.a, isLocal: false)
        engine.setDeckMode(.b, isLocal: false)
        var params = DeckChannelParams()
        params.channelFader = 1
        engine.updateDeckParams(.a, params)
        engine.updateDeckParams(.b, params)
        var master = MasterMixerParams()
        master.crossfader = 0
        engine.updateMasterParams(master)
        engine.setPreScanGate(.b, silenced: true)
        // Only deck B has audio: master is silent. Then only deck A: master hears it.
        engine.pushTapAudioForTesting(.b, left: tone(9600), right: tone(9600))
        XCTAssertTrue(engine.renderOfflineForTesting(frames: 9600).left.allSatisfy { $0 == 0 })
        engine.pushTapAudioForTesting(.a, left: tone(9600), right: tone(9600))
        XCTAssertGreaterThan(loudest(Array(engine.renderOfflineForTesting(frames: 9600).left.suffix(4800))), 0.05)
    }
}

// MARK: - Settings

final class PreScanSettingsTests: XCTestCase {
    #if os(Windows)
    func testOnByDefaultAndForOldSettingsFiles() async throws {
        XCTAssertTrue(StudioSettings().scanUpcomingStreams)
        let old = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"autoPlayOnLoad": true}"#.utf8))
        XCTAssertTrue(old.scanUpcomingStreams, "a file written before the toggle existed keeps it on")
        XCTAssertTrue(old.autoPlayOnLoad)
        let empty = try JSONDecoder().decode(StudioSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(empty.scanUpcomingStreams)
    }
    #else
    func testOnByDefaultAndForOldSettingsFiles() throws {
        XCTAssertTrue(StudioSettings().scanUpcomingStreams)
        let old = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"autoPlayOnLoad": true}"#.utf8))
        XCTAssertTrue(old.scanUpcomingStreams, "a file written before the toggle existed keeps it on")
        XCTAssertTrue(old.autoPlayOnLoad)
        let empty = try JSONDecoder().decode(StudioSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(empty.scanUpcomingStreams)
    }
    #endif

    #if os(Windows)
    func testTurnedOffSurvivesARoundTrip() async throws {
        var settings = StudioSettings()
        settings.scanUpcomingStreams = false
        let data = try JSONEncoder().encode(settings)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("scanUpcomingStreams"))
        XCTAssertFalse(try JSONDecoder().decode(StudioSettings.self, from: data).scanUpcomingStreams)
    }
    #else
    func testTurnedOffSurvivesARoundTrip() throws {
        var settings = StudioSettings()
        settings.scanUpcomingStreams = false
        let data = try JSONEncoder().encode(settings)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("scanUpcomingStreams"))
        XCTAssertFalse(try JSONDecoder().decode(StudioSettings.self, from: data).scanUpcomingStreams)
    }
    #endif

    #if os(Windows)
    func testABadValueFallsBackToOn() async throws {
        let decoded = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"scanUpcomingStreams": "yes"}"#.utf8))
        XCTAssertTrue(decoded.scanUpcomingStreams)
    }
    #else
    func testABadValueFallsBackToOn() throws {
        let decoded = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"scanUpcomingStreams": "yes"}"#.utf8))
        XCTAssertTrue(decoded.scanUpcomingStreams)
    }
    #endif
}

// MARK: - Publishing the learning waveform (0.5 s cadence)

@MainActor
final class LearnedWaveformPublishCostTests: XCTestCase {
    private static func column(_ i: Int) -> WaveformColumn {
        let v = UInt8(30 + (i * 37) % 200)
        return WaveformColumn(lowPeak: v, lowRMS: v / 2 + 10, midPeak: v &+ 3, midRMS: v / 3 + 5,
                              highPeak: v / 2, highRMS: v / 4 + 1, peak: max(v, 40), rms: v / 2 + 20)
    }

    func testIncrementalPublishMatchesAFullRebuild() {
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 300, existing: nil)
        learner.record(columns: (0..<20_000).map(Self.column), startingAt: 0)
        _ = learner.current
        // Small batches here and there, published in between: the incremental mips must equal a full build.
        for (start, count) in [(10.0, 75), (100.0, 75), (133.3, 7), (0.0, 1), (299.0, 150), (55.5, 300)] {
            learner.record(columns: (0..<count).map { Self.column($0 * 7 + Int(start)) }, startingAt: start)
            let incremental = learner.current
            let full = WaveformData(duration: incremental?.duration ?? 0, bytes: incremental?.levels[0].bytes ?? [])
            XCTAssertEqual(incremental, full, "at \(start)")
        }
    }

    func testAPublishCostsWellUnderAMillisecond() {
        // A 6-minute song fully learned, then 0.5 s of new columns (75 live, 150 during a 2x scan) per publish.
        let learner = WaveformStreamLearner()
        learner.begin(trackID: "t", duration: 360, existing: nil)
        learner.record(columns: (0..<54_000).map(Self.column), startingAt: 0)
        _ = learner.current
        let batch = (0..<150).map { Self.column($0 * 11 + 5) }
        var samples: [Double] = []
        var song = 20.0
        for _ in 0..<40 {
            learner.record(columns: batch, startingAt: song)
            let t0 = CACurrentMediaTime()
            let published = learner.current
            samples.append(CACurrentMediaTime() - t0)
            XCTAssertNotNil(published)
            song += 1
        }
        samples.sort()
        let median = samples[samples.count / 2]
        // For comparison: what every publish used to cost (the whole song's mip levels rebuilt).
        let base = learner.current?.levels[0].bytes ?? []
        let f0 = CACurrentMediaTime()
        _ = WaveformData(duration: 360, bytes: base)
        print("[bench] full rebuild (the old publish): \(String(format: "%.3f", (CACurrentMediaTime() - f0) * 1000)) ms (debug build)")
        // Includes the copy-on-write of the song's arrays the published value shares (about 0.5 MB in all).
        print("[bench] learned-waveform publish: median \(String(format: "%.3f", median * 1000)) ms, "
              + "max \(String(format: "%.3f", (samples.last ?? 0) * 1000)) ms (debug build)")
        XCTAssertLessThan(median, 0.001, "a publish must cost well under 1 ms on the main thread")
    }
}
