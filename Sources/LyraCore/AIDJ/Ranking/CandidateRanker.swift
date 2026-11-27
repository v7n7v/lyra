import Foundation

/// Preference counts for one artist or song (love/approve vs skip/remove/swap).
public struct RankerPreferenceCount: Codable, Sendable, Equatable {
    public var positive: Int
    public var negative: Int
    public init(positive: Int = 0, negative: Int = 0) {
        self.positive = positive
        self.negative = negative
    }
    public var total: Int { positive + negative }
    /// 0...1, 0.5 with no data (additive smoothing of one half observation each way).
    public var preference: Double { (Double(positive) + 0.5) / (Double(total) + 1) }
}

/// What the ranker learned for one genre.
struct RankerGenreLearning: Codable, Equatable {
    var weights: RankerWeights
    var feedbackCount: Int
    var artists: [String: RankerPreferenceCount]
    var songs: [String: RankerPreferenceCount]
}

/// The persisted file: versioned so the format can change later.
struct RankerStoredState: Codable, Equatable {
    static let currentVersion = 1
    var version: Int = RankerStoredState.currentVersion
    var genres: [String: RankerGenreLearning] = [:]
}

/// The deterministic ranker (plan section 5.5) with weights that learn from feedback.
///
/// Score = weighted sum of eight 0...1 features (see `RankerFeatures`) times novelty. Weights start from
/// `GenreProfileCatalog.defaultWeights` and move by an online logistic update on Love/approve (reward 1) and
/// skip/remove/swap (reward 0). A Thompson-style exploration noise on the weights (`exploration`, 0 = fully
/// deterministic) lets the ranker try alternatives early on, shrinking as feedback accumulates.
@MainActor
public final class CandidateRanker: CandidateRanking {
    public let storageURL: URL

    /// 0 = deterministic. Gaussian noise with standard deviation `exploration / sqrt(1 + feedbackCount)` is added
    /// to the weights (once per `rank` call), which are then projected back to valid weights.
    public var exploration: Double = 0.1

    /// Optional per-song analysis (by videoID) for songs the app has analysed: its key, grid tempo and energy
    /// are preferred over the model's estimates. Default nil.
    public var analysisLookup: ((String) -> TrackAnalysis?)?

    public static let learningRate = 0.05
    /// Steepness of the logistic link between the weighted score and the predicted chance of a good outcome.
    static let logisticSteepness = 6.0
    static let maxArtistEntries = 1000
    static let maxSongEntries = 2000
    static let maxRememberedArtists = 5000

    private var state: RankerStoredState
    private var rng: any RandomNumberGenerator
    /// videoID -> primary artist key, remembered from `rank` so `learn` can update artist preferences.
    private var artistByVideo: [String: String] = [:]

    /// Default: ~/Library/Application Support/Lyra/ai_ranker.json
    public init(storageURL: URL = LyraPaths.applicationSupport.appendingPathComponent("ai_ranker.json")) {
        self.storageURL = storageURL
        self.rng = SystemRandomNumberGenerator()
        self.state = Self.load(from: storageURL)
    }

    /// Same, with an injected random source (deterministic exploration for tests and replays).
    public init(storageURL: URL, randomSource: any RandomNumberGenerator) {
        self.storageURL = storageURL
        self.rng = randomSource
        self.state = Self.load(from: storageURL)
    }

    // MARK: - Inspection

    /// The weights currently in use for `genre` (learned, or the genre defaults).
    public func weights(for genre: AIDJGenre) -> RankerWeights {
        state.genres[genre.rawValue]?.weights ?? GenreProfileCatalog.defaultWeights(for: genre).projected()
    }

    /// How many feedback events trained `genre`.
    public func feedbackCount(for genre: AIDJGenre) -> Int {
        state.genres[genre.rawValue]?.feedbackCount ?? 0
    }

    /// Learned preference counts for an artist (any spelling) or song in `genre`.
    public func artistPreference(_ artist: String, genre: AIDJGenre) -> RankerPreferenceCount {
        state.genres[genre.rawValue]?.artists[RankerFeatureMath.primaryArtist(artist)] ?? RankerPreferenceCount()
    }

    public func songPreference(videoID: String, genre: AIDJGenre) -> RankerPreferenceCount {
        state.genres[genre.rawValue]?.songs[videoID] ?? RankerPreferenceCount()
    }

    // MARK: - Ranking

    public func rank(_ candidates: [TrackCandidate], context: RankingContext) -> [RankedCandidate] {
        guard !candidates.isEmpty else { return [] }
        remember(candidates)
        let weights = rankingWeights(for: context.profile.genre)
        let features = self.features(for: candidates, context: context)
        let ranked = candidates.indices.map { i -> RankedCandidate in
            let f = features[i]
            let score = RankerFeatureMath.weightedSum(f, weights: weights) * RankerFeatureMath.clamp01(f.novelty)
            return RankedCandidate(candidate: candidates[i], features: f, score: score)
        }
        // Songs already played this session always rank last; ties break by videoID so the order is stable.
        return ranked.sorted { a, b in
            let aPlayed = a.features.novelty == 0, bPlayed = b.features.novelty == 0
            if aPlayed != bPlayed { return !aPlayed }
            if a.score != b.score { return a.score > b.score }
            return a.candidate.videoID < b.candidate.videoID
        }
    }

    /// The eight features for each candidate (same order as `candidates`).
    public func features(for candidates: [TrackCandidate], context: RankingContext) -> [RankerFeatures] {
        let profile = context.profile
        let popularity = RankerFeatureMath.popularity(of: candidates, profile: profile)
        let previousBPM = context.previousAnalysis?.grid?.bpm ?? context.previous?.estimatedBPM
        let previousKey = context.previousAnalysis?.key
        let span = profile.eraSpan
        let learning = state.genres[profile.genre.rawValue]

        return candidates.indices.map { i in
            let c = candidates[i]
            let analysis = analysisLookup?(c.videoID)
            let key: Double
            if profile.usesKeyMatching, let a = previousKey, let b = analysis?.key, min(a.confidence, b.confidence) >= 0.3 {
                key = RankerFeatureMath.clamp01(HarmonicRules.effectiveCompatibility(from: a, to: b))
            } else {
                key = RankerFeatureMath.neutral
            }
            return RankerFeatures(
                popularity: popularity[i],
                energyFit: RankerFeatureMath.energyFit(energy: analysis?.energy?.score ?? c.estimatedEnergy,
                                                       target: context.targetEnergy),
                tempoFit: RankerFeatureMath.tempoFit(previousBPM: previousBPM,
                                                     candidateBPM: analysis?.grid?.bpm ?? c.estimatedBPM),
                keyFit: key,
                novelty: context.playedVideoIDs.contains(c.videoID) ? 0 : 1,
                artistSpacing: RankerFeatureMath.artistSpacing(artist: c.artist, recentArtists: context.recentArtists),
                eraBalance: RankerFeatureMath.eraBalance(year: c.year, span: span, eraBias: context.request.eraBias),
                feedback: feedbackFeature(for: c, learning: learning))
        }
    }

    /// Learned preference for the song and artist mapped to 0...1 (0.5 = neutral).
    private func feedbackFeature(for c: TrackCandidate, learning: RankerGenreLearning?) -> Double {
        guard let learning else { return RankerFeatureMath.neutral }
        let song = learning.songs[c.videoID]?.preference ?? RankerFeatureMath.neutral
        let artist = learning.artists[RankerFeatureMath.primaryArtist(c.artist)]?.preference ?? RankerFeatureMath.neutral
        return RankerFeatureMath.clamp01(0.6 * song + 0.4 * artist)
    }

    /// Learned weights, plus Thompson-style noise when exploring.
    private func rankingWeights(for genre: AIDJGenre) -> RankerWeights {
        let base = weights(for: genre)
        guard exploration.isFinite, exploration > 0 else { return base }
        let sigma = exploration / (1 + Double(feedbackCount(for: genre))).squareRoot()
        let noisy = base.vector.map { $0 + sigma * gaussian() }
        return RankerWeights(vector: RankerWeights.project(noisy))
    }

    private func gaussian() -> Double {
        // Box-Muller from two uniforms in (0, 1].
        let u1 = 1 - uniform()
        let u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }

    private func uniform() -> Double {
        Double(rng.next() >> 11) / Double(1 << 53)
    }

    private func remember(_ candidates: [TrackCandidate]) {
        if artistByVideo.count > Self.maxRememberedArtists { artistByVideo.removeAll(keepingCapacity: true) }
        for c in candidates { artistByVideo[c.videoID] = RankerFeatureMath.primaryArtist(c.artist) }
    }

    // MARK: - Learning

    /// love/approve = 1; skip/remove/swap = 0; moreEnergy/chill/surpriseMe are set-level and do not train.
    static func reward(for feedback: AIDJFeedback) -> Double? {
        switch feedback {
        case .love, .approve: return 1
        case .skip, .remove, .swap: return 0
        case .moreEnergy, .chill, .surpriseMe: return nil
        }
    }

    public func learn(from event: AIDJFeedbackEvent, features: RankerFeatures, genre: AIDJGenre) {
        guard let reward = Self.reward(for: event.feedback) else { return }
        var learning = state.genres[genre.rawValue] ?? RankerGenreLearning(
            weights: GenreProfileCatalog.defaultWeights(for: genre).projected(), feedbackCount: 0, artists: [:], songs: [:])

        // Online logistic regression on the weights: p = sigmoid(k * (w.x - 0.5)); w -= lr * (p - y) * (x - 0.5).
        // Features are centred on 0.5 (the neutral value) so only features that are better or worse than
        // neutral move their weight; features that are almost always 1 (such as era balance at bias 0) do not
        // drift on every event.
        let x = RankerFeatureMath.featureVector(features)
        let w = learning.weights.vector
        let score = zip(w, x).reduce(0) { $0 + $1.0 * $1.1 }
        let predicted = 1 / (1 + exp(-Self.logisticSteepness * (score - 0.5)))
        let error = predicted - reward
        var updated = zip(w, x).map { $0 - Self.learningRate * error * ($1 - 0.5) }
        let total = updated.reduce(0, +)
        if total > 0 { updated = updated.map { $0 / total } }
        learning.weights = RankerWeights(vector: RankerWeights.project(updated))
        learning.feedbackCount += 1

        if let id = event.videoID, !id.isEmpty {
            Self.bump(&learning.songs[id], positive: reward == 1)
            if let artist = artistByVideo[id], !artist.isEmpty {
                Self.bump(&learning.artists[artist], positive: reward == 1)
            }
            Self.trim(&learning.songs, to: Self.maxSongEntries)
            Self.trim(&learning.artists, to: Self.maxArtistEntries)
        }
        state.genres[genre.rawValue] = learning
        save()
    }

    public func resetLearning(genre: AIDJGenre?) {
        if let genre { state.genres[genre.rawValue] = nil } else { state.genres = [:] }
        save()
    }

    private static func bump(_ entry: inout RankerPreferenceCount?, positive: Bool) {
        var value = entry ?? RankerPreferenceCount()
        if positive { value.positive += 1 } else { value.negative += 1 }
        entry = value
    }

    /// Drops the least-observed entries (ties by key) when a table grows past `limit`.
    static func trim(_ table: inout [String: RankerPreferenceCount], to limit: Int) {
        guard table.count > limit else { return }
        let drop = table.sorted { ($0.value.total, $0.key) < ($1.value.total, $1.key) }.prefix(table.count - limit)
        for (key, _) in drop { table[key] = nil }
    }

    // MARK: - Persistence

    /// Missing, unreadable, corrupt or newer-version files give a clean default state.
    static func load(from url: URL) -> RankerStoredState {
        guard let data = try? Data(contentsOf: url),
              var stored = try? JSONDecoder().decode(RankerStoredState.self, from: data),
              stored.version == RankerStoredState.currentVersion else { return RankerStoredState() }
        var genres: [String: RankerGenreLearning] = [:]
        for (key, var learning) in stored.genres where AIDJGenre(rawValue: key) != nil {
            learning.weights = learning.weights.projected()
            learning.feedbackCount = max(0, learning.feedbackCount)
            genres[key] = learning
        }
        stored.genres = genres
        return stored
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: storageURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(state).write(to: storageURL, options: .atomic)
        } catch {
            // Learning is a convenience: failing to persist must never disturb the set.
        }
    }
}
