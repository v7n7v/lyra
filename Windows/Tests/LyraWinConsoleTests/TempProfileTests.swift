import XCTest
import LyraCore
import LyraWinUI
@testable import LyraWinAppModel
@testable import LyraWinConsole

final class TempProfileTests: XCTestCase {
    @MainActor func testWhereTheCPUGoes() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let model = StageScenario.model(in: box, secondsA: 600, secondsB: 600)
        model.crateBrowseState = .collapsed
        for variant in ["all", "noLanes", "noOverviews", "laneAOnly", "empty"] {
            guard let window = Window(graphics: Application.shared.graphics, title: "p", size: Size(1440, 1100)) else { throw XCTSkip("no window") }
            let stage = WaveformStageView(model: model)
            window.rootView.addSubview(stage)
            stage.frame = Rect(14, 14, 1412, 244)
            stage.layoutOverride = .expanded
            window.rootView.layoutIfNeeded()
            stage.refreshInputs()
            switch variant {
            case "noLanes": stage.laneA.isHidden = true; stage.laneB.isHidden = true
            case "noOverviews": stage.overviewA.isHidden = true; stage.overviewB.isHidden = true
            case "laneAOnly": stage.laneB.isHidden = true; stage.overviewA.isHidden = true; stage.overviewB.isHidden = true
            case "empty": stage.isHidden = true; window.continuousFrames = true
            default: break
            }
            window.show()
            let start = monotonicSeconds()
            window.onFrame = { _ in
                let t = monotonicSeconds() - start
                model.telemetry.updatePlayhead(deck: .a, currentTime: 100 + t, duration: 600)
                model.telemetry.updatePlayhead(deck: .b, currentTime: 20 + t, duration: 600)
                if variant != "empty" { window.setNeedsDisplay() }
            }
            let warm = monotonicSeconds() + 1.5
            while monotonicSeconds() < warm { Application.shared.pump(timeoutMilliseconds: 8) }
            window.resetStats()
            let cpu0 = processCPUSeconds(), wall0 = monotonicSeconds()
            while monotonicSeconds() - wall0 < 3 { Application.shared.pump(timeoutMilliseconds: 8) }
            let cpu = processCPUSeconds() - cpu0, wall = monotonicSeconds() - wall0
            print(String(format: "PROFILE %@: %d frames, %.1f%% CPU, %.3f ms/frame in loop", variant, window.stats.frames, cpu / wall * 100, window.stats.averageDrawMilliseconds))
            window.close()
        }
    }
}
