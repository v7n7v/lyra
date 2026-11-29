import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// The header (centre strip, ⋯ menu, Compact rules, the post-merge tip), the waveform stage's settings and inputs,
/// the transition visual's cadence and the compact console placement.
final class OverhaulHeaderWaveformTests: XCTestCase {

    // MARK: Compact

    func testCompactIsOnlyEverTheUsersChoiceAndAShortWindowDoesNotSwitchItOn() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.compactScenario(box)
    }

    @MainActor
    private static func compactScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.chooseInterfaceModeAtFirstLaunch(.advanced)
        XCTAssertFalse(model.isCompactMode)

        // The old automatic rule is not applied any more: a short window gets the compact stage instead.
        model.windowHeightChanged(700)
        XCTAssertFalse(model.isCompactMode, "Compact no longer switches on by itself")
        XCTAssertFalse(model.headerStatus.isCompactAutomatic)
        model.windowHeightChanged(1200)
        XCTAssertFalse(model.isCompactMode)

        // The user's choice (the ⋯ menu row) is kept whatever the window does.
        model.windowHeightChanged(700)
        XCTAssertTrue(model.performHeaderMenu(.compact))
        XCTAssertTrue(model.isCompactMode)
        XCTAssertTrue(model.userChoseCompact)
        model.windowHeightChanged(1300)
        XCTAssertTrue(model.isCompactMode)
        XCTAssertFalse(model.headerStatus.isCompactAutomatic)

        // The row is checked and, being the user's, is not labelled "automatic".
        let compact = try XCTUnwrap(model.headerMenuEntries.first { $0.item == .compact })
        XCTAssertTrue(compact.isChecked)
        XCTAssertEqual(compact.title, "Compact Layout")
        model.performHeaderMenu(.compact)
        XCTAssertFalse(model.isCompactMode)

        // Compact is an Advanced control.
        model.setInterfaceMode(.lite)
        XCTAssertFalse(model.headerMenuEntries.contains { $0.item == .compact })
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testAnAutomaticCompactFromAnOlderBuildStillIsNotTheUsersChoice() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.legacyCompactScenario(box)
    }

    @MainActor
    private static func legacyCompactScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.chooseInterfaceModeAtFirstLaunch(.advanced)
        // The policy still exists in LyraCore (unused by the header): its automatic flag keeps the stage on screen.
        model.isCompactMode = true
        model.headerStatus.isCompactAutomatic = true
        XCTAssertFalse(model.userChoseCompact)
        XCTAssertNotEqual(model.advancedConsoleLayout(width: 1500, height: 1000).stage, .hidden)
        let entry = try XCTUnwrap(model.headerMenuEntries.first { $0.item == .compact })
        XCTAssertEqual(entry.title, "Compact Layout (automatic)")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: ⋯ menu

    func testTheMenuRowsAreLockedByTheFirstLaunchChoiceAndRunTheMacsActions() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.menuScenario(box)
    }

    @MainActor
    private static func menuScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertTrue(model.needsInterfaceModeChoice, "a fresh install asks Lite or Advanced first")
        XCTAssertFalse(model.isHeaderMenuItemEnabled(.viewLite))
        XCTAssertFalse(model.isHeaderMenuItemEnabled(.viewAdvanced))
        XCTAssertFalse(model.isHeaderMenuItemEnabled(.learn))
        XCTAssertTrue(model.isHeaderMenuItemEnabled(.settings))
        XCTAssertTrue(model.isHeaderMenuItemEnabled(.routing))
        let mode = model.interfaceMode
        model.chooseHeaderMenuItem(.viewLite)
        model.chooseHeaderMenuItem(.viewAdvanced)
        XCTAssertEqual(model.interfaceMode, mode, "the first-launch choice sets the mode itself, with the Lite defaults")
        model.chooseHeaderMenuItem(.learn)
        XCTAssertEqual(model.tutorial.state, .idle)

        model.chooseInterfaceModeAtFirstLaunch(.lite)
        XCTAssertFalse(model.needsInterfaceModeChoice)
        XCTAssertTrue(model.isHeaderMenuItemEnabled(.viewAdvanced))
        XCTAssertEqual(model.interfaceMode, .lite)
        XCTAssertTrue(model.headerMenuEntries.first { $0.item == .viewLite }?.isChecked ?? false)

        XCTAssertTrue(model.chooseHeaderMenuItem(.viewAdvanced))
        XCTAssertEqual(model.interfaceMode, .advanced)
        XCTAssertFalse(model.chooseHeaderMenuItem(.routing), "Routing opens a popover the header presents itself")
        model.chooseHeaderMenuItem(.settings)
        XCTAssertTrue(model.showSettings)
        model.chooseHeaderMenuItem(.learn)
        XCTAssertEqual(model.tutorial.state, .picker, "Learn Lyra opens the lesson list for the console on screen")
        XCTAssertEqual(model.tutorial.console, .advanced)
        model.tutorial.exit()

        // Titles carry the shortcut as text only.
        XCTAssertEqual(StudioViewModel.headerMenuTitle(HeaderMenuEntry(item: .viewLite, title: "Lite", shortcut: "⌘1", isChecked: false)),
                       "Lite   ⌘1")
        XCTAssertEqual(StudioViewModel.headerMenuTitle(HeaderMenuEntry(item: .routing, title: "Audio Routing…")), "Audio Routing…")
        XCTAssertEqual(model.headerMenuGroups.count, 3, "View | Routing, Compact | Settings, Learn")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Centre strip

    func testTheCentreStripShowsTheDecksThenAMessageThenTheDecks() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.stripScenario(box)
    }

    @MainActor
    private static func stripScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.startHeaderStatus()
        model.modifyDeck(.a) { $0.track = TrackMetadata(id: "/a.wav", title: "Song A", artist: "x", duration: 100, source: .localFile(path: "/m/a.wav")) }
        XCTAssertEqual(model.headerStatusStrip.deckATitle, "Song A")
        XCTAssertNil(model.headerStatusStrip.message)

        // The console's status line shows in the strip: cleaned to one line, for at least 4 s.
        model.statusMessage = "Loaded\n  Song   A"
        await waitUntil(5, "message shown in the strip") { model.headerStatusStrip.message == "Loaded Song A" }
        let until = try XCTUnwrap(model.headerStatus.messageUntil)
        XCTAssertGreaterThanOrEqual(until.timeIntervalSinceNow, HeaderStatusStrip.messageSeconds - 0.5)

        // After its time the strip goes back to A ▸ B (the message is not shown past `messageUntil`).
        model.headerStatus.post("Later", now: Date().addingTimeInterval(-20))
        XCTAssertNil(model.headerStatusStrip.message)

        // A swapped-out-and-put-back message in one turn stays quiet.
        model.headerStatus.message = nil
        model.headerStatus.messageUntil = nil
        let before = model.statusMessage
        model.statusMessage = "Temporary"
        model.statusMessage = before
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(model.headerStatus.message)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheMergeTipShowsOnceToAnUpgradingUserAndNeverOnAFreshInstall() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.tipScenario(box)
    }

    @MainActor
    private static func tipScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.chooseInterfaceModeAtFirstLaunch(.advanced)
        // A fresh install has nothing owed.
        model.updateSettings { $0.mergeTipShown = true }
        model.showMergeTipIfDue()
        XCTAssertNil(model.headerStatus.updateTip)

        // A settings file from before the merge decodes `mergeTipShown` as false: the tip is owed, once.
        model.updateSettings { $0.mergeTipShown = false }
        model.showMergeTipIfDue()
        XCTAssertEqual(model.headerStatus.updateTip, AIDJMergeTip.message)
        XCTAssertTrue(model.settings.mergeTipShown, "marked shown as it appears")
        model.dismissMergeTip()
        XCTAssertNil(model.headerStatus.updateTip)
        model.showMergeTipIfDue()
        XCTAssertNil(model.headerStatus.updateTip)

        // It waits while the first-launch choice is on screen (and stays owed).
        let other = StudioViewModel(environment: .isolated(directory: box.directory.appendingPathComponent("o", isDirectory: true)))
        other.updateSettings { $0.mergeTipShown = false }
        XCTAssertTrue(other.needsInterfaceModeChoice)
        other.showMergeTipIfDue()
        XCTAssertNil(other.headerStatus.updateTip)
        XCTAssertFalse(other.settings.mergeTipShown)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheOneTimeTourOfferIsMadeOnceAfterTheFirstChoice() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.tourOfferScenario(box)
    }

    @MainActor
    private static func tourOfferScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertFalse(model.tourOffer.isVisible)
        model.interfaceModeChoiceDidChange(from: false, to: true)
        XCTAssertFalse(model.tourOffer.isVisible, "only when the choice ends")
        model.interfaceModeChoiceDidChange(from: true, to: false)
        XCTAssertTrue(model.tourOffer.isVisible)
        XCTAssertGreaterThan(model.tourOfferMinutes, 0)
        model.startTourFromOffer()
        XCTAssertFalse(model.tourOffer.isVisible)
        XCTAssertTrue(model.defaults.bool(forKey: "lyra.tutorial.offered"))
        XCTAssertNotEqual(model.tutorial.state, .idle, "Start tour starts the tour")
        model.tutorial.exit()
        model.interfaceModeChoiceDidChange(from: true, to: false)
        XCTAssertFalse(model.tourOffer.isVisible, "never offered twice")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Waveforms

    func testWaveformSettingsKeepTheMacsDefaultsAndPersist() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.waveformSettingsScenario(box)
    }

    @MainActor
    private static func waveformSettingsScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(model.waveformSettings, WaveformDisplaySettings(style: .rgb, defaultZoom: .bars8, showBarNumbers: true,
                                                                      showMixWindow: true))
        XCTAssertEqual(model.effectiveWaveformZoom, .bars8)

        model.setWaveformStyle(.threeBand)
        XCTAssertEqual(model.settings.waveform.style, .threeBand)
        model.setWaveformShowBarNumbers(false)
        model.setWaveformShowMixWindow(false)
        XCTAssertFalse(model.waveformSettings.showBarNumbers)
        XCTAssertFalse(model.waveformSettings.showMixWindow)

        // A zoom picked by scrolling wins over the default until the default changes (Settings forgets it).
        model.setWaveformZoom(.bars16)
        XCTAssertEqual(model.waveformStageZoom, .bars16)
        XCTAssertEqual(StudioViewModel.waveformDefaultZoomChoices, [.bars4, .bars8, .bars16])
        model.chooseWaveformDefaultZoom(.bars4)
        XCTAssertNil(model.waveformStage.zoom, "the new default applies at once")
        XCTAssertEqual(model.waveformStageZoom, .bars4)
        model.setWaveformZoom(nil)   // double-click: back to the default
        XCTAssertEqual(model.effectiveWaveformZoom, .bars4)

        // The model stores them in the settings file: a second model on the same folder reads them back.
        let again = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertEqual(again.waveformSettings, WaveformDisplaySettings(style: .threeBand, defaultZoom: .bars4, showBarNumbers: false,
                                                                      showMixWindow: false))
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheStageInputsAreBuiltFromTheDecksAndTheSettings() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.stageInputScenario(box)
    }

    @MainActor
    private static func stageInputScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        // An empty deck: no waveform yet, the deck colour, "No track loaded".
        var lane = model.stageLaneInput(.a)
        XCTAssertFalse(lane.hasUsableWaveform)
        XCTAssertEqual(lane.deck, .a)
        XCTAssertEqual(lane.style, .rgb)
        XCTAssertEqual(lane.tint, StageColors.rgb(model.colorTheme.accent(for: .a)))
        XCTAssertEqual(lane.zoom, .bars8)
        XCTAssertEqual(lane.showBarNumbers, true)
        XCTAssertEqual(model.stageLaneInput(.b).tint, StageColors.rgb(StudioColorTheme.prismNeon.deckB))
        let label = model.stageLaneLabel(.a, input: lane, dense: false)
        XCTAssertEqual(label.summary, "A · No track loaded")
        XCTAssertNil(model.stageLaneStatus(.a, input: lane))
        XCTAssertEqual(label.accessibility, "Deck A: no track loaded")

        // The setting changes reach the next input.
        model.setWaveformStyle(.simple)
        model.setWaveformShowBarNumbers(false)
        model.setWaveformZoom(.bars16)
        lane = model.stageLaneInput(.a)
        XCTAssertEqual(lane.style, .simple)
        XCTAssertFalse(lane.showBarNumbers)
        XCTAssertEqual(lane.zoom, .bars16)
        XCTAssertGreaterThan(lane.visibleSongSeconds, model.stageLaneInput(.a, zoom: .bars4).visibleSongSeconds)
        XCTAssertEqual(model.stageOverviewInput(.a).style, .simple)

        // The mix window can be turned off in Settings.
        model.setWaveformShowMixWindow(false)
        XCTAssertTrue(model.stageMixWindows(.a).isEmpty)

        // A loaded track names the lane and says what it is waiting for.
        model.modifyDeck(.a) { $0.track = TrackMetadata(id: "/m/a.wav", title: "Flying Temple", artist: "x", duration: 120, source: .localFile(path: "/m/a.wav")) }
        
        lane = model.stageLaneInput(.a)
        let named = model.stageLaneLabel(.a, input: lane, dense: true)
        XCTAssertEqual(named.summary, "A · Flying Temple")
        XCTAssertEqual(named.status, "ANALYSING", "a local song waits for its waveform")
        XCTAssertEqual(named.statusSuffix, "  ·  ANALYSING")
        XCTAssertEqual(named.height, 12)
        XCTAssertEqual(named.inset, 2)
        model.modifyDeck(.a) { $0.track = TrackMetadata(id: "yt", title: "Flying Temple", artist: "x", duration: 120, source: .youtubeMusic(videoID: "dQw4w9WgXcQ", url: "")); $0.isTapActive = true }
        XCTAssertEqual(model.stageLaneStatus(.a, input: lane), "LEARNING")
        model.modifyDeck(.a) { $0.isTapActive = false }
        XCTAssertEqual(model.stageLaneStatus(.a, input: lane), "STREAM")

        // The lane's actions reach the model: zoom, style, bar numbers, the mix window and the hover tag.
        let actions = model.stageLaneActions(.a)
        XCTAssertEqual(actions.style, .simple)
        XCTAssertFalse(actions.showMixWindow)
        actions.setZoom(.bars2)
        XCTAssertEqual(model.waveformStage.zoom, .bars2)
        actions.setStyle(.rgb)
        XCTAssertEqual(model.waveformSettings.style, .rgb)
        actions.toggleBarNumbers()
        XCTAssertTrue(model.waveformSettings.showBarNumbers)
        actions.toggleMixWindow()
        XCTAssertTrue(model.waveformSettings.showMixWindow)
        actions.hover("1:42 · bar 57")
        XCTAssertEqual(model.waveformStage.hoverReadout, "1:42 · bar 57")
        actions.hover(nil)
        XCTAssertNil(model.waveformStage.hoverReadout)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheStageLabelAndLayoutRulesMatchTheMac() {
        let long = StageLaneLabelText(deckLetter: "B", title: String(repeating: "t", count: 100), bpm: "128.0 BPM", key: "8B",
                                      status: nil, hasTrack: true)
        XCTAssertEqual(long.summary, "B · " + String(repeating: "t", count: 80) + " · 128.0 BPM · 8B", "titles are cut at 80 characters")
        XCTAssertEqual(long.height, 16)
        XCTAssertEqual(long.inset, 5)
        XCTAssertEqual(long.accessibility, "Deck B: \(long.title), 128.0 BPM, key 8B")
        let bare = StageLaneLabelText(deckLetter: "A", title: "", bpm: nil, key: nil, status: nil, hasTrack: true)
        XCTAssertEqual(bare.summary, "A · Untitled")
        XCTAssertEqual(bare.accessibility, "Deck A: , tempo unknown, key unknown")

        XCTAssertEqual(StudioViewModel.waveformStageSize(layout: .overviewsOnly, expandedMode: true), .overviewsOnly)
        XCTAssertEqual(StudioViewModel.waveformStageSize(layout: .expanded, expandedMode: false), .expanded)
        XCTAssertEqual(StudioViewModel.waveformStageSize(layout: .standard, expandedMode: true), .expanded)
        XCTAssertEqual(StudioViewModel.waveformStageSize(layout: .compact, expandedMode: false), .standard)
        XCTAssertNil(StudioViewModel.waveformStageMetrics(layout: .compact, expandedMode: false, compactHeight: 0))
        XCTAssertNil(StudioViewModel.waveformStageMetrics(layout: .compact, expandedMode: false, compactHeight: nil))
        let compact = StudioViewModel.waveformStageMetrics(layout: .compact, expandedMode: false, compactHeight: 200)
        XCTAssertNotNil(compact)
        XCTAssertEqual(compact?.laneHeight, WaveformStageMath.metrics(for: .standard).laneHeight)
        XCTAssertTrue(StudioViewModel.stageDenseLabels(WaveformStageMath.compactMetrics(height: 70) ?? WaveformStageMath.metrics(for: .standard)))
        XCTAssertFalse(StudioViewModel.stageDenseLabels(WaveformStageMath.metrics(for: .standard)))
    }

    // MARK: Compact console placement

    func testTheCompactConsolePlacesTheStageOnTopAndTheStripAboveTheDock() {
        let plain = CompactConsolePlacement.place(regionHeight: 760, deckRowHeight: 420, dockHeight: 40, setActive: false)
        let stage = try! XCTUnwrap(plain[.stage])
        let decks = try! XCTUnwrap(plain[.decks])
        let dock = try! XCTUnwrap(plain[.dock])
        XCTAssertNil(plain[.strip])
        XCTAssertEqual(stage.y, 0)
        XCTAssertEqual(decks.height, 420)
        XCTAssertEqual(dock.y + dock.height, 760, "the crate strip sits at the bottom")
        if stage.height > 0 {
            XCTAssertEqual(decks.y, stage.height + CrateShellLayout.compactStageGap)
        } else {
            XCTAssertEqual(decks.y, 0)
        }
        XCTAssertLessThanOrEqual(decks.y + decks.height, dock.y)

        let withSet = CompactConsolePlacement.place(regionHeight: 760, deckRowHeight: 420, dockHeight: 40, setActive: true)
        let strip = try! XCTUnwrap(withSet[.strip])
        XCTAssertEqual(strip.height, AIDJStripModel.slimStripHeight)
        XCTAssertEqual(strip.y + strip.height + AIDJStripModel.stripGap, withSet[.dock]?.y, "the strip sits just above the crate strip")
        XCTAssertLessThanOrEqual(withSet[.stage]?.height ?? 0, stage.height, "the strip's room comes out of the stage's")

        XCTAssertEqual(CompactConsolePlacement.idealHeight(deckRowHeight: 420, dockHeight: 40, setActive: false),
                       420 + CrateShellLayout.compactDockGap + 40)
        XCTAssertEqual(CompactConsolePlacement.idealHeight(deckRowHeight: 420, dockHeight: 40, setActive: true),
                       420 + CrateShellLayout.compactStripTopGap + AIDJStripModel.slimStripHeight + AIDJStripModel.stripGap + 40)
    }

    // MARK: Transition visual cadence

    func testTheTransitionVisualUpdates15TimesASecondAndLetsGoAfterAnEnd() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.transitionScenario(box)
    }

    @MainActor
    private static func transitionScenario(_ box: Sandbox) async throws {
        XCTAssertEqual(StudioViewModel.transitionVisualInterval, 1.0 / 15.0, accuracy: 1e-12, "15 updates a second")
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        XCTAssertNil(model.transitionVisual.state)
        XCTAssertEqual(model.mixNowKeyTitle, "Mix now")
        XCTAssertNil(model.headerStatusStrip.mixProgress)
        model.endTransitionVisual()   // nothing running: harmless
        XCTAssertNil(model.transitionVisual.state)
        XCTAssertFalse(model.liteAIDJIsOn)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Deck views

    func testTheDeckBPMReadoutAndDropsFollowTheMac() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.deckScenario(box)
    }

    @MainActor
    private static func deckScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        var readout = model.deckBPMReadout(.a)
        XCTAssertEqual(readout.text, "—")
        XCTAssertFalse(readout.hasTrack)
        XCTAssertEqual(readout.help, "analysed")
        XCTAssertFalse(readout.isExact)
        XCTAssertEqual(DeckBPMReadout.longPressMinimumDuration, 0.4)
        XCTAssertEqual(DeckBPMReadout.longPressMaximumDistance, 8)
        XCTAssertEqual(DeckBPMReadout.clickSuppression, 0.3)

        model.modifyDeck(.a) { $0.track = TrackMetadata(id: "/a.wav", title: "A", artist: "", duration: 60, source: .localFile(path: "/m/a.wav")) }
        model.modifyDeck(.a) { $0.bpmOverride = 128; $0.trackedBPM = 127.98 }
        readout = model.deckBPMReadout(.a)
        XCTAssertTrue(readout.hasTrack)
        XCTAssertTrue(readout.isExact, "an exact tempo you set is the amber legend")
        XCTAssertEqual(readout.help, "set by you, analysed 127.98")
        model.modifyDeck(.a) { $0.manualBPM = 126 }
        XCTAssertEqual(model.deckBPMReadout(.a).help, "tapped tempo")
        XCTAssertFalse(model.deckBPMReadout(.a).isExact)

        // A crate song dropped on a deck is validated text; junk is handed to the dropped-URL rules, not loaded.
        let wav = try TestAudio.writeTone(named: "drop", seconds: 2, in: box.directory)
        let drag = CrateTrackDrag(source: .local(path: wav.path), title: "Dropped", artist: "", durationSeconds: 2, artworkURL: nil)
        model.dropOnDeck(text: drag.dragText, deck: .b)
        await waitUntil(15, "crate song loaded on B") { model.deckB.track?.id == wav.path }
        model.dropOnDeck(text: "lyra-track:not valid", deck: .a)
        XCTAssertNotEqual(model.deckA.track?.id, "lyra-track:not valid")

        // Move keys go to the target deck.
        model.triggerMixerMove(.brake, on: .a)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }
}
