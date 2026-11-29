import Foundation

// Overhaul FROZEN contracts: the crate (C8, crate plan K0) and the shared MixFit. Nobody edits this file
// during the waves. Implemented by: E2 (TrackIndex, MixFit, CrateStore, import analysis, streaming search),
// U5 (browse state, sources), U6 (song table rows, drag). See docs/plans/overhaul-ownership.md.

// MARK: - Track records (one searchable index over everything)

/// Where a row in the crate comes from (the Source column: LIB, HIS, YT, SP, AM).
public enum TrackOrigin: String, Codable, Sendable, CaseIterable {
    case library
    case history
    case youTubeMusic
    case spotify
    case appleMusic

    /// The Source column tag.
    public var tag: String {
        switch self {
        case .library: return "LIB"
        case .history: return "HIS"
        case .youTubeMusic: return "YT"
        case .spotify: return "SP"
        case .appleMusic: return "AM"
        }
    }

    /// The origin of a queue source when nothing more specific is known.
    public static func of(_ source: QueueSource) -> TrackOrigin {
        switch source.service {
        case nil: return .library
        case .youtubeMusic?: return .youTubeMusic
        case .spotify?: return .spotify
        case .appleMusic?: return .appleMusic
        }
    }
}

/// One song in the index. Text fields are untrusted (file tags, page data): the initializer caps them.
public struct TrackRecord: Identifiable, Sendable, Equatable, Hashable {
    public static let maxTextLength = 300

    /// `source.trackID` (the CueStore / analysis key).
    public var id: String { source.trackID }
    public var source: QueueSource
    public var origin: TrackOrigin
    public var title: String
    public var artist: String
    public var durationSeconds: Double?
    public var bpm: Double?
    public var key: MusicalKey?
    /// 0…1 (from loudness and bass energy).
    public var energy: Double?
    /// Genre words from tags, the genre gate and script. At most 12 of 60 characters.
    public var genreTags: [String]
    public var artworkURL: String?
    public var lastPlayedAt: Date?
    /// A full-resolution waveform is cached for this song (local analysis or a learned stream).
    public var hasWaveform: Bool

    public init(source: QueueSource, origin: TrackOrigin? = nil, title: String, artist: String,
                durationSeconds: Double? = nil, bpm: Double? = nil, key: MusicalKey? = nil, energy: Double? = nil,
                genreTags: [String] = [], artworkURL: String? = nil, lastPlayedAt: Date? = nil,
                hasWaveform: Bool = false) {
        self.source = source
        self.origin = origin ?? TrackOrigin.of(source)
        self.title = String(title.prefix(Self.maxTextLength))
        self.artist = String(artist.prefix(Self.maxTextLength))
        self.durationSeconds = durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.bpm = bpm.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.key = key
        self.energy = energy.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        self.genreTags = Array(genreTags.prefix(12)).map { String($0.prefix(60)) }
        self.artworkURL = artworkURL.map { String($0.prefix(2048)) }
        self.lastPlayedAt = lastPlayedAt
        self.hasWaveform = hasWaveform
    }

    /// A queue item for this song (fresh ID).
    public var queueItem: QueueItem {
        QueueItem(source: source, title: title, artist: artist, durationSeconds: durationSeconds, artworkURL: artworkURL)
    }
}

/// Filter chips (crate plan §3 Search).
public struct TrackFilters: Sendable, Equatable, Hashable {
    /// "Fits deck A/B": key and tempo fit against that deck's song.
    public var fitsDeck: DeckID?
    public var bpmRange: ClosedRange<Double>?
    /// A genre word (matched against `genreTags`, case-insensitive).
    public var genre: String?
    public var energyRange: ClosedRange<Double>?
    /// Empty = every origin.
    public var origins: Set<TrackOrigin>

    public init(fitsDeck: DeckID? = nil, bpmRange: ClosedRange<Double>? = nil, genre: String? = nil,
                energyRange: ClosedRange<Double>? = nil, origins: Set<TrackOrigin> = []) {
        self.fitsDeck = fitsDeck
        self.bpmRange = bpmRange
        self.genre = genre.map { String($0.prefix(60)) }
        self.energyRange = energyRange
        self.origins = origins
    }

    public var isEmpty: Bool { self == TrackFilters() }
}

/// Song table sort keys. `bestFit` is the default while a deck is playing.
public enum TrackSortKey: String, Sendable, CaseIterable {
    case bestFit, position, title, artist, bpm, key, time, energy, source
}

public struct TrackSort: Sendable, Equatable, Hashable {
    public var key: TrackSortKey
    public var ascending: Bool

    public init(key: TrackSortKey = .bestFit, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }
}

/// One search over the index. `text` is matched fuzzily against title and artist.
public struct TrackSearchQuery: Sendable, Equatable, Hashable {
    public static let maxTextLength = 200

    public var text: String
    public var filters: TrackFilters
    public var sort: TrackSort
    /// At most this many results (0 = no limit).
    public var limit: Int

    public init(text: String = "", filters: TrackFilters = TrackFilters(), sort: TrackSort = TrackSort(), limit: Int = 0) {
        self.text = String(text.prefix(Self.maxTextLength))
        self.filters = filters
        self.sort = sort
        self.limit = max(0, limit)
    }
}

public struct TrackSearchResult: Identifiable, Sendable, Equatable {
    public var id: String { record.id }
    public var record: TrackRecord
    /// 0…1, how well the text matched (1 with no text).
    public var matchScore: Double
    /// Fit against the reference deck, when one is playing.
    public var fit: MixFitResult?

    public init(record: TrackRecord, matchScore: Double, fit: MixFitResult? = nil) {
        self.record = record
        self.matchScore = matchScore
        self.fit = fit
    }
}

// MARK: - MixFit (shared by the crate and the AI DJ ranker)

/// What MixFit compares: tempo, key and energy of one song.
public struct MixFitTrack: Sendable, Equatable, Hashable {
    public var bpm: Double?
    public var key: MusicalKey?
    /// 0…1.
    public var energy: Double?

    public init(bpm: Double? = nil, key: MusicalKey? = nil, energy: Double? = nil) {
        self.bpm = bpm.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.key = key
        self.energy = energy.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
    }
}

/// The BPM light under the tempo: green within 2 %, amber within 3 %, grey beyond (crate plan §3).
public enum TempoFitLight: String, Sendable, CaseIterable {
    case green, amber, grey, unknown

    public static let greenWithin = 0.02
    public static let amberWithin = 0.03
}

/// The key LED: green fits, amber lifts the energy, grey clashes (`HarmonicBadge` match / boost / clash).
public enum KeyFitLight: String, Sendable, CaseIterable {
    case fits, lifts, clashes, unknown
}

/// How well a candidate mixes after the playing song.
public struct MixFitResult: Sendable, Equatable, Hashable {
    /// Signed tempo difference as a fraction of the playing tempo, after halving / doubling when that fits
    /// better (+0.016 = 1.6 % faster). nil when a tempo is missing.
    public var bpmDifference: Double?
    /// The difference was measured at half or double tempo ("÷2" in the table).
    public var usesHalving: Bool
    public var tempoLight: TempoFitLight
    public var keyLight: KeyFitLight
    /// Candidate energy minus the playing song's (-1…1), nil when unknown.
    public var energyDelta: Double?
    /// 0…1, the best-fit sort key (tempo distance, key fit and energy, the AI DJ ranker's terms).
    public var score: Double

    public init(bpmDifference: Double?, usesHalving: Bool, tempoLight: TempoFitLight, keyLight: KeyFitLight,
                energyDelta: Double?, score: Double) {
        self.bpmDifference = bpmDifference
        self.usesHalving = usesHalving
        self.tempoLight = tempoLight
        self.keyLight = keyLight
        self.energyDelta = energyDelta
        self.score = score.isFinite ? min(max(score, 0), 1) : 0
    }
}

// MARK: - Crates (playlists made in Lyra)

/// A reference to a song (never a copy of the audio).
public struct CrateTrackRef: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var source: QueueSource
    public var title: String
    public var artist: String
    public var durationSeconds: Double?
    public var artworkURL: String?

    public init(id: UUID = UUID(), source: QueueSource, title: String, artist: String,
                durationSeconds: Double? = nil, artworkURL: String? = nil) {
        self.id = id
        self.source = source
        self.title = String(title.prefix(TrackRecord.maxTextLength))
        self.artist = String(artist.prefix(TrackRecord.maxTextLength))
        self.durationSeconds = durationSeconds
        self.artworkURL = artworkURL.map { String($0.prefix(2048)) }
    }
}

/// A user playlist ("Ethiopian", "Warm-up", "Peak time").
public struct Crate: Codable, Sendable, Identifiable, Equatable, Hashable {
    public static let maxNameLength = 80
    public static let maxTracks = 5000

    public var id: UUID
    public var name: String
    public var tracks: [CrateTrackRef]
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, tracks: [CrateTrackRef] = [], createdAt: Date = Date()) {
        self.id = id
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = String((trimmed.isEmpty ? "Untitled crate" : trimmed).prefix(Self.maxNameLength))
        self.tracks = Array(tracks.prefix(Self.maxTracks))
        self.createdAt = createdAt
    }
}

/// The crates file (Application Support/Lyra/crates.json). Main actor; persistence is the implementer's.
@MainActor
public protocol CrateStoring: AnyObject {
    var crates: [Crate] { get }
    @discardableResult func create(name: String) -> Crate
    func rename(_ id: UUID, to name: String)
    func delete(_ id: UUID)
    /// Inserts refs at `index` (nil = end); skips songs already in the crate.
    func add(_ refs: [CrateTrackRef], to crate: UUID, at index: Int?)
    func remove(_ refIDs: Set<UUID>, from crate: UUID)
    func move(in crate: UUID, fromOffsets: IndexSet, toOffset: Int)
}

// MARK: - Analysis on import

public struct ImportAnalysisProgress: Sendable, Equatable {
    public var done: Int
    public var total: Int
    /// Title of the file being analysed (shown in the collapsed strip), capped to 120 characters.
    public var currentTitle: String?
    public var isPaused: Bool

    public init(done: Int = 0, total: Int = 0, currentTitle: String? = nil, isPaused: Bool = false) {
        self.done = max(0, done)
        self.total = max(self.done, total)
        self.currentTitle = currentTitle.map { String($0.prefix(120)) }
        self.isPaused = isPaused
    }

    public var isRunning: Bool { done < total }
    public static let idle = ImportAnalysisProgress()
}

/// Background BPM / key / energy / waveform analysis of added files (low priority, pauses while a deck loads).
@MainActor
public protocol LibraryImportAnalyzing: AnyObject {
    var progress: ImportAnalysisProgress { get }
    func enqueue(_ urls: [URL])
    func pause()
    func resume()
    func cancelAll()
}

// MARK: - Streaming results in the one search

/// Search on a streaming service, as crate rows (YouTube Music goes through the hidden resolver page).
/// Results are untrusted page data: implementations validate IDs and cap text.
public protocol StreamingSearchResolving: Sendable {
    var origin: TrackOrigin { get }
    func search(_ text: String, limit: Int) async throws -> [TrackRecord]
}

// MARK: - Shell, sources and table (U5 / U6)

/// The crate's three heights (crate plan §3). `browse` is the default when it opens.
public enum CrateBrowseState: String, Codable, Sendable, CaseIterable {
    /// One 40 pt line: search, Up next, the AI DJ countdown, counts.
    case collapsed
    /// The crate fills the deck area; the decks fold into one line; the waveforms stay on top.
    case browse
    /// Browse plus the lanes shrink to overviews (small screens).
    case full
}

/// The sources sidebar selection.
public enum CrateSource: Hashable, Sendable {
    case searchEverything
    case upNext
    case history
    case aiDJPicks
    case library
    case crate(UUID)
    /// A watched folder (absolute path).
    case folder(String)
    case streaming(StreamingService)
    /// The sound pads' pane: bank, search, import and the list of sounds to assign (no song table).
    case sounds
}

/// Song table columns, in display order.
public enum SongTableColumn: String, Sendable, CaseIterable {
    case position, track, waveform, bpm, key, time, energy, source
}

/// One row of the song table, ready to draw (formatted text, lights, flags). Built by
/// `SongTableRow.make(…)` (U6) from a search result; the table never formats on scroll.
public struct SongTableRow: Identifiable, Sendable, Equatable {
    public var id: String { result.id }
    public var result: TrackSearchResult
    public var position: Int
    /// "ON A" / "ON B" and the deck-coloured edge.
    public var loadedOn: DeckID?
    /// Already played tonight (dimmed).
    public var isPlayed: Bool
    public var bpmText: String
    /// "+1.6 %", "÷2", or "".
    public var bpmDeltaText: String
    public var keyText: String
    public var timeText: String
    /// 0…5 lit segments.
    public var energySegments: Int

    public init(result: TrackSearchResult, position: Int, loadedOn: DeckID?, isPlayed: Bool, bpmText: String,
                bpmDeltaText: String, keyText: String, timeText: String, energySegments: Int) {
        self.result = result
        self.position = position
        self.loadedOn = loadedOn
        self.isPlayed = isPlayed
        self.bpmText = bpmText
        self.bpmDeltaText = bpmDeltaText
        self.keyText = keyText
        self.timeText = timeText
        self.energySegments = min(max(energySegments, 0), 5)
    }

    public var sourceTag: String { result.record.origin.tag }
    public var tempoLight: TempoFitLight { result.fit?.tempoLight ?? .unknown }
    public var keyLight: KeyFitLight { result.fit?.keyLight ?? .unknown }
}

// MARK: - Drag and drop between the table, the lanes and Up next

/// Where a dragged crate song lands.
public enum CrateDropTarget: Sendable, Equatable {
    /// A waveform lane or folded deck line: load that deck.
    case deck(DeckID)
    /// Up next at `index` (nil = end).
    case upNext(index: Int?)
}

/// The drag payload for a crate song: carried as plain text ("lyra-track:" + base64 JSON) so it travels
/// through `NSItemProvider` like the existing URL/text drops. Untrusted when read back (any app can put text
/// on a drag): `init?(dragText:)` validates the prefix, size, IDs and caps text.
public struct CrateTrackDrag: Codable, Sendable, Equatable {
    public static let prefix = "lyra-track:"
    public static let maxEncodedLength = 16_384

    public var source: QueueSource
    public var title: String
    public var artist: String
    public var durationSeconds: Double?
    public var artworkURL: String?

    public init(source: QueueSource, title: String, artist: String, durationSeconds: Double? = nil, artworkURL: String? = nil) {
        self.source = source
        self.title = String(title.prefix(TrackRecord.maxTextLength))
        self.artist = String(artist.prefix(TrackRecord.maxTextLength))
        self.durationSeconds = durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.artworkURL = artworkURL.map { String($0.prefix(2048)) }
    }

    public init(record: TrackRecord) {
        self.init(source: record.source, title: record.title, artist: record.artist,
                  durationSeconds: record.durationSeconds, artworkURL: record.artworkURL)
    }

    /// The text put on the drag.
    public var dragText: String {
        let data = (try? JSONEncoder().encode(self)) ?? Data()
        return Self.prefix + data.base64EncodedString()
    }

    /// Reads `dragText`. Nil for anything else, an oversize payload, an empty or malformed ID.
    public init?(dragText: String) {
        guard dragText.count <= Self.maxEncodedLength, dragText.hasPrefix(Self.prefix),
              let data = Data(base64Encoded: String(dragText.dropFirst(Self.prefix.count))),
              let decoded = try? JSONDecoder().decode(CrateTrackDrag.self, from: data) else { return nil }
        switch decoded.source {
        case .local(let path):
            guard lyraIsAbsolutePath(path), !path.contains("\0"), path.count <= 4096 else { return nil }
        case .youtube(let videoID):
            guard videoID.count == 11, videoID.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
                  videoID.allSatisfy(\.isASCII) else { return nil }
        case .stream(let service, let trackID):
            guard service.isValidTrackID(trackID) else { return nil }
        }
        self.init(source: decoded.source, title: decoded.title, artist: decoded.artist,
                  durationSeconds: decoded.durationSeconds, artworkURL: decoded.artworkURL)
    }

    public var queueItem: QueueItem {
        QueueItem(source: source, title: title.isEmpty ? "Unknown Track" : title, artist: artist,
                  durationSeconds: durationSeconds, artworkURL: artworkURL)
    }
}
