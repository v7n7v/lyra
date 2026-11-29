import Foundation

// The sound pads' view logic that has no screen in it: which bank slot a deck pad is, which keys fire which pad,
// the text on a pad, and how the Sounds list is searched and grouped. Pure, so it is tested without the UI.

/// A bank has eight slots: A1...A4 are slots 0...3 (Deck A's four pads), B1...B4 are slots 4...7 (Deck B's).
public enum SoundPadSlotMap {
    public static let padsPerDeck = 4
    public static let slotCount = padsPerDeck * 2

    /// The bank slot (0...7) of pad `index` (0...3) on `deck`; nil for a pad that does not exist.
    public static func slot(deck: DeckID, index: Int) -> Int? {
        guard (0..<padsPerDeck).contains(index) else { return nil }
        return (deck == .a ? 0 : padsPerDeck) + index
    }

    /// The deck and pad index of bank slot `slot`; nil outside 0...7.
    public static func target(forSlot slot: Int) -> (deck: DeckID, index: Int)? {
        guard (0..<slotCount).contains(slot) else { return nil }
        return (slot < padsPerDeck ? .a : .b, slot % padsPerDeck)
    }

    /// "A1"..."B4".
    public static func label(forSlot slot: Int) -> String {
        guard let t = target(forSlot: slot) else { return "" }
        return "\(t.deck.rawValue)\(t.index + 1)"
    }

    public static func label(deck: DeckID, index: Int) -> String {
        slot(deck: deck, index: index).map(label(forSlot:)) ?? ""
    }

    /// The labels of all eight slots, in slot order.
    public static var labels: [String] { (0..<slotCount).map(label(forSlot:)) }
}

/// The computer keys that fire the pads: Z X C V are Deck A's pads 1-4, M , . / are Deck B's. Keyed by the physical
/// key (`NSEvent.keyCode`), so the pads stay under the same fingers on any keyboard layout.
public enum SoundPadKeyboardMap {
    public struct Entry: Equatable, Sendable {
        public let keyCode: UInt16
        /// What is printed on the key on a US keyboard.
        public let keyLabel: String
        public let deck: DeckID
        public let index: Int
    }

    public static let entries: [Entry] = [
        Entry(keyCode: 6, keyLabel: "Z", deck: .a, index: 0),
        Entry(keyCode: 7, keyLabel: "X", deck: .a, index: 1),
        Entry(keyCode: 8, keyLabel: "C", deck: .a, index: 2),
        Entry(keyCode: 9, keyLabel: "V", deck: .a, index: 3),
        Entry(keyCode: 46, keyLabel: "M", deck: .b, index: 0),
        Entry(keyCode: 43, keyLabel: ",", deck: .b, index: 1),
        Entry(keyCode: 47, keyLabel: ".", deck: .b, index: 2),
        Entry(keyCode: 44, keyLabel: "/", deck: .b, index: 3),
    ]

    public static func target(forKeyCode keyCode: UInt16) -> (deck: DeckID, index: Int)? {
        entries.first { $0.keyCode == keyCode }.map { ($0.deck, $0.index) }
    }

    public static func keyLabel(deck: DeckID, index: Int) -> String? {
        entries.first { $0.deck == deck && $0.index == index }?.keyLabel
    }

    /// Whether a key press with these modifiers may fire a pad: a bare key (Shift and Caps Lock are not
    /// "commands"), never with Command, Control or Option (those belong to menus), never a held key's repeat.
    public static func accepts(hasCommandModifier: Bool, isRepeat: Bool) -> Bool {
        !hasCommandModifier && !isRepeat
    }

    /// A lesson that is running blocks the pad keys. There is no finer signal: a lesson's steps do not declare that
    /// they own the keyboard (they only listen for the learner's actions), so a running lesson keeps the keys to
    /// itself, which also keeps a stray pad press from being read as part of a step. The picker and the finished card
    /// do not block.
    public static func tutorialBlocksPads(_ state: TutorialState) -> Bool {
        if case .running = state { return true }
        return false
    }
}

/// The words on a sound pad and in the Sounds list.
public enum SoundPadText {
    /// Longest name on a pad's legend.
    public static let maxLegendCharacters = 12
    /// Shown on an empty pad.
    public static let emptyLegend = "—"

    /// The pad's legend: the name, cut to 12 characters (the last one an ellipsis when cut).
    public static func legend(forName name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLegendCharacters else { return trimmed }
        return String(trimmed.prefix(maxLegendCharacters - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// "0.8 s", "4.2 s", "1:05": a sound's length in the list.
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "–" }
        if seconds < 10 { return String(format: "%.1f s", seconds) }
        if seconds < 60 { return String(format: "%.0f s", seconds.rounded()) }
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// The Sounds list: searched, then grouped by category in the usual order (empty groups left out).
public enum SoundCatalogGrouping {
    public struct Group: Equatable, Sendable, Identifiable {
        public var id: String { category.rawValue }
        public var category: SoundCategory
        public var items: [SoundItem]
    }

    /// True when `item` matches every word of `query` in its name or its category (case-insensitive).
    public static func matches(_ item: SoundItem, query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace })
        guard !words.isEmpty else { return true }
        let haystack = (item.name + " " + item.category.displayName).lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }

    public static func groups(items: [SoundItem], query: String) -> [Group] {
        let hits = items.filter { matches($0, query: query) }
        return SoundCategory.allCases.compactMap { category in
            let inCategory = hits.filter { $0.category == category }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return inCategory.isEmpty ? nil : Group(category: category, items: inCategory)
        }
    }
}

/// What a sound is dragged as: plain text ("lyra-sound:" + the sound's ID), like the crate's songs. Untrusted
/// when read back (any app can put text on a drag), so the ID is checked before it is used.
public enum SoundDragPayload {
    public static let prefix = "lyra-sound:"
    public static let maxIDLength = 256

    public static func text(forSoundID id: String) -> String { prefix + id }

    public static func soundID(fromDragText text: String) -> String? {
        guard text.hasPrefix(prefix), text.count <= prefix.count + maxIDLength else { return nil }
        let id = String(text.dropFirst(prefix.count))
        guard !id.isEmpty, !id.contains("\0"), !id.contains(where: { $0.isNewline }) else { return nil }
        return id
    }
}
