import XCTest
import LyraCore
import LyraWinUI
import LyraWinAppModel
@testable import LyraWinConsole

/// A WARP (software) device shared by the console tests.
enum ConsoleTestEnv {
    nonisolated(unsafe) static let graphics: Graphics = {
        guard let g = Graphics(forceWARP: true) else { fatalError("WARP device unavailable") }
        return g
    }()
}

final class ConsoleBindingTests: XCTestCase {
    @MainActor private func make(width: Double = 1440, height: Double = 900, lite: Bool = false) -> (StudioViewModel, ConsoleRootView, Window) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-console-test-" + UUID().uuidString)
        let model = StudioViewModel(environment: .isolated(directory: dir))
        model.updateSettings { $0.interfaceModeChosen = true; $0.interfaceMode = lite ? .lite : .advanced }
        let window = Window(headlessGraphics: ConsoleTestEnv.graphics, size: Size(width, height))
        let console = ConsoleRootView(model: model)
        window.rootView.addSubview(console)
        console.frame = window.rootView.bounds
        console.attach(to: window)
        window.rootView.layoutIfNeeded()
        return (model, console, window)
    }

    /// Drags a control from its centre by (dx, dy) through the window's real mouse routing.
    @MainActor private func drag(_ v: View, in window: Window, from: Point? = nil, dx: Double, dy: Double = 0) {
        let start = v.convertToWindow(from ?? Point(v.bounds.midX, v.bounds.midY))
        window.dispatchMouseDown(at: start)
        let steps = 6
        for i in 1...steps {
            window.dispatchMouseMove(at: Point(start.x + dx * Double(i) / Double(steps), start.y + dy * Double(i) / Double(steps)))
        }
        window.dispatchMouseUp(at: Point(start.x + dx, start.y + dy))
    }

    @MainActor private func click(_ v: View, in window: Window, at p: Point? = nil, button: MouseButton = .left) {
        let w = v.convertToWindow(p ?? Point(v.bounds.midX, v.bounds.midY))
        window.dispatchMouseDown(at: w, button: button)
        window.dispatchMouseUp(at: w, button: button)
    }

    // MARK: Mixer bindings

    @MainActor func testMovingTheCrossfaderUpdatesTheMasterParams() async {
        let (model, console, window) = make()
        XCTAssertEqual(model.masterParams.crossfader, 0, accuracy: 0.001)
        drag(console.mixer.crossfader, in: window, dx: 80)
        XCTAssertGreaterThan(model.masterParams.crossfader, 0.2)
        // Double-click resets to the centre.
        let c = console.mixer.crossfader
        let p = c.convertToWindow(Point(c.bounds.midX, c.bounds.midY))
        window.dispatchMouseDown(at: p, clicks: 2)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(model.masterParams.crossfader, 0, accuracy: 0.001)
    }

    @MainActor func testTheCrossfaderSnapsToItsCentreDetent() async {
        let (model, console, window) = make()
        drag(console.mixer.crossfader, in: window, dx: 2)
        XCTAssertEqual(model.masterParams.crossfader, 0, accuracy: 0.0001)
    }

    @MainActor func testChannelFaderAndKnobsBindToTheirDeck() async {
        let (model, console, window) = make()
        let ch = console.mixer.channels[.b]!
        XCTAssertEqual(model.deckState(.b).params.channelFader, 0.85, accuracy: 0.001)
        drag(ch.fader, in: window, from: Point(ch.fader.bounds.midX, ch.fader.capRect.midY), dx: 0, dy: 40)
        XCTAssertLessThan(model.deckState(.b).params.channelFader, 0.75)
        XCTAssertEqual(model.deckState(.a).params.channelFader, 0.85, accuracy: 0.001, "deck A is untouched")

        drag(ch.trim, in: window, dx: 0, dy: -45)      // up = more
        XCTAssertGreaterThan(model.deckState(.b).params.trimDB, 1)
        drag(ch.filter, in: window, dx: 0, dy: 60)     // down = less (low-pass)
        XCTAssertLessThan(model.deckState(.b).params.filter, -0.2)
        drag(console.mixer.channels[.a]!.hi, in: window, dx: 0, dy: -30)
        XCTAssertGreaterThan(model.deckState(.a).params.eqHigh, 1.1)
    }

    @MainActor func testClickingAnEQLabelKillsTheBand() async {
        let (model, console, window) = make()
        let label = console.mixer.channels[.a]!.midLabel
        XCTAssertFalse(model.deckState(.a).params.killMid)
        click(label, in: window)
        XCTAssertTrue(model.deckState(.a).params.killMid)
        console.syncNow()
        XCTAssertTrue(console.mixer.channels[.a]!.mid.isKilled, "a killed knob shows its red pointer")
        click(label, in: window)
        XCTAssertFalse(model.deckState(.a).params.killMid)
    }

    @MainActor func testMasterVolumeFaderBinds() async {
        let (model, console, window) = make()
        let f = console.header.master.fader
        XCTAssertEqual(model.masterParams.masterVolume, 0.9, accuracy: 0.001)
        drag(f, in: window, dx: -40)
        XCTAssertLessThan(model.masterParams.masterVolume, 0.8)
    }

    @MainActor func testTheCrossfaderCurveMenuSetsTheCurve() async {
        let (model, console, window) = make()
        click(console.mixer.crossfader, in: window, button: .right)
        XCTAssertTrue(console.popupLayer.isOpen)
        let menu = try! XCTUnwrap(console.popupLayer.content as? MenuView)
        let i = try! XCTUnwrap(menu.items.firstIndex { $0.title == CrossfaderCurve.sharpCut.rawValue })
        menu.pick(i)
        XCTAssertEqual(model.userCrossfaderCurve, .sharpCut)
        XCTAssertFalse(console.popupLayer.isOpen)
    }

    // MARK: Header

    @MainActor func testLiteHidesTheRecordKey() async {
        let (model, console, _) = make()
        XCTAssertFalse(console.header.record.isHidden)
        model.setInterfaceMode(.lite)
        console.syncNow()
        console.header.layoutIfNeeded()
        XCTAssertTrue(console.header.record.isHidden)
        XCTAssertTrue(console.deckA.isHidden)
        XCTAssertTrue(console.mixer.isHidden)
        XCTAssertFalse(console.liteHost.isHidden)
        model.setInterfaceMode(.advanced)
        console.syncNow()
        console.header.layoutIfNeeded()
        XCTAssertFalse(console.header.record.isHidden)
        XCTAssertFalse(console.deckA.isHidden)
        XCTAssertTrue(console.liteHost.isHidden)
    }

    /// Lite with the crate in Browse (the owner's 1.2.0 report: Lite's cards, AI DJ column and Up next strip drawn over the
    /// header and the crate): only the folded line, without SYNC, sits above the crate; Advanced gets its SYNC keys back.
    @MainActor func testLiteBrowseShowsTheFoldedLineWithoutSyncAndNothingSpillsOverTheCrate() async {
        let (model, console, _) = make()
        model.setInterfaceMode(.lite)
        model.crateBrowseState = .browse
        console.syncNow()
        console.layoutIfNeeded()
        XCTAssertTrue(console.liteHost.isHidden, "the Lite console is not drawn while the crate is open")
        XCTAssertFalse(console.foldedBar.isHidden)
        XCTAssertTrue(console.foldedBar.a.syncKey.isHidden && console.foldedBar.b.syncKey.isHidden, "Lite has no SYNC key")
        XCTAssertLessThanOrEqual(console.foldedBar.frame.maxY, console.crate.frame.minY)
        XCTAssertGreaterThanOrEqual(console.foldedBar.frame.minY, console.header.frame.maxY)
        // Every visible region sits inside the console, and none but the popup layer and the AI DJ panel overlaps the crate.
        for v in console.subviews where !v.isHidden && v !== console.crate && v !== console.popupLayer && v !== console.aiDJ {
            XCTAssertTrue(v.frame.intersection(console.crate.frame).isEmpty, "\(type(of: v)) overlaps the crate")
        }
        // The folded halves keep their parts inside the line.
        for half in [console.foldedBar.a, console.foldedBar.b] {
            for part in half.subviews where !part.isHidden {
                XCTAssertGreaterThanOrEqual(part.frame.minX, -0.5)
                XCTAssertLessThanOrEqual(part.frame.maxX, half.bounds.width + 0.5)
            }
        }

        model.setInterfaceMode(.advanced)
        console.syncNow()
        console.layoutIfNeeded()
        XCTAssertTrue(console.liteHost.isHidden)
        XCTAssertFalse(console.foldedBar.isHidden)
        XCTAssertFalse(console.foldedBar.a.syncKey.isHidden, "Advanced's folded line has SYNC")

        model.setInterfaceMode(.lite)
        model.crateBrowseState = .collapsed
        console.syncNow()
        console.layoutIfNeeded()
        XCTAssertFalse(console.liteHost.isHidden, "collapsed: the Lite console is back")
        XCTAssertTrue(console.foldedBar.isHidden)
    }

    @MainActor func testTheMoreMenuHasThreeGroupsAndRoutesToTheModel() async {
        let (model, console, window) = make()
        click(console.header.more, in: window)
        let menu = try! XCTUnwrap(console.popupLayer.content as? MenuView)
        let titles = menu.items.filter { $0.kind == .action }.map(\.title)
        XCTAssertEqual(titles, ["Lite", "Advanced", "Audio Routing…", "Compact Layout", "Settings…", "Learn Lyra…"])
        XCTAssertEqual(menu.items.filter { $0.kind == .separator }.count, 2)
        XCTAssertTrue(menu.items.first { $0.title == "Advanced" }!.isChecked)
        menu.pick(menu.items.firstIndex { $0.title == "Lite" }!)
        XCTAssertEqual(model.interfaceMode, .lite)
        XCTAssertEqual(console.model.interfaceMode, .lite)
        // In Lite the Compact row is gone.
        click(console.header.more, in: window)
        let lite = try! XCTUnwrap(console.popupLayer.content as? MenuView)
        XCTAssertFalse(lite.items.contains { $0.title.hasPrefix("Compact") })
    }

    @MainActor func testTheAIDJKeyRightClickMenu() async {
        let (_, console, window) = make()
        click(console.header.aiDJ, in: window, button: .right)
        let menu = try! XCTUnwrap(console.popupLayer.content as? MenuView)
        let titles = menu.items.filter { $0.kind == .action }.map(\.title)
        XCTAssertEqual(titles, ["Turn AI DJ On", "Skip to Next Mix", "AI DJ Setup…"])
        XCTAssertFalse(menu.items.first { $0.title == "Skip to Next Mix" }!.isEnabled, "skip is disabled while the AI DJ is off")
        XCTAssertEqual(console.header.aiDJ.sub.text, "Off · tap to set up")
    }

    @MainActor func testAnAIDJKeyClickOpensTheSetup() async {
        let (model, console, window) = make()
        XCTAssertFalse(model.aiDJPanel.isOpen)
        click(console.header.aiDJ.key, in: window)
        XCTAssertTrue(model.aiDJPanel.isOpen)
    }

    @MainActor func testStatusMessagesReplaceTheStripTitles() async {
        let (model, console, _) = make()
        model.startHeaderStatus()
        model.statusMessage = "Cued Deck A at 00:07"
        for _ in 0..<40 where model.headerStatusStrip.message == nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        console.syncNow()
        XCTAssertEqual(model.headerStatusStrip.message, "Cued Deck A at 00:07")
        XCTAssertEqual(console.header.strip.model.headerStatusStrip.message, "Cued Deck A at 00:07")
    }

    // MARK: Decks

    @MainActor func testSyncRightClickOffersTheThreeModes() async {
        let (_, console, window) = make()
        click(console.deckA.syncKey, in: window, button: .right)
        let menu = try! XCTUnwrap(console.popupLayer.content as? MenuView)
        XCTAssertEqual(menu.items.filter { $0.kind == .action }.count, 3)
        XCTAssertEqual(menu.items.filter { $0.isChecked }.count, 1)
    }

    @MainActor func testTheEffectKeyOpensTheEffectMenuAndPicksAnEffect() async {
        let (model, console, window) = make()
        // The chevron zone on the key's right edge opens the menu (the main area switches the effect on and off).
        let key = console.deckB.effectKey
        click(key, in: window, at: Point(key.bounds.width - 10, key.bounds.midY))
        let menu = try! XCTUnwrap(console.popupLayer.content as? EffectMenuView)
        XCTAssertEqual(menu.deck, .b)
        let mode = DeckFXMode.allCases.first { $0 != model.deckState(.b).params.fxMode }!
        let chip = menu.subviews.compactMap { $0 as? EffectChoice }.first { $0.title == mode.rawValue }!
        click(chip, in: window)
        XCTAssertEqual(model.deckState(.b).params.fxMode, mode)
    }

    @MainActor func testFXOnAndWetBind() async {
        let (model, console, window) = make()
        XCTAssertFalse(model.deckState(.a).params.fxEnabled)
        let key = console.deckA.effectKey
        click(key, in: window, at: Point(40, key.bounds.midY))
        XCTAssertTrue(model.deckState(.a).params.fxEnabled)
        drag(console.deckA.wet, in: window, dx: 0, dy: -50)
        XCTAssertGreaterThan(model.deckState(.a).params.fxWet, 0.5)
    }

    @MainActor func testTempoFaderBindsAndDoubleClickingTheRateResets() async {
        let (model, console, window) = make()
        let pitch = console.deckA.pitch
        drag(pitch, in: window, dx: 40)
        XCTAssertGreaterThan(model.deckState(.a).playbackRate, 1.0)
        let z = console.deckA.rateZone
        let p = z.convertToWindow(Point(z.bounds.midX, z.bounds.midY))
        window.dispatchMouseDown(at: p, clicks: 2)
        window.dispatchMouseUp(at: p)
        XCTAssertEqual(model.deckState(.a).playbackRate, 1.0, accuracy: 0.0005)
    }

    @MainActor func testTouchingADeckAimsTheMovesAtIt() async {
        let (model, console, window) = make()
        XCTAssertEqual(model.movesTargetDeck, .a)
        drag(console.mixer.channels[.b]!.fader, in: window, from: Point(22, console.mixer.channels[.b]!.fader.capRect.midY), dx: 0, dy: 20)
        XCTAssertEqual(model.movesTargetDeck, .b)
        console.syncNow()
        // Clicking the letter flips it back.
        let key = console.mixer.moves[0]
        click(key.letterZone, in: window)
        XCTAssertEqual(model.movesTargetDeck, .a)
    }

    @MainActor func testBPMReadoutLongPressAndTheClickThatFollowsIt() async {
        let (model, console, _) = make()
        let r = console.deckA.bpm
        var popovers = 0, menus = 0
        r.onOpenPopover = { popovers += 1 }
        r.onLongPress = { menus += 1 }
        // A plain click opens the popover.
        r.mouseDown(MouseEvent(location: Point(5, 5)))
        r.mouseUp(MouseEvent(location: Point(5, 5)))
        XCTAssertEqual(popovers, 1)
        // Holding it past 400 ms opens the menu; the release that follows is not a click.
        r.mouseDown(MouseEvent(location: Point(5, 5)))
        r.longPressElapsed(r.currentPressGenerationForTesting)
        r.mouseUp(MouseEvent(location: Point(5, 5)))
        XCTAssertEqual(menus, 1)
        XCTAssertEqual(popovers, 1, "the click after a long press is ignored")
        // Moving more than 8 dp cancels the long press.
        r.mouseDown(MouseEvent(location: Point(5, 5)))
        let g = r.currentPressGenerationForTesting
        r.mouseDragged(MouseEvent(location: Point(30, 5)))
        r.longPressElapsed(g)
        XCTAssertEqual(menus, 1)
        _ = model
    }

    // MARK: Folded decks

    @MainActor func testOpeningTheCrateFoldsTheDecks() async {
        let (model, console, _) = make(height: 1000)
        XCTAssertFalse(console.deckA.isHidden)
        XCTAssertTrue(console.foldedBar.isHidden)
        model.crateBrowseState = .browse
        console.syncNow()
        XCTAssertTrue(console.deckA.isHidden)
        XCTAssertTrue(console.mixer.isHidden)
        XCTAssertFalse(console.foldedBar.isHidden)
        XCTAssertEqual(console.foldedBar.frame, console.plan.folded)
        model.crateBrowseState = .collapsed
        console.syncNow()
        XCTAssertFalse(console.deckA.isHidden)
        XCTAssertTrue(console.foldedBar.isHidden)
    }

    // MARK: Drops

    @MainActor func testDroppingAnAudioFileOnADeckLoadsIt() async throws {
        let (model, console, window) = make()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drop-test-\(UUID().uuidString).wav")
        try Data(repeating: 0, count: 64).write(to: url)
        let p = console.deckB.convertToWindow(Point(100, 100))
        window.dispatchDragOver(at: p)
        XCTAssertTrue(console.deckB.dropHighlight)
        XCTAssertFalse(console.deckA.dropHighlight)
        window.dispatchDrop(at: p, .files([url.path]))
        XCTAssertFalse(console.deckB.dropHighlight, "the wash goes away on the drop")
        XCTAssertEqual(model.deckState(.b).track?.title, url.deletingPathExtension().lastPathComponent)
        XCTAssertNil(model.deckState(.a).track)
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: Shortcuts

    @MainActor func testShortcutKeyMapping() async {
        func act(_ k: UInt32, _ m: Modifiers = []) -> ConsoleShortcuts.Action? { ConsoleShortcuts.action(for: KeyEvent(keyCode: k, modifiers: m)) }
        XCTAssertEqual(act(Key.space), .shortcut(.playPauseA))
        XCTAssertEqual(act(Key.space, .shift), .shortcut(.playPauseB))
        XCTAssertEqual(act(ConsoleShortcuts.vkOem4), .shortcut(.nudgeLeft))
        XCTAssertEqual(act(ConsoleShortcuts.vkOem6), .shortcut(.nudgeRight))
        XCTAssertEqual(act(0x52, .control), .shortcut(.toggleRecording))
        XCTAssertEqual(act(0x4C, .control), .shortcut(.toggleLibrary))
        XCTAssertEqual(act(0x4B, .control), .shortcut(.openSearchK))
        XCTAssertEqual(act(0x46, .control), .shortcut(.openSearchF))
        XCTAssertEqual(act(0x4D, [.control, .shift]), .shortcut(.mixNow))
        XCTAssertEqual(act(0x41, [.control, .shift]), .aiDJToggle)
        XCTAssertEqual(act(Key.right, [.control, .shift]), .aiDJSkip)
        XCTAssertEqual(act(ConsoleShortcuts.vkComma, .control), .shortcut(.settings))
        XCTAssertEqual(act(0x31, .control), .modeLite)
        XCTAssertEqual(act(0x32, .control), .modeAdvanced)
        XCTAssertEqual(act(Key.escape), .shortcut(.escape))
        XCTAssertEqual(act(ConsoleShortcuts.f11), .fullscreen)
        XCTAssertNil(act(0x41), "a bare letter is not a shortcut")
        XCTAssertNil(act(Key.space, .alt))
    }

    @MainActor func testBracketKeysNudgeTheCrossfaderThroughTheWindow() async {
        let (model, _, window) = make()
        window.dispatchKeyDown(KeyEvent(keyCode: ConsoleShortcuts.vkOem6))
        XCTAssertEqual(model.masterParams.crossfader, 0.08, accuracy: 0.001)
        window.dispatchKeyDown(KeyEvent(keyCode: ConsoleShortcuts.vkOem4))
        window.dispatchKeyDown(KeyEvent(keyCode: ConsoleShortcuts.vkOem4))
        XCTAssertEqual(model.masterParams.crossfader, -0.08, accuracy: 0.001)
    }

    @MainActor func testTransportKeysYieldToTheSongTable() async {
        let (model, _, window) = make()
        final class Table: CrateTableKeyOwner {
            var keys: [CrateTableConsoleKey] = []
            func handleConsoleKey(_ key: CrateTableConsoleKey) { keys.append(key) }
        }
        let table = Table()
        CrateTableKeyFocus.owner = table
        defer { CrateTableKeyFocus.owner = nil }
        window.dispatchKeyDown(KeyEvent(keyCode: ConsoleShortcuts.vkOem6))
        window.dispatchKeyDown(KeyEvent(keyCode: Key.space))
        XCTAssertEqual(table.keys, [.nudgeRight, .space])
        XCTAssertEqual(model.masterParams.crossfader, 0, accuracy: 0.0001, "the table took the key")
        // The Ctrl combinations stay live.
        window.dispatchKeyDown(KeyEvent(keyCode: 0x4C, modifiers: .control))
        XCTAssertEqual(model.crateBrowseState, .browse)
    }

    @MainActor func testShortcutsAreOffDuringTheFirstLaunchChoice() async {
        let (model, _, window) = make()
        model.updateSettings { $0.interfaceModeChosen = false }
        window.dispatchKeyDown(KeyEvent(keyCode: ConsoleShortcuts.vkOem6))
        XCTAssertEqual(model.masterParams.crossfader, 0, accuracy: 0.0001)
    }

    @MainActor func testLiteRefusesActionsWithoutAControl() async {
        let (model, _, window) = make(lite: true)
        XCTAssertFalse(model.isActionAllowed(.hotCue))
        // Ctrl+K opens the crate search only in Advanced.
        window.dispatchKeyDown(KeyEvent(keyCode: 0x4B, modifiers: .control))
        XCTAssertEqual(model.crateBrowseState, .collapsed)
    }

    @MainActor func testEscapeClosesAnOpenMenuBeforeAnythingElse() async {
        let (model, console, window) = make(height: 1000)
        model.crateBrowseState = .browse
        console.syncNow()
        click(console.header.more, in: window)
        XCTAssertTrue(console.popupLayer.isOpen)
        window.dispatchKeyDown(KeyEvent(keyCode: Key.escape))
        XCTAssertFalse(console.popupLayer.isOpen)
        XCTAssertEqual(model.crateBrowseState, .browse, "Esc closed the menu, not the crate")
        window.dispatchKeyDown(KeyEvent(keyCode: Key.escape))
        XCTAssertEqual(model.crateBrowseState, .collapsed)
    }

    // MARK: Overlays

    @MainActor func testLiveStripFillsTheLayoutSlotOnlyWhileARunIsActive() async throws {
        let (model, console, window) = make(height: 1100)
        model.queue.addSampleSongs()
        console.syncNow()
        XCTAssertTrue(console.liveStrip.isHidden)
        model.setAIDJ(on: true)
        console.liveStrip.strip.refresh()
        console.syncNow()
        window.rootView.layoutIfNeeded()
        XCTAssertFalse(console.liveStrip.strip.isHidden)
        let slot = try XCTUnwrap(console.plan.aiDJStrip)
        XCTAssertFalse(console.liveStrip.isHidden)
        XCTAssertEqual(console.liveStrip.frame, slot)
        XCTAssertEqual(slot.height, AIDJLiveStripView.height)
        XCTAssertEqual(console.liveStrip.strip.frame.size, slot.size)
        OverlayEnv.shot(window, "int-live-strip")
        model.setAIDJ(on: false)
        console.liveStrip.strip.refresh()
        console.syncNow()
        XCTAssertTrue(console.liveStrip.isHidden)
        XCTAssertTrue(console.liveStrip.strip.isHidden)
    }

    @MainActor func testTheSetupPanelIsTheOnlyAIDJPanelAndOpensBelowTheHeader() async {
        let (model, console, window) = make()
        XCTAssertTrue(console.aiDJ.isHidden)
        model.aiDJPanel.isOpen = true
        console.aiDJ.refresh()
        console.syncNow()
        window.rootView.layoutIfNeeded()
        XCTAssertFalse(console.aiDJ.isHidden)
        XCTAssertGreaterThanOrEqual(console.aiDJ.frame.y, console.header.frame.maxY)
        XCTAssertGreaterThan(console.aiDJ.preferredHeight, 0)
        func count(_ v: View) -> Int { (v is AIDJPanelView ? 1 : 0) + v.subviews.reduce(0) { $0 + count($1) } }
        XCTAssertEqual(count(window.rootView), 1)
        OverlayEnv.shot(window, "int-aidj-panel")
        window.dispatchKeyDown(KeyEvent(keyCode: Key.escape))
        XCTAssertFalse(model.aiDJPanel.isOpen, "Esc reaches the overlays first")
    }

    @MainActor func testLearnAnchorsAreRegisteredForTheShellControls() async {
        let (_, console, window) = make()
        window.rootView.layoutIfNeeded()
        for a in [TutorialAnchor.aiDJHeaderKey, .headerStatusStrip, .masterVolume, .recordButton, .headerMenu, .aiDJKey, .crossfader,
                  .deckCard(.a), .deckPlatter(.b), .deckPlay(.a), .deckSync(.b), .deckPitch(.a), .deckBPM(.b), .deckEffectKey(.a)] {
            XCTAssertNotNil(ConsoleOverlays.anchors.frame(of: a, in: window.rootView), "(a)")
        }
        XCTAssertNil(OverlayAdapter.tutorialAnchor(for: .headerCast))
        XCTAssertNil(OverlayAdapter.tutorialAnchor(for: .deckProgress(.a)))
        _ = console
    }

    // MARK: Window

    @MainActor func testAttachSetsTheTitleAndFrameHooks() async {
        let (_, _, window) = make()
        XCTAssertEqual(window.title, "Lyra")
        XCTAssertNotNil(window.onFrame)
        XCTAssertNotNil(window.keyInterceptor)
        XCTAssertNotNil(window.onDrop)
    }

    @MainActor func testIdleConsoleDrawsNothingMoreThanItsStaticLayers() async {
        let (_, console, window) = make()
        window.renderFrame()
        XCTAssertFalse(window.continuousFrames, "nothing moves with both decks stopped and the meters at rest")
        let before = window.staticRenderCount
        for _ in 0..<5 { window.renderFrame() }
        XCTAssertEqual(window.staticRenderCount, before, "an idle frame re-renders no static layer")
        _ = console
    }

    @MainActor func testRenderingTheWholeConsoleProducesPixels() async throws {
        let (_, _, window) = make()
        let px = try XCTUnwrap(window.renderToBitmap()?.readPixels())
        XCTAssertGreaterThan(px.count, 1000)
        XCTAssertTrue(px.contains { $0 != 0 })
    }
}
