import XCTest
import LyraWinUI
import LyraWinAppModel
import LyraCore
@testable import LyraWinConsole

/// The AI DJ panel: Setup bindings, the one-switch flow, the connection line, and the API key going only to the secret
/// store.
@MainActor
final class AIDJPanelTests: XCTestCase {
    private func makePanel(_ model: StudioViewModel) -> (Window, AIDJPanelView) {
        let window = OverlayEnv.window(520, 900)
        let panel = AIDJPanelView(model: model)
        window.rootView.addSubview(panel)
        panel.frame = Rect(20, 20, 480, 860)
        return (window, panel)
    }

    private func button(_ root: View, _ title: String) -> OvButton? {
        OverlayEnv.descendants(of: root, OvButton.self).first { $0.title == title && !$0.isHidden }
    }

    /// A real click through the window's input routing.
    private func click(_ window: Window, _ view: View, at local: Point? = nil) {
        let p = view.convertToWindow(local ?? view.bounds.center)
        window.dispatchMouseDown(at: p)
        window.dispatchMouseUp(at: p)
    }

    // MARK: Presentation

    func testPanelFollowsTheModelsOpenStateAndTab() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        XCTAssertTrue(panel.isHidden)
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        XCTAssertFalse(panel.isHidden)
        XCTAssertEqual(model.aiDJPanel.tab, .setup)
        XCTAssertEqual(AIDJPanelView.width, 460)
        XCTAssertLessThanOrEqual(panel.preferredHeight, 520 + 200, "the scrolling body never grows past 520 dp")
        // No tab group while no run is active.
        XCTAssertTrue(OverlayEnv.descendants(of: panel, OvTabs.self).first { $0.items == ["Setup", "Live"] }!.isHidden)
        model.aiDJPanel.isOpen = false
        panel.refresh()
        XCTAssertTrue(panel.isHidden)
    }

    func testHeaderShowsStartThenTurnOff() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        XCTAssertEqual(model.aiDJSetupPrimaryActionTitle, "Start AI DJ")
        XCTAssertNotNil(button(panel, "Start AI DJ"))
        // The one switch: the same call the mixer key makes.
        let primary = button(panel, "Start AI DJ")!
        click(window, primary)
        XCTAssertTrue(model.isAIDJOn, "Start AI DJ starts the run")
        panel.refresh()
        XCTAssertEqual(model.aiDJSetupPrimaryActionTitle, "Turn off")
        XCTAssertNotNil(button(panel, "Turn off"))
        XCTAssertFalse(OverlayEnv.descendants(of: panel, OvTabs.self).first { $0.items == ["Setup", "Live"] }!.isHidden,
                       "a Setup / Live tab group appears while a run is active")
        click(window, button(panel, "Turn off")!)
        XCTAssertFalse(model.isAIDJOn)
        panel.refresh()
        XCTAssertNotNil(button(panel, "Start AI DJ"))
    }

    // MARK: Setup bindings

    func testSourceAndPickForMeChoicesWriteTheStoredSetup() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        XCTAssertEqual(model.aiDJSetup.source, .yourQueue)
        // "Pick for me" through a real click on the second tab.
        let source = OverlayEnv.descendants(of: panel, AIDJChoiceRow<AIDJSourceKind>.self).first!
        click(window, source.tabs, at: source.tabs.tabRect(1).center)
        XCTAssertEqual(model.aiDJSetup.source, .pickForMe)
        panel.refresh()
        OverlayEnv.render(window)

        let genre = OverlayEnv.descendants(of: panel, AIDJChoiceRow<AIDJGenre>.self)
        XCTAssertEqual(genre.count, 2, "genres sit in two rows of three")
        genre[1].tabs.onChange?(0)          // the second row's first tab: R&B
        XCTAssertEqual(model.aiDJSetup.request.genre, .rnb)

        OverlayEnv.descendants(of: panel, AIDJChoiceRow<Int>.self).first!.tabs.onChange?(4)
        XCTAssertEqual(model.aiDJSetup.request.lengthMinutes, 0, "Endless")
        OverlayEnv.descendants(of: panel, AIDJChoiceRow<AIDJMode>.self).first!.tabs.onChange?(1)
        XCTAssertEqual(model.aiDJSetup.request.mode, .coPilot)
        let explicit = OverlayEnv.descendants(of: panel, OvSwitchRow.self).first!
        explicit.toggle.onChange?(false)
        XCTAssertFalse(model.aiDJSetup.request.allowExplicit)
    }

    func testMixingAndQueueEndChoicesWriteTheStoredSetup() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        OverlayEnv.descendants(of: panel, AIDJChoiceRow<TransitionStyle>.self).first!.tabs.onChange?(4)
        XCTAssertEqual(model.aiDJSetup.mixing.style, .cut)
        OverlayEnv.descendants(of: panel, AIDJChoiceRow<Double>.self).first!.tabs.onChange?(0)
        XCTAssertEqual(model.aiDJSetup.mixing.blendBeats, AIDJMixingSetup.blendChoices[0])
        OverlayEnv.descendants(of: panel, AIDJChoiceRow<AutopilotTempoMode>.self).first!.tabs.onChange?(0)
        XCTAssertEqual(model.aiDJSetup.mixing.tempoMode, .holdNative)
        OverlayEnv.descendants(of: panel, AIDJChoiceRow<EnergyArc>.self).first!.tabs.onChange?(2)
        XCTAssertEqual(model.aiDJSetup.mixing.arc, .peakThenCool)
        OverlayEnv.descendants(of: panel, AIDJChoiceRow<AIDJQueueEndBehavior>.self).first!.tabs.onChange?(1)
        XCTAssertEqual(model.aiDJSetup.whenQueueEnds, .stop)
        panel.refresh()
        // The panel reads it back.
        XCTAssertEqual(OverlayEnv.descendants(of: panel, AIDJChoiceRow<TransitionStyle>.self).first!.tabs.selectedIndex, 4)
    }

    func testVibeIsCappedAndStoredOnReturnAndOnBlur() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.updateAIDJSetup { $0.source = .pickForMe }
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        let field = OverlayEnv.descendants(of: panel, TextField.self).first!
        field.onChange?("  wedding   after-party \n high energy ")
        field.onCommit?(field.text)
        XCTAssertEqual(model.aiDJSetup.request.vibe, "wedding after-party high energy", "whitespace is cleaned before it is stored")

        let long = String(repeating: "x", count: 300)
        field.onChange?(long)
        XCTAssertEqual(model.aiDJSetupEditor.vibeDraft.count, AIDJSetupPanelModel.maxVibeLength)
        XCTAssertEqual(field.text.count, 200, "the field is cut back to the limit")
        // Losing focus stores it (the field's blur hook).
        window.makeFirstResponder(field)
        window.makeFirstResponder(nil)
        XCTAssertEqual(model.aiDJSetup.request.vibe.count, 200)
    }

    func testStyleBiasStoresOnceWhenTheDragEnds() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.updateAIDJSetup { $0.source = .pickForMe }
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        XCTAssertEqual(model.aiDJSetup.request.genre, .ethiopian)
        let rows = OverlayEnv.descendants(of: panel, AIDJBiasRow.self)
        XCTAssertEqual(rows.count, 2, "Era, and Traditional / Electronic for Ethiopian")
        let style = rows[1]
        // Dragging changes the draft only.
        style.slider.onChange?(0.5)
        XCTAssertEqual(model.aiDJSetup.request.styleBias, 0)
        style.slider.onCommit?(0.5)
        XCTAssertEqual(model.aiDJSetup.request.styleBias, 0.5)
        // Another genre keeps no style bias in the request but remembers the position.
        model.updateAIDJRequest { $0.genre = .pop }
        XCTAssertEqual(model.aiDJSetup.request.styleBias, 0)
        panel.refresh()
        XCTAssertTrue(OverlayEnv.descendants(of: panel, AIDJBiasRow.self)[1].isHidden)
        model.updateAIDJRequest { $0.genre = .ethiopian }
        XCTAssertEqual(model.aiDJSetup.request.styleBias, 0.5, accuracy: 1e-9, "the remembered position comes back")
    }

    func testBiasEditsInProgressAreStoredBeforeAStart() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.updateAIDJSetup { $0.source = .pickForMe }
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        let era = OverlayEnv.descendants(of: panel, AIDJBiasRow.self)[0]
        era.slider.onChange?(-0.75)                       // dragging, not released
        NotificationCenter.default.post(name: .lyraAIDJSetupWillStart, object: nil)
        await OverlayEnv.flush()
        XCTAssertEqual(model.aiDJSetup.request.eraBias, -0.75, accuracy: 1e-9)
    }

    // MARK: Connection line

    func testConnectionLineStatesAndButtons() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.openAIDJSetup()
        panel.refresh()
        OverlayEnv.render(window)
        let line = OverlayEnv.descendants(of: panel, AIDJConnectionLineView.self).first!

        model.aiDJConnection = .notConfigured
        line.update(model.aiDJConnection)
        XCTAssertNotNil(button(line, "Open Settings"))
        XCTAssertNil(button(line, "Retry"))

        model.aiDJConnection = .failed("The key was refused.")
        line.update(model.aiDJConnection)
        XCTAssertNotNil(button(line, "Retry"))
        XCTAssertNotNil(button(line, "Settings"))

        model.aiDJConnection = .ready(provider: "OpenRouter", model: "m")
        line.update(model.aiDJConnection)
        XCTAssertTrue(OverlayEnv.descendants(of: line, OvButton.self).isEmpty)
        XCTAssertEqual(AIDJConnectionLine.headline(model.aiDJConnection), "AI connected · OpenRouter · Ready")
    }

    func testOpenSettingsFromTheConnectionLineClosesThePanelAndOpensSettings() async {
        let model = OverlayEnv.makeChosenModel()
        let (window, panel) = makePanel(model)
        model.openAIDJSetup()
        model.aiDJConnection = .notConfigured
        panel.refresh()
        OverlayEnv.render(window)
        click(window, button(panel, "Open Settings")!)
        XCTAssertTrue(model.showSettings)
        XCTAssertFalse(model.aiDJPanel.isOpen)
    }

    // MARK: Keys

    private func settingsTab(_ model: StudioViewModel) -> (ConsoleOverlayHost, AIDJSettingsTab) {
        let window = OverlayEnv.window(900, 700)
        ConsoleOverlays.attach(to: window.rootView, model: model)
        OverlayEnv.render(window)
        let host = window.rootView.subviews.compactMap { $0 as? ConsoleOverlayHost }.first!
        host.settings.select(4)
        return (host, host.settings.tab(4) as! AIDJSettingsTab)
    }

    func testDummyKeyGoesToTheSecretStoreAndTheFieldIsCleared() async {
        let secrets = InMemorySecretStore()
        let model = OverlayEnv.makeChosenModel(secrets: secrets)
        let (_, tab) = settingsTab(model)
        let kind = model.settings.aiDJ.provider.kind
        let dummy = "dummy-key-not-a-real-secret-000"
        XCTAssertNil(secrets.secret(for: .aiProvider(kind)))
        XCTAssertTrue(tab.providerKey.field.isPassword, "the key field is a password field")

        tab.providerKey.field.text = "  " + dummy + "  "
        tab.providerKey.save()
        XCTAssertEqual(secrets.secret(for: .aiProvider(kind)), dummy, "stored trimmed, in the secret store")
        XCTAssertEqual(tab.providerKey.field.text, "", "the field is cleared")
        XCTAssertTrue(tab.providerKey.isSaved)
        XCTAssertTrue(tab.providerKey.field.isHidden, "the key is never shown back")
        // Nothing in the model's own settings holds the key.
        let settingsJSON = String(data: (try? JSONEncoder().encode(model.settings)) ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(settingsJSON.contains(dummy))

        tab.providerKey.remove()
        XCTAssertNil(secrets.secret(for: .aiProvider(kind)))
        XCTAssertFalse(tab.providerKey.isSaved)
    }

    func testReplaceAndEmptySaveBehave() async {
        let secrets = InMemorySecretStore()
        let model = OverlayEnv.makeChosenModel(secrets: secrets)
        let (_, tab) = settingsTab(model)
        let kind = model.settings.aiDJ.provider.kind
        tab.providerKey.field.text = "   "
        tab.providerKey.save()
        XCTAssertNil(secrets.secret(for: .aiProvider(kind)), "an empty key is not stored")
        tab.providerKey.field.text = "dummy-first-000"
        tab.providerKey.save()
        tab.providerKey.beginReplace()
        XCTAssertFalse(tab.providerKey.field.isHidden)
        XCTAssertEqual(tab.providerKey.field.text, "")
        XCTAssertEqual(secrets.secret(for: .aiProvider(kind)), "dummy-first-000", "Replace keeps the old key until a new one is saved")
        tab.providerKey.field.text = "dummy-second-000"
        tab.providerKey.save()
        XCTAssertEqual(secrets.secret(for: .aiProvider(kind)), "dummy-second-000")
    }

    func testKeysAreKeptPerProviderAndDataKeysHaveTheirOwnAccounts() async {
        let secrets = InMemorySecretStore()
        let model = OverlayEnv.makeChosenModel(secrets: secrets)
        let (_, tab) = settingsTab(model)
        tab.providerKey.field.text = "dummy-openrouter-000"
        tab.providerKey.save()
        // Switching provider shows that provider's own (empty) key row.
        tab.providerSelect.onSelect?(AIProviderKind.allCases.firstIndex(of: .groq)!)
        XCTAssertEqual(model.settings.aiDJ.provider.kind, .groq)
        XCTAssertFalse(tab.providerKey.isSaved)
        XCTAssertEqual(secrets.secret(for: .aiProvider(.openRouter)), "dummy-openrouter-000")
        tab.youtubeKey.field.text = "dummy-yt-000"
        tab.youtubeKey.save()
        tab.lastFMKey.field.text = "dummy-fm-000"
        tab.lastFMKey.save()
        XCTAssertEqual(secrets.secret(for: .youtubeDataAPI), "dummy-yt-000")
        XCTAssertEqual(secrets.secret(for: .lastFM), "dummy-fm-000")
        XCTAssertNil(secrets.secret(for: .aiProvider(.groq)))
    }

    func testProviderModelAndBaseURLReachTheSettings() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, tab) = settingsTab(model)
        tab.providerSelect.onSelect?(AIProviderKind.allCases.firstIndex(of: .ollama)!)
        XCTAssertEqual(model.settings.aiDJ.provider.kind, .ollama)
        tab.modelField.text = "  llama-test  "
        tab.modelField.onCommit?(tab.modelField.text)
        XCTAssertEqual(model.settings.aiDJ.provider.model, "llama-test")
        tab.baseURLField.text = "http://localhost:9999/v1"
        tab.baseURLField.onCommit?(tab.baseURLField.text)
        XCTAssertEqual(model.settings.aiDJ.provider.baseURL, "http://localhost:9999/v1")
        // The standard address is stored as "default" (empty).
        tab.baseURLField.text = AIProviderKind.ollama.defaultBaseURL
        tab.baseURLField.onCommit?(tab.baseURLField.text)
        XCTAssertEqual(model.settings.aiDJ.provider.baseURL, "")
    }

    func testTokenCapAndSetOptionsReachTheSettings() async {
        let model = OverlayEnv.makeChosenModel()
        let (_, tab) = settingsTab(model)
        tab.capTabs.onChange?(2)
        XCTAssertEqual(model.settings.aiDJ.sessionTokenCap, 1_000_000)
        tab.capTabs.onChange?(3)
        XCTAssertEqual(model.settings.aiDJ.sessionTokenCap, 0, "No cap")
        tab.timeoutTabs.onChange?(1)
        XCTAssertEqual(model.settings.aiDJ.coPilotTimeout, .playMyQueue)
        tab.keyLock.toggle.onChange?(false)
        XCTAssertFalse(model.settings.aiDJ.keyLockDuringSets)
    }

    // MARK: Live tab

    func testLiveTabAppearsForARunAndTheSessionEndingReturnsToSetup() async {
        let model = OverlayEnv.makeChosenModel()
        model.queue.addSampleSongs()
        let (window, panel) = makePanel(model)
        model.setAIDJ(on: true)
        model.openAIDJLivePanel()
        panel.refresh()
        OverlayEnv.render(window)
        XCTAssertEqual(model.aiDJPanel.tab, .live)
        XCTAssertNotNil(OverlayEnv.descendants(of: panel, AIDJLiveView.self).first { !$0.isHidden })
        // A run that mixes the queue has no "Surprise me" and no set arc.
        XCTAssertTrue(model.aiDJSession.isQueueDriven)
        XCTAssertNil(button(panel, "Surprise me"))
        XCTAssertEqual(OverlayEnv.descendants(of: panel, AIDJEnergyStrip.self).filter { !$0.isHidden }.count, 0)
        XCTAssertNotNil(button(panel, "Turn off"))
        XCTAssertNotNil(button(panel, "Skip"))

        model.setAIDJ(on: false)
        panel.refresh()
        XCTAssertEqual(model.aiDJPanel.tab, .setup, "the session ending returns the panel to Setup")
    }

    func testLiveStripFollowsTheRun() async {
        let model = OverlayEnv.makeChosenModel()
        model.queue.addSampleSongs()
        let strip = ConsoleOverlays.liveStrip(for: model)
        XCTAssertTrue(strip.isHidden, "no strip while the AI DJ is off")
        model.setAIDJ(on: true)
        strip.refresh()
        XCTAssertFalse(strip.isHidden)
        XCTAssertEqual(strip.frame.height, AIDJLiveStripView.height)
        XCTAssertEqual(strip.current?.isQueueDriven, true)
        XCTAssertEqual(strip.current?.showsSurprise, false, "no Surprise me while the AI DJ mixes your queue")
        let window = OverlayEnv.window(1300, 80)
        window.rootView.addSubview(strip)
        strip.frame = Rect(14, 20, 1272, 36)
        OverlayEnv.render(window)
        XCTAssertNotNil(button(strip, "Turn off"))
        XCTAssertNotNil(button(strip, "Panel"))
        XCTAssertNil(button(strip, "Surprise me"))
        click(window, button(strip, "Panel")!)
        XCTAssertTrue(model.aiDJPanel.isOpen)
        XCTAssertEqual(model.aiDJPanel.tab, .live)
        click(window, button(strip, "Turn off")!)
        XCTAssertFalse(model.aiDJSession.isActive)
        strip.refresh()
        XCTAssertTrue(strip.isHidden)
    }
}
