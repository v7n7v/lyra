import Foundation

/// Identifies one of the two DJ decks.
public enum DeckID: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case a = "A"
    case b = "B"

    public var id: String { rawValue }
    public var displayName: String { "DECK \(rawValue)" }
    public var agentBundleID: String {
        switch self {
        case .a: return "com.glassdeck.agent.a"
        case .b: return "com.glassdeck.agent.b"
        }
    }
    /// IPC socket inside the per-user private temporary directory
    /// (`/var/folders/…/T/`, mode 0700), never the world-writable `/tmp`.
    public var socketPath: String {
        IPCSecurity.socketDirectory.appendingPathComponent("deck-\(rawValue.lowercased()).sock").path
    }
}

/// Source currently loaded into a deck.
public enum DeckSource: Codable, Sendable, Equatable {
    case empty
    case youtubeMusic(videoID: String, url: String)
    case localFile(path: String)
    /// Phase D: a track on another streaming service. YouTube keeps `.youtubeMusic`.
    case stream(service: StreamingService, trackID: String, url: String)

    /// The streaming service, or nil for empty / local.
    public var streamingService: StreamingService? {
        switch self {
        case .youtubeMusic: return .youtubeMusic
        case .stream(let service, _, _): return service
        case .empty, .localFile: return nil
        }
    }
}

/// Metadata describing the loaded track on a deck.
public struct TrackMetadata: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var artist: String
    public var album: String?
    public var artworkURL: String?
    public var duration: Double
    public var source: DeckSource
    public var detectedBPM: Double?

    public init(
        id: String,
        title: String,
        artist: String,
        album: String? = nil,
        artworkURL: String? = nil,
        duration: Double = 0,
        source: DeckSource = .empty,
        detectedBPM: Double? = nil
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.artworkURL = artworkURL
        self.duration = duration
        self.source = source
        self.detectedBPM = detectedBPM
    }
}

/// Persistent hot cue marker for a track (0..3).
public struct HotCue: Codable, Sendable, Equatable, Identifiable {
    public var slot: Int
    public var positionSeconds: Double
    public var label: String
    public var colorHex: String

    public var id: Int { slot }

    public init(slot: Int, positionSeconds: Double, label: String = "", colorHex: String = "#38BDF8") {
        self.slot = slot
        self.positionSeconds = positionSeconds
        self.label = label.isEmpty ? "CUE \(slot + 1)" : label
        self.colorHex = colorHex
    }
}

/// Stored per-track DJ memory (hot cues, BPM override, gain trim, learned waveform,
/// and the autopilot's track analysis).
/// A track's user-set mix points (M7 "song range"), in seconds on the 1.0× track timeline.
/// `mixInSeconds`: where the track should enter when mixed in (its audible entry).
/// `mixOutSeconds`: where the mix out of this track should start (the transition's beat 0 on the outgoing).
public struct SongRange: Codable, Sendable, Equatable {
    public var mixInSeconds: Double?
    public var mixOutSeconds: Double?

    public init(mixInSeconds: Double? = nil, mixOutSeconds: Double? = nil) {
        self.mixInSeconds = mixInSeconds
        self.mixOutSeconds = mixOutSeconds
    }

    public var isEmpty: Bool { mixInSeconds == nil && mixOutSeconds == nil }
}

public struct TrackMemory: Codable, Sendable, Equatable {
    public var trackID: String
    public var title: String
    public var artist: String
    public var hotCues: [Int: HotCue]
    public var savedBPM: Double?
    /// True when `savedBPM` came from the user (tap / manual entry). Older
    /// entries (nil) may hold an auto-copied estimate and are not authoritative.
    public var bpmIsUserSet: Bool?
    public var trimDB: Float
    public var lastPlayed: Date
    public var learnedWaveform: [WaveformSlice]?
    /// Autopilot analysis (beat grid, phrases, key, energy, loudness). `nil` for
    /// tracks never analyzed and for memory files written before analysis existed.
    public var analysis: TrackAnalysis?
    /// User tempo correction for half/double-time detections (M1): 0.5, 1 or 2. `nil` (older files) = 1.
    /// Stored analysis stays raw; readers apply the multiplier.
    public var tempoMultiplier: Double?
    /// User mix points (M7). `nil` = none.
    public var songRange: SongRange?
    /// Exact tempo the user set with BPM nudge / whole-number (M7). Unlike a tapped tempo (`savedBPM`),
    /// it replaces the analysed grid's tempo for the Autopilot. `nil` = use the analysis.
    public var bpmOverride: Double?

    public init(
        trackID: String,
        title: String = "",
        artist: String = "",
        hotCues: [Int: HotCue] = [:],
        savedBPM: Double? = nil,
        bpmIsUserSet: Bool? = nil,
        trimDB: Float = 0,
        lastPlayed: Date = Date(),
        learnedWaveform: [WaveformSlice]? = nil,
        analysis: TrackAnalysis? = nil,
        tempoMultiplier: Double? = nil,
        songRange: SongRange? = nil,
        bpmOverride: Double? = nil
    ) {
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.hotCues = hotCues
        self.savedBPM = savedBPM
        self.bpmIsUserSet = bpmIsUserSet
        self.trimDB = trimDB
        self.lastPlayed = lastPlayed
        self.learnedWaveform = learnedWaveform
        self.analysis = analysis
        self.tempoMultiplier = tempoMultiplier
        self.songRange = songRange
        self.bpmOverride = bpmOverride
    }
}

extension TrackMemory {
    /// Overhaul FROZEN (scaffold): true when a waveform has been learned for this track (a stream played here).
    /// E2's crate index reads it for `TrackRecord.hasWaveform`; E3 keeps it true for learned tracks when learned
    /// waveforms move to the full-resolution format (old 360-slice entries included).
    public var hasLearnedWaveform: Bool { learnedWaveform?.isEmpty == false }
}

/// Crossfader response curve.
public enum CrossfaderCurve: String, Codable, CaseIterable, Sendable {
    case smoothBlend = "Blend"
    case constantPower = "Power"
    case sharpCut = "Cut"
}

/// FX category groupings for the 20 studio effects.
public enum DeckFXCategory: String, CaseIterable, Sendable {
    case timeSpace = "Time & Space"
    case rhythmic = "Rhythmic"
    case modulation = "Modulation"
    case clubPower = "Club Power"
}

/// 20 studio DJ FX modes per deck.
public enum DeckFXMode: String, Codable, CaseIterable, Sendable, Identifiable {
    // Time & Space
    case echoOut = "Echo Out"
    case tapeDelay = "Tape Delay"
    case dubDelay = "Dub Delay"
    case reverb = "Space Verb"
    case darkHall = "Dark Hall"
    // Rhythmic
    case gate = "Beat Gate"
    case beatRepeat = "Beat Repeat"
    case autoPan = "Auto-Pan"
    case tremolo = "Tremolo"
    case spiral = "Spiral"
    // Modulation
    case flanger = "Jet Flanger"
    case phaser = "Phaser"
    case chorus = "Lush Chorus"
    case vinylWarmth = "Vinyl Warmth"
    case radioFilter = "Radio Lo-Fi"
    // Club Power
    case bitCrush = "Bit Crusher"
    case overdrive = "Tube Drive"
    case subBoost = "Sub Punch"
    case noiseSweep = "White Riser"
    case hpWash = "Wash Out"

    public var id: String { rawValue }

    public var category: DeckFXCategory {
        switch self {
        case .echoOut, .tapeDelay, .dubDelay, .reverb, .darkHall:
            return .timeSpace
        case .gate, .beatRepeat, .autoPan, .tremolo, .spiral:
            return .rhythmic
        case .flanger, .phaser, .chorus, .vinylWarmth, .radioFilter:
            return .modulation
        case .bitCrush, .overdrive, .subBoost, .noiseSweep, .hpWash:
            return .clubPower
        }
    }

    public var shortName: String {
        switch self {
        case .echoOut: return "Echo"
        case .tapeDelay: return "Tape"
        case .dubDelay: return "Dub"
        case .reverb: return "Verb"
        case .darkHall: return "Hall"
        case .gate: return "Gate"
        case .beatRepeat: return "Repeat"
        case .autoPan: return "Pan"
        case .tremolo: return "Trem"
        case .spiral: return "Spiral"
        case .flanger: return "Flange"
        case .phaser: return "Phase"
        case .chorus: return "Chorus"
        case .vinylWarmth: return "Vinyl"
        case .radioFilter: return "Radio"
        case .bitCrush: return "Crush"
        case .overdrive: return "Drive"
        case .subBoost: return "Sub"
        case .noiseSweep: return "Riser"
        case .hpWash: return "Wash"
        }
    }

    public var symbolName: String {
        switch self {
        case .echoOut: return "waveform.path"
        case .tapeDelay: return "recordingtape"
        case .dubDelay: return "dot.radiowaves.left.and.right"
        case .reverb: return "sparkles"
        case .darkHall: return "moon.stars"
        case .gate: return "square.grid.3x1.below.line.grid.1x2"
        case .beatRepeat: return "repeat"
        case .autoPan: return "arrow.left.and.right"
        case .tremolo: return "waveform.badge.magnifyingglass"
        case .spiral: return "hurricane"
        case .flanger: return "airplane"
        case .phaser: return "circle.hexagongrid"
        case .chorus: return "music.note.list"
        case .vinylWarmth: return "opticaldisc"
        case .radioFilter: return "radio"
        case .bitCrush: return "square.grid.2x2"
        case .overdrive: return "flame"
        case .subBoost: return "speaker.wave.3"
        case .noiseSweep: return "wind"
        case .hpWash: return "drop"
        }
    }

    public static let defaultFavoriteSlots: [DeckFXMode] = [.echoOut, .flanger, .beatRepeat, .hpWash]
}

/// Single RGB frequency-colored waveform slice (0...1 normalized).
public struct WaveformSlice: Codable, Sendable, Equatable {
    public var low: Float
    public var mid: Float
    public var high: Float
    public var peak: Float

    public init(low: Float = 0, mid: Float = 0, high: Float = 0, peak: Float = 0) {
        self.low = low
        self.mid = mid
        self.high = high
        self.peak = peak
    }
}

/// Real-time audio telemetry snapshot published from DSP engine to UI.
public struct DeckMeterSnapshot: Sendable, Equatable {
    public var peakLeft: Float
    public var peakRight: Float
    public var rmsLeft: Float
    public var rmsRight: Float
    public var lowEnergy: Float
    public var midEnergy: Float
    public var highEnergy: Float
    public var estimatedBPM: Double
    public var isTapActive: Bool

    public init(
        peakLeft: Float = 0,
        peakRight: Float = 0,
        rmsLeft: Float = 0,
        rmsRight: Float = 0,
        lowEnergy: Float = 0,
        midEnergy: Float = 0,
        highEnergy: Float = 0,
        estimatedBPM: Double = 0,
        isTapActive: Bool = false
    ) {
        self.peakLeft = peakLeft
        self.peakRight = peakRight
        self.rmsLeft = rmsLeft
        self.rmsRight = rmsRight
        self.lowEnergy = lowEnergy
        self.midEnergy = midEnergy
        self.highEnergy = highEnergy
        self.estimatedBPM = estimatedBPM
        self.isTapActive = isTapActive
    }
}

/// Command sent from LyraApp -> LyraAgent over IPC.
public enum AgentCommand: Codable, Sendable, Equatable {
    case loadYouTube(videoID: String, url: String, autoPlay: Bool, startSeconds: Double)
    /// Phase D: load a track of any service. The helper navigates to that service first when its page
    /// is on another one. `trackID` is the service's own ID (no key prefix), validated by the sender.
    case loadTrack(service: StreamingService, trackID: String, autoPlay: Bool, startSeconds: Double)
    /// Phase D: session state copied from the Library: cookies limited to `service.sessionDomains`,
    /// and web storage for `service.playerOrigins` only (`storage[origin][key] = value`).
    case syncSession(service: StreamingService, cookies: [SerializableCookie], storage: [String: [String: String]])
    /// Phase D: show the helper's window on the service's sign-in page (fallback when a session can't be synced).
    case signIn(service: StreamingService)
    case play
    case pause
    case togglePlayPause
    case seek(seconds: Double)
    case setPlaybackRate(Double)
    /// Key lock (AI DJ, B6): `true` pins the media element's `preservesPitch` so a tempo change keeps the key,
    /// `false` lets the pitch follow the rate (varispeed). Until the first one arrives the helper leaves the
    /// element at WebKit's default (pitch preserved). The helper re-asserts it on load and on every rate change.
    case setKeyLock(Bool)
    case setVolume(Double)
    case syncCookies([SerializableCookie])
    case pulseAudioHandshake(durationMs: Int)
    case requestState
    case showWindow(Bool)
    case shutdown
}

/// Event sent from LyraAgent -> LyraApp over IPC.
public enum AgentEvent: Codable, Sendable, Equatable {
    case ready(deck: DeckID, pid: Int32)
    case playbackState(
        deck: DeckID,
        isPlaying: Bool,
        currentTime: Double,
        duration: Double,
        playbackRate: Double,
        title: String,
        artist: String,
        artworkURL: String?,
        /// The playing track's ID on `service` (YouTube: the video ID).
        videoID: String?,
        /// Phase D: the service whose page reported this (nil from older helpers).
        service: StreamingService?
    )
    case audioProcessesChanged(deck: DeckID, pids: [Int32])
    case error(deck: DeckID, message: String)
}

/// Portable representation of an HTTPCookie for sharing YT Music auth between Library and Deck Agents.
public struct SerializableCookie: Codable, Sendable, Equatable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var expiresDate: Date?
    public var isSecure: Bool
    public var isHTTPOnly: Bool

    public init(
        name: String,
        value: String,
        domain: String,
        path: String,
        expiresDate: Date? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = false
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresDate = expiresDate
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
    }
}

/// History entry recorded when a track plays on a deck.
public struct MixHistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var deck: DeckID
    public var track: TrackMetadata
    public var playedAt: Date

    public init(id: UUID = UUID(), deck: DeckID, track: TrackMetadata, playedAt: Date = Date()) {
        self.id = id
        self.deck = deck
        self.track = track
        self.playedAt = playedAt
    }
}
