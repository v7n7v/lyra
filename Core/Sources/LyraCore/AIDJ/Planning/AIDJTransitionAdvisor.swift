import Foundation

// B4: the transition advisor. The choice of transition is deterministic (the genre playbook, filtered by what the
// two songs' analyses can support and weighted by the energy direction). The model is consulted only to pick a
// "moment" for the rare big transitions, and any failure keeps the deterministic answer. Advice is precomputed per
// queue pair so the Autopilot can read it synchronously inside its plan step.

@MainActor
public final class AIDJTransitionAdvisor: AIDJTransitionAdvising {
    private struct PairKey: Hashable {
        var outgoing: UUID
        var incoming: UUID
    }

    private let provider: () -> (any AIProvider)?
    private let budget: AITokenBudget?
    private weak var log: (any AIDJDecisionLogging)?

    private var cache: [PairKey: TransitionAdvice] = [:]
    private var order: [PairKey] = []
    private var generation = 0
    private static let maxCached = 64

    /// Hard limit for the (optional) moment call: the mix is near, so this is short.
    public var timeoutSeconds: Double = 15

    public init(provider: @escaping () -> (any AIProvider)?, budget: AITokenBudget?, log: (any AIDJDecisionLogging)?) {
        self.provider = provider
        self.budget = budget
        self.log = log
    }

    public func advice(outgoing: QueueItem, incoming: QueueItem) -> TransitionAdvice? {
        cache[PairKey(outgoing: outgoing.id, incoming: incoming.id)]
    }

    public func reset() {
        generation += 1
        cache.removeAll()
        order.removeAll()
    }

    public func forgetAdvice(involving itemIDs: Set<UUID>) {
        guard !itemIDs.isEmpty else { return }
        let stale = cache.keys.filter { itemIDs.contains($0.outgoing) || itemIDs.contains($0.incoming) }
        guard !stale.isEmpty else { return }
        for key in stale { cache[key] = nil }
        order.removeAll { key in stale.contains(key) }
    }

    public func prepare(outgoing: QueueItem, incoming: QueueItem, context: AdviceContext) async {
        let key = PairKey(outgoing: outgoing.id, incoming: incoming.id)
        if cache[key] != nil { return }
        let started = generation

        var advice = Self.deterministicAdvice(context: context, outgoingIsLocal: outgoing.source.isLocal)
        var source = "deterministic"

        if let wanted = advice.moment, let provider = provider(), budget?.canSpend != false {
            let allowed = context.profile.moments
            if !allowed.isEmpty {
                let request = AIDJPrompts.momentRequest(context, allowed: allowed, wanted: wanted, timeout: timeoutSeconds)
                do {
                    let response = try await AIDJProviderCall.complete(provider, request, timeout: timeoutSeconds)
                    budget?.record(response.usage)
                    log?.log(AIDJDecision(kind: .aiUsage, videoID: context.incoming?.videoID, detail: [
                        "purpose": "transition moment",
                        "inputTokens": String(response.usage.inputTokens),
                        "outputTokens": String(response.usage.outputTokens),
                        "model": AIDJText.clean(response.model, max: 100),
                    ]))
                    if let choice = Self.parseMoment(response.json, allowed: allowed) {
                        advice = Self.applying(choice, to: advice, outgoingIsLocal: outgoing.source.isLocal)
                        source = "model"
                    } else {
                        log?.log(AIDJDecision(kind: .fallback, videoID: context.incoming?.videoID, detail: [
                            "component": "transition advisor", "reason": "the AI answer was not a valid moment",
                        ]))
                    }
                } catch is CancellationError {
                    return
                } catch {
                    if Task.isCancelled { return }
                    log?.log(AIDJDecision(kind: .fallback, videoID: context.incoming?.videoID, detail: [
                        "component": "transition advisor", "reason": AIDJFailureReason.describe(error),
                    ]))
                }
            }
        }

        // A reset (or a newer session) while the model was thinking: this answer is stale.
        guard started == generation else { return }
        store(advice, for: key)
        log?.log(AIDJDecision(kind: .adviceGiven, videoID: context.incoming?.videoID, detail: [
            "kinds": advice.preferredKinds.prefix(4).map(\.rawValue).joined(separator: ","),
            "moment": advice.moment?.rawValue ?? "none",
            "intensity": String(format: "%.2f", advice.intensity),
            "source": source,
            "reason": advice.reason,
        ]))
    }

    private func store(_ advice: TransitionAdvice, for key: PairKey) {
        if cache[key] == nil { order.append(key) }
        cache[key] = advice
        while order.count > Self.maxCached {
            cache.removeValue(forKey: order.removeFirst())
        }
    }

    // MARK: Deterministic playbook

    /// Kinds that beat-match the two tracks (and so need grids on both).
    private static let beatMatchedKinds: Set<TransitionKind> = [.eqBlend, .filterSweep, .tempoRampBlend]
    private static let risingKinds: Set<TransitionKind> = [.riserBuild, .filterSweep, .loopRoll]
    private static let fallingKinds: Set<TransitionKind> = [.echoOut, .reverbWash, .crossfade]

    /// The advice the playbook gives for a pair, with no model involved.
    static func deterministicAdvice(context: AdviceContext, outgoingIsLocal: Bool = true) -> TransitionAdvice {
        let profile = context.profile
        let outGrid = context.outgoingAnalysis?.grid
        let inGrid = context.incomingAnalysis?.grid
        let bothGrids = (outGrid?.bpm ?? 0) > 0 && (inGrid?.bpm ?? 0) > 0
        let confident = bothGrids
            && (outGrid?.confidence ?? 0) >= profile.minGridConfidenceForLongBlend
            && (inGrid?.confidence ?? 0) >= profile.minGridConfidenceForLongBlend

        // Energy direction: the incoming song against the outgoing one (analysis, else the model's hint).
        let outEnergy = context.outgoingAnalysis?.energy?.score ?? context.outgoing?.estimatedEnergy
        let inEnergy = context.incomingAnalysis?.energy?.score ?? context.incoming?.estimatedEnergy ?? context.targetEnergy
        let delta = outEnergy.map { inEnergy - $0 } ?? 0
        let rising = delta >= 1.5
        let falling = delta <= -1.5

        // Feasibility, then weights.
        var entries: [(entry: PlaybookEntry, weight: Double)] = []
        for original in profile.playbook where original.weight.isFinite && original.weight > 0 {
            var entry = original
            if beatMatchedKinds.contains(entry.kind) {
                if !bothGrids { continue }
                if !confident {
                    // No trustworthy grid: no long beat-matched blend. A short one stays only when the kind can be that short.
                    if entry.kind == .tempoRampBlend || entry.minBeats > 8 { continue }
                    entry.maxBeats = min(entry.maxBeats, 8)
                }
            }
            var weight = entry.weight
            if rising, risingKinds.contains(entry.kind) { weight *= 1.4 }
            if falling, fallingKinds.contains(entry.kind) { weight *= 1.4 }
            if rising, fallingKinds.contains(entry.kind) { weight *= 0.8 }
            if falling, risingKinds.contains(entry.kind) { weight *= 0.8 }
            entries.append((entry, weight))
        }
        if entries.isEmpty {
            entries = [(PlaybookEntry(kind: .echoOut, weight: 1, minBeats: 8, maxBeats: 16), 1),
                       (PlaybookEntry(kind: .quickCut, weight: 0.5, minBeats: 4, maxBeats: 4), 0.5)]
        }
        // Heaviest first; the playbook's own order breaks ties.
        let sorted = entries.enumerated().sorted {
            $0.element.weight != $1.element.weight ? $0.element.weight > $1.element.weight : $0.offset < $1.offset
        }.map(\.element)

        var kinds: [TransitionKind] = []
        for item in sorted where !kinds.contains(item.entry.kind) { kinds.append(item.entry.kind) }

        // The advice carries ONE length range, which the selector applies to whichever kind it honours. On grids the
        // profile does not trust, a beat-matched kind survives only as the first choice (capped at 8 beats, and the
        // whole range is then capped with it); behind another kind it would escape the cap, so it is dropped.
        var capBeatMatched = false
        if !confident {
            if let first = kinds.first, beatMatchedKinds.contains(first) {
                capBeatMatched = true
            } else {
                kinds.removeAll { beatMatchedKinds.contains($0) }
            }
        }

        // One length range for the advice: the span of the three preferred kinds.
        let top = sorted.filter { kinds.prefix(3).contains($0.entry.kind) }
        let minBeats = top.map(\.entry.minBeats).min()
        var maxBeats = top.map(\.entry.maxBeats).max()
        if capBeatMatched { maxBeats = maxBeats.map { min($0, 8) } }

        let intensity = context.targetEnergy.isFinite ? min(max(context.targetEnergy / 10, 0), 1) : 0.5

        var moment: TransitionMoment?
        if let wanted = context.momentWanted, profile.moments.contains(wanted),
           context.momentsInLast10Minutes < profile.momentsPer10Minutes {
            moment = wanted
        }
        if moment == .brakeCut, !outgoingIsLocal { moment = .echoFreeze }

        var reason: String
        if let first = kinds.first {
            let why = rising ? "energy rising" : (falling ? "energy easing" : "holding the energy")
            reason = "\(profile.genre.displayName) playbook: \(why), \(kindLabel(first)) first"
            if !confident { reason += bothGrids ? " (grids not steady enough for a long blend)" : " (no beat grid on one of the songs)" }
        } else {
            reason = "\(profile.genre.displayName) playbook"
        }
        if let moment {
            // Moments are slam-style: lead with the kinds that can carry one (echo out is always on offer).
            let carriers = kinds.filter { RecipeFactory.supports(moment, kind: $0) }
            let others = kinds.filter { !RecipeFactory.supports(moment, kind: $0) }
            kinds = (carriers.isEmpty ? [TransitionKind.echoOut] : carriers) + others
            reason = "Moment: \(momentLabel(moment)) (\(profile.genre.displayName), energy \(String(format: "%.0f", context.targetEnergy)))"
        }
        return TransitionAdvice(preferredKinds: kinds, minLengthBeats: minBeats, maxLengthBeats: maxBeats,
                                intensity: intensity, moment: moment, reason: String(reason.prefix(AIDJPlanParser.maxReasonLength)))
    }

    private static func kindLabel(_ kind: TransitionKind) -> String {
        switch kind {
        case .eqBlend: return "an EQ blend"
        case .filterSweep: return "a filter sweep"
        case .echoOut: return "an echo out"
        case .reverbWash: return "a reverb wash"
        case .loopRoll: return "a loop roll"
        case .riserBuild: return "a riser build"
        case .tempoRampBlend: return "a tempo-ramp blend"
        case .quickCut: return "a quick cut"
        case .spinback: return "a spinback"
        case .crossfade: return "a crossfade"
        }
    }

    private static func momentLabel(_ moment: TransitionMoment) -> String {
        switch moment {
        case .dropSwap: return "drop swap"
        case .echoFreeze: return "echo freeze"
        case .brakeCut: return "brake cut"
        case .filterBuild: return "filter build"
        }
    }

    // MARK: Model answer for a moment

    struct MomentChoice {
        var moment: TransitionMoment
        var reason: String
    }

    /// The model's `{moment, reason}`; nil unless the moment is one of the allowed names.
    static func parseMoment(_ data: Data, allowed: [TransitionMoment]) -> MomentChoice? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = object["moment"] as? String,
              let moment = TransitionMoment(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              allowed.contains(moment) else { return nil }
        let reason = AIDJText.clean(object["reason"] as? String ?? "", max: AIDJPlanParser.maxReasonLength)
        return MomentChoice(moment: moment, reason: reason)
    }

    /// The deterministic advice with the model's moment (and reason) on top; the kinds are reordered so a kind
    /// that can carry the moment comes first.
    static func applying(_ choice: MomentChoice, to advice: TransitionAdvice, outgoingIsLocal: Bool) -> TransitionAdvice {
        var out = advice
        out.moment = choice.moment
        if choice.moment == .brakeCut, !outgoingIsLocal { out.moment = .echoFreeze }
        if let moment = out.moment {
            let carriers = out.preferredKinds.filter { RecipeFactory.supports(moment, kind: $0) }
            let others = out.preferredKinds.filter { !RecipeFactory.supports(moment, kind: $0) }
            out.preferredKinds = (carriers.isEmpty ? [TransitionKind.echoOut] : carriers) + others
        }
        if !choice.reason.isEmpty { out.reason = choice.reason }
        return out
    }
}
