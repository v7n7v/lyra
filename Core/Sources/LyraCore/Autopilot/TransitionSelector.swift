import Foundation

/// How adventurous the autopilot is with transitions.
public enum TransitionStyle: String, Codable, Sendable {
    /// "Smooth blend": an EQ blend (or the tempo-ramp blend when the tempos differ), else a plain crossfade when
    /// no beat-matched blend is possible.
    case classic
    /// Musical choice, rotated so kinds and lengths don't repeat (R9).
    case variety
    /// The single best musical choice for the pair.
    case smart
    /// Always a plain volume crossfade, no beat-matching (Apple-style "Crossfade"); a no-overlap pair
    /// (one stream per account) falls back to the same choice Smart would make there.
    case crossfade
    /// Always a hard cut on the incoming's start beat.
    case cut
}

/// Kind + final length, used as the memory for Variety mode.
public struct TransitionSignature: Sendable, Hashable {
    public var kind: TransitionKind
    public var lengthBeats: Double
    public init(kind: TransitionKind, lengthBeats: Double) {
        self.kind = kind
        self.lengthBeats = lengthBeats
    }
}

/// Limits the selector must respect.
public struct TransitionConstraints: Sendable, Equatable {
    /// Largest tempo change absorbed by simply re-pitching the incoming deck. 3% until key lock
    /// ships for local decks (WP7), 8% afterwards.
    public var maxSyncRange: Double = 0.03
    /// Largest gap a `.tempoRampBlend` bridges. Beyond it: cut, spinback or echo out.
    public var maxRampRange: Double = 0.12
    /// Grid confidence needed to beat-match offline-analysed tracks.
    public var minimumGridConfidence: Double = BeatGrid.minimumConfidenceForBeatmatch
    /// Higher bar for grids estimated live (YouTube): lock is less certain there.
    public var minimumLiveGridConfidence: Double = 0.75
    /// Longest blend the user allows.
    public var maxLengthBeats: Double = 32
    /// Inaudible pre-roll for the incoming deck.
    public var preRollBeats: Double = 8
    /// Earliest track time (seconds) of the incoming entry phrase. A streaming incoming deck needs room to
    /// start early and muted so its live beat tracker and phase lock settle before it is heard (0 = no limit).
    public var minimumIncomingEntrySeconds: Double = 0
    /// Phase D (plan §4): outgoing and incoming share a one-stream-per-account service, so the two
    /// must never play at once. Only transitions where the outgoing source can stop at the incoming
    /// start are allowed (`.quickCut`, `.echoOut`).
    public var noOverlap = false
    /// Tempo handling (M7). `.holdNative`: only pairs within `holdNativeTolerance` are beat-matched (at the
    /// incoming's own rate 1.0), there are no tempo-ramp blends, and every other pair gets a non-synced
    /// kind (crossfade / echo out / cut ...). `.sync` keeps the matched tempo after a blend (no glide back).
    public var tempoMode: AutopilotTempoMode = .syncThenGlide
    /// Hard cap on every kind's length in beats (blends, slams and FX alike). The end-of-song rule
    /// (`TransitionDeadline`) sets it when a transition must be shortened to finish before the outgoing song's end;
    /// kinds that can't be made that short are dropped. `.infinity` (default) = no cap.
    public var lengthCapBeats: Double = .infinity
    public init() {}

    /// Relative tempo difference below which two tracks count as already in sync when no track may change tempo.
    public static let holdNativeTolerance: Double = 0.005
}

/// What the selector learned about a pair (exposed for debugging and UI).
public struct PairFeatures: Sendable, Equatable {
    /// Effective BPMs (the outgoing includes its current playback rate).
    public var outgoingBPM: Double?
    public var incomingBPM: Double?
    /// |incoming / outgoing - 1| read directly (nil when a BPM is unknown).
    public var tempoGap: Double?
    /// Same gap after allowing half/double-time, and the fold used (1, 2 or 0.5).
    public var foldedGap: Double?
    public var tempoFold: Double
    /// Camelot compatibility with unknown/low-confidence keys pulled towards neutral.
    public var keyCompatibility: Double
    /// Incoming energy minus outgoing energy (1...10 scale), nil when unknown.
    public var energyDelta: Double?
    public var outgoingEnergy: Double?
    /// Both grids exist and are confident enough to beat-match.
    public var beatMatchable: Bool
    public var usesLiveAnalysis: Bool
    /// Enough intro/outro and track length for a 32-beat blend.
    public var roomForLongBlend: Bool
    /// Enough of both for a 64-beat blend (only when the caller allows one, M7).
    public var roomForVeryLongBlend: Bool = false
}

public struct TransitionChoice: Sendable, Equatable {
    public var kind: TransitionKind
    /// Final (layout-normalised) length in beats.
    public var lengthBeats: Double
    /// Cut the mids on both decks during the overlap.
    public var midsCut: Bool
    public var reason: String
    public var features: PairFeatures
    /// AI DJ (M8): the moment decorating this kind (only when `RecipeFactory.supports` it) and the advice intensity.
    public var moment: TransitionMoment? = nil
    public var intensity: Double = 0.5
    public var signature: TransitionSignature { TransitionSignature(kind: kind, lengthBeats: lengthBeats) }
}

/// A complete, validated plan for one transition: where it happens and what runs.
public struct TransitionPlan: Sendable, Equatable {
    public var choice: TransitionChoice
    public var layout: RecipeLayout
    public var mixPoint: MixPoint
    public var recipe: TransitionRecipe
    /// Outgoing beat of transition beat 0 (nil when not beat-matched).
    public var outgoingStartBeat: Double?
    /// Outgoing track time of transition beat 0.
    public var outgoingStartSeconds: Double
    /// Outgoing track time at which the incoming track becomes audible.
    public var outgoingEntrySeconds: Double
    /// Incoming track time at which the incoming deck starts playing (muted pre-roll included).
    public var incomingStartSeconds: Double
    /// Problems found by `RecipeValidator` (empty for every plan this planner returns).
    public var issues: [RecipeValidator.Issue]
    /// Human-readable notes about fallbacks that were applied.
    public var warnings: [String]
}

public enum TransitionSelector {
    // MARK: Choose

    /// Chooses the transition kind and length for `from` -> `to`.
    ///
    /// - Parameter history: recent choices, oldest first (Variety mode uses it to avoid repeats).
    public static func choose(from: PlannerTrack, to: PlannerTrack, style: TransitionStyle,
                              history: [TransitionSignature] = [], arc: EnergyArc = .steady,
                              constraints: TransitionConstraints = TransitionConstraints(),
                              outgoingPlaybackRate: Double = 1.0, advice: TransitionAdvice? = nil) -> TransitionChoice {
        let features = pairFeatures(from: from, to: to, constraints: constraints, outgoingPlaybackRate: outgoingPlaybackRate)
        let candidates = candidates(for: features, constraints: constraints)

        // AI DJ (M8): honour the advisor's preference among the candidates the constraints already allow.
        // With nothing allowed (or no advice) the choice below is exactly today's.
        if let advice, let honoured = honouredCandidate(advice, candidates: candidates, constraints: constraints) {
            let moment = advice.moment.flatMap { RecipeFactory.supports($0, kind: honoured.kind) ? $0 : nil }
            let why = advice.reason.isEmpty ? honoured.reason : advice.reason
            return TransitionChoice(kind: honoured.kind, lengthBeats: honoured.length, midsCut: honoured.midsCut,
                                    reason: "AI DJ: " + why, features: features, moment: moment, intensity: advice.intensity)
        }

        let picked: Candidate
        switch style {
        case .smart:
            picked = best(of: candidates)
        case .classic:
            // Smooth blend: an EQ blend when one is possible, else the tempo-ramp blend, else an honest crossfade.
            if let blend = best(of: candidates, kinds: [.eqBlend]) {
                picked = blend
            } else if let ramp = best(of: candidates, kinds: [.tempoRampBlend]) {
                picked = ramp
            } else if let fade = crossfadeCandidate(candidates, constraints: constraints,
                                                    reason: "no beat-matched blend is possible: plain crossfade") {
                picked = fade
            } else {
                picked = best(of: candidates)
            }
        case .variety:
            picked = varietyPick(candidates, history: history, seed: from.id + "|" + to.id)
        case .crossfade:
            // Always a crossfade of the preferred length (8...32 beats). Under noOverlap the pair can
            // never play together, so the existing no-overlap choice stands.
            if constraints.noOverlap {
                picked = best(of: candidates)
            } else {
                let length = crossfadeLength(constraints)
                picked = Candidate(kind: .crossfade, length: length, weight: 1,
                                   reason: "Crossfade style: plain \(Int(length))-beat volume crossfade, no beat-matching")
            }
        case .cut:
            // The candidate list always holds a quick cut (the safety alternate), and noOverlap allows it.
            var cut = best(of: candidates, kinds: [.quickCut]) ?? best(of: candidates)
            cut.reason = "Cut style: hard cut on the one"
            picked = cut
        }
        return TransitionChoice(kind: picked.kind, lengthBeats: picked.length, midsCut: picked.midsCut,
                                reason: picked.reason, features: features)
    }

    /// The candidate `advice` asks for: the first of its preferred kinds that is among `candidates` (already
    /// filtered by no-overlap, tempo mode and grid confidence), the heaviest of that kind within the advised
    /// length range, with the length clamped to the range and normalised by `RecipeFactory.layout`. Blends never
    /// get longer than the user's limit or than the longest option the selector itself offered. nil when no
    /// preferred kind is allowed.
    static func honouredCandidate(_ advice: TransitionAdvice, candidates: [Candidate],
                                  constraints c: TransitionConstraints) -> Candidate? {
        for kind in advice.preferredKinds {
            let ofKind = candidates.filter { $0.kind == kind }
            guard !ofKind.isEmpty else { continue }
            let lo = advice.minLengthBeats.flatMap { $0.isFinite ? $0 : nil }
            let hi = advice.maxLengthBeats.flatMap { $0.isFinite ? $0 : nil }
            let inRange = ofKind.filter { ($0.length >= (lo ?? 0)) && ($0.length <= (hi ?? .infinity)) }
            var picked = best(of: inRange.isEmpty ? ofKind : inRange)
            var length = picked.length
            if let lo { length = max(length, lo) }
            if let hi { length = min(length, hi) }
            if isBlend(kind) {
                length = min(length, max(8, c.maxLengthBeats), ofKind.map(\.length).max() ?? length)
            }
            length = min(length, c.lengthCapBeats)
            picked.length = RecipeFactory.layout(kind: kind, lengthBeats: length).lengthBeats
            guard picked.length <= c.lengthCapBeats + 1e-9 else { continue }
            return picked
        }
        return nil
    }

    // MARK: Plan

    /// Chooses, places (`MixPointFinder`), builds (`RecipeFactory`) and validates a transition.
    /// Always returns a runnable plan: when a beat-matched blend does not fit it degrades to a
    /// shorter blend, then to an echo out, then to a quick cut (R10: fail musical, never silent).
    public static func plan(from: PlannerTrack, to: PlannerTrack, style: TransitionStyle,
                            history: [TransitionSignature] = [], arc: EnergyArc = .steady,
                            constraints: TransitionConstraints = TransitionConstraints(),
                            outgoingPlaybackRate: Double = 1.0, advice: TransitionAdvice? = nil) -> TransitionPlan {
        let outA = from.analysis ?? TrackAnalysis(source: .manual, durationSeconds: from.durationSeconds)
        let inA = to.analysis ?? TrackAnalysis(source: .manual, durationSeconds: to.durationSeconds)
        var outAnalysis = outA
        if outAnalysis.durationSeconds <= 0 { outAnalysis.durationSeconds = from.durationSeconds }
        var inAnalysis = inA
        if inAnalysis.durationSeconds <= 0 { inAnalysis.durationSeconds = to.durationSeconds }

        // No overlap also means no pre-roll: the incoming source starts exactly at its start beat.
        var constraints = constraints
        if constraints.noOverlap { constraints.preRollBeats = 0 }

        var warnings: [String] = []
        var choice = choose(from: from, to: to, style: style, history: history, arc: arc,
                            constraints: constraints, outgoingPlaybackRate: outgoingPlaybackRate, advice: advice)
        var layout = RecipeFactory.layout(kind: choice.kind, lengthBeats: choice.lengthBeats)
        var mix = MixPointFinder.find(outgoing: outAnalysis, incoming: inAnalysis, layout: layout,
                                      minimumConfidence: constraints.minimumGridConfidence,
                                      minimumIncomingEntrySeconds: constraints.minimumIncomingEntrySeconds)

        // A blend needs a beat-matched mix point. If the tracks are too short, shorten, then fall back.
        if isBlend(choice.kind), !mix.isBeatMatched {
            var resolved = false
            for length in [32.0, 16.0, 8.0] where length < choice.lengthBeats {
                let candidate = RecipeFactory.layout(kind: choice.kind, lengthBeats: length)
                let m = MixPointFinder.find(outgoing: outAnalysis, incoming: inAnalysis, layout: candidate,
                                            minimumConfidence: constraints.minimumGridConfidence,
                                      minimumIncomingEntrySeconds: constraints.minimumIncomingEntrySeconds)
                if m.isBeatMatched {
                    warnings.append("Shortened the \(choice.kind.rawValue) to \(Int(candidate.lengthBeats)) beats to fit the track")
                    choice.lengthBeats = candidate.lengthBeats
                    layout = candidate
                    mix = m
                    resolved = true
                    break
                }
            }
            if !resolved {
                // A plain crossfade needs no beat-matched mix point; a no-overlap pair can't overlap at all.
                let fallbackKind: TransitionKind = constraints.noOverlap ? .echoOut : .crossfade
                let fallbackLength = fallbackKind == .crossfade ? crossfadeLength(constraints) : min(16, constraints.lengthCapBeats)
                let what = fallbackKind == .crossfade ? "a crossfade" : "an echo out"
                warnings.append("No beat-matched \(choice.kind.rawValue) fits; falling back to \(what)")
                choice = TransitionChoice(kind: fallbackKind, lengthBeats: fallbackLength, midsCut: false,
                                          reason: "fallback: the blend did not fit the tracks", features: choice.features)
                layout = RecipeFactory.layout(kind: fallbackKind, lengthBeats: fallbackLength)
                choice.lengthBeats = layout.lengthBeats
                mix = MixPointFinder.find(outgoing: outAnalysis, incoming: inAnalysis, layout: layout,
                                          minimumConfidence: constraints.minimumGridConfidence,
                                      minimumIncomingEntrySeconds: constraints.minimumIncomingEntrySeconds)
            }
        }

        var plan = assemble(choice: choice, layout: layout, mix: mix, outgoing: outAnalysis, incoming: inAnalysis,
                            history: history, constraints: constraints, outgoingPlaybackRate: outgoingPlaybackRate,
                            warnings: warnings)
        if !plan.issues.isEmpty, plan.choice.moment != nil {
            // A moment that fails validation drops back to its plain base kind before anything harsher.
            var plain = plan.choice
            plain.moment = nil
            plan = assemble(choice: plain, layout: layout, mix: mix, outgoing: outAnalysis, incoming: inAnalysis,
                            history: history, constraints: constraints, outgoingPlaybackRate: outgoingPlaybackRate,
                            warnings: plan.warnings + ["Moment failed validation (\(plan.issues.first?.message ?? "")); playing the plain \(plain.kind.rawValue)"])
        }
        if !plan.issues.isEmpty {
            // Never hand the app a recipe it must refuse.
            let cut = TransitionChoice(kind: .quickCut, lengthBeats: 4, midsCut: false,
                                       reason: "fallback: the planned recipe failed validation", features: choice.features)
            let cutLayout = RecipeFactory.layout(kind: .quickCut, lengthBeats: 4)
            let cutMix = MixPointFinder.find(outgoing: outAnalysis, incoming: inAnalysis, layout: cutLayout,
                                             minimumConfidence: constraints.minimumGridConfidence,
                                      minimumIncomingEntrySeconds: constraints.minimumIncomingEntrySeconds)
            plan = assemble(choice: cut, layout: cutLayout, mix: cutMix, outgoing: outAnalysis, incoming: inAnalysis,
                            history: history, constraints: constraints, outgoingPlaybackRate: outgoingPlaybackRate,
                            warnings: plan.warnings + ["Recipe failed validation (\(plan.issues.first?.message ?? "")); using a quick cut"])
        }
        return plan
    }

    /// Blends need a beat-matched mix point and tempo sync. A plain `.crossfade` is deliberately not one.
    static func isBlend(_ kind: TransitionKind) -> Bool {
        kind == .eqBlend || kind == .filterSweep || kind == .tempoRampBlend
    }

    /// Length of a plain crossfade: the longest blend the caller allows (its preferred length), 8...32 beats.
    /// (It used to be half of that, at most 16: an 8-beat fade of two streams sounded like a cut.)
    static func crossfadeLength(_ constraints: TransitionConstraints) -> Double {
        RecipeFactory.layout(kind: .crossfade,
                             lengthBeats: min(32, max(8, min(constraints.maxLengthBeats, constraints.lengthCapBeats)))).lengthBeats
    }

    private static func assemble(choice: TransitionChoice, layout: RecipeLayout, mix: MixPoint,
                                 outgoing: TrackAnalysis, incoming: TrackAnalysis, history: [TransitionSignature],
                                 constraints: TransitionConstraints, outgoingPlaybackRate: Double,
                                 warnings: [String]) -> TransitionPlan {
        let drop = layout.audibleEntryBeat
        var phrase = 0
        var outBPM: Double?
        var inBPM: Double?
        var rate = 1.0
        var startBeat: Double?
        var startSeconds: Double
        var entrySeconds: Double

        switch mix {
        case .beatMatched(let outBeat, let outSeconds, let inBeat, _):
            phrase = inBeat
            entrySeconds = outSeconds
            let outGrid = outgoing.grid!
            startBeat = Double(outBeat) - drop
            startSeconds = outGrid.time(ofBeat: Double(outBeat) - drop)
            outBPM = outGrid.bpm(around: outSeconds) * outgoingPlaybackRate
            inBPM = incoming.grid!.bpm(around: mix.incomingSeconds)
            // Hold native: no track changes tempo (the selector only blends pairs already within a hair).
            if isBlend(choice.kind), constraints.tempoMode != .holdNative, let o = outBPM, let i = inBPM, i > 0 { rate = o / i }
        case .nonBeatmatched(let outSeconds, _):
            entrySeconds = outSeconds
            let spb = (outgoing.grid.map { $0.bpm > 0 ? 60.0 / $0.bpm : 0.5 }) ?? 0.5
            startSeconds = max(0, outSeconds - drop * spb)
        }

        let recipe = RecipeFactory.make(RecipeRequest(
            kind: choice.kind, lengthBeats: choice.lengthBeats, incomingPhraseStartBeat: phrase, incomingRate: rate,
            outgoingBPM: outBPM, incomingBPM: inBPM, preRollBeats: constraints.preRollBeats,
            midsCut: choice.midsCut, variant: history.count, tempoMode: constraints.tempoMode,
            moment: choice.moment, intensity: choice.intensity))

        var incomingStart = 0.0
        switch mix {
        case .beatMatched:
            if let grid = incoming.grid {
                incomingStart = max(0, grid.time(ofBeat: Double(recipe.incomingEntryBeat) + recipe.incomingStartBeat))
            }
        case .nonBeatmatched(_, let incomingSeconds):
            incomingStart = max(0, incomingSeconds)   // the audible start / the user's mix-in, used directly
        }
        let issues = RecipeValidator.validate(recipe, outgoingBPM: mix.isBeatMatched ? outBPM : nil,
                                              incomingBPM: mix.isBeatMatched ? inBPM : nil)
        return TransitionPlan(choice: choice, layout: layout, mixPoint: mix, recipe: recipe,
                              outgoingStartBeat: startBeat, outgoingStartSeconds: startSeconds,
                              outgoingEntrySeconds: entrySeconds, incomingStartSeconds: incomingStart,
                              issues: issues, warnings: warnings)
    }

    // MARK: Features

    static func pairFeatures(from: PlannerTrack, to: PlannerTrack, constraints: TransitionConstraints,
                             outgoingPlaybackRate: Double) -> PairFeatures {
        let a = from.analysis
        let b = to.analysis
        func gridOK(_ analysis: TrackAnalysis?) -> Bool {
            guard let grid = analysis?.grid, grid.bpm > 0 else { return false }
            let needed = analysis?.source == .live ? constraints.minimumLiveGridConfidence : constraints.minimumGridConfidence
            return grid.confidence >= needed
        }
        let live = a?.source == .live || b?.source == .live
        let outBPM = a?.grid.map { $0.bpm * outgoingPlaybackRate }
        let inBPM = b?.grid?.bpm
        var gap: Double?
        var folded: Double?
        var fold = 1.0
        if let o = outBPM, let i = inBPM, o > 0, i > 0 {
            gap = abs(i / o - 1)
            let match = TransitionScorer.tempoMatch(outgoing: o, incoming: i)
            folded = match.gap
            fold = match.fold
        }
        let energyOut = a?.energy?.score
        var delta: Double?
        if let e0 = energyOut, let e1 = b?.energy?.score { delta = e1 - e0 }

        // Room for a 32-beat blend: long enough tracks, an incoming intro that long, not both peak-time.
        var room = constraints.maxLengthBeats >= 32 && !live
        if from.durationSeconds < 150 || to.durationSeconds < 150 { room = false }
        if let phrases = b?.phrases, let first = phrases.phraseStartBeats.first, let introEnd = phrases.introEndBeat,
           introEnd - first < 28 { room = false }
        if let o = energyOut, let i = b?.energy?.score, o >= 8, i >= 8 { room = false }

        // A 64-beat blend (M7, only when the caller allows one) needs the same room and tracks of four minutes;
        // the mix-point finder still shortens it when the outgoing track has no room left.
        let veryLong = room && constraints.maxLengthBeats >= 64 && from.durationSeconds >= 240 && to.durationSeconds >= 240

        return PairFeatures(
            outgoingBPM: outBPM, incomingBPM: inBPM, tempoGap: gap, foldedGap: folded, tempoFold: fold,
            keyCompatibility: HarmonicRules.effectiveCompatibility(from: a?.key, to: b?.key),
            energyDelta: delta, outgoingEnergy: energyOut,
            beatMatchable: gridOK(a) && gridOK(b) && gap != nil,
            usesLiveAnalysis: live, roomForLongBlend: room, roomForVeryLongBlend: veryLong)
    }

    // MARK: Candidates

    struct Candidate {
        var kind: TransitionKind
        var length: Double
        var weight: Double
        var midsCut = false
        var reason: String
    }

    static func candidates(for f: PairFeatures, constraints c: TransitionConstraints) -> [Candidate] {
        var out: [Candidate] = []
        func add(_ kind: TransitionKind, _ length: Double, _ weight: Double, midsCut: Bool = false, _ reason: String) {
            let clamped = isBlend(kind) ? min(length, max(8, c.maxLengthBeats)) : length
            let normalised = RecipeFactory.layout(kind: kind, lengthBeats: clamped).lengthBeats
            out.append(Candidate(kind: kind, length: normalised, weight: weight, midsCut: midsCut, reason: reason))
        }

        let compat = f.keyCompatibility
        let good = HarmonicRules.isGood(compat)
        let clash = HarmonicRules.isClash(compat)
        let delta = f.energyDelta ?? 0
        let strongUp = delta >= 2, mildUp = delta >= 1.5 && delta < 2
        let strongDown = delta <= -2, mildDown = delta <= -1.5 && delta > -2
        let up = delta >= 1.5, down = delta <= -1.5
        let gap = f.tempoGap ?? 1
        let blendLength: Double = (good && f.roomForVeryLongBlend) ? 64 : ((good && f.roomForLongBlend) ? 32 : 16)
        // Hold native (M7): a pair that is not already in sync must not be blended, as that would re-pitch a track.
        let holdNative = c.tempoMode == .holdNative
        let holdBlocksBlend = holdNative && gap >= TransitionConstraints.holdNativeTolerance && gap <= c.maxRampRange

        let fade = crossfadeLength(c)
        if !f.beatMatchable {
            // Honest fallback: with no confident grid on one side the safest thing is a plain crossfade.
            add(.crossfade, fade, 1.1, "no confident beat grid on one of the tracks: plain crossfade instead of beat-matching")
            add(.echoOut, 16, 1.0, "no confident beat grid on one of the tracks: echo out instead of beat-matching")
            add(.quickCut, 4, delta >= 2 ? 1.05 : 0.7, "no confident beat grid: clean cut on the one")
        } else if f.tempoFold != 1, (f.foldedGap ?? 1) <= c.maxRampRange, gap > c.maxRampRange {
            add(.echoOut, 16, 1.0, "half/double-time tempo relation can't be beat-matched 1:1: echo out")
            if !clash { add(.reverbWash, 16, down ? 0.95 : 0.8, "half/double-time tempo: wash out the outgoing") }
            add(.quickCut, 4, 0.6, "half/double-time tempo: cut on the one")
            if up { add(.riserBuild, 10, 0.9, "half/double-time tempo, energy rising: riser into the drop") }
        } else if holdBlocksBlend {
            let why = "holding native tempos, tempo gap \(pct(gap)) can't be blended"
            add(.crossfade, fade, 1.1, "\(why): plain crossfade")
            add(.echoOut, 16, 1.0, "\(why): echo out")
            add(.quickCut, 4, delta >= 2 ? 1.05 : 0.7, "\(why): cut on the one")
            if up { add(.riserBuild, 10, 0.75, "\(why), energy rising: riser into the drop") }
        } else if gap > c.maxRampRange {
            add(.crossfade, fade, 1.1, "tempo gap \(pct(gap)) is too wide to blend: plain crossfade")
            add(.quickCut, 4, down ? 0.9 : 1.0, "tempo gap \(pct(gap)) is too wide to blend: cut on the one")
            add(.spinback, 8, down ? 1.0 : 0.9, "tempo gap \(pct(gap)) is too wide to blend: spinback")
            add(.echoOut, 16, 0.8, "tempo gap \(pct(gap)) is too wide to blend: echo out")
        } else if gap > c.maxSyncRange {
            if clash || f.usesLiveAnalysis {
                add(.echoOut, 16, 1.0, clash ? "key clash and a \(pct(gap)) tempo gap: echo out" : "live grid and a \(pct(gap)) tempo gap: echo out")
                add(.quickCut, 4, 0.5, "tempo gap \(pct(gap)): cut on the one")
                if up { add(.riserBuild, 10, 0.8, "tempo gap \(pct(gap)), energy rising: riser into the drop") }
            } else {
                let length: Double = (good && f.roomForLongBlend) ? 32 : 16
                // A tempo ramp is at least 16 beats: with a shorter limit (M7: 8) it is not offered.
                if c.maxLengthBeats >= 16 {
                    add(.tempoRampBlend, length, 1.0, "tempo gap \(pct(gap)): tempo ramp blend")
                    if length == 32 { add(.tempoRampBlend, 16, 0.8, "tempo gap \(pct(gap)): shorter tempo ramp blend") }
                }
                add(.echoOut, 16, 0.55, "tempo gap \(pct(gap)): echo out")
                if up { add(.riserBuild, 10, 0.75, "tempo gap \(pct(gap)), energy rising: riser into the drop") }
                add(.quickCut, 4, 0.4, "tempo gap \(pct(gap)): cut on the one")
            }
        } else if clash {
            add(.echoOut, 16, 1.0, "key clash (\(compatLabel(compat))): echo out keeps the melodies apart")
            add(.filterSweep, 8, 0.9, midsCut: true, "key clash (\(compatLabel(compat))): short filter sweep")
            add(.eqBlend, 8, 0.8, midsCut: true, "key clash (\(compatLabel(compat))): short blend with the mids cut")
            add(.quickCut, 4, 0.55, "key clash (\(compatLabel(compat))): cut on the one")
            if up {
                add(.riserBuild, 10, 0.85, "key clash, energy rising: riser into the drop")
                add(.loopRoll, 10, 0.8, "key clash, energy rising: loop roll into the drop")
            }
        } else {
            let why = good ? "compatible keys and close tempo" : "workable keys (\(compatLabel(compat))) and close tempo"
            add(.eqBlend, blendLength, 1.0, "\(why): \(Int(blendLength))-beat EQ blend")
            if blendLength == 64 { add(.eqBlend, 32, 0.85, "\(why): 32-beat EQ blend") }
            if blendLength >= 32 { add(.eqBlend, 16, blendLength == 64 ? 0.7 : 0.8, "\(why): 16-beat EQ blend") }
            add(.filterSweep, 16, good ? 0.7 : 0.85, "\(why): filter sweep")
            add(.echoOut, 16, good ? 0.62 : 0.6, "\(why): echo out for a change of texture")
            if strongUp {
                add(.riserBuild, 10, 1.05, "energy up \(fmt(delta)): riser build into the drop")
                add(.loopRoll, 10, 0.95, "energy up \(fmt(delta)): loop roll into the drop")
            } else if mildUp {
                add(.riserBuild, 10, 0.85, "energy up \(fmt(delta)): riser build")
                add(.loopRoll, 10, 0.8, "energy up \(fmt(delta)): loop roll")
            }
            if strongDown {
                add(.reverbWash, 16, 1.05, "energy down \(fmt(delta)): reverb wash")
                add(.filterSweep, 16, 0.95, "energy down \(fmt(delta)): filter sweep")
            } else if mildDown {
                add(.reverbWash, 16, 0.85, "energy down \(fmt(delta)): reverb wash")
            }
        }

        // Safety alternates (weight far below any real option, so Smart never picks them): they guarantee
        // Variety can always avoid a third identical kind+length in a row (R9), whatever the pair.
        for (kind, length) in [(TransitionKind.echoOut, 16.0), (.echoOut, 8), (.quickCut, 4)] {
            let normalised = RecipeFactory.layout(kind: kind, lengthBeats: length).lengthBeats
            if !out.contains(where: { $0.kind == kind && $0.length == normalised }) {
                out.append(Candidate(kind: kind, length: normalised, weight: 0.2, reason: "alternate: \(kind.rawValue)"))
            }
        }
        // Plan §4: two tracks of one one-stream-per-account service can never play together, so only
        // transitions where the outgoing source stops at the incoming start survive. The scoring among
        // them is untouched (the safety alternates above guarantee the list is never empty).
        if c.noOverlap { out = out.filter { allowsNoOverlap($0.kind) } }
        // Hold native / sync: nothing may ramp a tempo (a ramp ends at the incoming native tempo; the safety alternates above keep the list non-empty).
        if c.tempoMode != .syncThenGlide { out = out.filter { $0.kind != .tempoRampBlend } }
        // End-of-song rule: every kind as short as the cap allows; a kind that can't be that short is dropped (the
        // quick cut, 4 beats, always survives a cap of two bars or more).
        if c.lengthCapBeats.isFinite {
            let cap = c.lengthCapBeats
            let capped = out.compactMap { candidate -> Candidate? in
                var x = candidate
                x.length = RecipeFactory.layout(kind: x.kind, lengthBeats: min(x.length, cap)).lengthBeats
                return x.length <= cap + 1e-9 ? x : nil
            }
            out = capped.isEmpty
                ? [Candidate(kind: .quickCut, length: 4, weight: 0.2, reason: "the outgoing song is ending: cut on the one")]
                : capped
        }
        return out
    }

    /// Kinds whose outgoing source is silent from the incoming start on (no blended overlap).
    static func allowsNoOverlap(_ kind: TransitionKind) -> Bool {
        kind == .quickCut || kind == .echoOut
    }

    // MARK: Picking

    private static func best(of candidates: [Candidate]) -> Candidate {
        var top = candidates[0]
        for c in candidates.dropFirst() where c.weight > top.weight { top = c }
        return top
    }

    /// The heaviest candidate of one of `kinds`, nil when there is none.
    private static func best(of candidates: [Candidate], kinds: Set<TransitionKind>) -> Candidate? {
        let matching = candidates.filter { kinds.contains($0.kind) }
        return matching.isEmpty ? nil : best(of: matching)
    }

    /// The crossfade among `candidates`, or a fresh one when the branch did not list it (nil under noOverlap,
    /// where nothing may overlap).
    private static func crossfadeCandidate(_ candidates: [Candidate], constraints: TransitionConstraints,
                                           reason: String) -> Candidate? {
        if let existing = best(of: candidates, kinds: [.crossfade]) { return existing }
        guard !constraints.noOverlap else { return nil }
        return Candidate(kind: .crossfade, length: crossfadeLength(constraints), weight: 0.9, reason: reason)
    }

    /// Variety: stay musical (within 60% of the best weight), never repeat the same kind+length three
    /// times running, and prefer kinds that haven't been used recently.
    private static func varietyPick(_ candidates: [Candidate], history: [TransitionSignature], seed: String) -> Candidate {
        let top = best(of: candidates).weight
        var pool = candidates.filter { $0.weight >= 0.6 * top }
        let recent = Array(history.suffix(4))
        if recent.count >= 2, recent[recent.count - 1] == recent[recent.count - 2] {
            let banned = recent[recent.count - 1]
            func allowed(_ c: Candidate) -> Bool { TransitionSignature(kind: c.kind, lengthBeats: c.length) != banned }
            let filtered = pool.filter(allowed)
            // If every musical option is the banned one, fall back to the best of the rest.
            pool = filtered.isEmpty ? candidates.filter(allowed) : filtered
        }
        var chosen = pool[0]
        var chosenScore = -Double.infinity
        for c in pool {
            var score = c.weight
            if recent.last?.kind == c.kind { score *= 0.6 }
            score *= 1 - 0.12 * Double(recent.filter { $0.kind == c.kind }.count)
            if recent.contains(TransitionSignature(kind: c.kind, lengthBeats: c.length)) { score *= 0.9 }
            score += jitter(seed + c.kind.rawValue + String(Int(c.length))) * 0.06
            if score > chosenScore {
                chosenScore = score
                chosen = c
            }
        }
        return chosen
    }

    /// Deterministic 0..<1 hash (Swift's `hashValue` is randomised per process).
    private static func jitter(_ s: String) -> Double {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in s.utf8 {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        return Double(h % 10_000) / 10_000
    }

    private static func pct(_ x: Double) -> String { String(format: "%.1f%%", x * 100) }
    private static func fmt(_ x: Double) -> String { String(format: "%+.1f", x) }
    private static func compatLabel(_ x: Double) -> String { String(format: "%.2f", x) }
}
