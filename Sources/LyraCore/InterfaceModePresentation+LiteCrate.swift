import Foundation

// Overhaul ownership: L1 (wave 3). The Lite console's crate (crate plan §7): a collapsed one-line strip and one open
// Browse view with search, the song list (without the waveform and energy columns) and Up next, with a single source
// menu where the Advanced console has the sidebar. Pure rules, so the mapping from the stored crate state to what the
// Lite console draws is unit-testable. The views live in `LyraApp/Views/Lite/`.

/// What the Lite console draws for a stored crate height (`StudioViewModel.crateBrowseState`).
///
/// The Lite console has no waveform stage, so Browse never has to turn into Full for lack of rows (the Advanced
/// console's `CrateBrowseRules.effectiveState` does, on a short window). Lite shows what was asked for:
///  - collapsed: the two deck cards with the AI DJ panel between them, the Up next tiles and the crate's one-line strip;
///  - browse: the decks folded into one line and the crate under it (search, songs, Up next);
///  - full: the crate alone under the header (a streaming site gets the whole height; the menu's "Sign-In Studio"
///    asks for it). The decks' keys stay on the keyboard.
public struct LiteCrateLayout: Equatable, Sendable {
    /// The stored request, shown as is.
    public var state: CrateBrowseState
    /// The two deck cards, the AI DJ panel and the Up next tiles are drawn (the crate is collapsed).
    public var showsDecks: Bool
    /// The one-line folded decks are drawn above the open crate.
    public var showsFoldedDecks: Bool

    /// The folded deck line's height (the same as the Advanced console's).
    public static let foldedBarHeight: Double = 40

    public static func make(requested: CrateBrowseState) -> LiteCrateLayout {
        LiteCrateLayout(state: requested,
                        showsDecks: requested == .collapsed,
                        showsFoldedDecks: requested == .browse)
    }

    /// The song table's optional columns in Lite: neither (crate plan §7).
    public static let tableColumns: (waveform: Bool, energy: Bool) = (waveform: false, energy: false)
}

/// The Lite source menu: the sidebar's rows in one list, with the current choice named on the menu's button.
public enum LiteCrateSources {
    /// The name the menu's button shows for `source`: its row's title, else "Search everything" (a crate that was
    /// deleted, a folder that is gone, a service that was removed).
    public static func title(for source: CrateSource, in sections: [CrateSidebarSection]) -> String {
        for section in sections {
            if let row = section.rows.first(where: { $0.source == source }) { return row.title }
        }
        return "Search everything"
    }

    /// A menu row's text: the title and, when the source counts songs, the count ("History  12").
    public static func menuTitle(for row: CrateSidebarRow) -> String {
        guard let count = row.count else { return row.title }
        return "\(row.title)  \(count)"
    }
}
