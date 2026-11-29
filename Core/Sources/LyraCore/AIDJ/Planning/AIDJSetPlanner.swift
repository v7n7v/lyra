import Foundation

// B4: the set planner. The model is the brain (it only chooses from the candidate list by id and proposes songs to
// look up), the ranker is the safety net: with no provider, no budget, a failure, a timeout or an invalid answer the
// plan is built from the ranking alone, so the music never stops. Only `CancellationError` is ever thrown.

@MainActor
public final class AIDJSetPlanner: SetPlanning {
    private let provider: () -> (any AIProvider)?
    private let budget: AITokenBudget?
    private weak var log: (any AIDJDecisionLogging)?

    /// Hard limit for one planning call.
    public var timeoutSeconds: Double = 30

    public init(provider: @escaping () -> (any AIProvider)?, budget: AITokenBudget?, log: (any AIDJDecisionLogging)?) {
        self.provider = provider
        self.budget = budget
        self.log = log
    }

    public func initialPlan(_ context: PlanningContext) async throws -> SetPlan {
        try await plan(context, initial: true)
    }

    public func nextPicks(_ context: PlanningContext) async throws -> SetPlan {
        try await plan(context, initial: false)
    }

    // MARK: Flow

    private func plan(_ context: PlanningContext, initial: Bool) async throws -> SetPlan {
        try Task.checkCancellation()
        guard let provider = provider() else { return fallback(context, initial: initial, reason: "no AI provider configured") }
        if let budget, !budget.canSpend { return fallback(context, initial: initial, reason: "token budget reached") }

        let request = AIDJPrompts.plannerRequest(context, initial: initial, timeout: timeoutSeconds)
        let response: AIResponse
        do {
            response = try await AIDJProviderCall.complete(provider, request, timeout: timeoutSeconds)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return fallback(context, initial: initial, reason: AIDJFailureReason.describe(error))
        }
        try Task.checkCancellation()

        budget?.record(response.usage)
        log?.log(AIDJDecision(kind: .aiUsage, detail: [
            "purpose": initial ? "initial plan" : "next picks",
            "inputTokens": String(response.usage.inputTokens),
            "outputTokens": String(response.usage.outputTokens),
            "model": AIDJText.clean(response.model, max: 100),
        ]))

        guard let parsed = AIDJPlanParser.parse(response.json, context: context, initial: initial) else {
            return fallback(context, initial: initial, reason: "the AI answer was not valid JSON for the plan")
        }

        // Fill what the model missed (invented, played, repeated or too-close picks) from the ranking.
        var picks = parsed.picks
        var filled = 0
        let wanted = context.ranked.isEmpty ? 0 : max(1, context.picksWanted)
        if picks.count < wanted {
            let accepted = Set(picks.map(\.videoID))
            let pool = Dictionary(context.ranked.map { ($0.candidate.videoID, $0.candidate) }, uniquingKeysWith: { a, _ in a })
            let virtualPlayed = context.played + picks.compactMap { pool[$0.videoID] }
            let extra = AIDJRankerPlan.picks(from: context.ranked, played: virtualPlayed, wanted: wanted - picks.count,
                                             excluding: accepted, relaxWhenEmpty: picks.isEmpty)
            filled = extra.count
            picks += extra
        }

        log?.log(AIDJDecision(kind: .planReceived, detail: [
            "purpose": initial ? "initial plan" : "next picks",
            "picks": String(picks.count),
            "filledFromRanking": String(filled),
            "rejectedPicks": String(parsed.rejectedPicks),
            "discover": String(parsed.discover.count),
            "arcSegments": String(parsed.arc.count),
        ]))
        return SetPlan(arc: parsed.arc, picks: picks, discover: parsed.discover, isFallback: false)
    }

    /// The ranker-only plan: picks from the ranking (no played songs, artists spaced) and, for the initial plan,
    /// the profile's own arc.
    private func fallback(_ context: PlanningContext, initial: Bool, reason: String) -> SetPlan {
        log?.log(AIDJDecision(kind: .fallback, detail: [
            "component": "set planner",
            "reason": reason,
            "purpose": initial ? "initial plan" : "next picks",
        ]))
        let picks = AIDJRankerPlan.picks(from: context.ranked, played: context.played, wanted: max(1, context.picksWanted))
        let arc = initial ? AIDJRankerPlan.arcSegments(for: context.profile) : []
        return SetPlan(arc: arc, picks: picks, discover: [], isFallback: true)
    }
}
