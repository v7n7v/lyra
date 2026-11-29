import Foundation

// U5: the rules around the one search field (crate plan §3 "Search"): the filter chips, when YouTube Music is asked as
// well, how its results are appended, the result line, which songs count as "played tonight". Pure functions; the
// view layer owns the timers and the model calls (`searchTracks`, `searchStreamingTracks`).

// MARK: - Filter chips

/// The energy chip's three bands over the 0…1 energy scale. One type for both search rows (the shell's header, U5, and
/// the song list's bar, U6), so the two never disagree on a band or its name.
public enum CrateEnergyBand: String, Sendable, CaseIterable, Identifiable {
    case low, medium, high

    public var id: String { rawValue }

    public var range: ClosedRange<Double> {
        switch self {
        case .low: return 0...0.34
        case .medium: return 0.34...0.67
        case .high: return 0.67...1
        }
    }

    public var label: String {
        switch self {
        case .low: return "Low energy"
        case .medium: return "Mid energy"
        case .high: return "High energy"
        }
    }

    /// The chip / menu title (same text as `label`).
    public var title: String { label }

    /// The band a filter range belongs to (nil for a range of another shape).
    public static func band(for range: ClosedRange<Double>) -> CrateEnergyBand? {
        allCases.first { abs($0.range.lowerBound - range.lowerBound) < 0.005 && abs($0.range.upperBound - range.upperBound) < 0.005 }
    }

    /// The band a stored range stands for (nil for a range made some other way).
    public init?(range: ClosedRange<Double>) {
        guard let band = Self.band(for: range) else { return nil }
        self = band
    }
}

/// One applied filter, shown as a pill the user can remove.
public struct CrateFilterChip: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable { case fitsDeck, bpm, genre, energy, source }

    public var id: String { kind.rawValue }
    public var kind: Kind
    public var label: String

    public init(kind: Kind, label: String) {
        self.kind = kind
        self.label = label
    }
}

public enum CrateFilterRules {
    /// The tempo window of the default BPM chip: ±4 % of the playing deck.
    public static let defaultBPMTolerance = 0.04

    public static func fitsLabel(_ deck: DeckID) -> String { "Fits deck \(deck.rawValue)" }

    /// "124–132 BPM" (rounded to whole BPM, the window widened to the outside so the playing tempo stays inside).
    public static func bpmLabel(_ range: ClosedRange<Double>) -> String {
        "\(Int(range.lowerBound.rounded(.down)))–\(Int(range.upperBound.rounded(.up))) BPM"
    }

    public static func energyLabel(_ range: ClosedRange<Double>) -> String {
        if let band = CrateEnergyBand.band(for: range) { return band.label }
        return String(format: "Energy %.1f–%.1f", range.lowerBound, range.upperBound)
    }

    public static func sourceLabel(_ origins: Set<TrackOrigin>) -> String {
        guard !origins.isEmpty else { return "Any source" }
        if origins.count == 1, let origin = origins.first { return sourceName(origin) }
        return "\(origins.count) sources"
    }

    public static func sourceName(_ origin: TrackOrigin) -> String {
        switch origin {
        case .library: return "Library"
        case .history: return "History"
        case .youTubeMusic: return "YouTube Music"
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        }
    }

    /// The chips for the filters in force, in display order.
    public static func chips(for filters: TrackFilters) -> [CrateFilterChip] {
        var chips: [CrateFilterChip] = []
        if let deck = filters.fitsDeck { chips.append(CrateFilterChip(kind: .fitsDeck, label: fitsLabel(deck))) }
        if let range = filters.bpmRange { chips.append(CrateFilterChip(kind: .bpm, label: bpmLabel(range))) }
        if let genre = filters.genre, !genre.isEmpty { chips.append(CrateFilterChip(kind: .genre, label: genre)) }
        if let range = filters.energyRange { chips.append(CrateFilterChip(kind: .energy, label: energyLabel(range))) }
        if !filters.origins.isEmpty { chips.append(CrateFilterChip(kind: .source, label: sourceLabel(filters.origins))) }
        return chips
    }

    /// The filters with one chip removed.
    public static func removing(_ kind: CrateFilterChip.Kind, from filters: TrackFilters) -> TrackFilters {
        var result = filters
        switch kind {
        case .fitsDeck: result.fitsDeck = nil
        case .bpm: result.bpmRange = nil
        case .genre: result.genre = nil
        case .energy: result.energyRange = nil
        case .source: result.origins = []
        }
        return result
    }

    /// The deck the "Fits deck" chip names when the user turns it on: the one playing now, else the one that is
    /// loaded and not the other's, else A.
    public static func fitsTarget(onAir: DeckID?, loaded: Set<DeckID>) -> DeckID {
        if let onAir { return onAir }
        if loaded.count == 1, let only = loaded.first { return only }
        return .a
    }

    /// The BPM chip's window around a tempo (nil without one).
    public static func bpmWindow(around bpm: Double?) -> ClosedRange<Double>? {
        TrackFilters.tempoWindow(around: bpm, tolerance: defaultBPMTolerance)
    }
}

// MARK: - The one search

public enum CrateSearchRules {
    /// Wait this long after the last key before the local search runs (the index answers in milliseconds; this only
    /// saves work while typing).
    public static let localDebounce: Duration = .milliseconds(90)
    /// Wait this long after the last key before YouTube Music is asked (a page round trip).
    public static let streamingDebounce: Duration = .milliseconds(450)
    /// Streaming results asked for.
    public static let streamingLimit = 12
    /// A streaming search needs at least this many characters.
    public static let streamingMinimumLength = 3
    /// The table shows at most this many rows (the song table is built for 10,000+).
    public static let maxRows = 20_000

    /// Whether YouTube Music is asked too. It is asked from "Search everything" with some text, and only when no
    /// filter the unanalysed streaming results cannot satisfy is on (tempo, energy, genre and "fits" need analysis),
    /// and the source chip, if any, includes YouTube Music.
    public static func asksStreaming(text: String, source: CrateSource, filters: TrackFilters) -> Bool {
        guard source == .searchEverything else { return false }
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count >= streamingMinimumLength else { return false }
        if filters.fitsDeck != nil || filters.bpmRange != nil || filters.energyRange != nil { return false }
        if let genre = filters.genre, !genre.isEmpty { return false }
        if !filters.origins.isEmpty, !filters.origins.contains(.youTubeMusic) { return false }
        return true
    }

    /// Local results first, streaming results appended (their YT tag shows in the Source column), without repeating a
    /// song the local search already has, capped to `maxRows`.
    public static func merged(local: [TrackSearchResult], streaming: [TrackSearchResult],
                              limit: Int = maxRows) -> [TrackSearchResult] {
        guard !streaming.isEmpty else { return Array(local.prefix(limit)) }
        var seen = Set(local.map(\.id))
        var result = local
        for item in streaming where seen.insert(item.id).inserted { result.append(item) }
        return Array(result.prefix(limit))
    }

    /// "38 results", "No results", with what YouTube Music is doing after it ("searching YouTube Music…",
    /// "YouTube Music results unavailable").
    public static func resultLine(count: Int, streaming: StreamingSearchStatus, asksStreaming: Bool) -> String {
        var line: String
        switch count {
        case 0: line = "No results"
        case 1: line = "1 result"
        default: line = "\(count) results"
        }
        guard asksStreaming else { return line }
        switch streaming {
        case .searching: line += " · searching YouTube Music…"
        case .unavailable: line += " · YouTube Music results unavailable"
        case .idle, .ready: break
        }
        return line
    }

    /// The sort the table uses: the user's choice once made; before that, best fit, except in sources that have
    /// an order of their own (a crate, History, Up next).
    public static func effectiveSort(_ sort: TrackSort, userChose: Bool, source: CrateSource) -> TrackSort {
        if userChose { return sort }
        return source.keepsOwnOrder ? TrackSort(key: .position, ascending: true) : TrackSort(key: .bestFit, ascending: true)
    }

    /// The query for a source: `text` and `filters` as typed, `sort` as the table shows it, capped to `maxRows`.
    public static func query(text: String, filters: TrackFilters, sort: TrackSort) -> TrackSearchQuery {
        TrackSearchQuery(text: text, filters: filters, sort: sort, limit: maxRows)
    }
}

// MARK: - Played tonight

public enum CratePlayedRules {
    /// A song played within this many hours counts as played "tonight" (dimmed in the table).
    public static let tonightHours = 8.0

    public static func isPlayedTonight(lastPlayedAt: Date?, now: Date = Date()) -> Bool {
        guard let lastPlayedAt else { return false }
        let age = now.timeIntervalSince(lastPlayedAt)
        return age >= -60 && age <= tonightHours * 3600
    }

    /// History is every song that was played, so dimming it would dim the whole list: the table dims only elsewhere.
    public static func dimsPlayed(in source: CrateSource) -> Bool {
        switch source {
        case .history, .upNext: return false
        case .searchEverything, .aiDJPicks, .library, .crate, .folder, .streaming, .sounds: return true
        }
    }
}

// MARK: - The collapsed strip

/// What the 40 pt strip says (crate plan §3 "Collapsed").
public enum CrateStripText {
    /// "412 songs · 6 queued".
    public static func counts(songs: Int, queued: Int) -> String {
        let songText = songs == 1 ? "1 song" : "\(songs) songs"
        return queued > 0 ? "\(songText) · \(queued) queued" : songText
    }

    /// The quiet analysis line: nil when nothing is being analysed.
    public static func importLine(_ progress: ImportAnalysisProgress) -> String? {
        guard progress.isRunning else { return nil }
        if progress.isPaused { return "Analysis paused while a deck loads · \(progress.done) of \(progress.total)" }
        if let title = progress.currentTitle, !title.isEmpty {
            return "Analysing \(progress.done + 1) of \(progress.total) · \(String(title.prefix(40)))"
        }
        return "Analysing \(progress.done + 1) of \(progress.total)"
    }

    /// The text the strip shows for the next song: "Blue Nile Tizita · 129.0 · 8B".
    public static func next(_ row: UpNextRow?) -> String? {
        guard let row else { return nil }
        let detail = row.detailText
        return detail.isEmpty ? row.title : "\(row.title) · \(detail)"
    }
}
