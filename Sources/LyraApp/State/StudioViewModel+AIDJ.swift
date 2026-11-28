import Foundation
import ObjectiveC
import LyraCore

// B5: AIDJHost conformance and the session wiring. The session itself lives in LyraCore
// (`AIDJSessionController`); this file connects it to the queue, the Autopilot, the settings and key lock.

/// In-memory bookkeeping for AI DJ sets. Hangs off the view model (an extension cannot add stored
/// properties); never persisted.
@MainActor
final class AIDJAppState {
    /// True from `startAIDJ` until the set ends. The never-dry queue refill checks it every 2 Hz tick, so it is a
    /// plain flag: asking `aiDJSession` would build the whole session lazily.
    var setIsRunning = false
    /// Key lock as it was before the set turned it on (nil = the set did not touch it).
    var keyLockBeforeSet: Bool?
    /// Whether key lock had ever been set before the set: if not, the decks go back to their defaults
    /// (local varispeed, streams on WebKit's pitch-preserving default) rather than to an explicit "off".
    var keyLockWasSetBeforeSet = true
    /// Connection check bookkeeping: stale results are dropped, and a ready result is reused for 10 minutes.
    var connectionGeneration = 0
    var lastConnectionCheck: Date?
    var lastConnectionConfig: AIProviderConfig?
    /// The session behind the flag, so the refill pause can follow the co-pilot's "nothing queued, nothing
    /// proposed" state (the music must never go dry).
    weak var session: AIDJSessionController?
}

// The session frames each set's JSONL file (ai_sessions/*.jsonl) through `AIDJSessionLogging`.
extension AIDJDecisionLog: AIDJSessionLogging {}

private nonisolated(unsafe) var aiDJAppStateKey: UInt8 = 0

/// Whether the AI provider answers. Drives the AI DJ keycap's LED and the start card's connection line.
enum AIDJConnectionStatus: Equatable {
    /// No key saved (and the provider needs one): the AI DJ runs on the ranking alone.
    case notConfigured
    case checking
    case ready(provider: String, model: String)
    case failed(String)

    var isReady: Bool { if case .ready = self { return true } else { return false } }
}

extension StudioViewModel: AIDJHost {
    var aiDJState: AIDJAppState {
        if let existing = objc_getAssociatedObject(self, &aiDJAppStateKey) as? AIDJAppState { return existing }
        let created = AIDJAppState()
        objc_setAssociatedObject(self, &aiDJAppStateKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    /// True while an AI DJ set warms up or plays: the never-dry queue refill pauses (the set tops itself up).
    var aiDJSetIsRunning: Bool {
        let state = aiDJState
        guard state.setIsRunning else { return false }
        return state.session?.pausesQueueRefill ?? true
    }

    /// An AI DJ set starts with its own picks: tracks left cued on the decks are not played first.
    public func setAutopilotEnabled(_ on: Bool) {
        if autopilotIsEnabled != on { toggleAutopilot(ignoringLoadedTracks: on) }
    }

    public func analysis(forTrackID trackID: String) -> TrackAnalysis? {
        cueStore.analysis(for: trackID)
    }

    /// YouTube Music songs from Mix History, most played first (the AI DJ's "your library" source).
    public func libraryTracks() -> [TrackCandidate] {
        var counts: [String: Int] = [:]
        var latest: [String: TrackMetadata] = [:]
        for entry in cueStore.recentHistory(limit: 500) {
            guard case .youtubeMusic = entry.track.source, !entry.track.title.isEmpty else { continue }
            let id = entry.track.id
            guard id.count == 11 else { continue }
            counts[id, default: 0] += 1
            if latest[id] == nil { latest[id] = entry.track }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.compactMap { id, plays in
            guard let track = latest[id], !track.title.isEmpty else { return nil }
            return TrackCandidate(videoID: id, title: track.title, artist: track.artist,
                                  durationSeconds: track.duration > 0 ? track.duration : nil,
                                  artworkURL: track.artworkURL, tags: ["your-library", "plays:\(plays)"])
        }
    }

    /// Stays off by default (the AI DJ does not turn it on; stream beat-matching is reported by the analysis package).
    public func setBeatMatchStreams(_ on: Bool) {
        autopilot.beatMatchStreamingIncoming = on
    }

    // MARK: Session wiring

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
        let session = AIDJSessionController(host: self, dependencies: dependencies)
        // Each set gets a planner and an advisor built around its own token budget.
        session.makeBudgetedBrains = { budget in
            (planner: AIDJSetPlanner(provider: providerFactory, budget: budget, log: log),
             advisor: AIDJTransitionAdvisor(provider: providerFactory, budget: budget, log: log))
        }
        session.onSessionEnded = { [weak self] in self?.aiDJSessionDidEnd() }
        return session
    }

    /// Sends the provider a tiny test request and publishes the result (`aiDJConnection`). Without `force`, a
    /// ready result for the same provider and model is reused for 10 minutes and a running check is not repeated.
    func checkAIDJConnection(force: Bool = false) {
        let state = aiDJState
        let config = settings.aiDJ.provider
        guard aiDJProviderConfigured else {
            state.connectionGeneration += 1
            state.lastConnectionConfig = nil
            aiDJConnection = .notConfigured
            return
        }
        if !force, state.lastConnectionConfig == config {
            switch aiDJConnection {
            case .checking: return
            case .ready:
                if let last = state.lastConnectionCheck, Date().timeIntervalSince(last) < 600 { return }
            default: break
            }
        }
        state.connectionGeneration += 1
        let generation = state.connectionGeneration
        state.lastConnectionConfig = config
        aiDJConnection = .checking
        let secrets = aiSecrets
        Task { [weak self] in
            let result = await AIProviderFactory.testConnection(config: config, secrets: secrets)
            guard let self, self.aiDJState.connectionGeneration == generation else { return }
            self.recordAIDJConnection(result, config: config)
        }
    }

    /// Publishes a connection test result (also used by the Test button in Settings ▸ AI DJ).
    func recordAIDJConnection(_ result: Result<String, AIProviderError>, config: AIProviderConfig) {
        guard config == settings.aiDJ.provider else { return }
        let state = aiDJState
        state.connectionGeneration += 1
        state.lastConnectionConfig = config
        state.lastConnectionCheck = Date()
        switch result {
        case .success(let model):
            let shown = !model.isEmpty ? model : (!config.model.isEmpty ? config.model : (config.kind == .anthropic ? config.kind.modelHint : ""))
            aiDJConnection = .ready(provider: config.kind.displayName, model: shown)
        case .failure(let error):
            aiDJConnection = .failed(error.userMessage)
        }
    }

    /// Whether an AI provider is ready (a key in the Keychain, or a local server that needs none).
    /// Reads the Keychain: call it when a view appears, not on every redraw.
    var aiDJProviderConfigured: Bool {
        let config = settings.aiDJ.provider
        return !config.kind.requiresKey || aiSecrets.secret(for: .aiProvider(config.kind)) != nil
    }

    /// Starts a set: remembers the request, applies the settings to the session, turns key lock on (when the
    /// setting says so) and lets the session find songs. Autopilot is switched on once the first songs are queued.
    public func startAIDJ(_ request: AIDJSessionRequest) {
        let session = aiDJSession
        switch session.phase {
        case .off, .failed: break
        case .warmingUp, .playing: return
        }
        let ai = settings.aiDJ
        session.tokenCap = ai.sessionTokenCap
        session.coPilotTimeout = ai.coPilotTimeout
        updateSettings { $0.aiDJ.lastRequest = request }

        let state = aiDJState
        state.setIsRunning = true
        state.session = session
        if ai.keyLockDuringSets {
            if state.keyLockBeforeSet == nil {
                state.keyLockBeforeSet = keyLockEnabled
                state.keyLockWasSetBeforeSet = keyLockWasSet
            }
            setKeyLock(true)
        }
        // Ge'ez titles and transliterations match better when the resolver knows the set is Ethiopian.
        (session.dependencies.resolver as? YouTubeMusicResolver)?.isEthiopianContext = request.genre == .ethiopian
        statusMessage = "AI DJ: finding songs"
        session.start(request)
    }

    /// Ends the set. Autopilot keeps playing what is still queued.
    public func stopAIDJ() {
        // `stop()` calls `aiDJSessionDidEnd` itself (a set that already failed handled it when it failed).
        guard aiDJSession.isActive else { return }
        aiDJSession.stop()
    }

    /// The set ended (stopped, or failed before it began): the queue refill resumes and key lock goes back.
    func aiDJSessionDidEnd() {
        let state = aiDJState
        state.setIsRunning = false
        if let before = state.keyLockBeforeSet {
            state.keyLockBeforeSet = nil
            if state.keyLockWasSetBeforeSet { setKeyLock(before) } else { resetKeyLockToDefaults() }
        }
        if case .failed(let message) = aiDJSession.phase {
            statusMessage = message
        } else {
            statusMessage = "AI DJ stopped: Autopilot keeps playing the queue"
        }
    }
}
