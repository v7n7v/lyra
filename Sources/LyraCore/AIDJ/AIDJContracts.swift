import Foundation

// AI DJ (M8) shared contract: orchestrator-owned, frozen for the AI DJ swarm round.
// Plan: docs/plans/ai-dj-plan.md. Builders may ADD types and members in their own files, but must not
// change or remove anything declared here without the orchestrator.
//
// Ownership:
//   B1  AIProvider implementations, AIProviderFactory, KeychainStore (app), Settings ▸ AI DJ, decision log + CSV + metrics
//   B2  SongResolving (hidden YouTube Music search, app), PopularityProviding (YouTube Data API, Last.fm, cache)
//   B3  GenreProfileCatalog (Ethiopian + 5 English), CandidateRanking (ranker + feedback learning)
//   B4  SetPlanning (LLM + ranker-only fallback, validator), AIDJTransitionAdvising, advisor honoured by Autopilot, moments
//   B5  AIDJSessionController, AIDJHost (StudioViewModel), AI DJ sheet, co-pilot card, DJ notes, feedback keycaps
//   B6  Stream analysis (remembered live analysis, live key/energy), key lock (streams + local)

// MARK: - Session request

/// The genres the AI DJ knows. Ethiopian first, then five popular English-language genres.
public enum AIDJGenre: String, Codable, Sendable, CaseIterable, Identifiable {
    case ethiopian
    case pop
    case hipHop
    case rnb
    case dance
    case rock

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ethiopian: return "Ethiopian"
        case .pop: return "Pop"
        case .hipHop: return "Hip-Hop / Rap"
        case .rnb: return "R&B"
        case .dance: return "Dance / EDM"
        case .rock: return "Rock"
        }
    }
}

/// Hands-free plays everything; co-pilot proposes the next songs and waits for approval.
public enum AIDJMode: String, Codable, Sendable, CaseIterable {
    case handsFree
    case coPilot
}

/// What the user asked for when starting a set.
public struct AIDJSessionRequest: Codable, Sendable, Equatable {
    public var genre: AIDJGenre
    public var mode: AIDJMode
    /// Optional free text ("wedding after-party, high energy"). Untrusted: passed to the model as data only.
    public var vibe: String
    /// Set length in minutes; 0 = endless.
    public var lengthMinutes: Int
    /// -1 = classic only ... 0 = balanced ... +1 = modern only.
    public var eraBias: Double
    /// -1 = traditional/acoustic ... 0 = balanced ... +1 = electronic/produced.
    public var styleBias: Double
    public var allowExplicit: Bool

    public init(genre: AIDJGenre = .ethiopian, mode: AIDJMode = .handsFree, vibe: String = "",
                lengthMinutes: Int = 60, eraBias: Double = 0, styleBias: Double = 0, allowExplicit: Bool = true) {
        self.genre = genre
        self.mode = mode
        self.vibe = String(vibe.prefix(200))
        self.lengthMinutes = max(0, min(lengthMinutes, 600))
        self.eraBias = eraBias.isFinite ? min(max(eraBias, -1), 1) : 0
        self.styleBias = styleBias.isFinite ? min(max(styleBias, -1), 1) : 0
        self.allowExplicit = allowExplicit
    }
}

// MARK: - AI providers (B1)

/// Provider presets. Everything except `.anthropic` speaks the OpenAI Chat Completions format.
public enum AIProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case openRouter
    case openAI
    case gemini
    case groq
    case deepSeek
    case anthropic
    case ollama
    case lmStudio
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openRouter: return "OpenRouter"
        case .openAI: return "OpenAI"
        case .gemini: return "Google Gemini"
        case .groq: return "Groq"
        case .deepSeek: return "DeepSeek"
        case .anthropic: return "Anthropic (Claude)"
        case .ollama: return "Ollama (on this Mac)"
        case .lmStudio: return "LM Studio (on this Mac)"
        case .custom: return "Custom (OpenAI-compatible)"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .openRouter: return "https://openrouter.ai/api/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai/"
        case .groq: return "https://api.groq.com/openai/v1"
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .ollama: return "http://localhost:11434/v1"
        case .lmStudio: return "http://localhost:1234/v1"
        case .custom: return ""
        }
    }

    /// Local servers usually run without a key.
    public var requiresKey: Bool { self != .ollama && self != .lmStudio }

    /// True for the Anthropic Messages API; false for the OpenAI-compatible format.
    public var usesAnthropicFormat: Bool { self == .anthropic }
}

/// Which provider and model to use. The key is never stored here (Keychain only, see `AISecretStore`).
public struct AIProviderConfig: Codable, Sendable, Equatable {
    public var kind: AIProviderKind
    /// Empty = the kind's default base URL.
    public var baseURL: String
    public var model: String

    public init(kind: AIProviderKind = .openRouter, baseURL: String = "", model: String = "") {
        self.kind = kind
        self.baseURL = baseURL
        self.model = model
    }

    public var effectiveBaseURL: String { baseURL.isEmpty ? kind.defaultBaseURL : baseURL }
}

/// One structured request. The response must be a JSON object matching `jsonSchema`.
public struct AIRequest: Sendable, Equatable {
    public var system: String
    public var user: String
    /// Short identifier for the schema (used by providers that name schemas).
    public var schemaName: String
    /// JSON Schema (draft 2020-12 subset: object/array/string/number/integer/boolean/enum/required) as JSON text.
    public var jsonSchema: String
    public var maxOutputTokens: Int
    public var timeoutSeconds: Double

    public init(system: String, user: String, schemaName: String, jsonSchema: String,
                maxOutputTokens: Int = 1500, timeoutSeconds: Double = 30) {
        self.system = system
        self.user = user
        self.schemaName = schemaName
        self.jsonSchema = jsonSchema
        self.maxOutputTokens = maxOutputTokens
        self.timeoutSeconds = timeoutSeconds
    }
}

public struct AIUsage: Codable, Sendable, Equatable {
    public var inputTokens: Int
    public var outputTokens: Int
    public init(inputTokens: Int = 0, outputTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
    public var total: Int { inputTokens + outputTokens }
}

public struct AIResponse: Sendable, Equatable {
    /// The model's JSON object (UTF-8). Already checked to be a JSON object; schema validation is the caller's.
    public var json: Data
    public var usage: AIUsage
    /// Model name the provider reports (may differ from the requested one, e.g. on OpenRouter).
    public var model: String

    public init(json: Data, usage: AIUsage = AIUsage(), model: String = "") {
        self.json = json
        self.usage = usage
        self.model = model
    }
}

public enum AIProviderError: Error, Sendable, Equatable {
    case missingKey
    case invalidBaseURL(String)
    case http(status: Int, message: String)
    case rateLimited(retryAfterSeconds: Double?)
    case timeout
    case network(String)
    case invalidJSON(String)
    case schemaMismatch(String)
    case budgetExceeded
    case cancelled
}

/// Any AI provider. Implementations must never log or echo the key, and must use https (http only for localhost).
public protocol AIProvider: Sendable {
    var config: AIProviderConfig { get }
    func complete(_ request: AIRequest) async throws -> AIResponse
}

/// Keychain-backed secrets (generic passwords, service `com.glassdeck.studio.ai`). Values are never logged.
public enum AISecretAccount: Sendable, Hashable {
    case aiProvider(AIProviderKind)
    case youtubeDataAPI
    case lastFM

    public var account: String {
        switch self {
        case .aiProvider(let kind): return "ai-provider." + kind.rawValue
        case .youtubeDataAPI: return "youtube-data-api"
        case .lastFM: return "lastfm"
        }
    }
}

public protocol AISecretStore: Sendable {
    func secret(for account: AISecretAccount) -> String?
    /// nil removes the item.
    func setSecret(_ value: String?, for account: AISecretAccount) throws
}

// MARK: - Songs and popularity (B2)

/// A song to look up on YouTube Music. Titles may be in Ge'ez script or transliterated.
public struct SongQuery: Codable, Sendable, Hashable {
    public var title: String
    public var artist: String
    public var yearHint: Int?

    public init(title: String, artist: String, yearHint: Int? = nil) {
        self.title = String(title.prefix(200))
        self.artist = String(artist.prefix(200))
        self.yearHint = yearHint
    }
}

/// Raw popularity counts. Any field may be missing; the model's own numbers never go here.
public struct PopularitySignals: Codable, Sendable, Equatable, Hashable {
    /// "N plays" shown on the YouTube Music search row.
    public var youtubePlays: Int64?
    /// YouTube Data API `videos.list` statistics.
    public var youtubeViews: Int64?
    public var youtubeLikes: Int64?
    /// Last.fm `track.getInfo`.
    public var lastFMListeners: Int64?
    public var lastFMPlaycount: Int64?
    public var fetchedAt: Date?

    public init(youtubePlays: Int64? = nil, youtubeViews: Int64? = nil, youtubeLikes: Int64? = nil,
                lastFMListeners: Int64? = nil, lastFMPlaycount: Int64? = nil, fetchedAt: Date? = nil) {
        self.youtubePlays = youtubePlays
        self.youtubeViews = youtubeViews
        self.youtubeLikes = youtubeLikes
        self.lastFMListeners = lastFMListeners
        self.lastFMPlaycount = lastFMPlaycount
        self.fetchedAt = fetchedAt
    }

    /// Fills missing fields from `other` (self wins).
    public func merged(with other: PopularitySignals) -> PopularitySignals {
        PopularitySignals(youtubePlays: youtubePlays ?? other.youtubePlays,
                          youtubeViews: youtubeViews ?? other.youtubeViews,
                          youtubeLikes: youtubeLikes ?? other.youtubeLikes,
                          lastFMListeners: lastFMListeners ?? other.lastFMListeners,
                          lastFMPlaycount: lastFMPlaycount ?? other.lastFMPlaycount,
                          fetchedAt: [fetchedAt, other.fetchedAt].compactMap { $0 }.max())
    }
}

/// A song that exists on YouTube Music (resolved to a videoID) and may be queued.
public struct TrackCandidate: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var videoID: String
    public var title: String
    public var artist: String
    public var album: String?
    public var durationSeconds: Double?
    public var artworkURL: String?
    /// Release year when known (metadata or a model hint).
    public var year: Int?
    public var popularity: PopularitySignals
    /// Model hints, low confidence: used for ranking only, never for beat-matching.
    public var estimatedEnergy: Double?
    public var estimatedBPM: Double?
    /// Free-form tags (genre, sub-style, era, "eskista", "tizita", ...).
    public var tags: [String]

    public var id: String { videoID }

    public init(videoID: String, title: String, artist: String, album: String? = nil, durationSeconds: Double? = nil,
                artworkURL: String? = nil, year: Int? = nil, popularity: PopularitySignals = PopularitySignals(),
                estimatedEnergy: Double? = nil, estimatedBPM: Double? = nil, tags: [String] = []) {
        self.videoID = videoID
        self.title = title
        self.artist = artist
        self.album = album
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
        self.year = year
        self.popularity = popularity
        self.estimatedEnergy = estimatedEnergy
        self.estimatedBPM = estimatedBPM
        self.tags = tags
    }

    /// The queue entry for this song (a fresh queue item ID each call).
    public func queueItem() -> QueueItem {
        QueueItem(source: .youtube(videoID: videoID), title: title, artist: artist,
                  durationSeconds: durationSeconds, artworkURL: artworkURL)
    }
}

/// Finds songs on YouTube Music. The app's implementation drives a hidden search web view (B2).
@MainActor
public protocol SongResolving: AnyObject {
    /// The best clean studio version, or nil when nothing acceptable was found.
    func resolve(_ query: SongQuery) async throws -> TrackCandidate?
}

/// Popularity from outside sources (YouTube Data API, Last.fm). Missing keys simply give fewer signals.
public protocol PopularityProviding: Sendable {
    /// Signals keyed by videoID. Never throws: failures give empty signals for that song.
    func signals(for candidates: [TrackCandidate]) async -> [String: PopularitySignals]
    /// Top songs for a Last.fm tag (empty without a Last.fm key or on failure).
    func topTracks(tag: String, limit: Int) async -> [SongQuery]
}

// MARK: - Transitions (B4 honours advice in the Autopilot)

/// A special transition decoration, built on the audio clock on top of a base recipe kind.
public enum TransitionMoment: String, Codable, Sendable, CaseIterable {
    /// Outgoing bass cut, the incoming lands on its drop with a Bass Drop-style hit.
    case dropSwap
    /// Echo Freeze on the outgoing's last beat, then the incoming.
    case echoFreeze
    /// Vinyl brake into a cut.
    case brakeCut
    /// High-pass build with a riser into the incoming.
    case filterBuild
}

/// What the AI DJ would like the next transition to be. The selector honours it only when the
/// constraints and the validator allow; otherwise it plans exactly as without advice.
public struct TransitionAdvice: Codable, Sendable, Equatable, Hashable {
    /// Best first. Kinds the constraints forbid are skipped.
    public var preferredKinds: [TransitionKind]
    public var minLengthBeats: Double?
    public var maxLengthBeats: Double?
    /// 0 = subtle ... 1 = big (effects wetness, riser length).
    public var intensity: Double
    public var moment: TransitionMoment?
    /// Shown in DJ notes.
    public var reason: String

    public init(preferredKinds: [TransitionKind], minLengthBeats: Double? = nil, maxLengthBeats: Double? = nil,
                intensity: Double = 0.5, moment: TransitionMoment? = nil, reason: String = "") {
        self.preferredKinds = preferredKinds
        self.minLengthBeats = minLengthBeats
        self.maxLengthBeats = maxLengthBeats
        self.intensity = intensity.isFinite ? min(max(intensity, 0), 1) : 0.5
        self.moment = moment
        self.reason = reason
    }
}

/// Optional seam in `AutopilotController`: consulted synchronously inside `makePlan`, so advice must be
/// precomputed. Returning nil (or no advisor) keeps today's behaviour exactly.
@MainActor
public protocol AutopilotTransitionAdvisor: AnyObject {
    func advice(outgoing: QueueItem, incoming: QueueItem) -> TransitionAdvice?
}

// MARK: - Genre profiles (B3)

/// One transition the genre likes, with a weight and a length range.
public struct PlaybookEntry: Codable, Sendable, Equatable, Hashable {
    public var kind: TransitionKind
    public var weight: Double
    public var minBeats: Double
    public var maxBeats: Double

    public init(kind: TransitionKind, weight: Double, minBeats: Double, maxBeats: Double) {
        self.kind = kind
        self.weight = weight
        self.minBeats = minBeats
        self.maxBeats = maxBeats
    }
}

/// A point on the set's energy curve: position 0...1 through the set, energy 1...10.
public struct ArcPoint: Codable, Sendable, Equatable, Hashable {
    public var position: Double
    public var energy: Double
    public init(position: Double, energy: Double) {
        self.position = position
        self.energy = energy
    }
}

/// An era used to normalise popularity (old songs have fewer plays).
public struct EraBucket: Codable, Sendable, Equatable, Hashable {
    public var name: String
    public var fromYear: Int
    public var toYear: Int
    public init(name: String, fromYear: Int, toYear: Int) {
        self.name = name
        self.fromYear = fromYear
        self.toYear = toYear
    }
}

/// Everything the AI DJ knows about a genre. Data, not code: tune values without touching logic.
public struct GenreProfile: Codable, Sendable, Equatable {
    public var genre: AIDJGenre
    public var minBPM: Double
    public var maxBPM: Double
    public var subStyles: [String]
    /// Last.fm tags for `topTracks`.
    public var seedTags: [String]
    /// Guidance for the model (artists, eras, styles to draw from). Plain text.
    public var seedHints: String
    /// Camelot key matching (off for Ethiopian: qenet modes are pentatonic and often not equal-tempered).
    public var usesKeyMatching: Bool
    /// Grid confidence both songs need before a long (>= 16 beat) beat-matched blend.
    public var minGridConfidenceForLongBlend: Double
    public var playbook: [PlaybookEntry]
    /// Big moments allowed per 10 minutes.
    public var momentsPer10Minutes: Int
    public var moments: [TransitionMoment]
    public var energyArc: [ArcPoint]
    public var eras: [EraBucket]
    /// Match titles in Ge'ez script and transliteration (Ethiopian).
    public var matchesGeEzScript: Bool

    public init(genre: AIDJGenre, minBPM: Double, maxBPM: Double, subStyles: [String], seedTags: [String],
                seedHints: String, usesKeyMatching: Bool, minGridConfidenceForLongBlend: Double,
                playbook: [PlaybookEntry], momentsPer10Minutes: Int, moments: [TransitionMoment],
                energyArc: [ArcPoint], eras: [EraBucket], matchesGeEzScript: Bool = false) {
        self.genre = genre
        self.minBPM = minBPM
        self.maxBPM = maxBPM
        self.subStyles = subStyles
        self.seedTags = seedTags
        self.seedHints = seedHints
        self.usesKeyMatching = usesKeyMatching
        self.minGridConfidenceForLongBlend = minGridConfidenceForLongBlend
        self.playbook = playbook
        self.momentsPer10Minutes = momentsPer10Minutes
        self.moments = moments
        self.energyArc = energyArc
        self.eras = eras
        self.matchesGeEzScript = matchesGeEzScript
    }
}

// MARK: - Ranking and feedback (B3)

/// Feedback from the live keycaps and the co-pilot card.
public enum AIDJFeedback: String, Codable, Sendable, CaseIterable {
    case moreEnergy
    case chill
    case surpriseMe
    case skip
    case love
    case approve
    case swap
    case remove
}

public struct AIDJFeedbackEvent: Codable, Sendable, Equatable {
    public var feedback: AIDJFeedback
    /// The song it was about (nil for set-wide feedback such as More energy).
    public var videoID: String?
    public var at: Date
    public init(feedback: AIDJFeedback, videoID: String? = nil, at: Date = Date()) {
        self.feedback = feedback
        self.videoID = videoID
        self.at = at
    }
}

/// Ranker features, each 0...1 (1 = best).
public struct RankerFeatures: Codable, Sendable, Equatable, Hashable {
    public var popularity: Double
    public var energyFit: Double
    public var tempoFit: Double
    public var keyFit: Double
    public var novelty: Double
    public var artistSpacing: Double
    public var eraBalance: Double
    public var feedback: Double

    public init(popularity: Double = 0, energyFit: Double = 0, tempoFit: Double = 0, keyFit: Double = 0,
                novelty: Double = 0, artistSpacing: Double = 0, eraBalance: Double = 0, feedback: Double = 0) {
        self.popularity = popularity
        self.energyFit = energyFit
        self.tempoFit = tempoFit
        self.keyFit = keyFit
        self.novelty = novelty
        self.artistSpacing = artistSpacing
        self.eraBalance = eraBalance
        self.feedback = feedback
    }
}

public struct RankedCandidate: Sendable, Equatable {
    public var candidate: TrackCandidate
    public var features: RankerFeatures
    public var score: Double
    public init(candidate: TrackCandidate, features: RankerFeatures, score: Double) {
        self.candidate = candidate
        self.features = features
        self.score = score
    }
}

/// What the ranker needs to know about the moment in the set.
public struct RankingContext: Sendable {
    public var profile: GenreProfile
    public var request: AIDJSessionRequest
    /// Target energy (1...10) at the point the next song will play.
    public var targetEnergy: Double
    /// The song before the one being chosen, and its analysis when known.
    public var previous: TrackCandidate?
    public var previousAnalysis: TrackAnalysis?
    /// Songs played in this session (videoIDs) and recent artists, newest last.
    public var playedVideoIDs: Set<String>
    public var recentArtists: [String]
    public var feedback: [AIDJFeedbackEvent]

    public init(profile: GenreProfile, request: AIDJSessionRequest, targetEnergy: Double,
                previous: TrackCandidate? = nil, previousAnalysis: TrackAnalysis? = nil,
                playedVideoIDs: Set<String> = [], recentArtists: [String] = [], feedback: [AIDJFeedbackEvent] = []) {
        self.profile = profile
        self.request = request
        self.targetEnergy = targetEnergy
        self.previous = previous
        self.previousAnalysis = previousAnalysis
        self.playedVideoIDs = playedVideoIDs
        self.recentArtists = recentArtists
        self.feedback = feedback
    }
}

/// Deterministic ranking with weights learned from feedback (stored locally per genre).
@MainActor
public protocol CandidateRanking: AnyObject {
    /// Best first.
    func rank(_ candidates: [TrackCandidate], context: RankingContext) -> [RankedCandidate]
    /// Updates the learned weights for `genre` from one feedback event about a song with `features`.
    func learn(from event: AIDJFeedbackEvent, features: RankerFeatures, genre: AIDJGenre)
    /// Forgets everything learned for `genre` (nil = all genres).
    func resetLearning(genre: AIDJGenre?)
}

// MARK: - Set planning (B4)

public struct SetArcSegment: Codable, Sendable, Equatable {
    public var name: String
    /// Fractions of the set, 0...1.
    public var start: Double
    public var end: Double
    /// 1...10.
    public var targetEnergy: Double
    public var moment: TransitionMoment?

    public init(name: String, start: Double, end: Double, targetEnergy: Double, moment: TransitionMoment? = nil) {
        self.name = name
        self.start = start
        self.end = end
        self.targetEnergy = targetEnergy
        self.moment = moment
    }
}

public struct SetPick: Codable, Sendable, Equatable {
    /// Must be a videoID from the candidate pool given to the planner.
    public var videoID: String
    public var reason: String
    /// Optional note about how to mix into this song (shown in DJ notes).
    public var transitionNote: String?

    public init(videoID: String, reason: String, transitionNote: String? = nil) {
        self.videoID = videoID
        self.reason = reason
        self.transitionNote = transitionNote
    }
}

/// The planner's answer: the energy arc (initial plan only), the next picks, and songs it wants looked up.
public struct SetPlan: Codable, Sendable, Equatable {
    public var arc: [SetArcSegment]
    public var picks: [SetPick]
    /// Songs not in the pool yet; the session resolves them for later picks.
    public var discover: [SongQuery]
    /// True when the plan came from the ranker alone (no AI, or the AI failed).
    public var isFallback: Bool

    public init(arc: [SetArcSegment] = [], picks: [SetPick] = [], discover: [SongQuery] = [], isFallback: Bool = false) {
        self.arc = arc
        self.picks = picks
        self.discover = discover
        self.isFallback = isFallback
    }
}

public struct PlanningContext: Sendable {
    public var request: AIDJSessionRequest
    public var profile: GenreProfile
    /// Already narrowed by the ranker (about 40), best first.
    public var ranked: [RankedCandidate]
    /// Songs played so far, oldest first.
    public var played: [TrackCandidate]
    public var recentFeedback: [AIDJFeedbackEvent]
    /// 0...1 through the set (0 for endless sets until 60 minutes have passed, then cycling).
    public var elapsedFraction: Double
    public var picksWanted: Int
    /// The arc from the initial plan (empty when asking for it).
    public var arc: [SetArcSegment]

    public init(request: AIDJSessionRequest, profile: GenreProfile, ranked: [RankedCandidate],
                played: [TrackCandidate] = [], recentFeedback: [AIDJFeedbackEvent] = [],
                elapsedFraction: Double = 0, picksWanted: Int = 3, arc: [SetArcSegment] = []) {
        self.request = request
        self.profile = profile
        self.ranked = ranked
        self.played = played
        self.recentFeedback = recentFeedback
        self.elapsedFraction = elapsedFraction
        self.picksWanted = picksWanted
        self.arc = arc
    }
}

/// Plans the set. The LLM planner falls back to ranker-only picks on any failure, so it never throws for
/// AI problems; it throws only `CancellationError`.
@MainActor
public protocol SetPlanning: AnyObject {
    func initialPlan(_ context: PlanningContext) async throws -> SetPlan
    func nextPicks(_ context: PlanningContext) async throws -> SetPlan
}

/// Context for precomputing advice for one transition.
public struct AdviceContext: Sendable {
    public var profile: GenreProfile
    public var outgoing: TrackCandidate?
    public var incoming: TrackCandidate?
    public var outgoingAnalysis: TrackAnalysis?
    public var incomingAnalysis: TrackAnalysis?
    /// 0...1 through the set.
    public var arcPosition: Double
    public var targetEnergy: Double
    /// Moment the arc asks for here, if any, and how many moments played in the last 10 minutes.
    public var momentWanted: TransitionMoment?
    public var momentsInLast10Minutes: Int

    public init(profile: GenreProfile, outgoing: TrackCandidate? = nil, incoming: TrackCandidate? = nil,
                outgoingAnalysis: TrackAnalysis? = nil, incomingAnalysis: TrackAnalysis? = nil,
                arcPosition: Double = 0, targetEnergy: Double = 5, momentWanted: TransitionMoment? = nil,
                momentsInLast10Minutes: Int = 0) {
        self.profile = profile
        self.outgoing = outgoing
        self.incoming = incoming
        self.outgoingAnalysis = outgoingAnalysis
        self.incomingAnalysis = incomingAnalysis
        self.arcPosition = arcPosition
        self.targetEnergy = targetEnergy
        self.momentWanted = momentWanted
        self.momentsInLast10Minutes = momentsInLast10Minutes
    }
}

/// The AI DJ's advisor: precomputes advice per queue pair, then answers the Autopilot synchronously.
@MainActor
public protocol AIDJTransitionAdvising: AutopilotTransitionAdvisor {
    func prepare(outgoing: QueueItem, incoming: QueueItem, context: AdviceContext) async
    func reset()
    /// Drops the advice prepared for any pair with one of these queue items (a song's analysis improved, e.g. a
    /// silent pre-scan learned its beat grid), so the next `prepare` reads the new analysis.
    func forgetAdvice(involving itemIDs: Set<UUID>)
}

public extension AIDJTransitionAdvising {
    func forgetAdvice(involving itemIDs: Set<UUID>) {}
}

// MARK: - Decision log (B1 writes it; B4/B5 call it)

public enum AIDJDecisionKind: String, Codable, Sendable, CaseIterable {
    case sessionStart
    case candidatesRanked
    case planReceived
    case pickQueued
    case adviceGiven
    case transitionPlayed
    case feedback
    case fallback
    case aiUsage
    case error
    case sessionEnd
}

/// One logged decision. No audio, no keys, no account data.
public struct AIDJDecision: Codable, Sendable, Equatable {
    public var at: Date
    public var kind: AIDJDecisionKind
    public var videoID: String?
    /// Small string facts ("reason", "kind", "model", "tokens", ...). Values are capped at 500 characters.
    public var detail: [String: String]
    public var features: RankerFeatures?
    public var score: Double?

    public init(at: Date = Date(), kind: AIDJDecisionKind, videoID: String? = nil, detail: [String: String] = [:],
                features: RankerFeatures? = nil, score: Double? = nil) {
        self.at = at
        self.kind = kind
        self.videoID = videoID
        self.detail = detail.mapValues { String($0.prefix(500)) }
        self.features = features
        self.score = score
    }
}

@MainActor
public protocol AIDJDecisionLogging: AnyObject {
    func log(_ decision: AIDJDecision)
}

// MARK: - Session (B5)

/// What the session needs from the app. `StudioViewModel` implements it (B5).
@MainActor
public protocol AIDJHost: AnyObject {
    var queue: QueueModel { get }
    var autopilot: AutopilotController { get }
    /// Turns Autopilot on (it plays the queue) or off.
    func setAutopilotEnabled(_ on: Bool)
    /// The analysis Lyra has for a track ID (offline or remembered live analysis), if any.
    func analysis(forTrackID trackID: String) -> TrackAnalysis?
    /// Key lock for both decks (B6 implements the audio side).
    func setKeyLock(_ on: Bool)
    /// Beat-match into streaming tracks (Autopilot's `beatMatchStreamingIncoming`).
    func setBeatMatchStreams(_ on: Bool)
    /// YouTube Music songs the listener has played (Mix History), most played first, with play counts in
    /// `tags` as "plays:N". The AI DJ checks them against the genre and plays the ones that fit first.
    func libraryTracks() -> [TrackCandidate]

    // MARK: Continuation (the merged AI DJ keeps going when the queue ends)

    /// The local library as queueable items (never the Learn Lyra samples). Empty by default.
    func continuationLibrary() -> [QueueItem]
    /// Mix history plays that can be queued again (any order). Empty by default.
    func continuationHistory() -> [AIDJRecentPlay]
    /// The song on air right now, even when it was loaded by hand and is not in the queue. nil by default.
    func continuationCurrentItem() -> QueueItem?
    /// A song waits to play next that is not in the queue (one you loaded on a deck): the continuation adds nothing.
    func continuationLoadedSongWaiting() -> Bool
    /// Last-moment check for a continuation pick: the file still exists, the streaming ID is well formed.
    func continuationIsPlayable(_ item: QueueItem) -> Bool
    /// How many more songs the queue can take.
    func continuationQueueRoom() -> Int
}

public extension AIDJHost {
    func libraryTracks() -> [TrackCandidate] { [] }
    func continuationLibrary() -> [QueueItem] { [] }
    func continuationHistory() -> [AIDJRecentPlay] { [] }
    func continuationCurrentItem() -> QueueItem? { nil }
    func continuationLoadedSongWaiting() -> Bool { autopilot.nextItem != nil }
    func continuationIsPlayable(_ item: QueueItem) -> Bool { true }
    func continuationQueueRoom() -> Int { max(0, 2000 - queue.items.count) }
}

/// Settings persisted in settings.json (keys live in the Keychain, never here).
public struct AIDJSettings: Codable, Sendable, Equatable {
    public enum CoPilotTimeout: String, Codable, Sendable, CaseIterable {
        case playAIPick
        case playMyQueue
    }

    public var provider: AIProviderConfig
    public var lastRequest: AIDJSessionRequest
    /// Token cap per session (input + output). 0 = no cap.
    public var sessionTokenCap: Int
    public var coPilotTimeout: CoPilotTimeout
    public var keyLockDuringSets: Bool
    /// "What to play" in the merged AI DJ setup (My queue / Pick for me). Files without the key decode to My queue,
    /// which is what the old AUTO key did.
    public var source: AIDJSourceKind
    /// Which version of the AI DJ setup storage these settings are in (`AIDJSetupMigration`). A file written before the
    /// merge has none and decodes to 0; a current value is stamped by the migration and by `init`.
    public var setupVersion: Int

    public init(provider: AIProviderConfig = AIProviderConfig(), lastRequest: AIDJSessionRequest = AIDJSessionRequest(),
                sessionTokenCap: Int = 400_000, coPilotTimeout: CoPilotTimeout = .playAIPick,
                keyLockDuringSets: Bool = true, source: AIDJSourceKind = .yourQueue,
                setupVersion: Int = AIDJSetupMigration.currentVersion) {
        self.provider = provider
        self.lastRequest = lastRequest
        self.sessionTokenCap = max(0, sessionTokenCap)
        self.coPilotTimeout = coPilotTimeout
        self.keyLockDuringSets = keyLockDuringSets
        self.source = source
        self.setupVersion = setupVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(provider: (try? c.decodeIfPresent(AIProviderConfig.self, forKey: .provider)) ?? AIProviderConfig(),
                  lastRequest: (try? c.decodeIfPresent(AIDJSessionRequest.self, forKey: .lastRequest)) ?? AIDJSessionRequest(),
                  sessionTokenCap: (try? c.decodeIfPresent(Int.self, forKey: .sessionTokenCap)) ?? 400_000,
                  coPilotTimeout: (try? c.decodeIfPresent(CoPilotTimeout.self, forKey: .coPilotTimeout)) ?? .playAIPick,
                  keyLockDuringSets: (try? c.decodeIfPresent(Bool.self, forKey: .keyLockDuringSets)) ?? true,
                  source: ((try? c.decodeIfPresent(String.self, forKey: .source)) ?? nil).flatMap(AIDJSourceKind.init(rawValue:)) ?? .yourQueue,
                  setupVersion: (try? c.decodeIfPresent(Int.self, forKey: .setupVersion)) ?? 0)
    }
}

// MARK: - Token budget and wiring

/// Per-session token budget shared by the planner and the advisor. B5 creates one per session and shows it.
@MainActor
public final class AITokenBudget: ObservableObject {
    /// 0 = no cap.
    public let cap: Int
    @Published public private(set) var used = AIUsage()

    public init(cap: Int) { self.cap = max(0, cap) }

    /// False once the cap is reached (callers then fall back to ranker-only decisions).
    public var canSpend: Bool { cap == 0 || used.total < cap }

    public func record(_ usage: AIUsage) {
        used = AIUsage(inputTokens: used.inputTokens + max(0, usage.inputTokens),
                       outputTokens: used.outputTokens + max(0, usage.outputTokens))
    }
}

/// Everything an `AIDJSessionController` is built from. The app wires real implementations (B5); tests use fakes.
@MainActor
public struct AIDJDependencies {
    /// nil when no provider is configured (the set then runs on the ranker alone).
    public var provider: () -> (any AIProvider)?
    public var resolver: any SongResolving
    public var popularity: any PopularityProviding
    public var ranker: any CandidateRanking
    public var planner: any SetPlanning
    public var advisor: any AIDJTransitionAdvising
    public var log: any AIDJDecisionLogging
    public var profile: (AIDJGenre) -> GenreProfile

    public init(provider: @escaping () -> (any AIProvider)?, resolver: any SongResolving,
                popularity: any PopularityProviding, ranker: any CandidateRanking, planner: any SetPlanning,
                advisor: any AIDJTransitionAdvising, log: any AIDJDecisionLogging,
                profile: @escaping (AIDJGenre) -> GenreProfile) {
        self.provider = provider
        self.resolver = resolver
        self.popularity = popularity
        self.ranker = ranker
        self.planner = planner
        self.advisor = advisor
        self.log = log
        self.profile = profile
    }
}
