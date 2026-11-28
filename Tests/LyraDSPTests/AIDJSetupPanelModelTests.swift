import XCTest
@testable import LyraCore

// U1: the pure logic behind the AI DJ setup panel and the AI DJ key (plan §3 Controls).
final class AIDJSetupPanelModelTests: XCTestCase {
    typealias M = AIDJSetupPanelModel

    // MARK: What to play

    func testBothSourcesHaveANameAndACaption() {
        XCTAssertEqual(M.sources, [.yourQueue, .pickForMe])
        XCTAssertEqual(M.sourceTitle(.yourQueue), "My queue")
        XCTAssertEqual(M.sourceTitle(.pickForMe), "Pick for me")
        for kind in M.sources { XCTAssertFalse(M.sourceCaption(kind).isEmpty) }
    }

    func testLengthsMatchTheOldStartCard() {
        XCTAssertEqual(M.lengthOptions.map(\.minutes), [30, 60, 90, 120, 0])
        XCTAssertEqual(M.lengthLabel(minutes: 0), "Endless")
        XCTAssertEqual(M.lengthLabel(minutes: 90), "90 min")
        XCTAssertEqual(M.lengthLabel(minutes: 45), "45 min", "a length stored by hand still reads")
    }

    func testTheRequestIsCleanedBeforeItIsStored() {
        let messy = AIDJSessionRequest(genre: .pop, mode: .coPilot, vibe: "  wedding\n  after-party\t high energy  ",
                                       lengthMinutes: 90, eraBias: 0.4, styleBias: 0.8, allowExplicit: false)
        let clean = M.sanitized(messy)
        XCTAssertEqual(clean.vibe, "wedding after-party high energy")
        XCTAssertFalse(clean.vibe.contains("\n"))
        XCTAssertEqual(clean.styleBias, 0, "Traditional / Electronic applies to Ethiopian only")
        XCTAssertEqual(clean.genre, .pop)
        XCTAssertEqual(clean.mode, .coPilot)
        XCTAssertEqual(clean.lengthMinutes, 90)
        XCTAssertEqual(clean.eraBias, 0.4)
        XCTAssertFalse(clean.allowExplicit)

        let ethiopian = M.sanitized(AIDJSessionRequest(genre: .ethiopian, styleBias: 0.6))
        XCTAssertEqual(ethiopian.styleBias, 0.6)
    }

    func testTheStyleSliderPositionSurvivesAGenreSwitchInThePanel() {
        let ethiopian = AIDJSessionRequest(genre: .ethiopian, styleBias: 0.6)
        // Ethiopian -> Dance: the stored bias is 0, the panel remembers 0.6.
        var dance = ethiopian
        dance.genre = .dance
        let away = M.carryingStyleBias(before: ethiopian, after: dance, remembered: nil)
        XCTAssertEqual(away.request.styleBias, 0)
        XCTAssertEqual(away.remembered, 0.6)
        // Dance -> Ethiopian: it comes back.
        var back = away.request
        back.genre = .ethiopian
        let home = M.carryingStyleBias(before: away.request, after: back, remembered: away.remembered)
        XCTAssertEqual(home.request.styleBias, 0.6)
        // Moving the slider is remembered.
        var moved = home.request
        moved.styleBias = -0.4
        let set = M.carryingStyleBias(before: home.request, after: moved, remembered: home.remembered)
        XCTAssertEqual(set.request.styleBias, -0.4)
        XCTAssertEqual(set.remembered, -0.4)
        // A fresh panel with nothing remembered keeps the stored value.
        var fresh = ethiopian
        fresh.genre = .pop
        XCTAssertEqual(M.carryingStyleBias(before: ethiopian, after: fresh, remembered: nil).request.styleBias, 0)
        var pop = AIDJSessionRequest(genre: .pop)
        pop.genre = .ethiopian
        XCTAssertEqual(M.carryingStyleBias(before: AIDJSessionRequest(genre: .pop), after: pop,
                                           remembered: nil).request.styleBias, 0)
    }

    func testLongOrLineBrokenVibeTextIsCapped() {
        let long = AIDJSessionRequest(vibe: String(repeating: "word ", count: 200))
        XCTAssertLessThanOrEqual(M.sanitized(long).vibe.count, M.maxVibeLength)
        let tricky = AIDJSessionRequest(vibe: "line one\r\nline two\u{2028}line three")
        XCTAssertEqual(M.sanitized(tricky).vibe, "line one line two line three")
    }

    func testSanitizingIsIdempotent() {
        let once = M.sanitized(AIDJSessionRequest(genre: .rock, vibe: "  late  night  ", styleBias: 0.5))
        XCTAssertEqual(M.sanitized(once), once)
    }

    func testModesAreNamedAndExplained() {
        XCTAssertEqual(M.modes, [.handsFree, .coPilot])
        XCTAssertEqual(M.modeTitle(.handsFree), "Hands-free")
        XCTAssertEqual(M.modeTitle(.coPilot), "Co-pilot")
        XCTAssertNotEqual(M.modeCaption(.handsFree), M.modeCaption(.coPilot))
    }

    // MARK: Mixing

    func testEveryStyleIsOffered() {
        XCTAssertEqual(M.styles.count, 5)
        XCTAssertEqual(Set(M.styles).count, 5)
        XCTAssertEqual(M.styles.first, .smart, "Smart is the default and comes first")
        for style in M.styles {
            XCTAssertFalse(M.styleName(style).isEmpty)
            XCTAssertFalse(M.styleCaption(style).isEmpty)
        }
        XCTAssertEqual(M.styleName(.crossfade), "Crossfade")
    }

    func testBlendLengthsAreBars() {
        XCTAssertEqual(M.blendOptions.map(\.beats), [8, 16, 32, 64])
        XCTAssertEqual(M.blendOptions.map(\.label), ["2 bars", "4 bars", "8 bars", "16 bars"])
        // A length stored by an older build snaps to the nearest choice for display; the stored value is not rewritten here.
        XCTAssertEqual(M.blendLabel(beats: 20), "4 bars")
        XCTAssertEqual(M.blendLabel(beats: .nan), "8 bars")
        XCTAssertEqual(M.blendLabel(beats: 1000), "16 bars")
    }

    func testTempoHandlingKeepsTheThreeStoredModes() {
        XCTAssertEqual(M.tempoModes, [.holdNative, .sync, .syncThenGlide])
        XCTAssertEqual(M.tempoName(.syncThenGlide), "Sync, then glide", "glide lives in tempo handling")
        for mode in M.tempoModes {
            XCTAssertFalse(M.tempoName(mode).isEmpty)
            XCTAssertFalse(M.tempoCaption(mode).isEmpty)
        }
    }

    func testTheEnergyArcIsStillAChoice() {
        XCTAssertEqual(M.arcs, [.steady, .build, .peakThenCool])
        for arc in M.arcs {
            XCTAssertFalse(M.arcName(arc).isEmpty)
            XCTAssertFalse(M.arcCaption(arc).isEmpty)
        }
    }

    // MARK: When the queue ends

    func testWhenTheQueueEnds() {
        XCTAssertEqual(M.queueEnds, [.keepGoing, .stop], "keep going first: it is the default")
        XCTAssertEqual(M.queueEndName(.keepGoing), "Keep going")
        XCTAssertEqual(M.queueEndName(.stop), "Stop")
        XCTAssertTrue(M.queueEndCaption(.keepGoing, genre: "Ethiopian").contains("Ethiopian"))
        XCTAssertFalse(M.queueEndCaption(.keepGoing, genre: nil).contains("(now"))
        XCTAssertFalse(M.queueEndCaption(.keepGoing, genre: "").contains("(now"))
        XCTAssertFalse(M.queueEndCaption(.stop, genre: "Ethiopian").contains("Ethiopian"))
    }

    // MARK: The footer, and what the key says while it is off

    func testTheFooterButtonAndTheRunningNote() {
        XCTAssertEqual(M.primaryActionTitle(isOn: false), "Start AI DJ")
        XCTAssertEqual(M.primaryActionTitle(isOn: true), "Turn off")
        XCTAssertNotNil(M.runningNote(isOn: true, source: .pickForMe))
        XCTAssertNil(M.runningNote(isOn: true, source: .yourQueue))
        XCTAssertNil(M.runningNote(isOn: false, source: .pickForMe))
    }

    func testTheIdleSummaryNamesWhatItWillDo() {
        XCTAssertEqual(M.idleSummary(AIDJSetup()), "Off · My queue · Smart, 8 bars")
        var picking = AIDJSetup(source: .pickForMe)
        picking.request.genre = .ethiopian
        picking.mixing.blendBeats = 16
        XCTAssertEqual(M.idleSummary(picking), "Off · Ethiopian · Smart, 4 bars")
        var fade = AIDJSetup()
        fade.mixing.style = .crossfade
        XCTAssertEqual(M.idleSummary(fade), "Off · My queue · Crossfade", "styles with no beat length leave the bars out")
    }

    // MARK: The key

    private func status(on: Bool, led: AIDJKeyStatus.LED, detail: String) -> AIDJKeyStatus {
        AIDJKeyStatus(isOn: on, led: led, detail: detail)
    }

    func testTheKeyShowsTheSharedStatusWhileOn() {
        let display = AIDJKeyDisplay.make(status: status(on: true, led: .green, detail: "Ethiopian · mix in 1:25 · echo out"),
                                          setup: AIDJSetup(), mixNowReady: true)
        XCTAssertTrue(display.isOn)
        XCTAssertEqual(display.tone, .green)
        XCTAssertEqual(display.title, "AI DJ")
        XCTAssertEqual(display.detail, "Ethiopian · mix in 1:25 · echo out")
        XCTAssertTrue(display.tooltip.contains("turn it off"))
    }

    func testTheKeysLightFollowsTheProvider() {
        let amber = AIDJKeyDisplay.make(status: status(on: true, led: .amber, detail: "Playing"), setup: AIDJSetup(), mixNowReady: false)
        XCTAssertEqual(amber.tone, .amber)
        XCTAssertTrue(amber.tooltip.contains("without the AI"))
        let red = AIDJKeyDisplay.make(status: status(on: true, led: .red, detail: "Key rejected"), setup: AIDJSetup(), mixNowReady: false)
        XCTAssertEqual(red.tone, .red)
    }

    func testAnOnKeyWithNoStatusYetSaysStarting() {
        let display = AIDJKeyDisplay.make(status: status(on: true, led: .amber, detail: ""), setup: AIDJSetup(), mixNowReady: false)
        XCTAssertEqual(display.detail, "Starting")
    }

    func testTheOffKeyExplainsTheSetupAndMixNow() {
        let off = AIDJKeyDisplay.make(status: .off, setup: AIDJSetup(), mixNowReady: true)
        XCTAssertFalse(off.isOn)
        XCTAssertEqual(off.tone, .off)
        XCTAssertEqual(off.detail, "Off · My queue · Smart, 8 bars")
        XCTAssertTrue(off.tooltip.contains("Smart, 8 bars"))
        XCTAssertTrue(off.tooltip.contains("Mix now is ready"))
        let notReady = AIDJKeyDisplay.make(status: .off, setup: AIDJSetup(), mixNowReady: false)
        XCTAssertTrue(notReady.tooltip.contains("Play one deck"))
        XCTAssertTrue(off.tooltip.contains("Right-click"), "the setup stays discoverable")
    }

    func testTheHeaderKeysTooltipDescribesTheHeaderKey() {
        // A click on the header key opens the setup; it never toggles, and the header key has no sliders icon.
        for key in [status(on: true, led: .green, detail: "Ethiopian · mix in 1:25"), AIDJKeyStatus.off] {
            let header = AIDJKeyDisplay.make(status: key, setup: AIDJSetup(), mixNowReady: true, surface: .header)
            XCTAssertTrue(header.tooltip.contains("Click for its setup"), header.tooltip)
            XCTAssertFalse(header.tooltip.contains("Click to start"), header.tooltip)
            XCTAssertFalse(header.tooltip.contains("Click to turn"), header.tooltip)
            XCTAssertFalse(header.tooltip.contains("sliders"), header.tooltip)
            XCTAssertEqual(header.tooltip, HeaderAIDJKeyCopy.help(for: key))
            XCTAssertEqual(header.isOn, key.isOn)
        }
        // The mixer key keeps its own text.
        let mixer = AIDJKeyDisplay.make(status: .off, setup: AIDJSetup(), mixNowReady: true)
        XCTAssertTrue(mixer.tooltip.contains("Click to start"))
    }

    // MARK: Nothing stored is lost

    func testEditingTheMixingKeepsTheOtherStoredSettings() {
        var settings = StudioSettings()
        settings.autopilot.skipSilence = false
        settings.autopilot.prerollSeconds = 61
        settings.autopilot.targetLUFS = -12
        var setup = AIDJSetup(settings: settings)
        setup.mixing.style = .classic
        setup.mixing.blendBeats = 64
        setup.mixing.tempoMode = .holdNative
        setup.mixing.arc = .build
        setup.whenQueueEnds = .stop
        let stored = setup.applied(to: settings)
        XCTAssertEqual(stored.autopilot.style, .classic)
        XCTAssertEqual(stored.autopilot.preferredLengthBeats, 64)
        XCTAssertEqual(stored.autopilot.tempoMode, .holdNative)
        XCTAssertEqual(stored.autopilot.arc, .build)
        XCTAssertFalse(stored.autopilot.continueWhenQueueEnds)
        XCTAssertFalse(stored.autopilot.skipSilence, "Skip silence lives only in Settings and is untouched")
        XCTAssertEqual(stored.autopilot.prerollSeconds, 61)
        XCTAssertEqual(stored.autopilot.targetLUFS, -12)
        XCTAssertEqual(AIDJSetup(settings: stored), setup)
    }

    func testThePanelsRequestEditsRoundTripThroughTheSettings() {
        var setup = AIDJSetup(settings: StudioSettings())
        setup.source = .pickForMe
        setup.request = M.sanitized(AIDJSessionRequest(genre: .ethiopian, mode: .coPilot, vibe: "  Sunday  brunch ",
                                                       lengthMinutes: 120, eraBias: -0.5, styleBias: 0.3, allowExplicit: false))
        let stored = setup.applied(to: StudioSettings())
        let back = AIDJSetup(settings: stored)
        XCTAssertEqual(back.source, .pickForMe)
        XCTAssertEqual(back.request.vibe, "Sunday brunch")
        XCTAssertEqual(back.request.lengthMinutes, 120)
        XCTAssertEqual(back.request.styleBias, 0.3)
        XCTAssertEqual(back.request.mode, .coPilot)
    }
}
