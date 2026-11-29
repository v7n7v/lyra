import XCTest
import LyraCore

/// Lite and Advanced interface modes (M2): persistence of the mode, the Lite style words,
/// which actions each console allows, and the first-launch choice.
final class InterfaceModeTests: XCTestCase {

    private func decode(_ json: String) throws -> StudioSettings {
        try JSONDecoder().decode(StudioSettings.self, from: Data(json.utf8))
    }

    // MARK: Settings persistence

    func testFreshSettingsNeedTheFirstLaunchChoice() {
        let fresh = StudioSettings()
        XCTAssertEqual(fresh.interfaceMode, .advanced)
        XCTAssertFalse(fresh.interfaceModeChosen)
    }

    func testFileWithoutModeKeysIsAnExistingUserWithTheFullConsole() throws {
        let decoded = try decode("""
        {"defaultStartOffsetSeconds": 12, "autoPlayOnLoad": true}
        """)
        XCTAssertEqual(decoded.interfaceMode, .advanced)
        XCTAssertTrue(decoded.interfaceModeChosen)
        XCTAssertEqual(decoded.defaultStartOffsetSeconds, 12)
    }

    func testRoundTripKeepsModeAndChoice() throws {
        var settings = StudioSettings()
        settings.interfaceMode = .lite
        settings.interfaceModeChosen = true
        let decoded = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.interfaceMode, .lite)
        XCTAssertTrue(decoded.interfaceModeChosen)
        XCTAssertEqual(decoded, settings)
    }

    func testUnchosenFreshSettingsStayUnchosenAfterRoundTrip() throws {
        let decoded = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(StudioSettings()))
        XCTAssertFalse(decoded.interfaceModeChosen)
    }

    func testUnknownModeNameFallsBackToAdvanced() throws {
        let decoded = try decode("""
        {"interfaceMode": "turbo", "interfaceModeChosen": true, "defaultStartOffsetSeconds": 7}
        """)
        XCTAssertEqual(decoded.interfaceMode, .advanced)
        XCTAssertTrue(decoded.interfaceModeChosen)
        XCTAssertEqual(decoded.defaultStartOffsetSeconds, 7)
    }

    // MARK: First-launch choice and later switches

    func testPickingLiteAtFirstLaunchAppliesLiteDefaults() {
        var settings = StudioSettings()
        settings.autopilot = AutopilotSettings(style: .classic, continueWhenQueueEnds: false, skipSilence: false)
        InterfaceModePresentation.applyFirstLaunchChoice(.lite, to: &settings)
        XCTAssertEqual(settings.interfaceMode, .lite)
        XCTAssertTrue(settings.interfaceModeChosen)
        XCTAssertEqual(settings.autopilot.style, .smart)
        XCTAssertTrue(settings.autopilot.continueWhenQueueEnds)
        XCTAssertTrue(settings.autopilot.skipSilence)
    }

    func testPickingAdvancedAtFirstLaunchLeavesAutopilotAlone() {
        var settings = StudioSettings()
        settings.autopilot = AutopilotSettings(style: .classic, continueWhenQueueEnds: false, skipSilence: false)
        let before = settings.autopilot
        InterfaceModePresentation.applyFirstLaunchChoice(.advanced, to: &settings)
        XCTAssertEqual(settings.interfaceMode, .advanced)
        XCTAssertTrue(settings.interfaceModeChosen)
        XCTAssertEqual(settings.autopilot, before)
    }

    func testLaterSwitchChangesOnlyTheMode() {
        var settings = StudioSettings(defaultStartOffsetSeconds: 9)
        settings.autopilot = AutopilotSettings(style: .cut, arc: .build, continueWhenQueueEnds: false, skipSilence: false)
        InterfaceModePresentation.applyFirstLaunchChoice(.advanced, to: &settings)
        let before = settings

        InterfaceModePresentation.applyModeSwitch(.lite, to: &settings)
        XCTAssertEqual(settings.interfaceMode, .lite)

        var expected = before
        expected.interfaceMode = .lite
        XCTAssertEqual(settings, expected, "switching modes must not touch any other setting")
        XCTAssertEqual(settings.autopilot.style, .cut)
        XCTAssertFalse(settings.autopilot.continueWhenQueueEnds)
    }

    // MARK: Lite style words

    func testStyleWordsMapToStoredStyles() {
        XCTAssertEqual(LiteTransitionStyle.auto.style, .smart)
        XCTAssertEqual(LiteTransitionStyle.smooth.style, .classic)
        XCTAssertEqual(LiteTransitionStyle.crossfade.style, .crossfade)
        XCTAssertEqual(LiteTransitionStyle.cut.style, .cut)
    }

    func testEveryStoredStyleHasAWordAndVarietyShowsAsAuto() {
        XCTAssertEqual(LiteTransitionStyle(style: .smart), .auto)
        XCTAssertEqual(LiteTransitionStyle(style: .variety), .auto)
        XCTAssertEqual(LiteTransitionStyle(style: .classic), .smooth)
        XCTAssertEqual(LiteTransitionStyle(style: .crossfade), .crossfade)
        XCTAssertEqual(LiteTransitionStyle(style: .cut), .cut)
    }

    func testWordsRoundTripThroughStoredStyles() {
        for word in LiteTransitionStyle.allCases {
            XCTAssertEqual(LiteTransitionStyle(style: word.style), word)
        }
    }

    func testWordLabelsAreTheFourWordsInOrder() {
        XCTAssertEqual(LiteTransitionStyle.allCases.map(\.label), ["Auto", "Smooth", "Crossfade", "Cut"])
    }

    func testTappingTheShownWordKeepsVariety() {
        XCTAssertEqual(LiteTransitionStyle.style(selecting: .auto, current: .variety), .variety)
        XCTAssertEqual(LiteTransitionStyle.style(selecting: .auto, current: .smart), .smart)
    }

    func testTappingAnotherWordChangesTheStyle() {
        XCTAssertEqual(LiteTransitionStyle.style(selecting: .cut, current: .variety), .cut)
        XCTAssertEqual(LiteTransitionStyle.style(selecting: .auto, current: .cut), .smart)
        XCTAssertEqual(LiteTransitionStyle.style(selecting: .smooth, current: .smart), .classic)
    }

    // MARK: Allowed actions per mode

    func testAdvancedAllowsEveryAction() {
        for action in ConsoleAction.allCases {
            XCTAssertTrue(InterfaceModePresentation.isAllowed(action, in: .advanced), "\(action)")
        }
    }

    func testLiteDisablesActionsWithNoVisibleControl() {
        for action in [ConsoleAction.cueReturn, .tapBPM, .hotCue, .effects, .stunt, .xyPad, .eqFilter, .headphoneCue] {
            XCTAssertFalse(InterfaceModePresentation.isAllowed(action, in: .lite), "\(action)")
        }
    }

    func testLiteKeepsTheActionsItShowsControlsFor() {
        for action in [ConsoleAction.playPause, .crossfaderNudge, .mixNow, .autopilot,
                       .recording, .library, .settings, .colorTheme, .agentWindow] {
            XCTAssertTrue(InterfaceModePresentation.isAllowed(action, in: .lite), "\(action)")
        }
    }

    func testAllowedActionsTable() {
        let lite = Set(ConsoleAction.allCases.filter { InterfaceModePresentation.isAllowed($0, in: .lite) })
        XCTAssertEqual(lite, Set(ConsoleAction.allCases).subtracting(InterfaceModePresentation.hiddenInLite))
        XCTAssertEqual(InterfaceModePresentation.hiddenInLite.count, 8)
    }

    // MARK: Tempo fix keys

    func testTempoKeysSetAndToggleBack() {
        XCTAssertEqual(TempoFixKey.half.multiplier(afterPressingFrom: 1), 0.5)
        XCTAssertEqual(TempoFixKey.double.multiplier(afterPressingFrom: 1), 2)
        XCTAssertEqual(TempoFixKey.half.multiplier(afterPressingFrom: 0.5), 1)
        XCTAssertEqual(TempoFixKey.double.multiplier(afterPressingFrom: 2), 1)
        XCTAssertEqual(TempoFixKey.half.multiplier(afterPressingFrom: 2), 0.5)
        XCTAssertEqual(TempoFixKey.double.multiplier(afterPressingFrom: 0.5), 2)
    }

    func testTempoKeysLightForTheirMultiplierOnly() {
        XCTAssertTrue(TempoFixKey.half.isLit(for: 0.5))
        XCTAssertFalse(TempoFixKey.half.isLit(for: 1))
        XCTAssertTrue(TempoFixKey.double.isLit(for: 2))
        XCTAssertFalse(TempoFixKey.double.isLit(for: 0.5))
    }

    // MARK: AI DJ readout line

    func testReadoutWhenTheAIDJIsOff() {
        let readout = LiteAutopilotReadout.make(enabled: false, phase: .off, summary: nil)
        XCTAssertEqual(readout.title, "AI DJ OFF")
        XCTAssertEqual(readout.detail, "Press the AI DJ key and Lyra mixes your queue")
        XCTAssertNil(readout.progress)
        XCTAssertFalse(readout.isWarning)
    }

    func testReadoutCountsDownToTheNextMix() {
        let readout = LiteAutopilotReadout.make(enabled: true, phase: .playing(secondsToMix: 61.2), summary: "32-beat blend")
        XCTAssertEqual(readout.title, "NEXT MIX IN 1:02")
        XCTAssertEqual(readout.detail, "32-beat blend")
    }

    func testReadoutShowsTransitionProgress() {
        let readout = LiteAutopilotReadout.make(enabled: true, phase: .transitioning(beat: 8, lengthBeats: 32), summary: nil)
        XCTAssertEqual(readout.title, "MIXING")
        XCTAssertEqual(readout.progress ?? -1, 0.25, accuracy: 0.0001)
    }

    func testReadoutWarnsWhileRecovering() {
        let readout = LiteAutopilotReadout.make(enabled: true, phase: .recovering(reason: "Next track failed to load"), summary: nil)
        XCTAssertTrue(readout.isWarning)
        XCTAssertEqual(readout.detail, "Next track failed to load")
    }

    func testClockRoundsUpAndNeverGoesNegative() {
        XCTAssertEqual(LiteAutopilotReadout.clock(0.2), "0:01")
        XCTAssertEqual(LiteAutopilotReadout.clock(-5), "0:00")
        XCTAssertEqual(LiteAutopilotReadout.clock(125), "2:05")
        XCTAssertEqual(LiteAutopilotReadout.clock(.nan), "0:00")
    }
}
