import XCTest
import LyraCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// The merged AI DJ (one switch with the Autopilot, the setup, "When the queue ends"), its setup panel's state and the
/// header's AI DJ key (Mac: StudioViewModel+AIDJMerge.swift, AIDJSetupPanel, AIDJSetupSections, TopBarControls).
final class OverhaulAIDJTests: XCTestCase {

    // MARK: One switch

    func testTheAIDJAndTheAutopilotAreOneSwitch() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.oneSwitchScenario(box)
    }

    @MainActor
    private static func oneSwitchScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()
        defer { model.shutdown() }

        XCTAssertFalse(model.isAIDJOn)
        XCTAssertEqual(model.aiDJSetup.source, .yourQueue, "My queue is the default source")
        XCTAssertEqual(model.aiDJSetup.whenQueueEnds, .keepGoing)

        // The AI DJ key: starts the queue-only session and the Autopilot together.
        model.setAIDJ(on: true)
        XCTAssertTrue(model.isAIDJOn)
        XCTAssertTrue(model.autopilotIsEnabled, "the Autopilot is on whenever the AI DJ is")
        XCTAssertEqual(model.aiDJMerge.sessionSource, .yourQueue)
        XCTAssertTrue(model.aiDJSession.isQueueDriven)
        XCTAssertEqual(model.statusMessage, "AI DJ on: mixing your queue")
        XCTAssertTrue(model.aiDJMerge.keyStatus.isOn)
        XCTAssertTrue(model.crateAICard(next: nil).isOn)
        XCTAssertNotNil(model.crateCollapsedAIReadout())
        model.setAIDJ(on: true)   // already on: nothing happens

        model.setAIDJ(on: false)
        XCTAssertFalse(model.isAIDJOn)
        XCTAssertFalse(model.autopilotIsEnabled)
        XCTAssertNil(model.aiDJMerge.sessionSource)
        XCTAssertEqual(model.statusMessage, "AI DJ off")
        XCTAssertFalse(model.aiDJMerge.keyStatus.isOn)
        XCTAssertNil(model.crateCollapsedAIReadout(), "the strip's readout is shown only while the AI DJ is on")

        // The AUTO route (key, menu, Lite mode, a lesson) is the same switch: on starts the session, off ends it.
        model.toggleAutopilot()
        XCTAssertTrue(model.isAIDJOn)
        XCTAssertEqual(model.aiDJMerge.sessionSource, .yourQueue)
        model.toggleAutopilot()
        XCTAssertFalse(model.isAIDJOn)
        XCTAssertNil(model.aiDJMerge.sessionSource)

        // toggleAIDJ is the key itself.
        model.toggleAIDJ()
        XCTAssertTrue(model.isAIDJOn)
        model.toggleAIDJ()
        XCTAssertFalse(model.isAIDJOn)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testWhenTheQueueEndsFollowsTheSettingsAndARunningSession() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.queueEndScenario(box)
    }

    @MainActor
    private static func queueEndScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()
        defer { model.shutdown() }

        XCTAssertTrue(model.crateWhenItEndsLine.keepsGoing)
        XCTAssertEqual(model.crateWhenItEndsLine.text, WhenItEndsLine.text(.keepGoing, genre: nil))
        model.setAIDJ(on: true)
        XCTAssertEqual(model.aiDJSession.whenQueueEnds, .keepGoing)

        // One click flips it; the stored Autopilot setting moves with it and the running session follows at once.
        model.toggleWhenQueueEnds()
        XCTAssertEqual(model.aiDJSetup.whenQueueEnds, .stop)
        XCTAssertFalse(model.settings.autopilot.continueWhenQueueEnds)
        XCTAssertEqual(model.aiDJSession.whenQueueEnds, .stop)
        XCTAssertFalse(model.crateWhenItEndsLine.keepsGoing)
        XCTAssertEqual(model.crateWhenItEndsLine.help, WhenItEndsLine.help(.stop))

        // The old Settings toggle (the same stored value) is seen by the setup too.
        model.updateAutopilotSettings { $0.continueWhenQueueEnds = true }
        XCTAssertEqual(model.aiDJSetup.whenQueueEnds, .keepGoing)
        XCTAssertEqual(model.aiDJSession.whenQueueEnds, .keepGoing)

        // The genre "When it ends" names: a set's own genre when it picks songs for you, else what was heard.
        model.updateAIDJSetup { $0.source = .pickForMe; $0.request.genre = .hipHop }
        XCTAssertEqual(model.crateWhenItEndsGenre(), AIDJGenre.hipHop.displayName)
        model.setAIDJ(on: false)
        model.updateAIDJSetup { $0.source = .yourQueue }
        XCTAssertNil(model.crateWhenItEndsGenre())
        model.aiDJMerge.lastGenreGuess = AIDJGenreGuess(genre: .ethiopian, confidence: 0.9, evidence: .tags)
        XCTAssertEqual(model.crateWhenItEndsGenre(), "Ethiopian")
        XCTAssertEqual(model.crateAICard(next: "Next Song").isOn, false)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheSetupObservableOnlyPublishesWhenTheSetupChanges() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.setupPublisherScenario(box)
    }

    @MainActor
    private static func setupPublisherScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        var seen: [AIDJSetup] = []
        let token = model.aiDJSetupDidChange.sink { seen.append($0) }
        defer { token.cancel() }
        XCTAssertEqual(seen.count, 1, "the current value first")
        model.updateSettings { $0.waveform.showBarNumbers.toggle() }
        XCTAssertEqual(seen.count, 1, "an unrelated setting is not a setup change")
        model.updateAIDJSetup { $0.mixing.style = .cut }
        XCTAssertEqual(seen.count, 2)
        XCTAssertEqual(seen.last?.mixing.style, .cut)
        model.updateAIDJSetup { $0.mixing.style = .cut }
        XCTAssertEqual(seen.count, 2, "the same value is not stored again")
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    // MARK: Setup panel

    func testTheSetupPanelOpensOnTheRightTabAndStartsFromTheStoredSetup() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.panelScenario(box)
    }

    @MainActor
    private static func panelScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()
        defer { model.shutdown() }
        let panel = model.aiDJPanel
        XCTAssertFalse(panel.isOpen)

        model.toggleAIDJSetupFromKey()
        XCTAssertTrue(panel.isOpen)
        XCTAssertEqual(panel.tab, .setup)
        XCTAssertEqual(model.aiDJConnection, .notConfigured, "opening it tests the connection (no key saved)")
        model.toggleAIDJSetupFromKey()
        XCTAssertFalse(panel.isOpen)

        // The live strip's "Panel" button opens the Live tab only while a set runs.
        model.openAIDJLivePanel()
        XCTAssertFalse(panel.isOpen)
        XCTAssertEqual(model.aiDJPanelInitialTab(requested: .live), .setup)
        model.toggleAIDJFromSetupPanel()      // start from the setup
        XCTAssertTrue(model.isAIDJOn)
        model.openAIDJLivePanel()
        XCTAssertTrue(panel.isOpen)
        XCTAssertEqual(panel.tab, .live)
        XCTAssertEqual(model.aiDJPanelInitialTab(requested: .live), .live)
        XCTAssertTrue(model.aiDJContinuationPickerIsVisible)
        XCTAssertEqual(model.aiDJContinuationGenreName, "Reading the songs")
        XCTAssertEqual(model.aiDJLiveQueueTags.first, "MY QUEUE")
        XCTAssertFalse(model.aiDJLiveShowsEnergyCurve, "a run that mixes your queue has no set arc")
        XCTAssertEqual(model.aiDJSetupPrimaryActionTitle, AIDJSetupPanelModel.primaryActionTitle(isOn: true))

        // The session ends: the panel falls back to Setup.
        model.toggleAIDJFromSetupPanel()
        XCTAssertFalse(model.isAIDJOn)
        model.aiDJSessionActiveDidChange(false)
        XCTAssertEqual(panel.tab, .setup)
        XCTAssertFalse(model.aiDJContinuationPickerIsVisible)

        // The connection line's "Settings" button closes the popover and opens Settings.
        panel.isOpen = true
        model.openAIDJSettingsFromPanel()
        XCTAssertFalse(panel.isOpen)
        XCTAssertTrue(model.showSettings)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheVibeAndTheStyleBiasAreEditedThroughTheSanitiser() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.editorScenario(box)
    }

    @MainActor
    private static func editorScenario(_ box: Sandbox) async throws {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        let editor = model.aiDJSetupEditor
        model.updateAIDJSetup { $0.request.vibe = "wedding" }
        model.aiDJSetupPanelDidAppear()
        XCTAssertEqual(editor.vibeDraft, "wedding", "the field starts from the stored vibe")

        // The field is cut at the Mac's limit; a store cleans line breaks and runs of spaces.
        editor.setVibeDraft(String(repeating: "a", count: 250))
        XCTAssertEqual(editor.vibeDraft.count, AIDJSetupPanelModel.maxVibeLength)
        editor.setVibeDraft("  after \n\n party   high energy ")
        model.commitAIDJVibe()
        XCTAssertEqual(model.aiDJSetup.request.vibe, "after party high energy")

        // A start stores a field still being edited first.
        editor.setVibeDraft("sunset set")
        let notified = Counter()
        let observer = NotificationCenter.default.addObserver(forName: .lyraAIDJSetupWillStart, object: nil, queue: nil) { _ in
            notified.value += 1
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        model.start()
        defer { model.shutdown() }
        model.toggleAIDJFromSetupPanel()
        XCTAssertEqual(model.aiDJSetup.request.vibe, "sunset set")
        XCTAssertEqual(notified.value, 1)
        model.setAIDJ(on: false)

        // The Traditional / Electronic slider is remembered while the genre is not Ethiopian.
        model.updateAIDJRequest { $0.genre = .ethiopian; $0.styleBias = 0.6 }
        XCTAssertEqual(model.aiDJSetup.request.styleBias, 0.6)
        XCTAssertEqual(editor.rememberedStyleBias, 0.6)
        model.updateAIDJRequest { $0.genre = .pop }
        XCTAssertEqual(model.aiDJSetup.request.styleBias, 0, "stored as 0 where it does not apply")
        XCTAssertEqual(editor.rememberedStyleBias, 0.6)
        model.updateAIDJRequest { $0.genre = .ethiopian }
        XCTAssertEqual(model.aiDJSetup.request.styleBias, 0.6, "switching genres and back does not lose it")

        // A bias slider stores once, when the drag ends.
        var draft = AIDJBiasDraft(stored: 0.6)
        XCTAssertNil(draft.valueToCommit())
        draft.setEditing(true)
        draft.draft = 0.9
        draft.storedDidChange(to: 0.7)
        XCTAssertEqual(draft.draft, 0.9, "a stored change does not move a slider being dragged")
        draft.setEditing(false)
        XCTAssertEqual(draft.valueToCommit(), 0.9)
        draft.storedDidChange(to: 0.9)
        XCTAssertNil(draft.valueToCommit())
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }

    func testTheConnectionLineSaysWhatTheStatusMeans() {
        XCTAssertEqual(AIDJConnectionLine.headline(.ready(provider: "Anthropic", model: "x")), "AI connected · Anthropic · Ready")
        XCTAssertEqual(AIDJConnectionLine.headline(.checking), "Checking the AI connection…")
        XCTAssertEqual(AIDJConnectionLine.headline(.failed("no")), "AI not connected")
        XCTAssertEqual(AIDJConnectionLine.headline(.notConfigured), "No AI key yet")
        XCTAssertEqual(AIDJConnectionLine.headline(.ready(provider: "A", model: ""), active: true), "Playing a set")
        XCTAssertEqual(AIDJConnectionLine.detail(.ready(provider: "A", model: "")), "The AI DJ will choose each transition.")
        XCTAssertEqual(AIDJConnectionLine.detail(.ready(provider: "A", model: "m1")), "Model: m1. The AI DJ will choose each transition.")
        XCTAssertNil(AIDJConnectionLine.detail(.checking))
        XCTAssertEqual(AIDJConnectionLine.detail(.failed("Key rejected.")), "Key rejected. The AI DJ still works from the playbook and the ranking.")
        XCTAssertEqual(AIDJConnectionLine.led(.checking), .amber)
        XCTAssertEqual(AIDJConnectionLine.led(.failed("x")), .red)
        XCTAssertFalse(AIDJConnectionLine.isLit(.notConfigured))
        XCTAssertTrue(AIDJConnectionLine.isLit(.checking))
        XCTAssertEqual(AIDJConnectionLine.actions(.failed("x")), [.retry, .openSettings])
        XCTAssertEqual(AIDJConnectionLine.actions(.notConfigured), [.openSettings])
        XCTAssertEqual(AIDJConnectionLine.actions(.checking), [])
    }

    // MARK: Header AI DJ key and the AI DJ placement

    func testTheHeaderKeyLampAndTheStripPlacementFollowTheMac() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        try await Self.lampScenario(box)
    }

    @MainActor
    private static func lampScenario(_ box: Sandbox) async throws {
        XCTAssertEqual(HeaderAIDJLamp.make(for: .off), HeaderAIDJLamp(colour: .green, isLit: false))
        XCTAssertEqual(HeaderAIDJLamp.make(for: .green), HeaderAIDJLamp(colour: .green, isLit: true))
        XCTAssertEqual(HeaderAIDJLamp.make(for: .amber), HeaderAIDJLamp(colour: .amber, isLit: true))
        XCTAssertEqual(HeaderAIDJLamp.make(for: .red), HeaderAIDJLamp(colour: .red, isLit: true))

        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.start()
        defer { model.shutdown() }
        XCTAssertEqual(model.headerAIDJLamp, HeaderAIDJLamp(colour: .green, isLit: false))
        XCTAssertEqual(model.headerAIDJKeyCopy.subtitle, HeaderAIDJKeyCopy.subtitle(for: .off))

        // The live strip shows above the open crate only while a set runs and the region can hold it.
        XCTAssertFalse(model.aiDJStripShowsAboveCrate(regionHeight: 800, isCrateExpanded: true))
        XCTAssertFalse(model.aiDJCollapsedSlotShowsStrip(gapHeight: 200))
        model.setAIDJ(on: true)
        XCTAssertTrue(model.aiDJStripShowsAboveCrate(regionHeight: 800, isCrateExpanded: true))
        XCTAssertFalse(model.aiDJStripShowsAboveCrate(regionHeight: 100, isCrateExpanded: true), "the crate keeps its floor")
        XCTAssertFalse(model.aiDJStripShowsAboveCrate(regionHeight: 800, isCrateExpanded: false))
        XCTAssertTrue(model.aiDJCollapsedSlotShowsStrip(gapHeight: StudioViewModel.aiDJLiveStripSlimHeight + 4))
        XCTAssertFalse(model.aiDJCollapsedSlotShowsStrip(gapHeight: StudioViewModel.aiDJLiveStripSlimHeight + 3))
        XCTAssertEqual(model.headerAIDJLamp.isLit, true)
        UserDefaults(suiteName: box.suiteName)?.removePersistentDomain(forName: box.suiteName)
    }
}
