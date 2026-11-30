import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// Renders the stage headlessly with two loaded decks and writes PNGs (see `LYRA_SCREENSHOT_DIR`) to compare with
/// docs/mockups/waveforms.png. The assertions check the picture really has the owner's colours.

final class WaveformScreenshotTests: XCTestCase {
    private func pixel(_ b: (width: Int, height: Int, data: [UInt8]), _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
        let i = (y * b.width + x) * 4
        return (Int(b.data[i + 2]), Int(b.data[i + 1]), Int(b.data[i]))
    }

    @MainActor private func settle(_ stage: WaveformStageView, _ window: Window) {
        // Two prepare passes: the first configures and rasterizes (inline in tests), the second draws the grid around it.
        window.rootView.layoutIfNeeded()
        stage.refreshInputs()
        _ = window.renderToBitmap()
    }

    @MainActor func testExpandedStageInRGB() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.crateBrowseState = .collapsed
        let (window, stage) = StageScenario.stageWindow(model, width: 1440, height: 1100, stageHeight: 244)
        stage.laneA.fallbackTime = 114.5
        stage.laneB.fallbackTime = 26.5
        settle(stage, window)
        XCTAssertNotNil(window.writeScreenshot("waveforms-expanded-rgb"))
        let shot = window.pixelBuffer()!
        // Count dominant-hue pixels in lane A (y 20 ... 112): bass red, mids green, highs blue must all be present.
        var red = 0, green = 0, blue = 0
        for y in 22..<110 { for x in stride(from: 14, to: 1426, by: 1) {
            let p = pixel(shot, x, y)
            if p.r > 120, p.r > p.g * 2, p.r > p.b * 2 { red += 1 }
            if p.g > 100, p.g > p.r * 2, p.g > p.b { green += 1 }
            if p.b > 120, p.b > p.r * 2 { blue += 1 }
        } }
        XCTAssertGreaterThan(red, 500, "bass shows red")
        XCTAssertGreaterThan(green, 500, "mids show green")
        XCTAssertGreaterThan(blue, 50, "highs show blue")
        // The playhead is a white 2 dp line in the middle of the lane.
        let mid = 14 + 706
        XCTAssertGreaterThan(pixel(shot, mid, 60).r, 230)
    }

    @MainActor func testStandardStageSimpleAndThreeBand() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.crateBrowseState = .collapsed
        for (style, name) in [(WaveformStyle.simple, "simple"), (.threeBand, "3band")] {
            model.setWaveformStyle(style)
            let (window, stage) = StageScenario.stageWindow(model, width: 1440, height: 950, stageHeight: 140)
            stage.laneA.fallbackTime = 114.5
            stage.laneB.fallbackTime = 26.5
            settle(stage, window)
            XCTAssertNotNil(window.writeScreenshot("waveforms-standard-" + name))
        }
    }

    @MainActor func testCompactStageAndTheCrateStatesAbove() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.crateBrowseState = .collapsed
        var (window, stage) = StageScenario.stageWindow(model, width: 1320, height: 840, stageHeight: 100)
        settle(stage, window)
        XCTAssertNotNil(window.writeScreenshot("waveforms-compact"))
        model.crateBrowseState = .full
        (window, stage) = StageScenario.stageWindow(model, width: 1320, height: 840, stageHeight: 60)
        settle(stage, window)
        XCTAssertNotNil(window.writeScreenshot("waveforms-full-overviews"))
    }

    @MainActor func testMixWindowCuesAndTagsDrawOnTheLanes() async {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box)
        model.crateBrowseState = .collapsed
        let (window, stage) = StageScenario.stageWindow(model, width: 1440, height: 1100, stageHeight: 244)
        // (The stage's observers recompute the plan from the Autopilot when it appears; set the plan after that.)
        model.waveformStage.planWindows = [
            .a: LaneMixWindow(role: .outgoing, source: .plan, startSeconds: 122, endSeconds: 137, lengthBars: 8),
            .b: LaneMixWindow(role: .incoming, source: .plan, startSeconds: 0, endSeconds: 28, lengthBars: 8)
        ]
        stage.refreshInputs()
        stage.laneA.fallbackTime = 114.5
        stage.laneB.fallbackTime = 26.5
        settle(stage, window)
        XCTAssertEqual(stage.laneA.input.mixWindows.count, 1)
        XCTAssertNotNil(window.writeScreenshot("waveforms-mixwindow"))
    }
}
