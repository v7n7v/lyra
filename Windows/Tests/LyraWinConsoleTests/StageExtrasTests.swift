import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// The live lane for a deck whose full waveform is still on its way, the cue flags, the menu geometry and the composite
/// (stage above the crate) look.
final class StageExtrasTests: XCTestCase {
    @MainActor func testADeckWithoutAFullWaveformShowsTheLiveLaneAndSaysWhy() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.modifyDeck(.a) { $0.waveform = nil }                                   // analysis not finished yet
        model.modifyDeck(.b) {
            $0.waveform = nil
            $0.track = TrackMetadata(id: "yt1", title: "Streamed", artist: "X", duration: 200,
                                     source: .youtubeMusic(videoID: "abcdefghijk", url: "https://music.youtube.com/watch?v=abcdefghijk"))
            $0.isTapActive = true
        }
        let (window, stage) = StageScenario.stageWindow(model, width: 1440, height: 1100, stageHeight: 244)
        XCTAssertFalse(stage.laneA.input.hasUsableWaveform)
        XCTAssertEqual(stage.laneA.label.summary, "A · Flying Temple · 128.0 BPM · 1B")
        XCTAssertEqual(stage.laneA.label.status, "ANALYSING", "a local file: the full waveform is being made")
        XCTAssertEqual(stage.laneB.label.status, "LEARNING", "a stream whose audio is tapped learns its waveform while it plays")
        model.modifyDeck(.b) { $0.isTapActive = false }
        stage.refreshInputs()
        XCTAssertEqual(stage.laneB.label.status, "STREAM")
        XCTAssertEqual(stage.laneA.label.statusSuffix, "  ·  ANALYSING")
        // The live lane: the telemetry ring's slices drawn into one bitmap (made at most 15 times a second).
        let live = StageLiveLane()
        let slices = (0..<240).map { i in WaveformSlice(low: Float(i % 8) / 8, mid: 0.5, high: 0.3, peak: 0.9) }
        live.prepare(graphics: ConsoleTestEnv.graphics, size: Size(800, 92), scale: 1, slices: slices, generation: 1, now: 1.0)
        XCTAssertNotNil(live.bitmap)
        XCTAssertEqual(live.renderCount, 1)
        live.prepare(graphics: ConsoleTestEnv.graphics, size: Size(800, 92), scale: 1, slices: slices, generation: 2, now: 1.01)
        XCTAssertEqual(live.renderCount, 1, "not again within 1/15 s")
        live.prepare(graphics: ConsoleTestEnv.graphics, size: Size(800, 92), scale: 1, slices: slices, generation: 2, now: 1.1)
        XCTAssertEqual(live.renderCount, 2)
        let px = live.bitmap!.readPixels()!
        var lit = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 0 { lit += 1 }
        XCTAssertGreaterThan(lit, 800 * 92 / 8)
        // Markings wait for the real waveform (the time axis differs); drawing the lane must not crash and shows the label.
        _ = window.renderToBitmap()
        XCTAssertNotNil(window.writeScreenshot("waveforms-live-lane"))
    }

    @MainActor func testClickingAHotCueFlagJumpsToTheCue() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        let (window, stage) = StageScenario.stageWindow(model, width: 1440, height: 1100, stageHeight: 244)
        stage.laneB.fallbackTime = 26.5
        model.telemetry.updatePlayhead(deck: .b, currentTime: 26.5, duration: 190)
        _ = window.renderToBitmap()
        let lane = stage.laneB
        let clicked = CallLog()
        lane.onCueClick = { clicked.add("cue \($0)") }
        // Deck B's cue 1 (slot 0) sits at 33 s, to the right of the playhead.
        let x = lane.laneX(33)
        XCTAssertEqual(lane.cueFlag(at: Point(x + 5, 6)), 0)
        XCTAssertNil(lane.cueFlag(at: Point(x + 5, 40)), "only the flag at the top, not the whole line")
        XCTAssertNil(lane.cueFlag(at: Point(x - 20, 6)))
        let p = lane.convertToWindow(Point(x + 5, 6))
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(clicked.lines, ["cue 0"])
        XCTAssertNil(lane.drag, "a flag click is not a lane drag")
        // The stage wires it to the model: an assigned slot jumps there (the deck is local, so it seeks).
        XCTAssertNotNil(model.deckState(.b).hotCues[0])
    }

    func testTheMenuLayoutKeepsAPanelInsideTheWindow() {
        let items: [FlatMenuItem] = [.header("At 1:40 · bar 54"), .item("Set mix-out here") {}, .separator, .item("Zoom") {}]
        let layout = FlatMenuLayout(items: items, textWidths: [90, 100, 0, 30])
        XCTAssertGreaterThanOrEqual(layout.size.width, FlatMenuLayout.minWidth)
        XCTAssertEqual(layout.rows.count, 4)
        XCTAssertEqual(layout.rows[2].height, FlatMenuLayout.separatorHeight)
        XCTAssertEqual(layout.rows[1].height, FlatMenuLayout.rowHeight)
        let bounds = Rect(0, 0, 800, 600)
        XCTAssertEqual(FlatMenuLayout.origin(anchor: Point(100, 100), size: layout.size, in: bounds), Point(100, 100))
        let flipped = FlatMenuLayout.origin(anchor: Point(790, 100), size: layout.size, in: bounds)
        XCTAssertLessThan(flipped.x + layout.size.width, 800, "opens to the left when it would overflow")
        let up = FlatMenuLayout.origin(anchor: Point(100, 590), size: layout.size, in: bounds)
        XCTAssertLessThan(up.y + layout.size.height, 600, "and moves up at the bottom edge")
        XCTAssertEqual(layout.row(at: Point(20, layout.rows[1].midY)), 1)
        XCTAssertNil(layout.row(at: Point(2, 2)))
    }

    @MainActor func testAMenuClosesOnAnOutsideClickAndEscAndGivesTheKeyboardBack() async {
        let window = ConsoleTestEnv.headlessWindow(500, 400)
        let anchor = TextField(frame: Rect(10, 10, 100, 24))
        window.rootView.addSubview(anchor)
        window.makeFirstResponder(anchor)
        let log = CallLog()
        let host = FlatMenuHost.present([.item("One") { log.add("one") }, .submenu("Sub", [.item("Inner") { log.add("inner") }]), .item("Off", enabled: false) { log.add("off") }],
                                        at: Point(100, 100), in: window)
        XCTAssertTrue(host.isOpen)
        XCTAssertTrue(window.firstResponder === host, "the menu has the keyboard while it is open")
        // Keys: down, down opens nothing; right opens the submenu; return runs its first item.
        window.dispatchKeyDown(KeyEvent(keyCode: Key.down))
        window.dispatchKeyDown(KeyEvent(keyCode: Key.down))
        window.dispatchKeyDown(KeyEvent(keyCode: Key.right))
        XCTAssertEqual(host.openTitles.count, 2)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.return))
        XCTAssertEqual(log.lines, ["inner"])
        XCTAssertNil(FlatMenuHost.current(in: window))
        XCTAssertTrue(window.firstResponder === anchor, "and the keyboard goes back to whoever had it")
        // A disabled row does nothing; an outside click closes; Esc closes.
        let h2 = FlatMenuHost.present([.item("Off", enabled: false) { log.add("off") }, .item("On") { log.add("on") }], at: Point(100, 100), in: window)
        let off = h2.center(ofRow: 0)!
        window.dispatchMouseDown(at: off); window.dispatchMouseUp(at: off)
        XCTAssertTrue(h2.isOpen)
        XCTAssertFalse(log.lines.contains("off"))
        window.dispatchMouseDown(at: Point(5, 390)); window.dispatchMouseUp(at: Point(5, 390))
        XCTAssertNil(FlatMenuHost.current(in: window))
        FlatMenuHost.present([.item("On") { log.add("on") }], at: Point(100, 100), in: window)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.escape))
        XCTAssertNil(FlatMenuHost.current(in: window))
        XCTAssertFalse(log.lines.contains("on"))
    }

    @MainActor func testStageOnTopOfTheCrateInBrowseMode() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = CrateScenario.model(in: box)
        model.crateBrowseState = .browse
        let window = ConsoleTestEnv.headlessWindow(1440, 1000)
        let stage = WaveformStageView(model: model)
        let crate = CrateView(model: model)
        window.rootView.addSubview(stage)
        window.rootView.addSubview(crate)
        stage.frame = Rect(14, 14, 1412, 140)
        crate.frame = Rect(14, 220, 1412, 770)
        for lane in [stage.laneA, stage.laneB] { lane.strip.runsSynchronously = true }
        for o in [stage.overviewA, stage.overviewB] { o.image.runsSynchronously = true }
        crate.centre.table.miniWaveformProvider.runsSynchronously = true
        crate.centre.table.miniWaveformProvider.configure(source: CrateScenario.miniSource(for: box), graphics: ConsoleTestEnv.graphics)
        window.rootView.layoutIfNeeded()
        crate.refresh()
        stage.refreshInputs()
        XCTAssertEqual(stage.currentMetrics()?.laneHeight, 46, "Browse keeps the standard stage on top")
        _ = window.renderToBitmap()
        XCTAssertNotNil(window.writeScreenshot("browse-stage-on-top"))
    }
}
