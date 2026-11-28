import Foundation

// Overhaul ownership: E1 (wave 1). The continuation that replaces `QueueRefill`: when the queue runs dry the AI DJ
// keeps going with songs similar to what was playing.
//
//  1. The genre. A genre the user chose wins; otherwise `genreInference` reads the last songs (with an AI key the
//     model classifies them and the genre gate later checks every pick; without one: tags, known artists and Ethiopic
//     script). A guess below `minimumGenreConfidence` is not used: a mixed queue is continued by tempo, key and
//     energy alone, and the DJ note says so.
//  2. The pool. Your library and history first (this session's plays before the library), under the same repeat
//     rules as the old refill (`QueueRefill.pools`). Songs that are clearly another genre are left out.
//  3. The order. Each pick is the best `MixFit` (the crate's and the ranker's tempo, key and energy terms) after the
//     one before it, with the energy arc and artist spacing as small nudges. Songs that vouch for the genre are found
//     in the whole pool (before any cut) and rank ahead of better-fitting strangers.
//  4. The gate. With a key, songs the tags and artists cannot vouch for are checked by the model in batches
//     (strict: unsure means no); if the model cannot be reached the picks go through unchecked rather than the music
//     stopping.
//  5. More songs. With a key and a genre, a short list is topped up with streaming songs found the way a set finds
//     them (chart tags, the one resolver), put through the same gate and the same `CandidateRanker`.
//
// Everything is validated; model output never reaches the note (it only ever names a genre from Lyra's own list).

@MainActor
public final class AIDJContinuationEngine: AIDJContinuationProviding {
    public let genreInference: any AIDJGenreInferring
    /// Cached analysis lookup (the app passes its analysis service).
    public var analysis: (QueueItem) -> TrackAnalysis?
    /// nil without an AI key: no model gate and no streaming songs, only your library and history.
    public var provider: () -> (any AIProvider)? = { nil }
    /// Where streaming songs come from when a short list needs filling (with a key and a genre).
    public var streamSource: (any AIDJContinuationStreamSourcing)?
    /// The set's ranker, for streaming songs ("the same ranker as a set").
    public var ranker: (any CandidateRanking)?
    public var profile: (AIDJGenre) -> GenreProfile = { GenreProfileCatalog.profile(for: $0) }
    /// Last-moment filter: the file still exists, the streaming ID is well formed.
    public var isPlayable: (QueueItem) -> Bool = { _ in true }
    /// The genre harness of the running session (nil outside a session: no model check).
    var gate: AIDJGenreGate?
    /// More energy / Chill from the live strip, on the 1...10 energy scale (positive aims higher). The session sets it.
    public var energyShift: Double = 0

    /// Most songs one continuation adds when the caller asks for more.
    public static let maxPerCall = 50
    /// A genre guess below this is ignored.
    public static let minimumGenreConfidence = 0.35
    /// Songs the first stage keeps for the genre test and the chain (a library can hold thousands).
    static let shortlistSize = 80
    /// What a song that vouches for the genre adds to its fit score (a fit is 0...1).
    static let matchBonus = 0.35
    static let gateBatchSize = 15
    static let gateRounds = 2

    public init(genreInference: any AIDJGenreInferring = AIDJOfflineGenreInference(),
                analysis: @escaping (QueueItem) -> TrackAnalysis? = { _ in nil }) {
        self.genreInference = genreInference
        self.analysis = analysis
    }

    // MARK: - AIDJContinuationProviding

    public func continuation(for context: AIDJContinuationContext, limit: Int) async -> AIDJContinuationResult {
        let limit = min(max(0, limit), Self.maxPerCall)
        guard limit > 0 else { return .none }

        let recent = Self.recentPlays(context)
        let guess = await genreGuess(context, recent: recent)
        if Task.isCancelled { return .none }
        let usable = guess.genre != nil && guess.confidence >= Self.minimumGenreConfidence
        let genre: AIDJGenre? = usable ? guess.genre : nil
        let reportedGuess = usable ? guess : AIDJGenreGuess.unknown

        // The song the next ones must mix after.
        let current = recent.last
        let referenceAnalysis = current.flatMap { $0.analysis ?? analysis($0.item) }
        let reference = Self.fitTrack(referenceAnalysis)

        var picks = await localPicks(context, recent: recent, genre: genre, reference: reference,
                                     referenceAnalysis: referenceAnalysis, limit: limit)
        if Task.isCancelled { return .none }

        // A short list is topped up with streaming songs, with a key and a genre only.
        if picks.count < limit, let genre, provider() != nil, let streamSource {
            let more = await streamPicks(context, recent: recent, genre: genre, reference: current,
                                         referenceAnalysis: referenceAnalysis, source: streamSource,
                                         taken: Set(picks.map(\.trackID)), limit: limit - picks.count)
            picks.append(contentsOf: more)
        }
        if Task.isCancelled { return .none }
        guard !picks.isEmpty else { return AIDJContinuationResult(items: [], genre: reportedGuess, note: "") }
        return AIDJContinuationResult(items: picks, genre: reportedGuess,
                                      note: Self.note(count: picks.count, guess: reportedGuess))
    }

    // MARK: - Genre

    /// The newest plays the continuation looks at: the recent list, else the newest history.
    static func recentPlays(_ context: AIDJContinuationContext) -> [AIDJRecentPlay] {
        if !context.recent.isEmpty { return context.recent }
        return Array(context.history.sorted { $0.playedAt < $1.playedAt }.suffix(4))
    }

    private func genreGuess(_ context: AIDJContinuationContext, recent: [AIDJRecentPlay]) async -> AIDJGenreGuess {
        // A genre the user chose ("one click changes it") is exact: confidence 1, no evidence to cite.
        if let chosen = context.genreOverride { return AIDJGenreGuess(genre: chosen, confidence: 1, evidence: .none) }
        guard !recent.isEmpty else { return .unknown }
        return await genreInference.inferGenre(from: Array(recent.suffix(AIDJOfflineGenreInference.window)))
    }

    /// "Keeping it Ethiopian (from the artists): added 3 songs".
    static func note(count: Int, guess: AIDJGenreGuess) -> String {
        let songs = "added \(count) song\(count == 1 ? "" : "s")"
        guard let genre = guess.genre else { return "Mixed styles, so picking by tempo, key and energy: \(songs)" }
        let source: String
        switch guess.evidence {
        case .ai: source = ""
        case .tags: source = " (from the tags)"
        case .artists: source = " (from the artists)"
        case .script: source = " (from the writing)"
        case .none: source = " (your choice)"
        }
        return "Keeping it \(genre.displayName)\(source): \(songs)"
    }

    // MARK: - Fit

    /// What `MixFit` compares for one song. Tempo and key count only when the analysis is believable.
    static func fitTrack(_ analysis: TrackAnalysis?) -> MixFitTrack {
        guard let analysis else { return MixFitTrack() }
        let bpm = analysis.grid.flatMap { $0.confidence >= 0.3 ? $0.bpm : nil }
        let key = analysis.key.flatMap { $0.confidence >= 0.3 ? $0 : nil }
        // Energy is 1...10 in the analysis; MixFit wants 0...1.
        let energy = analysis.energy.map { ($0.score - 1) / 9 }
        return MixFitTrack(bpm: bpm, key: key, energy: energy)
    }

    /// How far (0...1 energy) the arc wants the next song to move from the one before it.
    static func arcDrift(_ arc: EnergyArc, playedCount: Int) -> Double {
        switch arc {
        case .steady: return 0
        case .build: return 0.08
        case .peakThenCool: return playedCount >= 4 ? -0.08 : 0.04
        }
    }

    /// The step More energy / Chill add to the arc's (0...1 energy): +-3 on the 1...10 scale is about +-0.17.
    static func energyDrift(_ shift: Double) -> Double { shift.isFinite ? min(max(shift, -3), 3) / 18 : 0 }

    // MARK: - Library and history

    private struct Local {
        var item: QueueItem
        var analysis: TrackAnalysis?
        var fit: MixFitTrack
        var fromSession: Bool
        var tie: UInt64
        var status: GenreStatus = .unknown
    }

    private enum GenreStatus { case match, unknown, conflict }

    private func localPicks(_ context: AIDJContinuationContext, recent: [AIDJRecentPlay], genre: AIDJGenre?,
                            reference: MixFitTrack, referenceAnalysis: TrackAnalysis?, limit: Int) async -> [QueueItem] {
        let refill = QueueRefill.Context(
            current: recent.last?.item, queueItems: context.queueItems, playedIDs: context.playedIDs,
            history: context.history.map { QueueRefill.HistoryPlay(item: $0.item, playedAt: $0.playedAt) },
            library: context.library, now: context.now)
        let pools = QueueRefill.pools(refill)
        let seed = recent.last?.item.trackID ?? ""
        var locals: [Local] = []
        var seen = Set<String>()
        for (fromSession, pool) in [(true, pools.session), (false, pools.library)] {
            for item in pool where seen.insert(item.trackID).inserted && isPlayable(item) {
                let found = analysis(item)
                locals.append(Local(item: item, analysis: found, fit: Self.fitTrack(found), fromSession: fromSession,
                                    tie: QueueRefill.fnv1a(seed + "|" + item.trackID)))
            }
        }
        guard !locals.isEmpty else { return [] }

        let drift = Self.arcDrift(context.mixing.arc, playedCount: context.playedIDs.count) + Self.energyDrift(energyShift)
        let recentArtists = recent.map(\.item.artist)

        // Stage 1: the genre, from what a song itself says (artist, script, tags), for the whole pool before any
        // cut: it is cheap string work, and a cut by fit alone would drop the songs of the genre the DJ note names.
        // Another genre is left out.
        if let genre {
            for index in locals.indices {
                let votes = AIDJOfflineGenreInference.votes(title: locals[index].item.title,
                                                            artist: locals[index].item.artist)
                if votes.contains(where: { $0.genre == genre }) {
                    locals[index].status = .match
                } else if !votes.isEmpty {
                    locals[index].status = .conflict
                }
            }
            locals.removeAll { $0.status == .conflict }
            guard !locals.isEmpty else { return [] }
        }

        // Stage 2: fit (with the genre bonus), over everything. The shortlist keeps the chain cheap on a big library:
        // the best fits overall plus the best fits among the songs that vouch for the genre, so neither crowds out
        // the other.
        let firstPass = locals.map { Self.score($0, after: reference, drift: drift, recentArtists: recentArtists) }
        var order = Array(locals.indices)
        order.sort { a, b in
            firstPass[a] != firstPass[b] ? firstPass[a] > firstPass[b] : locals[a].tie < locals[b].tie
        }
        var chosen = Array(order.prefix(Self.shortlistSize))
        if genre != nil {
            let inChosen = Set(chosen)
            chosen += order.lazy.filter { locals[$0].status == .match && !inChosen.contains($0) }
                .prefix(Self.shortlistSize / 2)
        }
        let shortlist = chosen.map { locals[$0] }

        // Stage 3: a chain, each song the best fit after the one before it.
        let chain = Self.chain(shortlist, from: reference, drift: drift, recentArtists: recentArtists,
                               wanted: genre == nil ? limit : max(limit * 3, Self.gateRounds * Self.gateBatchSize))

        // Stage 4: with a key, the model checks what the tags and artists cannot vouch for.
        let accepted = await gated(chain, genre: genre, limit: limit)
        return accepted.map {
            QueueItem(source: $0.item.source, title: $0.item.title, artist: $0.item.artist,
                      durationSeconds: $0.item.durationSeconds, artworkURL: $0.item.artworkURL, pinned: false)
        }
    }

    /// 0...1: how well `local` follows a song with the `reference` fit.
    private static func score(_ local: Local, after reference: MixFitTrack, drift: Double, recentArtists: [String]) -> Double {
        let fit = MixFit.evaluate(local.fit, against: reference)
        var score = fit.score
        if let delta = fit.energyDelta {
            // The arc's wish for the energy step replaces part of the plain "stay close" term.
            score = 0.8 * score + 0.2 * max(0, 1 - abs(delta - drift))
        }
        // "Same style" is the point of the genre: a song that vouches for it outranks a better-fitting stranger.
        if local.status == .match { score += matchBonus }
        if local.fromSession { score += 0.03 }
        // The same artist again is allowed only when nothing else fits.
        let spacing = RankerFeatureMath.artistSpacing(artist: local.item.artist, recentArtists: recentArtists)
        return score * (0.5 + 0.5 * spacing)
    }

    private static func chain(_ pool: [Local], from reference: MixFitTrack, drift: Double, recentArtists: [String],
                              wanted: Int) -> [Local] {
        var remaining = pool
        var previous = reference
        var artists = recentArtists
        var out: [Local] = []
        while out.count < wanted, !remaining.isEmpty {
            var bestIndex = 0
            var bestScore = -Double.infinity
            for index in remaining.indices {
                let value = score(remaining[index], after: previous, drift: drift, recentArtists: artists)
                if value > bestScore || (value == bestScore && remaining[index].tie < remaining[bestIndex].tie) {
                    bestScore = value
                    bestIndex = index
                }
            }
            let picked = remaining.remove(at: bestIndex)
            out.append(picked)
            artists.append(picked.item.artist)
            if picked.fit.bpm != nil || picked.fit.key != nil || picked.fit.energy != nil { previous = picked.fit }
        }
        return out
    }

    /// The first `limit` songs of `chain` the genre gate lets through. Songs the artists, tags or script already
    /// vouch for pass without a check. Without a model (or when it cannot be reached) nothing is checked.
    private func gated(_ chain: [Local], genre: AIDJGenre?, limit: Int) async -> [Local] {
        guard let genre, let gate, provider() != nil else { return Array(chain.prefix(limit)) }
        let profile = profile(genre)
        var accepted: [Local] = []
        var index = 0
        var rounds = 0
        while accepted.count < limit, index < chain.count, rounds < Self.gateRounds {
            let batch = Array(chain[index..<min(chain.count, index + Self.gateBatchSize)])
            index += batch.count
            rounds += 1
            let unsure = batch.filter { $0.status != .match }
            var verdicts: [String: Bool]?
            if !unsure.isEmpty {
                let songs = unsure.map { TrackCandidate(videoID: "c" + String(format: "%016llx", $0.tie), title: $0.item.title,
                                                         artist: $0.item.artist) }
                verdicts = await gate.checkWithModel(songs, profile: profile)
                if Task.isCancelled { return [] }
                guard let checked = verdicts else {
                    // The model could not be reached: the music must not stop, so the picks go through unchecked.
                    return Array(chain.prefix(limit))
                }
                verdicts = checked
            }
            for local in batch {
                if local.status == .match {
                    accepted.append(local)
                } else if verdicts?["c" + String(format: "%016llx", local.tie)] == true {
                    accepted.append(local)
                }
                if accepted.count >= limit { break }
            }
        }
        return accepted
    }

    // MARK: - Streaming songs

    private func streamPicks(_ context: AIDJContinuationContext, recent: [AIDJRecentPlay], genre: AIDJGenre,
                             reference: AIDJRecentPlay?, referenceAnalysis: TrackAnalysis?,
                             source: any AIDJContinuationStreamSourcing, taken: Set<String>, limit: Int) async -> [QueueItem] {
        let profile = profile(genre)
        // Everything already queued or recently played, by track and by "artist|title", is not offered again.
        var excludedIDs = taken
        var excludedKeys = Set<String>()
        for item in context.queueItems { excludedIDs.insert(item.trackID); excludedKeys.insert(Self.titleKey(item)) }
        for play in recent + context.history { excludedIDs.insert(play.item.trackID); excludedKeys.insert(Self.titleKey(play.item)) }

        let found = await source.candidates(genre: genre, profile: profile, limit: limit * 3, excluding: excludedKeys)
        if Task.isCancelled { return [] }
        let fresh = found.filter { !excludedIDs.contains($0.videoID) && isPlayable($0.queueItem()) }
        guard !fresh.isEmpty else { return [] }
        let passed: [TrackCandidate]
        if let gate { passed = await gate.filter(fresh, profile: profile, trusted: []) } else { passed = fresh }
        if Task.isCancelled || passed.isEmpty { return [] }

        var ordered = passed
        if let ranker {
            let referenceEnergy = referenceAnalysis?.energy?.score ?? 5
            let target = min(max(referenceEnergy + 9 * Self.arcDrift(context.mixing.arc, playedCount: context.playedIDs.count), 1), 10)
            let previous: TrackCandidate? = {
                guard case .youtube(let videoID) = reference?.item.source else { return nil }
                return TrackCandidate(videoID: videoID, title: reference?.item.title ?? "", artist: reference?.item.artist ?? "")
            }()
            let ranking = RankingContext(
                profile: profile, request: AIDJSessionRequest(genre: genre), targetEnergy: target, previous: previous,
                previousAnalysis: referenceAnalysis, playedVideoIDs: excludedIDs,
                recentArtists: recent.suffix(6).map(\.item.artist), feedback: [])
            ordered = ranker.rank(passed, context: ranking).map(\.candidate)
        }
        return ordered.prefix(limit).map { $0.queueItem() }
    }

    private static func titleKey(_ item: QueueItem) -> String {
        AIDJDependencyStreamSource.key(artist: item.artist, title: item.title)
    }
}
