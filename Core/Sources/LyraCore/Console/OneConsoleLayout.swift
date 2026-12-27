import Foundation

// The Mac's one console, as pure data. One screen replaces the Lite and the Advanced console: the top bar, both waveform
// lanes, the two decks with the mixer between them, and the song list, which is always there. `MainConsoleView` measures
// its window and the deck row, asks `OneConsoleLayout.make`, and draws exactly what it says. Nothing here touches a view.
// Windows keeps `CrateShellLayout`.
//
// The one thing the user chooses is the size of the list: under the decks, or the bigger list, which folds the decks into
// one line. Opening a deck's "Pads and effects" drawer makes the deck row taller; the list gives the room, then the lanes.

public struct OneConsoleLayout: Sendable, Equatable {
    /// The bigger list: the decks fold into one line and the list fills the rest.
    public var isListBig: Bool
    /// One waveform lane (there are two).
    public var laneHeight: Double
    /// The song list, with its header row.
    public var listHeight: Double
    /// Up next beside the songs: a column, or a rail where the list is too low or the window too narrow.
    public var upNext: UpNextPresentation
    /// The sources sidebar is drawn (the bigger list); otherwise the sources are a menu in the list's header.
    public var showsSidebar: Bool

    // MARK: Fixed parts (points)

    /// The title bar's height, above the top bar.
    public static let topInset: Double = 32
    public static let bottomInset: Double = 10
    public static let sideInset: Double = 14
    public static let topBarHeight: Double = 50
    /// Between the top bar, the lanes, the decks and the list.
    public static let gap: Double = 10
    /// Between the two lanes.
    public static let laneGap: Double = 4
    /// The decks folded into one line.
    public static let foldedDecksHeight: Double = 40
    /// The mixer between the decks.
    public static let mixerWidth: Double = 436
    /// Between the decks and the mixer.
    public static let deckGap: Double = 12
    /// The deck row until the view has measured it.
    public static let deckRowBudget: Double = 214

    /// The smallest window the console draws in.
    public static let minimumWidth: Double = 1280
    public static let minimumHeight: Double = 760

    // MARK: Rules

    public static let laneMinimum: Double = 44
    public static let laneStandard: Double = 74
    public static let laneMaximum: Double = 104
    /// The lanes over the bigger list: slim, the songs come first.
    public static let laneOverBigList: Double = 54
    /// The list keeps this much (its header, the column titles and three songs) before the lanes keep their height.
    public static let listMinimum: Double = 200
    /// Past this height the lanes grow with the list.
    public static let listComfort: Double = 380
    /// The share of the room past `listComfort` that goes to the two lanes.
    static let laneShare: Double = 0.4
    /// Below this list height Up next is a rail: its column would show less than two songs.
    public static let upNextColumnMinimum: Double = 250

    /// - Parameters:
    ///   - wantsBigList: the user asked for the bigger list.
    ///   - width / height: the console's content size.
    ///   - deckRowHeight: the decks' and the mixer's own height (never squeezed), nil until it has been measured.
    ///   - upNextFolded: the user folded Up next.
    public static func make(wantsBigList: Bool, width: Double, height: Double, deckRowHeight: Double? = nil,
                            upNextFolded: Bool = false) -> OneConsoleLayout {
        let windowHeight = height.isFinite ? max(0, height) : 0
        let decks: Double
        if wantsBigList {
            decks = foldedDecksHeight
        } else if let deckRowHeight, deckRowHeight.isFinite, deckRowHeight > 0 {
            decks = deckRowHeight
        } else {
            decks = deckRowBudget
        }
        // What the two lanes and the list share.
        let room = max(0, windowHeight - topInset - topBarHeight - bottomInset - 3 * gap - laneGap - decks)
        let lane = wantsBigList ? laneOverBigList : laneHeight(room: room)
        let list = max(0, room - 2 * lane)
        let isColumn = !upNextFolded && list >= upNextColumnMinimum && width >= CrateBrowseRules.upNextRailBelowWidth
        return OneConsoleLayout(isListBig: wantsBigList, laneHeight: lane, listHeight: list,
                                upNext: isColumn ? .column : .rail, showsSidebar: wantsBigList)
    }

    /// The lanes keep their standard height while the list has its minimum beside them. A short window makes them lower,
    /// so the songs stay usable; a tall one makes them taller. Whole points, so nothing is drawn between pixels.
    static func laneHeight(room: Double) -> Double {
        let list = room - 2 * laneStandard
        if list < listMinimum {
            return min(laneStandard, max(laneMinimum, ((room - listMinimum) / 2).rounded(.down)))
        }
        let extra = max(0, list - listComfort)
        return min(laneMaximum, laneStandard + (extra * laneShare / 2).rounded(.down))
    }

    /// Both lanes with the gap between them.
    public var lanesHeight: Double { 2 * laneHeight + Self.laneGap }

    // MARK: The list's inside

    /// The list panel's padding, at each side and at the top; its bottom padding.
    public static let listPadding: Double = 12
    public static let listBottomPadding: Double = 6
    /// The search row with the gap under it.
    public static let listHeaderHeight: Double = 44
    /// One song.
    public static let songRowHeight: Double = 40

    /// Whole songs the list shows without scrolling.
    public var visibleSongs: Int {
        let room = listHeight - Self.listPadding - Self.listHeaderHeight - CrateBrowseRules.tableHeaderHeight
            - Self.listBottomPadding
        return room <= 0 ? 0 : Int((room / Self.songRowHeight).rounded(.down))
    }

    /// The song table's width: the window without the console's sides, the panel's padding, the sidebar (when drawn) and
    /// Up next with its gutter.
    public func songsWidth(windowWidth: Double) -> Double {
        let next = (upNext == .column ? CrateBrowseRules.upNextWidth : CrateBrowseRules.upNextRailWidth) + 14
        let sources = showsSidebar ? CrateBrowseRules.sidebarWidth + 14 : 0
        return max(0, windowWidth - 2 * Self.sideInset - 2 * Self.listPadding - next - sources)
    }

    /// The columns the song table adds to song, BPM, key and time.
    public struct SongColumns: Equatable, Sendable {
        public var waveform = false
        public var energy = false
        /// Where the song comes from (a file, YouTube…).
        public var source = false

        public init(waveform: Bool = false, energy: Bool = false, source: Bool = false) {
            self.waveform = waveform
            self.energy = energy
            self.source = source
        }
    }

    /// Only the bigger list has them, each where it fits beside a readable song column.
    public func songColumns(windowWidth: Double) -> SongColumns {
        guard isListBig else { return SongColumns() }
        let width = songsWidth(windowWidth: windowWidth)
        return SongColumns(waveform: width >= 760, energy: width >= 830, source: width >= 620)
    }
}

/// What loading a song from the list does: the A and B keys on its row, a double-click, or a drop on a deck.
public enum SongRowKeyRules {
    /// A song starts at once when nothing is playing, so the first song needs one click. While music plays on the other
    /// deck the song is loaded and waits for Play or Mix now. Loading over the playing deck keeps the music going: the new
    /// song starts there too. In Settings the user can let every song start (`alwaysStarts`) or wait (`waitsForPlay`).
    public static func startsAtOnce(targetIsPlaying: Bool, otherIsPlaying: Bool, waitsForPlay: Bool,
                                    alwaysStarts: Bool = false) -> Bool {
        if waitsForPlay { return false }
        return alwaysStarts || targetIsPlaying || !otherIsPlaying
    }
}

/// The console's short status lines, in plain words.
public enum ConsoleWords {
    /// What a waveform lane says beside the song's title while the waveform is not finished. nil: nothing to say.
    /// - Parameters:
    ///   - readingPercent: how far the silent read-ahead is with this song, nil when it is not reading it.
    ///   - isRead: the whole song is known.
    ///   - isHeard: the song is playing and its waveform is drawn from what is heard.
    public static func lane(hasSong: Bool, isLocal: Bool, hasWaveform: Bool, readingPercent: Int?, isRead: Bool,
                            isHeard: Bool) -> String? {
        guard hasSong else { return nil }
        if isLocal { return hasWaveform ? nil : "Reading the song" }
        if let readingPercent { return "Reading ahead \(min(100, max(0, readingPercent)))%" }
        if isRead { return nil }
        if isHeard { return "Drawing as it plays" }
        return hasWaveform ? nil : "Not read yet"
    }

    /// The song list's sources with plain names: what the shared list calls "Search everything" is simply all songs here,
    /// and "Library" is the files on this Mac.
    public static func sources(_ sections: [CrateSidebarSection]) -> [CrateSidebarSection] {
        sections.map { section in
            var section = section
            if section.kind == .find { section.title = "Songs" }
            section.rows = section.rows.map { row in
                var row = row
                switch row.source {
                case .searchEverything: row.title = "All songs"
                case .library: row.title = "Files on this Mac"
                default: break
                }
                return row
            }
            return section
        }
    }

    /// The name of `source` among `sections` (all songs when it is gone: a deleted crate, a removed service).
    public static func sourceTitle(_ source: CrateSource, in sections: [CrateSidebarSection]) -> String {
        for section in sections {
            if let row = section.rows.first(where: { $0.source == source }) { return row.title }
        }
        return "All songs"
    }

    /// How many songs the list shows, and what the search on YouTube Music is doing: "38 songs",
    /// "3 songs · searching YouTube Music…".
    public static func songCount(_ count: Int, streaming: StreamingSearchStatus, asksStreaming: Bool) -> String {
        let songs = CrateFilterChips.resultCountText(count, isSearching: false)
        guard asksStreaming else { return songs }
        switch streaming {
        case .searching: return songs + " \u{00B7} searching YouTube Music\u{2026}"
        case .unavailable: return songs + " \u{00B7} YouTube Music did not answer"
        case .idle, .ready: return songs
        }
    }

    /// Where a song comes from, in one word.
    public static func origin(_ source: QueueSource) -> String {
        switch source {
        case .local: return "File"
        case .youtube, .stream(.youtubeMusic, _): return "YouTube"
        case .stream(.appleMusic, _): return "Apple"
        case .stream(let service, _): return service.displayName
        }
    }

    /// The search field's prompt: what a search looks through.
    public static func searchPrompt(_ source: CrateSource, title: String) -> String {
        switch source {
        case .searchEverything, .streaming, .sounds: return "Search your music and YouTube Music"
        default: return "Search \(title)"
        }
    }

    /// The deck's speed as a change in percent: "+2.3%", "0.0%", "−4.0%".
    public static func tempo(rate: Double) -> String {
        guard rate.isFinite, rate > 0 else { return "0.0%" }
        let percent = ((rate - 1) * 1000).rounded() / 10
        if percent == 0 { return "0.0%" }
        return (percent > 0 ? "+" : "\u{2212}") + String(format: "%.1f%%", abs(percent))
    }

    /// What a move does, for its key in the "Pads and effects" drawer.
    public static func move(_ move: MixerMove) -> String {
        switch move {
        case .drop: return "Takes the bass away, builds up, then slams it back"
        case .echo: return "Lets the sound float away on its own echo, then brings the song back"
        case .brake: return "Slows the song down until it stops"
        }
    }

    /// A gain in whole decibels: "0 dB", "+3 dB", "−6 dB".
    public static func gain(decibels: Float) -> String {
        guard decibels.isFinite else { return "0 dB" }
        let whole = Int(decibels.rounded())
        if whole == 0 { return "0 dB" }
        return (whole > 0 ? "+" : "\u{2212}") + "\(abs(whole)) dB"
    }
}
