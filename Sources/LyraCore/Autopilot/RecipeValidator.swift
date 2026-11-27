import Foundation

// MARK: - Lane evaluation

/// Reference evaluation of automation lanes (the app uses it to validate and preview recipes;
/// the real-time scheduler has its own compiled implementation of the same curves).
public enum AutomationEvaluator {
    /// Value a lane holds before its first point, assuming the documented baseline: the outgoing
    /// deck at unity, the idle incoming deck muted with neutral EQ/filter, crossfader on the outgoing side.
    public static func baseline(_ target: AutomationTarget, incomingRate: Double = 1.0) -> Double {
        switch target {
        case .crossfaderToIncoming: return 0
        case .channelFader(let role): return role == .outgoing ? 1 : 0
        case .eqLow, .eqMid, .eqHigh: return 1
        case .filter, .fxWet, .trimDB: return 0
        case .playbackRate(let role): return role == .outgoing ? 1 : incomingRate
        }
    }

    /// Lane value at `beat`. Before the first point the lane holds `baseline`; a `.step` point jumps on its beat;
    /// every other curve interpolates from the previous point to this one.
    public static func value(of lane: AutomationLane, at beat: Double, baseline: Double) -> Double {
        let pts = lane.points
        guard let first = pts.first, beat >= first.beat else { return baseline }
        var lo = 0
        var hi = pts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if pts[mid].beat <= beat { lo = mid } else { hi = mid - 1 }
        }
        let p0 = pts[lo]
        guard lo + 1 < pts.count else { return Double(p0.value) }
        let p1 = pts[lo + 1]
        if p1.curve == .step { return Double(p0.value) }
        let span = p1.beat - p0.beat
        guard span > 0 else { return Double(p1.value) }
        let t = min(1, max(0, (beat - p0.beat) / span))
        let s = shape(p1.curve, t: t, rising: p1.value >= p0.value)
        return Double(p0.value) + Double(p1.value - p0.value) * s
    }

    /// Normalised 0...1 progress for `curve` at `t`.
    public static func shape(_ curve: AutomationCurve, t: Double, rising: Bool) -> Double {
        switch curve {
        case .step: return t >= 1 ? 1 : 0
        case .linear: return t
        case .easeInOut: return t * t * (3 - 2 * t)
        case .equalPower: return rising ? sin(t * .pi / 2) : 1 - cos(t * .pi / 2)
        case .exponential: return (exp(3 * t) - 1) / (exp(3.0) - 1)
        }
    }
}

// MARK: - Validator

/// Checks a `TransitionRecipe` against the hyper-realism rules before the app will run it.
///
/// Gain model: crossfader law matches the engine's `.sharpCut` (full level in the middle, 10% ramps at
/// the edges); a deck's effective gain is channel fader x crossfader side; a deck's *source* is audible
/// when its effective gain is above 0.05 and at least one EQ band is above 0.1.
public enum RecipeValidator {
    public enum Rule: String, Sendable {
        case structure
        case range
        case order
        /// R4: two full basslines for more than one beat.
        case bassOverlap
        /// R8: audible instant gain change that is not a cut.
        case gainStep
        /// R8: audible instant EQ / filter / FX / rate change that is not a bass swap or a kill.
        case parameterStep
        /// R8: a ramp shorter than 0.05 beat.
        case ramp
        /// A recipe without beat-matching overlaps two sources for more than a beat.
        case unsyncedOverlap
        /// Outgoing must be gone and incoming playing at the end.
        case endState
        /// Beat-matched overlap where the two decks' tempos diverge.
        case tempo
    }

    public struct Issue: Sendable, Equatable {
        public var rule: Rule
        public var beat: Double?
        public var message: String
    }

    // MARK: State model

    public struct Snapshot: Sendable, Equatable {
        public var outgoingGain: Double
        public var incomingGain: Double
        public var outgoingLow: Double, outgoingMid: Double, outgoingHigh: Double
        public var incomingLow: Double, incomingMid: Double, incomingHigh: Double

        public func sourceAudible(_ role: TransitionRole) -> Bool {
            switch role {
            case .outgoing: return outgoingGain > 0.05 && max(outgoingLow, outgoingMid, outgoingHigh) > 0.1
            case .incoming: return incomingGain > 0.05 && max(incomingLow, incomingMid, incomingHigh) > 0.1
            }
        }
        public func gain(_ role: TransitionRole) -> Double { role == .outgoing ? outgoingGain : incomingGain }
        public func low(_ role: TransitionRole) -> Double { role == .outgoing ? outgoingLow : incomingLow }
    }

    /// Evaluates the mixer state a recipe produces at `beat`.
    public static func snapshot(of recipe: TransitionRecipe, at beat: Double) -> Snapshot {
        Model(recipe).snapshot(at: beat)
    }

    /// Transition beat at which the incoming deck first becomes audible (nil if it never does).
    public static func audibleEntryBeat(_ recipe: TransitionRecipe) -> Double? {
        let model = Model(recipe)
        var beats = Set<Double>()
        for lane in recipe.lanes { for p in lane.points { beats.insert(p.beat) } }
        for beat in beats.sorted() where beat <= recipe.lengthBeats {
            let before = model.snapshot(at: beat - 1e-7).incomingGain
            let after = max(model.snapshot(at: beat).incomingGain, model.snapshot(at: beat + 0.01).incomingGain)
            if before <= 1e-6, after > 1e-6 { return beat }
        }
        return nil
    }

    /// Beats during which both decks' sources are audible.
    public static func overlapBeats(_ recipe: TransitionRecipe) -> Double {
        let model = Model(recipe)
        let step = 1.0 / 32
        var total = 0.0
        var beat = model.firstBeat
        while beat <= recipe.lengthBeats {
            let s = model.snapshot(at: beat)
            if s.sourceAudible(.outgoing), s.sourceAudible(.incoming) { total += step }
            beat += step
        }
        return total
    }

    /// Beats during which both decks are audible and both low bands are above 0.25 (R4 measure).
    public static func bassOverlapBeats(_ recipe: TransitionRecipe) -> Double {
        let model = Model(recipe)
        let step = 1.0 / 16
        var total = 0.0
        var beat = model.firstBeat
        while beat <= recipe.lengthBeats {
            let s = model.snapshot(at: beat)
            if s.outgoingGain > 0.05, s.incomingGain > 0.05, s.outgoingLow > 0.25, s.incomingLow > 0.25 { total += step }
            beat += step
        }
        return total
    }

    public static func isValid(_ recipe: TransitionRecipe, outgoingBPM: Double? = nil, incomingBPM: Double? = nil) -> Bool {
        validate(recipe, outgoingBPM: outgoingBPM, incomingBPM: incomingBPM).isEmpty
    }

    // MARK: Validation

    /// All problems found; empty means the recipe is safe to run. Pass the effective BPMs (including any
    /// current playback rate) to also verify tempo lock through the overlap.
    public static func validate(_ recipe: TransitionRecipe, outgoingBPM: Double? = nil, incomingBPM: Double? = nil) -> [Issue] {
        var issues: [Issue] = []
        func add(_ rule: Rule, _ beat: Double?, _ message: String) {
            issues.append(Issue(rule: rule, beat: beat, message: message))
        }

        // Structure
        guard recipe.lengthBeats.isFinite, recipe.lengthBeats > 0, recipe.lengthBeats <= 128 else {
            add(.structure, nil, "length \(recipe.lengthBeats) is not in 0...128 beats")
            return issues
        }
        if recipe.lanes.isEmpty { add(.structure, nil, "recipe has no automation lanes") }
        if recipe.kind == .crossfade, !(4...32).contains(recipe.lengthBeats) {
            add(.structure, nil, "a crossfade of \(recipe.lengthBeats) beats is not in 4...32")
        }
        guard recipe.incomingStartBeat.isFinite, recipe.incomingStartBeat >= -64, recipe.incomingStartBeat <= recipe.lengthBeats else {
            add(.structure, nil, "incomingStartBeat \(recipe.incomingStartBeat) is out of range")
            return issues
        }
        let earliest = min(0, recipe.incomingStartBeat)
        var seenTargets = Set<AutomationTarget>()
        for lane in recipe.lanes {
            if !seenTargets.insert(lane.target).inserted { add(.structure, nil, "duplicate lane for \(lane.target)") }
            if lane.points.isEmpty { add(.structure, nil, "empty lane \(lane.target)") }
            let range = valueRange(lane.target)
            var previous: AutomationPoint?
            for point in lane.points {
                guard point.beat.isFinite, point.value.isFinite else {
                    add(.range, nil, "non-finite point in \(lane.target)")
                    continue
                }
                if point.beat < earliest - 1e-9 || point.beat > recipe.lengthBeats + 1e-9 {
                    add(.structure, point.beat, "point of \(lane.target) at beat \(point.beat) is outside \(earliest)...\(recipe.lengthBeats)")
                }
                if Double(point.value) < range.lowerBound - 1e-6 || Double(point.value) > range.upperBound + 1e-6 {
                    add(.range, point.beat, "\(lane.target) value \(point.value) outside \(range)")
                }
                if let prev = previous {
                    if point.beat <= prev.beat {
                        add(.order, point.beat, "points of \(lane.target) are not strictly ascending")
                    } else if point.curve != .step, point.beat - prev.beat < 0.05 {
                        add(.ramp, point.beat, "ramp in \(lane.target) is shorter than 0.05 beat")
                    }
                }
                previous = point
            }
        }
        for event in recipe.fxEvents {
            if !event.beat.isFinite || event.beat < earliest - 1e-9 || event.beat > recipe.lengthBeats + 1e-9 {
                add(.structure, event.beat, "FX event at beat \(event.beat) is outside the recipe")
            }
            if let f = event.beatFraction, !(f > 0 && f <= 4) { add(.range, event.beat, "FX beat fraction \(f) outside (0, 4]") }
        }
        if !(0.8...1.25).contains(recipe.tempo.incomingRate) { add(.range, nil, "incomingRate \(recipe.tempo.incomingRate) outside 0.8...1.25") }
        if let ramp = recipe.tempo.rampOutgoingToRate, !(0.8...1.25).contains(ramp) { add(.range, nil, "rampOutgoingToRate \(ramp) outside 0.8...1.25") }
        if recipe.tempo.returnToNativeBeats < 0 { add(.range, nil, "returnToNativeBeats is negative") }
        // Ordering/range problems make the rest of the analysis meaningless.
        if issues.contains(where: { $0.rule == .order || $0.rule == .structure || $0.rule == .range }) { return issues }

        let model = Model(recipe)

        // Incoming entry
        guard let entry = audibleEntryBeat(recipe) else {
            add(.structure, nil, "the incoming deck never becomes audible")
            return issues
        }
        if recipe.incomingStartBeat > entry + 1e-9 {
            add(.structure, recipe.incomingStartBeat, "incoming starts at beat \(recipe.incomingStartBeat), after it becomes audible at \(entry)")
        }

        // R8: instant changes
        var stepBeats = Set<Double>()
        for lane in recipe.lanes {
            if let first = lane.points.first { stepBeats.insert(first.beat) }
            for p in lane.points where p.curve == .step { stepBeats.insert(p.beat) }
        }
        for beat in stepBeats.sorted() {
            let before = model.snapshot(at: beat - 1e-7)
            let after = model.snapshot(at: beat)
            // Gains must only jump as a cut: to or from silence, with a single audible source afterwards.
            for role in [TransitionRole.outgoing, .incoming] {
                let g0 = before.gain(role), g1 = after.gain(role)
                if abs(g1 - g0) > 0.02 {
                    let isMute = min(g0, g1) <= 0.001
                    let bothAudible = after.sourceAudible(.outgoing) && after.sourceAudible(.incoming)
                    if !isMute || bothAudible {
                        add(.gainStep, beat, "\(role.rawValue) gain jumps \(fmt(g0)) -> \(fmt(g1)) while both decks are audible")
                    }
                }
            }
            // Tone changes: allowed on a silent deck, as a kill, or as a bass swap.
            for role in [TransitionRole.outgoing, .incoming] {
                let other: TransitionRole = role == .outgoing ? .incoming : .outgoing
                for (name, b0, b1) in toneChanges(role, before, after, model, beat) where abs(b1 - b0) > 0.02 {
                    if !after.sourceAudible(role) { continue }                                 // silent / killed afterwards
                    if name == "eqLow" {
                        let swapped = abs(after.low(other) - before.low(other)) > 0.5
                            && (after.low(role) - before.low(role)) * (after.low(other) - before.low(other)) < 0
                        let otherSilent = before.gain(other) <= 0.001 && after.gain(other) <= 0.001
                        if swapped || otherSilent { continue }
                    }
                    add(.parameterStep, beat, "\(role.rawValue) \(name) jumps \(fmt(b0)) -> \(fmt(b1)) on an audible deck")
                }
            }
        }

        // R4: basslines. A plain crossfade (M4) overlaps the whole tracks by design (the honest fallback when
        // they cannot be beat-matched), so R4 and the unsynced-overlap rule below do not apply to it.
        let bass = bassOverlapBeats(recipe)
        if bass > 1.0 + 1e-9, recipe.kind != .crossfade {
            add(.bassOverlap, nil, "both basslines are up for \(fmt(bass)) beats (limit 1)")
        }

        // Non-beatmatched recipes must not run two un-synced sources together.
        if !recipe.requiresBeatMatch, recipe.kind != .crossfade {
            let overlap = overlapBeats(recipe)
            if overlap > 1.0 + 1e-9 {
                add(.unsyncedOverlap, nil, "two sources overlap for \(fmt(overlap)) beats without beat-matching")
            }
        }

        // End state
        let end = model.snapshot(at: recipe.lengthBeats)
        if end.sourceAudible(.outgoing) || end.outgoingGain > 0.01 {
            add(.endState, recipe.lengthBeats, "outgoing deck is still audible at the end")
        }
        if end.incomingGain < 0.5 || !end.sourceAudible(.incoming) {
            add(.endState, recipe.lengthBeats, "incoming deck is not fully playing at the end")
        }

        // Tempo lock through the overlap
        if recipe.requiresBeatMatch, let from = outgoingBPM, let to = incomingBPM, from > 0, to > 0 {
            var beat = max(entry, earliest)
            while beat <= recipe.lengthBeats {
                let s = model.snapshot(at: beat)
                if s.sourceAudible(.outgoing), s.sourceAudible(.incoming) {
                    let tOut = from * model.value(.playbackRate(.outgoing), beat)
                    let tIn = to * model.value(.playbackRate(.incoming), beat)
                    if abs(tOut - tIn) / tOut > 0.005 {
                        add(.tempo, beat, "tempos diverge during the overlap (\(fmt(tOut)) vs \(fmt(tIn)) BPM)")
                        break
                    }
                }
                beat += 0.25
            }
        }
        return issues
    }

    // MARK: Internals

    private static func fmt(_ x: Double) -> String { String(format: "%.2f", x) }

    private static func valueRange(_ target: AutomationTarget) -> ClosedRange<Double> {
        switch target {
        case .crossfaderToIncoming, .channelFader, .fxWet: return 0...1
        case .eqLow, .eqMid, .eqHigh: return 0...2
        case .filter: return -1...1
        case .trimDB: return -12...12
        case .playbackRate: return 0.05...2.0
        }
    }

    /// (name, before, after) for the non-gain parameters of `role`.
    private static func toneChanges(_ role: TransitionRole, _ before: Snapshot, _ after: Snapshot,
                                    _ model: Model, _ beat: Double) -> [(String, Double, Double)] {
        let eq: [(String, Double, Double)]
        switch role {
        case .outgoing:
            eq = [("eqLow", before.outgoingLow, after.outgoingLow), ("eqMid", before.outgoingMid, after.outgoingMid),
                  ("eqHigh", before.outgoingHigh, after.outgoingHigh)]
        case .incoming:
            eq = [("eqLow", before.incomingLow, after.incomingLow), ("eqMid", before.incomingMid, after.incomingMid),
                  ("eqHigh", before.incomingHigh, after.incomingHigh)]
        }
        let other: [(String, AutomationTarget)] = [("filter", .filter(role)), ("fxWet", .fxWet(role)),
                                                   ("playbackRate", .playbackRate(role)), ("trim", .trimDB(role))]
        return eq + other.map { ($0.0, model.value($0.1, beat - 1e-7), model.value($0.1, beat)) }
    }

    /// Lane table plus the gain model.
    private struct Model {
        let lanes: [AutomationTarget: AutomationLane]
        let incomingRate: Double
        let firstBeat: Double

        init(_ recipe: TransitionRecipe) {
            var table: [AutomationTarget: AutomationLane] = [:]
            for lane in recipe.lanes where table[lane.target] == nil { table[lane.target] = lane }
            lanes = table
            incomingRate = recipe.tempo.incomingRate
            firstBeat = min(0, recipe.incomingStartBeat)
        }

        func value(_ target: AutomationTarget, _ beat: Double) -> Double {
            let base = AutomationEvaluator.baseline(target, incomingRate: incomingRate)
            guard let lane = lanes[target] else { return base }
            return AutomationEvaluator.value(of: lane, at: beat, baseline: base)
        }

        func snapshot(at beat: Double) -> Snapshot {
            let c = min(1, max(0, value(.crossfaderToIncoming, beat)))
            let crossOut = c < 0.9 ? 1.0 : max(0, (1 - c) / 0.1)
            let crossIn = c > 0.1 ? 1.0 : max(0, c / 0.1)
            return Snapshot(
                outgoingGain: value(.channelFader(.outgoing), beat) * crossOut,
                incomingGain: value(.channelFader(.incoming), beat) * crossIn,
                outgoingLow: value(.eqLow(.outgoing), beat), outgoingMid: value(.eqMid(.outgoing), beat),
                outgoingHigh: value(.eqHigh(.outgoing), beat),
                incomingLow: value(.eqLow(.incoming), beat), incomingMid: value(.eqMid(.incoming), beat),
                incomingHigh: value(.eqHigh(.incoming), beat))
        }
    }
}
