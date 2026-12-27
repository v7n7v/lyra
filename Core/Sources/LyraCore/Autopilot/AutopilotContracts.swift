import Foundation

// Phase B shared contract (orchestrator-owned, frozen for swarm round 2).
// The AutopilotController (LyraCore) drives the decks only through
// `AutopilotDeckHost` (implemented by the app's StudioViewModel) and reads
// track knowledge through `AutopilotAnalysisProviding` (implemented by
// LyraDSP's AnalysisService). This keeps the controller unit-testable with fakes.

/// Where a queued track comes from.
public enum QueueSource: Codable, Sendable, Hashable {
    case local(path: String)
    case youtube(videoID: String)
    /// Phase D: a track on another streaming service (Apple Music, Spotify, …). YouTube keeps its own
    /// case so queues saved by earlier versions decode unchanged; never use `.stream(.youtubeMusic, …)`.
    case stream(service: StreamingService, trackID: String)

    /// Stable identity used as the CueStore / analysis key (local: file path, YouTube: video ID,
    /// other services: prefixed ID such as "sp:…"). Matches `TrackMetadata.id`.
    public var trackID: String {
        switch self {
        case .local(let path): return path
        case .youtube(let videoID): return videoID
        case .stream(let service, let id): return service.keyPrefix + id
        }
    }

    public var isLocal: Bool {
        if case .local = self { return true }
        return false
    }

    /// The streaming service, or nil for a local file.
    public var service: StreamingService? {
        switch self {
        case .local: return nil
        case .youtube: return .youtubeMusic
        case .stream(let service, _): return service
        }
    }

    /// The service's own track ID (without key prefix), or nil for a local file.
    public var serviceTrackID: String? {
        switch self {
        case .local: return nil
        case .youtube(let videoID): return videoID
        case .stream(_, let id): return id
        }
    }

    /// Builds the canonical source for a service track (YouTube maps to `.youtube`).
    public static func streaming(_ service: StreamingService, trackID: String) -> QueueSource {
        service == .youtubeMusic ? .youtube(videoID: trackID) : .stream(service: service, trackID: trackID)
    }
}

/// One entry in the set list.
public struct QueueItem: Codable, Sendable, Identifiable, Hashable {
    public var id: UUID
    public var source: QueueSource
    public var title: String
    public var artist: String
    public var durationSeconds: Double?
    public var artworkURL: String?
    /// Pinned items keep their position when Smart Order runs.
    public var pinned: Bool

    public init(id: UUID = UUID(), source: QueueSource, title: String, artist: String,
                durationSeconds: Double? = nil, artworkURL: String? = nil, pinned: Bool = false) {
        self.id = id
        self.source = source
        self.title = title
        self.artist = artist
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL
        self.pinned = pinned
    }

    public var trackID: String { source.trackID }
}

/// How the Autopilot handles tempo in a beat-matched transition (M7, djay's tempo modes).
public enum AutopilotTempoMode: String, Codable, Sendable, CaseIterable {
    /// Never change a track's tempo: only pairs already within a hair of each other are beat-matched;
    /// everything else gets a non-synced transition (crossfade / echo out / cut).
    case holdNative
    /// Match the incoming to the outgoing and stay at the matched tempo.
    case sync
    /// Match, then glide the new track back to its own tempo after the transition (the behaviour before M7).
    case syncThenGlide
}

/// User-facing autopilot options (persisted by the app).
public struct AutopilotSettings: Codable, Sendable, Equatable {
    public var style: TransitionStyle
    public var arc: EnergyArc
    /// Preferred blend length in beats (16 or 32); the selector may shorten it.
    public var preferredLengthBeats: Double
    /// Reorder the remaining queue with Smart Order when autopilot starts.
    public var smartOrderOnStart: Bool
    /// Maximum tempo sync for local decks without key lock (0.03 = ±3 %).
    public var localSyncRange: Double
    /// Seconds before the planned mix point at which the next track is loaded on the idle deck.
    public var prerollSeconds: Double
    /// Loudness target for automatic trim (LUFS).
    public var targetLUFS: Double
    /// Never-dry queue (M5): when the queue runs out, keep playing from history and the library.
    public var continueWhenQueueEnds: Bool
    /// Silence trim (M6): skip silent track starts/ends when choosing mix points, and mix out of dead air.
    public var skipSilence: Bool
    /// Tempo handling in transitions (M7). Default: the pre-M7 behaviour.
    public var tempoMode: AutopilotTempoMode

    public init(style: TransitionStyle = .smart, arc: EnergyArc = .steady, preferredLengthBeats: Double = 32,
                smartOrderOnStart: Bool = false, localSyncRange: Double = 0.03, prerollSeconds: Double = 45,
                targetLUFS: Double = -10, continueWhenQueueEnds: Bool = true, skipSilence: Bool = true,
                tempoMode: AutopilotTempoMode = .syncThenGlide) {
        self.style = style
        self.arc = arc
        self.preferredLengthBeats = preferredLengthBeats
        self.smartOrderOnStart = smartOrderOnStart
        self.localSyncRange = localSyncRange
        self.prerollSeconds = prerollSeconds
        self.targetLUFS = targetLUFS
        self.continueWhenQueueEnds = continueWhenQueueEnds
        self.skipSilence = skipSilence
        self.tempoMode = tempoMode
    }

    private enum CodingKeys: String, CodingKey {
        case style, arc, preferredLengthBeats, smartOrderOnStart, localSyncRange, prerollSeconds, targetLUFS
        case continueWhenQueueEnds, skipSilence, tempoMode
    }

    /// Field by field, so files from older versions (missing keys) or with an unknown style keep everything else.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AutopilotSettings()
        let styleName = (try? c.decodeIfPresent(String.self, forKey: .style)) ?? nil
        let arcName = (try? c.decodeIfPresent(String.self, forKey: .arc)) ?? nil
        self.init(
            style: styleName.flatMap(TransitionStyle.init(rawValue:)) ?? d.style,
            arc: arcName.flatMap(EnergyArc.init(rawValue:)) ?? d.arc,
            preferredLengthBeats: ((try? c.decodeIfPresent(Double.self, forKey: .preferredLengthBeats)) ?? nil) ?? d.preferredLengthBeats,
            smartOrderOnStart: ((try? c.decodeIfPresent(Bool.self, forKey: .smartOrderOnStart)) ?? nil) ?? d.smartOrderOnStart,
            localSyncRange: ((try? c.decodeIfPresent(Double.self, forKey: .localSyncRange)) ?? nil) ?? d.localSyncRange,
            prerollSeconds: ((try? c.decodeIfPresent(Double.self, forKey: .prerollSeconds)) ?? nil) ?? d.prerollSeconds,
            targetLUFS: ((try? c.decodeIfPresent(Double.self, forKey: .targetLUFS)) ?? nil) ?? d.targetLUFS,
            continueWhenQueueEnds: ((try? c.decodeIfPresent(Bool.self, forKey: .continueWhenQueueEnds)) ?? nil) ?? d.continueWhenQueueEnds,
            skipSilence: ((try? c.decodeIfPresent(Bool.self, forKey: .skipSilence)) ?? nil) ?? d.skipSilence,
            tempoMode: ((try? c.decodeIfPresent(String.self, forKey: .tempoMode)) ?? nil).flatMap(AutopilotTempoMode.init(rawValue:)) ?? d.tempoMode
        )
    }
}

/// What the autopilot is doing right now (drives the UI).
public enum AutopilotPhase: Sendable, Equatable {
    case off
    /// On, but nothing is playing and the queue is empty.
    case waitingForTracks
    /// A track is playing; the next transition is `secondsToMix` away (nil = not planned yet).
    case playing(secondsToMix: Double?)
    /// The next track is loading / pre-rolling on the idle deck.
    case preparing(nextTitle: String)
    /// A recipe is armed and will start in `secondsToStart`.
    case armed(secondsToStart: Double)
    /// A transition is running.
    case transitioning(beat: Double, lengthBeats: Double)
    /// Something went wrong; the controller is falling back (R10). Human-readable reason.
    case recovering(reason: String)
}

/// Snapshot of the engine's transition scheduler, as seen by the controller.
public struct AutopilotTransitionSnapshot: Sendable, Equatable {
    public var isActive: Bool
    public var beat: Double
    public var finished: Bool
    /// Rates the scheduler wants applied to tap (YouTube) decks; the host forwards them.
    public var requestedOutgoingRate: Double?
    public var requestedIncomingRate: Double?

    public init(isActive: Bool = false, beat: Double = 0, finished: Bool = false,
                requestedOutgoingRate: Double? = nil, requestedIncomingRate: Double? = nil) {
        self.isActive = isActive
        self.beat = beat
        self.finished = finished
        self.requestedOutgoingRate = requestedOutgoingRate
        self.requestedIncomingRate = requestedIncomingRate
    }
}

/// Live tempo/phase of a streaming (YouTube) deck, expressed on the engine clock.
public struct AutopilotLiveBeat: Sendable, Equatable {
    public var bpm: Double
    public var confidence: Double
    /// Engine frame at which a beat occurred (any recent beat).
    public var beatEngineFrame: UInt64
    /// Track time (seconds) of the deck at `beatEngineFrame`.
    public var trackSecondsAtBeat: Double

    public init(bpm: Double, confidence: Double, beatEngineFrame: UInt64, trackSecondsAtBeat: Double) {
        self.bpm = bpm
        self.confidence = confidence
        self.beatEngineFrame = beatEngineFrame
        self.trackSecondsAtBeat = trackSecondsAtBeat
    }
}

/// The two decks plus the audio engine, as the autopilot sees them.
@MainActor
public protocol AutopilotDeckHost: AnyObject {
    func isLoaded(_ deck: DeckID) -> Bool
    func isPlaying(_ deck: DeckID) -> Bool
    func isLocal(_ deck: DeckID) -> Bool
    /// The queue item currently loaded on `deck`, if it came from the queue (or an equivalent item).
    func loadedItem(_ deck: DeckID) -> QueueItem?
    /// Track time and duration in seconds (track time = position at 1.0× in the source).
    func position(_ deck: DeckID) -> (current: Double, duration: Double)
    func playbackRate(_ deck: DeckID) -> Double
    /// Loads `item` on `deck`, positioned at `startAt` seconds, paused unless `autoPlay`.
    /// Returns false if the item could not be loaded.
    func load(_ item: QueueItem, on deck: DeckID, startAt seconds: Double, autoPlay: Bool) async -> Bool
    func setPlaying(_ deck: DeckID, _ playing: Bool)
    func seek(_ deck: DeckID, to seconds: Double)
    func setRate(_ deck: DeckID, _ rate: Double)
    /// Sets a deck's trim (dB), e.g. for loudness matching.
    func setTrim(_ deck: DeckID, dB: Float)
    /// Normalizes both decks for a transition (outgoing at unity, incoming muted with
    /// neutral EQ/filter/FX), sets the crossfader fully to the outgoing side and the
    /// crossfader curve to `.sharpCut` (plan decisions 2 and 5).
    func prepareForTransition(outgoing: DeckID)
    /// Restores the user's crossfader curve after a transition.
    func restoreAfterTransition()
    /// Current engine frame (audio clock) and sample rate.
    var engineFrame: UInt64 { get }
    var sampleRate: Double { get }
    /// Arms a recipe on the engine scheduler.
    func startTransition(_ recipe: TransitionRecipe, outgoing: DeckID, startFrame: UInt64, framesPerBeat: Double) -> Bool
    func cancelTransition()
    func transitionSnapshot() -> AutopilotTransitionSnapshot
    /// Adopts the scheduler's final parameter values into the app state (plan decision 6).
    func adoptTransitionFinalState()
    /// Live beat estimate for a streaming deck, or nil.
    func liveBeat(_ deck: DeckID) -> AutopilotLiveBeat?
    /// Re-cues the idle deck the controller loaded (the plan moved where the incoming song enters). Not a user
    /// action: the app may keep work it is doing on the deck (a silent pre-scan) and only move where it goes back to.
    /// Default: `seek`.
    func recue(_ deck: DeckID, to seconds: Double)
    /// True while the deck's live analysis is provisional (a silent pre-scan is still learning it at 2x): the
    /// controller then plans on the stored analysis and re-plans once when the provisional state ends. Default: false.
    func analysisIsProvisional(_ deck: DeckID) -> Bool
    /// Where the user put the song that waits on `deck` (track seconds): the next mix brings it in there, this once.
    /// nil when they left it alone. Default: nil.
    func chosenStart(_ deck: DeckID) -> Double?
    /// The user has hold of the song that waits on `deck` at this moment: it is not moved under their hand, and no mix is
    /// started into it. Default: false.
    func isBeingMoved(_ deck: DeckID) -> Bool
}

public extension AutopilotDeckHost {
    func recue(_ deck: DeckID, to seconds: Double) { seek(deck, to: seconds) }
    func analysisIsProvisional(_ deck: DeckID) -> Bool { false }
    func chosenStart(_ deck: DeckID) -> Double? { nil }
    func isBeingMoved(_ deck: DeckID) -> Bool { false }
}

/// Track knowledge for the autopilot.
@MainActor
public protocol AutopilotAnalysisProviding: AnyObject {
    /// Stored analysis if available and current (version matches), without computing.
    func cachedAnalysis(for item: QueueItem) -> TrackAnalysis?
    /// Full offline analysis for local items (decoding + analyzers off the main thread,
    /// then cached). Returns the cached value when current. YouTube items: returns the
    /// cached value or nil (they can only be analyzed while playing).
    func analyze(_ item: QueueItem) async -> TrackAnalysis?
    /// Best current analysis for an item playing (or pre-rolling) on a deck, merging
    /// cached data with the deck's live beat tracking. Stores improved results.
    func liveAnalysis(for item: QueueItem, on deck: DeckID) -> TrackAnalysis?
}
