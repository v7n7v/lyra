import Foundation

// The sound pads' bookkeeping that has no engine, window or view model in it: which pads are down, and the edits a
// bank takes. The view model calls these and then talks to the engine, so what they decide is tested without an app.

/// The pads that are down right now, by bank slot (0...7). Mouse, keyboard and accessibility presses all go through
/// it, so a release is only ever delivered for a pad that was pressed.
public struct SoundPadHolds: Equatable, Sendable {
    public private(set) var slots: Set<Int> = []

    public init() {}

    public func isHeld(_ slot: Int) -> Bool { slots.contains(slot) }

    public mutating func press(_ slot: Int) { slots.insert(slot) }

    /// True when the slot was held (and is not any more).
    @discardableResult
    public mutating func release(_ slot: Int) -> Bool { slots.remove(slot) != nil }

    /// The held slots of one deck's four pads, now released, in slot order.
    public mutating func releaseAll(onDeck deck: DeckID) -> [Int] {
        let own = slots.filter { SoundPadMapping.deckAndIndex(slot: $0)?.deck == deck }.sorted()
        slots.subtract(own)
        return own
    }

    /// Every held slot, now released, in slot order.
    public mutating func releaseAll() -> [Int] {
        let all = slots.sorted()
        slots.removeAll()
        return all
    }
}

extension StudioSettings {
    /// Puts `soundID` in a slot (0...7) of bank `bankID`; "" empties the slot. False when the bank or slot is unknown.
    @discardableResult
    public mutating func assignSound(_ soundID: String, toSlot slot: Int, inBank bankID: String) -> Bool {
        guard (0..<SoundPadBank.slotCount).contains(slot),
              let bank = soundBanks.firstIndex(where: { $0.id == bankID }) else { return false }
        soundBanks[bank].slots = SoundPadBank.normalized(soundBanks[bank].slots)
        soundBanks[bank].slots[slot] = soundID
        return true
    }

    /// Blanks every slot of every bank that holds `soundID` (an imported sound that was deleted). True when any did.
    @discardableResult
    public mutating func removeSoundFromBanks(_ soundID: String) -> Bool {
        guard !soundID.isEmpty else { return false }
        var changed = false
        for b in soundBanks.indices {
            for i in soundBanks[b].slots.indices where soundBanks[b].slots[i] == soundID {
                soundBanks[b].slots[i] = ""
                changed = true
            }
        }
        return changed
    }
}

// MARK: - Sets (banks): create, rename, delete

extension SoundPadBank {
    /// The longest a set's name is kept (the bank menu is one flat line).
    public static let maxNameLength = 32

    /// The sets every install starts with. They can be renamed, never deleted.
    public static let builtInIDs: [String] = [partyID, buildUpID, yourDropsID]

    public static func isBuiltIn(id: String) -> Bool { builtInIDs.contains(id) }

    public var isBuiltIn: Bool { Self.isBuiltIn(id: id) }

    /// A set's name as it is stored: surrounding whitespace and newlines trimmed, inner runs of whitespace kept as one
    /// space, cut to `maxNameLength`. nil when nothing is left.
    public static func cleanedName(_ raw: String) -> String? {
        let words = raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let joined = words.joined(separator: " ")
        guard !joined.isEmpty else { return nil }
        return String(joined.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
    }
}

extension StudioSettings {
    /// A new set called `name`, empty or a copy of the set `duplicating` (its eight slots), made the active one.
    /// Returns its ID, or nil when the name is empty after trimming (nothing changes). The ID is new: never one that is
    /// already used, whatever `makeID` returns (it is asked again, then a counter is appended).
    @discardableResult
    public mutating func addSoundBank(named name: String, duplicating sourceID: String? = nil,
                                      makeID: () -> String = { "set-" + UUID().uuidString.lowercased() }) -> String? {
        guard let clean = SoundPadBank.cleanedName(name) else { return nil }
        let taken = Set(soundBanks.map(\.id))
        var id = makeID()
        var attempts = 0
        while id.isEmpty || taken.contains(id) {
            attempts += 1
            id = attempts < 8 ? makeID() : "set-" + UUID().uuidString.lowercased() + "-\(attempts)"
        }
        let slots = sourceID.flatMap { source in soundBanks.first { $0.id == source }?.slots } ?? []
        soundBanks.append(SoundPadBank(id: id, name: clean, slots: slots))
        activeSoundBankID = id
        return id
    }

    /// Renames any set, the built-in ones too. False (nothing changes) for an unknown set or an empty name.
    @discardableResult
    public mutating func renameSoundBank(_ id: String, to name: String) -> Bool {
        guard let clean = SoundPadBank.cleanedName(name), let index = soundBanks.firstIndex(where: { $0.id == id }) else {
            return false
        }
        soundBanks[index].name = clean
        return true
    }

    /// Deletes a set the user made. The built-in ones (Party, Build-up, Your drops) and unknown IDs are refused (false).
    /// When the deleted set was the active one the pads fall back to Party (else the first set left).
    @discardableResult
    public mutating func deleteSoundBank(_ id: String) -> Bool {
        guard !SoundPadBank.isBuiltIn(id: id), let index = soundBanks.firstIndex(where: { $0.id == id }) else {
            return false
        }
        soundBanks.remove(at: index)
        if soundBanks.isEmpty { soundBanks = SoundPadBank.defaultBanks }
        if activeSoundBankID == id || !soundBanks.contains(where: { $0.id == activeSoundBankID }) {
            activeSoundBankID = soundBanks.contains { $0.id == SoundPadBank.partyID }
                ? SoundPadBank.partyID : soundBanks[0].id
        }
        return true
    }
}
