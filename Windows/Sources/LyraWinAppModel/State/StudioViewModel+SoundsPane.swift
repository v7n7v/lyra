import Foundation
import LyraCore

// Mac: Views/Crate/SoundsPane.swift, the non-drawing half. What the crate's Sounds pane shows (the bank, its eight pad
// slots, the searched and grouped list of sounds) as plain data, so the console view only draws it and the tests check
// it without a window.

/// One of the eight pad slots (A1...B4) of the active bank.
public struct SoundsPaneSlot: Equatable, Sendable {
    public var slot: Int
    /// "A1"..."B4".
    public var label: String
    public var deck: DeckID
    /// The sound on the slot, nil when empty (or when the sound is gone from the library).
    public var soundID: String?
    public var soundName: String?
    public var category: SoundCategory?
    /// The text on the pad: the name cut to 12 characters, or the empty legend.
    public var legend: String
}

/// One sound in the list.
public struct SoundsPaneRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var category: SoundCategory
    /// "0.8 s", "1:05".
    public var durationText: String
    /// An import of the user's ("yours" tag, and the Assign menu offers Remove).
    public var isImported: Bool
}

public struct SoundsPaneGroup: Equatable, Sendable, Identifiable {
    public var id: String { category.rawValue }
    public var category: SoundCategory
    public var rows: [SoundsPaneRow]
}

public struct SoundsPaneState: Equatable, Sendable {
    public struct Bank: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var isActive: Bool
    }

    public var banks: [Bank]
    public var activeBankName: String
    /// "Delete set" is enabled only for a set the user made.
    public var canDeleteActiveBank: Bool
    public var slots: [SoundsPaneSlot]
    public var groups: [SoundsPaneGroup]
    public var emptyTitle: String?
    public var emptyDetail: String?
    public var volume: Float
    public var quantize: Bool

    /// The text above the pad grid.
    public static let padsCaption = "Pads · drag a sound onto a pad"
    public static let importHelp = "Add your own sounds (WAV, AIFF, MP3 or M4A)"
}

extension StudioViewModel {
    /// The Sounds pane for the search text typed in its own field.
    public func soundsPaneState(query: String) -> SoundsPaneState {
        let bank = activeSoundBank
        let byID = Dictionary(soundCatalogItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let slots = (0..<SoundPadSlotMap.slotCount).map { slot -> SoundsPaneSlot in
            let id = bank.slots.indices.contains(slot) ? bank.slots[slot] : ""
            let sound = byID[id]
            return SoundsPaneSlot(slot: slot, label: SoundPadSlotMap.label(forSlot: slot),
                                  deck: SoundPadSlotMap.target(forSlot: slot)?.deck ?? .a,
                                  soundID: sound?.id, soundName: sound?.name, category: sound?.category,
                                  legend: sound.map { SoundPadText.legend(forName: $0.name) } ?? SoundPadText.emptyLegend)
        }
        let groups = SoundCatalogGrouping.groups(items: soundCatalogItems, query: query).map { group in
            SoundsPaneGroup(category: group.category, rows: group.items.map {
                SoundsPaneRow(id: $0.id, name: $0.name, category: $0.category,
                              durationText: SoundPadText.duration($0.durationSeconds), isImported: $0.isImported)
            })
        }
        var title: String?, detail: String?
        if groups.isEmpty {
            title = query.isEmpty ? "No sounds yet" : "No sounds match"
            detail = query.isEmpty ? "Import a WAV, AIFF, MP3 or M4A to add your own." : "Try fewer words."
        }
        return SoundsPaneState(
            banks: soundBanks.map { .init(id: $0.id, name: $0.name, isActive: $0.id == bank.id) },
            activeBankName: bank.name, canDeleteActiveBank: !bank.isBuiltIn,
            slots: slots, groups: groups, emptyTitle: title, emptyDetail: detail,
            volume: settings.soundsVolume, quantize: settings.soundsQuantize)
    }

    /// "Assign to Deck A / B" entries for a sound: each slot's label plus the sound it holds now ("A1 · Air horn").
    public func soundAssignTitles(forSlots slots: Range<Int>) -> [(slot: Int, title: String)] {
        let bank = activeSoundBank
        return slots.map { slot in
            let id = bank.slots.indices.contains(slot) ? bank.slots[slot] : ""
            let current = soundCatalogItems.first { $0.id == id }?.name
            return (slot, SoundPadSlotMap.label(forSlot: slot) + (current.map { " · \($0)" } ?? ""))
        }
    }

    /// "Import": the files chosen in the picker. Returns what to tell the user (the first three failures, one per line),
    /// nil when every file went in.
    @discardableResult
    public func importSounds(from urls: [URL]) -> String? {
        var failures: [String] = []
        for url in urls {
            do { try importSound(from: url) } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        return failures.isEmpty ? nil : failures.prefix(3).joined(separator: "\n")
    }
}
