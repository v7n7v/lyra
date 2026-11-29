import XCTest
@testable import LyraCore

// AI DJ (M8, B4): the selector honours advice inside the constraints, the new moments are valid recipes on the audio
// clock, and the Autopilot re-plans (before arming, never after) when advice arrives late.

private func pairTrack(_ id: String, _ analysis: TrackAnalysis?, duration: Double = 300) -> PlannerTrack {
    PlannerTrack(id: id, title: "Track \(id)", artist: "Artist \(id)", durationSeconds: duration, analysis: analysis)
}

private func lane(_ recipe: TransitionRecipe, _ target: AutomationTarget) -> AutomationLane? {
    recipe.lanes.first { $0.target == target }
}

private func advice(_ kinds: [TransitionKind], min: Double? = nil, max: Double? = nil, intensity: Double = 0.5,
                    moment: TransitionMoment? = nil, reason: String = "test reason") -> TransitionAdvice {
    TransitionAdvice(preferredKinds: kinds, minLengthBeats: min, maxLengthBeats: max, intensity: intensity,
                     moment: moment, reason: reason)
}

final class TransitionAdviceSelectorTests: XCTestCase {
    /// Compatible keys, close tempos, both grids steady: the selector alone would blend.
    private func blendablePair(outEnergy: Double = 6, inEnergy: Double = 6) -> (PlannerTrack, PlannerTrack) {
        (pairTrack("o", makeAnalysis(bpm: 128, key: "8A", energy: outEnergy)),
         pairTrack("i", makeAnalysis(bpm: 128.5, key: "9A", energy: inEnergy)))
    }

    // MARK: nil advice is today's behaviour

    func testNilAdviceIsExactlyTheDefault() {
        let (o, i) = blendablePair()
        for style in [TransitionStyle.smart, .classic, .variety, .crossfade, .cut] {
            let plain = TransitionSelector.plan(from: o, to: i, style: style)
            let withNil = TransitionSelector.plan(from: o, to: i, style: style, advice: nil)
            XCTAssertEqual(plain, withNil, "\(style)")
            XCTAssertNil(plain.choice.moment)
            XCTAssertNil(plain.recipe.moment)
            XCTAssertFalse(plain.choice.reason.hasPrefix("AI DJ"))
        }
    }

    // MARK: honoured

    func testAdvicePicksTheFirstPreferredKindThatIsAllowed() {
        let (o, i) = blendablePair()
        let choice = TransitionSelector.choose(from: o, to: i, style: .smart,
                                               advice: advice([.filterSweep, .eqBlend], reason: "sweep it"))
        XCTAssertEqual(choice.kind, .filterSweep)
        XCTAssertEqual(choice.reason, "AI DJ: sweep it")
        let second = TransitionSelector.choose(from: o, to: i, style: .smart, advice: advice([.spinback, .reverbWash, .echoOut]))
        XCTAssertEqual(second.kind, .echoOut, "spinback and reverb wash are not candidates for this pair; echo out is")
    }

    func testAdviceLengthIsClampedAndNormalised() {
        let (o, i) = blendablePair()
        let short = TransitionSelector.choose(from: o, to: i, style: .smart, advice: advice([.eqBlend], min: 8, max: 8))
        XCTAssertEqual(short.kind, .eqBlend)
        XCTAssertEqual(short.lengthBeats, 8)
        let odd = TransitionSelector.choose(from: o, to: i, style: .smart, advice: advice([.eqBlend], min: 9, max: 13))
        XCTAssertEqual(odd.lengthBeats.truncatingRemainder(dividingBy: 4), 0, "normalised to whole bars: \(odd.lengthBeats)")
        XCTAssertEqual(odd.lengthBeats, RecipeFactory.layout(kind: .eqBlend, lengthBeats: odd.lengthBeats).lengthBeats)
        XCTAssertLessThanOrEqual(odd.lengthBeats, 16)
    }

    func testAdviceNeverLengthensABlendBeyondTheUsersLimit() {
        let (o, i) = blendablePair()
        var constraints = TransitionConstraints()
        constraints.maxLengthBeats = 16
        let c = TransitionSelector.choose(from: o, to: i, style: .smart, constraints: constraints,
                                          advice: advice([.eqBlend], min: 64, max: 64))
        XCTAssertEqual(c.kind, .eqBlend)
        XCTAssertLessThanOrEqual(c.lengthBeats, 16)
    }

    func testPlanWithAdviceStillPassesTheValidator() {
        let (o, i) = blendablePair()
        for kinds: [TransitionKind] in [[.eqBlend], [.filterSweep], [.echoOut], [.riserBuild, .echoOut], [.loopRoll], [.crossfade, .echoOut]] {
            let plan = TransitionSelector.plan(from: o, to: i, style: .smart, advice: advice(kinds))
            XCTAssertTrue(plan.issues.isEmpty, "\(kinds): \(plan.issues)")
        }
    }

    func testAdviceCarriesMomentAndIntensityIntoTheChoice() {
        let (o, i) = blendablePair()
        let c = TransitionSelector.choose(from: o, to: i, style: .smart,
                                          advice: advice([.echoOut], intensity: 0.9, moment: .echoFreeze))
        XCTAssertEqual(c.moment, .echoFreeze)
        XCTAssertEqual(c.intensity, 0.9, accuracy: 1e-9)
        // A blend can't carry a moment: it is dropped, the blend stays.
        let blend = TransitionSelector.choose(from: o, to: i, style: .smart, advice: advice([.eqBlend], moment: .dropSwap))
        XCTAssertEqual(blend.kind, .eqBlend)
        XCTAssertNil(blend.moment)
    }

    // MARK: ignored when forbidden

    func testNoOverlapForbidsBlendsEvenWhenAdvised() {
        let (o, i) = blendablePair()
        var constraints = TransitionConstraints()
        constraints.noOverlap = true
        let plain = TransitionSelector.choose(from: o, to: i, style: .smart, constraints: constraints)
        let ignored = TransitionSelector.choose(from: o, to: i, style: .smart, constraints: constraints,
                                                advice: advice([.eqBlend, .filterSweep, .crossfade], moment: .dropSwap))
        XCTAssertEqual(ignored, plain, "nothing advised is allowed: exactly the choice without advice")
        XCTAssertNil(ignored.moment)
        let honoured = TransitionSelector.choose(from: o, to: i, style: .smart, constraints: constraints,
                                                 advice: advice([.eqBlend, .echoOut]))
        XCTAssertEqual(honoured.kind, .echoOut, "the first ALLOWED kind wins")
        let plan = TransitionSelector.plan(from: o, to: i, style: .smart, constraints: constraints, advice: advice([.eqBlend, .crossfade]))
        XCTAssertTrue(TransitionSelector.allowsNoOverlap(plan.choice.kind), "\(plan.choice.kind)")
    }

    func testHoldNativeForbidsBlendsAcrossATempoGap() {
        // A 1.5 % gap can't be blended when no track may change tempo.
        let o = pairTrack("o", makeAnalysis(bpm: 128, key: "8A"))
        let i = pairTrack("i", makeAnalysis(bpm: 129.9, key: "8A"))
        var constraints = TransitionConstraints()
        constraints.tempoMode = .holdNative
        let plain = TransitionSelector.choose(from: o, to: i, style: .smart, constraints: constraints)
        let ignored = TransitionSelector.choose(from: o, to: i, style: .smart, constraints: constraints,
                                                advice: advice([.eqBlend, .tempoRampBlend, .filterSweep]))
        XCTAssertEqual(ignored, plain)
        XCTAssertFalse(TransitionSelector.isBlend(ignored.kind))
    }

    func testLowGridConfidenceForbidsBeatMatchedKinds() {
        let o = pairTrack("o", makeAnalysis(bpm: 128, key: "8A", confidence: 0.2))
        let i = pairTrack("i", makeAnalysis(bpm: 128, key: "8A"))
        let plain = TransitionSelector.choose(from: o, to: i, style: .smart)
        let ignored = TransitionSelector.choose(from: o, to: i, style: .smart,
                                                advice: advice([.eqBlend, .filterSweep, .tempoRampBlend]))
        XCTAssertEqual(ignored, plain)
        XCTAssertFalse(TransitionSelector.isBlend(ignored.kind))
        // But a kind the selector does offer without a grid is honoured.
        let honoured = TransitionSelector.choose(from: o, to: i, style: .smart, advice: advice([.eqBlend, .echoOut]))
        XCTAssertEqual(honoured.kind, .echoOut)
    }

    func testAdviceWithOnlyForbiddenKindsKeepsTheReasonOfTheNormalChoice() {
        let (o, i) = blendablePair()
        var constraints = TransitionConstraints()
        constraints.noOverlap = true
        let c = TransitionSelector.choose(from: o, to: i, style: .smart, constraints: constraints, advice: advice([.eqBlend]))
        XCTAssertFalse(c.reason.hasPrefix("AI DJ"), c.reason)
    }

    func testEmptyReasonFallsBackToTheCandidateReason() {
        let (o, i) = blendablePair()
        let c = TransitionSelector.choose(from: o, to: i, style: .smart, advice: advice([.eqBlend], reason: ""))
        XCTAssertTrue(c.reason.hasPrefix("AI DJ: "))
        XCTAssertGreaterThan(c.reason.count, "AI DJ: ".count)
    }

    // MARK: stream brake substitution

    func testBrakeCutBecomesEchoFreezeForAStreamOutgoing() {
        let a = advice([.echoOut], moment: .brakeCut)
        XCTAssertEqual(a.substitutingUnavailableMoments(outgoingIsLocal: true).moment, .brakeCut)
        XCTAssertEqual(a.substitutingUnavailableMoments(outgoingIsLocal: false).moment, .echoFreeze)
        let other = advice([.echoOut], moment: .dropSwap)
        XCTAssertEqual(other.substitutingUnavailableMoments(outgoingIsLocal: false), other)
        XCTAssertNil(advice([.echoOut]).substitutingUnavailableMoments(outgoingIsLocal: false).moment)
    }
}

// MARK: - Moments

final class TransitionMomentRecipeTests: XCTestCase {
    private let bases: [(TransitionKind, Double)] = [(.echoOut, 16), (.echoOut, 8), (.loopRoll, 10), (.riserBuild, 10),
                                                      (.riserBuild, 16), (.reverbWash, 16), (.spinback, 8)]

    func testEveryMomentOnEverySlamBaseValidates() {
        for moment in TransitionMoment.allCases {
            for (kind, length) in bases {
                for intensity in [0.0, 0.5, 1.0] {
                    for variant in 0...1 {
                        for phrase in [0, 8, 32] {
                            let recipe = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: length,
                                                                          incomingPhraseStartBeat: phrase, variant: variant,
                                                                          moment: moment, intensity: intensity))
                            let issues = RecipeValidator.validate(recipe)
                            XCTAssertTrue(issues.isEmpty, "\(moment) on \(kind) \(length) i=\(intensity) v=\(variant) p=\(phrase): \(issues)")
                            XCTAssertEqual(recipe.moment, moment)
                            XCTAssertEqual(recipe.kind, kind)
                            XCTAssertFalse(recipe.requiresBeatMatch)
                        }
                    }
                }
            }
        }
    }

    func testMomentsAreIgnoredOnBlendsCutsAndCrossfades() {
        for kind in [TransitionKind.eqBlend, .filterSweep, .tempoRampBlend, .quickCut, .crossfade] {
            let plain = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: 16, incomingPhraseStartBeat: 32))
            let decorated = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                             moment: .dropSwap, intensity: 1))
            XCTAssertEqual(plain, decorated, "\(kind) must not change")
            XCTAssertNil(decorated.moment)
        }
    }

    func testNoMomentIsByteForByteTheOldRecipe() {
        for (kind, length) in bases {
            let a = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: length, incomingPhraseStartBeat: 32))
            let b = RecipeFactory.make(RecipeRequest(kind: kind, lengthBeats: length, incomingPhraseStartBeat: 32, moment: nil, intensity: 1))
            XCTAssertEqual(a, b)
            XCTAssertNil(a.moment)
        }
    }

    #if os(Windows)
    func testDropSwapLanes() async throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                 moment: .dropSwap, intensity: 1))
        let drop = RecipeFactory.layout(kind: .echoOut, lengthBeats: 16).audibleEntryBeat
        // Outgoing low EQ steps to 0 a beat before the incoming entry.
        let low = try XCTUnwrap(lane(r, .eqLow(.outgoing)))
        let kill = try XCTUnwrap(low.points.first { $0.value == 0 })
        XCTAssertEqual(kill.beat, drop - 1, accuracy: 1e-9)
        XCTAssertEqual(kill.curve, .step)
        // A noise riser over the last 4...8 beats, off on the drop.
        let on = try XCTUnwrap(r.fxEvents.first { $0.mode == .noiseSweep && $0.enabled })
        XCTAssertGreaterThanOrEqual(drop - on.beat, 4)
        XCTAssertLessThanOrEqual(drop - on.beat, 8)
        XCTAssertTrue(r.fxEvents.contains { $0.beat == drop && !$0.enabled && $0.role == .outgoing })
        // The incoming bass is held back until the drop beat, then fully back.
        let inLow = try XCTUnwrap(lane(r, .eqLow(.incoming)))
        let before = AutomationEvaluator.value(of: inLow, at: drop - 0.6, baseline: 1)
        let at = AutomationEvaluator.value(of: inLow, at: drop, baseline: 1)
        XCTAssertEqual(before, 0, accuracy: 1e-6)
        XCTAssertEqual(at, 1, accuracy: 1e-6)
        XCTAssertTrue(r.summary.contains("drop swap"), r.summary)
    }
    #else
    func testDropSwapLanes() throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                 moment: .dropSwap, intensity: 1))
        let drop = RecipeFactory.layout(kind: .echoOut, lengthBeats: 16).audibleEntryBeat
        // Outgoing low EQ steps to 0 a beat before the incoming entry.
        let low = try XCTUnwrap(lane(r, .eqLow(.outgoing)))
        let kill = try XCTUnwrap(low.points.first { $0.value == 0 })
        XCTAssertEqual(kill.beat, drop - 1, accuracy: 1e-9)
        XCTAssertEqual(kill.curve, .step)
        // A noise riser over the last 4...8 beats, off on the drop.
        let on = try XCTUnwrap(r.fxEvents.first { $0.mode == .noiseSweep && $0.enabled })
        XCTAssertGreaterThanOrEqual(drop - on.beat, 4)
        XCTAssertLessThanOrEqual(drop - on.beat, 8)
        XCTAssertTrue(r.fxEvents.contains { $0.beat == drop && !$0.enabled && $0.role == .outgoing })
        // The incoming bass is held back until the drop beat, then fully back.
        let inLow = try XCTUnwrap(lane(r, .eqLow(.incoming)))
        let before = AutomationEvaluator.value(of: inLow, at: drop - 0.6, baseline: 1)
        let at = AutomationEvaluator.value(of: inLow, at: drop, baseline: 1)
        XCTAssertEqual(before, 0, accuracy: 1e-6)
        XCTAssertEqual(at, 1, accuracy: 1e-6)
        XCTAssertTrue(r.summary.contains("drop swap"), r.summary)
    }
    #endif

    #if os(Windows)
    func testDropSwapRiserScalesWithIntensity() async throws {
        func run(_ i: Double) -> Double {
            let r = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32, moment: .dropSwap, intensity: i))
            let on = r.fxEvents.first { $0.mode == .noiseSweep && $0.enabled }!
            return RecipeFactory.layout(kind: .echoOut, lengthBeats: 16).audibleEntryBeat - on.beat
        }
        XCTAssertEqual(run(0), 4)
        XCTAssertEqual(run(1), 8)
        XCTAssertLessThan(run(0.2), run(0.9))
    }
    #else
    func testDropSwapRiserScalesWithIntensity() throws {
        func run(_ i: Double) -> Double {
            let r = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32, moment: .dropSwap, intensity: i))
            let on = r.fxEvents.first { $0.mode == .noiseSweep && $0.enabled }!
            return RecipeFactory.layout(kind: .echoOut, lengthBeats: 16).audibleEntryBeat - on.beat
        }
        XCTAssertEqual(run(0), 4)
        XCTAssertEqual(run(1), 8)
        XCTAssertLessThan(run(0.2), run(0.9))
    }
    #endif

    #if os(Windows)
    func testEchoFreezeLanes() async throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                 moment: .echoFreeze, intensity: 1))
        let drop = RecipeFactory.layout(kind: .echoOut, lengthBeats: 16).audibleEntryBeat
        let on = try XCTUnwrap(r.fxEvents.first { $0.enabled && $0.role == .outgoing })
        XCTAssertEqual(on.beat, drop - 1, accuracy: 1e-9, "the echo engages on the outgoing's last beat")
        XCTAssertTrue(on.mode == .tapeDelay || on.mode == .echoOut)
        let wet = try XCTUnwrap(lane(r, .fxWet(.outgoing)))
        XCTAssertEqual(AutomationEvaluator.value(of: wet, at: drop, baseline: 0), 1.0, accuracy: 1e-6, "fully wet at intensity 1")
        let incomingFader = try XCTUnwrap(lane(r, .channelFader(.incoming)))
        XCTAssertEqual(AutomationEvaluator.value(of: incomingFader, at: drop, baseline: 0), 1, accuracy: 1e-6, "then the incoming on the one")
        // The echo rings on after the cut.
        XCTAssertGreaterThan(AutomationEvaluator.value(of: wet, at: drop + 1, baseline: 0), 0.5)
        // Variants alternate the flavour.
        let other = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32, variant: 1, moment: .echoFreeze))
        XCTAssertNotEqual(r.fxEvents.first { $0.enabled }?.mode, other.fxEvents.first { $0.enabled }?.mode)
    }
    #else
    func testEchoFreezeLanes() throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                 moment: .echoFreeze, intensity: 1))
        let drop = RecipeFactory.layout(kind: .echoOut, lengthBeats: 16).audibleEntryBeat
        let on = try XCTUnwrap(r.fxEvents.first { $0.enabled && $0.role == .outgoing })
        XCTAssertEqual(on.beat, drop - 1, accuracy: 1e-9, "the echo engages on the outgoing's last beat")
        XCTAssertTrue(on.mode == .tapeDelay || on.mode == .echoOut)
        let wet = try XCTUnwrap(lane(r, .fxWet(.outgoing)))
        XCTAssertEqual(AutomationEvaluator.value(of: wet, at: drop, baseline: 0), 1.0, accuracy: 1e-6, "fully wet at intensity 1")
        let incomingFader = try XCTUnwrap(lane(r, .channelFader(.incoming)))
        XCTAssertEqual(AutomationEvaluator.value(of: incomingFader, at: drop, baseline: 0), 1, accuracy: 1e-6, "then the incoming on the one")
        // The echo rings on after the cut.
        XCTAssertGreaterThan(AutomationEvaluator.value(of: wet, at: drop + 1, baseline: 0), 0.5)
        // Variants alternate the flavour.
        let other = RecipeFactory.make(RecipeRequest(kind: .echoOut, lengthBeats: 16, incomingPhraseStartBeat: 32, variant: 1, moment: .echoFreeze))
        XCTAssertNotEqual(r.fxEvents.first { $0.enabled }?.mode, other.fxEvents.first { $0.enabled }?.mode)
    }
    #endif

    #if os(Windows)
    func testBrakeCutLanes() async throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .spinback, lengthBeats: 8, incomingPhraseStartBeat: 32,
                                                 moment: .brakeCut, intensity: 1))
        let drop = RecipeFactory.layout(kind: .spinback, lengthBeats: 8).audibleEntryBeat
        let rate = try XCTUnwrap(lane(r, .playbackRate(.outgoing)))
        let first = try XCTUnwrap(rate.points.first)
        XCTAssertEqual(drop - first.beat, 2, accuracy: 1e-9, "a two-beat brake at full intensity")
        XCTAssertLessThan(AutomationEvaluator.value(of: rate, at: drop - 0.11, baseline: 1), 0.3)
        let short = RecipeFactory.make(RecipeRequest(kind: .spinback, lengthBeats: 8, incomingPhraseStartBeat: 32, moment: .brakeCut, intensity: 0))
        XCTAssertEqual(drop - (lane(short, .playbackRate(.outgoing))?.points.first?.beat ?? 0), 1, accuracy: 1e-9)
        // Then a cut: the outgoing is silent on the drop and the incoming is up.
        XCTAssertEqual(AutomationEvaluator.value(of: try XCTUnwrap(lane(r, .channelFader(.outgoing))), at: drop, baseline: 1), 0, accuracy: 1e-6)
        XCTAssertEqual(AutomationEvaluator.value(of: try XCTUnwrap(lane(r, .channelFader(.incoming))), at: drop, baseline: 0), 1, accuracy: 1e-6)
        XCTAssertNil(lane(r, .fxWet(.outgoing)), "a brake cut uses no effect")
        XCTAssertTrue(r.fxEvents.isEmpty)
    }
    #else
    func testBrakeCutLanes() throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .spinback, lengthBeats: 8, incomingPhraseStartBeat: 32,
                                                 moment: .brakeCut, intensity: 1))
        let drop = RecipeFactory.layout(kind: .spinback, lengthBeats: 8).audibleEntryBeat
        let rate = try XCTUnwrap(lane(r, .playbackRate(.outgoing)))
        let first = try XCTUnwrap(rate.points.first)
        XCTAssertEqual(drop - first.beat, 2, accuracy: 1e-9, "a two-beat brake at full intensity")
        XCTAssertLessThan(AutomationEvaluator.value(of: rate, at: drop - 0.11, baseline: 1), 0.3)
        let short = RecipeFactory.make(RecipeRequest(kind: .spinback, lengthBeats: 8, incomingPhraseStartBeat: 32, moment: .brakeCut, intensity: 0))
        XCTAssertEqual(drop - (lane(short, .playbackRate(.outgoing))?.points.first?.beat ?? 0), 1, accuracy: 1e-9)
        // Then a cut: the outgoing is silent on the drop and the incoming is up.
        XCTAssertEqual(AutomationEvaluator.value(of: try XCTUnwrap(lane(r, .channelFader(.outgoing))), at: drop, baseline: 1), 0, accuracy: 1e-6)
        XCTAssertEqual(AutomationEvaluator.value(of: try XCTUnwrap(lane(r, .channelFader(.incoming))), at: drop, baseline: 0), 1, accuracy: 1e-6)
        XCTAssertNil(lane(r, .fxWet(.outgoing)), "a brake cut uses no effect")
        XCTAssertTrue(r.fxEvents.isEmpty)
    }
    #endif

    #if os(Windows)
    func testFilterBuildLanes() async throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .riserBuild, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                 moment: .filterBuild, intensity: 1))
        let layout = RecipeFactory.layout(kind: .riserBuild, lengthBeats: 16)
        let drop = layout.audibleEntryBeat
        let filter = try XCTUnwrap(lane(r, .filter(.outgoing)))
        XCTAssertEqual(AutomationEvaluator.value(of: filter, at: drop - 0.25, baseline: 0), 0.8, accuracy: 1e-6, "high-pass to +0.8")
        XCTAssertEqual(try XCTUnwrap(filter.points.first).beat, drop - min(drop, 8), accuracy: 1e-9, "over up to eight beats")
        let on = try XCTUnwrap(r.fxEvents.first { $0.mode == .noiseSweep && $0.enabled })
        XCTAssertEqual(on.beat, try XCTUnwrap(filter.points.first).beat, accuracy: 1e-9)
        XCTAssertTrue(r.fxEvents.contains { $0.beat == drop && !$0.enabled })
        XCTAssertEqual(AutomationEvaluator.value(of: try XCTUnwrap(lane(r, .channelFader(.incoming))), at: drop, baseline: 0), 1, accuracy: 1e-6)
    }
    #else
    func testFilterBuildLanes() throws {
        let r = RecipeFactory.make(RecipeRequest(kind: .riserBuild, lengthBeats: 16, incomingPhraseStartBeat: 32,
                                                 moment: .filterBuild, intensity: 1))
        let layout = RecipeFactory.layout(kind: .riserBuild, lengthBeats: 16)
        let drop = layout.audibleEntryBeat
        let filter = try XCTUnwrap(lane(r, .filter(.outgoing)))
        XCTAssertEqual(AutomationEvaluator.value(of: filter, at: drop - 0.25, baseline: 0), 0.8, accuracy: 1e-6, "high-pass to +0.8")
        XCTAssertEqual(try XCTUnwrap(filter.points.first).beat, drop - min(drop, 8), accuracy: 1e-9, "over up to eight beats")
        let on = try XCTUnwrap(r.fxEvents.first { $0.mode == .noiseSweep && $0.enabled })
        XCTAssertEqual(on.beat, try XCTUnwrap(filter.points.first).beat, accuracy: 1e-9)
        XCTAssertTrue(r.fxEvents.contains { $0.beat == drop && !$0.enabled })
        XCTAssertEqual(AutomationEvaluator.value(of: try XCTUnwrap(lane(r, .channelFader(.incoming))), at: drop, baseline: 0), 1, accuracy: 1e-6)
    }
    #endif

    // MARK: Through the selector

    func testMomentPlansPassTheValidatorEndToEnd() {
        let o = pairTrack("o", makeAnalysis(bpm: 128, key: "8A"))
        let i = pairTrack("i", makeAnalysis(bpm: 128.5, key: "9A"))
        for moment in TransitionMoment.allCases {
            for kinds: [TransitionKind] in [[.echoOut], [.riserBuild, .echoOut], [.loopRoll]] {
                let plan = TransitionSelector.plan(from: o, to: i, style: .smart, advice: advice(kinds, intensity: 0.8, moment: moment))
                XCTAssertTrue(plan.issues.isEmpty, "\(moment) \(kinds): \(plan.issues)")
                XCTAssertEqual(plan.recipe.moment, plan.choice.moment)
                if plan.choice.kind == kinds[0] { XCTAssertEqual(plan.recipe.moment, moment, "\(moment) \(kinds)") }
            }
        }
    }

    func testMomentsWorkWithoutGridsAndUnderNoOverlap() {
        let o = pairTrack("o", nil)
        let i = pairTrack("i", nil)
        var constraints = TransitionConstraints()
        constraints.noOverlap = true
        for moment in TransitionMoment.allCases {
            let plan = TransitionSelector.plan(from: o, to: i, style: .smart, constraints: constraints,
                                               advice: advice([.echoOut], moment: moment))
            XCTAssertTrue(plan.issues.isEmpty, "\(moment): \(plan.issues)")
            XCTAssertTrue(TransitionSelector.allowsNoOverlap(plan.choice.kind))
        }
    }
}

// MARK: - Autopilot: advice in the plan key

@MainActor
private final class StubAdvisor: AutopilotTransitionAdvisor {
    var current: TransitionAdvice?
    private(set) var calls = 0
    func advice(outgoing: QueueItem, incoming: QueueItem) -> TransitionAdvice? {
        calls += 1
        return current
    }
}

@MainActor
final class AutopilotAdviceKeyTests: XCTestCase {
    private func smartRig() -> Rig {
        var settings = AutopilotSettings()
        settings.style = .smart
        let rig = Rig(settings: settings)
        _ = rig.add("Alpha", duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A", loudness: -8))
        _ = rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32, loudness: -13))
        return rig
    }

    func testNoAdvisorIsTodaysBehaviour() async throws {
        let rig = smartRig()
        await rig.startAndPlayFirst()
        let summary = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertTrue(summary.hasPrefix("32-beat EQ blend"), summary)
    }

    func testAdviceArrivingAfterThePlanWasCachedReplansBeforeArming() async throws {
        let rig = smartRig()
        let advisor = StubAdvisor()
        rig.controller.transitionAdvisor = advisor
        await rig.startAndPlayFirst()
        let before = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertTrue(before.hasPrefix("32-beat EQ blend"), "no advice yet: \(before)")

        advisor.current = advice([.echoOut], reason: "ease out")
        await rig.step(0.1)
        let after = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertTrue(after.contains("echo out"), "the cached plan was rebuilt with the advice: \(after)")

        // Changed advice re-plans again (the key holds the advice itself).
        advisor.current = advice([.echoOut], moment: .dropSwap)
        await rig.step(0.1)
        let third = try XCTUnwrap(rig.controller.planSummary)
        XCTAssertTrue(third.contains("drop swap"), third)
    }

    func testAdviceArrivingAfterArmingNeverReplans() async throws {
        let rig = smartRig()
        let advisor = StubAdvisor()
        rig.controller.transitionAdvisor = advisor
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        let armedKind = try XCTUnwrap(rig.host.armRecords.last?.recipe.kind)
        XCTAssertEqual(armedKind, .eqBlend)

        advisor.current = advice([.echoOut], reason: "too late")
        for _ in 0..<5 { await rig.step(0.1) }
        XCTAssertEqual(rig.host.armRecords.count, 1, "no re-arm")
        XCTAssertFalse(rig.host.log.contains("cancelTransition"), "the armed transition is left alone: \(rig.host.log.suffix(6))")
        let finished = await rig.run(timeout: 200) { rig.host.log.contains("scheduler finished") }
        XCTAssertTrue(finished)
        XCTAssertEqual(rig.host.beat0Records.count, 1)
    }

    func testAdviceIsHonouredEndToEnd() async throws {
        let rig = smartRig()
        let advisor = StubAdvisor()
        advisor.current = advice([.echoOut], intensity: 0.7, moment: .echoFreeze, reason: "peak moment")
        rig.controller.transitionAdvisor = advisor
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        let recipe = try XCTUnwrap(rig.host.armRecords.first?.recipe)
        XCTAssertEqual(recipe.kind, .echoOut)
        XCTAssertEqual(recipe.moment, .echoFreeze)
        XCTAssertTrue(RecipeValidator.validate(recipe).isEmpty)
    }

    func testBrakeCutOnAStreamingOutgoingDeckBecomesAnEchoFreeze() async throws {
        var settings = AutopilotSettings()
        settings.style = .smart
        let rig = Rig(settings: settings)
        _ = rig.add("Alpha", local: false, duration: 200, analysis: makeAnalysis(bpm: 128, key: "8A", source: .live))
        _ = rig.add("Bravo", duration: 200, analysis: makeAnalysis(bpm: 126, key: "9A", firstBeat: 0.31, firstPhrase: 32))
        let advisor = StubAdvisor()
        advisor.current = advice([.echoOut], moment: .brakeCut)
        rig.controller.transitionAdvisor = advisor
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed, "log: \(rig.host.log.suffix(8))")
        let recipe = try XCTUnwrap(rig.host.armRecords.first?.recipe)
        XCTAssertEqual(recipe.moment, .echoFreeze, "streams can't be braked: \(recipe.summary)")
        XCTAssertNil(recipe.lanes.first { $0.target == .playbackRate(.outgoing) })
    }

    func testBrakeCutOnALocalOutgoingDeckStaysABrake() async throws {
        let rig = smartRig()
        let advisor = StubAdvisor()
        advisor.current = advice([.echoOut], moment: .brakeCut)
        rig.controller.transitionAdvisor = advisor
        await rig.startAndPlayFirst()
        rig.host.decks[.a]?.position = 140
        let armed = await rig.run(timeout: 60) { !rig.host.armRecords.isEmpty }
        XCTAssertTrue(armed)
        let recipe = try XCTUnwrap(rig.host.armRecords.first?.recipe)
        XCTAssertEqual(recipe.moment, .brakeCut)
        XCTAssertNotNil(recipe.lanes.first { $0.target == .playbackRate(.outgoing) })
    }
}
