import Foundation

// The Mac's one console, as pure data. One screen replaces the Lite and the Advanced console: the top bar, both waveform
// lanes, the two decks with the mixer between them, and the song list, which is always there. `MainConsoleView` measures
// its window and the deck row, asks `OneConsoleLayout.make`, and draws exactly what it says. Nothing here touches a view.
// Windows keeps `CrateShellLayout`.
//
// The one thing the user chooses is the size of the list: under the decks, or the bigger list, which folds the decks into
// one line. Opening a drawer (a deck's "Effects and sounds", the mixer's "Bass and treble") makes the deck row taller; the
// list gives the room, then the lanes.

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

    /// The song table's width from which the list under the decks shows waveforms (a window of about 1,500 points).
    static let waveformInSmallListFrom: Double = 1140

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

    /// The list under the decks stays simple: a wide window adds the waveforms, which also brings the A and B keys nearer
    /// to the song's name. The bigger list has them all, each where it fits beside a readable song column.
    public func songColumns(windowWidth: Double) -> SongColumns {
        let width = songsWidth(windowWidth: windowWidth)
        guard isListBig else { return SongColumns(waveform: width >= Self.waveformInSmallListFrom) }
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
