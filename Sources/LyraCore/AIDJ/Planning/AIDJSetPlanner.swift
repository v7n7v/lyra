import Foundation

// B4 owns this file. SCAFFOLD PLACEHOLDER: B4 implements the LLM planner, the ranker-only fallback and validation.

@MainActor
public final class AIDJSetPlanner: SetPlanning {
    private let provider: () -> (any AIProvider)?
    private let budget: AITokenBudget?
    private weak var log: (any AIDJDecisionLogging)?

    public init(provider: @escaping () -> (any AIProvider)?, budget: AITokenBudget?, log: (any AIDJDecisionLogging)?) {
        self.provider = provider
        self.budget = budget
        self.log = log
    }

    public func initialPlan(_ context: PlanningContext) async throws -> SetPlan { fallback(context) }
    public func nextPicks(_ context: PlanningContext) async throws -> SetPlan { fallback(context) }

    private func fallback(_ context: PlanningContext) -> SetPlan {
        let picks = context.ranked.prefix(max(1, context.picksWanted))
            .map { SetPick(videoID: $0.candidate.videoID, reason: "Top of the ranking") }
        return SetPlan(picks: Array(picks), isFallback: true)
    }
}
