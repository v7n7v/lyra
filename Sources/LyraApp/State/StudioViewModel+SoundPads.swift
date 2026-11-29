import Foundation
import LyraCore

// STUB (feature/sound-ui): the sound pads' view-model API with in-memory state and a few fake sounds, so the UI
// branch compiles and can be looked at on its own. No audio is played. The real implementation
// (feature/sound-engine) replaces this file at merge time; the UI uses only what is declared here.

/// The stub's in-memory state (an extension cannot hold stored properties).
@MainActor
private final class SoundPadsStubStore {
    static let shared = SoundPadsStubStore()

    var padModes: [DeckID: PadMode] = [.a: .cues, .b: .cues]
    var imported: [SoundItem] = []
    var banks: [SoundPadBank] = [
        SoundPadBank(id: "club", name: "Club kit",
                     slots: ["air-horn", "siren-police", "riser-8", "impact-boom", "rewind-spin", "laser-zap", "", "crowd-cheer"]),
        SoundPadBank(id: "empty", name: "Empty bank", slots: Array(repeating: "", count: 8)),
    ]
    var activeBankID = "club"
    /// "A0"..."B3" to the time the sound stops (`.infinity` while a holdable pad is held).
    var playingUntil: [String: Date] = [:]

    let bundled: [SoundItem] = {
        func item(_ id: String, _ name: String, _ category: SoundCategory, _ seconds: Double, hold: Bool = false) -> SoundItem {
            SoundItem(id: id, name: name, category: category, source: .bundled(fileName: id + ".wav"),
                      durationSeconds: seconds, holdable: hold)
        }
        return [
            item("air-horn", "Air Horn", .horns, 1.6),
            item("horn-dub", "Dub Horn", .horns, 2.2),
            item("siren-police", "Police Siren", .sirens, 3.1, hold: true),
            item("siren-ambulance", "Ambulance", .sirens, 4.0, hold: true),
            item("riser-8", "Riser 8 beats", .risers, 7.5),
            item("riser-noise", "Noise Sweep Up", .risers, 5.0),
            item("impact-boom", "Boom", .impacts, 1.4),
            item("impact-hit", "Cinema Hit", .impacts, 2.8),
            item("rewind-spin", "Rewind", .rewinds, 1.8),
            item("rewind-tape", "Tape Stop", .rewinds, 1.2),
            item("laser-zap", "Laser Zap", .lasers, 0.6),
            item("whistle-ref", "Whistle", .whistles, 1.0),
            item("perc-clap", "Clap", .percussion, 0.4),
            item("voice-yeah", "Yeah!", .voice, 0.7),
            item("crowd-cheer", "Crowd Cheer", .crowd, 5.5),
        ]
    }()
}

extension StudioViewModel {
    private var soundStub: SoundPadsStubStore { SoundPadsStubStore.shared }

    public var soundCatalogItems: [SoundItem] { soundStub.bundled + soundStub.imported }

    public func padMode(_ deck: DeckID) -> PadMode { soundStub.padModes[deck] ?? .cues }

    public func setPadMode(_ deck: DeckID, _ mode: PadMode) {
        soundStub.padModes[deck] = mode
        objectWillChange.send()
    }

    public func padSound(_ deck: DeckID, index: Int) -> SoundItem? {
        guard let slot = SoundPadSlotMap.slot(deck: deck, index: index),
              activeSoundBank.slots.indices.contains(slot) else { return nil }
        let id = activeSoundBank.slots[slot]
        return id.isEmpty ? nil : soundCatalogItems.first { $0.id == id }
    }

    public func firePad(_ deck: DeckID, index: Int) {
        guard let sound = padSound(deck, index: index) else { return }
        soundStub.playingUntil["\(deck.rawValue)\(index)"] = sound.holdable ? .distantFuture : Date().addingTimeInterval(sound.durationSeconds)
    }

    public func releasePad(_ deck: DeckID, index: Int) {
        guard let sound = padSound(deck, index: index), sound.holdable else { return }
        soundStub.playingUntil["\(deck.rawValue)\(index)"] = nil
    }

    public func isPadPlaying(_ deck: DeckID, index: Int) -> Bool {
        guard let until = soundStub.playingUntil["\(deck.rawValue)\(index)"] else { return false }
        return until > Date()
    }

    public func assignSound(_ soundID: String, toSlot slot: Int) {
        guard (0..<SoundPadSlotMap.slotCount).contains(slot),
              let at = soundStub.banks.firstIndex(where: { $0.id == soundStub.activeBankID }) else { return }
        soundStub.banks[at].slots[slot] = soundID
        objectWillChange.send()
    }

    public func previewSound(_ soundID: String) {}

    public func importSound(from url: URL) throws {
        let name = url.deletingPathExtension().lastPathComponent
        soundStub.imported.append(SoundItem(id: "imported-" + url.path, name: name, category: .voice,
                                            source: .imported(path: url.path), durationSeconds: 2, holdable: false))
        objectWillChange.send()
    }

    public func removeImportedSound(_ id: String) {
        soundStub.imported.removeAll { $0.id == id }
        for at in soundStub.banks.indices {
            soundStub.banks[at].slots = soundStub.banks[at].slots.map { $0 == id ? "" : $0 }
        }
        objectWillChange.send()
    }

    public var soundBanks: [SoundPadBank] { soundStub.banks }

    public var activeSoundBank: SoundPadBank {
        soundStub.banks.first { $0.id == soundStub.activeBankID } ?? soundStub.banks[0]
    }

    public func selectSoundBank(_ id: String) {
        guard soundStub.banks.contains(where: { $0.id == id }) else { return }
        soundStub.activeBankID = id
        objectWillChange.send()
    }

    public func setSoundsVolume(_ v: Float) { updateSettings { $0.soundsVolume = min(max(v, 0), 1) } }

    public func setSoundsQuantize(_ on: Bool) { updateSettings { $0.soundsQuantize = on } }
}
