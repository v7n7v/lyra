import XCTest
import LyraCore
import LyraWinUI
@testable import LyraDSPCore
@testable import LyraWinAppModel
@testable import LyraWinConsole

/// The deck side of the sound pads (the Cues | Sounds switch, the pads in Sounds mode, the Z X C V / M , . / keys) and the
/// deck's one split effect key (main area = on / off, chevron = the menu).
final class DeckPadTests: XCTestCase {
    private struct Scene {
        var model: StudioViewModel
        var console: ConsoleRootView
        var window: Window
    }

    /// A console with two imported sounds on A1 ("Kick one") and B1 ("Air blast"); the other pads are empty.
    @MainActor
    private static func scene(_ box: ConsoleSandbox, sounds: Bool = true) throws -> Scene {
        let model = StudioViewModel(environment: .isolated(directory: box.directory))
        model.updateSettings { $0.interfaceModeChosen = true; $0.interfaceMode = .advanced }
        model.crateBrowseState = .collapsed
        if sounds {
            for (name, seconds) in [("Kick one", 0.4), ("Air blast", 1.5)] {
                let frames = Int(seconds * 48_000)
                let samples = (0..<frames * 2).map { Int16(12_000 * sin(Double($0 / 2) * 2 * .pi * 440 / 48_000)) }
                let url = box.directory.appendingPathComponent(name + ".wav")
                try NarrationDecoder.wavData(samples: samples, channels: 2, sampleRate: 48_000).write(to: url)
                try model.importSound(from: url)
            }
            XCTAssertTrue(model.createSoundBank(named: "Mine", duplicatingActive: false))
            model.assignSound(id(of: "Kick one", in: model), toSlot: 0)
            model.assignSound(id(of: "Air blast", in: model), toSlot: 4)
        }
        let window = Window(headlessGraphics: ConsoleTestEnv.graphics, size: Size(1440, 900))
        let console = ConsoleRootView(model: model)
        window.rootView.addSubview(console)
        console.frame = window.rootView.bounds
        console.attach(to: window)
        window.rootView.layoutIfNeeded()
        return Scene(model: model, console: console, window: window)
    }

    @MainActor private static func id(of name: String, in model: StudioViewModel) -> String {
        model.soundCatalogItems.first { $0.name == name }!.id
    }

    @MainActor private func down(_ v: View, in window: Window, at p: Point? = nil) {
        window.dispatchMouseDown(at: v.convertToWindow(p ?? Point(v.bounds.midX, v.bounds.midY)))
    }
    @MainActor private func up(_ v: View, in window: Window, at p: Point? = nil) {
        window.dispatchMouseUp(at: v.convertToWindow(p ?? Point(v.bounds.midX, v.bounds.midY)))
    }
    @MainActor private func click(_ v: View, in window: Window, at p: Point? = nil) { down(v, in: window, at: p); up(v, in: window, at: p) }

    private func key(_ vk: UInt32, _ mods: Modifiers = [], repeating: Bool = false) -> KeyEvent {
        KeyEvent(keyCode: vk, modifiers: mods, isRepeat: repeating)
    }

    // MARK: The switch

    @MainActor func testTheSwitchSwapsCueKeysForPadKeys() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let s = try Self.scene(box)
        let deck = s.console.deckA
        XCTAssertEqual(s.model.padMode(.a), .cues)
        XCTAssertTrue(deck.cuesKey.isOn)
        XCTAssertFalse(deck.soundsKey.isOn)
        XCTAssertFalse(deck.padShown[0].isSounds, "Cues mode: the keys are hot cues")

        click(deck.soundsKey, in: s.window)
        XCTAssertEqual(s.model.padMode(.a), .sounds)
        XCTAssertEqual(s.model.padMode(.b), .cues, "each deck has its own mode")
        XCTAssertTrue(deck.soundsKey.isOn)
        XCTAssertFalse(deck.cuesKey.isOn)
        XCTAssertTrue(deck.padShown[0].isSounds)
        XCTAssertEqual(deck.padShown[0].name, "Kick one")
        XCTAssertNil(deck.padShown[1].name, "an empty pad shows the dash")
        XCTAssertTrue(deck.padShown[1].isSounds)
        XCTAssertFalse(s.console.deckB.padShown[0].isSounds)

        click(deck.cuesKey, in: s.window)
        XCTAssertEqual(s.model.padMode(.a), .cues)
        XCTAssertFalse(deck.padShown[0].isSounds)
        XCTAssertTrue(deck.cuesKey.isOn)
    }

    @MainActor func testClickingAPadKeyFiresItAndReleaseLetsGo() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let s = try Self.scene(box)
        s.model.setPadMode(.a, .sounds)
        s.console.deckA.sync()
        let pad = s.console.deckA.pads[0]
        down(pad, in: s.window)
        XCTAssertTrue(s.model.soundPads.holds.isHeld(0), "press = firePad")
        up(pad, in: s.window)
        XCTAssertFalse(s.model.soundPads.holds.isHeld(0), "release = releasePad")

        // An empty pad opens the Sounds list instead; a cue is not set.
        let empty = s.console.deckA.pads[1]
        click(empty, in: s.window)
        XCTAssertEqual(s.model.crateShell.source, .sounds)
        XCTAssertNil(s.model.deckState(.a).hotCues[1], "Sounds mode never sets a cue")
        XCTAssertEqual(s.model.soundPads.holds.slots, [])
    }

    // MARK: Keys

    @MainActor func testZAndMFireDeckAAndBPads() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let s = try Self.scene(box)
        // Cues mode: the keys are not pads.
        s.window.dispatchKeyDown(key(0x5A))
        XCTAssertEqual(s.model.soundPads.holds.slots, [])

        s.model.setPadMode(.a, .sounds)
        s.model.setPadMode(.b, .sounds)
        s.window.dispatchKeyDown(key(0x5A))                              // Z: deck A pad 1
        XCTAssertTrue(s.model.soundPads.holds.isHeld(0))
        XCTAssertTrue(s.console.deckA.pads[0].isHeldDown, "the key sinks while its computer key is down")
        s.window.dispatchKeyDown(key(0x5A, repeating: true))             // auto-repeat: swallowed, no second fire
        s.window.dispatchKeyUp(key(0x5A))
        XCTAssertFalse(s.model.soundPads.holds.isHeld(0), "the release lets go")
        XCTAssertFalse(s.console.deckA.pads[0].isHeldDown)

        s.window.dispatchKeyDown(key(0x4D))                              // M: deck B pad 1 (slot 4)
        XCTAssertTrue(s.model.soundPads.holds.isHeld(4))
        s.window.dispatchKeyUp(key(0x4D))
        XCTAssertFalse(s.model.soundPads.holds.isHeld(4))

        // The whole map, and Ctrl never fires.
        XCTAssertEqual(ConsoleShortcuts.padKeys.map(\.label), ["Z", "X", "C", "V", "M", ",", ".", "/"])
        XCTAssertEqual(ConsoleShortcuts.padTarget(forKeyCode: 0xBF)?.deck, .b)
        XCTAssertEqual(ConsoleShortcuts.padTarget(forKeyCode: 0xBF)?.index, 3)
        s.window.dispatchKeyDown(key(0x5A, .control))
        XCTAssertEqual(s.model.soundPads.holds.slots, [])
    }

    @MainActor func testTheKeysYieldToATextFieldAndTheSongTable() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let s = try Self.scene(box)
        s.model.setPadMode(.a, .sounds)
        let field = TextField(placeholder: "search", text: "")
        field.frame = Rect(0, 0, 200, 28)
        s.window.rootView.addSubview(field)
        s.window.makeFirstResponder(field)
        XCTAssertTrue(s.window.firstResponder is TextField)
        s.window.dispatchKeyDown(key(0x5A))
        XCTAssertEqual(s.model.soundPads.holds.slots, [], "typing Z in a text field fires nothing")
        s.window.makeFirstResponder(nil)

        final class Table: CrateTableKeyOwner { func handleConsoleKey(_ key: CrateTableConsoleKey) {} }
        let table = Table()
        CrateTableKeyFocus.owner = table
        defer { CrateTableKeyFocus.owner = nil }
        s.window.dispatchKeyDown(key(0x5A))
        XCTAssertEqual(s.model.soundPads.holds.slots, [], "the song table keeps the keyboard")
        CrateTableKeyFocus.owner = nil

        // A key that went down fires; its release still arrives when a text field took the keyboard meanwhile.
        s.window.dispatchKeyDown(key(0x5A))
        XCTAssertTrue(s.model.soundPads.holds.isHeld(0))
        s.window.makeFirstResponder(field)
        s.window.dispatchKeyUp(key(0x5A))
        XCTAssertFalse(s.model.soundPads.holds.isHeld(0))
    }

    @MainActor func testTheKeysAreOffInLite() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let s = try Self.scene(box)
        s.model.setPadMode(.a, .sounds)
        s.model.updateSettings { $0.interfaceMode = .lite }
        s.window.dispatchKeyDown(key(0x5A))
        XCTAssertEqual(s.model.soundPads.holds.slots, [])
    }

    // MARK: LEDs

    @MainActor func testThePadLEDFollowsThePlayingSound() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let s = try Self.scene(box)
        s.model.setPadMode(.a, .sounds)
        let kick = Self.id(of: "Kick one", in: s.model)
        await pumpUntil(10, "the sound loads") { s.model.engine.isSoundLoaded(id: kick) }
        let deck = s.console.deckA
        deck.sync()
        XCTAssertEqual(deck.pads[0].ledIsOn, false)
        s.model.firePad(.a, index: 0)
        _ = s.model.engine.renderOfflineForTesting(frames: 4800)
        XCTAssertTrue(s.model.isPadPlaying(.a, index: 0))
        deck.tick(dt: 1.0 / 60)                       // the frame tick polls the engine
        XCTAssertEqual(deck.pads[0].ledIsOn, true)
        XCTAssertTrue(deck.padShown[0].isPlaying)
        XCTAssertTrue(deck.isAnimating, "frames keep coming while a pad plays")
        XCTAssertEqual(deck.pads[1].ledIsOn, false, "only the playing pad lights")
        s.model.releasePad(.a, index: 0)
        _ = s.model.engine.renderOfflineForTesting(frames: 48_000)     // past its end
        deck.tick(dt: 1.0 / 60)
        XCTAssertEqual(deck.pads[0].ledIsOn, false)
        XCTAssertFalse(deck.isAnimating)
    }

    // MARK: The split effect key

    @MainActor func testTheEffectKeysMainAreaTogglesAndTheChevronOpensTheMenu() async throws {
        let box = ConsoleSandbox(); defer { box.cleanUp() }
        let s = try Self.scene(box, sounds: false)
        let deck = s.console.deckA
        let key = deck.effectKey
        XCTAssertFalse(s.model.deckState(.a).params.fxEnabled)
        XCTAssertEqual(key.zone(at: Point(20, key.bounds.midY)), .toggle)
        XCTAssertEqual(key.zone(at: Point(key.bounds.width - 10, key.bounds.midY)), .menu)

        click(key, in: s.window, at: Point(40, key.bounds.midY))
        XCTAssertTrue(s.model.deckState(.a).params.fxEnabled, "the main area switches the effect on")
        deck.sync()
        XCTAssertTrue(key.isOn)
        XCTAssertEqual(key.cap.ledIsOn, true, "the LED follows the state")
        XCTAssertTrue(key.detail.hasSuffix("on"))
        XCTAssertNil(s.console.popupLayer.content, "a click on the main area does not open the menu")

        click(key, in: s.window, at: Point(40, key.bounds.midY))
        XCTAssertFalse(s.model.deckState(.a).params.fxEnabled, "and off again")
        deck.sync()
        XCTAssertEqual(key.cap.ledIsOn, false)
        XCTAssertTrue(key.detail.hasSuffix("tap to switch on"))

        click(key, in: s.window, at: Point(key.bounds.width - 10, key.bounds.midY))
        XCTAssertTrue(s.console.popupLayer.content is EffectMenuView, "the chevron opens the effect menu")
        XCTAssertFalse(s.model.deckState(.a).params.fxEnabled, "and does not toggle the effect")
        deck.sync()
        XCTAssertTrue(key.isMenuOpen)
    }
}
