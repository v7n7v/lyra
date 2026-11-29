import XCTest
@testable import LyraCore

/// U6: the song table's decisions (double-click deck, keys, header sorting, context menu, links).
final class SongTableRulesTests: XCTestCase {
    // MARK: Which deck a double-click loads

    func testOnePlayingDeckLoadsTheOther() {
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: true, playingB: false, loadedA: true, loadedB: false, gainA: 1, gainB: 0), .b)
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: false, playingB: true, loadedA: false, loadedB: true, gainA: 0, gainB: 1), .a)
    }

    func testBothPlayingLoadsTheQuieterDeck() {
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: true, playingB: true, loadedA: true, loadedB: true, gainA: 0.9, gainB: 0.2), .b)
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: true, playingB: true, loadedA: true, loadedB: true, gainA: 0.1, gainB: 0.8), .a)
        // Equal gains: still a deterministic answer.
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: true, playingB: true, loadedA: true, loadedB: true, gainA: 0.5, gainB: 0.5), .a)
    }

    func testNeitherPlayingPrefersTheEmptyDeck() {
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: false, playingB: false, loadedA: true, loadedB: false, gainA: 1, gainB: 0), .b)
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: false, playingB: false, loadedA: false, loadedB: true, gainA: 0, gainB: 1), .a)
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: false, playingB: false, loadedA: false, loadedB: false, gainA: 1, gainB: 1), .a)
    }

    func testNeitherPlayingBothLoadedAvoidsTheFavouredDeck() {
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: false, playingB: false, loadedA: true, loadedB: true, gainA: 1, gainB: 0), .b)
        XCTAssertEqual(SongTableDeckChoice.deckToLoad(playingA: false, playingB: false, loadedA: true, loadedB: true, gainA: 0, gainB: 1), .a)
    }

    func testTheLiveDeckIsNeverChosenWhileAnotherIsFree() {
        for gainA in stride(from: 0.0, through: 1.0, by: 0.25) {
            for gainB in stride(from: 0.0, through: 1.0, by: 0.25) {
                let a = SongTableDeckChoice.deckToLoad(playingA: true, playingB: false, loadedA: true, loadedB: true, gainA: gainA, gainB: gainB)
                let b = SongTableDeckChoice.deckToLoad(playingA: false, playingB: true, loadedA: true, loadedB: true, gainA: gainA, gainB: gainB)
                XCTAssertEqual(a, .b)
                XCTAssertEqual(b, .a)
            }
        }
    }

    // MARK: Keys

    func testLoadKeys() {
        XCTAssertEqual(SongTableKeys.action(for: .character("1"), shift: false, hasCommandModifier: false, canPreview: false), .load(.a))
        XCTAssertEqual(SongTableKeys.action(for: .character("2"), shift: false, hasCommandModifier: false, canPreview: false), .load(.b))
        XCTAssertNil(SongTableKeys.action(for: .character("1"), shift: true, hasCommandModifier: false, canPreview: false), "Shift+1 is not a load key")
        XCTAssertNil(SongTableKeys.action(for: .character("1"), shift: false, hasCommandModifier: true, canPreview: false), "Command+1 belongs to the menus")
        XCTAssertNil(SongTableKeys.action(for: .character("3"), shift: false, hasCommandModifier: false, canPreview: false))
    }

    func testReturnQueuesAndShiftReturnPlaysNext() {
        XCTAssertEqual(SongTableKeys.action(for: .returnKey, shift: false, hasCommandModifier: false, canPreview: false), .queue)
        XCTAssertEqual(SongTableKeys.action(for: .returnKey, shift: true, hasCommandModifier: false, canPreview: false), .playNext)
    }

    func testSpaceIsInertUntilAPreviewExists() {
        XCTAssertEqual(SongTableKeys.action(for: .space, shift: false, hasCommandModifier: false, canPreview: false), .inert)
        XCTAssertEqual(SongTableKeys.action(for: .space, shift: false, hasCommandModifier: false, canPreview: true), .preview)
        XCTAssertEqual(SongTableKeys.action(for: .space, shift: true, hasCommandModifier: false, canPreview: true), .inert,
                       "Shift+Space never previews or plays a deck from the table")
    }

    func testBracketsAreInertAndEscapeCollapses() {
        XCTAssertEqual(SongTableKeys.action(for: .character("["), shift: false, hasCommandModifier: false, canPreview: true), .inert)
        XCTAssertEqual(SongTableKeys.action(for: .character("]"), shift: false, hasCommandModifier: false, canPreview: true), .inert)
        XCTAssertEqual(SongTableKeys.action(for: .escape, shift: false, hasCommandModifier: false, canPreview: false), .collapse)
    }

    func testConsoleSpaceRouting() {
        XCTAssertEqual(SongTableKeys.action(forConsoleSpace: false, canPreview: true), .preview)
        XCTAssertEqual(SongTableKeys.action(forConsoleSpace: false, canPreview: false), .inert)
        XCTAssertEqual(SongTableKeys.action(forConsoleSpace: true, canPreview: true), .inert)
    }

    // MARK: Sorting

    func testHeadersMapToSortKeys() {
        XCTAssertNil(SongTableSortRule.key(for: .waveform))
        XCTAssertEqual(SongTableSortRule.key(for: .track), .title)
        XCTAssertEqual(SongTableSortRule.key(for: .bpm), .bpm)
        for column in SongTableColumn.allCases where column != .waveform {
            let key = SongTableSortRule.key(for: column)
            XCTAssertNotNil(key, "\(column) must sort")
            XCTAssertEqual(key.flatMap(SongTableSortRule.column(for:)), column)
        }
    }

    func testFirstTapSortsLowToHighExceptEnergy() {
        let start = TrackSort()
        XCTAssertEqual(SongTableSortRule.tapped(.bpm, current: start), TrackSort(key: .bpm, ascending: true))
        XCTAssertEqual(SongTableSortRule.tapped(.energy, current: start), TrackSort(key: .energy, ascending: false))
        XCTAssertEqual(SongTableSortRule.tapped(.track, current: start), TrackSort(key: .title, ascending: true))
    }

    func testSecondTapFlipsAndWaveformDoesNothing() {
        let bpm = TrackSort(key: .bpm, ascending: true)
        XCTAssertEqual(SongTableSortRule.tapped(.bpm, current: bpm), TrackSort(key: .bpm, ascending: false))
        XCTAssertEqual(SongTableSortRule.tapped(.waveform, current: bpm), bpm)
    }

    func testArtistSortStillBelongsToTheTrackColumn() {
        let artist = TrackSort(key: .artist, ascending: true)
        XCTAssertEqual(SongTableSortRule.indicator(for: .track, sort: artist), true)
        // Tapping Track while sorted by artist flips the artist order (same column).
        XCTAssertEqual(SongTableSortRule.tapped(.track, current: artist), TrackSort(key: .artist, ascending: false))
    }

    func testPositionColumnReturnsToBestFitOnTheThirdTap() {
        var sort = TrackSort()
        sort = SongTableSortRule.tapped(.position, current: sort)
        XCTAssertEqual(sort, TrackSort(key: .position, ascending: true))
        sort = SongTableSortRule.tapped(.position, current: sort)
        XCTAssertEqual(sort, TrackSort(key: .position, ascending: false))
        sort = SongTableSortRule.tapped(.position, current: sort)
        XCTAssertEqual(sort, TrackSort())
    }

    func testIndicator() {
        XCTAssertNil(SongTableSortRule.indicator(for: .bpm, sort: TrackSort()))
        XCTAssertEqual(SongTableSortRule.indicator(for: .bpm, sort: TrackSort(key: .bpm, ascending: false)), false)
        XCTAssertEqual(SongTableSortRule.indicator(for: .energy, sort: TrackSort(key: .energy, ascending: true)), true)
    }

    func testSortMenuListsEveryKeyOnce() {
        XCTAssertEqual(Set(SongTableSortRule.menuKeys).count, SongTableSortRule.menuKeys.count)
        XCTAssertTrue(SongTableSortRule.menuKeys.contains(.bestFit))
        for key in SongTableSortRule.menuKeys { XCTAssertFalse(SongTableSortRule.name(of: key).isEmpty) }
    }

    // MARK: Context menu

    private let local = QueueSource.local(path: "/music/a.mp3")
    private let yt = QueueSource.youtube(videoID: "dQw4w9WgXcQ")
    private let spotify = QueueSource.stream(service: .spotify, trackID: "4uLU6hMCjMI75M1A2tKUQC")

    func testMenuForOneLocalSong() {
        XCTAssertEqual(SongTableMenuModel.entries(for: [local]),
                       [.load(.a), .load(.b), .separator, .queue, .playNext, .addToCrate, .separator, .showInFinder, .analyzeAgain])
    }

    func testMenuForOneStreamedSongOpensTheService() {
        XCTAssertEqual(SongTableMenuModel.entries(for: [yt]),
                       [.load(.a), .load(.b), .separator, .queue, .playNext, .addToCrate, .separator, .openOnService(.youtubeMusic)])
        XCTAssertTrue(SongTableMenuModel.entries(for: [spotify]).contains(.openOnService(.spotify)))
        XCTAssertFalse(SongTableMenuModel.entries(for: [yt]).contains(.analyzeAgain), "streams re-learn while they play")
    }

    func testMenuForSeveralSongsHasNoLoad() {
        let entries = SongTableMenuModel.entries(for: [local, QueueSource.local(path: "/music/b.mp3")])
        XCTAssertFalse(entries.contains(.load(.a)))
        XCTAssertEqual(entries.first, .queue)
        XCTAssertTrue(entries.contains(.showInFinder))
        XCTAssertTrue(entries.contains(.analyzeAgain))
    }

    func testMenuForMixedSelectionHasNeitherFinderNorService() {
        let entries = SongTableMenuModel.entries(for: [local, yt])
        XCTAssertFalse(entries.contains(.showInFinder))
        XCTAssertFalse(entries.contains { if case .openOnService = $0 { return true } else { return false } })
        XCTAssertTrue(entries.contains(.analyzeAgain), "the local file in the mix can be analysed again")
    }

    func testMenuNeverEndsOrStartsWithASeparatorOrAdvertisesPreview() {
        for sources in [[local], [yt], [local, yt], [spotify]] {
            let entries = SongTableMenuModel.entries(for: sources)
            XCTAssertNotEqual(entries.last, .separator)
            XCTAssertNotEqual(entries.first, .separator)
            for entry in entries { XCTAssertFalse(SongTableMenuModel.title(for: entry, count: sources.count).localizedCaseInsensitiveContains("preview")) }
        }
        XCTAssertTrue(SongTableMenuModel.entries(for: []).isEmpty)
    }

    func testMenuTitles() {
        XCTAssertEqual(SongTableMenuModel.title(for: .load(.b), count: 1), "Load on Deck B")
        XCTAssertEqual(SongTableMenuModel.title(for: .queue, count: 1), "Add to Up Next")
        XCTAssertEqual(SongTableMenuModel.title(for: .queue, count: 3), "Add 3 Songs to Up Next")
        XCTAssertEqual(SongTableMenuModel.title(for: .playNext, count: 2), "Play 2 Songs Next")
        XCTAssertEqual(SongTableMenuModel.title(for: .openOnService(.appleMusic), count: 1), "Open on Apple Music")
        XCTAssertEqual(SongTableMenuModel.title(for: .analyzeAgain, count: 4), "Analyse 4 Songs Again")
    }

    // MARK: Links

    func testServiceLinksAreHTTPSAndValidated() {
        XCTAssertEqual(SongTableLinks.serviceURL(for: yt)?.absoluteString, "https://music.youtube.com/watch?v=dQw4w9WgXcQ")
        XCTAssertEqual(SongTableLinks.serviceURL(for: spotify)?.scheme, "https")
        XCTAssertNil(SongTableLinks.serviceURL(for: local))
        XCTAssertNil(SongTableLinks.serviceURL(for: .youtube(videoID: "not valid!!")), "an invalid ID never becomes a URL")
        XCTAssertNil(SongTableLinks.serviceURL(for: .stream(service: .appleMusic, trackID: "i.AbCdEf123")), "library IDs have no public page")
    }

    func testFileLinks() {
        XCTAssertEqual(SongTableLinks.fileURL(for: local)?.path, "/music/a.mp3")
        XCTAssertNil(SongTableLinks.fileURL(for: yt))
        XCTAssertNil(SongTableLinks.fileURL(for: .local(path: "relative/a.mp3")))
        XCTAssertNil(SongTableLinks.fileURL(for: .local(path: "/music/a\0.mp3")))
    }
}
