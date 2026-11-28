import Foundation

// Overhaul ownership: U2 (wave 2). Scaffold placeholders for the header's ⋯ menu and centre strip (plan §4 Header).
// FROZEN signatures: `HeaderMenuModel.entries(mode:isCompact:)`, `HeaderStatusStrip.make(…)`,
// `HeaderMenuModel.autoCompactBelowHeight`.

public enum HeaderMenuModel {
    /// Compact switches on by itself below this window height.
    public static let autoCompactBelowHeight: Double = 920

    /// The ⋯ menu rows for the current mode.
    public static func entries(mode: InterfaceMode, isCompact: Bool) -> [HeaderMenuEntry] {
        [
            HeaderMenuEntry(item: .viewLite, title: "Lite", shortcut: "⌘1", isChecked: mode == .lite),
            HeaderMenuEntry(item: .viewAdvanced, title: "Advanced", shortcut: "⌘2", isChecked: mode == .advanced),
            HeaderMenuEntry(item: .routing, title: "Audio Routing…"),
            HeaderMenuEntry(item: .compact, title: "Compact Layout", isChecked: isCompact),
            HeaderMenuEntry(item: .settings, title: "Settings…", shortcut: "⌘,"),
            HeaderMenuEntry(item: .learn, title: "Learn Lyra…"),
        ]
    }
}

extension HeaderStatusStrip {
    /// Builds the strip. `message` is shown while `now < messageUntil`. Placeholder: no progress logic.
    public static func make(deckATitle: String, deckBTitle: String, liveDeck: DeckID?, mixProgress: Double?,
                            message: String?, messageUntil: Date?, now: Date = Date()) -> HeaderStatusStrip {
        let showsMessage = message != nil && (messageUntil.map { now < $0 } ?? false)
        return HeaderStatusStrip(deckATitle: deckATitle, deckBTitle: deckBTitle, liveDeck: liveDeck,
                                 mixProgress: mixProgress, message: showsMessage ? message : nil)
    }
}
