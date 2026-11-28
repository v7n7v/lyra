import Foundation

// Overhaul ownership: U6 (wave 2). The filter chips under the search field (crate plan §3 Search) as pure logic:
// which chips show, what they say, and what a tap does to `TrackFilters`. The view (`CrateSearchBar`) only draws.
//
// Chips: "Fits deck A" (key and tempo fit against that deck's song), a BPM range (defaults to ±4 % of the playing
// deck), a genre, an energy band and the sources. Active chips show in the row; "+ Filter" adds the rest.

/// The energy chip's three bands over the 0…1 energy scale.
public enum CrateEnergyBand: String, Sendable, CaseIterable, Identifiable {
    case low, medium, high

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .low: return "Low energy"
        case .medium: return "Medium energy"
        case .high: return "High energy"
        }
    }

    public var range: ClosedRange<Double> {
        switch self {
        case .low: return 0...0.34
        case .medium: return 0.34...0.67
        case .high: return 0.67...1
        }
    }

    /// The band a stored range stands for (nil for a range made some other way).
    public init?(range: ClosedRange<Double>) {
        guard let band = Self.allCases.first(where: { abs($0.range.lowerBound - range.lowerBound) < 0.005
                                                       && abs($0.range.upperBound - range.upperBound) < 0.005 }) else { return nil }
        self = band
    }
}

/// One chip in the row.
public struct CrateChip: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case fitsDeck(DeckID)
        case tempo
        case genre
        case energy
        case origins
    }

    public var kind: Kind
    public var title: String
    /// The fit chip carries a green light.
    public var showsLight: Bool

    public var id: String {
        switch kind {
        case .fitsDeck: return "fits"
        case .tempo: return "tempo"
        case .genre: return "genre"
        case .energy: return "energy"
        case .origins: return "origins"
        }
    }

    public init(kind: Kind, title: String, showsLight: Bool = false) {
        self.kind = kind
        self.title = title
        self.showsLight = showsLight
    }
}

public enum CrateFilterChips {
    /// The BPM chip's default window (crate plan §3).
    public static let defaultTempoTolerance = 0.04

    // MARK: What the row shows

    /// The chips of the active filters, in a fixed order (fit, tempo, genre, energy, sources). Chips are removed by
    /// tapping them, so every active filter has one.
    public static func chips(for filters: TrackFilters) -> [CrateChip] {
        var chips: [CrateChip] = []
        if let deck = filters.fitsDeck {
            chips.append(CrateChip(kind: .fitsDeck(deck), title: "Fits deck \(deck.rawValue)", showsLight: true))
        }
        if let range = filters.bpmRange {
            chips.append(CrateChip(kind: .tempo, title: tempoTitle(range)))
        }
        if let genre = filters.genre?.trimmingCharacters(in: .whitespacesAndNewlines), !genre.isEmpty {
            chips.append(CrateChip(kind: .genre, title: String(genre.prefix(24))))
        }
        if let range = filters.energyRange {
            chips.append(CrateChip(kind: .energy, title: CrateEnergyBand(range: range)?.title ?? "Energy"))
        }
        if !filters.origins.isEmpty {
            chips.append(CrateChip(kind: .origins, title: originsTitle(filters.origins)))
        }
        return chips
    }

    /// "124–132 BPM".
    public static func tempoTitle(_ range: ClosedRange<Double>) -> String {
        let low = Int(range.lowerBound.rounded(.down)), high = Int(range.upperBound.rounded(.up))
        return low == high ? "\(low) BPM" : "\(low)–\(high) BPM"
    }

    /// "Library", "Library · YouTube Music", "3 sources".
    public static func originsTitle(_ origins: Set<TrackOrigin>) -> String {
        let ordered = TrackOrigin.allCases.filter { origins.contains($0) }
        if ordered.count > 2 { return "\(ordered.count) sources" }
        return ordered.map(originName).joined(separator: " · ")
    }

    public static func originName(_ origin: TrackOrigin) -> String {
        switch origin {
        case .library: return "Library"
        case .history: return "History"
        case .youTubeMusic: return "YouTube Music"
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        }
    }

    /// The count line at the right of the row.
    public static func resultCountText(_ count: Int, isSearching: Bool) -> String {
        if count == 0 { return isSearching ? "No results" : "No songs" }
        let number = grouped(count)
        if isSearching { return count == 1 ? "1 result" : "\(number) results" }
        return count == 1 ? "1 song" : "\(number) songs"
    }

    /// 12410 -> "12,410" (the same on every machine).
    static func grouped(_ value: Int) -> String {
        let digits = Array(String(abs(value)))
        var out = ""
        for (i, ch) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return value < 0 ? "-" + out : out
    }

    // MARK: What a tap does

    /// Fit chip: off when it is on for that deck, else on for that deck.
    public static func togglingFit(_ filters: TrackFilters, deck: DeckID) -> TrackFilters {
        var next = filters
        next.fitsDeck = filters.fitsDeck == deck ? nil : deck
        return next
    }

    /// The tempo chip: off when set, else ±4 % around `referenceBPM` (unchanged without a playing tempo).
    public static func togglingTempo(_ filters: TrackFilters, referenceBPM: Double?,
                                     tolerance: Double = defaultTempoTolerance) -> TrackFilters {
        var next = filters
        if filters.bpmRange != nil {
            next.bpmRange = nil
        } else if let window = TrackFilters.tempoWindow(around: referenceBPM, tolerance: tolerance) {
            next.bpmRange = window
        }
        return next
    }

    /// A genre chip: the same genre again clears it (case-insensitive).
    public static func togglingGenre(_ filters: TrackFilters, genre: String) -> TrackFilters {
        var next = filters
        let wanted = genre.trimmingCharacters(in: .whitespacesAndNewlines)
        if let current = filters.genre, current.caseInsensitiveCompare(wanted) == .orderedSame {
            next.genre = nil
        } else {
            next.genre = wanted.isEmpty ? nil : String(wanted.prefix(60))
        }
        return next
    }

    /// An energy band: the same band again clears it.
    public static func togglingEnergy(_ filters: TrackFilters, band: CrateEnergyBand) -> TrackFilters {
        var next = filters
        if let range = filters.energyRange, CrateEnergyBand(range: range) == band {
            next.energyRange = nil
        } else {
            next.energyRange = band.range
        }
        return next
    }

    public static func togglingOrigin(_ filters: TrackFilters, origin: TrackOrigin) -> TrackFilters {
        var next = filters
        if next.origins.contains(origin) { next.origins.remove(origin) } else { next.origins.insert(origin) }
        return next
    }

    /// Removes the filter a chip stands for.
    public static func removing(_ chip: CrateChip, from filters: TrackFilters) -> TrackFilters {
        var next = filters
        switch chip.kind {
        case .fitsDeck: next.fitsDeck = nil
        case .tempo: next.bpmRange = nil
        case .genre: next.genre = nil
        case .energy: next.energyRange = nil
        case .origins: next.origins = []
        }
        return next
    }

    /// The deck the "Fits deck" chip names when it is switched on from the menu: the playing deck, else the first
    /// deck with a song, else nil (the chip is not offered).
    public static func defaultFitDeck(playing: DeckID?, loaded: [DeckID]) -> DeckID? {
        playing ?? DeckID.allCases.first { loaded.contains($0) }
    }
}
