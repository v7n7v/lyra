import XCTest
@testable import LyraCore

/// The Mac's one console: where the lanes, the decks and the song list go in a window.
final class OneConsoleLayoutTests: XCTestCase {
    /// The deck row with one drawer open, as measured in the app.
    private let openRow = 378.0

    private func total(_ layout: OneConsoleLayout, decks: Double) -> Double {
        OneConsoleLayout.topInset + OneConsoleLayout.topBarHeight + 3 * OneConsoleLayout.gap + layout.lanesHeight + decks
            + layout.listHeight + OneConsoleLayout.bottomInset
    }

    func testEveryWindowIsFilledExactly() {
        for height in stride(from: 760.0, through: 1600, by: 20) {
            for decks in [214.0, openRow] {
                let layout = OneConsoleLayout.make(wantsBigList: false, width: 1440, height: height, deckRowHeight: decks)
                XCTAssertEqual(total(layout, decks: decks), height, accuracy: 0.001, "\(height) pt, decks \(decks)")
                XCTAssertGreaterThanOrEqual(layout.laneHeight, OneConsoleLayout.laneMinimum)
                XCTAssertLessThanOrEqual(layout.laneHeight, OneConsoleLayout.laneMaximum)
            }
        }
    }

    func testTheSongListIsAlwaysThere() {
        // The promise of the one console: songs are on screen in every window the app can have, drawers open or not.
        for height in stride(from: OneConsoleLayout.minimumHeight, through: 1600, by: 10) {
            let closed = OneConsoleLayout.make(wantsBigList: false, width: OneConsoleLayout.minimumWidth, height: height)
            XCTAssertGreaterThanOrEqual(closed.visibleSongs, 4, "\(height) pt")
            let open = OneConsoleLayout.make(wantsBigList: false, width: OneConsoleLayout.minimumWidth, height: height,
                                             deckRowHeight: openRow)
            XCTAssertGreaterThanOrEqual(open.visibleSongs, 2, "\(height) pt with a drawer open")
        }
    }

    func testOpeningADrawerTakesTheRoomFromTheListFirstAndThenFromTheLanes() {
        let closed = OneConsoleLayout.make(wantsBigList: false, width: 1440, height: 900, deckRowHeight: 214)
        let open = OneConsoleLayout.make(wantsBigList: false, width: 1440, height: 900, deckRowHeight: openRow)
        XCTAssertLessThan(open.listHeight, closed.listHeight)
        XCTAssertEqual(open.laneHeight, OneConsoleLayout.laneStandard, "the list had room to give")

        let shortOpen = OneConsoleLayout.make(wantsBigList: false, width: 1440, height: 800, deckRowHeight: openRow)
        XCTAssertLessThan(shortOpen.laneHeight, OneConsoleLayout.laneStandard, "the list is at its minimum: the lanes give")
        XCTAssertEqual(shortOpen.listHeight, OneConsoleLayout.listMinimum, accuracy: 1.001)
    }

    func testTallWindowsMakeTheLanesTallerUpToALimit() {
        let normal = OneConsoleLayout.make(wantsBigList: false, width: 1520, height: 840)
        XCTAssertEqual(normal.laneHeight, OneConsoleLayout.laneStandard)
        let tall = OneConsoleLayout.make(wantsBigList: false, width: 1520, height: 1050)
        XCTAssertGreaterThan(tall.laneHeight, OneConsoleLayout.laneStandard)
        XCTAssertGreaterThan(tall.listHeight, OneConsoleLayout.listComfort)
        XCTAssertEqual(OneConsoleLayout.make(wantsBigList: false, width: 2560, height: 1600).laneHeight,
                       OneConsoleLayout.laneMaximum)
    }

    func testTheHeightsNeverJumpWhileAWindowIsResized() {
        var previous: OneConsoleLayout?
        for height in stride(from: 760.0, through: 1400, by: 1) {
            let layout = OneConsoleLayout.make(wantsBigList: false, width: 1440, height: height)
            if let previous {
                XCTAssertGreaterThanOrEqual(layout.laneHeight, previous.laneHeight)
                XCTAssertLessThanOrEqual(layout.laneHeight - previous.laneHeight, 1)
                XCTAssertGreaterThanOrEqual(layout.listHeight, previous.listHeight - 1)
            }
            previous = layout
        }
    }

    func testTheBiggerListFoldsTheDecksAndShowsTheSidebar() {
        let layout = OneConsoleLayout.make(wantsBigList: true, width: 1440, height: 900, deckRowHeight: openRow)
        XCTAssertTrue(layout.isListBig)
        XCTAssertTrue(layout.showsSidebar)
        XCTAssertEqual(layout.laneHeight, OneConsoleLayout.laneOverBigList)
        XCTAssertEqual(total(layout, decks: OneConsoleLayout.foldedDecksHeight), 900, accuracy: 0.001)
        XCTAssertGreaterThan(layout.visibleSongs, 12)
        XCTAssertFalse(OneConsoleLayout.make(wantsBigList: false, width: 1440, height: 900).showsSidebar)
    }

    func testUpNextIsAColumnWhereItFitsAndTheUserKeepsItOpen() {
        XCTAssertEqual(OneConsoleLayout.make(wantsBigList: false, width: 1280, height: 840).upNext, .column)
        XCTAssertEqual(OneConsoleLayout.make(wantsBigList: false, width: 1440, height: 840, upNextFolded: true).upNext, .rail)
        XCTAssertEqual(OneConsoleLayout.make(wantsBigList: false, width: 1100, height: 840).upNext, .rail)
        XCTAssertEqual(OneConsoleLayout.make(wantsBigList: false, width: 1440, height: 800, deckRowHeight: openRow).upNext, .rail,
                       "a drawer left the list too low for the column")
        XCTAssertEqual(OneConsoleLayout.make(wantsBigList: true, width: 1440, height: 800).upNext, .column)
    }

    func testTheSongsGetTheRoomTheSidebarAndUpNextLeave() {
        let small = OneConsoleLayout.make(wantsBigList: false, width: 1280, height: 840)
        XCTAssertGreaterThan(small.songsWidth(windowWidth: 1280), 900)
        let folded = OneConsoleLayout.make(wantsBigList: false, width: 1280, height: 840, upNextFolded: true)
        XCTAssertEqual(folded.songsWidth(windowWidth: 1280) - small.songsWidth(windowWidth: 1280),
                       CrateBrowseRules.upNextWidth - CrateBrowseRules.upNextRailWidth, accuracy: 0.001)
        let big = OneConsoleLayout.make(wantsBigList: true, width: 1280, height: 840)
        XCTAssertGreaterThan(big.songsWidth(windowWidth: 1280), 640)
    }

    func testOddInputsStayDrawable() {
        for height in [0.0, -50, .nan, .infinity, 300] {
            let layout = OneConsoleLayout.make(wantsBigList: false, width: 1440, height: height, deckRowHeight: .nan)
            XCTAssertTrue(layout.laneHeight.isFinite && layout.listHeight.isFinite)
            XCTAssertGreaterThanOrEqual(layout.listHeight, 0)
            XCTAssertGreaterThanOrEqual(layout.visibleSongs, 0)
        }
    }

    // MARK: A and B on a song row

    func testTheFirstSongStartsWithOneClick() {
        XCTAssertTrue(SongRowKeyRules.startsAtOnce(targetIsPlaying: false, otherIsPlaying: false, waitsForPlay: false))
    }

    func testASongForTheQuietDeckWaitsWhileTheOtherDeckPlays() {
        XCTAssertFalse(SongRowKeyRules.startsAtOnce(targetIsPlaying: false, otherIsPlaying: true, waitsForPlay: false))
    }

    func testLoadingOverThePlayingDeckKeepsTheMusicGoing() {
        XCTAssertTrue(SongRowKeyRules.startsAtOnce(targetIsPlaying: true, otherIsPlaying: false, waitsForPlay: false))
        XCTAssertTrue(SongRowKeyRules.startsAtOnce(targetIsPlaying: true, otherIsPlaying: true, waitsForPlay: false))
    }

    func testTheSettingHoldsEverySongBack() {
        for target in [true, false] {
            for other in [true, false] {
                XCTAssertFalse(SongRowKeyRules.startsAtOnce(targetIsPlaying: target, otherIsPlaying: other, waitsForPlay: true))
            }
        }
    }

    func testTheSettingCanLetEverySongStart() {
        XCTAssertTrue(SongRowKeyRules.startsAtOnce(targetIsPlaying: false, otherIsPlaying: true, waitsForPlay: false, alwaysStarts: true))
        XCTAssertFalse(SongRowKeyRules.startsAtOnce(targetIsPlaying: true, otherIsPlaying: false, waitsForPlay: true, alwaysStarts: true))
    }

    // MARK: The lanes

    func testTheLanesAreDrawnAtTheHeightTheLayoutGives() {
        let layout = OneConsoleLayout.make(wantsBigList: false, width: 1440, height: 900)
        let metrics = WaveformStageMath.lanesOnlyMetrics(laneHeight: layout.laneHeight)
        XCTAssertTrue(metrics.showsLanes)
        XCTAssertFalse(metrics.showsOverviews)
        XCTAssertEqual(metrics.totalHeight, layout.lanesHeight)
        XCTAssertEqual(WaveformStageMath.lanesOnlyMetrics(laneHeight: .nan).laneHeight, 0)
    }

    func testTheListAddsColumnsOnlyWhereTheyFit() {
        let columns = { (big: Bool, width: Double) in
            OneConsoleLayout.make(wantsBigList: big, width: width, height: 900).songColumns(windowWidth: width)
        }
        // Under the decks the list stays simple; a wide window has room for the waveforms.
        XCTAssertEqual(columns(false, 1280), OneConsoleLayout.SongColumns())
        XCTAssertEqual(columns(false, 1440), OneConsoleLayout.SongColumns())
        XCTAssertEqual(columns(false, 1512), OneConsoleLayout.SongColumns(waveform: true))
        XCTAssertEqual(columns(false, 1920), OneConsoleLayout.SongColumns(waveform: true))
        XCTAssertEqual(columns(true, 1920), OneConsoleLayout.SongColumns(waveform: true, energy: true, source: true))
        let narrow = columns(true, OneConsoleLayout.minimumWidth)
        XCTAssertTrue(narrow.source, "where a song comes from fits in the narrowest window")
        XCTAssertFalse(narrow.energy)
        // A wider window never loses a column.
        var last = OneConsoleLayout.SongColumns()
        for width in stride(from: OneConsoleLayout.minimumWidth, through: 2400, by: 20) {
            let now = columns(true, width)
            XCTAssertTrue(now.waveform || !last.waveform)
            XCTAssertTrue(now.energy || !last.energy)
            last = now
        }
    }
}
