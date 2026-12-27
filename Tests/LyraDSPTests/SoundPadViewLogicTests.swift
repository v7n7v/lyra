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
        // The console's and the menus' shortcuts come from one table (`ConsoleKeyTable`, which the views build their
        // shortcuts from). A pad may never sit on a bare console key (Space, [, ], Return, Escape)...
        let padKeys = Set(SoundPadKeyboardMap.entries.map(\.keyCode))
        XCTAssertTrue(padKeys.isDisjoint(with: ConsoleKeyTable.bareKeyCodes), "a pad key is also a bare console key")
        // ...and may share a key only with a Command shortcut (Command-, is Settings, Command-Shift-M is Mix now), which
        // is safe only because pads ignore Command.
        XCTAssertEqual(padKeys.intersection(ConsoleKeyTable.commandKeyCodes), [43, 46])
        XCTAssertFalse(SoundPadKeyboardMap.accepts(hasCommandModifier: true, isRepeat: false))
        XCTAssertEqual(Set(ConsoleKeyTable.all.map(\.keyCode)).count, ConsoleKeyTable.all.count, "every key is listed once")
    }

    func testTheConsoleKeyTableMatchesTheDeclaredShortcuts() {
        XCTAssertEqual(ConsoleKeyTable.playPause.character, " ")
        XCTAssertEqual(ConsoleKeyTable.crossfaderLeft.character, "[")
        XCTAssertEqual(ConsoleKeyTable.crossfaderRight.character, "]")
        XCTAssertEqual(ConsoleKeyTable.settings.character, ",")
        XCTAssertTrue(ConsoleKeyTable.all.filter { !$0.usesCommand }.map(\.keyCode).sorted() == [33, 30, 36, 49, 53].sorted())
        // The views must build their shortcuts from the table, not retype the characters.
        let console = (try? source("Sources/LyraApp/Views/ConsoleShortcutButtons.swift")) ?? ""
        XCTAssertTrue(console.contains("key(ConsoleKeyTable.playPause, table: .space)"))
        XCTAssertTrue(console.contains(".keyboardShortcut(key.keyEquivalent, modifiers: modifiers)"))
        XCTAssertFalse(console.contains(".keyboardShortcut(\" \""))
    }

    func testALessonThatRunsBlocksThePadKeys() {
        XCTAssertTrue(SoundPadKeyboardMap.tutorialBlocksPads(.running(lessonID: "x", stepIndex: 0, demoPlaying: false, goalMet: false, tour: false)))
        XCTAssertTrue(SoundPadKeyboardMap.tutorialBlocksPads(.running(lessonID: "x", stepIndex: 2, demoPlaying: true, goalMet: true, tour: true)))
        XCTAssertFalse(SoundPadKeyboardMap.tutorialBlocksPads(.idle))
        XCTAssertFalse(SoundPadKeyboardMap.tutorialBlocksPads(.picker))
        XCTAssertFalse(SoundPadKeyboardMap.tutorialBlocksPads(.finished(lessonID: "x")))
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
        XCTAssertEqual(old.soundBanks, SoundPadBank.defaultBanks)
        XCTAssertEqual(old.activeSoundBankID, SoundPadBank.partyID)
        XCTAssertEqual(old.padModeA, .cues)
        XCTAssertEqual(old.padModeB, .cues)
        let oldWithKnownKeys = try JSONDecoder().decode(StudioSettings.self, from: Data(#"{"autoPlayOnLoad":true}"#.utf8))
        XCTAssertEqual(oldWithKnownKeys.soundBanks, SoundPadBank.defaultBanks)
        XCTAssertEqual(oldWithKnownKeys.activeSoundBankID, SoundPadBank.partyID)
        XCTAssertEqual(oldWithKnownKeys.padModeA, .cues)
        XCTAssertEqual(oldWithKnownKeys.padModeB, .cues)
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

    func testTheSoundsSourceFallsBackToSearchEverythingWhereThereIsNoSoundsRow() {
        // The Lite sidebar has no Sounds row, so a Sounds selection left over from the Advanced console is not kept.
        XCTAssertEqual(CrateSidebarBuilder.resolved(.sounds, crates: [], folders: [], enabledServices: [], includesSounds: false),
                       .searchEverything)
        XCTAssertEqual(CrateSidebarBuilder.resolved(.sounds, crates: [], folders: [], enabledServices: [], includesSounds: true), .sounds)
        XCTAssertEqual(CrateSidebarBuilder.resolved(.library, crates: [], folders: [], enabledServices: [], includesSounds: false), .library)
        let source = (try? source("Sources/LyraApp/Views/Crate/CrateResultsModel.swift")) ?? ""
        XCTAssertTrue(source.contains("includesSounds: true"), "the Mac's one console has the sounds")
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

    // MARK: Held pads and bank edits (what the view model does, minus the engine)

    func testHoldsReleaseOnlyWhatWasPressed() {
        var holds = SoundPadHolds()
        holds.press(1); holds.press(5)
        XCTAssertTrue(holds.isHeld(1))
        XCTAssertTrue(holds.release(1))
        XCTAssertFalse(holds.release(1), "a second release is nothing")
        XCTAssertFalse(holds.release(3), "a pad that was never pressed")
        XCTAssertTrue(holds.isHeld(5))
    }

    func testLeavingSoundsReleasesThatDecksHeldPadsOnly() {
        var holds = SoundPadHolds()
        for slot in [0, 2, 5, 7] { holds.press(slot) }
        XCTAssertEqual(holds.releaseAll(onDeck: .a), [0, 2], "setPadMode(.cues) on deck A")
        XCTAssertTrue(holds.isHeld(5) && holds.isHeld(7), "deck B still holds its pads")
        XCTAssertEqual(holds.releaseAll(onDeck: .a), [], "nothing left on deck A")
        XCTAssertEqual(holds.releaseAll(onDeck: .b), [5, 7])
        XCTAssertEqual(holds, SoundPadHolds())
    }

    func testLosingTheKeyboardReleasesEveryHeldPad() {
        var holds = SoundPadHolds()
        for slot in [6, 0, 3] { holds.press(slot) }
        XCTAssertEqual(holds.releaseAll(), [0, 3, 6], "mouse- and key-held pads alike, in slot order")
        XCTAssertEqual(holds.releaseAll(), [])
    }

    func testAssigningAnEmptyIDClearsASlot() {
        var s = StudioSettings()
        XCTAssertEqual(s.soundBanks[0].slots[2], "riser-white")
        XCTAssertTrue(s.assignSound("", toSlot: 2, inBank: SoundPadBank.partyID))
        XCTAssertEqual(s.soundBanks[0].slots[2], "")
        XCTAssertEqual(s.soundBanks[0].slots[1], "siren-dub", "the others stay")
        XCTAssertEqual(s.soundBanks[0].slots.count, 8)
        XCTAssertTrue(s.assignSound("air-horn", toSlot: 2, inBank: SoundPadBank.partyID))
        XCTAssertEqual(s.soundBanks[0].slots[2], "air-horn")
        // A short bank (an empty "Your drops") is padded to eight first.
        XCTAssertTrue(s.assignSound("x", toSlot: 7, inBank: SoundPadBank.yourDropsID))
        XCTAssertEqual(s.soundBanks[2].slots, ["", "", "", "", "", "", "", "x"])
        let before = s
        XCTAssertFalse(s.assignSound("x", toSlot: 8, inBank: SoundPadBank.partyID))
        XCTAssertFalse(s.assignSound("x", toSlot: -1, inBank: SoundPadBank.partyID))
        XCTAssertFalse(s.assignSound("x", toSlot: 0, inBank: "ghost"))
        XCTAssertEqual(s, before, "refused edits change nothing")
    }

    func testRemovingAnImportedSoundBlanksItInEveryBank() {
        var s = StudioSettings()
        let id = "user-1234abcd"
        s.assignSound(id, toSlot: 0, inBank: SoundPadBank.partyID)
        s.assignSound(id, toSlot: 6, inBank: SoundPadBank.partyID)
        s.assignSound(id, toSlot: 3, inBank: SoundPadBank.buildUpID)
        s.assignSound(id, toSlot: 4, inBank: SoundPadBank.yourDropsID)
        s.soundBanks.append(SoundPadBank(id: "mine", name: "Mine", slots: [id, "horn-classic"]))
        XCTAssertTrue(s.removeSoundFromBanks(id))
        XCTAssertFalse(s.soundBanks.contains { $0.slots.contains(id) }, "gone from every bank, not just the active one")
        XCTAssertEqual(s.soundBanks[0].slots[0], "")
        XCTAssertEqual(s.soundBanks[0].slots[6], "")
        XCTAssertEqual(s.soundBanks[0].slots[1], "siren-dub", "other slots stay")
        XCTAssertEqual(s.soundBanks[3].slots[1], "horn-classic")
        XCTAssertFalse(s.removeSoundFromBanks(id), "nothing left to blank")
        XCTAssertFalse(s.removeSoundFromBanks(""), "an empty ID never matches the empty slots")
    }

    // MARK: Quantize deck choice

    func testQuantizePrefersThePadsOwnDeckWhenItHasAGrid() {
        let delays: [DeckID: Double?] = [.a: 0.2, .b: 0.3]
        let pick = SoundQuantize.choice(preferring: .a, delay: { delays[$0] ?? nil })
        XCTAssertEqual(pick?.deck, .a)
        XCTAssertEqual(pick?.delaySeconds ?? -1, 0.2, accuracy: 1e-9)
        XCTAssertEqual(SoundQuantize.choice(preferring: .b, delay: { delays[$0] ?? nil })?.deck, .b)
    }

    func testQuantizeSkipsAPlayingDeckWithoutAGridForTheOtherDeckWithOne() {
        // Deck A is playing but has no confident grid (nil); deck B has one: B's beat is used, not an immediate fire.
        let delays: [DeckID: Double?] = [.a: nil, .b: 0.25]
        let pick = SoundQuantize.choice(preferring: .a, delay: { delays[$0] ?? nil })
        XCTAssertEqual(pick?.deck, .b)
        XCTAssertEqual(pick?.delaySeconds ?? -1, 0.25, accuracy: 1e-9)
    }

    func testQuantizeFiresAtOnceOnlyWhenNeitherDeckHasAGrid() {
        XCTAssertNil(SoundQuantize.choice(preferring: .a, delay: { _ in nil }))
        // A deck that is on the beat has a grid: delay 0 is a choice, not "no grid".
        XCTAssertEqual(SoundQuantize.choice(preferring: .a, delay: { $0 == .a ? 0 : nil })?.deck, .a)
        XCTAssertTrue(StuntTiming.isUsable(grid: BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 0.95)))
        XCTAssertFalse(StuntTiming.isUsable(grid: BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 0.2)))
        XCTAssertFalse(StuntTiming.isUsable(grid: nil))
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
        let key = try source("Sources/LyraApp/Views/Deck/DeckEffectKey.swift")
        XCTAssertTrue(key.contains("hardwareKeycap("))
        XCTAssertTrue(key.contains("Effect, deck") && key.contains("Effect menu"), "one part switches it, the arrow has the others")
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

    func testThePadViewsReleaseOnCancelAndFollowTheSoundThatArrives() throws {
        let pad = try source("Sources/LyraApp/Views/Deck/DeckSoundPad.swift")
        XCTAssertTrue(pad.contains("@GestureState private var isDown"), "press state resets when the gesture is cancelled")
        XCTAssertTrue(pad.contains(".onDisappear { padReleased() }"))
        XCTAssertTrue(pad.contains(".task(id: sound?.id)"), "a sound that arrives on a visible pad lights it")
        XCTAssertTrue(pad.contains("firedSlot"), "release follows what this view fired, not the current sound")
        let pane = try source("Sources/LyraApp/Views/Crate/SoundsPane.swift")
        XCTAssertTrue(pane.contains("throttle(for: .milliseconds(120)") && !pane.contains("debounce("))
        XCTAssertTrue(pane.contains("onEditingChanged") && pane.contains("persist:"), "the volume saves when the drag ends")
        let keyboard = try source("Sources/LyraApp/Views/Deck/SoundPadKeyboard.swift")
        XCTAssertTrue(keyboard.contains("window === consoleWindow") && keyboard.contains("tutorialBlocksPads"))
        XCTAssertTrue(keyboard.contains("releaseAllPads()"), "losing focus also lets go of mouse-held pads")
    }

    func testTheBankMenuHasNewRenameAndDeleteThroughTheCoreActions() throws {
        let pane = try source("Sources/LyraApp/Views/Crate/SoundsPane.swift")
        XCTAssertTrue(pane.contains(#"Button("New set…")"#) && pane.contains(#"Button("Rename…")"#))
        XCTAssertTrue(pane.contains(#"Button("Delete set")"#) && pane.contains(".disabled(bank.isBuiltIn)"),
                      "only the user's own sets can be deleted")
        XCTAssertTrue(pane.contains("Delete Set") && pane.contains("role: .destructive"), "deleting asks first")
        let model = try source("Sources/LyraApp/State/StudioViewModel+SoundPads.swift")
        XCTAssertTrue(model.contains("addSoundBank(") && model.contains("renameSoundBank(") && model.contains("deleteSoundBank("),
                      "the logic lives in LyraCore")
    }

    func testKeyboardHostGuardsTextFieldsAndOnlyPlaysPadsThatAreOnScreen() throws {
        let keyboard = try source("Sources/LyraApp/Views/Deck/SoundPadKeyboard.swift")
        XCTAssertTrue(keyboard.contains("ConsoleShortcutButtons.isTypingInTextInput"))
        XCTAssertTrue(keyboard.contains(".keyUp"))
        let main = try source("Sources/LyraApp/Views/MainConsoleView.swift")
        XCTAssertTrue(main.contains("SoundPadKeyboardHost"))
        XCTAssertTrue(keyboard.contains("viewModel.console.openDrawers.contains(deck)"),
                      "a closed drawer hides the pads, so their keys are silent")
    }
}

