import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole


final class WaveformStageTests: XCTestCase {
    // MARK: Tile cache

    @MainActor private func makeStrip(_ counter: CallCounter) -> WaveformTileStrip {
        let strip = WaveformTileStrip(rasterize: { request, data in
            counter.bump()
            return WaveformTileRasterizer().bitmap(for: request, data: data)
        })
        strip.runsSynchronously = true
        return strip
    }

    private func layout(visible: Double = 16, width: Double = 800) -> WaveformTileLayout {
        WaveformTileLayout(widthPoints: width, visibleSeconds: visible, scale: 1)
    }

    @MainActor func testTilesAreRasterizedOnceAndBlittedWhileScrolling() async {
        let g = ConsoleTestEnv.graphics
        let counter = CallCounter()
        let strip = makeStrip(counter)
        let data = TestWaveforms.data(seconds: 120)
        strip.setData(data)
        strip.configure(layout: layout(), heightPixels: 92, style: .rgb, tint: .deckA, graphics: g, time: 40)
        strip.update(time: 40)
        let first = strip.readyTiles
        XCTAssertFalse(first.isEmpty)
        XCTAssertEqual(counter.value, first.count, "every wanted tile was rasterized exactly once")
        XCTAssertEqual(strip.uploadedTiles, first.count)
        // Scrolling a little (same tile window) is only placement: no new raster work, no uploads.
        for step in 1...50 { strip.update(time: 40 + Double(step) * 0.016) }
        XCTAssertEqual(counter.value, first.count)
        XCTAssertEqual(strip.uploadedTiles, first.count)
        // Scrolling on brings new tiles and releases the ones that left (the window stays bounded).
        let tileSeconds = layout().tileSeconds
        strip.update(time: 40 + tileSeconds * 6)
        XCTAssertGreaterThan(counter.value, first.count)
        XCTAssertLessThanOrEqual(strip.current.count, 8)
        XCTAssertTrue(strip.readyTiles.allSatisfy { !first.contains($0) || abs($0 - strip.layout!.tileIndex(containing: 40 + tileSeconds * 6)) <= 3 })
    }

    @MainActor func testAChangeOfZoomStyleOrTintStartsANewEpochAndKeepsTheOldTilesUntilCovered() async {
        let g = ConsoleTestEnv.graphics
        let counter = CallCounter()
        let strip = makeStrip(counter)
        strip.setData(TestWaveforms.data(seconds: 120))
        strip.configure(layout: layout(), heightPixels: 92, style: .rgb, tint: .deckA, graphics: g, time: 40)
        strip.update(time: 40)
        let e0 = strip.epoch
        let n0 = counter.value
        // The same geometry again: no new epoch, no work.
        strip.configure(layout: layout(), heightPixels: 92, style: .rgb, tint: .deckA, graphics: g, time: 40)
        XCTAssertEqual(strip.epoch, e0)
        XCTAssertEqual(counter.value, n0)
        // Zoom: a different quantised resolution.
        strip.configure(layout: layout(visible: 8), heightPixels: 92, style: .rgb, tint: .deckA, graphics: g)
        XCTAssertNotEqual(strip.epoch?.zoomStep, e0?.zoomStep)
        XCTAssertGreaterThan(counter.value, n0)
        XCTAssertEqual(strip.staleCount, 0, "the new tiles cover the lane, so the old ones are dropped")
        // Style and tint and height each change the pixels.
        let n1 = counter.value
        strip.configure(layout: layout(visible: 8), heightPixels: 92, style: .threeBand, tint: .deckA, graphics: g)
        XCTAssertGreaterThan(counter.value, n1)
        let n2 = counter.value
        strip.configure(layout: layout(visible: 8), heightPixels: 92, style: .threeBand, tint: .deckB, graphics: g)
        XCTAssertGreaterThan(counter.value, n2)
        let n3 = counter.value
        strip.configure(layout: layout(visible: 8), heightPixels: 46, style: .threeBand, tint: .deckB, graphics: g)
        XCTAssertGreaterThan(counter.value, n3)
    }

    @MainActor func testAGrowingWaveformRedoesOnlyTheTilesAfterTheChange() async {
        let g = ConsoleTestEnv.graphics
        let counter = CallCounter()
        let strip = makeStrip(counter)
        let cps = WaveformData.columnsPerSecond
        let base = TestWaveforms.data(seconds: 60)
        strip.setData(base)
        strip.configure(layout: layout(), heightPixels: 46, style: .rgb, tint: .deckA, graphics: g, time: 30)
        strip.update(time: 30)
        let before = counter.value
        // A stream being learned: the same columns plus more at the end.
        var columns = (0..<base.columnCount).map { base.levels[0].column(at: $0) }
        columns += (0..<Int(10 * cps)).map { _ in WaveformColumn(lowPeak: 200, lowRMS: 150, midPeak: 100, midRMS: 80, highPeak: 60, highRMS: 40, peak: 220, rms: 120) }
        strip.setData(WaveformData(duration: 70, columns: columns))
        XCTAssertEqual(counter.value, before + 1, "only the tile that holds the first new column is redone; the ones before it are untouched")
        // Identical content in new storage costs nothing either.
        strip.setData(WaveformData(duration: 70, columns: columns))
        XCTAssertEqual(counter.value, before + 1)
    }

    @MainActor func testADeviceLossRebuildsTheTiles() async {
        let g = Graphics(forceWARP: true)!
        let counter = CallCounter()
        let strip = makeStrip(counter)
        strip.setData(TestWaveforms.data(seconds: 60))
        strip.configure(layout: layout(), heightPixels: 46, style: .rgb, tint: .deckA, graphics: g, time: 30)
        strip.update(time: 30)
        let n = counter.value
        XCTAssertTrue(g.simulateDeviceLoss())
        strip.deviceDidReset(graphics: g)
        XCTAssertGreaterThan(counter.value, n)
        XCTAssertTrue(strip.readyTiles.count > 0)
        XCTAssertEqual(strip.epoch?.gpuEpoch, g.epoch)
    }

    @MainActor func testTilesLandOnTheGPUWithTheRasterizersPixels() async {
        let g = ConsoleTestEnv.graphics
        let strip = makeStrip(CallCounter())
        strip.setData(TestWaveforms.data(seconds: 60))
        strip.configure(layout: layout(), heightPixels: 46, style: .rgb, tint: .deckA, graphics: g, time: 30)
        strip.update(time: 30)
        let target = GPUBitmap(graphics: g, size: Size(800, 46), scale: 1)!
        target.render(clear: Color(0, 0, 0)) { c in strip.draw(in: c, time: 30, laneHeight: 46) }
        let px = target.readPixels()!
        var lit = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i] > 20 || px[i + 1] > 20 || px[i + 2] > 20 { lit += 1 }
        XCTAssertGreaterThan(lit, 800 * 46 / 10, "the strip drew waveform pixels")
        XCTAssertLessThan(strip.gpuBytes, 64 * 1024 * 1024)
    }

    // MARK: Grid layer

    @MainActor func testTheGridBitmapIsDrawnOncePerCoverNotPerFrame() async {
        let g = ConsoleTestEnv.graphics
        let layer = StageGridLayer()
        let grid = BeatGrid(bpm: 128, firstBeatSeconds: 0.2, beatsPerBar: 4, downbeatPhase: 0, confidence: 0.9)
        func key(visible: Double = 15, bars: Bool = true) -> StageGridKey {
            StageGridKey(width: 800, height: 46, scale: 1, visibleSongSeconds: visible, grid: grid, phrases: nil, duration: 200,
                         showBarNumbers: bars, gpuEpoch: g.epoch)
        }
        XCTAssertTrue(layer.prepare(graphics: g, key: key(), time: 60, hasUsableWaveform: true))
        XCTAssertGreaterThan(layer.lineCount, 20)
        for step in 0..<600 { XCTAssertFalse(layer.prepare(graphics: g, key: key(), time: 60 + Double(step) * 0.01, hasUsableWaveform: true)) }
        XCTAssertEqual(layer.renderCount, 1, "six seconds of scrolling cost nothing")
        // Far enough along: the bitmap is made again around the new playhead.
        XCTAssertTrue(layer.prepare(graphics: g, key: key(), time: 60 + 30, hasUsableWaveform: true))
        XCTAssertEqual(layer.renderCount, 2)
        // A zoom or the bar-number setting changes the key: drawn again.
        XCTAssertTrue(layer.prepare(graphics: g, key: key(visible: 7.5), time: 90, hasUsableWaveform: true))
        XCTAssertTrue(layer.prepare(graphics: g, key: key(visible: 7.5, bars: false), time: 90, hasUsableWaveform: true))
        XCTAssertEqual(layer.renderCount, 4)
    }

    @MainActor func testBarNumbersAreSpacedSoTheyNeverCrowd() async {
        XCTAssertEqual(StageLineStyle.labelStride(barPoints: 120), 1)
        XCTAssertEqual(StageLineStyle.labelStride(barPoints: 20), 2)
        XCTAssertEqual(StageLineStyle.labelStride(barPoints: 9), 4)
        XCTAssertEqual(StageLineStyle.labelStride(barPoints: 0.5), 16)
    }

    // MARK: Lane: playhead mapping, zoom, interaction

    @MainActor private func laneFixture(local: Bool = true) -> (StageLaneView, Window, CallLog) {
        let box = ConsoleSandbox()
        defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        let window = ConsoleTestEnv.headlessWindow(900, 200)
        let lane = StageLaneView(deck: .a)
        window.rootView.addSubview(lane)
        lane.frame = Rect(0, 0, 800, 92)
        lane.strip.runsSynchronously = true
        var input = model.stageLaneInput(.a, zoom: .bars8, reference: .some(128))
        input.isLocal = local
        input.isPlaying = false
        let log = CallLog()
        var actions = StageLaneActions()
        actions.seek = { log.add("seek \(String(format: "%.2f", $0))") }
        actions.setZoom = { log.add("zoom \($0.map { String($0.rawValue) } ?? "nil")") }
        actions.setMixPoint = { role, s in log.add("mix \(role == .outgoing ? "out" : "in") \(String(format: "%.3f", s))") }
        actions.setHotCue = { slot, s in log.add("cue \(slot) \(String(format: "%.2f", s))") }
        actions.hover = { log.add("hover \($0 ?? "-")") }
        lane.apply(input, label: model.stageLaneLabel(.a, input: input, dense: false), actions: actions)
        lane.fallbackTime = 100
        lane.prepare(graphics: ConsoleTestEnv.graphics, scale: 1)
        return (lane, window, log)
    }

    @MainActor func testThePlayheadIsInTheMiddleAndTimeMapsLinearly() async {
        let (lane, _, _) = laneFixture()
        XCTAssertEqual(lane.time, 100, accuracy: 1e-6)
        XCTAssertEqual(lane.timeAt(x: 400), 100, accuracy: 1e-6)
        let visible = lane.input.visibleSongSeconds
        XCTAssertEqual(visible, 15, accuracy: 0.01, "8 bars at 128 BPM")
        XCTAssertEqual(lane.timeAt(x: 800), 100 + visible / 2, accuracy: 1e-6)
        XCTAssertEqual(lane.timeAt(x: 0), 100 - visible / 2, accuracy: 1e-6)
        XCTAssertEqual(lane.laneX(100 + visible / 4), 600, accuracy: 1e-6)
        // laneX and timeAt are inverses.
        for x in stride(from: 0.0, through: 800, by: 100) { XCTAssertEqual(lane.laneX(lane.timeAt(x: x)), x, accuracy: 1e-6) }
    }

    @MainActor func testTheWheelZoomsInOneStepPerNotchWithTheRateLimit() async {
        let (lane, window, log) = laneFixture()
        window.dispatchScroll(at: Point(400, 40), dx: 0, dy: 1)
        XCTAssertEqual(log.lines.filter { $0.hasPrefix("zoom") }, ["zoom 4"], "wheel up: 8 bars in to 4")
        // A fling inside 0.14 s does not run through every level.
        window.dispatchScroll(at: Point(400, 40), dx: 0, dy: 1)
        window.dispatchScroll(at: Point(400, 40), dx: 0, dy: 1)
        XCTAssertEqual(log.lines.filter { $0.hasPrefix("zoom") }.count, 1)
        try? await Task.sleep(nanoseconds: 170_000_000)
        window.dispatchScroll(at: Point(400, 40), dx: 0, dy: -1)
        XCTAssertEqual(log.lines.filter { $0.hasPrefix("zoom") }.last, "zoom 16", "wheel down: 8 bars out to 16")
    }

    @MainActor func testPinchAsCtrlWheelAndDoubleClickReset() async {
        let (lane, window, log) = laneFixture()
        window.dispatchScroll(at: Point(400, 40), dx: 0, dy: 1, modifiers: [.control])
        XCTAssertEqual(log.lines.last, "zoom 4")
        window.dispatchMouseDown(at: Point(400, 40), clicks: 2)
        window.dispatchMouseUp(at: Point(400, 40))
        XCTAssertTrue(log.lines.contains("zoom nil"), "double-click resets to the default zoom")
        XCTAssertNil(lane.drag)
    }

    @MainActor func testZoomStopsAtTheEnds() async {
        XCTAssertEqual(WaveformZoom.bars2.stepped(by: 5), .bars2)
        XCTAssertEqual(WaveformZoom.bars16.stepped(by: -5), .bars16)
        XCTAssertEqual(WaveformZoom.bars8.stepped(by: 1), .bars4)
        XCTAssertEqual(WaveformZoom.bars8.stepped(by: -1), .bars16)
    }

    @MainActor func testDraggingALocalLaneSeeksWithThePointerAndAStreamSeeksOnRelease() async {
        let (lane, window, log) = laneFixture(local: true)
        window.dispatchMouseDown(at: Point(400, 40))
        window.dispatchMouseMove(at: Point(396, 40))                       // past the 2 dp threshold: the grab is taken here
        window.dispatchMouseMove(at: Point(300, 40))                       // 100 points left: the song moves forward
        XCTAssertNotNil(lane.drag)
        XCTAssertTrue(log.lines.contains { $0.hasPrefix("seek") })
        window.dispatchMouseUp(at: Point(300, 40))
        let last = log.lines.last { $0.hasPrefix("seek") }!
        let target = Double(last.dropFirst(5))!
        XCTAssertEqual(target, 100 + 96 / 800 * 15, accuracy: 0.2, "the time that was under the pointer stays under it")
        XCTAssertNil(lane.drag)

        let (_, window2, log2) = laneFixture(local: false)
        window2.dispatchMouseDown(at: Point(400, 40))
        window2.dispatchMouseMove(at: Point(300, 40))
        XCTAssertFalse(log2.lines.contains { $0.hasPrefix("seek") }, "a stream does not seek while dragging")
        window2.dispatchMouseUp(at: Point(300, 40))
        XCTAssertEqual(log2.lines.filter { $0.hasPrefix("seek") }.count, 1)
    }

    @MainActor func testTheMixWindowEdgeSnapsToABarAndAltMovesItFreely() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        let window = ConsoleTestEnv.headlessWindow(900, 200)
        let lane = StageLaneView(deck: .a)
        window.rootView.addSubview(lane)
        lane.frame = Rect(0, 0, 800, 92)
        lane.strip.runsSynchronously = true
        var input = model.stageLaneInput(.a, zoom: .bars8, reference: .some(128))
        input.isLocal = true
        input.isPlaying = false
        input.mixWindows = [LaneMixWindow(role: .outgoing, source: .userPoint, startSeconds: 104, endSeconds: 119, lengthBars: 8)]
        let log = CallLog()
        var actions = StageLaneActions()
        actions.setMixPoint = { role, s in log.add("mix \(role == .outgoing ? "out" : "in") \(String(format: "%.3f", s))") }
        lane.apply(input, label: model.stageLaneLabel(.a, input: input, dense: false), actions: actions)
        lane.fallbackTime = 100
        lane.prepare(graphics: ConsoleTestEnv.graphics, scale: 1)
        let edgeX = lane.laneX(104)
        XCTAssertNotNil(lane.mixEdge(atX: edgeX + 7), "8 dp hit zone")
        XCTAssertNil(lane.mixEdge(atX: edgeX + 12))
        XCTAssertEqual(lane.cursor, .hand)
        window.dispatchMouseMove(at: Point(edgeX, 40))
        XCTAssertEqual(lane.cursor, .resizeHorizontal)
        // Drag to an arbitrary place: the bar line is chosen.
        window.dispatchMouseDown(at: Point(edgeX, 40))
        window.dispatchMouseMove(at: Point(edgeX + 150, 40))
        window.dispatchMouseUp(at: Point(edgeX + 150, 40))
        let snapped = Double(log.lines.last!.split(separator: " ").last!)!
        let grid = input.grid!
        let barSeconds = grid.secondsPerBeat * Double(grid.beatsPerBar)
        let bars = (snapped - grid.time(ofBeat: Double(grid.downbeatPhase))) / barSeconds
        XCTAssertEqual(bars, bars.rounded(), accuracy: 1e-6, "on a bar line")
        // Alt: free. (The dropped edge stays where it was dropped until the stored point comes back.)
        let droppedX = lane.laneX(snapped)
        window.dispatchMouseDown(at: Point(droppedX, 40))
        window.dispatchMouseMove(at: Point(droppedX + 61, 40), modifiers: [.alt])
        window.dispatchMouseUp(at: Point(droppedX + 61, 40), modifiers: [.alt])
        let free = Double(log.lines.last!.split(separator: " ").last!)!
        XCTAssertEqual(free, lane.timeAt(x: droppedX + 61), accuracy: 0.05)
        XCTAssertNotEqual(free, snapped, accuracy: 0.001)
    }

    @MainActor func testHoverReadoutAndTheRightClickMenu() async {
        let (lane, window, log) = laneFixture()
        window.dispatchMouseMove(at: Point(400, 40))
        XCTAssertEqual(lane.hoverText, WaveformStageMath.hoverReadout(seconds: 100, grid: lane.input.grid))
        XCTAssertTrue(log.lines.last!.hasPrefix("hover 1:40"))
        window.dispatchMouseDown(at: Point(400, 40), button: .right)
        window.dispatchMouseUp(at: Point(400, 40), button: .right)
        let menu = FlatMenuHost.current(in: window)
        XCTAssertNotNil(menu)
        let titles = menu?.openTitles.first ?? []
        XCTAssertTrue(titles[0].hasPrefix("At 1:40 · bar "), titles[0])
        XCTAssertEqual(Array(titles.dropFirst().filter { !$0.isEmpty }),
                       ["Set hot cue here", "Set mix-out here", "Set mix-in here", "Zoom", "Waveform style", "Show bar numbers", "Show AI DJ mix window"])
        // Choose "Set mix-out here".
        let row = titles.firstIndex(of: "Set mix-out here")!
        let p = menu!.center(ofRow: row)!
        window.dispatchMouseMove(at: p)
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
        XCTAssertTrue(log.lines.contains { $0.hasPrefix("mix out 100.") }, "(log.lines)")
        XCTAssertNil(FlatMenuHost.current(in: window), "choosing closes the menu")
    }

    @MainActor func testDroppingACrateSongOnALaneLoadsThatDeck() async {
        let (lane, _, _) = laneFixture()
        let dropped = CallLog()
        lane.onDrop = { drag in dropped.add(drag.title) }
        let payload = CrateDragPayload(track: CrateTrackDrag(source: .local(path: "C:\\Music\\a.mp3"), title: "Tizita", artist: "X"))
        XCTAssertTrue(lane.crateDragUpdate(payload, at: Point(10, 10)))
        XCTAssertTrue(lane.isDropTargeted)
        XCTAssertTrue(lane.crateDragDrop(payload, at: Point(10, 10)))
        XCTAssertFalse(lane.isDropTargeted)
        XCTAssertEqual(dropped.lines, ["Tizita"])
        XCTAssertTrue(lane.crateDragUpdate(payload, at: Point(10, 10)))
        lane.crateDragExit()
        XCTAssertFalse(lane.isDropTargeted)
    }

    // MARK: Overview

    @MainActor func testTheOverviewScrubsLikeTheDeckProgressBar() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        let window = ConsoleTestEnv.headlessWindow(900, 100)
        let overview = StageOverviewView(deck: .a)
        window.rootView.addSubview(overview)
        overview.frame = Rect(0, 0, 800, 24)
        overview.image.runsSynchronously = true
        overview.apply(model.stageOverviewInput(.a))
        let log = CallLog()
        overview.onSeek = { log.add("seek \(String(format: "%.2f", $0))") }
        window.dispatchMouseDown(at: Point(200, 10))
        XCTAssertEqual(overview.seekingFraction ?? -1, 0.25, accuracy: 1e-6)
        XCTAssertTrue(log.lines.isEmpty, "nothing is sent until the pointer is released")
        window.dispatchMouseMove(at: Point(400, 10))
        window.dispatchMouseUp(at: Point(400, 10))
        XCTAssertEqual(log.lines, ["seek 100.00"], "half of 200 s")
        // A drag past the end clamps to the end.
        window.dispatchMouseDown(at: Point(790, 10))
        window.dispatchMouseMove(at: Point(5000, 10))
        window.dispatchMouseUp(at: Point(5000, 10))
        XCTAssertEqual(log.lines.last, "seek 200.00")
        // Prepare makes the image and marks the playhead.
        overview.fallbackTime = 114.5
        overview.prepare(graphics: ConsoleTestEnv.graphics, scale: 1)
        XCTAssertNotNil(overview.image.bitmap)
        XCTAssertEqual(overview.playheadFraction, 114.5 / 200, accuracy: 0.01)
    }

    // MARK: Stage layout

    @MainActor func testTheStageChoosesItsSizeFromTheWindowAndTheCrateState() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.crateBrowseState = .collapsed
        func metrics(_ h: Double, _ w: Double = 1440, stageHeight: Double = 600) -> WaveformStageMath.Metrics? {
            let (window, stage) = StageScenario.stageWindow(model, width: w, height: h, stageHeight: stageHeight)
            _ = window
            return stage.currentMetrics()
        }
        XCTAssertEqual(metrics(1100)?.laneHeight, 92, "expanded from 1060")
        XCTAssertEqual(metrics(1100)?.totalHeight, 244)
        XCTAssertEqual(metrics(950)?.laneHeight, 46, "standard from 920")
        XCTAssertEqual(metrics(950)?.totalHeight, 140)
        XCTAssertEqual(metrics(840, stageHeight: 100)?.showsLanes, true, "compact stage on a short window")
        XCTAssertNil(metrics(840, stageHeight: 20), "nothing when even 14 dp lanes do not fit")
        model.crateBrowseState = .browse
        XCTAssertEqual(metrics(1000)?.laneHeight, 46, "Browse keeps the standard stage on top")
        XCTAssertEqual(metrics(1000)?.showsOverviews, true)
        model.crateBrowseState = .full
        XCTAssertEqual(metrics(1000)?.showsLanes, false, "Full: overviews only")
        XCTAssertEqual(metrics(1000)?.totalHeight, 55)
        model.crateBrowseState = .browse
        XCTAssertEqual(metrics(840)?.showsLanes, false, "Browse on a short window is shown as Full")
        model.crateBrowseState = .collapsed
        model.isCompactMode = true
        XCTAssertNil(metrics(1000), "Compact Layout hides the stage")
    }

    @MainActor func testTheStageLaysTheLanesAndOverviewsOutByTheMetrics() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.crateBrowseState = .collapsed
        let (_, stage) = StageScenario.stageWindow(model, width: 1440, height: 950, stageHeight: 140)
        XCTAssertEqual(stage.laneA.frame, Rect(0, 0, 1412, 46))
        XCTAssertEqual(stage.laneB.frame, Rect(0, 49, 1412, 46))
        XCTAssertEqual(stage.overviewA.frame, Rect(0, 101, 1412, 18))
        XCTAssertEqual(stage.overviewB.frame, Rect(0, 122, 1412, 18))
    }

    @MainActor func testTheInputsFollowTheModelAndTheSettings() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        let (_, stage) = StageScenario.stageWindow(model)
        XCTAssertEqual(stage.laneA.input.style, .rgb, "RGB frequency colours are the default")
        model.setWaveformStyle(.simple)
        stage.refreshInputs()
        XCTAssertEqual(stage.laneA.input.style, .simple)
        XCTAssertEqual(stage.laneB.input.style, .simple)
        model.setWaveformZoom(.bars2)
        stage.refreshInputs()
        XCTAssertEqual(stage.laneA.input.zoom, .bars2)
        XCTAssertEqual(stage.laneA.input.visibleSongSeconds, 3.75, accuracy: 0.01, "2 bars at 128 BPM")
        model.updateWaveformSettings { $0.showBarNumbers = false }
        stage.refreshInputs()
        XCTAssertFalse(stage.laneA.input.showBarNumbers)
        XCTAssertEqual(stage.laneA.label.summary, "A · Flying Temple · 128.0 BPM · 1B")
    }

    @MainActor func testTheModelPublishesReachTheStageWithoutAPerFrameRebuild() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        let (_, stage) = StageScenario.stageWindow(model)
        model.setWaveformStyle(.threeBand)
        await pumpUntil(2, "the coalesced refresh") { stage.laneA.input.style == .threeBand }
    }
}

final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return items }
    func add(_ s: String) { lock.lock(); items.append(s); lock.unlock() }
}
