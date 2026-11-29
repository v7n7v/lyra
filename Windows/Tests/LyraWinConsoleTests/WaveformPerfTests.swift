import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// What the stage costs while two decks scroll: the work per frame, measured, and the rules that keep it small (the static
/// snapshot is never re-rendered, tiles are not rasterized again, the grid bitmap is made once per cover).
final class WaveformPerfTests: XCTestCase {
    /// Two decks playing for `seconds` of wall time in a real (native) window, pumped like the app does. Returns the CPU
    /// seconds the process used, the wall seconds, the frames drawn and the stats of the window.
    @MainActor
    private func runPlaying(seconds: Double, expanded: Bool) async throws
        -> (cpu: Double, wall: Double, frames: Int, avgMs: Double, maxMs: Double, staticRenders: Int, stage: WaveformStageView, tiles: Int)? {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box, secondsA: 600, secondsB: 600)
        model.crateBrowseState = .collapsed
        guard let window = Window(graphics: Application.shared.graphics, title: "Lyra stage perf", size: Size(1440, expanded ? 1100 : 950)) else { return nil }
        let stage = WaveformStageView(model: model)
        window.rootView.addSubview(stage)
        stage.frame = Rect(14, 14, 1412, expanded ? 244 : 140)
        stage.layoutOverride = expanded ? .expanded : .standard
        window.rootView.layoutIfNeeded()
        stage.refreshInputs()
        window.show()
        // The engine reports the playhead about 30 times a second (telemetry is not published; the lanes read it per frame).
        let start = monotonicSeconds()
        var lastReport = 0.0
        window.onFrame = { _ in
            let t = monotonicSeconds() - start
            if t - lastReport >= 1.0 / 30 {
                lastReport = t
                model.telemetry.updatePlayhead(deck: .a, currentTime: 100 + t, duration: 600)
                model.telemetry.updatePlayhead(deck: .b, currentTime: 20 + t, duration: 600)
            }
        }
        // Warm up: the first frames make the tiles, the grid bitmaps and the overview images.
        let warmEnd = monotonicSeconds() + 1.0
        while monotonicSeconds() < warmEnd { Application.shared.pump(timeoutMilliseconds: 8) }
        window.resetStats()
        let staticBefore = window.staticRenderCount
        let tilesBefore = stage.laneA.strip.rasterizedTiles + stage.laneB.strip.rasterizedTiles
        let cpu0 = processCPUSeconds(), wall0 = monotonicSeconds()
        while monotonicSeconds() - wall0 < seconds { Application.shared.pump(timeoutMilliseconds: 8) }
        let cpu = processCPUSeconds() - cpu0, wall = monotonicSeconds() - wall0
        let stats = window.stats
        let tiles = stage.laneA.strip.rasterizedTiles + stage.laneB.strip.rasterizedTiles - tilesBefore
        let staticRenders = window.staticRenderCount - staticBefore
        window.close()
        return (cpu, wall, stats.frames, stats.averageDrawMilliseconds, stats.maxDrawSeconds * 1000, staticRenders, stage, tiles)
    }

    /// An empty window drawing continuously: what the frame loop and the swap chain cost with nothing in them.
    @MainActor private func runBaseline(seconds: Double, height: Double) -> (cpu: Double, wall: Double, frames: Int)? {
        guard let window = Window(graphics: Application.shared.graphics, title: "Lyra baseline", size: Size(1440, height)) else { return nil }
        window.continuousFrames = true
        window.show()
        let warm = monotonicSeconds() + 1.0
        while monotonicSeconds() < warm { Application.shared.pump(timeoutMilliseconds: 8) }
        window.resetStats()
        let cpu0 = processCPUSeconds(), wall0 = monotonicSeconds()
        while monotonicSeconds() - wall0 < seconds { Application.shared.pump(timeoutMilliseconds: 8) }
        let r = (processCPUSeconds() - cpu0, monotonicSeconds() - wall0, window.stats.frames)
        window.close()
        return r
    }

    @MainActor func testTwoScrollingDecksCostLittlePerFrameAndNeverRedrawStaticContent() async throws {
        guard let r = try await runPlaying(seconds: 4, expanded: true) else { throw XCTSkip("no native window in this session") }
        let base = runBaseline(seconds: 4, height: 1100)
        let cpuPercent = r.cpu / r.wall * 100
        let basePercent = base.map { $0.cpu / $0.wall * 100 } ?? 0
        let device = Application.shared.graphics.isWARP ? "WARP (software rasterizer: GPU work runs on the CPU)" : "hardware GPU"
        let extraMs = base.map { b in (r.cpu / Double(max(1, r.frames)) - b.cpu / Double(max(1, b.frames))) * 1000 } ?? 0
        let line = String(format: "STAGE PERF [%@, debug build] (expanded, two decks playing): %d frames in %.1f s = %.0f fps, %.3f ms in the window's frame loop per frame (max %.2f ms), process CPU %.1f %% of one core (an empty window drawing every frame: %.1f %%; the stage adds %.2f ms of process CPU per frame), static re-renders %d, tiles rasterized %d, grid bitmaps A/B %d/%d",
                          device, r.frames, r.wall, Double(r.frames) / r.wall, r.avgMs, r.maxMs, cpuPercent, basePercent, extraMs,
                          r.staticRenders, r.tiles, r.stage.laneA.grid.renderCount, r.stage.laneB.grid.renderCount)
        print(line)
        if let dir = ProcessInfo.processInfo.environment["LYRA_SCREENSHOT_DIR"] {
            try? line.write(toFile: dir + "\\stage-perf.txt", atomically: true, encoding: .utf8)
        }
        XCTAssertGreaterThan(r.frames, 60, "the lanes keep frames coming while the decks play")
        XCTAssertEqual(r.staticRenders, 0, "scrolling never re-renders the static snapshot")
        // 4 s at 60 fps is 240 frames; a few tiles ahead of the playhead may be made as it crosses tile boundaries, never one per frame.
        XCTAssertLessThan(r.tiles, 24)
        XCTAssertLessThan(r.stage.laneA.grid.renderCount, 5, "the grid bitmap is made once per cover, not per frame")
    }

    @MainActor func testTheLaneStaysOnTheGPUWhenTheSongScrollsAcrossManyTiles() async {
        // Pure bookkeeping: scrolling 10 minutes of song through a lane rasterizes each tile once and holds a bounded set.
        let g = ConsoleTestEnv.graphics
        let counter = CallCounter()
        let strip = WaveformTileStrip(rasterize: { request, data in
            counter.bump()
            return WaveformTileRasterizer().bitmap(for: request, data: data)
        })
        strip.runsSynchronously = true
        strip.setData(TestWaveforms.data(seconds: 600))
        let layout = WaveformTileLayout(widthPoints: 1412, visibleSeconds: 15, scale: 1)
        strip.configure(layout: layout, heightPixels: 92, style: .rgb, tint: .deckA, graphics: g, time: 0)
        var maxResident = 0, maxBytes = 0
        var time = 0.0
        while time < 600 {
            strip.update(time: time)
            maxResident = max(maxResident, strip.current.count + strip.staleCount)
            maxBytes = max(maxBytes, strip.gpuBytes)
            time += 1.0 / 60
        }
        let tilesInSong = layout.tileIndex(containing: 600) + 1
        XCTAssertEqual(counter.value, tilesInSong, "every tile of the song was rasterized exactly once")
        XCTAssertLessThanOrEqual(maxResident, 12)
        XCTAssertLessThan(maxBytes, 4 * 1024 * 1024, "a lane holds a few MB of tiles (budget: 64 MB for both decks and the mini waveforms)")
    }

    @MainActor func testTheFrameWorkOfALaneInTheDynamicPassIsABoundedNumberOfBlits() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.crateBrowseState = .collapsed
        let (window, stage) = StageScenario.stageWindow(model, width: 1440, height: 1100, stageHeight: 244)
        stage.laneA.fallbackTime = 114.5
        _ = window.renderToBitmap()
        let t0 = monotonicSeconds()
        let frames = 120
        for i in 0..<frames {
            model.telemetry.updatePlayhead(deck: .a, currentTime: 114.5 + Double(i) / 60, duration: 200)
            model.telemetry.updatePlayhead(deck: .b, currentTime: 26.5 + Double(i) / 60, duration: 190)
            _ = window.renderToBitmap()
        }
        let perFrame = (monotonicSeconds() - t0) / Double(frames) * 1000
        print(String(format: "STAGE offscreen (WARP, debug build): %.2f ms per full-window frame including the readback-free bitmap target", perFrame))
        XCTAssertEqual(stage.laneA.grid.renderCount + stage.laneB.grid.renderCount, 2, "the grid bitmaps were made once each across 120 frames")
        XCTAssertEqual(stage.laneA.strip.rasterizedTiles <= 8, true)
    }
}
