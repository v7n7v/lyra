import XCTest
import LyraWinUI
import LyraWinAppModel
import LyraCore
import LyraWinAudio
@testable import LyraWinConsole

/// Settings: every change reaches the model through the same calls the Mac settings make.
@MainActor
final class SettingsOverlayTests: XCTestCase {
    private func settings(_ model: StudioViewModel) -> (Window, SettingsOverlayView) {
        let window = OverlayEnv.window(900, 700)
        ConsoleOverlays.attach(to: window.rootView, model: model)
        OverlayEnv.render(window)
        let host = window.rootView.subviews.compactMap { $0 as? ConsoleOverlayHost }.first!
        return (window, host.settings)
    }

    func testSettingsShowsAndHidesFromTheModel() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, overlay) = settings(model)
        await OverlayEnv.flush()
        XCTAssertTrue(overlay.isHidden)
        model.showSettings = true
        await OverlayEnv.flush()
        XCTAssertFalse(overlay.isHidden)
        OverlayEnv.render(window)
        // 680 x 560 dp card, centred.
        XCTAssertEqual(overlay.cardRect.width, 680)
        XCTAssertEqual(overlay.cardRect.height, 560)
        // Esc closes it; so does Done.
        XCTAssertTrue(ConsoleOverlays.handleEscape(model: model))
        XCTAssertFalse(model.showSettings)
        model.showSettings = true
        await OverlayEnv.flush()
        let done = OverlayEnv.descendants(of: overlay, OvButton.self).first { $0.title == "Done" }!
        let p = done.convertToWindow(done.bounds.center)
        window.dispatchMouseDown(at: p); window.dispatchMouseUp(at: p)
        XCTAssertFalse(model.showSettings)
    }

    func testTabsAreTheSpecifiedSet() async {
        XCTAssertEqual(SettingsOverlayView.tabTitles, ["General", "Audio", "AI DJ Mixing", "Waveforms", "AI DJ", "MIDI", "About"])
    }

    func testWaveformSettingsReachTheModel() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, overlay) = settings(model)
        overlay.select(3)
        let tab = overlay.tab(3) as! WaveformSettingsTab
        XCTAssertEqual(model.waveformSettings.style, .rgb, "RGB is the default")
        tab.styleTabs.onChange?(2)
        XCTAssertEqual(model.waveformSettings.style, .simple)
        tab.styleTabs.onChange?(1)
        XCTAssertEqual(model.waveformSettings.style, .threeBand)
        tab.zoomTabs.onChange?(2)
        XCTAssertEqual(model.waveformSettings.defaultZoom, .bars16)
        tab.barNumbers.toggle.onChange?(false)
        XCTAssertFalse(model.waveformSettings.showBarNumbers)
        tab.mixWindow.toggle.onChange?(false)
        XCTAssertFalse(model.waveformSettings.showMixWindow)
        tab.refresh()
        XCTAssertEqual(tab.styleTabs.selectedIndex, 1)
        XCTAssertEqual(tab.zoomTabs.selectedIndex, 2)
    }

    func testInterfaceModeSwitchReachesTheModel() async {
        let model = OverlayEnv.makeChosenModel(mode: .advanced)
        let (_, overlay) = settings(model)
        let tab = overlay.tab(0) as! GeneralSettingsTab
        XCTAssertEqual(tab.interfaceTabs.selectedIndex, 1)
        tab.interfaceTabs.onChange?(0)
        XCTAssertEqual(model.interfaceMode, .lite)
        tab.interfaceTabs.onChange?(1)
        XCTAssertEqual(model.interfaceMode, .advanced)
        tab.refresh()
        XCTAssertEqual(tab.interfaceTabs.selectedIndex, 1)
    }

    func testGeneralSettingsReachTheModel() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, overlay) = settings(model)
        let tab = overlay.tab(0) as! GeneralSettingsTab
        tab.startSlider.onCommit?(12.5)
        XCTAssertEqual(model.settings.defaultStartOffsetSeconds, 12.5)
        tab.presets.buttons[1].onTap?()
        XCTAssertEqual(model.settings.defaultStartOffsetSeconds, 4)
        tab.pausedRow.toggle.onChange?(false)
        XCTAssertTrue(model.settings.autoPlayOnLoad, "the switch is the inverse of autoPlayOnLoad")
        tab.artRow.toggle.onChange?(false)
        XCTAssertFalse(model.settings.platterShowsAlbumArt)
        tab.syncTabs.onChange?(1)
        XCTAssertEqual(model.settings.syncMode, .tempoAndBeat)
        tab.curveTabs.onChange?(2)
        XCTAssertEqual(model.userCrossfaderCurve, .sharpCut)
        tab.voiceTabs.onChange?(1)
        XCTAssertEqual(model.settings.tutorialVoice, .male)
        tab.refresh()
        XCTAssertEqual(tab.voiceTabs.selectedIndex, 1)
        XCTAssertEqual(GeneralSettingsTab.clock(75), "1:15")
    }

    func testAIDJMixingTabEditsTheSameStoredSetupAsThePanel() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, overlay) = settings(model)
        let tab = overlay.tab(2) as! MixingSettingsTab
        OverlayEnv.descendants(of: tab, AIDJChoiceRow<TransitionStyle>.self).first!.tabs.onChange?(2)
        XCTAssertEqual(model.aiDJSetup.mixing.style, .variety)
        OverlayEnv.descendants(of: tab, AIDJChoiceRow<AIDJQueueEndBehavior>.self).first!.tabs.onChange?(1)
        XCTAssertEqual(model.aiDJSetup.whenQueueEnds, .stop)
        tab.silence.toggle.onChange?(false)
        XCTAssertFalse(model.settings.autopilot.skipSilence)
        // The panel reads what the tab stored.
        let panel = AIDJPanelView(model: model)
        model.openAIDJSetup()
        panel.refresh()
        XCTAssertEqual(OverlayEnv.descendants(of: panel, AIDJChoiceRow<TransitionStyle>.self).first!.tabs.selectedIndex, 2)
    }

    // MARK: Audio devices

    private func devices() -> [AudioDeviceInfo] {
        [AudioDeviceInfoSample.make(11, "Speakers (Test)"), AudioDeviceInfoSample.make(12, "Headphones (Test)"),
         AudioDeviceInfoSample.make(13, "Digital Out (Test)")]
    }

    func testMasterAndCueDevicePickersCallTheModel() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, overlay) = settings(model)
        let tab = overlay.tab(1) as! AudioSettingsTab
        model.outputDevices = devices()
        model.selectedMasterDeviceID = 11
        tab.refresh()
        XCTAssertEqual(tab.masterSelect.items, ["Speakers (Test)", "Headphones (Test)", "Digital Out (Test)"])
        XCTAssertEqual(tab.masterSelect.selectedIndex, 0)
        XCTAssertEqual(tab.cueSelect.items.first, "None", "the headphone list starts with a None row")
        XCTAssertEqual(tab.cueSelect.selectedIndex, 0)

        tab.masterSelect.onSelect?(2)
        XCTAssertEqual(model.selectedMasterDeviceID, 13)
        tab.cueSelect.onSelect?(2)             // row 0 is None: row 2 is the second device
        XCTAssertEqual(model.selectedCueDeviceID, 12)
        tab.refresh()
        XCTAssertEqual(tab.masterSelect.selectedIndex, 2)
        XCTAssertEqual(tab.cueSelect.selectedIndex, 2)

        tab.cueSelect.onSelect?(0)
        XCTAssertNil(model.selectedCueDeviceID, "None turns the headphone output off")
        tab.refresh()
        XCTAssertEqual(tab.cueSelect.selectedIndex, 0)
    }

    func testAudioTabListsTheEndpointsTheEngineReports() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, overlay) = settings(model)
        let tab = overlay.tab(1) as! AudioSettingsTab
        XCTAssertEqual(tab.masterSelect.items, model.outputDevices.map(\.name), "the pickers show model.outputDevices")
    }

    func testMenuLayerSelectsRowsAndEscapeDismisses() async {
        let window = OverlayEnv.window(400, 300)
        let select = OvSelect(items: ["One", "Two", "Three"], selectedIndex: 0)
        select.frame = Rect(20, 20, 160, 26)
        window.rootView.addSubview(select)
        nonisolated(unsafe) var picked: Int?
        select.onSelect = { picked = $0 }
        select.present()
        OverlayEnv.render(window)
        let layer = window.rootView.subviews.last as! OvMenuLayer
        let row = layer.rowRect(2)
        window.dispatchMouseDown(at: row.center)
        XCTAssertEqual(picked, 2)
        XCTAssertEqual(select.selectedIndex, 2)
        XCTAssertFalse(window.rootView.subviews.contains { $0 is OvMenuLayer }, "the menu closes on a choice")
        select.present()
        let second = window.rootView.subviews.last as! OvMenuLayer
        XCTAssertTrue(second.keyDown(KeyEvent(keyCode: Key.escape)))
        XCTAssertFalse(window.rootView.subviews.contains { $0 is OvMenuLayer })
        XCTAssertEqual(picked, 2, "Esc chooses nothing")
    }

    func testMIDITabListsTheControlsAndLearnTalksToTheController() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, overlay) = settings(model)
        let tab = overlay.tab(5) as! MIDISettingsTab
        let rows = OverlayEnv.descendants(of: tab, MIDIRow.self)
        XCTAssertEqual(rows.count, MIDIControlTarget.allCases.count)
        rows[0].learn.onTap?()
        XCTAssertEqual(model.midiController.learningTarget, MIDIControlTarget.allCases[0])
        tab.refresh()
        XCTAssertEqual(rows[0].learn.title, "Cancel")
        rows[0].learn.onTap?()
        XCTAssertNil(model.midiController.learningTarget)
    }

    func testAboutTabOpensLearnLyra() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, overlay) = settings(model)
        let tab = overlay.tab(6) as! AboutSettingsTab
        model.showSettings = true
        let learn = OverlayEnv.descendants(of: tab, OvButton.self).first { $0.title == "Open Learn Lyra" }!
        learn.onTap?()
        XCTAssertFalse(model.showSettings)
        XCTAssertEqual(model.tutorial.state, .picker)
        model.tutorial.exit()
        XCTAssertFalse(AboutSettingsTab.versionText.isEmpty)
    }
}
