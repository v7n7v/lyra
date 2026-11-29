import XCTest
import LyraCore
@testable import LyraDSPCore

// Sound pads (feature/sound-engine): the catalog and imports, the banks, the settings, the pad mapping and the
// quantize arithmetic.

/// A silent mono 16-bit PCM WAV of `seconds` at `sampleRate`.
private func wavData(seconds: Double, sampleRate: Int = 8000) -> Data {
    let frames = Int(seconds * Double(sampleRate))
    var d = Data()
    func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
    d.append("RIFF".data(using: .ascii)!); u32(36 + frames * 2)
    d.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
    d.append("data".data(using: .ascii)!); u32(frames * 2)
    d.append(Data(count: frames * 2))
    return d
}

private let catalogJSON = """
{"version":1,"sounds":[
 {"id":"horn-classic","name":"Air Horn","category":"horns","file":"horn-classic.wav","durationSeconds":1.6,"holdable":true,"loopStart":0.35,"loopEnd":1.15},
 {"id":"impact-boom","name":"Boom","category":"impacts","file":"impact-boom.wav","durationSeconds":2.0,"holdable":false},
 {"id":"mystery","name":"New Kind","category":"holograms","file":"mystery.wav"},
 {"id":"horn-classic","name":"Duplicate","category":"horns","file":"x.wav"},
 {"name":"No id","category":"horns","file":"y.wav"}
]}
"""

final class SoundCatalogTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-sounds-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
    }

    private func makeResources(catalog: String?, files: [String]) throws -> URL {
        let resources = root.appendingPathComponent("Resources", isDirectory: true)
        let sounds = resources.appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
        if let catalog { try catalog.write(to: sounds.appendingPathComponent("catalog.json"), atomically: true, encoding: .utf8) }
        for f in files { try wavData(seconds: 0.1).write(to: sounds.appendingPathComponent(f)) }
        return resources
    }

    private func makeCatalog(resources: URL?) -> SoundCatalog {
        SoundCatalog(resourcesDirectory: resources, importDirectory: root.appendingPathComponent("Imports", isDirectory: true))
    }

    private func audioFile(_ name: String, seconds: Double) throws -> URL {
        let url = root.appendingPathComponent(name)
        try wavData(seconds: seconds).write(to: url)
        return url
    }

    // MARK: Decoding

    func testCatalogJSONDecodesIncludingLoopPoints() throws {
        let items = SoundCatalog.decodeCatalog(Data(catalogJSON.utf8))
        XCTAssertEqual(items.map(\.id), ["horn-classic", "impact-boom", "mystery"], "a repeated ID and an entry without one are skipped")
        let horn = try XCTUnwrap(items.first)
        XCTAssertEqual(horn.name, "Air Horn")
        XCTAssertEqual(horn.category, .horns)
        XCTAssertEqual(horn.source, .bundled(fileName: "horn-classic.wav"))
        XCTAssertEqual(horn.durationSeconds, 1.6, accuracy: 1e-9)
        XCTAssertTrue(horn.holdable)
        XCTAssertEqual(horn.loopStart, 0.35); XCTAssertEqual(horn.loopEnd, 1.15)
        XCTAssertNil(items[1].loopStart, "older entries without loop points decode")
        XCTAssertFalse(items[1].holdable)
        XCTAssertEqual(items[2].category, .voice, "an unknown category falls back to Voice")
        XCTAssertFalse(items[2].holdable)
    }

    func testBadCatalogJSONFallsBackToAnEmptyLibrary() {
        XCTAssertTrue(SoundCatalog.decodeCatalog(Data("not json {".utf8)).isEmpty)
        XCTAssertTrue(SoundCatalog.decodeCatalog(Data("{\"version\":1}".utf8)).isEmpty)
        XCTAssertTrue(SoundCatalog.decodeCatalog(Data()).isEmpty)
        // One broken entry does not take the others down.
        let mixed = "{\"sounds\":[{\"id\":5},{\"id\":\"ok\",\"name\":\"Ok\",\"file\":\"ok.wav\"}]}"
        XCTAssertEqual(SoundCatalog.decodeCatalog(Data(mixed.utf8)).map(\.id), ["ok"])
    }

    func testTheBundledCatalogLoadsFromAnInjectedResourcesFolder() throws {
        let resources = try makeResources(catalog: catalogJSON, files: ["horn-classic.wav", "impact-boom.wav"])
        let catalog = makeCatalog(resources: resources)
        XCTAssertEqual(catalog.all.map(\.id), ["horn-classic", "impact-boom"], "a sound whose file is missing is left out")
        let horn = try XCTUnwrap(catalog.item(id: "horn-classic"))
        XCTAssertEqual(catalog.url(for: horn)?.lastPathComponent, "horn-classic.wav")
        XCTAssertNil(catalog.item(id: "nope"))
    }

    func testDamagedOrMissingCatalogFilesGiveAnEmptyLibrary() throws {
        XCTAssertTrue(makeCatalog(resources: nil).all.isEmpty)
        XCTAssertTrue(makeCatalog(resources: try makeResources(catalog: nil, files: [])).all.isEmpty)
        XCTAssertTrue(makeCatalog(resources: try makeResources(catalog: "}{", files: ["a.wav"])).all.isEmpty)
    }

    func testSoundItemRoundTripsAndOldItemsWithoutLoopPointsDecode() throws {
        let item = SoundItem(id: "x", name: "X", category: .sirens, source: .imported(path: "/tmp/x.wav"),
                             durationSeconds: 2, holdable: true, loopStart: 0.2, loopEnd: 1.2)
        XCTAssertEqual(try JSONDecoder().decode(SoundItem.self, from: JSONEncoder().encode(item)), item)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any])
        legacy["loopStart"] = nil; legacy["loopEnd"] = nil
        let decoded = try JSONDecoder().decode(SoundItem.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.loopStart); XCTAssertNil(decoded.loopEnd)
    }

    func testEveryCategoryHasADisplayName() {
        XCTAssertEqual(SoundCategory.allCases.count, 10)
        for c in SoundCategory.allCases { XCTAssertFalse(c.displayName.isEmpty) }
        XCTAssertEqual(SoundCategory.horns.displayName, "Horns")
    }

    // MARK: Import

    func testImportCopiesTheFileAndNamesItAfterIt() throws {
        let catalog = makeCatalog(resources: nil)
        let source = try audioFile("My Drop.wav", seconds: 2)
        let item = try catalog.import(url: source)
        XCTAssertEqual(item.name, "My Drop")
        XCTAssertEqual(item.category, .voice)
        XCTAssertFalse(item.holdable)
        XCTAssertEqual(item.durationSeconds, 2, accuracy: 0.01)
        XCTAssertTrue(item.isImported)
        guard case .imported(let path) = item.source else { return XCTFail("not an import") }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "copied in")
        XCTAssertTrue(path.hasPrefix(catalog.importDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the original stays")
        XCTAssertEqual(catalog.all.map(\.id), [item.id])
        XCTAssertEqual(catalog.url(for: item)?.path, path)
    }

    func testImportedSoundsComeBackAfterARelaunch() throws {
        let catalog = makeCatalog(resources: nil)
        let item = try catalog.import(url: try audioFile("one.wav", seconds: 1))
        let again = makeCatalog(resources: nil)
        XCTAssertEqual(again.imported.map(\.id), [item.id])
        XCTAssertEqual(again.imported.first?.name, "one")
        XCTAssertEqual(again.imported.first?.durationSeconds ?? 0, 1, accuracy: 0.01)
    }

    func testImportRejectsAFileOverThirtySeconds() throws {
        let catalog = makeCatalog(resources: nil)
        let long = try audioFile("long.wav", seconds: 31)
        XCTAssertThrowsError(try catalog.import(url: long)) { error in
            guard case SoundImportError.tooLong(let seconds, let limit) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(seconds, 31, accuracy: 0.01)
            XCTAssertEqual(limit, 30)
        }
        XCTAssertTrue(catalog.all.isEmpty)
        let copied = (try? FileManager.default.contentsOfDirectory(atPath: catalog.importDirectory.path)) ?? []
        XCTAssertTrue(copied.isEmpty, "nothing was copied")
        // Exactly 30 s is fine.
        XCTAssertNoThrow(try catalog.import(url: try audioFile("edge.wav", seconds: 30)))
    }

    func testImportRejectsUnsupportedAndUnreadableFiles() throws {
        let catalog = makeCatalog(resources: nil)
        let text = root.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        XCTAssertThrowsError(try catalog.import(url: text)) {
            XCTAssertEqual($0 as? SoundImportError, .unsupportedType("txt"))
        }
        let flac = root.appendingPathComponent("a.flac")
        try wavData(seconds: 1).write(to: flac)
        XCTAssertThrowsError(try catalog.import(url: flac)) {
            XCTAssertEqual($0 as? SoundImportError, .unsupportedType("flac"))
        }
        let broken = root.appendingPathComponent("broken.wav")
        try Data("this is not audio".utf8).write(to: broken)
        XCTAssertThrowsError(try catalog.import(url: broken)) {
            XCTAssertEqual($0 as? SoundImportError, .unreadable("broken.wav"))
        }
        XCTAssertThrowsError(try catalog.import(url: root.appendingPathComponent("gone.wav")))
        XCTAssertTrue(catalog.all.isEmpty)
    }

    func testImportAcceptsTheFourFormatsByExtension() throws {
        // The duration reader is injected so no encoder is needed for mp3/m4a/aiff here.
        let catalog = SoundCatalog(resourcesDirectory: nil, importDirectory: root.appendingPathComponent("Imports"),
                                   durationReader: { _ in 3 })
        for ext in ["wav", "AIFF", "aif", "mp3", "m4a"] {
            let url = root.appendingPathComponent("f.\(ext)")
            try Data([0]).write(to: url)
            XCTAssertNoThrow(try catalog.import(url: url), ext)
        }
        XCTAssertEqual(catalog.imported.count, 5)
        XCTAssertEqual(Set(catalog.imported.map(\.id)).count, 5, "each import gets its own ID")
    }

    func testRemoveDeletesTheFileAndTheEntryButNeverABundledSound() throws {
        let resources = try makeResources(catalog: catalogJSON, files: ["horn-classic.wav"])
        let catalog = makeCatalog(resources: resources)
        let item = try catalog.import(url: try audioFile("gone.wav", seconds: 1))
        guard case .imported(let path) = item.source else { return XCTFail() }
        XCTAssertFalse(catalog.remove(id: "horn-classic"), "bundled sounds stay")
        XCTAssertTrue(catalog.remove(id: item.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(catalog.all.map(\.id), ["horn-classic"])
        XCTAssertFalse(catalog.remove(id: item.id))
        XCTAssertTrue(makeCatalog(resources: resources).imported.isEmpty, "and it stays removed")
    }
}

// MARK: - Banks, settings, mapping, quantize

final class SoundPadBankAndSettingsTests: XCTestCase {

    func testTheDefaultBanks() {
        let banks = SoundPadBank.defaultBanks
        XCTAssertEqual(banks.map(\.name), ["Party", "Build-up", "Your drops"])
        for bank in banks { XCTAssertEqual(bank.slots.count, 8, bank.name) }
        XCTAssertEqual(banks[0].slots, ["horn-classic", "siren-dub", "riser-white", "rewind-tape",
                                        "impact-boom", "laser-zap", "whistle-party", "crowd-cheer"])
        XCTAssertTrue(banks[2].slots.allSatisfy { $0.isEmpty })
        XCTAssertEqual(Set(banks.map(\.id)).count, 3)
    }

    func testABankAlwaysHasEightSlots() throws {
        XCTAssertEqual(SoundPadBank(id: "x", name: "X", slots: ["a"]).slots, ["a", "", "", "", "", "", "", ""])
        XCTAssertEqual(SoundPadBank(id: "x", name: "X", slots: (0..<12).map(String.init)).slots.count, 8)
        let decoded = try JSONDecoder().decode(SoundPadBank.self, from: Data(#"{"id":"q","name":"Q","slots":["a","b"]}"#.utf8))
        XCTAssertEqual(decoded.slots.count, 8)
        XCTAssertEqual(try JSONDecoder().decode(SoundPadBank.self, from: Data(#"{"id":"q"}"#.utf8)).slots.count, 8)
    }

    func testDeckAPadsFireSlotsZeroToThreeAndDeckBSlotsFourToSeven() {
        XCTAssertEqual((0..<4).compactMap { SoundPadMapping.slot(deck: .a, index: $0) }, [0, 1, 2, 3])
        XCTAssertEqual((0..<4).compactMap { SoundPadMapping.slot(deck: .b, index: $0) }, [4, 5, 6, 7])
        XCTAssertNil(SoundPadMapping.slot(deck: .a, index: 4))
        XCTAssertNil(SoundPadMapping.slot(deck: .b, index: -1))
        XCTAssertTrue(SoundPadMapping.deckAndIndex(slot: 5)! == (.b, 1))
        XCTAssertTrue(SoundPadMapping.deckAndIndex(slot: 2)! == (.a, 2))
        XCTAssertNil(SoundPadMapping.deckAndIndex(slot: 8))
    }

    func testTheDefaultsOfTheNewSettings() {
        let s = StudioSettings()
        XCTAssertEqual(s.soundBanks, SoundPadBank.defaultBanks)
        XCTAssertEqual(s.activeSoundBankID, SoundPadBank.partyID)
        XCTAssertEqual(s.soundsVolume, 0.8)
        XCTAssertFalse(s.soundsQuantize)
        XCTAssertEqual(s.padModeA, .cues)
        XCTAssertEqual(s.padModeB, .cues)
    }

    func testSettingsRoundTrip() throws {
        var s = StudioSettings()
        s.soundBanks[1].slots[3] = "horn-triple"
        s.soundBanks.append(SoundPadBank(id: "mine", name: "Mine", slots: ["user-1234abcd"]))
        s.activeSoundBankID = "mine"
        s.soundsVolume = 0.35
        s.soundsQuantize = true
        s.padModeA = .sounds
        s.padModeB = .cues
        let back = try JSONDecoder().decode(StudioSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back, s)
        XCTAssertEqual(back.activeSoundBankID, "mine")
        XCTAssertEqual(back.padModeA, .sounds)
        XCTAssertEqual(back.soundsVolume, 0.35)
    }

    func testAnOldSettingsFileWithoutTheNewKeysStillDecodes() throws {
        let old = #"{"defaultStartOffsetSeconds":9,"autoPlayOnLoad":true,"crateListHidden":true,"scanUpcomingStreams":false}"#
        let s = try JSONDecoder().decode(StudioSettings.self, from: Data(old.utf8))
        XCTAssertEqual(s.defaultStartOffsetSeconds, 9)
        XCTAssertTrue(s.crateListHidden)
        XCTAssertEqual(s.soundBanks, SoundPadBank.defaultBanks)
        XCTAssertEqual(s.activeSoundBankID, "party")
        XCTAssertEqual(s.soundsVolume, 0.8)
        XCTAssertFalse(s.soundsQuantize)
        XCTAssertEqual(s.padModeA, .cues)
        XCTAssertEqual(s.padModeB, .cues)
        XCTAssertEqual(try JSONDecoder().decode(StudioSettings.self, from: Data("{}".utf8)).soundsVolume, 0.8)
    }

    func testDamagedSoundSettingsResetOnlyThemselves() throws {
        let bad = #"{"defaultStartOffsetSeconds":11,"soundBanks":"oops","soundsVolume":"loud","padModeA":"karaoke","padModeB":"sounds"}"#
        let s = try JSONDecoder().decode(StudioSettings.self, from: Data(bad.utf8))
        XCTAssertEqual(s.defaultStartOffsetSeconds, 11)
        XCTAssertEqual(s.soundBanks, SoundPadBank.defaultBanks)
        XCTAssertEqual(s.soundsVolume, 0.8)
        XCTAssertEqual(s.padModeA, .cues)
        XCTAssertEqual(s.padModeB, .sounds)
    }

    func testTheSettingsKeepTheirValuesInRange() {
        XCTAssertEqual(StudioSettings(soundsVolume: 3).soundsVolume, 1)
        XCTAssertEqual(StudioSettings(soundsVolume: -1).soundsVolume, 0)
        XCTAssertEqual(StudioSettings(soundsVolume: .nan).soundsVolume, 0.8)
        XCTAssertEqual(StudioSettings(soundBanks: []).soundBanks, SoundPadBank.defaultBanks)
        XCTAssertEqual(StudioSettings(activeSoundBankID: "ghost").activeSoundBankID, "party", "an unknown active bank falls back to the first")
    }

    func testSettingsPersistThroughTheStore() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lyra-sound-settings-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = StudioSettingsStore(storageURL: url)
        var s = store.load()
        s.padModeB = .sounds
        s.soundsQuantize = true
        store.save(s)
        let loaded = StudioSettingsStore(storageURL: url).load()
        XCTAssertEqual(loaded.padModeB, .sounds)
        XCTAssertTrue(loaded.soundsQuantize)
    }

    // MARK: Quantize

    private let grid120 = BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 0.95)   // a beat every 0.5 s

    func testQuantizeWaitsForTheNextBeat() {
        let seconds = SoundQuantize.delaySeconds(grid: grid120, positionSeconds: 10.1)
        XCTAssertEqual(seconds, 0.4, accuracy: 1e-9)
        XCTAssertEqual(SoundQuantize.delayFrames(delaySeconds: seconds, sampleRate: 48000), 19200)
    }

    func testQuantizeFiresAtOnceOnABeatWithoutAGridOrWithALowConfidenceGrid() {
        XCTAssertEqual(SoundQuantize.delaySeconds(grid: grid120, positionSeconds: 10.0), 0)
        XCTAssertEqual(SoundQuantize.delaySeconds(grid: grid120, positionSeconds: 10.01), 0, "within 20 ms of a beat counts as on it")
        XCTAssertEqual(SoundQuantize.delaySeconds(grid: nil, positionSeconds: 10.1), 0)
        let shaky = BeatGrid(bpm: 120, firstBeatSeconds: 0, confidence: 0.2)
        XCTAssertEqual(SoundQuantize.delaySeconds(grid: shaky, positionSeconds: 10.1), 0)
    }

    func testQuantizeFollowsThePlaybackRateAndNeverExceedsABeat() {
        // At rate 1.25 a 0.5 s track beat lasts 0.4 s of real time: 0.4 track seconds to the beat = 0.32 s.
        XCTAssertEqual(SoundQuantize.delaySeconds(grid: grid120, positionSeconds: 10.1, rate: 1.25), 0.32, accuracy: 1e-9)
        for step in 0..<100 {
            let d = SoundQuantize.delaySeconds(grid: grid120, positionSeconds: Double(step) * 0.037)
            XCTAssertGreaterThanOrEqual(d, 0)
            XCTAssertLessThanOrEqual(d, 0.5 + 1e-9)
        }
        let offset = BeatGrid(bpm: 100, firstBeatSeconds: 0.2, confidence: 0.9)   // 0.6 s beats, first at 0.2
        XCTAssertEqual(SoundQuantize.delaySeconds(grid: offset, positionSeconds: 1.0), 0.4, accuracy: 1e-9)
    }

    func testQuantizeFramesRejectNonsense() {
        XCTAssertEqual(SoundQuantize.delayFrames(delaySeconds: 0.25, sampleRate: 48000), 12000)
        XCTAssertEqual(SoundQuantize.delayFrames(delaySeconds: 0, sampleRate: 48000), 0)
        XCTAssertEqual(SoundQuantize.delayFrames(delaySeconds: -1, sampleRate: 48000), 0)
        XCTAssertEqual(SoundQuantize.delayFrames(delaySeconds: .nan, sampleRate: 48000), 0)
        XCTAssertEqual(SoundQuantize.delayFrames(delaySeconds: 0.5, sampleRate: 0), 0)
    }
}
