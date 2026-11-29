import XCTest
import LyraWinUI
import LyraWinAppModel
import LyraCore
import LyraWinAudio
@testable import LyraWinConsole

/// Renders the panel and the overlays headlessly so they can be looked at. Nothing is written unless `LYRA_SHOT_DIR`
/// names a folder; the checks that matter are in the other test files.
@MainActor
final class OverlayScreenshotTests: XCTestCase {
    private func panelWindow(_ model: StudioViewModel, height: Double = 900) -> (Window, AIDJPanelView) {
        let window = OverlayEnv.window(520, height)
        let panel = AIDJPanelView(model: model)
        window.rootView.addSubview(panel)
        panel.frame = Rect(20, 20, 480, 860)
        return (window, panel)
    }

    func testPanelScreenshots() async throws {
        guard OverlayEnv.shotDirectory != nil else { throw XCTSkip("LYRA_SHOT_DIR not set") }
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = panelWindow(model)
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.shot(window, "aidj-setup-queue")

        model.updateAIDJSetup { $0.source = .pickForMe }
        panel.refresh()
        OverlayEnv.shot(window, "aidj-setup-pick")

        model.aiDJConnection = .failed("The key was refused (401).")
        panel.refresh()
        OverlayEnv.shot(window, "aidj-setup-failed")

        model.aiDJConnection = .ready(provider: "OpenRouter", model: "anthropic/claude-sonnet")
        panel.refresh()
        OverlayEnv.shot(window, "aidj-setup-ready")
    }

    func testLiveScreenshots() async throws {
        guard OverlayEnv.shotDirectory != nil else { throw XCTSkip("LYRA_SHOT_DIR not set") }
        let model = OverlayEnv.makeChosenModel()
        model.queue.addSampleSongs()
        let (window, panel) = panelWindow(model, height: 760)
        let strip = AIDJLiveStripView(model: model)
        window.rootView.addSubview(strip)
        strip.frame = Rect(20, 640, 480, 36)
        model.setAIDJ(on: true)
        model.aiDJPanel.isOpen = true
        model.aiDJPanel.tab = .live
        panel.refresh(); strip.refresh()
        OverlayEnv.shot(window, "aidj-live-queue")
        let wide = OverlayEnv.window(1300, 80)
        let strip2 = AIDJLiveStripView(model: model)
        wide.rootView.addSubview(strip2)
        strip2.frame = Rect(14, 20, 1272, 36)
        strip2.refresh()
        OverlayEnv.shot(wide, "aidj-live-strip")
        model.setAIDJ(on: false)
    }

    func testSettingsScreenshots() async throws {
        guard OverlayEnv.shotDirectory != nil else { throw XCTSkip("LYRA_SHOT_DIR not set") }
        let model = OverlayEnv.makeChosenModel()
        let window = OverlayEnv.window(900, 700)
        ConsoleOverlays.attach(to: window.rootView, model: model)
        model.outputDevices = [
            AudioDeviceInfoSample.make(1, "Speakers (Realtek Audio)"), AudioDeviceInfoSample.make(2, "Headphones (USB DAC)"),
            AudioDeviceInfoSample.make(3, "HDMI Output")
        ]
        model.showSettings = true
        await OverlayEnv.flush()
        guard let host = window.rootView.subviews.last as? ConsoleOverlayHost else { return XCTFail("no overlay host") }
        host.frame = window.rootView.bounds
        host.settings.refresh()
        for (i, name) in SettingsOverlayView.tabTitles.enumerated() {
            host.settings.select(i)
            OverlayEnv.shot(window, "settings-\(i)-\(name.lowercased().replacingOccurrences(of: " ", with: "-"))")
        }
    }

    func testFirstLaunchAndLearnScreenshots() async throws {
        guard OverlayEnv.shotDirectory != nil else { throw XCTSkip("LYRA_SHOT_DIR not set") }
        let model = OverlayEnv.makeModel()
        let window = OverlayEnv.window(1440, 900)
        let console = ConsoleRootView(model: model)
        window.rootView.addSubview(console)
        console.frame = window.rootView.bounds
        await OverlayEnv.flush()
        OverlayEnv.shot(window, "first-launch-choice")

        InterfaceModeChoiceView.choose(.advanced, model: model)
        await OverlayEnv.flush()
        OverlayEnv.shot(window, "tour-offer")
        model.tourOffer.decline()
        await OverlayEnv.flush()

        TutorialEntry.openPicker(model)
        await OverlayEnv.flush()
        OverlayEnv.shot(window, "learn-picker")
        model.tutorial.exit()

        // A spotlight needs a control to point at: stand one up where the header's AI DJ key will be, and walk a lesson
        // to a step that spotlights an AI DJ anchor.
        let target = Button("AI DJ", frame: Rect(330, 8, 160, 40))
        window.rootView.addSubview(target)
        model.tutorial.console = .advanced
        var picked: (TutorialLesson, Int, TutorialAnchor)?
        for lesson in model.tutorial.lessons(for: .advanced) {
            for (i, step) in lesson.steps.enumerated() where picked == nil {
                if let a = step.anchor, a == .aiDJHeaderKey || a == .aiDJSetup || a == .aiDJKey { picked = (lesson, i, a) }
            }
        }
        if picked == nil, let lesson = model.tutorial.lessons(for: .advanced).first(where: { $0.steps.contains { $0.anchor != nil } }),
           let i = lesson.steps.firstIndex(where: { $0.anchor != nil }) { picked = (lesson, i, lesson.steps[i].anchor!) }
        if let (lesson, index, anchor) = picked {
            ConsoleOverlays.anchors.register(anchor, view: target)
            model.tutorial.start(lessonID: lesson.id)
            for _ in 0..<index { model.tutorial.next() }
        }
        await OverlayEnv.flush()
        // Draw twice: the first draw lays the cut-out out, the second has it in place.
        OverlayEnv.render(window)
        OverlayEnv.shot(window, "learn-card")
        model.tutorial.exit()
    }

    func testLiteScreenshot() async throws {
        guard OverlayEnv.shotDirectory != nil else { throw XCTSkip("LYRA_SHOT_DIR not set") }
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        model.queue.addSampleSongs()
        let window = OverlayEnv.window(1440, 560)
        let lite = LiteConsoleView(model: model)
        window.rootView.addSubview(lite)
        lite.frame = Rect(14, 10, 1412, 540)
        OverlayEnv.shot(window, "lite-console")
    }
}

enum AudioDeviceInfoSample {
    @MainActor static func make(_ id: UInt32, _ name: String) -> AudioDeviceInfo {
        AudioDeviceInfo(id: id, uid: "sample-\(id)", name: name, outputChannels: 2, sampleRate: 48_000)
    }
}
