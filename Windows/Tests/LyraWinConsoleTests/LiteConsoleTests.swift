import XCTest
import LyraWinUI
import LyraWinAppModel
import LyraCore
@testable import LyraWinConsole

/// What Lite shows (spec 2.10 and 3.8) and what its controls do to the model.
@MainActor
final class LiteConsoleTests: XCTestCase {
    private func lite(_ model: StudioViewModel, size: Size = Size(1412, 540)) -> (Window, LiteConsoleView) {
        let window = OverlayEnv.window(1440, 600)
        let view = ConsoleOverlays.liteConsole(for: model)
        window.rootView.addSubview(view)
        view.frame = Rect(14, 10, size.width, size.height)
        OverlayEnv.render(window)
        return (window, view)
    }

    func testLayoutIsTwoDeckCardsAroundA412ColumnWithA92DpStripUnderneath() async {
        let f = LiteConsoleView.layout(in: Size(1412, 540))
        XCTAssertEqual(f.center.width, 412)
        XCTAssertEqual(f.upNext.height, 92)
        XCTAssertEqual(f.upNext.y, f.deckA.height + 10, "the strip sits 10 dp under the deck row")
        XCTAssertEqual(f.deckA.width, f.deckB.width)
        XCTAssertEqual(f.deckA.width + 14 + 412 + 14 + f.deckB.width, 1412, accuracy: 0.001)
        XCTAssertEqual(f.deckA.height + 10 + 92, 540, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(f.deckA.height, 340 - 1, "the deck row is at least 340 dp at the console's height")
    }

    func testLiteHasNoPlattersEQKnobsOrChannelFaders() async {
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        let (_, view) = lite(model)
        XCTAssertTrue(OverlayEnv.descendants(of: view, Knob.self).isEmpty, "no EQ, filter or trim knobs")
        XCTAssertEqual(OverlayEnv.descendants(of: view, Fader.self).count, 1, "only the crossfader")
        XCTAssertTrue(OverlayEnv.descendants(of: view, LevelMeter.self).isEmpty)
        // Keys: per deck Play, ÷2, ×2; then AI DJ, Mix now and the four transition words.
        XCTAssertEqual(OverlayEnv.descendants(of: view, Keycap.self).count, 3 * 2 + 2 + 4)
        XCTAssertEqual(view.center.aiDJ.styleKeys.map(\.legend), ["Auto", "Smooth", "Crossfade", "Cut"])
    }

    func testDeckCardsShowAnEmptyDeckAndTheTempoKeysNeedASong() async {
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        let (_, view) = lite(model)
        XCTAssertEqual(view.deckA.shownTitle, "No Track Loaded")
        XCTAssertEqual(view.deckA.shownStatus, "EMPTY")
        XCTAssertEqual(view.deckA.shownBPM, "—")
        XCTAssertFalse(view.deckA.playKey.isEnabled)
        XCTAssertFalse(view.deckA.halfKey.isEnabled)
        XCTAssertEqual(view.deckB.shownTitle, "No Track Loaded")
    }

    func testTransitionWordsMapToTheStoredStyle() async {
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        let (_, view) = lite(model)
        let keys = view.center.aiDJ.styleKeys
        keys[1].onChange?(true)                       // Smooth
        XCTAssertEqual(model.settings.autopilot.style, .classic)
        view.center.refresh()
        XCTAssertEqual(view.center.aiDJ.selectedStyle, .smooth)
        keys[3].onChange?(true)                       // Cut
        XCTAssertEqual(model.settings.autopilot.style, .cut)
        keys[2].onChange?(true)                       // Crossfade
        XCTAssertEqual(model.settings.autopilot.style, .crossfade)
        keys[0].onChange?(true)                       // Auto
        XCTAssertEqual(model.settings.autopilot.style, .smart)
        view.center.refresh()
        XCTAssertEqual(view.center.aiDJ.selectedStyle, .auto)
        XCTAssertEqual(keys.map(\.isOn), [true, false, false, false], "only the chosen word is down")
        // Pressing the chosen word again keeps it chosen (a radio group, not a toggle).
        keys[0].onChange?(false)
        XCTAssertTrue(keys[0].isOn)
    }

    func testAIDJKeyIsTheSameSwitchAsEverywhereElse() async {
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        model.queue.addSampleSongs()
        let (_, view) = lite(model)
        XCTAssertFalse(model.isAIDJOn)
        view.center.aiDJ.aiDJKey.onChange?(true)
        XCTAssertTrue(model.isAIDJOn)
        view.center.refresh()
        XCTAssertTrue(view.center.aiDJ.aiDJKey.isOn)
        XCTAssertNotEqual(view.center.aiDJ.readoutTitle, "AI DJ OFF")
        view.center.aiDJ.aiDJKey.onChange?(false)
        XCTAssertFalse(model.isAIDJOn)
        view.center.refresh()
        XCTAssertEqual(view.center.aiDJ.readoutTitle, "AI DJ OFF")
    }

    func testCrossfaderMovesTheMixer() async {
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        let (_, view) = lite(model)
        let fader = view.center.crossfader.fader
        XCTAssertEqual(fader.minimum, -1)
        XCTAssertEqual(fader.maximum, 1)
        fader.value = 0.5
        fader.onChange?(0.5)
        XCTAssertEqual(model.liveMasterMixerParams().crossfader, 0.5, accuracy: 1e-6, "dragging steers the engine at once")
        fader.onGestureEnded?()
        XCTAssertEqual(model.masterParams.crossfader, 0.5, accuracy: 1e-6, "the drag's end publishes the value")
    }

    func testUpNextStripShowsTheQueue() async {
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        let (_, view) = lite(model)
        XCTAssertEqual(view.upNext.queueTitles, [])
        model.queue.addSampleSongs()
        view.upNext.refresh()
        XCTAssertEqual(view.upNext.queueTitles, ["Midnight Drive", "Selam", "Blue Hour"])
    }

    func testLiteRegistersItsTutorialAnchors() async {
        let model = OverlayEnv.makeChosenModel(mode: .lite)
        let (window, view) = lite(model)
        let anchors = ConsoleOverlays.anchors
        for anchor in [TutorialAnchor.liteDeck(.a), .liteDeck(.b), .liteTempoFix(.a), .liteCrossfader, .liteAutopilot, .liteMixNow, .liteStyle, .liteUpNext] {
            XCTAssertNotNil(anchors.frame(of: anchor, in: window.rootView), "\(anchor) should have a frame")
        }
        XCTAssertNotNil(view)
    }
}
