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
