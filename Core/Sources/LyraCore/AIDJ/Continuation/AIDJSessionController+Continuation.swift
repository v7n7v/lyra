import Foundation

// Overhaul ownership: E1 (wave 1). The session's two source modes beyond a set (plan §3 "Engine changes"):
//
//  - `.yourQueue`: the session mixes what you load and queue and adds nothing while a loaded song waits on a deck or
//    the queue has something to play. Priority never changes: a song you load, then your queue, then the AI DJ's
//    own picks. When the queue runs dry and "When the queue ends" says keep going, the continuation
//    (`AIDJContinuationEngine`) adds songs similar to what was playing; "stop" ends the session after the last song.
//  - A `.pickForMe` set that runs its course hands over to the same continuation (keep going) or ends (stop).
//
// With an AI key the transition advisor is attached for every transition, queue songs included. Without one the
// Autopilot's own rules decide, exactly as before.

extension AIDJSessionController {
    // MARK: - Starting

    /// `.yourQueue`: no songs of its own to find, so it plays at once.
    func startQueueMode() {
        switch phase {
        case .off, .failed: break
        case .warmingUp, .playing: return
        }
        generation += 1
        resetSessionState()
        activeSource = .yourQueue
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
        profile = nil
        genreGate = AIDJGenreGate(provider: dependencies.provider, budget: budget, log: dependencies.log)
        phase = .playing
        log(.sessionStart, detail: ["source": "yourQueue", "whenQueueEnds": whenQueueEnds.rawValue,
                                    "tokenCap": String(tokenCap)])
        if dependencies.provider() == nil {
            addNote(.info, "Mixing your songs the way their genre is usually mixed. With an AI key (Settings ▸ AI DJ) the AI chooses each mix.")
        }
        refreshAdvisorAttachment()
        observePlayedItems()
        startTicking()
        syncCurrentItem()
        requestContinuationIfNeeded()
    }

    /// A set ran its course and "When the queue ends" says keep going: the same session carries on as `.yourQueue`.
    func beginContinuing() {
        guard phase == .playing else { return }
        startTask?.cancel(); startTask = nil
        planTask?.cancel(); planTask = nil
        growTask?.cancel(); growTask = nil
        replanPending = false
        proposals = []
        swapOptions = []
        swappingVideoID = nil
        coPilotCountdown = nil
        countdownDeadline = nil
        surpriseArmed = false
        isContinuing = true
        activeSource = .yourQueue
        request = nil
        addNote(.info, "Set complete: keeping going with similar songs.")
        log(.fallback, detail: ["reason": "set complete, continuing"])
        requestContinuationIfNeeded()
    }

    // MARK: - Reading the moment

    /// A song on air that was loaded by hand (or was playing before the session began) counts as played too.
    func syncCurrentItem() {
        guard let host, let item = host.continuationCurrentItem() else { return }
        guard recentPlays.last?.item.trackID != item.trackID else { return }
        recordRecent(item, candidate: nil)
        if currentItem?.trackID != item.trackID {
            currentItem = item
            if nowPlaying == nil {
                nowPlaying = AIDJNowPlaying(videoID: nil, title: item.title, artist: item.artist, isAIPick: false)
            }
            prepareAdvice()
        }
    }

    /// Remembers a song that started playing (newest last, at most 24), with what is known about its genre.
    func recordRecent(_ item: QueueItem, candidate: TrackCandidate?) {
        sawMusic = true
        let tags = (candidate?.tags ?? []).filter { !$0.hasPrefix("plays:") && $0 != "your-library" }
        let play = AIDJRecentPlay(item: item, analysis: host?.analysis(forTrackID: item.trackID), tags: tags, playedAt: now())
        if recentPlays.last?.item.trackID == item.trackID {
            recentPlays[recentPlays.count - 1] = play
        } else {
            recentPlays.append(play)
        }
        if recentPlays.count > 24 { recentPlays.removeFirst(recentPlays.count - 24) }
    }

    /// The offline reading of the genre after every song (free): the key's status line and the advisor's playbook use it.
    func refreshOfflineGenre() {
        guard isQueueDriven, userGenreChoice == nil else { return }
        let guess = AIDJOfflineGenreInference.guess(from: recentPlays)
        guard guess.genre != nil, guess.confidence >= AIDJContinuationEngine.minimumGenreConfidence,
              guess != continuationGenre else { return }
        continuationGenre = guess
    }

    // MARK: - The advisor for every transition

    /// With an AI key the advisor is attached for the whole run; without one the Autopilot's own rules decide.
    func refreshAdvisorAttachment() {
        guard isQueueDriven, let host, let advisor else { return }
        let hasKey = dependencies.provider() != nil
        if hasKey, !advisorAttached {
            let current = host.autopilot.transitionAdvisor
            if current == nil || (current as AnyObject?) === (advisor as AnyObject) { attachAdvisor() }
        } else if !hasKey, advisorAttached {
            if let current = host.autopilot.transitionAdvisor, (current as AnyObject) === (advisor as AnyObject) {
                host.autopilot.transitionAdvisor = nil
            }
            advisorAttached = false
            advisor.reset()
        }
    }

    /// The genre profile the advisor plays by: the set's, else the inferred genre's, else a general-purpose one.
    var adviceProfile: GenreProfile? {
        if let profile { return profile }
        guard isQueueDriven else { return nil }
        return dependencies.profile(continuationGenre.genre ?? .pop)
    }

    /// The song the advisor sees for a queue item: the pool's, or a bare one for a streaming song.
    func adviceCandidate(for item: QueueItem) -> TrackCandidate? {
        if let known = pool[item.trackID] { return known }
        guard isQueueDriven, case .youtube(let id) = item.source, Self.isValidVideoID(id) else { return nil }
        return TrackCandidate(videoID: id, title: String(item.title.prefix(200)), artist: String(item.artist.prefix(200)),
                              durationSeconds: item.durationSeconds)
    }

    /// A DJ note and a log line for a transition into a song the AI DJ did not pick (your queue, a loaded song).
    func noteQueueTransition(from previous: QueueItem?, to item: QueueItem, at time: Date) {
        guard let previous, advisorAttached,
              let advice = advisor?.advice(outgoing: previous, incoming: item) else { return }
        var detail = ["title": item.title, "artist": item.artist,
                      "kinds": advice.preferredKinds.map(\.rawValue).joined(separator: ","),
                      "intensity": String(format: "%.2f", advice.intensity), "source": "queue"]
        if let moment = advice.moment {
            detail["moment"] = moment.rawValue
            momentTimes.append(time)
        }
        let reason = AIDJText.clean(advice.reason, max: 200)
        if !reason.isEmpty {
            detail["reason"] = reason
            addNote(.transition, "Into \(AIDJText.clean(item.title, max: 80)): \(reason)")
        }
        log(.transitionPlayed, detail: detail)
    }

    // MARK: - Ticks

    /// The 1 Hz step of a queue-driven session.
    func tickQueueDriven() {
        syncCurrentItem()
        if whenQueueEnds == .stop {
            stopIfTheQueueEnded()
        } else {
            requestContinuationIfNeeded()
        }
    }

    /// "When the queue ends: stop": after the last song finished and nothing is left to play, the session ends.
    private func stopIfTheQueueEnded() {
        guard sawMusic, let host, host.queue.upcoming.isEmpty, !host.continuationLoadedSongWaiting() else { return }
        // With the real Autopilot, "finished" is its waiting state (a song paused by hand is not the end).
        let finished = isMusicPlaying.map { !$0() } ?? (host.autopilot.phase == .waitingForTracks)
        guard finished else { return }
        endedWithTheQueue = true
        addNote(.info, "The queue has ended.")
        stop()
    }

    // MARK: - The continuation

    /// Adds songs when the queue ran dry: only while nothing is queued, nothing waits on a deck and a song is playing.
    func requestContinuationIfNeeded() {
        guard phase == .playing, isQueueDriven, whenQueueEnds == .keepGoing, continuationTask == nil,
              let host else { return }
        syncCurrentItem()
        guard let current = recentPlays.last else { return }   // nothing has played: nothing to continue from
        // Something to play (your queue, or a song you loaded): the AI DJ adds nothing.
        guard host.queue.upcoming.isEmpty, !host.continuationLoadedSongWaiting(), musicIsPlaying else { return }
        let room = min(max(1, continuationBatchSize), host.continuationQueueRoom())
        guard room > 0 else { return }
        let key = current.item.trackID
        let tries = continuationAttempts[key]
        if let tries {
            guard tries.count < continuationMaxAttempts,
                  now().timeIntervalSince(tries.last) >= continuationRetrySeconds else { return }
        }
        continuationAttempts[key] = ((tries?.count ?? 0) + 1, now())
        let gen = generation
        continuationTask = Task { [weak self] in
            guard let self else { return }
            await self.runContinuation(gen: gen, room: room, trackKey: key)
            if self.generation == gen { self.continuationTask = nil }
        }
    }

    private func runContinuation(gen: Int, room: Int, trackKey: String) async {
        guard let host else { return }
        let settings = host.autopilot.settings
        let context = AIDJContinuationContext(
            recent: Array(recentPlays.suffix(12)),
            queueItems: host.queue.items,
            playedIDs: host.queue.playedIDs,
            library: host.continuationLibrary(),
            history: host.continuationHistory(),
            mixing: AIDJMixingSetup(style: settings.style, blendBeats: settings.preferredLengthBeats,
                                    tempoMode: settings.tempoMode, arc: settings.arc),
            genreOverride: userGenreChoice,
            now: now())
        let engine = continuationEngine()
        // More energy / Chill move the continuation's target the same way they move a set's.
        (engine as? AIDJContinuationEngine)?.energyShift = energyShift
        let result = await engine.continuation(for: context, limit: room)
        guard isLive(gen), phase == .playing, isQueueDriven else { return }
        // A song queued or loaded while this was thinking has priority: the AI DJ's picks wait.
        guard host.queue.upcoming.isEmpty, !host.continuationLoadedSongWaiting() else {
            continuationAttempts[trackKey] = nil
            return
        }
        // The genre the user named stays what the status shows; otherwise the continuation's reading does.
        if result.genre.genre != nil, userGenreChoice == nil { continuationGenre = result.genre }
        guard !result.items.isEmpty else {
            if noQueueSongsNoted.insert(trackKey).inserted {
                addNote(.info, "No similar songs to add: the queue ends after this song.")
            }
            return
        }
        let added = host.queue.appendAutoAdded(result.items)
        guard !added.isEmpty else { return }
        continuationItemIDs.formUnion(added.map(\.id))
        if !result.note.isEmpty { addNote(.song, result.note) }
        for item in added {
            log(.pickQueued, detail: ["mode": "continuation", "title": item.title, "artist": item.artist,
                                      "genre": result.genre.genre?.rawValue ?? "none",
                                      "evidence": result.genre.evidence.rawValue])
        }
        prepareAdvice()
    }

    /// The engine that picks: the injected one, or the session's default built around its own budget, gate, ranker
    /// and streaming sources ("the same pool, ranker and gate as a set").
    func continuationEngine() -> any AIDJContinuationProviding {
        if let continuationProvider { return continuationProvider }
        if let cached = continuationEngineCache { return cached }
        let host = self.host
        let inference = AIDJAIGenreInference(provider: dependencies.provider, budget: budget, log: dependencies.log)
        let engine = AIDJContinuationEngine(genreInference: inference,
                                            analysis: { [weak host] item in host?.analysis(forTrackID: item.trackID) })
        engine.provider = dependencies.provider
        engine.ranker = dependencies.ranker
        engine.profile = dependencies.profile
        engine.streamSource = AIDJDependencyStreamSource(popularity: dependencies.popularity, resolver: dependencies.resolver)
        engine.isPlayable = { [weak host] item in host?.continuationIsPlayable(item) ?? true }
        engine.gate = genreGate
        continuationEngineCache = engine
        return engine
    }

    // MARK: - "One click changes it"

    /// The user names the genre to keep (nil goes back to reading it from the songs). Songs the continuation queued
    /// and that have not started are dropped so the choice applies at once.
    public func setContinuationGenre(_ genre: AIDJGenre?) {
        guard isActive, isQueueDriven else { return }
        userGenreChoice = genre
        if let genre {
            continuationGenre = AIDJGenreGuess(genre: genre, confidence: 1, evidence: .none)
            addNote(.info, "Keeping it \(genre.displayName): your choice.")
        } else {
            continuationGenre = .unknown
            refreshOfflineGenre()
            addNote(.info, "Reading the genre from the songs again.")
        }
        dropContinuationItems()
    }

    /// Takes back what the continuation queued and nothing has started yet (a new genre or energy applies at once),
    /// then picks again. Songs you queued are never touched.
    func dropContinuationItems() {
        if let host {
            let drop = host.queue.upcoming.filter { continuationItemIDs.contains($0.id) }.map(\.id)
            if !drop.isEmpty { host.queue.remove(ids: Set(drop)) }
        }
        continuationAttempts = [:]
        noQueueSongsNoted = []
        requestContinuationIfNeeded()
    }
}
