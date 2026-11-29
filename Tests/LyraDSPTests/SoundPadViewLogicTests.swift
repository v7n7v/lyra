import XCTest
import LyraCore

/// The sound pads' view logic: the slot <-> deck pad mapping, the keyboard table, the pad and list text, the
/// Sounds list search, what a sound is dragged as, and the settings and crate source the pane adds.
final class SoundPadViewLogicTests: XCTestCase {
    // MARK: Slot <-> deck pad

    func testSlotsRunADeckThenBDeck() {
        XCTAssertEqual(SoundPadSlotMap.slot(deck: .a, index: 0), 0)
        XCTAssertEqual(SoundPadSlotMap.slot(deck: .a, index: 3), 3)
        XCTAssertEqual(SoundPadSlotMap.slot(deck: .b, index: 0), 4)
        XCTAssertEqual(SoundPadSlotMap.slot(deck: .b, index: 3), 7)
        XCTAssertNil(SoundPadSlotMap.slot(deck: .a, index: 4))
        XCTAssertNil(SoundPadSlotMap.slot(deck: .b, index: -1))
    }

    func testSlotAndPadRoundTrip() {
        for slot in 0..<SoundPadSlotMap.slotCount {
            let target = try? XCTUnwrap(SoundPadSlotMap.target(forSlot: slot))
            XCTAssertEqual(target.flatMap { SoundPadSlotMap.slot(deck: $0.deck, index: $0.index) }, slot)
        }
        XCTAssertNil(SoundPadSlotMap.target(forSlot: -1))
        XCTAssertNil(SoundPadSlotMap.target(forSlot: 8))
    }

    func testSlotLabels() {
        XCTAssertEqual(SoundPadSlotMap.labels, ["A1", "A2", "A3", "A4", "B1", "B2", "B3", "B4"])
        XCTAssertEqual(SoundPadSlotMap.label(deck: .b, index: 2), "B3")
        XCTAssertEqual(SoundPadSlotMap.label(forSlot: 9), "")
        XCTAssertEqual(SoundPadSlotMap.label(deck: .a, index: 7), "")
    }

    // MARK: Keyboard

    func testKeyboardTableCoversEightPadsOnce() {
        let entries = SoundPadKeyboardMap.entries
        XCTAssertEqual(entries.count, 8)
        XCTAssertEqual(Set(entries.map(\.keyCode)).count, 8, "one key per pad")
        var pads = Set<String>()
        for entry in entries { pads.insert("\(entry.deck.rawValue)\(entry.index)") }
        XCTAssertEqual(pads.count, 8, "every pad has a key")
    }

    func testKeysZXCVAreDeckAAndMCommaPeriodSlashAreDeckB() {
        XCTAssertEqual(SoundPadKeyboardMap.entries.prefix(4).map(\.keyLabel), ["Z", "X", "C", "V"])
        XCTAssertTrue(SoundPadKeyboardMap.entries.prefix(4).allSatisfy { $0.deck == .a })
        XCTAssertEqual(SoundPadKeyboardMap.entries.suffix(4).map(\.keyLabel), ["M", ",", ".", "/"])
        XCTAssertTrue(SoundPadKeyboardMap.entries.suffix(4).allSatisfy { $0.deck == .b })
        for (offset, entry) in SoundPadKeyboardMap.entries.prefix(4).enumerated() { XCTAssertEqual(entry.index, offset) }
        for (offset, entry) in SoundPadKeyboardMap.entries.suffix(4).enumerated() { XCTAssertEqual(entry.index, offset) }
    }

    func testKeyCodesAreTheUSKeyboardsPhysicalKeys() {
        // kVK_ANSI_Z, X, C, V, M, Comma, Period, Slash.
        XCTAssertEqual(SoundPadKeyboardMap.entries.map(\.keyCode), [6, 7, 8, 9, 46, 43, 47, 44])
        XCTAssertEqual(SoundPadKeyboardMap.target(forKeyCode: 8)?.deck, .a)
        XCTAssertEqual(SoundPadKeyboardMap.target(forKeyCode: 8)?.index, 2)
        XCTAssertEqual(SoundPadKeyboardMap.target(forKeyCode: 44)?.deck, .b)
        XCTAssertEqual(SoundPadKeyboardMap.target(forKeyCode: 44)?.index, 3)
        XCTAssertNil(SoundPadKeyboardMap.target(forKeyCode: 49), "Space is the transport's")
        XCTAssertEqual(SoundPadKeyboardMap.keyLabel(deck: .b, index: 1), ",")
        XCTAssertNil(SoundPadKeyboardMap.keyLabel(deck: .a, index: 9))
    }

    func testNoPadKeyIsAnExistingConsoleKey() {
        // Space (49), [ (33), ] (30), 1 (18) and 2 (19) are the console's and the song table's bare keys; Return (36),
        // Escape (53) and the comma used with Command (Settings) stay theirs: only bare keys fire pads.
        let taken: Set<UInt16> = [49, 33, 30, 18, 19, 36, 53]
        XCTAssertTrue(Set(SoundPadKeyboardMap.entries.map(\.keyCode)).isDisjoint(with: taken))
    }

    func testOnlyBareFreshKeysFire() {
        XCTAssertTrue(SoundPadKeyboardMap.accepts(hasCommandModifier: false, isRepeat: false))
        XCTAssertFalse(SoundPadKeyboardMap.accepts(hasCommandModifier: true, isRepeat: false), "Cmd+, is Settings")
        XCTAssertFalse(SoundPadKeyboardMap.accepts(hasCommandModifier: false, isRepeat: true), "a held key does not retrigger")
    }

    // MARK: Pad and list text

    func testLegendKeepsShortNamesAndCutsLongOnesToTwelve() {
        XCTAssertEqual(SoundPadText.legend(forName: "Air Horn"), "Air Horn")
        XCTAssertEqual(SoundPadText.legend(forName: "Twelve chars"), "Twelve chars")
        let cut = SoundPadText.legend(forName: "Police Siren Long")
        XCTAssertLessThanOrEqual(cut.count, SoundPadText.maxLegendCharacters)
        XCTAssertTrue(cut.hasSuffix("…"))
        XCTAssertEqual(SoundPadText.legend(forName: "  Kick  "), "Kick")
        XCTAssertEqual(SoundPadText.emptyLegend, "—")
    }

    func testDurationText() {
        XCTAssertEqual(SoundPadText.duration(0.8), "0.8 s")
        XCTAssertEqual(SoundPadText.duration(4.25), "4.2 s")
        XCTAssertEqual(SoundPadText.duration(12), "12 s")
        XCTAssertEqual(SoundPadText.duration(65), "1:05")
        XCTAssertEqual(SoundPadText.duration(0), "–")
        XCTAssertEqual(SoundPadText.duration(.nan), "–")
    }

    // MARK: The Sounds list

    private func item(_ id: String, _ name: String, _ category: SoundCategory) -> SoundItem {
        SoundItem(id: id, name: name, category: category, source: .bundled(fileName: id + ".wav"), durationSeconds: 1, holdable: false)
    }

    func testListGroupsByCategoryInTheUsualOrderAndSortsNames() {
        let items = [item("c", "Crowd", .crowd), item("h2", "Zed Horn", .horns), item("s", "Siren", .sirens), item("h1", "Air Horn", .horns)]
        let groups = SoundCatalogGrouping.groups(items: items, query: "")
        XCTAssertEqual(groups.map(\.category), [.horns, .sirens, .crowd])
        XCTAssertEqual(groups[0].items.map(\.name), ["Air Horn", "Zed Horn"])
    }

    func testSearchMatchesNameAndCategoryWords() {
        let items = [item("h1", "Air Horn", .horns), item("s", "Police Siren", .sirens), item("r", "Riser 8", .risers)]
        XCTAssertEqual(SoundCatalogGrouping.groups(items: items, query: "horn").flatMap(\.items).map(\.id), ["h1"])
        XCTAssertEqual(SoundCatalogGrouping.groups(items: items, query: "SIRENS").flatMap(\.items).map(\.id), ["s"], "the category counts")
        XCTAssertEqual(SoundCatalogGrouping.groups(items: items, query: "police siren").flatMap(\.items).map(\.id), ["s"])
        XCTAssertTrue(SoundCatalogGrouping.groups(items: items, query: "police horn").isEmpty, "every word must match")
        XCTAssertEqual(SoundCatalogGrouping.groups(items: items, query: "   ").flatMap(\.items).count, 3)
    }

    // MARK: Dragging a sound

    func testDragPayloadRoundTripsAndRejectsOtherText() {
        let text = SoundDragPayload.text(forSoundID: "air-horn")
        XCTAssertEqual(text, "lyra-sound:air-horn")
        XCTAssertEqual(SoundDragPayload.soundID(fromDragText: text), "air-horn")
        XCTAssertNil(SoundDragPayload.soundID(fromDragText: "lyra-sound:"))
        XCTAssertNil(SoundDragPayload.soundID(fromDragText: "lyra-track:abc"))
        XCTAssertNil(SoundDragPayload.soundID(fromDragText: "hello"))
        XCTAssertNil(SoundDragPayload.soundID(fromDragText: "lyra-sound:a\nb"))
        XCTAssertNil(SoundDragPayload.soundID(fromDragText: "lyra-sound:" + String(repeating: "x", count: 300)), "oversize")
        XCTAssertEqual(SoundDragPayload.soundID(fromDragText: SoundDragPayload.text(forSoundID: "imported-/Users/me/Kick.wav")),
                       "imported-/Users/me/Kick.wav")
    }

    // MARK: Settings

    func testSoundsSettingsDefaultsAndOldFiles() throws {
        let defaults = StudioSettings()
        XCTAssertEqual(defaults.soundsVolume, 0.8)
        XCTAssertFalse(defaults.soundsQuantize)
        let old = try JSONDecoder().decode(StudioSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(old.soundsVolume, 0.8, "older files decode to the default level")
        XCTAssertFalse(old.soundsQuantize)
    }

    func testSoundsSettingsRoundTripAndClamp() throws {
        var settings = StudioSettings()
        settings.soundsVolume = 0.35
        settings.soundsQuantize = true
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(back.soundsVolume, 0.35)
        XCTAssertTrue(back.soundsQuantize)
        XCTAssertEqual(StudioSettings(soundsVolume: 3).soundsVolume, 1)
        XCTAssertEqual(StudioSettings(soundsVolume: -1).soundsVolume, 0)
        XCTAssertEqual(StudioSettings(soundsVolume: .nan).soundsVolume, 0.8)
    }

    // MARK: The Sounds source in the crate

    func testSoundsSourceStorageRoundTrip() {
        XCTAssertEqual(CrateSource.sounds.storageID, "sounds")
        XCTAssertEqual(CrateSource(storageID: "sounds"), .sounds)
        XCTAssertFalse(CrateSource.sounds.showsSongTable)
        XCTAssertNil(CrateSourceCounts().count(for: .sounds))
        XCTAssertEqual(CrateSidebarBuilder.resolved(.sounds, crates: [], folders: [], enabledServices: [.youtubeMusic]), .sounds)
    }

    func testSidebarShowsSoundsOnlyWhereAsked() {
        let plain = CrateSidebarBuilder.sections(crates: [], folders: [], counts: CrateSourceCounts(), enabledServices: [.youtubeMusic])
        XCTAssertFalse(plain.flatMap(\.rows).contains { $0.source == .sounds }, "the Lite list has no sound pads")
        let advanced = CrateSidebarBuilder.sections(crates: [], folders: [], counts: CrateSourceCounts(),
                                                    enabledServices: [.youtubeMusic], includesSounds: true)
        let mine = advanced.first { $0.kind == .myMusic }
        XCTAssertEqual(mine?.rows.map(\.title).prefix(2), ["Library", "Sounds"])
        XCTAssertEqual(advanced.flatMap(\.rows).filter { $0.source == .sounds }.count, 1)
    }

    // MARK: Design rules, read from the view sources

    private func source(_ relativePath: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }

    func testDeckKeysAreKeycapsAndTheCrateIsFlat() throws {
        let pad = try source("Sources/LyraApp/Views/Deck/DeckSoundPad.swift")
        XCTAssertTrue(pad.contains("hardwareKeycap("), "the sound pad is a keycap")
        XCTAssertTrue(pad.contains("DragGesture(minimumDistance: 0)"), "press fires, release releases")
        XCTAssertTrue(pad.contains("ledLegend("))
        XCTAssertTrue(pad.contains("HardwareSegmented"))
        let key = try source("Sources/LyraApp/Views/Deck/DeckEffectKey.swift")
        XCTAssertTrue(key.contains("hardwareKeycap("))
        XCTAssertTrue(key.contains("Effect on/off") && key.contains("Effect menu"))
        let deck = try source("Sources/LyraApp/Views/DeckView.swift")
        XCTAssertFalse(deck.contains("FX ON") || deck.contains("FX OFF"), "the FX ON key is merged into the effect key")
        for path in ["Sources/LyraApp/Views/Crate/SoundsPane.swift", "Sources/LyraApp/Views/Deck/DeckSoundPad.swift",
                     "Sources/LyraApp/Views/Deck/SoundPadKeyboard.swift"] {
            let text = try source(path)
            for banned in ["glassEffect", ".blur(", "TimelineView", "withAnimation("] {
                XCTAssertFalse(text.contains(banned), "\(path) uses \(banned)")
            }
        }
        let pane = try source("Sources/LyraApp/Views/Crate/SoundsPane.swift")
        XCTAssertTrue(pane.contains("FlatTextButton") && pane.contains(".flatChrome()"))
        XCTAssertFalse(pane.contains("hardwareKeycap") || pane.contains("Hardware3DButtonStyle"), "the crate has no keycaps")
    }

    func testKeyboardHostGuardsTextFieldsAndOnlyRunsInTheAdvancedConsole() throws {
        let keyboard = try source("Sources/LyraApp/Views/Deck/SoundPadKeyboard.swift")
        XCTAssertTrue(keyboard.contains("ConsoleShortcutButtons.isTypingInTextInput"))
        XCTAssertTrue(keyboard.contains(".keyUp"))
        let main = try source("Sources/LyraApp/Views/MainConsoleView.swift")
        XCTAssertTrue(main.contains("SoundPadKeyboardHost"))
        let lite = try source("Sources/LyraApp/Views/LiteConsoleView.swift")
        XCTAssertFalse(lite.contains("SoundPad") || lite.contains("padMode"), "the Lite console is unchanged")
    }
}

