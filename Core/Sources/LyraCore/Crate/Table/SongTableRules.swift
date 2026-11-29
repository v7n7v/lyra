import Foundation

// Overhaul ownership: U6 (wave 2). The song table's decisions as pure functions (crate plan §4 Interaction), so
// the AppKit side only draws and forwards: which deck a double-click loads, what a key does, how a column header
// sorts, what the right-click menu offers, and where "show in Finder" / "open on the service" lead.

// MARK: - Which deck a double-click loads

public enum SongTableDeckChoice {
    /// The deck a double-click (or Return on a row) loads: the deck that is not playing, never the live one.
    /// - One deck playing: the other.
    /// - Both playing (mid-transition): the quieter one (`gainA` / `gainB` include the crossfader and the faders).
    /// - Neither playing: an empty deck if exactly one is empty, else the deck the crossfader favours less (A when
    ///   it is balanced), so the song lands where it will not be heard first.
    public static func deckToLoad(playingA: Bool, playingB: Bool, loadedA: Bool, loadedB: Bool,
                                  gainA: Double, gainB: Double) -> DeckID {
        switch (playingA, playingB) {
        case (true, false): return .b
        case (false, true): return .a
        case (true, true): return gainA > gainB ? .b : .a
        case (false, false):
            if !loadedA && loadedB { return .a }
            if loadedA && !loadedB { return .b }
            if gainA > gainB { return .b }
            return .a
        }
    }
}

// MARK: - Keys

/// What a key does in the song table (`nil` from `SongTableKeys.action` means the table leaves it alone).
public enum SongTableKeyAction: Sendable, Equatable {
    case load(DeckID)
    /// Return: add the selected songs to Up next.
    case queue
    /// Shift+Return: play them next.
    case playNext
    /// Space: preview in the headphones (only when a cue output exists).
    case preview
    /// Esc: collapse the crate.
    case collapse
    /// A console key (Space with nothing to preview, Shift+Space, `[`, `]`) that the table takes and ignores, so
    /// it never reaches a deck from the table.
    case inert
}

public enum SongTableKeys {
    public enum Key: Sendable, Equatable {
        case character(Character)
        case returnKey
        case space
        case escape
    }

    /// `hasCommandModifier` is any of Command, Control or Option (those belong to menus and the console).
    public static func action(for key: Key, shift: Bool, hasCommandModifier: Bool, canPreview: Bool) -> SongTableKeyAction? {
        if hasCommandModifier { return nil }
        switch key {
        case .character("1") where !shift: return .load(.a)
        case .character("2") where !shift: return .load(.b)
        case .character("["), .character("]"): return .inert
        case .returnKey: return shift ? .playNext : .queue
        case .space: return shift ? .inert : (canPreview ? .preview : .inert)
        case .escape: return .collapse
        default: return nil
        }
    }

    /// The console keys the table owns while it has focus (`CrateTableConsoleKey`), as table actions.
    public static func action(forConsoleSpace shift: Bool, canPreview: Bool) -> SongTableKeyAction {
        shift ? .inert : (canPreview ? .preview : .inert)
    }
}

// MARK: - Sorting by a column header

public enum SongTableSortRule {
    /// The sort key a column header stands for. The waveform column has none (a picture is not a value).
    public static func key(for column: SongTableColumn) -> TrackSortKey? {
        switch column {
        case .position: return .position
        case .track: return .title
        case .waveform: return nil
        case .bpm: return .bpm
        case .key: return .key
        case .time: return .time
        case .energy: return .energy
        case .source: return .source
        }
    }

    /// The column that shows `key` as sorted (nil for best fit: it is the default order, shown by the sort menu).
    public static func column(for key: TrackSortKey) -> SongTableColumn? {
        switch key {
        case .bestFit: return nil
        case .position: return .position
        case .title, .artist: return .track
        case .bpm: return .bpm
        case .key: return .key
        case .time: return .time
        case .energy: return .energy
        case .source: return .source
        }
    }

    /// A tap on a header: the first tap sorts low to high (high to low for energy, where "most energy" is what you
    /// look for); a second tap on the same column flips it; a third on the position column returns to best fit.
    public static func tapped(_ column: SongTableColumn, current: TrackSort) -> TrackSort {
        guard let key = key(for: column) else { return current }
        let sameColumn = SongTableSortRule.column(for: current.key) == column
        if sameColumn {
            let flipped = TrackSort(key: current.key, ascending: !current.ascending)
            if column == .position, !current.ascending { return TrackSort() }
            return flipped
        }
        return TrackSort(key: key, ascending: key != .energy)
    }

    /// The arrow in a header: nil when the column is not the sorted one. True = pointing up (low to high).
    public static func indicator(for column: SongTableColumn, sort: TrackSort) -> Bool? {
        guard SongTableSortRule.column(for: sort.key) == column else { return nil }
        // Energy reads "most first" when ascending is false; the arrow follows the order shown, not the flag.
        return sort.ascending
    }

    /// The name of the order, for the sort menu and its tooltip.
    public static func name(of key: TrackSortKey) -> String {
        switch key {
        case .bestFit: return "Best fit"
        case .position: return "Order"
        case .title: return "Title"
        case .artist: return "Artist"
        case .bpm: return "BPM"
        case .key: return "Key"
        case .time: return "Length"
        case .energy: return "Energy"
        case .source: return "Source"
        }
    }

    /// The orders the sort menu lists.
    public static let menuKeys: [TrackSortKey] = [.bestFit, .title, .artist, .bpm, .key, .time, .energy, .source]
}

// MARK: - Right-click menu

public enum SongTableMenuEntry: Sendable, Equatable {
    case load(DeckID)
    case queue
    case playNext
    case addToCrate
    case showInFinder
    case openOnService(StreamingService)
    case analyzeAgain
    case separator
}

public enum SongTableMenuModel {
    /// The entries for a selection of songs. `Load` is offered for one song only (a deck holds one); the rest work on
    /// the whole selection. Finder is offered when every song is a local file, "open on the service" for one
    /// streamed song, and "analyse again" when at least one song is a local file (streams re-learn while they play).
    public static func entries(for sources: [QueueSource]) -> [SongTableMenuEntry] {
        guard !sources.isEmpty else { return [] }
        var entries: [SongTableMenuEntry] = []
        if sources.count == 1 {
            entries.append(.load(.a))
            entries.append(.load(.b))
            entries.append(.separator)
        }
        entries.append(.queue)
        entries.append(.playNext)
        entries.append(.addToCrate)
        entries.append(.separator)
        if sources.allSatisfy(\.isLocal) {
            entries.append(.showInFinder)
        } else if sources.count == 1, let service = sources[0].service, SongTableLinks.serviceURL(for: sources[0]) != nil {
            entries.append(.openOnService(service))
        }
        if sources.contains(where: \.isLocal) {
            entries.append(.analyzeAgain)
        }
        while entries.last == .separator { entries.removeLast() }
        return entries
    }

    public static func title(for entry: SongTableMenuEntry, count: Int) -> String {
        switch entry {
        case .load(let deck): return "Load on Deck \(deck.rawValue)"
        case .queue: return count > 1 ? "Add \(count) Songs to Up Next" : "Add to Up Next"
        case .playNext: return count > 1 ? "Play \(count) Songs Next" : "Play Next"
        case .addToCrate: return "Add to Crate"
        case .showInFinder: return "Show in Finder"
        case .openOnService(let service): return "Open on \(service.displayName)"
        case .analyzeAgain: return count > 1 ? "Analyse \(count) Songs Again" : "Analyse Again"
        case .separator: return ""
        }
    }
}

// MARK: - Where a song lives

public enum SongTableLinks {
    /// The song's page on its service (https only), nil for a local file or an ID the service does not accept.
    public static func serviceURL(for source: QueueSource) -> URL? {
        guard let service = source.service, let id = source.serviceTrackID,
              let url = service.trackURL(id: id), url.scheme == "https" else { return nil }
        return url
    }

    /// The file to reveal in Finder (an absolute path without NUL), nil for a stream.
    public static func fileURL(for source: QueueSource) -> URL? {
        guard case .local(let path) = source, lyraIsAbsolutePath(path), !path.contains("\0"), path.count <= 4096 else { return nil }
        return URL(fileURLWithPath: path)
    }
}
