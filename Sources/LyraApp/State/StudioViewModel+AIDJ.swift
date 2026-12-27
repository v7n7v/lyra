import Combine
import Foundation
import ObjectiveC
import LyraCore

// B5: AIDJ host conformance and the session wiring. The session itself lives in LyraCore
// (`AIDJSessionController`); this file connects it to the queue, the Autopilot, the settings and key lock.
// Overhaul E1: one session behind both AI DJ keys, in either source mode (My queue, Pick for me); the
// continuation (when the queue ends) lives in the session, so nothing here refills the queue any more.

/// In-memory bookkeeping for AI DJ sessions. Hangs off the view model (an extension cannot add stored
/// properties); never persisted.
@MainActor
final class AIDJAppState {
    /// True from the moment a session starts (any source) until it ends. A plain flag: asking `aiDJSession`
    /// would build the whole session lazily.
    var setIsRunning = false
    /// True while the app itself starts, stops or restarts the session: the Autopilot's on/off changes it causes
    /// must not start or stop a session a second time.
    var transitioning = false
    /// Keeps the session's published genre guess flowing into `aiDJMerge`.
    var cancellables = Set<AnyCancellable>()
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
// `@retroactive`: both live in LyraCore, which is now another package (Core), so the compiler asks for the marker.
extension AIDJDecisionLog: @retroactive AIDJSessionLogging {}

private nonisolated(unsafe) var aiDJAppStateKey: UInt8 = 0

/// Whether the AI provider answers. Drives the color of the AI DJ's key and the options' connection line.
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

    /// True while an AI DJ *set* (Pick for me) warms up or plays. A queue-only session is not a set.
    var aiDJSetIsRunning: Bool {
        let state = aiDJState
        guard state.setIsRunning else { return false }
        return state.session?.pausesQueueRefill ?? true
    }

    // MARK: Continuation host (what the session reads when the queue runs dry)

    /// The local library as queueable items. Never the Learn Lyra sample songs: they are for lessons, not for a set.
    public func continuationLibrary() -> [QueueItem] {
        localLibraryFiles.filter { TutorialSampleLibrary.sample(forFileURL: $0) == nil }.map { url -> QueueItem in
            let parts = QueueIntake.filenameParts(url)
            return QueueItem(source: .local(path: url.path), title: parts.title, artist: parts.artist)
        }
    }

    /// Mix history, as plays that can be queued again (Learn Lyra samples left out).
    public func continuationHistory() -> [AIDJRecentPlay] {
        history.filter { !TutorialSampleLibrary.isSample(title: $0.track.title, artist: $0.track.artist) }
            .compactMap { entry -> AIDJRecentPlay? in
                guard let play = QueueRefill.historyPlay(from: entry) else { return nil }
                return AIDJRecentPlay(item: play.item, analysis: cueStore.analysis(for: play.item.trackID), tags: [],
                                      playedAt: play.playedAt)
            }
    }

    /// The song on air: the one playing deck, or the incoming deck while two play (a transition).
    public func continuationCurrentItem() -> QueueItem? {
        let playing = DeckID.allCases.filter { isPlaying($0) }
        let deck: DeckID
        switch playing.count {
        case 1: deck = playing[0]
        case 2: deck = autopilotOutgoingDeck == .a ? .b : .a
        default: return nil
        }
        guard let track = deckState(deck).track else { return nil }
        return equivalentQueueItem(for: track)
    }

    /// A continuation pick must still be loadable: the file exists, or the streaming ID is well formed.
    public func continuationIsPlayable(_ item: QueueItem) -> Bool {
        switch item.source {
        case .local(let path): return FileManager.default.isReadableFile(atPath: path)
        case .youtube(let videoID): return Self.isValidYouTubeVideoID(videoID)
        case .stream(let service, let trackID): return service.isValidTrackID(trackID)
        }
    }

    public func continuationQueueRoom() -> Int { max(0, QueueIntake.maxQueueSize - queue.items.count) }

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
        // The genre the continuation reads (or was told) flows into the store the keys and Up next observe.
        session.$continuationGenre.removeDuplicates().sink { [weak self] guess in
            MainActor.assumeIsolated { self?.aiDJMerge.lastGenreGuess = guess }
        }.store(in: &aiDJState.cancellables)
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

    // MARK: Starting and stopping

    /// The session's settings for a new run: the token cap, the co-pilot timeout and "When the queue ends".
    private func prepareAIDJSession(_ session: AIDJSessionController) {
        let ai = settings.aiDJ
        session.tokenCap = ai.sessionTokenCap
        session.coPilotTimeout = ai.coPilotTimeout
        session.whenQueueEnds = settings.autopilot.continueWhenQueueEnds ? .keepGoing : .stop
        let state = aiDJState
        state.session = session
        state.setIsRunning = true
    }

    /// Starts a set (Pick for me): remembers the request, applies the settings to the session, turns key lock on (when
    /// the setting says so) and lets the session find songs. Autopilot is switched on once the first songs are queued.
    /// A queue-only session that is running is replaced by the set (the Autopilot keeps running).
    public func startAIDJ(_ request: AIDJSessionRequest) {
        let session = aiDJSession
        let state = aiDJState
        switch session.phase {
        case .off, .failed: break
        case .warmingUp: return
        case .playing:
            // A set already plays; a queue-only session gives way to the set.
            guard session.isQueueDriven else { return }
            state.transitioning = true
            session.stop()
            state.transitioning = false
        }
        let ai = settings.aiDJ
        updateSettings {
            $0.aiDJ.lastRequest = request
            $0.aiDJ.source = .pickForMe
        }
        prepareAIDJSession(session)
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
        state.transitioning = true
        session.start(source: .pickForMe(request))
        state.transitioning = false
        aiDJMerge.sessionSource = .pickForMe
        refreshAIDJKeyStatus()
    }

    /// Starts the queue-only session (My queue): the Autopilot mixes what is loaded and queued, the session adds
    /// nothing while there is something to play, and keeps going (or stops) when the queue ends. Turns the Autopilot
    /// on when it is off; a song already on a deck counts as the first song.
    public func startQueueAIDJ() {
        let session = aiDJSession
        let state = aiDJState
        switch session.phase {
        case .off, .failed: break
        case .warmingUp, .playing: return
        }
        prepareAIDJSession(session)
        // The AI DJ's own picks are gone from the queue-only run: a set's key lock and Ge'ez context stay off.
        (session.dependencies.resolver as? YouTubeMusicResolver)?.isEthiopianContext = false
        state.transitioning = true
        if !autopilotIsEnabled { toggleAutopilot() }
        session.start(source: .yourQueue)
        state.transitioning = false
        aiDJMerge.sessionSource = .yourQueue
        statusMessage = ConsoleWords.aiDJStarted(hasSongs: !queue.items.isEmpty || DeckID.allCases.contains { isLoaded($0) })
        refreshAIDJKeyStatus()
    }

    /// Starts the AI DJ from the stored setup ("What to play").
    func startAIDJFromSetup() {
        let setup = aiDJSetup
        switch setup.source {
        case .yourQueue: startQueueAIDJ()
        case .pickForMe: startAIDJ(setup.request)
        }
    }

    /// Turns the AI DJ off: the session ends and the Autopilot stops mixing. The songs on the decks keep playing.
    public func stopAIDJ() {
        let state = aiDJState
        state.transitioning = true
        defer { state.transitioning = false }
        // `stop()` calls `aiDJSessionDidEnd` itself (a set that already failed handled it when it failed).
        if state.setIsRunning, aiDJSession.isActive { aiDJSession.stop() }
        if autopilotIsEnabled { toggleAutopilot() }
        statusMessage = "AI DJ off"
        refreshAIDJKeyStatus()
    }

    /// Stops a set's own picks and keeps mixing your queue (the continuation still follows "When the queue ends").
    /// What the old Stop on the AI DJ strip did, now that the Autopilot and the AI DJ are one.
    public func stopAIDJPicks() {
        let state = aiDJState
        guard state.setIsRunning, aiDJSession.isActive, !aiDJSession.isQueueDriven else { return }
        state.transitioning = true
        aiDJSession.stop()
        state.transitioning = false
        if autopilotIsEnabled { startQueueAIDJ() } else { refreshAIDJKeyStatus() }
    }

    /// The session ended (stopped, finished, or failed before it began): key lock goes back and the status says why.
    ///
    /// An end the app did not start itself (the strip's or panel's Stop and Close, a set that failed or ran its
    /// course) keeps the AI DJ key and AUTO one switch: a set hands over to the queue-only session (the old Stop's
    /// promise, "keeps playing the queue"), and a stopped queue-only run turns AUTO off (`AIDJSessionEndPolicy`).
    func aiDJSessionDidEnd() {
        let state = aiDJState
        // The ended session's source, read before it is cleared (`activeSource` is already nil by now).
        let endedSource = aiDJMerge.sessionSource
        state.setIsRunning = false
        aiDJMerge.sessionSource = nil
        if let before = state.keyLockBeforeSet {
            state.keyLockBeforeSet = nil
            if state.keyLockWasSetBeforeSet { setKeyLock(before) } else { resetKeyLockToDefaults() }
        }
        let session = aiDJSession
        var failure: String?
        if case .failed(let message) = session.phase { failure = message }
        let action = AIDJSessionEndPolicy.action(
            endedSource: endedSource, failed: failure != nil, endedWithTheQueue: session.endedWithTheQueue,
            appInitiated: state.transitioning, autopilotOn: autopilotIsEnabled)
        if let failure {
            statusMessage = failure
        } else if session.endedWithTheQueue {
            statusMessage = Self.queueEndedMessage
        } else if !state.transitioning {
            statusMessage = "AI DJ stopped"
        }
        switch action {
        case .none:
            break
        case .turnAutopilotOff:
            state.transitioning = true
            toggleAutopilot()
            state.transitioning = false
        case .restartQueue:
            // Deferred: the end can arrive from inside the session's own start-up task, which must unwind first.
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.autopilotIsEnabled, !self.aiDJState.setIsRunning else { return }
                self.startQueueAIDJ()
                self.statusMessage = failure.map { "\($0) The AI DJ goes on with Up next." }
                    ?? "The set has ended. The AI DJ goes on with Up next"
            }
        }
        refreshAIDJKeyStatus()
    }

    // MARK: Keeping the session and the Autopilot as one

    /// The Autopilot turned on or off by some other route (the AUTO key, the menu, Lite mode, a lesson): the AI DJ
    /// follows, so "AUTO" and "AI DJ" are always the same switch. On without a session starts My queue; off ends it.
    func autopilotEnabledChanged(_ enabled: Bool) {
        let state = aiDJState
        guard !state.transitioning else { return }
        if enabled {
            guard !state.setIsRunning else { return }
            // Not before the app has started (settings and decks are not ready yet).
            let session = aiDJSession
            switch session.phase {
            case .off, .failed: break
            case .warmingUp, .playing: return
            }
            prepareAIDJSession(session)
            state.transitioning = true
            session.start(source: .yourQueue)
            state.transitioning = false
            aiDJMerge.sessionSource = .yourQueue
            refreshAIDJKeyStatus()
        } else {
            guard state.setIsRunning, aiDJSession.isActive else { return }
            state.transitioning = true
            aiDJSession.stop()
            state.transitioning = false
            refreshAIDJKeyStatus()
        }
    }

    /// "When the queue ends" changed: a running session follows at once.
    func pushQueueEndBehaviorToSession(_ keepGoing: Bool) {
        let state = aiDJState
        guard state.setIsRunning, let session = state.session else { return }
        session.whenQueueEnds = keepGoing ? .keepGoing : .stop
    }
}
