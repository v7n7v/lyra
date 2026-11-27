import Foundation
import LyraCore

// B5 owns this file. SCAFFOLD: AIDJHost conformance and session wiring. B5 completes the wiring
// (budget per session, advisor attached to the Autopilot while a set runs, UI state).

extension StudioViewModel: AIDJHost {
    public func setAutopilotEnabled(_ on: Bool) {
        if autopilotIsEnabled != on { toggleAutopilot() }
    }

    public func analysis(forTrackID trackID: String) -> TrackAnalysis? {
        cueStore.analysis(for: trackID)
    }

    public func setBeatMatchStreams(_ on: Bool) {
        autopilot.beatMatchStreamingIncoming = on
    }

    func makeAIDJSession() -> AIDJSessionController {
        let secrets = aiSecrets
        let log = AIDJDecisionLog()
        let providerFactory: () -> (any AIProvider)? = { [weak self] in
            guard let self else { return nil }
            let config = self.settings.aiDJ.provider
            if config.kind.requiresKey, secrets.secret(for: .aiProvider(config.kind)) == nil { return nil }
            return AIProviderFactory.make(config: config, secrets: secrets)
        }
        let dependencies = AIDJDependencies(
            provider: providerFactory,
            resolver: YouTubeMusicResolver(),
            popularity: PopularityService(secrets: secrets),
            ranker: CandidateRanker(),
            planner: AIDJSetPlanner(provider: providerFactory, budget: nil, log: log),
            advisor: AIDJTransitionAdvisor(provider: providerFactory, budget: nil, log: log),
            log: log,
            profile: { GenreProfileCatalog.profile(for: $0) })
        return AIDJSessionController(host: self, dependencies: dependencies)
    }
}
