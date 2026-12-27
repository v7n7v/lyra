import Foundation
#if canImport(Combine)
import Combine
#endif

// B5: the AI DJ session loop.
//
// The AI is the brain (which songs, in which order, with which transition style); the Autopilot is the hands
// (beat-matching, timing, EQ and FX on the audio clock). This controller finds songs, ranks them, asks the
// planner for the next picks, keeps the queue topped up (hands-free) or proposes songs for approval (co-pilot),
// attaches the transition advisor to the Autopilot and reacts to feedback.
//
// Rules it keeps:
// - The model only ever chooses from menus (candidate IDs); every pick is validated against the ranked pool.
// - Anything that goes wrong after the first song leaves the Autopilot playing what is queued, with a note.
// - Everything runs on the main actor; in-flight tasks are cancelled by `stop()`; the host is held weakly.

public enum AIDJPhase: Sendable, Equatable {
    case off
    /// Finding and ranking songs before the first one plays.
    case warmingUp(String)
    case playing
    case failed(String)
}

@MainActor
public final class AIDJSessionController: ObservableObject {
    @Published public internal(set) var phase: AIDJPhase = .off
    public private(set) weak var host: (any AIDJHost)?
    public let dependencies: AIDJDependencies

    // MARK: Configuration (set by the app before `start`; tests inject the seams)

    /// Token cap for this session (input + output). 0 = no cap.
    public var tokenCap: Int = 400_000
    /// What co-pilot does when nobody answers for `coPilotCountdownSeconds`.
    public var coPilotTimeout: AIDJSettings.CoPilotTimeout = .playAIPick
    public var coPilotCountdownSeconds: Double = 60
    /// AI-picked songs kept upcoming in hands-free mode, and proposals shown in co-pilot mode.
    public var lookahead: Int = 3
    /// Songs the pool is built to before the first pick, and the most songs the ranker narrows to for the model.
    public var poolTarget: Int = 40
    /// Songs found before the first song starts. 1: the set starts on the very first song found (picked by the
    /// ranking alone, no AI round trip); the pool keeps growing and the AI plans the rest while it plays.
    public var firstPickPool: Int = 1
    /// true (default): the set starts on the first song found. false: it waits for a pool of `max(lookahead, 12)`
    /// songs and lets the AI choose the first ones (the earlier behaviour, kept for comparison and tests).
    public var startsOnFirstSong = true
    /// Seconds between automatic top-up retries when the upcoming AI songs run short (queue edited, empty result).
    public var topUpRetrySeconds: Double = 8
    /// Builds the planner and the advisor for a session around its token budget. nil = use `dependencies`.
    public var makeBudgetedBrains: ((AITokenBudget) -> (planner: any SetPlanning, advisor: any AIDJTransitionAdvising))?
    /// Called once when the session ends, for any reason (stop or failure).
    public var onSessionEnded: (() -> Void)?
    /// Wall clock (tests inject one).
    public var now: () -> Date = { Date() }
    /// Run the 1 Hz timer that updates elapsed time and the co-pilot countdown (tests turn it off and call `tick()`).
    public var automaticTicks = true
    /// Whether music is on air. nil = ask the Autopilot's phase.
    public var isMusicPlaying: (() -> Bool)?
    /// What Skip does. nil = `host.autopilot.skipToNext()`.
    public var skipAction: (() -> Void)?
    /// Picks an index in `0..<count` (used by Surprise me; tests make it deterministic).
    public var randomIndex: (Int) -> Int = { Int.random(in: 0..<max(1, $0)) }
    /// "When the queue ends" (the merged AI DJ's setting; the app keeps it in step with the stored settings):
    /// `.keepGoing` continues with songs similar to what was playing, `.stop` ends the session after the last song.
    public var whenQueueEnds: AIDJQueueEndBehavior = .keepGoing
    /// Picks the songs when the queue runs dry. nil = the session builds the default engine (library and history,
    /// genre inference with the session's AI provider, the set's gate, ranker and streaming sources).
    public var continuationProvider: (any AIDJContinuationProviding)?
    /// Songs one continuation adds at most.
    public var continuationBatchSize = 5
    /// Seconds before a continuation that found nothing is tried again for the same song.
    public var continuationRetrySeconds: Double = 30
    /// Tries per song (each costs a genre guess and, with a key, a gate call).
    public var continuationMaxAttempts = 3

    // MARK: Published state (the UI binds to these)

    @Published public internal(set) var request: AIDJSessionRequest?
    /// Co-pilot proposals waiting for Approve / Swap / Remove (up to 3).
    @Published public internal(set) var proposals: [AIDJProposal] = []
    /// Alternatives offered for the proposal being swapped (3 from the ranking).
    @Published public internal(set) var swapOptions: [AIDJProposal] = []
    @Published public internal(set) var swappingVideoID: String?
    /// DJ notes, newest first, at most 50.
    @Published public private(set) var notes: [AIDJNote] = []
    @Published public private(set) var arc: [SetArcSegment] = []
    /// 0...1 through the set (cycles every 60 minutes for endless sets). Updated at most once per second.
    @Published public private(set) var elapsedFraction: Double = 0
    @Published public private(set) var currentTargetEnergy: Double = 5
    /// The session's token budget (nil before the first start).
    @Published public internal(set) var budget: AITokenBudget?
    /// Seconds left before the co-pilot timeout policy applies; nil when no countdown runs.
    @Published public internal(set) var coPilotCountdown: Int?
    @Published public internal(set) var nowPlaying: AIDJNowPlaying?
    /// More energy / Chill shift of the target (decays back over about three songs).
    @Published public private(set) var energyShift: Double = 0
    /// Surprise me was pressed and the next pick has not been made yet.
    @Published public internal(set) var surpriseArmed = false
    /// What this session plays from: `.yourQueue` mixes what you load and queue (and continues when it ends),
    /// `.pickForMe` runs a set. nil while off. A set that ran its course and keeps going reads `.yourQueue`.
    @Published public internal(set) var activeSource: AIDJSource?
    /// The genre the continuation last inferred or was told (the notes and the key's status line show it).
    @Published public internal(set) var continuationGenre: AIDJGenreGuess = .unknown
    /// A set ran its course and the continuation took over ("When the queue ends: keep going").
    @Published public internal(set) var isContinuing = false
    /// The session ended because the queue ended and "When the queue ends" says stop.
    public internal(set) var endedWithTheQueue = false

    public var isActive: Bool { phase != .off }
    public var isCoPilot: Bool { request?.mode == .coPilot }
    /// The session mixes the queue and continues it (no set of its own): "My queue", or a set that finished.
    public var isQueueDriven: Bool { activeSource?.kind == .yourQueue }
    /// True while a set is warming up or playing: nothing but the AI DJ feeds the queue (the old never-dry refill
    /// the app used to pause here is gone; the continuation is part of the session). A queue-driven session
    /// feeds the queue only when it runs dry, so it never pauses anything.
    public var pausesQueueRefill: Bool {
        guard !isQueueDriven else { return false }
        switch phase {
        case .warmingUp: return true
        case .playing:
            // Strict: while a set runs, nothing but the AI DJ feeds the queue.
            return true
        case .off, .failed: return false
        }
    }

    /// The set cannot add more songs and no AI song is upcoming (or proposed): the last AI song is on air or
    /// about to be. The never-dry refill follows it, and the set ends when the next item starts.
    public var isWindingDown: Bool {
        guard phase == .playing, request != nil else { return false }
        guard upcomingAIItems.isEmpty, proposals.isEmpty else { return false }
        return setLengthReached || outOfSongs
    }

    /// A set is warming up or playing (independent of the refill pause).
    var isRunning: Bool {
        switch phase {
        case .warmingUp, .playing: return true
        case .off, .failed: return false
        }
    }

    /// The curve behind the energy strip.
    public var curvePoints: [ArcPoint] { AIDJArcMath.curve(arc: arc, profile: profile) }

    /// One line for the panel header.
    public var statusLine: String {
        switch phase {
        case .off: return "AI DJ is off"
        case .warmingUp(let text): return text
        case .failed(let text): return text
        case .playing:
            if let nowPlaying { return "Now playing: \(nowPlaying.title)" + (nowPlaying.artist.isEmpty ? "" : " · \(nowPlaying.artist)") }
            if isQueueDriven { return "Mixing your queue" }
            return isCoPilot ? "Waiting for you to approve the first song" : "Starting the first song"
        }
    }

    // MARK: Internal state

    var profile: GenreProfile?
    var planner: (any SetPlanning)?
    var advisor: (any AIDJTransitionAdvising)?

    /// Every resolved song with merged popularity, by videoID.
    private(set) var pool: [String: TrackCandidate] = [:]
    private(set) var featuresByVideoID: [String: RankerFeatures] = [:]
    private var scoreByVideoID: [String: Double] = [:]
    private var lastRanked: [RankedCandidate] = []
    private var pendingQueries: [SongQuery] = []
    private var queriedKeys: Set<String> = []

    /// Queue item -> the song the AI DJ picked for it.
    private(set) var itemToVideo: [UUID: String] = [:]
    var handledPlayed: Set<UUID> = []
    private(set) var playedCandidates: [TrackCandidate] = []
    private var playedVideoIDs: Set<String> = []
    private var rejectedVideoIDs: Set<String> = []
    var currentItem: QueueItem?
    private(set) var feedbackLog: [AIDJFeedbackEvent] = []

    private var lastSongStart: Date?
    private var elapsedBase: TimeInterval = 0
    var momentTimes: [Date] = []
    private var preparedPairs: Set<String> = []

    private var surpriseVideoID: String?
    private var lastWasFallback = false
    private var setFullNoted = false
    /// The last pick found nothing to offer and no queries are left to resolve.
    private var outOfSongs = false
    var countdownDeadline: Date?
    private var countdownSuppressed = false
    var advisorAttached = false
    /// The songs that played this session, newest last (capped): what the continuation reads the genre from.
    var recentPlays: [AIDJRecentPlay] = []
    /// Queue items the continuation added (so "now playing" can say they are AI picks).
    var continuationItemIDs: Set<UUID> = []
    var continuationTask: Task<Void, Never>?
    /// Continuation tries per song (the song's track ID): how many, and when the last one started.
    var continuationAttempts: [String: (count: Int, last: Date)] = [:]
    /// A genre the user chose in the notes; overrides inference until cleared.
    var userGenreChoice: AIDJGenre?
    /// Something has played in this session (a queue-driven session with `.stop` ends only after music).
    var sawMusic = false
    var continuationEngineCache: AIDJContinuationEngine?
    var noQueueSongsNoted: Set<String> = []

    /// Bumped by every start and every teardown. A task captures it and must not touch state after an
    /// await unless it still matches (a stale task from a stopped set can never write into a new one).
    var generation = 0
    var startTask: Task<Void, Never>?
    var planTask: Task<Void, Never>?
    var growTask: Task<Void, Never>?
    /// The genre harness for this set (built in `start` around the set's budget).
    var genreGate: AIDJGenreGate?
    /// When the AI was last asked for more songs (more discovery is rate-limited).
    private var lastDiscoveryRequest: Date?
    private var lastTopUpAttempt: Date?
    var replanPending = false
    private var adviceTasks: [Task<Void, Never>] = []
    private var playedObserver: AnyCancellable?
    nonisolated(unsafe) private var timer: Timer?

    static let maxNotes = 50
    /// Grid confidence a streaming incoming needs before the set beat-matches into it (Autopilot's live-grid bar).
    static let streamBeatMatchConfidence: Double = 0.75
    static let maxQueries = 90
    static let averageSongSeconds: Double = 210
    static let energyShiftStep: Double = 1.5
    static let energyShiftLimit: Double = 3

    public init(host: any AIDJHost, dependencies: AIDJDependencies) {
        self.host = host
        self.dependencies = dependencies
    }

    deinit { timer?.invalidate() }

    // MARK: - Lifecycle

    public func start(_ request: AIDJSessionRequest) {
        switch phase {
        case .off, .failed: break
        case .warmingUp, .playing: return
        }
        generation += 1
        resetSessionState()
        self.request = request
        activeSource = .pickForMe(request)
        let budget = AITokenBudget(cap: tokenCap)
        self.budget = budget
        if let make = makeBudgetedBrains {
            let brains = make(budget)
            planner = brains.planner
            advisor = brains.advisor
        } else {
            planner = dependencies.planner
            advisor = dependencies.advisor
        }
        let profile = dependencies.profile(request.genre)
        self.profile = profile
        genreGate = AIDJGenreGate(provider: dependencies.provider, budget: budget, log: dependencies.log)
        lastDiscoveryRequest = nil
        currentTargetEnergy = AIDJArcMath.targetEnergy(arc: arc, profile: profile, position: 0)
        phase = .warmingUp("Finding songs")

        if let sessionLog = dependencies.log as? any AIDJSessionLogging {
            sessionLog.beginSession(request)
        }
        log(.sessionStart, detail: ["genre": request.genre.rawValue, "mode": request.mode.rawValue,
                                    "lengthMinutes": String(request.lengthMinutes), "vibe": request.vibe,
                                    "tokenCap": String(tokenCap)])
        if dependencies.provider() == nil {
            addNote(.fallback, "Lyra picks the songs itself. With an AI key (Settings ▸ AI DJ) the sets get smarter.")
        }

        attachAdvisor()
        observePlayedItems()
        startTicking()
        startTask = Task { [weak self] in await self?.warmUp() }
    }

    /// Ends the set. Autopilot keeps playing whatever is still queued.
    public func stop() {
        guard phase != .off else { return }
        let wasFailed: Bool
        if case .failed = phase { wasFailed = true } else { wasFailed = false }
        teardown()
        phase = .off
        activeSource = nil
        isContinuing = false
        if !wasFailed {
            endLog()
            onSessionEnded?()
        }
    }

    /// The set ran its course (length reached or no songs left): the normal end path, Autopilot keeps playing.
    func completeSet() {
        // "When the queue ends: keep going": the set hands over to the continuation instead of ending.
        if whenQueueEnds == .keepGoing, request != nil, phase == .playing {
            beginContinuing()
            return
        }
        addNote(.info, "Set complete.")
        stop()
    }

    private func fail(_ message: String) {
        teardown()
        phase = .failed(message)
        addNote(.info, message)
        log(.error, detail: ["message": message])
        endLog()
        onSessionEnded?()
    }

    func endLog() {
        log(.sessionEnd, detail: ["songsPlayed": String(playedCandidates.count),
                                  "tokens": String(budget?.used.total ?? 0),
                                  "elapsedSeconds": String(Int(elapsedSeconds()))])
        if let sessionLog = dependencies.log as? any AIDJSessionLogging { sessionLog.endSession() }
    }

    /// Cancels work, detaches the advisor (only if it is ours) and clears the live UI state.
    func teardown() {
        generation += 1
        startTask?.cancel(); startTask = nil
        planTask?.cancel(); planTask = nil
        growTask?.cancel(); growTask = nil
        continuationTask?.cancel(); continuationTask = nil
        replanPending = false
        for task in adviceTasks { task.cancel() }
        adviceTasks = []
        timer?.invalidate(); timer = nil
        playedObserver = nil
        if isRunning || advisorAttached { host?.setBeatMatchStreams(false) }
        if advisorAttached, let host, let advisor, let current = host.autopilot.transitionAdvisor,
           (current as AnyObject) === (advisor as AnyObject) {
            host.autopilot.transitionAdvisor = nil
        }
        advisorAttached = false
        advisor?.reset()
        proposals = []
        swapOptions = []
        swappingVideoID = nil
        coPilotCountdown = nil
        countdownDeadline = nil
        surpriseArmed = false
        surpriseVideoID = nil
        energyShift = 0
    }

    func resetSessionState() {
        notes = []
        arc = []
        elapsedFraction = 0
        currentTargetEnergy = 5
        energyShift = 0
        proposals = []
        swapOptions = []
        swappingVideoID = nil
        nowPlaying = nil
        coPilotCountdown = nil
        countdownDeadline = nil
        countdownSuppressed = false
        pool = [:]
        featuresByVideoID = [:]
        scoreByVideoID = [:]
        lastRanked = []
        pendingQueries = []
        queriedKeys = []
        itemToVideo = [:]
        handledPlayed = Set(host?.queue.playedIDs ?? [])
        playedCandidates = []
        playedVideoIDs = []
        rejectedVideoIDs = []
        currentItem = nil
        feedbackLog = []
        lastSongStart = nil
        elapsedBase = 0
        momentTimes = []
        preparedPairs = []
        surpriseVideoID = nil
        surpriseArmed = false
        lastWasFallback = false
        setFullNoted = false
        outOfSongs = false
        replanPending = false
        lastTopUpAttempt = nil
        recentPlays = []
        continuationItemIDs = []
        continuationTask = nil
        continuationAttempts = [:]
        userGenreChoice = nil
        sawMusic = false
        continuationEngineCache = nil
        noQueueSongsNoted = []
        continuationGenre = .unknown
        isContinuing = false
        endedWithTheQueue = false
        request = nil
    }

    func attachAdvisor() {
        guard let host, let advisor else { return }
        host.autopilot.transitionAdvisor = advisor
        advisorAttached = true
    }

    // MARK: - Warm-up: pool, ranking, first picks

    /// The task is still wanted: not cancelled and no stop or restart happened since `gen` was captured.
    func isLive(_ gen: Int) -> Bool { gen == generation && !Task.isCancelled }

    private func checkLive(_ gen: Int) throws {
        if !isLive(gen) { throw CancellationError() }
    }

    private func warmUp() async {
        let gen = generation
        guard let request, let profile, let planner else { return }
        var queries: [SongQuery] = []

        // Your library first: songs you already play that fit the genre. They need no search, so the set can
        // start on one right away.
        if let library = host?.libraryTracks(), !library.isEmpty, let gate = genreGate {
            phase = .warmingUp("Checking your library")
            let fits = await gate.filter(Array(library.prefix(40)), profile: profile)
            if !isLive(gen) { return }
            for candidate in fits { pool[candidate.videoID] = candidate }
            if !fits.isEmpty {
                addNote(.info, "Your library: \(fits.count) song\(fits.count == 1 ? "" : "s") you already play fit\(fits.count == 1 ? "s" : "") \(profile.genre.displayName).")
                if startsOnFirstSong {
                    startNow(from: fits, reason: "From your library: a song you already play, starting right away.")
                }
            }
        }

        // The AI's own seed list (initial plan with an empty ranking) and the arc.
        var initial = SetPlan(isFallback: true)
        do {
            initial = try await planner.initialPlan(PlanningContext(request: request, profile: profile, ranked: [],
                                                                    picksWanted: lookahead))
        } catch is CancellationError {
            return
        } catch {
            initial = SetPlan(isFallback: true)
        }
        if !isLive(gen) { return }
        if !initial.arc.isEmpty { arc = initial.arc }
        queries.append(contentsOf: initial.discover)
        log(.planReceived, detail: ["stage": "initial", "arcSegments": String(initial.arc.count),
                                    "discover": String(initial.discover.count),
                                    "fallback": String(initial.isFallback)])

        // Last.fm top tracks for the genre's tags.
        var lastFMCount = 0
        for tag in profile.seedTags.prefix(3) {
            if !isLive(gen) { return }
            let top = await dependencies.popularity.topTracks(tag: tag, limit: 50)
            if !isLive(gen) { return }
            lastFMCount += top.count
            queries.append(contentsOf: top)
        }
        if !isLive(gen) { return }
        queries = Self.uniqueQueries(queries, seen: &queriedKeys)

        if phase == .playing {
            // Already started from your library: the AI's and the chart songs fill the rest in the background.
            pendingQueries = queries
            growPoolInBackground(gen: gen)
            requestTopUp()
            return
        }
        phase = .warmingUp("Finding songs")
        let firstWanted = startsOnFirstSong ? max(1, firstPickPool) : max(lookahead, 12)
        let (found, consumed) = await resolve(queries, wanted: min(poolTarget, firstWanted), progress: true, gen: gen)
        if !isLive(gen) { return }
        pendingQueries = Array(queries.dropFirst(consumed))

        guard !found.isEmpty else {
            if dependencies.provider() == nil, lastFMCount == 0 {
                fail("Add an AI key in Settings ▸ AI DJ, or a Last.fm key, so the AI DJ can find songs")
            } else {
                fail("Lyra could not find songs on YouTube Music right now. Try again in a moment.")
            }
            return
        }
        guard startsOnFirstSong else {
            await startAfterPlanning(found, gen: gen)
            return
        }
        // Start right away on the best song found so far: no waiting for popularity data or the AI's pick.
        for candidate in found { pool[candidate.videoID] = candidate }
        startNow(from: found, reason: "First song, starting right away while the rest of the set is found.")
        guard phase == .playing else { return }
        // The rest of the pool keeps growing; the AI plans the next songs while this one plays.
        growPoolInBackground(gen: gen)
        requestTopUp()
    }

    /// Queues the best of `candidates` and starts playing (no AI round trip).
    private func startNow(from candidates: [TrackCandidate], reason: String) {
        guard let context = rankingContext(queuedAhead: 0),
              let best = dependencies.ranker.rank(candidates, context: context).first else {
            fail("Lyra could not pick a first song. Try again in a moment.")
            return
        }
        featuresByVideoID[best.candidate.videoID] = best.features
        scoreByVideoID[best.candidate.videoID] = best.score
        let first = AIDJProposal(candidate: best.candidate, reason: reason, transitionNote: nil,
                                 features: best.features, score: best.score)
        phase = .playing
        deliver([first])
        updateTiming()
    }

    /// The earlier start: popularity for the found songs, then the AI picks the first `lookahead` songs.
    private func startAfterPlanning(_ found: [TrackCandidate], gen: Int) async {
        phase = .warmingUp("Comparing \(found.count) songs")
        await addToPool(found, gen: gen)
        if !isLive(gen) { return }
        do {
            let picks = try await selectNextPicks(count: lookahead, gen: gen)
            if !isLive(gen) { return }
            guard !picks.isEmpty else {
                fail("Lyra could not pick a first song. Try again in a moment.")
                return
            }
            phase = .playing
            deliver(picks)
            updateTiming()
            prepareAdvice()
            growPoolInBackground(gen: gen)
        } catch {
            // Cancelled.
        }
    }

    /// Asks the AI for more songs of the genre (its biggest hits not played yet), at most every 90 seconds.
    private func requestMoreDiscovery(gen: Int) async {
        guard let request, let profile, let planner, dependencies.provider() != nil else { return }
        if let last = lastDiscoveryRequest, now().timeIntervalSince(last) < 90 { return }
        lastDiscoveryRequest = now()
        let context = PlanningContext(request: request, profile: profile, ranked: [], played: playedCandidates,
                                      recentFeedback: Array(feedbackLog.suffix(10)), elapsedFraction: elapsedFraction,
                                      picksWanted: lookahead, arc: arc)
        guard let plan = try? await planner.initialPlan(context), isLive(gen) else { return }
        let fresh = Self.uniqueQueries(plan.discover, seen: &queriedKeys)
        pendingQueries.append(contentsOf: fresh)
        log(.planReceived, detail: ["stage": "discover", "discover": String(fresh.count)])
    }

    /// Keeps resolving the remaining queries until the pool reaches `poolTarget` (or the list ends).
    private func growPoolInBackground(gen: Int) {
        growTask?.cancel()
        growTask = Task { [weak self] in
            while let self, self.isLive(gen), self.pool.count < self.poolTarget {
                if self.pendingQueries.isEmpty { await self.requestMoreDiscovery(gen: gen) }
                guard self.isLive(gen), !self.pendingQueries.isEmpty else { return }
                let need = self.poolTarget - self.pool.count
                let batch = Array(self.pendingQueries.prefix(6))
                self.pendingQueries.removeFirst(min(batch.count, self.pendingQueries.count))
                let (found, consumed) = await self.resolve(batch, wanted: need, gen: gen)
                guard self.isLive(gen) else { return }
                // Queries the batch did not get to go back to the front for later picks.
                if consumed < batch.count { self.pendingQueries.insert(contentsOf: batch.dropFirst(consumed), at: 0) }
                if !found.isEmpty { await self.addToPool(found, gen: gen) }
            }
        }
    }

    /// Resolves queries one at a time, skipping failures, until `wanted` songs are found or the list ends.
    private func resolve(_ queries: [SongQuery], wanted: Int, progress: Bool = false, gen: Int) async -> ([TrackCandidate], Int) {
        var found: [TrackCandidate] = []
        var seen = Set(pool.keys)
        var index = 0
        while index < queries.count, found.count < wanted, index < Self.maxQueries {
            if !isLive(gen) { break }
            let query = queries[index]
            index += 1
            do {
                let resolved = try await dependencies.resolver.resolve(query)
                if !isLive(gen) { break }
                if let candidate = resolved,
                   var clean = Self.sanitized(candidate), seen.insert(clean.videoID).inserted {
                    // Every query comes from a genre-scoped source (the AI's list for the genre, the genre's
                    // chart tags): the rule-based check may trust that; the model check still decides when it can.
                    if let genre = profile?.genre { clean.tags.append("genre:" + genre.rawValue) }
                    if progress, found.isEmpty, let gate = genreGate, let profile {
                        // The first song is checked on its own, so nothing off-genre can open the set.
                        guard await !gate.filter([clean], profile: profile).isEmpty else { continue }
                        if !isLive(gen) { break }
                    }
                    found.append(clean)
                    if progress { phase = .warmingUp("Finding songs (\(found.count) found)") }
                }
            } catch is CancellationError {
                break
            } catch {
                continue
            }
        }
        return (found, index)
    }

    /// Fetches popularity for `found` and adds the songs to the pool.
    private func addToPool(_ candidates: [TrackCandidate], gen: Int) async {
        // The genre harness: only songs that belong to the set's genre may enter the pool.
        var found = candidates
        if let gate = genreGate, let profile {
            found = await gate.filter(candidates, profile: profile)
            if !isLive(gen) || found.isEmpty { return }
        }
        let signals = await dependencies.popularity.signals(for: found)
        if !isLive(gen) { return }
        for var candidate in found {
            if let extra = signals[candidate.videoID] {
                candidate.popularity = candidate.popularity.merged(with: extra)
            }
            pool[candidate.videoID] = candidate
        }
    }

    /// Page data and model output are untrusted: a candidate needs a well-formed 11-character video ID.
    static func sanitized(_ candidate: TrackCandidate) -> TrackCandidate? {
        guard isValidVideoID(candidate.videoID) else { return nil }
        var c = candidate
        c.title = String(c.title.prefix(200))
        c.artist = String(c.artist.prefix(200))
        return c
    }

    static func isValidVideoID(_ id: String) -> Bool {
        id.utf8.count == 11 && id.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95
        }
    }

    private static func uniqueQueries(_ queries: [SongQuery], seen: inout Set<String>) -> [SongQuery] {
        var out: [SongQuery] = []
        for q in queries {
            let key = (q.artist + "|" + q.title).lowercased()
            if seen.insert(key).inserted { out.append(q) }
        }
        return out
    }

    // MARK: - Picking

    private var upcomingAIItems: [QueueItem] {
        (host?.queue.upcoming ?? []).filter { itemToVideo[$0.id] != nil }
    }

    private var proposedVideoIDs: Set<String> { Set(proposals.map(\.id)) }

    /// Songs the pool still has to offer: not played, not queued, not proposed, not turned down.
    private func availableCandidates() -> [TrackCandidate] {
        let queued = Set(upcomingAIItems.compactMap { itemToVideo[$0.id] })
        let taken = playedVideoIDs.union(queued).union(proposedVideoIDs).union(rejectedVideoIDs)
        return pool.values.filter { !taken.contains($0.videoID) }.sorted { $0.videoID < $1.videoID }
    }

    private func rankingContext(queuedAhead: Int) -> RankingContext? {
        guard let request, let profile else { return nil }
        let queuedIDs = upcomingAIItems.compactMap { itemToVideo[$0.id] }
        let sequence = playedCandidates + queuedIDs.compactMap { pool[$0] }
        let previous = sequence.last
        let position = position(atOffset: Double(queuedAhead) * Self.averageSongSeconds)
        let target = targetEnergy(at: position)
        return RankingContext(profile: profile, request: request, targetEnergy: target,
                              previous: previous,
                              previousAnalysis: previous.flatMap { host?.analysis(forTrackID: $0.videoID) },
                              playedVideoIDs: playedVideoIDs.union(queuedIDs),
                              recentArtists: sequence.suffix(6).map(\.artist),
                              feedback: Array(feedbackLog.suffix(30)))
    }

    /// Asks the ranker and the planner for up to `count` songs the set does not have yet. Every pick is
    /// validated against the ranked pool; anything else falls back to the ranker's order.
    private func selectNextPicks(count: Int, gen: Int) async throws -> [AIDJProposal] {
        guard let request, let profile, let planner, count > 0 else { return [] }
        await replenishPool(minimum: 12, gen: gen)
        try checkLive(gen)
        let candidates = availableCandidates()
        guard !candidates.isEmpty else { return [] }

        let queuedAhead = isCoPilot ? proposals.count + upcomingAIItems.count : upcomingAIItems.count
        guard let context = rankingContext(queuedAhead: queuedAhead) else { return [] }
        let ranked = dependencies.ranker.rank(candidates, context: context)
        guard !ranked.isEmpty else { return [] }
        for r in ranked {
            featuresByVideoID[r.candidate.videoID] = r.features
            scoreByVideoID[r.candidate.videoID] = r.score
        }
        lastRanked = ranked
        var top = Array(ranked.prefix(max(poolTarget, count)))
        log(.candidatesRanked, videoID: top.first?.candidate.videoID,
            detail: ["candidates": String(candidates.count), "targetEnergy": String(format: "%.1f", context.targetEnergy)],
            features: top.first?.features, score: top.first?.score)

        // Surprise me: one candidate from outside the top few leads the list for this pick only.
        var surprise: RankedCandidate?
        if surpriseArmed, top.count > 3 {
            let upper = min(12, top.count)
            let index = 3 + min(max(0, randomIndex(upper - 3)), upper - 4)
            let chosenOne = top.remove(at: index)
            top.insert(chosenOne, at: 0)
            surprise = chosenOne
        }

        let planning = PlanningContext(request: request, profile: profile, ranked: top, played: playedCandidates,
                                       recentFeedback: Array(feedbackLog.suffix(10)),
                                       elapsedFraction: elapsedFraction, picksWanted: count, arc: arc)
        var plan: SetPlan
        do {
            plan = try await planner.nextPicks(planning)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            plan = SetPlan(isFallback: true)
        }
        try checkLive(gen)

        // State may have changed while the planner was thinking (an approval, a swap, a removal, a played song):
        // never hand back a song that is already proposed, queued, played or turned down.
        let queuedNow = Set(upcomingAIItems.compactMap { itemToVideo[$0.id] })
        let takenNow = playedVideoIDs.union(queuedNow).union(proposedVideoIDs).union(rejectedVideoIDs)
        top.removeAll { takenNow.contains($0.candidate.videoID) }
        if let s = surprise, takenNow.contains(s.candidate.videoID) { surprise = nil }

        let allowed = Set(top.map(\.candidate.videoID))
        var chosen: [SetPick] = []
        var used = Set<String>()
        if let surprise {
            let id = surprise.candidate.videoID
            used.insert(id)
            chosen.append(SetPick(videoID: id, reason: "Surprise pick: outside the usual top choices."))
            surpriseVideoID = id
        }
        var validFromPlan = 0
        for pick in plan.picks where chosen.count < count {
            guard allowed.contains(pick.videoID), used.insert(pick.videoID).inserted else { continue }
            chosen.append(pick)
            validFromPlan += 1
        }
        if chosen.count < count {
            for r in top where chosen.count < count {
                guard used.insert(r.candidate.videoID).inserted else { continue }
                chosen.append(SetPick(videoID: r.candidate.videoID, reason: "The next best fit."))
            }
        }
        if surprise != nil { surpriseArmed = false }

        noteFallbackState(usedFallback: plan.isFallback || validFromPlan == 0)
        log(.planReceived, detail: ["stage": "next", "picks": String(chosen.count), "fallback": String(plan.isFallback),
                                    "tokens": String(budget?.used.total ?? 0)])

        // Songs the model wants looked up are resolved for later picks.
        let fresh = Self.uniqueQueries(plan.discover, seen: &queriedKeys)
        pendingQueries.insert(contentsOf: fresh, at: 0)

        return chosen.compactMap { pick -> AIDJProposal? in
            guard let candidate = pool[pick.videoID] else { return nil }
            return AIDJProposal(candidate: candidate, reason: pick.reason, transitionNote: pick.transitionNote,
                                features: featuresByVideoID[pick.videoID] ?? RankerFeatures(),
                                score: scoreByVideoID[pick.videoID] ?? 0)
        }
    }

    private func noteFallbackState(usedFallback: Bool) {
        if usedFallback {
            let overBudget = budget.map { !$0.canSpend } ?? false
            log(.fallback, detail: ["reason": overBudget ? "budget" : "planner", "provider": dependencies.provider() == nil ? "none" : "set"])
            if !lastWasFallback {
                if dependencies.provider() == nil {
                    // Already explained at the start.
                } else if overBudget {
                    addNote(.fallback, "This set's AI limit is used up: Lyra picks the rest itself.")
                } else {
                    addNote(.fallback, "The AI does not answer: Lyra picks the songs itself.")
                }
            }
            lastWasFallback = true
        } else {
            if lastWasFallback { addNote(.info, "The AI is back: picks follow its plan again.") }
            lastWasFallback = false
        }
    }

    /// Resolves a few more songs when the pool is running low.
    private func replenishPool(minimum: Int, gen: Int) async {
        guard availableCandidates().count < minimum else { return }
        if pendingQueries.isEmpty { await requestMoreDiscovery(gen: gen) }
        guard !pendingQueries.isEmpty else { return }
        let batch = Array(pendingQueries.prefix(12))
        pendingQueries.removeFirst(min(batch.count, pendingQueries.count))
        let (found, _) = await resolve(batch, wanted: 10, gen: gen)
        if isLive(gen), !found.isEmpty { await addToPool(found, gen: gen) }
    }

    // MARK: - Delivering picks

    private func deliver(_ picks: [AIDJProposal]) {
        guard let host else { return }
        if isCoPilot {
            proposals.append(contentsOf: picks)
            for p in picks { addPickNotes(p) }
            return
        }
        var items: [QueueItem] = []
        for p in picks {
            let item = p.candidate.queueItem()
            itemToVideo[item.id] = p.candidate.videoID
            items.append(item)
        }
        // AI picks play next: after the AI songs already waiting, ahead of anything else in the queue.
        let index = host.queue.playNextIndex(after: Set(itemToVideo.keys))
        let added = host.queue.insertAutoAdded(items, at: index)
        let addedIDs = Set(added.map(\.id))
        for (item, p) in zip(items, picks) {
            if !addedIDs.contains(item.id) { itemToVideo[item.id] = nil; continue }
            log(.pickQueued, videoID: p.candidate.videoID,
                detail: ["reason": p.reason, "mode": "handsFree", "title": p.candidate.title, "artist": p.candidate.artist],
                features: p.features, score: p.score)
            addPickNotes(p)
        }
        if !host.autopilot.isEnabled { host.setAutopilotEnabled(true) }
    }

    private func addPickNotes(_ p: AIDJProposal) {
        addNote(.song, "\(p.candidate.title) · \(p.candidate.artist): \(p.reason)")
        if let t = p.transitionNote, !t.isEmpty { addNote(.transition, t) }
    }

    // MARK: - Topping up

    /// Hands-free: keep `lookahead` AI songs upcoming. Co-pilot: keep `lookahead` proposals showing.
    func requestTopUp() {
        guard phase == .playing, !isQueueDriven else { return }
        if planTask != nil { replanPending = true; return }
        planTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.replanPending = false
                await self.topUp()
            } while self.replanPending && !Task.isCancelled
            if !Task.isCancelled { self.planTask = nil }
        }
    }

    private func topUp() async {
        let gen = generation
        lastTopUpAttempt = now()
        guard phase == .playing, !isSetFull else { return }
        let have = isCoPilot ? proposals.count : upcomingAIItems.count
        let need = lookahead - have
        guard need > 0 else { return }
        do {
            let picks = try await selectNextPicks(count: need, gen: gen)
            if !isLive(gen) || phase != .playing { return }
            outOfSongs = picks.isEmpty && pendingQueries.isEmpty
            if picks.isEmpty {
                if !isCoPilot, upcomingAIItems.isEmpty { addNote(.info, "No new songs left to pick; the queue plays out.") }
                return
            }
            deliver(picks)
            prepareAdvice()
        } catch {
            // Cancelled: nothing to do.
        }
    }

    /// Finite sets stop adding songs once the queued ones fill the length.
    private var setLengthReached: Bool {
        guard let request, request.lengthMinutes > 0 else { return false }
        let queued = upcomingAIItems.reduce(0.0) { $0 + ($1.durationSeconds ?? Self.averageSongSeconds) }
        return elapsedSeconds() + queued >= Double(request.lengthMinutes) * 60
    }

    private var isSetFull: Bool {
        let full = setLengthReached
        if full, !setFullNoted {
            setFullNoted = true
            addNote(.info, "Set length reached: the songs already queued are the last ones.")
        }
        return full
    }

    // MARK: - Played items

    func observePlayedItems() {
        guard let queue = host?.queue else { return }
        playedObserver = queue.$playedIDs.dropFirst().sink { [weak self] ids in
            // `@Published` calls this before the property changes: use the value it hands over.
            MainActor.assumeIsolated { self?.handlePlayed(ids) }
        }
    }

    private func handlePlayed(_ ids: [UUID]) {
        guard isRunning, let host else { return }
        let fresh = ids.filter { handledPlayed.insert($0).inserted }
        guard !fresh.isEmpty else { return }
        for id in fresh {
            guard let item = host.queue.item(withID: id) else { continue }
            let t = now()
            if let started = lastSongStart { elapsedBase += max(0, t.timeIntervalSince(started)) }
            lastSongStart = t
            let previousItem = currentItem
            currentItem = item
            countdownSuppressed = false

            guard let videoID = itemToVideo[id], let candidate = pool[videoID] else {
                recordRecent(item, candidate: nil)
                if isQueueDriven { decayEnergyShift() }
                nowPlaying = AIDJNowPlaying(videoID: nil, title: item.title, artist: item.artist,
                                            isAIPick: continuationItemIDs.contains(id))
                noteQueueTransition(from: previousItem, to: item, at: t)
                continue
            }
            recordRecent(item, candidate: candidate)
            playedCandidates.append(candidate)
            playedVideoIDs.insert(videoID)
            nowPlaying = AIDJNowPlaying(videoID: videoID, title: candidate.title, artist: candidate.artist, isAIPick: true)
            decayEnergyShift()

            var detail = ["title": candidate.title, "artist": candidate.artist]
            if let previousItem, let advice = advisor?.advice(outgoing: previousItem, incoming: item) {
                detail["kinds"] = advice.preferredKinds.map(\.rawValue).joined(separator: ",")
                detail["intensity"] = String(format: "%.2f", advice.intensity)
                if let moment = advice.moment {
                    detail["moment"] = moment.rawValue
                    momentTimes.append(t)
                }
                if !advice.reason.isEmpty {
                    detail["reason"] = advice.reason
                    addNote(.transition, "Into \(candidate.title): \(advice.reason)")
                }
            }
            log(.transitionPlayed, videoID: videoID, detail: detail,
                features: featuresByVideoID[videoID], score: scoreByVideoID[videoID])
        }
        updateTiming()
        guard phase == .playing else { return }
        if isWindingDown, whenQueueEnds == .keepGoing {
            beginContinuing()
            return
        }
        // The item after the last AI song has started and nothing more can be added: the set is over.
        if isWindingDown, let last = fresh.last, itemToVideo[last] == nil {
            completeSet()
            return
        }
        refreshAdvisorAttachment()
        refreshOfflineGenre()
        requestTopUp()
        prepareAdvice()
        requestContinuationIfNeeded()
    }

    // MARK: - Advice for the Autopilot

    /// Precomputes advice for (current, next) and (next, next + 1); `makePlan` reads it synchronously.
    func prepareAdvice() {
        guard phase == .playing, advisorAttached, let advisor, let host, let profile = adviceProfile else { return }
        var sequence: [QueueItem] = []
        if let currentItem { sequence.append(currentItem) }
        sequence.append(contentsOf: host.queue.upcoming)
        // Beat-match into a streaming song only when Lyra already knows its grid with confidence (remembered live
        // analysis from an earlier play): its muted early start can then lock reliably. Otherwise the advisor's
        // beatless kinds (echo out, cut, filter wash) carry the transition.
        if let incoming = sequence.dropFirst().first, !incoming.source.isLocal {
            let confidence = host.analysis(forTrackID: incoming.trackID)?.grid?.confidence ?? 0
            host.setBeatMatchStreams(confidence >= Self.streamBeatMatchConfidence)
        }
        for (index, pair) in zip(sequence, sequence.dropFirst()).prefix(2).enumerated() {
            let (outgoing, incoming) = pair
            guard preparedPairs.insert(outgoing.id.uuidString + incoming.id.uuidString).inserted else { continue }
            let position = position(atOffset: Double(index + 1) * Self.averageSongSeconds)
            let context = AdviceContext(
                profile: profile,
                outgoing: adviceCandidate(for: outgoing), incoming: adviceCandidate(for: incoming),
                outgoingAnalysis: host.analysis(forTrackID: outgoing.trackID),
                incomingAnalysis: host.analysis(forTrackID: incoming.trackID),
                arcPosition: position, targetEnergy: targetEnergy(at: position),
                momentWanted: AIDJArcMath.segment(at: position, in: arc)?.moment,
                momentsInLast10Minutes: momentsInLast10Minutes())
            if adviceTasks.count > 24 { adviceTasks.removeFirst(12) }
            adviceTasks.append(Task { await advisor.prepare(outgoing: outgoing, incoming: incoming, context: context) })
        }
    }

    /// A song's stored analysis improved (a silent pre-scan learned a stream's beat grid, key or energy): advice
    /// prepared for pairs with it was based on the old analysis ("no beat grid on one of the songs"), so it is
    /// dropped and prepared again from the new one.
    public func analysisDidImprove(trackID: String) {
        guard !trackID.isEmpty, let host else { return }
        var sequence: [QueueItem] = []
        if let currentItem { sequence.append(currentItem) }
        sequence.append(contentsOf: host.queue.upcoming)
        let ids = Set(sequence.filter { $0.trackID == trackID }.map(\.id))
        guard !ids.isEmpty else { return }
        preparedPairs = preparedPairs.filter { key in !ids.contains { key.contains($0.uuidString) } }
        advisor?.forgetAdvice(involving: ids)
        prepareAdvice()
    }

    private func momentsInLast10Minutes() -> Int {
        let cutoff = now().addingTimeInterval(-600)
        return momentTimes.filter { $0 >= cutoff }.count
    }

    // MARK: - Time, arc and target energy

    private func elapsedSeconds() -> TimeInterval {
        guard let started = lastSongStart else { return elapsedBase }
        return elapsedBase + max(0, now().timeIntervalSince(started))
    }

    /// Position through the set (0...1) `offset` seconds from now.
    private func position(atOffset offset: Double) -> Double {
        AIDJArcMath.fraction(elapsedSeconds: elapsedSeconds() + offset, lengthMinutes: request?.lengthMinutes ?? 60)
    }

    private func targetEnergy(at position: Double) -> Double {
        guard let profile else { return 5 }
        let base = AIDJArcMath.targetEnergy(arc: arc, profile: profile, position: position)
        return AIDJArcMath.clamp(base + energyShift)
    }

    private func updateTiming() {
        let fraction = position(atOffset: 0)
        if abs(fraction - elapsedFraction) > 0.0005 { elapsedFraction = fraction }
        let target = targetEnergy(at: fraction)
        if abs(target - currentTargetEnergy) > 0.001 { currentTargetEnergy = target }
    }

    func decayEnergyShift() {
        guard energyShift != 0 else { return }
        let step = Self.energyShiftStep / 3
        energyShift = abs(energyShift) <= step ? 0 : energyShift - (energyShift > 0 ? step : -step)
    }

    // MARK: - Timer

    func startTicking() {
        timer?.invalidate()
        timer = nil
        guard automaticTicks else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// One step of the 1 Hz bookkeeping: elapsed time, target energy and the co-pilot countdown.
    public func tick() {
        guard phase == .playing else { return }
        updateTiming()
        let full = isSetFull
        updateCountdown()
        if isQueueDriven {
            tickQueueDriven()
            return
        }
        // "Keep going": a set with nothing left to add hands over to the continuation while its last song is still
        // on air, so the next songs are found in time. Otherwise it ends when its last song has finished playing.
        if isWindingDown, whenQueueEnds == .keepGoing {
            beginContinuing()
            return
        }
        if isWindingDown, !musicIsPlaying {
            completeSet()
            return
        }
        // Restore the lookahead when it fell short without a played event (songs removed from the queue,
        // or a top-up that found nothing while queries remain), with a backoff so a failing resolver
        // is not asked every second.
        let have = isCoPilot ? proposals.count : upcomingAIItems.count
        if planTask == nil, !full, !outOfSongs, have < lookahead,
           now().timeIntervalSince(lastTopUpAttempt ?? .distantPast) >= topUpRetrySeconds {
            requestTopUp()
        }
    }

    // MARK: - Feedback

    /// Feedback from the keycaps and the co-pilot card. `videoID` names the song it is about (nil = the song on air).
    public func send(_ feedback: AIDJFeedback, videoID: String? = nil) {
        guard phase == .playing else { return }
        switch feedback {
        case .moreEnergy:
            shiftEnergy(+Self.energyShiftStep)
            addNote(.info, "More energy: aiming higher for the next songs.")
            logFeedback(feedback, videoID: nil)
        case .chill:
            shiftEnergy(-Self.energyShiftStep)
            addNote(.info, "Chill: easing the energy down for the next songs.")
            logFeedback(feedback, videoID: nil)
        case .surpriseMe:
            // Surprise me re-picks from outside the top choices of a set; a queue-driven session has no ranked list.
            guard !isQueueDriven else {
                addNote(.info, "Surprise me picks from outside the usual choices: it works with Pick for me.")
                return
            }
            surpriseArmed = true
            addNote(.info, "Surprise me: the next pick comes from outside the usual top choices.")
            logFeedback(feedback, videoID: nil)
            refreshUpcoming()
        case .skip:
            let target = videoID ?? nowPlaying?.videoID
            if let skipAction { skipAction() } else { host?.autopilot.skipToNext() }
            learn(feedback, videoID: target)
            logFeedback(feedback, videoID: target)
        case .love:
            let target = videoID ?? nowPlaying?.videoID
            learn(feedback, videoID: target)
            logFeedback(feedback, videoID: target)
        case .approve:
            guard let id = videoID ?? proposals.first?.id else { return }
            approve(id, byUser: true)
        case .swap:
            guard let id = videoID ?? proposals.first?.id else { return }
            requestSwap(id)
        case .remove:
            guard let id = videoID ?? proposals.first?.id else { return }
            remove(id)
        }
    }

    private func shiftEnergy(_ delta: Double) {
        energyShift = min(max(energyShift + delta, -Self.energyShiftLimit), Self.energyShiftLimit)
        updateTiming()
        refreshUpcoming()
    }

    /// After a set-wide change: hands-free keeps the song that is next (it may be loading already) and re-picks the
    /// rest; co-pilot re-proposes. Songs the user approved are never touched.
    private func refreshUpcoming() {
        guard let host else { return }
        if isQueueDriven {
            // Your own queue is never touched: only what the continuation added is picked again.
            dropContinuationItems()
            return
        }
        if isCoPilot {
            proposals = []
            swapOptions = []
            swappingVideoID = nil
        } else {
            let drop = upcomingAIItems.dropFirst(1).map(\.id)
            if !drop.isEmpty {
                host.queue.remove(ids: Set(drop))
                for id in drop { itemToVideo[id] = nil }
            }
        }
        requestTopUp()
    }

    private func learn(_ feedback: AIDJFeedback, videoID: String?) {
        guard let videoID, let request else { return }
        let event = AIDJFeedbackEvent(feedback: feedback, videoID: videoID, at: now())
        dependencies.ranker.learn(from: event, features: featuresByVideoID[videoID] ?? RankerFeatures(), genre: request.genre)
    }

    private func logFeedback(_ feedback: AIDJFeedback, videoID: String?) {
        feedbackLog.append(AIDJFeedbackEvent(feedback: feedback, videoID: videoID, at: now()))
        if feedbackLog.count > 100 { feedbackLog.removeFirst(feedbackLog.count - 100) }
        log(.feedback, videoID: videoID, detail: ["feedback": feedback.rawValue],
            features: videoID.flatMap { featuresByVideoID[$0] })
    }

    // MARK: - Co-pilot

    /// Queues the proposal. `byUser` false means the countdown approved it: nothing is learned from that.
    public func approve(_ videoID: String, byUser: Bool = true) {
        guard isCoPilot, let host, let index = proposals.firstIndex(where: { $0.id == videoID }) else { return }
        let proposal = proposals.remove(at: index)
        swapOptions = []
        swappingVideoID = nil
        let item = proposal.candidate.queueItem()
        host.queue.insert([item], at: host.queue.playNextIndex(after: Set(itemToVideo.keys)))
        guard host.queue.item(withID: item.id) != nil else { return }
        itemToVideo[item.id] = videoID
        countdownDeadline = nil
        countdownSuppressed = false
        coPilotCountdown = nil
        if byUser {
            learn(.approve, videoID: videoID)
            logFeedback(.approve, videoID: videoID)
        }
        log(.pickQueued, videoID: videoID,
            detail: ["reason": proposal.reason, "mode": "coPilot", "approvedBy": byUser ? "user" : "timeout",
                     "title": proposal.candidate.title, "artist": proposal.candidate.artist],
            features: proposal.features, score: proposal.score)
        if !host.autopilot.isEnabled { host.setAutopilotEnabled(true) }
        prepareAdvice()
        requestTopUp()
    }

    /// Offers three alternatives from the ranking for the proposal.
    public func requestSwap(_ videoID: String) {
        guard isCoPilot, proposals.contains(where: { $0.id == videoID }) else { return }
        let taken = playedVideoIDs.union(proposedVideoIDs).union(rejectedVideoIDs)
            .union(upcomingAIItems.compactMap { itemToVideo[$0.id] })
        let options = lastRanked.filter { !taken.contains($0.candidate.videoID) }.prefix(3).map {
            AIDJProposal(candidate: $0.candidate, reason: "Another good fit.",
                         features: $0.features, score: $0.score)
        }
        guard !options.isEmpty else {
            addNote(.info, "No other songs to offer yet.")
            return
        }
        swapOptions = Array(options)
        swappingVideoID = videoID
    }

    /// The alternative replaces the proposal; the ranker learns from the swapped-out song.
    public func chooseSwap(_ newVideoID: String) {
        guard isCoPilot, let oldID = swappingVideoID,
              let option = swapOptions.first(where: { $0.id == newVideoID }),
              let index = proposals.firstIndex(where: { $0.id == oldID }) else { return }
        proposals[index] = option
        rejectedVideoIDs.insert(oldID)
        swapOptions = []
        swappingVideoID = nil
        learn(.swap, videoID: oldID)
        logFeedback(.swap, videoID: oldID)
        addPickNotes(option)
    }

    public func cancelSwap() {
        swapOptions = []
        swappingVideoID = nil
    }

    /// Drops the proposal and teaches the ranker; the next one takes its place.
    public func remove(_ videoID: String) {
        guard isCoPilot, let index = proposals.firstIndex(where: { $0.id == videoID }) else { return }
        proposals.remove(at: index)
        rejectedVideoIDs.insert(videoID)
        if swappingVideoID == videoID { cancelSwap() }
        learn(.remove, videoID: videoID)
        logFeedback(.remove, videoID: videoID)
        requestTopUp()
    }

    private var hasApprovedUpcoming: Bool { !upcomingAIItems.isEmpty }

    var musicIsPlaying: Bool {
        if let isMusicPlaying { return isMusicPlaying() }
        switch host?.autopilot.phase {
        case .playing?, .preparing?, .armed?, .transitioning?: return true
        default: return false
        }
    }

    /// With a song on air and nothing approved to follow it, a visible countdown runs; at zero the
    /// co-pilot timeout setting decides.
    private func updateCountdown() {
        guard isCoPilot else { return }
        let needsDecision = !proposals.isEmpty && !hasApprovedUpcoming && musicIsPlaying && !countdownSuppressed
        guard needsDecision else {
            countdownDeadline = nil
            if coPilotCountdown != nil { coPilotCountdown = nil }
            return
        }
        let t = now()
        let deadline = countdownDeadline ?? t.addingTimeInterval(coPilotCountdownSeconds)
        countdownDeadline = deadline
        let remaining = Int(deadline.timeIntervalSince(t).rounded(.up))
        if remaining > 0 {
            if coPilotCountdown != remaining { coPilotCountdown = remaining }
            return
        }
        countdownDeadline = nil
        coPilotCountdown = nil
        switch coPilotTimeout {
        case .playAIPick:
            guard let top = proposals.first else { return }
            addNote(.info, "No answer in \(Int(coPilotCountdownSeconds)) s: playing the AI's pick.")
            approve(top.id, byUser: false)
        case .playMyQueue:
            if let top = proposals.first, host?.queue.upcoming.isEmpty ?? false {
                // Nothing of the user's is queued either: the music must not stop.
                addNote(.info, "Your queue is empty: playing the AI's pick.")
                approve(top.id, byUser: false)
            } else {
                countdownSuppressed = true
                addNote(.info, "No answer in \(Int(coPilotCountdownSeconds)) s: playing your queue.")
            }
        }
    }

    // MARK: - Notes and log

    func addNote(_ kind: AIDJNote.Kind, _ text: String) {
        notes.insert(AIDJNote(at: now(), kind: kind, text: text), at: 0)
        if notes.count > Self.maxNotes { notes.removeLast(notes.count - Self.maxNotes) }
    }

    func log(_ kind: AIDJDecisionKind, videoID: String? = nil, detail: [String: String] = [:],
                     features: RankerFeatures? = nil, score: Double? = nil) {
        dependencies.log.log(AIDJDecision(at: now(), kind: kind, videoID: videoID, detail: detail,
                                          features: features, score: score))
    }

    // MARK: - Test support

    /// Waits for the start task, the planning loop and advice preparation to finish.
    func settle() async {
        await startTask?.value
        await growTask?.value
        while let task = planTask { await task.value }
        await continuationTask?.value
        for task in adviceTasks { await task.value }
    }

    /// Test hook: songs currently in the pool.
    var poolCount: Int { pool.count }
}
