import Foundation

// B4 owns this file. SCAFFOLD PLACEHOLDER: B4 implements playbook-based advice (the model only for moments).

@MainActor
public final class AIDJTransitionAdvisor: AIDJTransitionAdvising {
    private let provider: () -> (any AIProvider)?
    private let budget: AITokenBudget?
    private weak var log: (any AIDJDecisionLogging)?

    public init(provider: @escaping () -> (any AIProvider)?, budget: AITokenBudget?, log: (any AIDJDecisionLogging)?) {
        self.provider = provider
        self.budget = budget
        self.log = log
    }

    public func advice(outgoing: QueueItem, incoming: QueueItem) -> TransitionAdvice? { nil }
    public func prepare(outgoing: QueueItem, incoming: QueueItem, context: AdviceContext) async {}
    public func reset() {}
}
