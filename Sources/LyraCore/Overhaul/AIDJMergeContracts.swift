import Foundation

// Overhaul FROZEN contracts: the merged AI DJ (plan §3, C1). Nobody edits this file during the waves.
// Implemented by: E1 (session sources, continuation, genre inference, setup projection + migration).
// Consumed by: U1 (mixer key, setup panel), U2 (header key), U5 (Up next AI DJ card), L1 (lessons).
// See docs/plans/overhaul-ownership.md.

/// What the AI DJ plays from ("What to play" in the setup).
public enum AIDJSourceKind: String, Codable, Sendable, CaseIterable {
    /// Mixes the songs you load and queue; adds nothing while the queue or a loaded song has something to play.
    case yourQueue
    /// Today's AI DJ set: it finds and picks songs for a genre, vibe, length, era and mode.
    case pickForMe
}

/// A session source with its request (`AIDJSessionController.start(source:)`).
public enum AIDJSource: Sendable, Equatable {
    case yourQueue
    case pickForMe(AIDJSessionRequest)

    public var kind: AIDJSourceKind {
        switch self {
        case .yourQueue: return .yourQueue
        case .pickForMe: return .pickForMe
        }
    }
}

/// "When the queue ends" (replaces "Keep playing"; owner decision 2026-11-28: keep going by default).
public enum AIDJQueueEndBehavior: String, Codable, Sendable, CaseIterable {
    /// Keep going with songs similar to what was playing (the session's continuation).
    case keepGoing
    /// Stop when the last song ends.
    case stop
}

/// "Mixing" in the setup: what used to be the mixer's Style, Bars, Glide and Steady keys.
public struct AIDJMixingSetup: Codable, Sendable, Equatable {
    public var style: TransitionStyle
    /// Preferred blend length in beats (8, 16, 32 or 64).
    public var blendBeats: Double
    public var tempoMode: AutopilotTempoMode
    public var arc: EnergyArc

    public init(style: TransitionStyle = .smart, blendBeats: Double = 32,
                tempoMode: AutopilotTempoMode = .syncThenGlide, arc: EnergyArc = .steady) {
        self.style = style
        self.blendBeats = blendBeats
        self.tempoMode = tempoMode
        self.arc = arc
    }
}

/// Everything the AI DJ setup panel edits. A projection of the stored settings (`StudioSettings.autopilot`
/// and `StudioSettings.aiDJ`): `AIDJSetup(settings:)` reads it and `applied(to:)` writes it back (E1, in
/// AIDJ/Merge/AIDJSetup+Settings.swift), so nothing already stored is lost.
public struct AIDJSetup: Codable, Sendable, Equatable {
    public var source: AIDJSourceKind
    /// The "Pick for me" request (genre, vibe, length, era, mode).
    public var request: AIDJSessionRequest
    public var mixing: AIDJMixingSetup
    public var whenQueueEnds: AIDJQueueEndBehavior

    public init(source: AIDJSourceKind = .yourQueue, request: AIDJSessionRequest = AIDJSessionRequest(),
                mixing: AIDJMixingSetup = AIDJMixingSetup(), whenQueueEnds: AIDJQueueEndBehavior = .keepGoing) {
        self.source = source
        self.request = request
        self.mixing = mixing
        self.whenQueueEnds = whenQueueEnds
    }
}

// MARK: - Continuation (replaces QueueRefill)

/// A song played recently, as the continuation sees it.
public struct AIDJRecentPlay: Sendable, Equatable {
    public var item: QueueItem
    public var analysis: TrackAnalysis?
    /// Free-form tags (file tags, service genres). Untrusted text: capped to 12 tags of 60 characters.
    public var tags: [String]
    public var playedAt: Date

    public init(item: QueueItem, analysis: TrackAnalysis? = nil, tags: [String] = [], playedAt: Date = Date()) {
        self.item = item
        self.analysis = analysis
        self.tags = Array(tags.prefix(12)).map { String($0.prefix(60)) }
        self.playedAt = playedAt
    }
}

/// Where a genre guess came from.
public enum AIDJGenreEvidence: String, Sendable, CaseIterable {
    /// The AI classified it (with the genre gate).
    case ai
    /// File or service tags.
    case tags
    /// Known artists of a genre profile.
    case artists
    /// The writing system of titles and artists (e.g. Ethiopic script).
    case script
    /// Nothing to go on.
    case none
}

/// The genre the continuation inferred from the last songs, said in the DJ notes ("one click changes it").
public struct AIDJGenreGuess: Sendable, Equatable {
    public var genre: AIDJGenre?
    /// 0…1.
    public var confidence: Double
    public var evidence: AIDJGenreEvidence

    public init(genre: AIDJGenre?, confidence: Double, evidence: AIDJGenreEvidence) {
        self.genre = genre
        self.confidence = confidence.isFinite ? min(max(confidence, 0), 1) : 0
        self.evidence = evidence
    }

    public static let unknown = AIDJGenreGuess(genre: nil, confidence: 0, evidence: .none)
}

/// Infers the genre of what was playing. With an AI key: the AI with the genre gate; without one: tags,
/// artists and script (E1).
public protocol AIDJGenreInferring: Sendable {
    func inferGenre(from recent: [AIDJRecentPlay]) async -> AIDJGenreGuess
}

/// What the continuation looks at when the queue runs dry.
public struct AIDJContinuationContext: Sendable {
    /// Newest last.
    public var recent: [AIDJRecentPlay]
    /// Every queue item in set order, played and unplayed.
    public var queueItems: [QueueItem]
    public var playedIDs: [UUID]
    /// The local library, as queueable items (never the Learn Lyra samples).
    public var library: [QueueItem]
    /// Mix history plays (newest first or any order).
    public var history: [AIDJRecentPlay]
    public var mixing: AIDJMixingSetup
    /// A genre the user chose in the notes ("one click changes it"); overrides inference.
    public var genreOverride: AIDJGenre?
    public var now: Date

    public init(recent: [AIDJRecentPlay], queueItems: [QueueItem], playedIDs: [UUID], library: [QueueItem] = [],
                history: [AIDJRecentPlay] = [], mixing: AIDJMixingSetup = AIDJMixingSetup(),
                genreOverride: AIDJGenre? = nil, now: Date = Date()) {
        self.recent = recent
        self.queueItems = queueItems
        self.playedIDs = playedIDs
        self.library = library
        self.history = history
        self.mixing = mixing
        self.genreOverride = genreOverride
        self.now = now
    }
}

/// The songs the continuation adds, with the genre it used and one DJ note.
public struct AIDJContinuationResult: Sendable, Equatable {
    public var items: [QueueItem]
    public var genre: AIDJGenreGuess
    /// One short line for the DJ notes ("Keeping it Ethiopian: added 3 songs"). Never contains model output verbatim.
    public var note: String

    public init(items: [QueueItem], genre: AIDJGenreGuess, note: String) {
        self.items = items
        self.genre = genre
        self.note = String(note.prefix(200))
    }

    public static let none = AIDJContinuationResult(items: [], genre: .unknown, note: "")
}

/// Picks the next songs when the queue runs dry (the same pool, ranker and gate as a set). E1.
@MainActor
public protocol AIDJContinuationProviding: AnyObject {
    func continuation(for context: AIDJContinuationContext, limit: Int) async -> AIDJContinuationResult
}

// MARK: - The AI DJ key (mixer and header show the same session)

/// What the AI DJ key shows: its LED and one status line ("Ethiopian · mix in 1:25 · echo out").
public struct AIDJKeyStatus: Sendable, Equatable {
    public enum LED: String, Sendable {
        case off
        /// On, and (with a key) the provider answers.
        case green
        /// On, working without the AI (no key or the provider is not answering), or warming up.
        case amber
        /// Failed.
        case red
    }

    public var isOn: Bool
    public var led: LED
    /// "AI DJ".
    public var title: String
    /// One line, at most 80 characters.
    public var detail: String

    public init(isOn: Bool, led: LED, title: String = "AI DJ", detail: String) {
        self.isOn = isOn
        self.led = led
        self.title = String(title.prefix(40))
        self.detail = String(detail.prefix(80))
    }

    public static let off = AIDJKeyStatus(isOn: false, led: .off, detail: "")
}
