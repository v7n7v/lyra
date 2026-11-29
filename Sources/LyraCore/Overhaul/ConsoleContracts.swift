import Foundation

// Overhaul FROZEN contracts: header, mixer moves and deck chrome (C3, C4, C4b). Nobody edits this file
// during the waves. Implemented by: U1 (moves target rules), U2 (header menu and status strip), U3 (deck
// tempo-fix menu). See docs/plans/overhaul-ownership.md.

// MARK: - Header (C4b)

/// Items in the header's ⋯ menu.
public enum HeaderMenuItem: String, Sendable, CaseIterable, Identifiable {
    /// View: Lite (⌘1).
    case viewLite
    /// View: Advanced (⌘2).
    case viewAdvanced
    case routing
    case compact
    case settings
    case learn

    public var id: String { rawValue }
}

/// One row of the ⋯ menu, ready to show.
public struct HeaderMenuEntry: Sendable, Equatable, Identifiable {
    public var id: String { item.rawValue }
    public var item: HeaderMenuItem
    public var title: String
    /// Key equivalent shown beside the title ("⌘1"), if any.
    public var shortcut: String?
    public var isChecked: Bool
    public var isEnabled: Bool

    public init(item: HeaderMenuItem, title: String, shortcut: String? = nil, isChecked: Bool = false, isEnabled: Bool = true) {
        self.item = item
        self.title = title
        self.shortcut = shortcut
        self.isChecked = isChecked
        self.isEnabled = isEnabled
    }
}

/// The header's centre strip: `A Flying Temple ▸ Starting Over B` with the mix progress, or a short status
/// message for a few seconds.
public struct HeaderStatusStrip: Sendable, Equatable {
    /// Seconds a status message stays before the strip returns to A ▸ B.
    public static let messageSeconds: Double = 4
    public static let maxTitleLength = 120

    public var deckATitle: String
    public var deckBTitle: String
    /// The deck on air (its side is lit), nil when nothing plays.
    public var liveDeck: DeckID?
    /// 0…1 while a transition runs, else nil.
    public var mixProgress: Double?
    /// A transient message to show instead of A ▸ B (nil = show the decks).
    public var message: String?

    public init(deckATitle: String, deckBTitle: String, liveDeck: DeckID?, mixProgress: Double?, message: String?) {
        self.deckATitle = String(deckATitle.prefix(Self.maxTitleLength))
        self.deckBTitle = String(deckBTitle.prefix(Self.maxTitleLength))
        self.liveDeck = liveDeck
        self.mixProgress = mixProgress.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        self.message = message.map { String($0.prefix(160)) }
    }
}

// MARK: - Mixer moves (C3)

/// The moves row (Drop / Echo / Brake) aims at the deck you last touched. `MovesTargetRules.target(…)` (U1)
/// resolves it; the deck, mixer and folded-deck views report touches through
/// `StudioViewModel.noteDeckTouched(_:)`.
public enum DeckTouchKind: String, Sendable, CaseIterable {
    case transport, tempo, hotCue, effect, mixerChannel, load
}

// MARK: - Deck tempo fix (C4)

/// The BPM long-press menu (replaces the ÷2 / ×2 keys).
public enum DeckTempoFixChoice: String, Sendable, CaseIterable, Identifiable {
    case half
    case normal
    case double

    public var id: String { rawValue }

    /// The tempo multiplier it sets.
    public var multiplier: Double {
        switch self {
        case .half: return 0.5
        case .normal: return 1
        case .double: return 2
        }
    }
}
