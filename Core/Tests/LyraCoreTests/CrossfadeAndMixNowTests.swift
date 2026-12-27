import XCTest
@testable import LyraCore

// M4 (the plain crossfade kind, the Crossfade / Cut styles and the honest crossfade fallback) and M3 (Mix now:
// one planned transition between the loaded decks, with the autopilot off). Pure planner logic first, then the
// controller against the shared FakeHost / Rig.

// MARK: - Planner: the crossfade kind and the styles

final class CrossfadeStyleTests: XCTestCase {
    private func track(_ id: String, duration: Double = 300, _ analysis: TrackAnalysis?) -> PlannerTrack {
        PlannerTrack(id: id, title: "Track \(id)", artist: "Artist \(id)", durationSeconds: duration, analysis: analysis)
    }

    private func good(_ bpm: Double = 126, key: String? = "8A", energy: Double = 6, confidence: Double = 0.9,
                      source: AnalysisSource = .offline) -> TrackAnalysis {
        makeAnalysis(bpm: bpm, key: key, energy: energy, duration: 300, confidence: confidence, source: source)
    }

    private func noOverlap() -> TransitionConstraints {
        var c = TransitionConstraints()
        c.noOverlap = true
        return c
    }

    // MARK: Layout and recipe

    func testCrossfadeLayoutIsWholeBarsBetweenEightAndThirtyTwoBeats() {
        for (requested, expected) in [(4.0, 8.0), (8, 8), (9, 8), (10, 12), (12, 12), (16, 16), (18, 20), (24, 24), (32, 32), (64, 32)] {
            let layout = RecipeFactory.layout(kind: .crossfade, lengthBeats: requested)
            XCTAssertEqual(layout.lengthBeats, expected, "requested \(requested)")
            XCTAssertEqual(layout.audibleEntryBeat, 0, "the incoming is audible from the first beat")
            XCTAssertEqual(layout.outgoingSourceTailBeats, layout.lengthBeats, "the whole fade needs the outgoing source")
        }
    }

    #if os(Windows)
    func testCrossfadeRecipeIsAPlainEqualPowerFadeThatTheValidatorAccepts() async throws {
        for length in [8.0, 12, 16, 24, 32] {
            for phrase in [0, 4, 8, 96] {
                let r = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: length, incomingPhraseStartBeat: phrase,
                                                         incomingRate: 1.03, outgoingBPM: 128, incomingBPM: 124,
                                                         midsCut: true, variant: 2))
                XCTAssertEqual(RecipeValidator.validate(r), [], "L\(length) P\(phrase)")
                XCTAssertEqual(r.kind, .crossfade)
                XCTAssertEqual(r.lengthBeats, length)
                XCTAssertFalse(r.requiresBeatMatch, "no beat-matching")
                XCTAssertEqual(r.tempo.incomingRate, 1.0, "native rate, even when asked for a sync rate")
                XCTAssertEqual(r.tempo.returnToNativeBeats, 0, "no glide back")
                XCTAssertNil(r.tempo.rampOutgoingToRate)
                XCTAssertTrue(r.fxEvents.isEmpty, "no FX")
                XCTAssertEqual(r.incomingStartBeat, 0, "no inaudible pre-roll: nothing to lock")
                XCTAssertEqual(r.incomingEntryBeat, phrase)
                XCTAssertEqual(r.summary, "\(Int(length))-beat crossfade")
                // Faders and crossfader only: neutral EQ / filter / trim / rate.
                for lane in r.lanes {
                    switch lane.target {
                    case .crossfaderToIncoming, .channelFader: break
                    default: XCTFail("crossfade must not touch \(lane.target)")
                    }
                }
                XCTAssertEqual(try XCTUnwrap(RecipeValidator.audibleEntryBeat(r)), 0, accuracy: 1e-9)
            }
        }
    }
    #else
    func testCrossfadeRecipeIsAPlainEqualPowerFadeThatTheValidatorAccepts() throws {
        for length in [8.0, 12, 16, 24, 32] {
            for phrase in [0, 4, 8, 96] {
                let r = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: length, incomingPhraseStartBeat: phrase,
                                                         incomingRate: 1.03, outgoingBPM: 128, incomingBPM: 124,
                                                         midsCut: true, variant: 2))
                XCTAssertEqual(RecipeValidator.validate(r), [], "L\(length) P\(phrase)")
                XCTAssertEqual(r.kind, .crossfade)
                XCTAssertEqual(r.lengthBeats, length)
                XCTAssertFalse(r.requiresBeatMatch, "no beat-matching")
                XCTAssertEqual(r.tempo.incomingRate, 1.0, "native rate, even when asked for a sync rate")
                XCTAssertEqual(r.tempo.returnToNativeBeats, 0, "no glide back")
                XCTAssertNil(r.tempo.rampOutgoingToRate)
                XCTAssertTrue(r.fxEvents.isEmpty, "no FX")
                XCTAssertEqual(r.incomingStartBeat, 0, "no inaudible pre-roll: nothing to lock")
                XCTAssertEqual(r.incomingEntryBeat, phrase)
                XCTAssertEqual(r.summary, "\(Int(length))-beat crossfade")
                // Faders and crossfader only: neutral EQ / filter / trim / rate.
                for lane in r.lanes {
                    switch lane.target {
                    case .crossfaderToIncoming, .channelFader: break
                    default: XCTFail("crossfade must not touch \(lane.target)")
                    }
                }
                XCTAssertEqual(try XCTUnwrap(RecipeValidator.audibleEntryBeat(r)), 0, accuracy: 1e-9)
            }
        }
    }
    #endif

    func testCrossfadeKeepsConstantPowerAndEndsOnTheIncoming() {
        let r = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: 16))
        var beat = 0.0
        while beat <= 16 {
            let s = RecipeValidator.snapshot(of: r, at: beat)
            XCTAssertEqual(s.outgoingGain * s.outgoingGain + s.incomingGain * s.incomingGain, 1, accuracy: 0.01, "beat \(beat)")
            beat += 0.25
        }
        let start = RecipeValidator.snapshot(of: r, at: 0)
        XCTAssertEqual(start.outgoingGain, 1, accuracy: 1e-6)
        XCTAssertEqual(start.incomingGain, 0, accuracy: 1e-6)
        let end = RecipeValidator.snapshot(of: r, at: 16)
        XCTAssertEqual(end.outgoingGain, 0, accuracy: 1e-6)
        XCTAssertEqual(end.incomingGain, 1, accuracy: 1e-6)
        // The overlap is the point of a crossfade, so the bass / unsynced-overlap rules do not apply to it.
        XCTAssertGreaterThan(RecipeValidator.overlapBeats(r), 8)
        XCTAssertGreaterThan(RecipeValidator.bassOverlapBeats(r), 1)
        XCTAssertEqual(RecipeValidator.validate(r), [])
    }

    func testTheValidatorStillRefusesAMalformedCrossfadeAndKeepsTheRulesForOtherKinds() {
        var tooLong = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: 16))
        tooLong.lengthBeats = 48
        XCTAssertTrue(RecipeValidator.validate(tooLong).contains { $0.rule == .structure })
        // The same overlap labelled as another non-beat-matched kind is still rejected (R4 / unsynced overlap).
        var impostor = RecipeFactory.make(RecipeRequest(kind: .crossfade, lengthBeats: 16))
        impostor.kind = .quickCut
        let rules = Set(RecipeValidator.validate(impostor).map(\.rule))
        XCTAssertTrue(rules.contains(.bassOverlap) && rules.contains(.unsyncedOverlap), "\(rules)")
        // A crossfade never survives under noOverlap.
        XCTAssertFalse(TransitionSelector.allowsNoOverlap(.crossfade))
        XCTAssertFalse(TransitionSelector.isBlend(.crossfade), "plan() must not ask a crossfade for a beat-matched mix point")
    }

    // MARK: Styles

    func testCrossfadeStyleIsAlwaysACrossfadeOfThePreferredLength() {
        let pairs: [(TrackAnalysis, TrackAnalysis)] = [
            (good(126), good(127, key: "9A")),                // a perfect blend pair
            (good(126), good(126, key: "3B")),                // key clash
            (good(120), good(140)),                           // wide tempo gap
            (good(126, energy: 4), good(126, energy: 8))      // energy jump
        ]
        for (i, pair) in pairs.enumerated() {
            let choice = TransitionSelector.choose(from: track("o", pair.0), to: track("i", pair.1), style: .crossfade)
            XCTAssertEqual(choice.kind, .crossfade, "pair \(i)")
            XCTAssertEqual(choice.lengthBeats, 32, "preferred 32 beats -> 32")
            XCTAssertFalse(choice.midsCut)
            XCTAssertFalse(choice.reason.isEmpty)
            var c16 = TransitionConstraints()
            c16.maxLengthBeats = 16
            XCTAssertEqual(TransitionSelector.choose(from: track("o", pair.0), to: track("i", pair.1), style: .crossfade, constraints: c16).lengthBeats, 16)
            var c8 = TransitionConstraints()
            c8.maxLengthBeats = 8
            XCTAssertEqual(TransitionSelector.choose(from: track("o", pair.0), to: track("i", pair.1), style: .crossfade, constraints: c8).lengthBeats, 8, "clamped to 8")
        }
        // No analysis at all still fades.
        let blind = TransitionSelector.plan(from: track("x", duration: 200, nil), to: track("y", duration: 200, nil), style: .crossfade)
        XCTAssertEqual(blind.recipe.kind, .crossfade)
        XCTAssertTrue(blind.issues.isEmpty)
    }

    func testCrossfadeStyleUnderNoOverlapFallsBackToTheNoOverlapChoice() {
        let pairs: [(TrackAnalysis, TrackAnalysis)] = [(good(126), good(127, key: "9A")), (good(120), good(140))]
        for pair in pairs {
            let smart = TransitionSelector.choose(from: track("o", pair.0), to: track("i", pair.1), style: .smart, constraints: noOverlap())
            let fade = TransitionSelector.choose(from: track("o", pair.0), to: track("i", pair.1), style: .crossfade, constraints: noOverlap())
            XCTAssertTrue([.quickCut, .echoOut].contains(fade.kind), "\(fade.kind)")
            XCTAssertEqual(fade.kind, smart.kind)
            XCTAssertEqual(fade.lengthBeats, smart.lengthBeats)
            let plan = TransitionSelector.plan(from: track("o", pair.0), to: track("i", pair.1), style: .crossfade, constraints: noOverlap())
            XCTAssertTrue([.quickCut, .echoOut].contains(plan.recipe.kind))
            XCTAssertTrue(plan.issues.isEmpty)
        }
    }

    func testCutStyleIsAlwaysAQuickCut() {
        let pairs: [(TrackAnalysis?, TrackAnalysis?)] = [
            (good(126), good(127, key: "9A")), (good(120), good(140)), (good(126), good(126, key: "3B")), (nil, nil)
        ]
        for (i, pair) in pairs.enumerated() {
            for constraints in [TransitionConstraints(), noOverlap()] {
                let choice = TransitionSelector.choose(from: track("o", pair.0), to: track("i", pair.1), style: .cut, constraints: constraints)
                XCTAssertEqual(choice.kind, .quickCut, "pair \(i)")
                XCTAssertEqual(choice.lengthBeats, 4)
                let plan = TransitionSelector.plan(from: track("o", duration: 200, pair.0), to: track("i", duration: 200, pair.1),
                                                   style: .cut, constraints: constraints)
                XCTAssertEqual(plan.recipe.kind, .quickCut)
                XCTAssertTrue(plan.issues.isEmpty)
            }
        }
    }

    func testSmartAndClassicFallBackToACrossfadeWithoutAConfidentGrid() {
        let weak = good(126, confidence: 0.3)
        let pairs: [(String, PlannerTrack, PlannerTrack)] = [
            ("no analysis", track("o", nil), track("i", nil)),
            ("low-confidence incoming", track("o", good()), track("i", weak)),
            ("low-confidence outgoing", track("o", weak), track("i", good())),
            ("live grid below the live bar", track("o", good(confidence: 0.7, source: .live)), track("i", good()))
        ]
        for (label, from, to) in pairs {
            for style in [TransitionStyle.smart, .classic] {
                let choice = TransitionSelector.choose(from: from, to: to, style: style)
                XCTAssertEqual(choice.kind, .crossfade, "\(label) \(style)")
                XCTAssertEqual(choice.lengthBeats, 32)
                XCTAssertTrue(choice.reason.contains("crossfade"), choice.reason)
            }
            // ...but never when the pair may not overlap.
            for style in [TransitionStyle.smart, .classic, .variety] {
                let choice = TransitionSelector.choose(from: from, to: to, style: style, constraints: noOverlap())
                XCTAssertTrue([.quickCut, .echoOut].contains(choice.kind), "\(label) \(style) noOverlap: \(choice.kind)")
            }
        }
    }

    func testSmartAndClassicFallBackToACrossfadeWhenTheTempoGapIsTooWide() {
        for (outBPM, inBPM) in [(120.0, 140.0), (120, 100), (100, 128), (126, 150)] {
            for style in [TransitionStyle.smart, .classic] {
                let choice = TransitionSelector.choose(from: track("o", good(outBPM)), to: track("i", good(inBPM)), style: style)
                XCTAssertEqual(choice.kind, .crossfade, "\(outBPM) -> \(inBPM) \(style)")
                XCTAssertTrue(choice.reason.contains("too wide"), choice.reason)
            }
            let restricted = TransitionSelector.choose(from: track("o", good(outBPM)), to: track("i", good(inBPM)), style: .smart,
                                                       constraints: noOverlap())
            XCTAssertTrue([.quickCut, .echoOut].contains(restricted.kind))
        }
        // A beat-matchable close pair is untouched: Smart blends, Classic blends.
        XCTAssertEqual(TransitionSelector.choose(from: track("o", good(126)), to: track("i", good(127, key: "9A")), style: .smart).kind, .eqBlend)
        XCTAssertEqual(TransitionSelector.choose(from: track("o", good(126)), to: track("i", good(127, key: "9A")), style: .classic).kind, .eqBlend)
        // The half/double-time relation keeps its musical answer in Smart; Classic (no tricks) crossfades it.
        XCTAssertEqual(TransitionSelector.choose(from: track("o", good(128)), to: track("i", good(64)), style: .smart).kind, .echoOut)
        XCTAssertEqual(TransitionSelector.choose(from: track("o", good(128)), to: track("i", good(64)), style: .classic).kind, .crossfade)
    }

    func testClassicPrefersTheTempoRampBlendOverACrossfadeWhenTheTempoCanBeBridged() {
        // 5 % apart: beyond the 3 % sync range, inside the 12 % ramp range, local grids: a smooth blend exists.
        let ramp = TransitionSelector.choose(from: track("o", good(120)), to: track("i", good(126)), style: .classic)
        XCTAssertEqual(ramp.kind, .tempoRampBlend)
        // The same gap on a live grid cannot ramp: Classic crossfades, Smart still echoes out.
        let live = good(126, source: .live)
        XCTAssertEqual(TransitionSelector.choose(from: track("o", good(120, source: .live)), to: track("i", live), style: .classic).kind, .crossfade)
        XCTAssertEqual(TransitionSelector.choose(from: track("o", good(120, source: .live)), to: track("i", live), style: .smart).kind, .echoOut)
    }

    func testVarietyIncludesTheCrossfadeAndStillNeverRepeatsThreeTimes() {
        // Pairs where the crossfade is the top candidate: no grid, wide tempo gap.
        let scenarios: [(String, (Int) -> (PlannerTrack, PlannerTrack))] = [
            ("no grid", { i in (self.track("o\(i)", nil), self.track("i\(i)", nil)) }),
            ("wide gap", { i in (self.track("o\(i)", self.good(120)), self.track("i\(i)", self.good(150))) })
        ]
        for (label, make) in scenarios {
            var history: [TransitionSignature] = []
            for i in 0..<60 {
                let (from, to) = make(i)
                let choice = TransitionSelector.choose(from: from, to: to, style: .variety, history: history)
                history.append(choice.signature)
                XCTAssertFalse(choice.reason.isEmpty)
                if history.count >= 3 {
                    XCTAssertGreaterThan(Set(history.suffix(3)).count, 1, "\(label): three identical choices at \(i): \(history.suffix(3))")
                }
            }
            let kinds = Set(history.map(\.kind))
            XCTAssertTrue(kinds.contains(.crossfade), "\(label): variety must use the crossfade (\(kinds))")
            XCTAssertGreaterThanOrEqual(kinds.count, 2, "\(label): and still vary (\(kinds))")
        }
        // Under noOverlap the list is never empty and never holds a crossfade.
        var history: [TransitionSignature] = []
        for i in 0..<30 {
            let choice = TransitionSelector.choose(from: track("o\(i)", nil), to: track("i\(i)", nil), style: .variety,
                                                   history: history, constraints: noOverlap())
            XCTAssertTrue([.quickCut, .echoOut].contains(choice.kind))
            history.append(choice.signature)
            if history.count >= 3 { XCTAssertGreaterThan(Set(history.suffix(3)).count, 1) }
        }
    }

    // MARK: plan()

    func testAnUnfittableBlendBecomesACrossfadeNotAnEchoOut() {
        // 12 s tracks cannot hold any beat-matched blend (not even 8 beats after the 32-beat guard).
        let short = makeAnalysis(bpm: 128, key: "8A", duration: 12)
        let plan = TransitionSelector.plan(from: track("o", duration: 12, short), to: track("i", duration: 12, short), style: .classic)
        XCTAssertEqual(plan.recipe.kind, .crossfade)
        XCTAssertTrue(plan.warnings.contains { $0.contains("falling back to a crossfade") }, "\(plan.warnings)")
        XCTAssertTrue(plan.issues.isEmpty, "\(plan.issues)")
        XCTAssertFalse(plan.recipe.requiresBeatMatch)
        XCTAssertGreaterThanOrEqual(plan.outgoingStartSeconds, 0)
        // Under noOverlap the same pair never planned a blend, so no crossfade appears either.
        let restricted = TransitionSelector.plan(from: track("o", duration: 12, short), to: track("i", duration: 12, short),
                                                 style: .classic, constraints: noOverlap())
        XCTAssertTrue([.quickCut, .echoOut].contains(restricted.recipe.kind))
    }

    func testAGridlessCrossfadePlanUsesTheNominalTimingAndFitsTheTrack() {
        let plan = TransitionSelector.plan(from: track("x", duration: 200, nil), to: track("y", duration: 200, nil), style: .crossfade)
        XCTAssertEqual(plan.recipe.kind, .crossfade)
        XCTAssertFalse(plan.mixPoint.isBeatMatched)
        XCTAssertEqual(plan.incomingStartSeconds, 0)
        // Nominal 0.5 s per beat (120 BPM), as for the echo out and the quick cut: the fade ends inside the track.
        let spb = 0.5
        XCTAssertGreaterThanOrEqual(plan.outgoingStartSeconds, 0)
        XCTAssertLessThanOrEqual(plan.outgoingStartSeconds + plan.layout.lengthBeats * spb, 200 - 1)
        XCTAssertEqual(plan.outgoingEntrySeconds, plan.outgoingStartSeconds, accuracy: 1e-9, "audible from beat 0")
    }

    #if os(Windows)
    func testABeatMatchableCrossfadeLandsOnPhrasesButStaysAtNativeRate() async throws {
        let out = makeAnalysis(bpm: 126, key: "8A", duration: 300)
        let inc = makeAnalysis(bpm: 124, key: "9A", duration: 300, firstBeat: 0.31, firstPhrase: 32)
        let plan = TransitionSelector.plan(from: track("o", out), to: track("i", inc), style: .crossfade)
        XCTAssertEqual(plan.recipe.kind, .crossfade)
        guard case .beatMatched(let outBeat, _, let inBeat, _) = plan.mixPoint else { return XCTFail("\(plan.mixPoint)") }
        XCTAssertTrue(out.phrases!.phraseStartBeats.contains(outBeat), "starts on an outgoing phrase")
        XCTAssertTrue(inc.phrases!.phraseStartBeats.contains(inBeat), "the incoming enters on its own phrase")
        XCTAssertEqual(plan.recipe.tempo.incomingRate, 1.0, "no sync: it is a crossfade")
        XCTAssertFalse(plan.recipe.requiresBeatMatch)
        XCTAssertEqual(plan.recipe.incomingStartBeat, 0)
        XCTAssertEqual(plan.incomingStartSeconds, inc.grid!.time(ofBeat: Double(inBeat)), accuracy: 1e-9)
        XCTAssertEqual(plan.outgoingStartSeconds, out.grid!.time(ofBeat: Double(outBeat)), accuracy: 1e-9)
        XCTAssertTrue(plan.issues.isEmpty)
    }
    #else
    func testABeatMatchableCrossfadeLandsOnPhrasesButStaysAtNativeRate() throws {
        let out = makeAnalysis(bpm: 126, key: "8A", duration: 300)
        let inc = makeAnalysis(bpm: 124, key: "9A", duration: 300, firstBeat: 0.31, firstPhrase: 32)
        let plan = TransitionSelector.plan(from: track("o", out), to: track("i", inc), style: .crossfade)
        XCTAssertEqual(plan.recipe.kind, .crossfade)
        guard case .beatMatched(let outBeat, _, let inBeat, _) = plan.mixPoint else { return XCTFail("\(plan.mixPoint)") }
        XCTAssertTrue(out.phrases!.phraseStartBeats.contains(outBeat), "starts on an outgoing phrase")
        XCTAssertTrue(inc.phrases!.phraseStartBeats.contains(inBeat), "the incoming enters on its own phrase")
        XCTAssertEqual(plan.recipe.tempo.incomingRate, 1.0, "no sync: it is a crossfade")
        XCTAssertFalse(plan.recipe.requiresBeatMatch)
        XCTAssertEqual(plan.recipe.incomingStartBeat, 0)
        XCTAssertEqual(plan.incomingStartSeconds, inc.grid!.time(ofBeat: Double(inBeat)), accuracy: 1e-9)
        XCTAssertEqual(plan.outgoingStartSeconds, out.grid!.time(ofBeat: Double(outBeat)), accuracy: 1e-9)
        XCTAssertTrue(plan.issues.isEmpty)
    }
    #endif

    func testEveryStyleProducesAValidatedPlanWithAndWithoutNoOverlap() {
        var state: UInt64 = 0xC0FFEE
        func rnd(_ lo: Double, _ hi: Double) -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return lo + (hi - lo) * Double(state >> 33) / Double(1 << 31)
        }
        let styles: [TransitionStyle] = [.smart, .classic, .variety, .crossfade, .cut]
        var kinds = Set<TransitionKind>()
        for i in 0..<120 {
            let bpm = rnd(90, 170)
            let out = makeAnalysis(bpm: bpm, key: "\(Int(rnd(1, 12)))A", energy: rnd(1, 10), duration: rnd(10, 400),
                                   confidence: rnd(0.3, 1), phrases: rnd(0, 1) > 0.3)
            let inc = makeAnalysis(bpm: bpm * [1.0, 1.02, 1.1, 1.3, 0.5].randomElementDeterministic(rnd(0, 1)),
                                   key: "\(Int(rnd(1, 12)))B", energy: rnd(1, 10), duration: rnd(10, 400),
                                   confidence: rnd(0.3, 1), phrases: rnd(0, 1) > 0.3)
            for style in styles {
                for restricted in [false, true] {
                    var c = TransitionConstraints()
                    c.noOverlap = restricted
                    let plan = TransitionSelector.plan(from: track("o\(i)", duration: out.durationSeconds, out),
                                                       to: track("i\(i)", duration: inc.durationSeconds, inc), style: style, constraints: c)
                    let label = "pair \(i) \(style) noOverlap \(restricted) -> \(plan.recipe.kind)"
                    XCTAssertTrue(plan.issues.isEmpty, "\(label): \(plan.issues)")
                    XCTAssertTrue(plan.outgoingStartSeconds.isFinite && plan.outgoingStartSeconds >= 0, label)
                    if restricted { XCTAssertTrue([.quickCut, .echoOut].contains(plan.recipe.kind), label) }
                    if style == .cut { XCTAssertEqual(plan.recipe.kind, .quickCut, label) }
                    if style == .crossfade && !restricted && plan.warnings.isEmpty { XCTAssertEqual(plan.recipe.kind, .crossfade, label) }
                    kinds.insert(plan.recipe.kind)
                }
            }
        }
        XCTAssertTrue(kinds.contains(.crossfade))
    }
}

private extension Array where Element == Double {
    func randomElementDeterministic(_ unit: Double) -> Double { self[Swift.min(count - 1, Int(unit * Double(count)))] }
}

// MARK: - Controller: Mix now

@MainActor
final class MixNowControllerTests: XCTestCase {
    private func settings(_ style: TransitionStyle = .smart) -> AutopilotSettings {
        var s = AutopilotSettings()
        s.style = style
        return s
    }

    /// A (playing, 128 BPM, -8 LUFS) on deck A, B (loaded, 126 BPM, -13 LUFS) on deck B, plus a queue item that must stay untouched.
    private func setUp(_ rig: Rig, withAnalysis: Bool = true, position: Double = 60) -> (QueueItem, QueueItem, QueueItem) {
        let a = rig.add("Alpha", duration: 200, analysis: withAnalysis ? makeAnalysis(bpm: 128, key: "8A", loudness: -8) : nil)
        let b = rig.add("Bravo", duration: 200,
                        analysis: withAnalysis ? makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32, loudness: -13) : nil)
        let c = rig.add("Charlie", duration: 200, analysis: makeAnalysis(bpm: 124, key: "10A"))
        rig.host.put(a, on: .a, position: position, playing: true)
        rig.host.put(b, on: .b)
        return (a, b, c)
    }

    private final class Box { var outcome: MixNowOutcome? }

    private func start(_ rig: Rig) -> (started: Bool, box: Box) {
        let box = Box()
        let started = rig.controller.mixLoadedNow { box.outcome = $0 }
        return (started, box)
    }

    // MARK: A full one-shot

    func testMixNowRunsOneTransitionThenEverythingIsOffAgain() async throws {
        let rig = Rig(settings: settings())
        let (a, b, c) = setUp(rig)
        XCTAssertTrue(rig.controller.canMixLoadedNow)
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        XCTAssertTrue(rig.controller.isMixingOnce)
        XCTAssertFalse(rig.controller.canMixLoadedNow, "one at a time")

        var seen: [String] = []
        func note() {
            XCTAssertEqual(rig.controller.phase, .off, "the autopilot itself never turns on")
            XCTAssertFalse(rig.controller.isEnabled)
            XCTAssertNil(rig.controller.nextItem, "the queue is not consulted or advertised")
            guard let p = rig.controller.mixNowPhase else { return }
            let label: String
            switch p {
            case .off: label = "off"
            case .waitingForTracks: label = "waiting"
            case .playing: label = "playing"
            case .preparing: label = "preparing"
            case .armed: label = "armed"
            case .transitioning: label = "transitioning"
            case .recovering: label = "recovering"
            }
            if seen.last != label { seen.append(label) }
        }
        let done = await rig.run(timeout: 200) { note(); return box.outcome != nil }
        XCTAssertTrue(done, "log: \(rig.host.log.suffix(10))")
        XCTAssertEqual(box.outcome, .completed)
        XCTAssertTrue(seen.contains("armed") && seen.contains("transitioning"), "\(seen)")

        // Exactly one transition ran, planned by the autopilot engine: a beat-matched blend for this pair.
        XCTAssertEqual(rig.host.armRecords.count, 1)
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertEqual(arm.recipe.kind, .eqBlend)
        XCTAssertTrue(arm.recipe.requiresBeatMatch)
        XCTAssertLessThanOrEqual(arm.recipe.lengthBeats, rig.controller.settings.preferredLengthBeats, "Mix now uses the chosen length")
        XCTAssertEqual(rig.host.beat0Records.count, 1)

        // Back to off: outgoing parked at native rate, incoming playing, queue untouched, controller idle.
        XCTAssertFalse(rig.host.isPlaying(.a))
        XCTAssertTrue(rig.host.isPlaying(.b))
        XCTAssertEqual(rig.host.playbackRate(.a), 1.0)
        XCTAssertEqual(rig.fakeQueue.played, [], "Mix now never marks queue items played")
        XCTAssertEqual(rig.fakeQueue.items.map(\.id), [a.id, b.id, c.id])
        XCTAssertFalse(rig.controller.isMixingOnce)
        XCTAssertNil(rig.controller.mixNowPhase)
        XCTAssertNil(rig.controller.planSummary)
        XCTAssertEqual(rig.controller.phase, .off)

        // Handover order (decision 6) and the curve being restored.
        let log = rig.host.log
        let prepare = try XCTUnwrap(log.lastIndex(of: "prepare A"))
        let startIndex = try XCTUnwrap(log.firstIndex { $0.hasPrefix("startTransition") })
        let adopt = try XCTUnwrap(log.lastIndex(of: "adopt"))
        let restore = try XCTUnwrap(log.lastIndex(of: "restore"))
        XCTAssertLessThan(prepare, startIndex)
        XCTAssertGreaterThan(restore, adopt)
        // Loudness trim: the on-air outgoing deck is never touched; only the incoming deck is matched.
        XCTAssertEqual(try XCTUnwrap(rig.host.decks[.a]?.trim), 0, accuracy: 1e-6, "Mix now must not change the trim of the deck that is already playing")
        XCTAssertEqual(try XCTUnwrap(rig.host.decks[.b]?.trim), 3, accuracy: 1e-4)

        // It can run again (B -> A) after reloading the idle deck.
        rig.host.put(c, on: .a, position: 0)
        rig.host.decks[.b]?.position = 70
        XCTAssertTrue(rig.controller.canMixLoadedNow)
        let again = start(rig)
        XCTAssertTrue(again.started)
        let secondDone = await rig.run(timeout: 200) { again.box.outcome != nil }
        XCTAssertTrue(secondDone)
        XCTAssertEqual(again.box.outcome, .completed)
        XCTAssertTrue(rig.host.isPlaying(.a))
        XCTAssertFalse(rig.host.isPlaying(.b))
        XCTAssertEqual(rig.host.armRecords.count, 2)
    }

    /// Mix now brings the waiting song in where the user put it, known to Lyra or not. Untouched, it starts on its first phrase.
    func testMixNowStartsTheSongWhereTheUserPutIt() async throws {
        let beat = 60.0 / 126
        for known in [true, false] {
            for place in [nil, 0.31 + 96 * beat] {
                let rig = Rig(settings: settings())
                _ = setUp(rig, withAnalysis: known)
                if let place {
                    rig.host.decks[.b]?.position = place
                    rig.host.chosenStarts[.b] = place
                }
                XCTAssertTrue(start(rig).started)
                let started = await rig.run(timeout: 60) { !rig.host.incomingStartPositions.isEmpty }
                XCTAssertTrue(started)
                let position = try XCTUnwrap(rig.host.incomingStartPositions.first?.position)
                guard let place else {
                    XCTAssertLessThan(position, 16, "known \(known)")
                    continue
                }
                XCTAssertTrue((-0.01...8.01).contains((place - position) / beat), "known \(known): \(position), not \(place)")
            }
        }
    }

    func testASongMovedDuringTheCountdownOfMixNowComesInAtItsNewPlace() async throws {
        let rig = Rig(settings: settings())
        _ = setUp(rig)
        XCTAssertTrue(start(rig).started)
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        XCTAssertTrue(rig.host.incomingStartPositions.isEmpty, "the song still waits")
        let beat = 60.0 / 126
        let place = 0.31 + 96 * beat
        rig.host.decks[.b]?.position = place
        rig.host.chosenStarts[.b] = place
        let started = await rig.run(timeout: 60) { !rig.host.incomingStartPositions.isEmpty }
        XCTAssertTrue(started)
        let position = try XCTUnwrap(rig.host.incomingStartPositions.first?.position)
        XCTAssertTrue((-0.01...8.01).contains((place - position) / beat), "\(position), not \(place)")
        XCTAssertEqual(try XCTUnwrap(rig.controller.plannedEntry).seconds, place, accuracy: 0.01)
    }

    func testMixNowInTheLastSecondsStillStartsTheSongWhereTheUserPutIt() async throws {
        for place in [nil, 42.0] {
            let rig = Rig(settings: settings())
            _ = setUp(rig, position: 196.5)   // 3.5 s are left of a 200 s song
            if let place {
                rig.host.decks[.b]?.position = place
                rig.host.chosenStarts[.b] = place
            }
            XCTAssertTrue(start(rig).started)
            let started = await rig.run(timeout: 20) { !rig.host.incomingStartPositions.isEmpty }
            XCTAssertTrue(started)
            XCTAssertEqual(rig.host.armRecords.last?.recipe.kind, .quickCut)
            XCTAssertEqual(try XCTUnwrap(rig.host.incomingStartPositions.first?.position), place ?? 0, accuracy: 0.05)
        }
    }

    func testMixNowHonorsTheSelectedStyle() async throws {
        for (style, expected) in [(TransitionStyle.crossfade, TransitionKind.crossfade), (.cut, .quickCut), (.classic, .eqBlend)] {
            let rig = Rig(settings: settings(style))
            _ = setUp(rig)
            let (started, box) = start(rig)
            XCTAssertTrue(started)
            let done = await rig.run(timeout: 200) { box.outcome != nil }
            XCTAssertTrue(done, "\(style): \(rig.host.log.suffix(8))")
            XCTAssertEqual(box.outcome, .completed, "\(style)")
            let arm = try XCTUnwrap(rig.host.armRecords.first, "\(style)")
            XCTAssertEqual(arm.recipe.kind, expected, "\(style)")
            if style == .crossfade {
                XCTAssertFalse(arm.recipe.requiresBeatMatch)
                XCTAssertEqual(arm.recipe.tempo.incomingRate, 1.0)
                XCTAssertEqual(arm.recipe.lengthBeats, min(32, rig.controller.settings.preferredLengthBeats), "the chosen length (crossfades are 8...32 beats)")
                // Native rate: the incoming deck is never re-pitched.
                XCTAssertEqual(rig.host.playbackRate(.b), 1.0, accuracy: 1e-9)
            }
            XCTAssertEqual(rig.fakeQueue.played, [])
            XCTAssertTrue(rig.host.isPlaying(.b))
            XCTAssertFalse(rig.host.isPlaying(.a))
            XCTAssertEqual(rig.controller.phase, .off)
        }
    }

    func testMixNowWithoutAnalysisFallsBackToAnHonestCrossfade() async throws {
        let rig = Rig(settings: settings(.smart))
        _ = setUp(rig, withAnalysis: false)
        rig.controller.mixNowAnalysisWaitSeconds = 0
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        let done = await rig.run(timeout: 200) { box.outcome != nil }
        XCTAssertTrue(done, "log: \(rig.host.log.suffix(10))")
        XCTAssertEqual(box.outcome, .completed)
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertEqual(arm.recipe.kind, .crossfade, "no confident grid: a plain crossfade")
        XCTAssertFalse(arm.recipe.requiresBeatMatch)
        XCTAssertFalse(rig.host.isPlaying(.a))
        XCTAssertTrue(rig.host.isPlaying(.b))
        XCTAssertEqual(rig.fakeQueue.played, [])
    }

    func testMixNowIntoAnExclusiveServiceNeverOverlaps() async throws {
        let rig = Rig(settings: settings(.crossfade))
        let a = rig.addStream("SpotOut", service: .spotify, trackID: "4uLU6hMCjMI75M1A2tKUQC", duration: 200,
                              analysis: makeAnalysis(bpm: 128, key: "8A", source: .live))
        let b = rig.addStream("SpotIn", service: .spotify, trackID: "7ouMYWpwJ422jRcDASZB7P", duration: 200,
                              analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 64, source: .live))
        rig.host.put(a, on: .a, position: 60, playing: true)
        rig.host.put(b, on: .b)
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        let done = await rig.run(timeout: 300) { box.outcome != nil }
        XCTAssertTrue(done, "log: \(rig.host.log.suffix(10))")
        XCTAssertEqual(box.outcome, .completed)
        let arm = try XCTUnwrap(rig.host.armRecords.first)
        XCTAssertTrue([.quickCut, .echoOut].contains(arm.recipe.kind), "the Crossfade style gives way to the no-overlap rule: \(arm.recipe.kind)")
        let pauseA = try XCTUnwrap(rig.host.log.firstIndex(of: "setPlaying A false"))
        let playB = try XCTUnwrap(rig.host.log.firstIndex(of: "setPlaying B true"))
        XCTAssertLessThan(pauseA, playB, "the outgoing stops when the incoming starts")
        XCTAssertEqual(rig.fakeQueue.played, [])
        XCTAssertEqual(rig.controller.phase, .off)
    }

    // MARK: Refusals, cancel, interruption

    func testMixNowIsRefusedWhenItCannotRun() async throws {
        // Nothing playing.
        do {
            let rig = Rig()
            let a = rig.add("Alpha", analysis: makeAnalysis())
            let b = rig.add("Bravo", analysis: makeAnalysis())
            rig.host.put(a, on: .a, position: 10)
            rig.host.put(b, on: .b)
            XCTAssertFalse(rig.controller.canMixLoadedNow)
            let (started, box) = start(rig)
            XCTAssertFalse(started)
            XCTAssertNil(box.outcome)
            XCTAssertFalse(rig.controller.isMixingOnce)
        }
        // Both playing (a manual mix).
        do {
            let rig = Rig()
            let (_, b, _) = setUp(rig)
            rig.host.put(b, on: .b, position: 5, playing: true)
            XCTAssertFalse(start(rig).started)
        }
        // Idle deck empty.
        do {
            let rig = Rig()
            let a = rig.add("Alpha", analysis: makeAnalysis())
            rig.host.put(a, on: .a, position: 10, playing: true)
            XCTAssertFalse(rig.controller.canMixLoadedNow)
            XCTAssertFalse(start(rig).started)
        }
        // Autopilot on: that is what skip is for.
        do {
            let rig = Rig()
            _ = setUp(rig)
            rig.controller.start()
            XCTAssertFalse(rig.controller.canMixLoadedNow)
            XCTAssertFalse(start(rig).started)
        }
    }

    func testCancelMixNowHoldsValuesRestoresTheCurveAndReportsCancelled() async throws {
        let rig = Rig(settings: settings())
        _ = setUp(rig)
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        rig.controller.cancelMixNow()
        XCTAssertEqual(box.outcome, .cancelled)
        XCTAssertFalse(rig.controller.isMixingOnce)
        XCTAssertNil(rig.controller.mixNowPhase)
        XCTAssertTrue(rig.host.log.contains("cancelTransition"))
        await rig.pump()
        XCTAssertEqual(rig.host.log.last(where: { $0 == "restore" || $0 == "adopt" }), "restore", "the curve is handed back")
        for _ in 0..<40 { await rig.step(0.1) }
        XCTAssertEqual(rig.host.armRecords.count, 1, "nothing is armed again")
        XCTAssertEqual(rig.controller.phase, .off)
    }

    func testPausingTheOutgoingBeforeTheMixEndsItWithoutTouchingAnything() async throws {
        let rig = Rig(settings: settings())
        _ = setUp(rig)
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        rig.host.decks[.a]?.playing = false      // the user pauses the playing deck before anything armed
        await rig.step(0.1)
        guard case .failed(let reason)? = box.outcome else { return XCTFail("\(String(describing: box.outcome))") }
        XCTAssertTrue(reason.contains("paused"), reason)
        XCTAssertTrue(rig.host.armRecords.isEmpty)
        XCTAssertFalse(rig.controller.isMixingOnce)
        XCTAssertEqual(rig.fakeQueue.played, [])
    }

    func testReplacingTheIncomingTrackEndsTheMixBeforeItArms() async throws {
        let rig = Rig(settings: settings())
        let (_, _, c) = setUp(rig)
        rig.controller.skipLeadSeconds = 20
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        rig.host.put(c, on: .b)                  // another track is loaded on the idle deck
        await rig.step(0.1)
        guard case .failed(let reason)? = box.outcome else { return XCTFail("\(String(describing: box.outcome))") }
        XCTAssertTrue(reason.contains("changed"), reason)
        XCTAssertTrue(rig.host.armRecords.isEmpty)
    }

    func testStartingTheAutopilotCancelsARunningMixNow() async throws {
        let rig = Rig(settings: settings())
        _ = setUp(rig)
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        rig.controller.start()
        XCTAssertEqual(box.outcome, .cancelled)
        XCTAssertTrue(rig.controller.isEnabled)
        XCTAssertFalse(rig.controller.isMixingOnce)
        rig.controller.stop()
        XCTAssertEqual(rig.controller.phase, .off)
    }

    func testStopCancelsARunningMixNow() async throws {
        let rig = Rig(settings: settings())
        _ = setUp(rig)
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        rig.controller.stop()
        XCTAssertEqual(box.outcome, .cancelled)
        XCTAssertFalse(rig.controller.isMixingOnce)
    }

    func testTheOutgoingEndingBeforeTheMixStartsTheIncomingInsteadOfLeavingDeadAir() async throws {
        let rig = Rig(settings: settings())
        let (_, _, _) = setUp(rig, position: 199.9)
        // The track is over before anything could arm: simulate the end and tick.
        rig.controller.skipLeadSeconds = 1000
        let (started, box) = start(rig)
        XCTAssertTrue(started)
        rig.host.decks[.a]?.position = 200
        rig.host.decks[.a]?.playing = false
        await rig.step(0.1)
        XCTAssertEqual(box.outcome, .completed)
        XCTAssertTrue(rig.host.isPlaying(.b), "no dead air")
        XCTAssertEqual(rig.fakeQueue.played, [])
    }
}
