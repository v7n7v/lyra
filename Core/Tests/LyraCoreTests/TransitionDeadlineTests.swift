import XCTest
@testable import LyraCore

// The end-of-song rule: every Autopilot / AI DJ transition finishes while at least 15 s of the outgoing song remain
// (owner: "should start switching when 15 seconds are left or early to avoid that silence").

// MARK: - The pure rule

final class TransitionDeadlineTests: XCTestCase {
    /// 120 BPM, first beat at 0: beat n is at n / 2 seconds, bars every 4 beats.
    private let grid120 = BeatGrid(bpm: 120, firstBeatSeconds: 0, beatsPerBar: 4, downbeatPhase: 0, confidence: 0.9)

    func testAPlannedStartLaterThanTheDeadlineIsPulledEarlierAndAnEarlierOneIsUntouched() {
        // 200 s song, 16 s transition: it may start at 169 s at the latest (ends at 185 = 15 s before the end).
        XCTAssertEqual(try XCTUnwrap(TransitionDeadline.deadline(duration: 200, audibleEnd: nil, length: 16)), 169, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(TransitionDeadline.latestStart(duration: 200, audibleEnd: nil, length: 16, grid: nil)),
                       169, accuracy: 1e-9, "no grid: the deadline itself")
        XCTAssertTrue(TransitionDeadline.fits(start: 150, length: 16, duration: 200, audibleEnd: nil), "an earlier mix point stays")
        XCTAssertTrue(TransitionDeadline.fits(start: 169, length: 16, duration: 200, audibleEnd: nil))
        XCTAssertFalse(TransitionDeadline.fits(start: 183, length: 16, duration: 200, audibleEnd: nil),
                       "a crossfade ending 1 s before the end (the old fallback) is too late")
    }

    #if os(Windows)
    func testTheLatestStartSnapsToTheNearestEarlierBar() async throws {
        // Deadline 171 s = beat 342 -> bar line 340 (170 s). The phrase at 320 is 22 beats back: too far.
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 202, audibleEnd: nil, length: 16, grid: grid120,
                                                                 phraseStartBeats: [0, 32, 288, 320]))
        XCTAssertEqual(start, 170, accuracy: 1e-9)
        XCTAssertTrue(grid120.isDownbeat(Int(grid120.beatIndex(at: start).rounded())))
    }
    #else
    func testTheLatestStartSnapsToTheNearestEarlierBar() throws {
        // Deadline 171 s = beat 342 -> bar line 340 (170 s). The phrase at 320 is 22 beats back: too far.
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 202, audibleEnd: nil, length: 16, grid: grid120,
                                                                 phraseStartBeats: [0, 32, 288, 320]))
        XCTAssertEqual(start, 170, accuracy: 1e-9)
        XCTAssertTrue(grid120.isDownbeat(Int(grid120.beatIndex(at: start).rounded())))
    }
    #endif

    #if os(Windows)
    func testTheLatestStartPrefersAPhraseStartWhenItIsClose() async throws {
        // Deadline 167 s = beat 334: the phrase at 320 is 14 beats back (within 16), so it wins over bar 332.
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 198, audibleEnd: nil, length: 16, grid: grid120,
                                                                 phraseStartBeats: [0, 32, 288, 320]))
        XCTAssertEqual(start, 160, accuracy: 1e-9)
    }
    #else
    func testTheLatestStartPrefersAPhraseStartWhenItIsClose() throws {
        // Deadline 167 s = beat 334: the phrase at 320 is 14 beats back (within 16), so it wins over bar 332.
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 198, audibleEnd: nil, length: 16, grid: grid120,
                                                                 phraseStartBeats: [0, 32, 288, 320]))
        XCTAssertEqual(start, 160, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testTheEntryBeatIsWhatLandsOnTheBar() async throws {
        // A slam with an 8-beat run-up (echo out): latest start beat 338 -> latest entry 346 -> bar 344 -> start 336.
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 200, audibleEnd: nil, length: 16, grid: grid120,
                                                                 entryOffsetBeats: 8))
        XCTAssertEqual(start, 168, accuracy: 1e-9)
    }
    #else
    func testTheEntryBeatIsWhatLandsOnTheBar() throws {
        // A slam with an 8-beat run-up (echo out): latest start beat 338 -> latest entry 346 -> bar 344 -> start 336.
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 200, audibleEnd: nil, length: 16, grid: grid120,
                                                                 entryOffsetBeats: 8))
        XCTAssertEqual(start, 168, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testALowConfidenceGridIsNotSnappedTo() async throws {
        var weak = grid120
        weak.confidence = 0.2
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 200.3, audibleEnd: nil, length: 16, grid: weak))
        XCTAssertEqual(start, 169.3, accuracy: 1e-9)
    }
    #else
    func testALowConfidenceGridIsNotSnappedTo() throws {
        var weak = grid120
        weak.confidence = 0.2
        let start = try XCTUnwrap(TransitionDeadline.latestStart(duration: 200.3, audibleEnd: nil, length: 16, grid: weak))
        XCTAssertEqual(start, 169.3, accuracy: 1e-9)
    }
    #endif

    #if os(Windows)
    func testAvailableLengthTellsHowMuchStillFits() async throws {
        XCTAssertEqual(try XCTUnwrap(TransitionDeadline.availableLength(from: 175, duration: 200, audibleEnd: nil)), 10, accuracy: 1e-9)
        XCTAssertLessThan(try XCTUnwrap(TransitionDeadline.availableLength(from: 190, duration: 200, audibleEnd: nil)), 0)
    }
    #else
    func testAvailableLengthTellsHowMuchStillFits() throws {
        XCTAssertEqual(try XCTUnwrap(TransitionDeadline.availableLength(from: 175, duration: 200, audibleEnd: nil)), 10, accuracy: 1e-9)
        XCTAssertLessThan(try XCTUnwrap(TransitionDeadline.availableLength(from: 190, duration: 200, audibleEnd: nil)), 0)
    }
    #endif

    func testTheSafetyNetFiresAtFifteenSecondsLeftWithNoTransition() {
        XCTAssertFalse(TransitionDeadline.mustStartNow(position: 184.9, duration: 200, audibleEnd: nil, transitionRunning: false))
        XCTAssertTrue(TransitionDeadline.mustStartNow(position: 185, duration: 200, audibleEnd: nil, transitionRunning: false))
        XCTAssertTrue(TransitionDeadline.mustStartNow(position: 199, duration: 200, audibleEnd: nil, transitionRunning: false))
        XCTAssertFalse(TransitionDeadline.mustStartNow(position: 190, duration: 200, audibleEnd: nil, transitionRunning: true),
                       "a running transition is left alone")
    }

    #if os(Windows)
    func testASilentTailMovesTheDeadline() async throws {
        // The audio stops at 180 s of a 200 s upload: the 15 s are counted from 180.
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: 180), 180)
        XCTAssertEqual(try XCTUnwrap(TransitionDeadline.deadline(duration: 200, audibleEnd: 180, length: 16)), 149, accuracy: 1e-9)
        XCTAssertTrue(TransitionDeadline.mustStartNow(position: 166, duration: 200, audibleEnd: 180, transitionRunning: false))
        // An audible end at or after the duration changes nothing; an unusable one is ignored.
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: 205), 200)
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: .nan), 200)
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: 0), 200)
    }
    #else
    func testASilentTailMovesTheDeadline() throws {
        // The audio stops at 180 s of a 200 s upload: the 15 s are counted from 180.
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: 180), 180)
        XCTAssertEqual(try XCTUnwrap(TransitionDeadline.deadline(duration: 200, audibleEnd: 180, length: 16)), 149, accuracy: 1e-9)
        XCTAssertTrue(TransitionDeadline.mustStartNow(position: 166, duration: 200, audibleEnd: 180, transitionRunning: false))
        // An audible end at or after the duration changes nothing; an unusable one is ignored.
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: 205), 200)
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: .nan), 200)
        XCTAssertEqual(TransitionDeadline.effectiveEnd(duration: 200, audibleEnd: 0), 200)
    }
    #endif

    func testAnUnknownDurationHasNoDeadlineUntilItIsKnown() {
        XCTAssertNil(TransitionDeadline.effectiveEnd(duration: 0, audibleEnd: nil))
        XCTAssertNil(TransitionDeadline.deadline(duration: 0, audibleEnd: nil, length: 16))
        XCTAssertTrue(TransitionDeadline.fits(start: 500, length: 16, duration: 0, audibleEnd: nil))
        XCTAssertFalse(TransitionDeadline.mustStartNow(position: 500, duration: 0, audibleEnd: nil, transitionRunning: false))
        // Known now.
        XCTAssertFalse(TransitionDeadline.fits(start: 500, length: 16, duration: 240, audibleEnd: nil))
        XCTAssertTrue(TransitionDeadline.mustStartNow(position: 230, duration: 240, audibleEnd: nil, transitionRunning: false))
    }

    func testTheSelectorsLengthCapShortensEveryKind() {
        var c = TransitionConstraints()
        c.lengthCapBeats = 8
        let from = PlannerTrack(id: "a", title: "A", artist: "", durationSeconds: 200, analysis: nil)
        let to = PlannerTrack(id: "b", title: "B", artist: "", durationSeconds: 200, analysis: nil)
        for style in [TransitionStyle.smart, .variety, .classic, .crossfade, .cut] {
            let plan = TransitionSelector.plan(from: from, to: to, style: style, constraints: c)
            XCTAssertLessThanOrEqual(plan.recipe.lengthBeats, 8, "\(style): \(plan.choice.kind)")
            XCTAssertTrue(plan.issues.isEmpty)
        }
        c.noOverlap = true
        let plan = TransitionSelector.plan(from: from, to: to, style: .smart, constraints: c)
        XCTAssertLessThanOrEqual(plan.recipe.lengthBeats, 8)
        XCTAssertTrue(TransitionSelector.allowsNoOverlap(plan.choice.kind))
    }
}

// MARK: - The rule inside the Autopilot

@MainActor
final class AutopilotEndRuleTests: XCTestCase {
    /// Outgoing track time where the armed transition starts (beat 0) and ends (its last beat).
    private func span(_ arm: FakeHost.ArmRecord) -> (start: Double, end: Double) {
        let start = arm.positionOutgoing + Double(Int64(arm.startFrame) - Int64(arm.frame)) / 48000 * arm.rateOutgoing
        return (start, start + arm.recipe.lengthBeats * arm.framesPerBeat / 48000 * arm.rateOutgoing)
    }

    private func armed(_ rig: Rig, timeout: Double = 200) async throws -> FakeHost.ArmRecord {
        let ok = await rig.run(timeout: timeout) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(ok, "a transition must be armed (log: \(rig.host.log.suffix(8)))")
        return try XCTUnwrap(rig.host.armRecords.first)
    }

    /// Runs the armed transition to its end and checks nobody went silent and the outgoing never ran out first.
    private func finishesBeforeTheEnd(_ rig: Rig, outgoing: DeckID = .a, end: Double) async {
        var outgoingRanOut = false
        let done = await rig.run(timeout: 120, step: 0.05) {
            if rig.host.positionAt(outgoing) >= end - 0.01 { outgoingRanOut = true }
            return rig.host.log.contains("scheduler finished")
        }
        XCTAssertTrue(done)
        XCTAssertFalse(outgoingRanOut, "the outgoing song never plays out to its end")
        XCTAssertTrue(rig.host.isPlaying(outgoing == .a ? .b : .a))
    }

    // Queue-only run, streams with no grid (the owner's case): the old fallback ended the crossfade 1 s before the end.
    func testQueueOnlyStreamsWithoutGridsFinishFifteenSecondsBeforeTheEnd() async throws {
        let rig = Rig()
        rig.add("StreamOne", local: false, duration: 200, analysis: nil)
        rig.add("StreamTwo", local: false, duration: 200, analysis: nil)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 120
        let arm = try await armed(rig)
        let s = span(arm)
        XCTAssertLessThanOrEqual(s.end, 185 + 1e-3, "ends at least 15 s before the end (\(s))")
        XCTAssertGreaterThan(s.end, 180, "pulled back only as far as needed")
        await finishesBeforeTheEnd(rig, end: 200)
    }

    // A planner choice that already ends early (phrase before the outro) is left alone.
    func testAnEarlierPhraseMixIsUntouched() async throws {
        let rig = Rig()
        rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"))
        rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let arm = try await armed(rig)
        let s = span(arm)
        // Phrase 352 of a 128 BPM grid starting at 0.2 s, as the planner chose it.
        XCTAssertEqual(s.start, 0.2 + 352 * 60.0 / 128, accuracy: 1e-3)
        XCTAssertEqual(arm.recipe.lengthBeats, 32)
        XCTAssertLessThan(s.end, 185)
    }

    // A grid without a phrase map: the planner's blend ended at 195 s; it moves to the latest bar that fits.
    func testALateBeatMatchedBlendSnapsBackToABarLine() async throws {
        let rig = Rig()
        rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A", phrases: false))
        rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 120
        let arm = try await armed(rig)
        let s = span(arm)
        XCTAssertEqual(arm.recipe.lengthBeats, 32, "it still fits at full length")
        XCTAssertTrue(arm.recipe.requiresBeatMatch)
        XCTAssertLessThanOrEqual(s.end, 185 + 1e-3)
        let beat = (s.start - 0.2) * 128 / 60
        XCTAssertEqual(beat, beat.rounded(), accuracy: 1e-3, "on a beat")
        XCTAssertEqual(Int(beat.rounded()) % 4, 0, "on a bar line")
        XCTAssertGreaterThan(s.end, 185 - 4 * 60.0 / 128 - 1e-3, "the latest bar, not further back")
        await finishesBeforeTheEnd(rig, end: 200)
    }

    // Joined late: the full blend no longer fits before the deadline, so it is shortened (two bars at least).
    func testItIsShortenedWhenTheTimeIsShort() async throws {
        let rig = Rig()
        rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A", phrases: false))
        rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 166
        let arm = try await armed(rig, timeout: 30)
        let s = span(arm)
        XCTAssertLessThan(arm.recipe.lengthBeats, 32, "shortened")
        XCTAssertGreaterThanOrEqual(arm.recipe.lengthBeats, 8, "never below two bars")
        XCTAssertLessThanOrEqual(s.end, 185 + 1e-3)
        XCTAssertGreaterThanOrEqual(Int64(arm.startFrame), Int64(arm.frame), "never armed in the past")
        await finishesBeforeTheEnd(rig, end: 200)
    }

    // Safety net: a seek lands inside the last 15 s with nothing running: a short, safe transition starts at once.
    func testTheSafetyNetStartsAShortTransitionAtOnceInsideTheLastFifteenSeconds() async throws {
        let rig = Rig()
        rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A"))
        rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 188
        let seekFrame = rig.host.frame
        let arm = try await armed(rig, timeout: 10)
        XCTAssertLessThanOrEqual(arm.recipe.lengthBeats, 8, "short")
        XCTAssertTrue([.crossfade, .echoOut, .quickCut].contains(arm.recipe.kind), "safe: \(arm.recipe.kind)")
        XCTAssertLessThan(Double(Int64(arm.startFrame) - Int64(seekFrame)) / 48000, 4, "started at once")
        await finishesBeforeTheEnd(rig, end: 200)
    }

    // A silent tail (the audio stops at 170 s of 200): the 15 s are counted from 170.
    func testASilentTailMovesTheDeadlineInTheAutopilot() async throws {
        let rig = Rig()
        var out = makeAnalysis(bpm: 128, key: "8A", phrases: false)
        out.loudness = LoudnessInfo(integratedLUFS: -10, peakDBFS: -1, audibleStartSeconds: nil, audibleEndSeconds: 170)
        rig.add("Alpha", duration: 200, analysis: out)
        rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32))
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 100
        let arm = try await armed(rig)
        XCTAssertLessThanOrEqual(span(arm).end, 155 + 1e-3, "ends 15 s before the audible end")
    }

    // A stream that has not reported its length: no plan (one now would start at once); then it is known.
    func testAnUnknownDurationThenAKnownOne() async throws {
        let rig = Rig()
        let a = QueueItem(source: .youtube(videoID: "unknownLen1"), title: "NoLength", artist: "", durationSeconds: nil)
        rig.fakeQueue.items.append(a)
        rig.add("StreamTwo", local: false, duration: 200, analysis: nil)
        rig.host.put(a, on: .a, position: 30, playing: true, duration: 0)
        rig.controller.start()
        for _ in 0..<20 {   // the clock stands still: a deck with no length can't advance in the fake
            rig.controller.tick()
            await rig.pump()
        }
        XCTAssertTrue(rig.host.armRecords.isEmpty)
        XCTAssertFalse(rig.host.log.contains { $0.hasPrefix("load StreamTwo") }, "nothing is prepared yet")
        XCTAssertEqual(rig.controller.phase, .playing(secondsToMix: nil))

        rig.host.decks[.a]?.duration = 200   // the stream reported its length
        let arm = try await armed(rig)
        XCTAssertLessThanOrEqual(span(arm).end, 185 + 1e-3)
        XCTAssertGreaterThan(span(arm).start, 60, "not straight away")
        await finishesBeforeTheEnd(rig, end: 200)
    }

    // The continuation when the queue ends: the AI DJ adds the next song while the last one plays.
    func testAContinuationSongAddedWhileTheLastSongPlaysObeysTheRule() async throws {
        let rig = Rig()
        rig.add("StreamOne", local: false, duration: 200, analysis: nil)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 20
        for _ in 0..<5 { await rig.step(0.1) }
        XCTAssertTrue(rig.host.armRecords.isEmpty, "nothing to mix into yet")
        rig.add("Continued", local: false, duration: 200, analysis: nil)   // appended as the continuation does
        rig.host.decks[.a]?.position = 120
        let arm = try await armed(rig)
        XCTAssertLessThanOrEqual(span(arm).end, 185 + 1e-3)
        await finishesBeforeTheEnd(rig, end: 200)
    }

    // ... and when it only arrives in the last seconds (a slow pick), the safety net still mixes before the end.
    func testAContinuationSongArrivingInTheLastSecondsStillMixesBeforeTheEnd() async throws {
        let rig = Rig()
        rig.add("StreamOne", local: false, duration: 200, analysis: nil)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 186
        await rig.step(0.1)
        rig.add("LatePick", local: false, duration: 200, analysis: nil)
        let arm = try await armed(rig, timeout: 10)
        XCTAssertLessThanOrEqual(arm.recipe.lengthBeats, 8)
        await finishesBeforeTheEnd(rig, end: 200)
    }

    // A stream still loading: it starts as soon as it is ready, still before the end.
    func testASlowIncomingLoadStillMixesBeforeTheEnd() async throws {
        let rig = Rig()
        rig.add("StreamOne", local: false, duration: 200, analysis: nil)
        rig.add("SlowStream", local: false, duration: 200, analysis: nil)
        await rig.startAndPlayFirst()
        rig.host.loadLatencyFrames = UInt64(8 * 48000)   // 8 s to buffer
        rig.host.decks[.a]?.position = 175
        let arm = try await armed(rig, timeout: 20)
        XCTAssertGreaterThanOrEqual(Int64(arm.startFrame), Int64(arm.frame))
        await finishesBeforeTheEnd(rig, end: 200)
    }
}

// MARK: - The safety net with a beat-matched stream coming in

@MainActor
final class AutopilotEndRuleStreamLeadTests: XCTestCase {
    // A streaming incoming song with a known grid (common once the pre-scan has learned it) is planned beat-matched,
    // with a 12 s muted run-up. When the outgoing song's end then turns out to be inside the last 15 s (its silent tail
    // measured late, a length corrected late), the safety net's short gridless plan has no run-up of its own: placed
    // on the replaced plan's 12 s run-up it started ~13 s late and ran past the end.
    func testTheSafetyNetUsesItsOwnRunUpNotTheReplacedPlansStreamLead() async throws {
        let rig = Rig()
        rig.controller.beatMatchStreamingIncoming = true
        let a = rig.add("Alpha", duration: 300, analysis: makeAnalysis(bpm: 128, key: "8A", duration: 300))
        rig.add("Bravo", local: false, duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64))
        rig.host.streamGrids[.b] = (bpm: 126, first: 0.31)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 185
        let loaded = await rig.run(timeout: 30) { rig.host.log.contains { $0.hasPrefix("load Bravo on B") } }
        XCTAssertTrue(loaded)
        XCTAssertTrue(rig.host.armRecords.isEmpty, "not armed yet")
        let loadLine = try XCTUnwrap(rig.host.log.first { $0.hasPrefix("load Bravo on B") })
        let loadedAt = Double(loadLine.components(separatedBy: " at ").last!)!
        XCTAssertLessThan(loadedAt, BeatGrid(bpm: 126, firstBeatSeconds: 0.31, confidence: 0.9).time(ofBeat: 56) - 11,
                          "the plan was beat-matched with the stream's run-up")

        // The audio turns out to end at 200 s (a silent tail measured late) and the deck is at 185: 15 s are left.
        rig.host.decks[.a]?.position = 185
        var known = try XCTUnwrap(rig.provider.cache[a.trackID])
        known.loudness = LoudnessInfo(integratedLUFS: -10, peakDBFS: -1, audibleStartSeconds: nil, audibleEndSeconds: 200)
        rig.provider.cache[a.trackID] = known
        let markFrame = rig.host.frame
        let ok = await rig.run(timeout: 10) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(ok)
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertLessThanOrEqual(arm.recipe.lengthBeats, 8, "the safety net's short transition")
        XCTAssertFalse(arm.recipe.requiresBeatMatch)
        XCTAssertLessThan(Double(Int64(arm.startFrame) - Int64(markFrame)) / 48000, 4, "started at once, not after 12 s")
        let start = arm.positionOutgoing + Double(Int64(arm.startFrame) - Int64(arm.frame)) / 48000 * arm.rateOutgoing
        let end = start + arm.recipe.lengthBeats * arm.framesPerBeat / 48000 * arm.rateOutgoing
        XCTAssertLessThan(end, 195, "finished well before the audio ends (\(start)...\(end))")
    }
}

// MARK: - The AI DJ and a silent pre-scan on its idle deck

@MainActor
final class AutopilotPreScanTests: XCTestCase {
    /// A local song on air and a stream with a known grid loaded early on deck B (beat-matched path on).
    private func loadedStream(_ rig: Rig) async -> QueueItem {
        rig.controller.beatMatchStreamingIncoming = true
        rig.controller.streamScanPrerollSeconds = 240
        rig.add("Alpha", duration: 300, analysis: makeAnalysis(bpm: 128, key: "8A", duration: 300))
        let b = rig.add("Bravo", local: false, duration: 200,
                        analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64, confidence: 0.6))
        rig.host.streamGrids[.b] = (bpm: 126, first: 0.31)
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 60
        let loaded = await rig.run(timeout: 30) { rig.host.log.contains { $0.hasPrefix("load Bravo on B") } }
        XCTAssertTrue(loaded, "loaded early for the scan (log: \(rig.host.log.suffix(6)))")
        return b
    }

    func testAScansHalfLearnedLiveGridDoesNotMoveThePlanAndThePlanFollowsWhatTheScanSaved() async throws {
        let rig = Rig()
        let b = await loadedStream(rig)
        let before = rig.host.log.count
        // The scan starts: its live grid wobbles (another first beat, another confidence every tick).
        rig.host.provisionalDecks = [.b]
        for k in 0..<40 {
            rig.provider.live[b.trackID] = makeAnalysis(bpm: 126 + Double(k % 3) * 0.4, key: "9A",
                                                        firstBeat: 0.05 + Double(k % 5) * 0.07, firstPhrase: 64,
                                                        confidence: 0.5 + Double(k % 4) * 0.1, source: .live, phrases: false)
            await rig.step(0.1)
        }
        let during = rig.host.log[before...]
        XCTAssertFalse(during.contains { $0.hasPrefix("recue B") || $0.hasPrefix("seek B") },
                       "the plan stays on the stored analysis while the scan learns (log: \(Array(during.suffix(6))))")
        // The scan saves a confident grid and ends: the plan follows it, once, by re-cueing (not a user seek).
        rig.provider.live[b.trackID] = nil
        rig.provider.cache[b.trackID] = makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.12, firstPhrase: 32, confidence: 0.95, source: .live)
        rig.host.provisionalDecks = []
        let mark = rig.host.log.count
        for _ in 0..<10 { await rig.step(0.1) }
        let after = rig.host.log[mark...]
        XCTAssertEqual(after.filter { $0.hasPrefix("recue B") }.count, 1, "re-planned once on what the scan saved: \(Array(after))")
        XCTAssertFalse(after.contains { $0.hasPrefix("seek B") }, "an AI DJ re-cue is never a user seek")
    }

    func testTheAIDJReCuesItsIdleDeckThroughTheHostNotAsAUserSeek() async throws {
        let rig = Rig()
        let b = await loadedStream(rig)
        let mark = rig.host.log.count
        // The stored analysis improves (a grid moved): the plan moves where the stream enters.
        rig.provider.cache[b.trackID] = makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.12, firstPhrase: 32, confidence: 0.95)
        for _ in 0..<5 { await rig.step(0.1) }
        let after = rig.host.log[mark...]
        XCTAssertTrue(after.contains { $0.hasPrefix("recue B") }, "\(Array(after))")
        XCTAssertFalse(after.contains { $0.hasPrefix("seek B") })
    }

    // Spotify to Spotify (one stream per account): the idle deck can't play beside the on-air one, so no scan can run
    // and the next song loads at the user's preroll, not four minutes early.
    func testNoEarlyScanPrerollBetweenTwoSongsOfAOneStreamService() async throws {
        let rig = Rig()
        rig.controller.streamScanPrerollSeconds = 240
        let a = QueueItem(source: .stream(service: .spotify, trackID: "spotifyAAAAAAAAAAAAAAA"), title: "SpotOne",
                          artist: "x", durationSeconds: 400)
        let b = QueueItem(source: .stream(service: .spotify, trackID: "spotifyBBBBBBBBBBBBBBB"), title: "SpotTwo",
                          artist: "x", durationSeconds: 200)
        rig.fakeQueue.items = [a, b]
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 150   // about 3.5 min before the mix
        for _ in 0..<20 { await rig.step(0.1) }
        XCTAssertFalse(rig.host.log.contains { $0.hasPrefix("load SpotTwo") },
                       "not loaded minutes early (log: \(rig.host.log.suffix(4)))")
        // A YouTube song after a Spotify one does get the early load (different services: the scan can run).
        let rig2 = Rig()
        rig2.controller.streamScanPrerollSeconds = 240
        let c = QueueItem(source: .youtube(videoID: "ytsongCCCCC"), title: "YouTubeNext", artist: "x", durationSeconds: 200)
        rig2.fakeQueue.items = [a, c]
        await rig2.startAndPlayFirst()
        rig2.host.decks[.a]?.position = 150
        let loaded = await rig2.run(timeout: 5) { rig2.host.log.contains { $0.hasPrefix("load YouTubeNext") } }
        XCTAssertTrue(loaded, "log: \(rig2.host.log.suffix(4))")
    }
}

// MARK: - A stream that never reports a length

@MainActor
final class AutopilotUnknownLengthTests: XCTestCase {
    func testALiveStreamWithNoLengthIsMixedOutAfterTheAssumedLength() async throws {
        let rig = Rig()
        let live = QueueItem(source: .youtube(videoID: "liveStream1"), title: "Live", artist: "", durationSeconds: nil)
        rig.fakeQueue.items.append(live)
        rig.add("Next", local: false, duration: 200, analysis: nil)
        rig.host.put(live, on: .a, position: 30, playing: true, duration: 0)
        rig.controller.start()
        await rig.pump()
        // The fake can't advance a deck with no length: move the clock and the position by hand.
        func advance(_ seconds: Double) async {
            rig.host.frame += UInt64(seconds * 48000)
            rig.host.decks[.a]?.position += seconds
            rig.controller.tick()
            await rig.pump()
        }
        for _ in 0..<15 { await advance(1) }
        XCTAssertFalse(rig.host.log.contains { $0.hasPrefix("load Next") }, "planning waits a while for a length")
        XCTAssertEqual(rig.controller.phase, .playing(secondsToMix: nil))
        for _ in 0..<10 { await advance(1) }
        // After 20 s with no length it is planned against an assumed 300 s from where it was first seen (30 s in).
        guard case .playing(let seconds?) = rig.controller.phase else {
            return XCTFail("planned by now: \(rig.controller.phase)")
        }
        let assumedEnd = 30 + rig.controller.unknownLengthAssumedSeconds
        XCTAssertLessThan(55 + seconds, assumedEnd - 15 + 1e-6, "mixes out before the assumed end, with the 15 s guard")
        XCTAssertGreaterThan(55 + seconds, 200, "not straight away")
        // A skip still mixes at once.
        rig.controller.skipToNext()
        var armed = false
        for _ in 0..<30 where !armed {
            await advance(0.5)
            armed = !rig.host.armRecords.isEmpty
        }
        XCTAssertTrue(armed, "log: \(rig.host.log.suffix(6))")
    }

    /// A live stream planned against the assumed 300 s, then the real length arrives: the plan is made again against it
    /// (the cached key now includes the outgoing duration), and the 15 s rule holds against the real end.
    private func planThenRealDuration(_ real: Double) async throws -> (assumedStart: Double, newStart: Double?, rig: Rig) {
        let rig = Rig()
        let live = QueueItem(source: .youtube(videoID: "lateLength\(Int(real))"), title: "Late", artist: "", durationSeconds: nil)
        rig.fakeQueue.items.append(live)
        rig.add("Next", local: false, duration: 200, analysis: nil)
        rig.host.put(live, on: .a, position: 30, playing: true, duration: 0)
        rig.controller.start()
        await rig.pump()
        func advance(_ seconds: Double) async {
            rig.host.frame += UInt64(seconds * 48000)
            rig.host.decks[.a]?.position += seconds
            rig.controller.tick()
            await rig.pump()
        }
        for _ in 0..<25 { await advance(1) }
        guard case .playing(let before?) = rig.controller.phase else {
            XCTFail("planned against the assumed length by now: \(rig.controller.phase)")
            return (0, nil, rig)
        }
        let at = rig.host.decks[.a]?.position ?? 0
        rig.host.decks[.a]?.duration = real   // the stream reported its real length
        await advance(1)
        guard case .playing(let after?) = rig.controller.phase else { return (at + before, nil, rig) }
        return (at + before, at + 1 + after, rig)
    }

    func testARealDurationLongerThanTheAssumedOneReplansTheTransitionLater() async throws {
        let r = try await planThenRealDuration(1000)
        XCTAssertLessThanOrEqual(r.assumedStart, 30 + 300 - 15 + 1e-6, "the first plan sits against the assumed 300 s")
        let newStart = try XCTUnwrap(r.newStart, "re-planned against the real length")
        XCTAssertGreaterThan(newStart, r.assumedStart + 60, "the real, longer song moves the mix out")
        XCTAssertLessThanOrEqual(newStart, 1000 - 15 + 1e-6)
    }

    func testARealDurationShorterThanTheAssumedOneReplansAndKeepsTheDeadline() async throws {
        let r = try await planThenRealDuration(150)
        let rig = r.rig
        let armedOK = await rig.run(timeout: 200) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armedOK, "armed against the real length (log: \(rig.host.log.suffix(6)))")
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        let start = arm.positionOutgoing + Double(Int64(arm.startFrame) - Int64(arm.frame)) / 48000 * arm.rateOutgoing
        let end = start + arm.recipe.lengthBeats * arm.framesPerBeat / 48000 * arm.rateOutgoing
        XCTAssertLessThanOrEqual(end, 150 - 15 + 1e-3, "finishes 15 s before the real end, not the assumed 300 s one")
    }
}

final class PreScanPrerollTests: XCTestCase {
    func testStreamGetsTheLongerScanPrerollOnlyWhenOn() {
        XCTAssertEqual(AutopilotController.prerollSeconds(base: 45, streamIncoming: true, streamScanPreroll: 240), 240)
        XCTAssertEqual(AutopilotController.prerollSeconds(base: 45, streamIncoming: true, streamScanPreroll: nil), 45)
        XCTAssertEqual(AutopilotController.prerollSeconds(base: 45, streamIncoming: false, streamScanPreroll: 240), 45)
        // A user preroll longer than the scan preroll wins.
        XCTAssertEqual(AutopilotController.prerollSeconds(base: 300, streamIncoming: true, streamScanPreroll: 240), 300)
    }
}
