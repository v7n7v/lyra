import XCTest
import LyraCore
@testable import LyraDSPCore
@testable import LyraWinAudio
@testable import LyraWinAppModel

/// The sound pads in the view model (Mac: StudioViewModel+SoundPads): the library, the pad sets, import and remove, and a
/// pad fired through the engine's sampler into the master (rendered offline, no audio device).
@MainActor
final class SoundPadModelTests: XCTestCase {
    /// A resources folder with `Sounds/catalog.json` and two short tones: "tone" (a plain one-shot) and "loop" (holdable).
    private static func writeResources(in box: Sandbox) throws -> URL {
        let resources = box.directory.appendingPathComponent("res", isDirectory: true)
        let sounds = resources.appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
        try TestAudio.writeTone(named: "tone", seconds: 0.5, in: sounds)
        try TestAudio.writeTone(named: "loop", seconds: 0.5, in: sounds)
        let json = """
        {"version":1,"sounds":[
          {"id":"tone","name":"Test tone","category":"horns","file":"tone.wav","durationSeconds":0.5,"holdable":false},
          {"id":"loop","name":"Loop pad","category":"sirens","file":"loop.wav","durationSeconds":0.5,"holdable":true}
        ]}
        """
        try Data(json.utf8).write(to: sounds.appendingPathComponent("catalog.json"))
        return resources
    }

    private static func environment(_ box: Sandbox) throws -> StudioEnvironment {
        var environment = StudioEnvironment.isolated(directory: box.directory)
        environment.soundCatalog = SoundCatalog.windows(resourcesDirectory: try writeResources(in: box),
                                                        importDirectory: box.directory.appendingPathComponent("Sounds", isDirectory: true))
        return environment
    }

    private static func model(_ box: Sandbox) throws -> StudioViewModel {
        let model = StudioViewModel(environment: try environment(box))
        model.startSoundPads()
        return model
    }

    private static func peak(_ out: (left: [Float], right: [Float])) -> Float {
        zip(out.left, out.right).reduce(Float(0)) { max($0, abs($1.0), abs($1.1)) }
    }

    func testTheLibraryAndTheDefaultBanksAreRead() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let model = try Self.model(box)
        XCTAssertEqual(model.soundCatalogItems.map(\.id), ["tone", "loop"])
        XCTAssertEqual(model.soundBanks.map(\.name), ["Party", "Build-up", "Your drops"])
        XCTAssertEqual(model.activeSoundBank.id, SoundPadBank.partyID)
        XCTAssertEqual(model.padMode(.a), .cues)
        XCTAssertNil(model.padSound(.a, index: 0), "the default Party bank names sounds this library does not have")
    }

    func testSetsAreCreatedRenamedAndDeleted() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let environment = try Self.environment(box)
        let model = StudioViewModel(environment: environment)
        model.startSoundPads()
        model.assignSound("tone", toSlot: 2)
        XCTAssertEqual(model.activeSoundBank.slots[2], "tone")

        // New set, empty; then a copy of the active one.
        XCTAssertFalse(model.createSoundBank(named: "   ", duplicatingActive: false), "an empty name makes nothing")
        XCTAssertTrue(model.createSoundBank(named: "Warm-up", duplicatingActive: false))
        XCTAssertEqual(model.activeSoundBank.name, "Warm-up")
        XCTAssertEqual(model.activeSoundBank.slots, Array(repeating: "", count: 8))
        XCTAssertEqual(model.soundBanks.count, 4)
        model.selectSoundBank(SoundPadBank.partyID)
        XCTAssertTrue(model.createSoundBank(named: "Party copy", duplicatingActive: true))
        XCTAssertEqual(model.activeSoundBank.slots[2], "tone")
        XCTAssertEqual(model.soundBanks.count, 5)

        // Rename (a built-in one too), the name is trimmed, an empty one is refused.
        XCTAssertTrue(model.renameActiveSoundBank(to: "  Closing  "))
        XCTAssertEqual(model.activeSoundBank.name, "Closing")
        XCTAssertFalse(model.renameActiveSoundBank(to: ""))
        model.selectSoundBank(SoundPadBank.buildUpID)
        XCTAssertTrue(model.renameActiveSoundBank(to: "Rise"))
        XCTAssertEqual(model.soundBanks.first { $0.id == SoundPadBank.buildUpID }?.name, "Rise")
        XCTAssertFalse(model.deleteActiveSoundBank(), "the built-in sets stay")

        // Delete a set the user made: the pads fall back to Party.
        let mine = try XCTUnwrap(model.soundBanks.first { $0.name == "Closing" })
        model.selectSoundBank(mine.id)
        XCTAssertTrue(model.deleteActiveSoundBank())
        XCTAssertEqual(model.activeSoundBank.id, SoundPadBank.partyID)
        XCTAssertEqual(model.soundBanks.count, 4)
        XCTAssertFalse(model.soundBanks.contains { $0.id == mine.id })

        // It all persists with the settings.
        let again = StudioViewModel(environment: try Self.environment(box))
        XCTAssertEqual(again.soundBanks.map(\.name), model.soundBanks.map(\.name))
        XCTAssertEqual(again.activeSoundBank.id, SoundPadBank.partyID)
    }

    func testImportingAndRemovingASound() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let model = try Self.model(box)
        let wav = try TestAudio.writeTone(named: "my-drop", seconds: 1.2, in: box.directory)
        try model.importSound(from: wav)
        let imported = try XCTUnwrap(model.soundCatalogItems.first { $0.isImported })
        XCTAssertEqual(imported.name, "my-drop")
        XCTAssertEqual(imported.category, .voice)
        XCTAssertEqual(imported.durationSeconds, 1.2, accuracy: 0.02, "the length is read through Media Foundation")
        XCTAssertEqual(model.soundCatalogItems.count, 3)
        guard case .imported(let path) = imported.source else { return XCTFail("not an import") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        model.assignSound(imported.id, toSlot: 5)
        XCTAssertEqual(model.activeSoundBank.slots[5], imported.id)
        XCTAssertEqual(model.padSound(.b, index: 1)?.id, imported.id, "deck B's second pad is slot 5")

        // Bundled sounds stay; an import goes, and so does its slot.
        model.removeImportedSound("tone")
        XCTAssertEqual(model.soundCatalogItems.count, 3)
        model.removeImportedSound(imported.id)
        XCTAssertEqual(model.soundCatalogItems.count, 2)
        XCTAssertEqual(model.activeSoundBank.slots[5], "")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))

        // Something that is not sound is refused with the Mac's words, and nothing is added.
        let junk = box.directory.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: junk)
        let problem = model.importSounds(from: [junk])
        XCTAssertEqual(problem, "notes.txt: Sounds can be WAV, AIFF, MP3 or M4A files (not .txt).")
        XCTAssertEqual(model.soundCatalogItems.count, 2)
        XCTAssertNil(model.importSounds(from: [wav]))
        XCTAssertEqual(model.soundCatalogItems.count, 3)
    }

    func testAPadPlaysThroughTheEngineIntoTheMaster() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let model = try Self.model(box)
        model.assignSound("tone", toSlot: 0)
        await waitUntil(10, "the sound loads into the sampler") { model.engine.isSoundLoaded(id: "tone") }
        XCTAssertFalse(model.isPadPlaying(.a, index: 0))

        model.firePad(.a, index: 0)
        let out = model.engine.renderOfflineForTesting(frames: 4800)
        XCTAssertGreaterThan(Self.peak(out), 0.05, "the tone reaches the master")
        XCTAssertTrue(model.isPadPlaying(.a, index: 0))
        model.releasePad(.a, index: 0)
        // A 0.5 s one-shot: rendering past its end leaves the pad idle and the master silent.
        _ = model.engine.renderOfflineForTesting(frames: 48_000)
        XCTAssertFalse(model.isPadPlaying(.a, index: 0))
        XCTAssertEqual(Self.peak(model.engine.renderOfflineForTesting(frames: 4800)), 0, accuracy: 0.0001)

        // The Sounds level follows the engine; zero is silent.
        model.setSoundsVolume(0)
        XCTAssertEqual(model.engine.soundPlayer.currentVolume, 0)
        _ = model.engine.renderOfflineForTesting(frames: 4800)       // the level is ramped across one block
        model.firePad(.a, index: 0)
        XCTAssertEqual(Self.peak(model.engine.renderOfflineForTesting(frames: 4800)), 0, accuracy: 0.0001)
        XCTAssertEqual(model.settings.soundsVolume, 0)
        model.setSoundsVolume(2, persist: false)
        XCTAssertEqual(model.engine.soundPlayer.currentVolume, 1, "clamped to 0...1")
        XCTAssertEqual(model.settings.soundsVolume, 0, "mid-drag does not write the settings")
    }

    func testAHoldableSoundLoopsWhileThePadIsDownAndLetsGoOnRelease() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let model = try Self.model(box)
        model.assignSound("loop", toSlot: 4)
        await waitUntil(10, "the loop loads") { model.engine.isSoundLoaded(id: "loop") }
        model.firePad(.b, index: 0)
        _ = model.engine.renderOfflineForTesting(frames: 48_000)       // twice its length
        XCTAssertTrue(model.isPadPlaying(.b, index: 0), "a held holdable sound keeps looping")
        model.releasePad(.b, index: 0)
        _ = model.engine.renderOfflineForTesting(frames: 48_000)
        XCTAssertFalse(model.isPadPlaying(.b, index: 0), "it plays on to its end after the release")

        // Leaving Sounds mode lets go of a held pad; releaseAllPads does for every deck.
        model.setPadMode(.b, .sounds)
        XCTAssertEqual(model.padMode(.b), .sounds)
        model.firePad(.b, index: 0)
        XCTAssertTrue(model.soundPads.holds.isHeld(4))
        model.setPadMode(.b, .cues)
        XCTAssertFalse(model.soundPads.holds.isHeld(4))
        model.firePad(.b, index: 0)
        model.releaseAllPads()
        XCTAssertEqual(model.soundPads.holds.slots, [])
    }

    func testThePaneStateIsTheBankTheSlotsAndTheSearchedList() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        let model = try Self.model(box)
        model.assignSound("tone", toSlot: 0)
        model.assignSound("loop", toSlot: 7)
        let all = model.soundsPaneState(query: "")
        XCTAssertEqual(all.activeBankName, "Party")
        XCTAssertFalse(all.canDeleteActiveBank)
        XCTAssertEqual(all.banks.map(\.name), ["Party", "Build-up", "Your drops"])
        XCTAssertEqual(all.banks.map(\.isActive), [true, false, false])
        XCTAssertEqual(all.slots.map(\.label), ["A1", "A2", "A3", "A4", "B1", "B2", "B3", "B4"])
        XCTAssertEqual(all.slots[0].soundName, "Test tone")
        XCTAssertEqual(all.slots[0].category, .horns)
        XCTAssertEqual(all.slots[0].deck, .a)
        XCTAssertEqual(all.slots[7].legend, "Loop pad")
        XCTAssertEqual(all.slots[7].deck, .b)
        XCTAssertEqual(all.slots[1].legend, "\u{2014}", "an empty pad shows the dash")
        XCTAssertNil(all.slots[1].soundID)
        XCTAssertEqual(all.groups.map(\.category), [.horns, .sirens], "grouped in the usual order")
        XCTAssertEqual(all.groups[0].rows.map(\.durationText), ["0.5 s"])
        XCTAssertNil(all.emptyTitle)
        XCTAssertEqual(all.volume, 0.8, accuracy: 0.0001)

        XCTAssertEqual(model.soundsPaneState(query: "siren").groups.flatMap(\.rows).map(\.id), ["loop"], "the category counts as a word")
        let none = model.soundsPaneState(query: "zzz")
        XCTAssertEqual(none.emptyTitle, "No sounds match")
        XCTAssertEqual(none.emptyDetail, "Try fewer words.")
        XCTAssertEqual(model.soundAssignTitles(forSlots: 0..<2).map(\.title), ["A1 \u{B7} Test tone", "A2"])

        model.setSoundsQuantize(true)
        XCTAssertTrue(model.soundsPaneState(query: "").quantize)
        model.selectSoundBank(SoundPadBank.yourDropsID)
        XCTAssertEqual(model.soundsPaneState(query: "").slots.compactMap(\.soundID), [])
    }

    func testAnEmptyLibraryHasItsOwnWords() async throws {
        let box = Sandbox(); defer { box.cleanUp() }
        var environment = StudioEnvironment.isolated(directory: box.directory)
        environment.soundCatalog = SoundCatalog.windows(resourcesDirectory: nil, importDirectory: box.directory.appendingPathComponent("Sounds"))
        let model = StudioViewModel(environment: environment)
        model.startSoundPads()
        let state = model.soundsPaneState(query: "")
        XCTAssertEqual(state.emptyTitle, "No sounds yet")
        XCTAssertEqual(state.emptyDetail, "Import a WAV, AIFF, MP3 or M4A to add your own.")
    }
}
