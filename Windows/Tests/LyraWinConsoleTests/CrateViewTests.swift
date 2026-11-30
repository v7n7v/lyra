import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// A test drop target (a stand-in for a deck card or the folded deck line).
final class DropSpy: View, @unchecked Sendable {
    let log = CallLog()
    var accepts = true
    init() { super.init(frame: .zero) }
}

extension DropSpy: CrateDropReceiver {
    @MainActor func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool { log.add("update \(payload.tracks.count)"); return accepts }
    @MainActor func crateDragExit() { log.add("exit") }
    @MainActor func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool { log.add("drop \(payload.tracks.map(\.title).joined(separator: "|"))"); return accepts }
}

final class CrateViewTests: XCTestCase {
    // MARK: Presentation and binding

    @MainActor func testTheCrateShowsTheStripWhenCollapsedAndThePanelWhenOpen() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (_, crate) = CrateScenario.crateWindow(model, box: box, state: .collapsed)
        XCTAssertFalse(crate.strip.isHidden)
        XCTAssertTrue(crate.sidebar.isHidden)
        XCTAssertFalse(model.crateShell.results.isAttached, "the results are only built while the crate is open")
        XCTAssertEqual(crate.strip.frame.height, 40)
        model.crateBrowseState = .browse
        crate.refresh()
        XCTAssertTrue(crate.strip.isHidden)
        XCTAssertFalse(crate.sidebar.isHidden)
        XCTAssertTrue(model.crateShell.results.isAttached)
        XCTAssertGreaterThan(crate.centre.table.rows.count, 0)
        model.collapseCrate()
        crate.refresh()
        XCTAssertFalse(model.crateShell.results.isAttached)
        XCTAssertFalse(crate.strip.isHidden)
    }

    @MainActor func testFullIsShownOnAShortWindowAndTheHeightKeyIsForced() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (_, crate) = CrateScenario.crateWindow(model, box: box, width: 1320, height: 840, state: .browse, frame: Rect(14, 140, 1292, 690))
        crate.windowSizeOverride = Size(1320, 840)
        crate.refresh()
        XCTAssertEqual(crate.consoleLayout.state, .full, "Browse is shown as Full below 900 dp")
        XCTAssertTrue(crate.consoleLayout.isForcedFull)
        XCTAssertTrue(crate.header.isForcedFull)
        XCTAssertEqual(model.crateBrowseState, .browse, "the request itself is never rewritten")
    }

    @MainActor func testTheStripShowsTheNextSongAndAClickOnItOpensUpNext() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box, state: .collapsed)
        XCTAssertEqual(model.crateNextUpRow()?.title, "Blue Nile Tizita")
        XCTAssertEqual(CrateStripText.counts(songs: 6, queued: 3), "6 songs · 3 queued")
        let p = crate.strip.convertToWindow(Point(crate.strip.search.frame.maxX + 40, 20))
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(model.crateBrowseState, .browse)
        XCTAssertEqual(model.crateShell.source, .upNext)
    }

    // MARK: Search

    @MainActor func testSearchTextFiltersAfterTheShortDebounceAndYouTubeMusicWaitsFor450ms() async {
        XCTAssertEqual(CrateSearchRules.streamingDebounce, .milliseconds(450))
        XCTAssertEqual(CrateSearchRules.streamingLimit, 12)
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (_, crate) = CrateScenario.crateWindow(model, box: box)
        let before = crate.centre.table.rows.count
        XCTAssertEqual(before, 12)
        let start = Date()
        crate.header.search.field.onChange?("addis")
        XCTAssertEqual(model.crateShell.searchText, "addis")
        await pumpUntil(2, "the list filters") { crate.centre.table.rows.count == 1 }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.45, "the local list does not wait for the streaming debounce")
        XCTAssertEqual(crate.centre.table.rows.first?.result.record.title, "Addis Sunrise")
        XCTAssertEqual(model.trackLibrary.streamingStatus, .searching, "YouTube Music is being waited for")
        XCTAssertTrue(model.crateShell.results.resultLine.contains("searching YouTube Music…"), model.crateShell.results.resultLine)
        await pumpUntil(3, "YouTube Music answers (here: unavailable, no resolver)") { model.trackLibrary.streamingStatus == .unavailable }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.44, "asked 450 ms after the last key")
        XCTAssertTrue(model.crateShell.results.resultLine.contains("YouTube Music results unavailable"))
        // Typing again within the debounce restarts it.
        crate.header.search.field.onChange?("addis s")
        XCTAssertEqual(model.crateShell.searchText, "addis s")
    }

    @MainActor func testEscClearsTheSearchFirstThenCollapsesTheCrate() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (_, crate) = CrateScenario.crateWindow(model, box: box)
        model.crateShell.searchText = "abc"
        crate.refresh()
        XCTAssertEqual(crate.header.search.field.text, "abc", "the field follows the model")
        crate.header.search.field.onCancel?()
        XCTAssertEqual(model.crateShell.searchText, "")
        XCTAssertEqual(model.crateBrowseState, .browse, "the first Esc only clears the search")
        crate.header.search.field.onCancel?()
        XCTAssertEqual(model.crateBrowseState, .collapsed, "the second one collapses the crate")
    }

    @MainActor func testEscCancelsACrateNameBeingTypedBeforeAnythingElse() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (_, crate) = CrateScenario.crateWindow(model, box: box)
        crate.sidebar.beginNewCrate()
        XCTAssertTrue(CrateSearchFocus.isNaming)
        model.performConsoleShortcut(.escape, context: ConsoleShortcutContext(blocksTransportInFull: false))
        XCTAssertNil(crate.sidebar.naming)
        XCTAssertFalse(CrateSearchFocus.isNaming)
        XCTAssertEqual(model.crateBrowseState, .browse, "Esc cancelled the name, not the crate")
    }

    @MainActor func testCtrlKAsksTheFieldForTheCaret() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box, state: .collapsed)
        model.performConsoleShortcut(.openSearchK, context: ConsoleShortcutContext(blocksTransportInFull: false))
        XCTAssertEqual(model.crateBrowseState, .browse)
        crate.refresh()
        XCTAssertTrue(crate.header.search.field.isFirstResponder, "the open crate's field took the keyboard")
        XCTAssertFalse(model.crateShell.searchFocusRequested)
        _ = window
    }

    // MARK: Song table

    @MainActor func testTheTableOnlyDrawsTheRowsInView() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let window = StageTestEnv.headlessWindow(900, 520)
        let table = SongTableView(model: model)
        window.rootView.addSubview(table)
        table.frame = Rect(0, 0, 900, 500)
        table.miniWaveformProvider.configure(source: CrateScenario.miniSource(for: box), graphics: StageTestEnv.graphics)
        table.update(rows: SyntheticRows.make(20_000), sort: TrackSort())
        _ = window.renderToBitmap()
        let viewportRows = Int((500 - SongTableMetrics.headerHeight) / SongTableMetrics.rowHeight) + 2
        XCTAssertLessThanOrEqual(table.rowDrawCount, viewportRows)
        XCTAssertEqual(table.lastDrawnRows.lowerBound, 0)
        table.scrollTo(10_000 * SongTableMetrics.rowHeight)
        _ = window.renderToBitmap()
        XCTAssertLessThanOrEqual(table.rowDrawCount, viewportRows)
        XCTAssertEqual(table.lastDrawnRows.lowerBound, 10_000)
        table.scrollTo(1e12)
        XCTAssertEqual(table.scrollOffset, table.maxOffset)
        _ = window.renderToBitmap()
        XCTAssertEqual(table.lastDrawnRows.upperBound, 20_000)
        // Few rows cost the same.
        table.update(rows: SyntheticRows.make(5), sort: TrackSort())
        _ = window.renderToBitmap()
        XCTAssertEqual(table.rowDrawCount, 5)
        // Wheel scrolling moves by whole-ish rows and clamps.
        table.update(rows: SyntheticRows.make(500), sort: TrackSort())
        window.dispatchScroll(at: Point(300, 200), dx: 0, dy: -1)
        XCTAssertEqual(table.scrollOffset, SongTableMetrics.rowHeight * 3, accuracy: 0.01)
        window.dispatchScroll(at: Point(300, 200), dx: 0, dy: 100)
        XCTAssertEqual(table.scrollOffset, 0)
    }

    @MainActor func testColumnFramesAndTheOptionalColumns() {
        let wide = SongTableMetrics.columnFrames(width: 860, showsWaveform: true, showsEnergy: true)
        XCTAssertEqual(wide.map(\.column), [.position, .track, .waveform, .bpm, .key, .time, .energy, .source])
        XCTAssertEqual(wide.last.map { $0.x + $0.width } ?? 0, 860, accuracy: 0.01, "the columns fill the width")
        let narrow = SongTableMetrics.columnFrames(width: 500, showsWaveform: false, showsEnergy: false)
        XCTAssertEqual(narrow.map(\.column), [.position, .track, .bpm, .key, .time, .source])
        XCTAssertGreaterThanOrEqual(narrow.first { $0.column == .track }!.width, 160)
        XCTAssertEqual(CrateShellLayout.tableColumns(centreWidth: 700).waveform, true)
        XCTAssertEqual(CrateShellLayout.tableColumns(centreWidth: 580).energy, false)
        XCTAssertEqual(CrateShellLayout.tableColumns(centreWidth: 500).waveform, false)
    }

    @MainActor func testSelectionModel() {
        var s = SongTableSelection()
        XCTAssertTrue(s.isEmpty)
        s.select(3)
        XCTAssertEqual(s.single, 3)
        s.extend(to: 6)
        XCTAssertEqual(s.sortedIndices, [3, 4, 5, 6])
        XCTAssertNil(s.single)
        s.toggle(5)
        XCTAssertEqual(s.sortedIndices, [3, 4, 6])
        s.selectAll(count: 10)
        XCTAssertEqual(s.sortedIndices.count, 10)
        s.clear()
        XCTAssertTrue(s.isEmpty)
    }

    @MainActor func testAHeaderClickSortsAndAnotherFlipsIt() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let table = crate.centre.table
        XCTAssertEqual(model.crateEffectiveSort, TrackSort(key: .bestFit, ascending: true), "best fit while a deck plays")
        let bpm = table.columns.first { $0.column == .bpm }!
        let p = table.convertToWindow(Point(bpm.x + 20, 10))
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(model.crateShell.sort, TrackSort(key: .bpm, ascending: true))
        XCTAssertTrue(model.crateShell.sortIsUserChosen)
        await pumpUntil(2, "rows sorted by BPM") { table.sort.key == .bpm && table.rows.first?.bpmText == "124.0" }
        let ascending = table.rows.compactMap { $0.result.record.bpm }
        XCTAssertEqual(ascending, ascending.sorted())
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(model.crateShell.sort, TrackSort(key: .bpm, ascending: false))
        await pumpUntil(2, "rows sorted descending") { table.sort.ascending == false && table.rows.first?.bpmText == "132.0" }
        XCTAssertEqual(SongTableSortRule.indicator(for: .bpm, sort: table.sort), false)
        // The waveform column does not sort.
        let wave = table.columns.first { $0.column == .waveform }!
        let wp = table.convertToWindow(Point(wave.x + 20, 10))
        window.dispatchMouseDown(at: wp)
        window.dispatchMouseUp(at: wp)
        XCTAssertEqual(model.crateShell.sort, TrackSort(key: .bpm, ascending: false))
    }

    @MainActor func testKeyboardNavigationAndTheRowKeys() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let table = crate.centre.table
        let n = table.rows.count
        table.makeFirstResponder()
        XCTAssertTrue(CrateTableKeyFocus.owner === table, "the table owns Space, Shift+Space and [ ] while it has the keyboard")
        XCTAssertTrue(CrateTableKeyFocus.route(.nudgeLeft))
        func key(_ code: UInt32, _ mods: Modifiers = []) { window.dispatchKeyDown(KeyEvent(keyCode: code, modifiers: mods)) }
        key(Key.down)
        XCTAssertEqual(table.selection.single, 0)
        key(Key.down); key(Key.down)
        XCTAssertEqual(table.selection.single, 2)
        key(Key.up)
        XCTAssertEqual(table.selection.single, 1)
        key(Key.end)
        XCTAssertEqual(table.selection.single, n - 1)
        key(Key.home)
        XCTAssertEqual(table.selection.single, 0)
        key(Key.pageDown)
        XCTAssertGreaterThan(table.selection.single ?? 0, 3)
        key(0x41, [.control])
        XCTAssertEqual(table.selection.sortedIndices.count, n, "Ctrl+A selects every row")
        // Row keys: 1 loads A, Return adds to Up next, Shift+Return plays next.
        key(Key.home)
        let title = table.rows[0].result.record.title
        let queued = model.queue.upcoming.count
        key(0x31)
        XCTAssertEqual(model.deckA.track?.title, title, "1 loads Deck A")
        key(Key.return)
        XCTAssertEqual(model.queue.upcoming.count, queued + 1, "Return adds to Up next")
        XCTAssertEqual(model.queue.upcoming.last?.title, title)
        key(Key.down)
        let second = table.rows[1].result.record.title
        key(Key.return, [.shift])
        XCTAssertEqual(model.queue.upcoming.first?.title, second, "Shift+Return plays next")
        // Space is inert without a cue output.
        XCTAssertFalse(model.canPreviewCrateTracks)
        key(Key.space)
        XCTAssertEqual(model.queue.upcoming.first?.title, second)
    }

    @MainActor func testDoubleClickLoadsTheDeckThatIsNotPlaying() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let table = crate.centre.table
        XCTAssertEqual(model.crateDeckToLoad(), .b, "deck A plays")
        let title = table.rows[2].result.record.title
        let p = table.convertToWindow(Point(300, SongTableMetrics.headerHeight + SongTableMetrics.rowHeight * 2.5))
        window.dispatchMouseDown(at: p, clicks: 2)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(model.deckB.track?.title, title)
        XCTAssertEqual(model.deckA.track?.title, "Flying Temple", "the live deck is never touched")
    }

    @MainActor func testTheRowKeycapsLoadAndQueue() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let table = crate.centre.table
        let row = 1
        let center = Point(300, SongTableMetrics.headerHeight + SongTableMetrics.rowHeight * (Double(row) + 0.5))
        window.dispatchMouseMove(at: table.convertToWindow(center))
        XCTAssertEqual(table.keycapRow, row)
        let title = table.rows[row].result.record.title
        let caps = table.keycapRects(row: row)
        XCTAssertEqual(caps.count, 3)
        let queued = model.queue.upcoming.count
        let plus = table.convertToWindow(caps[2].rect.center)
        window.dispatchMouseDown(at: plus)
        window.dispatchMouseUp(at: plus)
        XCTAssertEqual(model.queue.upcoming.count, queued + 1)
        let b = table.convertToWindow(caps[1].rect.center)
        window.dispatchMouseDown(at: b)
        window.dispatchMouseUp(at: b)
        XCTAssertEqual(model.deckB.track?.title, title)
    }

    @MainActor func testTheRowContextMenuFollowsTheModelsMenu() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let table = crate.centre.table
        let p = table.convertToWindow(Point(300, SongTableMetrics.headerHeight + SongTableMetrics.rowHeight * 0.5))
        window.dispatchMouseDown(at: p, button: .right)
        window.dispatchMouseUp(at: p, button: .right)
        let menu = FlatMenuHost.current(in: window)
        XCTAssertNotNil(menu)
        let titles = menu?.openTitles.first ?? []
        XCTAssertEqual(titles.filter { !$0.isEmpty },
                       ["Load on Deck A", "Load on Deck B", "Add to Up Next", "Play Next", "Add to Crate", "Show in Explorer", "Analyse Again"])
        // Add to Crate offers the crates and "New Crate…".
        let sub = menu!.center(ofRow: titles.firstIndex(of: "Add to Crate")!)!
        window.dispatchMouseMove(at: sub)
        XCTAssertEqual(menu!.openTitles.count, 2)
        XCTAssertTrue(menu!.openTitles[1].contains("Warm-up"))
        XCTAssertEqual(menu!.openTitles[1].last, "New Crate…")
        FlatMenuHost.dismiss(in: window)
    }

    // MARK: Drag

    @MainActor func testDraggingARowOntoADropTargetDeliversTheSongs() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let table = crate.centre.table
        let spy = DropSpy()
        window.rootView.addSubview(spy)
        spy.frame = Rect(1000, 20, 300, 200)
        let title = table.rows[3].result.record.title
        let down = table.convertToWindow(Point(300, SongTableMetrics.headerHeight + SongTableMetrics.rowHeight * 3.5))
        window.dispatchMouseDown(at: down)
        window.dispatchMouseMove(at: Point(down.x + 3, down.y))
        XCTAssertNil(CrateDragSession.current, "a few points are still a click")
        window.dispatchMouseMove(at: Point(down.x + 40, down.y - 20))
        XCTAssertNotNil(CrateDragSession.current)
        window.dispatchMouseMove(at: Point(1100, 100))
        XCTAssertEqual(spy.log.lines.last, "update 1")
        XCTAssertTrue(CrateDragSession.current?.accepted ?? false)
        window.dispatchMouseUp(at: Point(1100, 100))
        XCTAssertEqual(spy.log.lines.last, "drop \(title)")
        XCTAssertNil(CrateDragSession.current)
        XCTAssertFalse(window.rootView.subviews.contains { $0 is CrateDragGhostView }, "the ghost is gone")
    }

    @MainActor func testADropThatLeavesATargetTellsItAndAnUnacceptingTargetRefuses() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let table = crate.centre.table
        let spy = DropSpy()
        spy.accepts = false
        window.rootView.addSubview(spy)
        spy.frame = Rect(1000, 20, 300, 200)
        let down = table.convertToWindow(Point(300, SongTableMetrics.headerHeight + 10))
        window.dispatchMouseDown(at: down)
        window.dispatchMouseMove(at: Point(down.x + 40, down.y))
        window.dispatchMouseMove(at: Point(1100, 100))
        XCTAssertFalse(CrateDragSession.current?.accepted ?? true)
        window.dispatchMouseMove(at: Point(500, 700))
        XCTAssertEqual(spy.log.lines.last, "exit")
        window.dispatchMouseUp(at: Point(500, 700))
        XCTAssertNil(CrateDragSession.current)
        XCTAssertFalse(spy.log.lines.contains { $0.hasPrefix("drop") })
    }

    @MainActor func testTheDragPayloadRoundTripsAndRejectsHostileText() {
        let drag = CrateTrackDrag(source: .local(path: "C:\\Music\\a.mp3"), title: "Tizita", artist: "X", durationSeconds: 200)
        let payload = CrateDragPayload(tracks: [drag, CrateTrackDrag(source: .youtube(videoID: "abcdefghijk"), title: "B", artist: "")])
        XCTAssertEqual(CrateDragPayload(dragText: payload.dragText), payload)
        XCTAssertEqual(payload.summary, "2 songs")
        XCTAssertEqual(CrateDragPayload(track: drag).summary, "Tizita")
        XCTAssertNil(CrateDragPayload(dragText: "hello"))
        XCTAssertNil(CrateDragPayload(dragText: "lyra-track:@@@@"))
        XCTAssertNil(CrateDragPayload(dragText: ""))
        XCTAssertNil(CrateDragPayload(dragText: String(repeating: "lyra-track:AAAA\n", count: 300)))
        let relative = CrateTrackDrag(source: .local(path: "relative.mp3"), title: "x", artist: "").dragText
        XCTAssertNil(CrateDragPayload(dragText: relative), "a relative path is not a song")
        XCTAssertNil(CrateDragPayload(dragText: payload.dragText + "\nnot a track"), "one bad song poisons the payload")
    }

    // MARK: Up next

    @MainActor func testUpNextDropAndReorderAndPin() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let list = crate.upNext.list
        XCTAssertEqual(list.rows.map(\.title), ["Blue Nile Tizita", "Addis Sunrise", "Tizita Live at Fendika"])
        // Drop a crate song between rows 1 and 2.
        let drag = CrateTrackDrag(record: CrateScenario.record(CrateScenario.songs[0], in: box))
        let y = UpNextMetrics.stride * 1.9
        XCTAssertTrue(list.crateDragUpdate(CrateDragPayload(track: drag), at: Point(30, y)))
        XCTAssertEqual(list.insertionIndex, 2)
        XCTAssertTrue(list.crateDragDrop(CrateDragPayload(track: drag), at: Point(30, y)))
        XCTAssertEqual(model.queue.items.map(\.title), ["Blue Nile Tizita", "Addis Sunrise", "Tizita Nights", "Tizita Live at Fendika"])
        // The same song twice is refused with a message, not queued again.
        model.queueCrateTrack(drag, at: nil)
        XCTAssertEqual(model.queue.items.count, 4)
        XCTAssertEqual(model.statusMessage, "Already in the queue")
        crate.refresh()
        XCTAssertEqual(list.rows.count, 4)
        // Reorder: drag the first row below the third.
        let start = list.convertToWindow(Point(120, UpNextMetrics.stride * 0 + 20))
        window.dispatchMouseDown(at: start)
        window.dispatchMouseMove(at: Point(start.x, start.y + 60))
        window.dispatchMouseMove(at: Point(start.x, start.y + UpNextMetrics.stride * 3))
        XCTAssertNotNil(list.insertionIndex)
        window.dispatchMouseUp(at: Point(start.x, start.y + UpNextMetrics.stride * 3))
        XCTAssertNotEqual(model.queue.items.first?.title, "Blue Nile Tizita")
        // Pin on hover.
        crate.refresh()
        let row = list.rows.firstIndex { $0.title == "Addis Sunrise" }!
        let pin = list.convertToWindow(list.pinRect(list.rowRect(row)).center)
        window.dispatchMouseMove(at: pin)
        window.dispatchMouseDown(at: pin)
        window.dispatchMouseUp(at: pin)
        XCTAssertTrue(model.queue.items.first { $0.title == "Addis Sunrise" }!.pinned)
        // Delete removes the selected song.
        let rowRect = list.convertToWindow(Point(120, list.rowRect(row).midY))
        window.dispatchMouseDown(at: rowRect)
        window.dispatchMouseUp(at: rowRect)
        let count = model.queue.items.count
        window.dispatchKeyDown(KeyEvent(keyCode: Key.delete))
        XCTAssertEqual(model.queue.items.count, count - 1)
    }

    @MainActor func testUpNextHeaderMenuAndTheDropZoneAndWhenItEnds() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let column = crate.upNext
        XCTAssertEqual(StudioViewModel.upNextDropZoneText(targeted: false), "Drop songs here to queue them")
        XCTAssertEqual(column.moreMenuItems().map(\.title).filter { !$0.isEmpty }, ["Smart Order", "Energy Arc", "Clear Queue…"])
        // A drop on the column (not the list) queues at the end.
        let drag = CrateTrackDrag(record: CrateScenario.record(CrateScenario.songs[3], in: box))
        XCTAssertTrue(column.crateDragDrop(CrateDragPayload(track: drag), at: Point(100, 4)))
        XCTAssertEqual(model.queue.items.last?.title, "Old Tizita Dub")
        // "When it ends" toggles.
        XCTAssertTrue(model.crateWhenItEndsLine.keepsGoing)
        let w = column.convertToWindow(Point(60, column.bounds.height - 10))
        window.dispatchMouseDown(at: w)
        window.dispatchMouseUp(at: w)
        XCTAssertFalse(model.crateWhenItEndsLine.keepsGoing)
        XCTAssertEqual(model.crateWhenItEndsLine.text, "When it ends: stop")
        // Clear asks first when more than one song would go.
        column.requestClear()
        let menu = FlatMenuHost.current(in: window)
        XCTAssertEqual(menu?.openTitles.first?.filter { !$0.isEmpty }, ["Clear the whole queue?", "4 songs will be removed. This can't be undone.", "Clear Queue", "Cancel"])
        let clear = menu!.center(ofRow: 3)!
        window.dispatchMouseMove(at: clear)
        window.dispatchMouseDown(at: clear)
        window.dispatchMouseUp(at: clear)
        XCTAssertTrue(model.queue.items.isEmpty)
    }

    @MainActor func testUpNextFoldsIntoARailBelow1180AndByTheUsersChoice() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (_, crate) = CrateScenario.crateWindow(model, box: box, width: 1100, height: 900, state: .browse, frame: Rect(14, 286, 1072, 604))
        crate.refresh()
        XCTAssertEqual(crate.consoleLayout.upNext, .rail)
        XCTAssertTrue(crate.upNext.isHidden)
        XCTAssertFalse(crate.rail.isHidden)
        XCTAssertTrue(crate.rail.isForced)
        XCTAssertEqual(crate.rail.frame.width, 44)
        // Wide window: a column; the user folds it into the rail and back (a clean cut).
        let (_, wide) = CrateScenario.crateWindow(model, box: box)
        XCTAssertFalse(wide.upNext.isHidden)
        XCTAssertEqual(wide.upNext.frame.width, 292 + 14)
        model.setUpNextFolded(true)
        wide.refresh()
        XCTAssertTrue(wide.upNext.isHidden)
        XCTAssertFalse(wide.rail.isForced)
        model.setUpNextFolded(false)
        wide.refresh()
        XCTAssertFalse(wide.upNext.isHidden)
        // A drop on the rail queues the song.
        let drag = CrateTrackDrag(record: CrateScenario.record(CrateScenario.songs[4], in: box))
        XCTAssertTrue(crate.rail.crateDragDrop(CrateDragPayload(track: drag), at: Point(10, 10)))
        XCTAssertEqual(model.queue.items.last?.title, "Tizita Remembered")
    }

    // MARK: Sidebar

    @MainActor func testTheSidebarListsTheSourcesAndSelectsOne() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let sidebar = crate.sidebar
        XCTAssertEqual(sidebar.sections.map(\.title), ["Find", "My music", "Streaming"])
        XCTAssertEqual(sidebar.sections[0].rows.map(\.title), ["Search everything", "Up next", "History", "AI DJ picks"])
        XCTAssertEqual(sidebar.sections[1].rows.first?.title, "Library")
        XCTAssertTrue(sidebar.sections[1].rows.map { $0.title }.contains("Warm-up"))
        XCTAssertEqual(sidebar.sections[2].rows.map(\.title), ["YouTube Music"], "only the enabled services")
        XCTAssertEqual(CrateScenario.songs.filter { $0.origin == .library }.count, model.crateShell.results.counts.library)
        let r = sidebar.rowFrame(for: .library)!
        let p = sidebar.convertToWindow(r.center)
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(model.crateShell.source, .library)
        let rows = model.crateShell.results.rows
        await pumpUntil(2, "the library list") { crate.centre.table.rows.count == CrateScenario.songs.filter { $0.origin == .library }.count }
        XCTAssertFalse(rows.isEmpty)
        // YouTube Music shows the streaming page, not the table.
        let yt = sidebar.convertToWindow(sidebar.rowFrame(for: .streaming(.youtubeMusic))!.center)
        window.dispatchMouseDown(at: yt)
        window.dispatchMouseUp(at: yt)
        await pumpUntil(2, "streaming source") { window.rootView.layoutIfNeeded(); return crate.centre.table.isHidden }
    }

    @MainActor func testNewCrateRenameDeleteAndDropOnACrateRow() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let sidebar = crate.sidebar
        // "+ New crate" opens the name field; Return commits and selects the new crate.
        let newRow = sidebar.convertToWindow(sidebar.newCrateRowFrame!.center)
        window.dispatchMouseDown(at: newRow)
        window.dispatchMouseUp(at: newRow)
        XCTAssertEqual(sidebar.naming, .new)
        sidebar.nameFieldForTesting.text = "Peak time"
        sidebar.commitNaming()
        let made = model.trackLibrary.crates.crates.first { $0.name == "Peak time" }
        XCTAssertNotNil(made)
        XCTAssertEqual(model.crateShell.source, .crate(made!.id))
        XCTAssertNil(sidebar.naming)
        // An empty name becomes "New crate".
        sidebar.beginNewCrate()
        sidebar.nameFieldForTesting.text = "  "
        sidebar.commitNaming()
        XCTAssertTrue(model.trackLibrary.crates.crates.contains { $0.name == "New crate" })
        // Rename keeps the old name for an empty one.
        sidebar.beginRename(made!.id)
        XCTAssertEqual(sidebar.nameFieldForTesting.text, "Peak time", "rename starts from the current name")
        sidebar.nameFieldForTesting.text = "Peak"
        sidebar.commitNaming()
        XCTAssertEqual(model.trackLibrary.crates.crate(withID: made!.id)?.name, "Peak")
        // Context menu of a crate row.
        XCTAssertEqual(sidebar.contextMenuItems(for: .crate(made!.id)).map(\.title).filter { !$0.isEmpty },
                       ["Rename…", "Queue All Songs", "Arrange Songs", "Delete Crate…"])
        XCTAssertEqual(sidebar.contextMenuItems(for: .library).map(\.title), ["Add Files…", "Add Folder…"])
        XCTAssertTrue(sidebar.contextMenuItems(for: .history).isEmpty)
        // Drop songs on a crate row.
        crate.refresh()
        let row = sidebar.rowFrame(for: .crate(made!.id))!
        let drag = CrateTrackDrag(record: CrateScenario.record(CrateScenario.songs[5], in: box))
        XCTAssertTrue(sidebar.crateDragUpdate(CrateDragPayload(track: drag), at: row.center))
        XCTAssertEqual(sidebar.dropSource, .crate(made!.id))
        XCTAssertTrue(sidebar.crateDragDrop(CrateDragPayload(track: drag), at: row.center))
        XCTAssertEqual(model.trackLibrary.crates.crate(withID: made!.id)?.tracks.count, 1)
        // And the same row's context menu: Delete asks first, then removes the crate and falls back to the library.
        model.selectCrateSource(.crate(made!.id))
        sidebar.contextMenuItems(for: .crate(made!.id)).last?.action?()
        let menu = FlatMenuHost.current(in: window)
        XCTAssertTrue(menu?.openTitles.first?.contains("Delete \"Peak\"") ?? false)
        let del = menu!.center(ofRow: 3)!
        window.dispatchMouseMove(at: del)
        window.dispatchMouseDown(at: del)
        window.dispatchMouseUp(at: del)
        XCTAssertNil(model.trackLibrary.crates.crate(withID: made!.id))
        XCTAssertEqual(model.crateShell.source, .library)
    }

    @MainActor func testImportingAFolderAddsItsAudioFiles() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        box.track(model)
        let folder = box.directory.appendingPathComponent("Set", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for name in ["a.mp3", "b.wav", "sub/c.flac", "notes.txt"] { try? Data([1, 2, 3, 4]).write(to: folder.appendingPathComponent(name)) }
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        model.addDroppedFiles([folder])
        XCTAssertEqual(model.localLibraryFiles.count, 3, "a folder is walked for audio files, other files are left out")
        // The pickers do nothing without a native window (and never block a test).
        crate.sidebar.addFiles(folders: true)
        crate.centre.addFiles(folders: false)
        XCTAssertEqual(model.localLibraryFiles.count, 3)
        XCTAssertEqual(crate.sidebar.addMenuItems().map(\.title), ["Add Files…", "Add Folder…", "New Crate…"])
        _ = window
    }

    // MARK: Filters, results menu, empty states

    @MainActor func testFilterChipsAndTheFilterMenu() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let header = crate.header
        let titles = header.filterMenuItems().map(\.title).filter { !$0.isEmpty }
        XCTAssertEqual(titles.first, "Fits deck A")
        XCTAssertTrue(titles.contains { $0.hasPrefix("Tempo within 4 %") })
        XCTAssertEqual(Array(titles.suffix(4)), ["Genre", "Energy", "Source", "Clear Filters"])
        header.filterMenuItems().first?.action?()
        XCTAssertEqual(model.crateShell.filters.fitsDeck, .a)
        crate.refresh()
        window.rootView.layoutIfNeeded()
        XCTAssertEqual(header.chips.map(\.label), ["Fits deck A"])
        await pumpUntil(2, "filtered list") { crate.centre.table.rows.count < 12 }
        // Click the chip to remove it.
        let chip = header.chipRects[0].rect
        let p = header.convertToWindow(chip.center)
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertNil(model.crateShell.filters.fitsDeck)
        // Energy band and source through the menu.
        let energy = header.filterMenuItems().first { $0.title == "Energy" }!
        energy.children.first?.action?()
        XCTAssertEqual(model.crateShell.filters.energyRange, CrateEnergyBand.low.range)
        let source = header.filterMenuItems().first { $0.title == "Source" }!
        source.children.first { $0.title == "Library" }?.action?()
        XCTAssertEqual(model.crateShell.filters.origins, [.library])
        header.filterMenuItems().last?.action?()
        XCTAssertTrue(model.crateShell.filters.isEmpty, "Clear Filters")
    }

    @MainActor func testTheResultsMenuQueuesOrSavesWhatIsShown() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        let (_, crate) = CrateScenario.crateWindow(model, box: box)
        let items = crate.header.resultsMenuItems()
        XCTAssertEqual(items.map(\.title), ["Queue All 12 Shown", "Add All Shown to Crate"])
        XCTAssertTrue(items[1].children.map { $0.title }.contains("Warm-up"))
        XCTAssertEqual(items[1].children.last?.title, "New Crate…")
        let before = model.queue.items.count
        items[0].action?()
        XCTAssertGreaterThan(model.queue.items.count, before)
        items[1].children[0].action?()
        XCTAssertGreaterThanOrEqual(model.trackLibrary.crates.crates.first { $0.name == "Warm-up" }!.tracks.count, 4)
    }

    @MainActor func testEmptyStatesSayWhatToDo() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        box.track(model)
        model.chooseInterfaceModeAtFirstLaunch(.advanced)
        let (window, crate) = CrateScenario.crateWindow(model, box: box)
        let centre = crate.centre
        func settle() { crate.refresh(); window.rootView.layoutIfNeeded() }
        settle()
        XCTAssertEqual(centre.empty?.title, "No songs yet")
        XCTAssertFalse(centre.addMusicButton.isHidden, "offers Add Music")
        model.selectCrateSource(.history)
        settle()
        XCTAssertEqual(centre.empty?.title, "Nothing played yet")
        XCTAssertTrue(centre.addMusicButton.isHidden)
        model.selectCrateSource(.upNext)
        settle()
        XCTAssertEqual(centre.empty?.title, "Nothing queued")
        model.selectCrateSource(.library)
        model.crateShell.searchText = "zzz"
        model.crateShell.filters = TrackFilters(bpmRange: 100...110)
        settle()
        await pumpUntil(2, "no match") { settle(); return centre.empty?.title == "No songs match" }
        XCTAssertFalse(centre.clearFiltersButton.isHidden, "Clear Filters is offered while a filter is on")
        XCTAssertEqual(centre.empty?.detail, "Try fewer words, or remove a filter.")
    }

    // MARK: Mini waveforms

    @MainActor func testMiniWaveformsAreMadeInTheBackgroundCachedAndCancelled() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let provider = SongMiniWaveforms()
        provider.runsSynchronously = true
        provider.configure(source: CrateScenario.miniSource(for: box), graphics: StageTestEnv.graphics)
        let ready = CallLog()
        provider.onReady = { ready.add($0) }
        let record = CrateScenario.record(CrateScenario.songs[0], in: box, hasWaveform: true)
        XCTAssertNil(provider.image(for: record, style: .rgb), "the first ask starts the work")
        let image = provider.image(for: record, style: .rgb)
        XCTAssertNotNil(image)
        XCTAssertEqual(ready.lines, [record.id])
        XCTAssertEqual(image?.pixelSize.width, SongMiniWaveforms.pixels.width)
        XCTAssertEqual(provider.cachedCount, 1)
        XCTAssertTrue(provider.image(for: record, style: .rgb) === image, "a hit is the same bitmap")
        // Another style is another picture.
        XCTAssertNil(provider.image(for: record, style: .simple))
        XCTAssertNotNil(provider.image(for: record, style: .simple))
        provider.invalidate(ids: [record.id])
        XCTAssertEqual(provider.cachedCount, 0)
        // A song with no stored waveform stays a flat line (and is not asked again at once).
        let none = CrateScenario.record(CrateScenario.songs[1], in: box)
        XCTAssertNil(provider.image(for: none, style: .rgb))
        XCTAssertNil(provider.image(for: none, style: .rgb))
        // The queue of pending requests is bounded and newest first.
        let requests = MiniWaveformRequests()
        var dropped = 0
        for i in 0..<70 { dropped += requests.push("id\(i)", .init(record: record, style: .rgb)).count }
        XCTAssertEqual(dropped, 70 - MiniWaveformRequests.capacity)
        XCTAssertEqual(requests.takeNewest()?.0, "id69")
        XCTAssertTrue(requests.cancel("id68"))
        XCTAssertEqual(requests.takeNewest()?.0, "id67")
    }

    @MainActor func testArtworkDownloadsAreCappedAndRowsScrolledOffAreCancelled() async {
        let g = StageTestEnv.graphics
        let art = SongArtwork()
        art.fetch = { _ in try? await Task.sleep(nanoseconds: 400_000_000); return nil }   // slow, never decodes
        func pass(_ ids: Range<Int>) {
            art.beginPass()
            for i in ids { _ = art.image(for: "https://example.test/\(i).png", graphics: g) }
            art.endPass()
        }
        pass(0..<10)                                           // ten rows on screen at once
        XCTAssertEqual(art.runningCount, SongArtwork.maxConcurrent, "at most four downloads at a time")
        XCTAssertEqual(art.pendingCount, 6)
        pass(8..<10)                                           // scrolled: only the last two rows are still visible
        XCTAssertEqual(art.pendingCount, 0, "queued requests of rows that scrolled off are dropped")
        XCTAssertEqual(art.runningCount, 2, "downloads of rows that scrolled off are cancelled")
        XCTAssertLessThanOrEqual(art.peakConcurrentDownloads, SongArtwork.maxConcurrent)
        await pumpUntil(3, "downloads finish") { art.runningCount == 0 }
    }

    @MainActor func testArtworkOnlyFetchesHTTPSAndKeepsASmallThumbnail() async {
        XCTAssertNil(SongArtwork.fetchableURL("http://x.example/a.jpg"))
        XCTAssertNil(SongArtwork.fetchableURL("file:///C:/a.png"))
        XCTAssertNil(SongArtwork.fetchableURL(String(repeating: "a", count: 3000)))
        XCTAssertNotNil(SongArtwork.fetchableURL("https://i.ytimg.com/vi/abc/hqdefault.jpg"))
        // A real picture through the decoder (a PNG written by the toolkit itself): no network involved.
        let g = StageTestEnv.graphics
        let src = GPUBitmap(graphics: g, size: Size(200, 120), scale: 1)!
        src.render(clear: Color(1, 0, 0)) { _ in }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-art-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertTrue(src.savePNG(file.path))
        let data = try? Data(contentsOf: file)
        let thumb = SongArtwork.makeThumbnail(data: data!, graphics: g)
        XCTAssertEqual(thumb?.pixelSize.width, SongArtwork.thumbnail)
        XCTAssertEqual(thumb?.pixelSize.height, SongArtwork.thumbnail)
        let px = thumb!.readPixels()!
        XCTAssertEqual(px[(28 * SongArtwork.thumbnail + 28) * 4 + 2], 255, "the picture (red) fills the thumbnail")
        XCTAssertNil(SongArtwork.makeThumbnail(data: Data([0, 1, 2, 3]), graphics: g), "garbage is refused")
        // The cache asks for each address once.
        let art = SongArtwork()
        let hits = CallCounter()
        let png = data!
        art.fetch = { _ in hits.bump(); return png }
        XCTAssertNil(art.image(for: "https://example.test/a.png", graphics: g))
        XCTAssertNil(art.image(for: "https://example.test/a.png", graphics: g), "in flight")
        await pumpUntil(2, "artwork") { art.image(for: "https://example.test/a.png", graphics: g) != nil }
        XCTAssertEqual(hits.value, 1)
    }
}
