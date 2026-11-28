import Foundation
import Combine
import LyraCore
import LyraDSP

// Overhaul ownership: U5 (wave 2). The view-model side of the crate shell (crate plan §3): the three heights,
// the selected source, the search text and filter chips, ⌘K.
// FROZEN (consumed by U3 folded decks, U4 stage, U6 table, L1): `CrateShellModel`, `crateBrowseState`
// (get / set), `openCrateSearch()`, `collapseCrate()`.
// Scaffold placeholder: the browse state maps onto today's flags (`isLibraryExpanded` = browse,
// `showFullLibrarySheet` = full), so nothing changes until U5 builds the new shell.

/// Crate shell state (U5 adds members here, never in StudioViewModel.swift).
@MainActor
public final class CrateShellModel: ObservableObject {
    @Published public var source: CrateSource = .searchEverything
    @Published public var searchText: String = ""
    @Published public var filters = TrackFilters()
    @Published public var sort = TrackSort()

    public init() {}
}

extension StudioViewModel {
    /// Collapsed / Browse / Full.
    public var crateBrowseState: CrateBrowseState {
        get {
            if showFullLibrarySheet { return .full }
            return isLibraryExpanded ? .browse : .collapsed
        }
        set {
            switch newValue {
            case .collapsed:
                showFullLibrarySheet = false
                isLibraryExpanded = false
            case .browse:
                showFullLibrarySheet = false
                isLibraryExpanded = true
            case .full:
                showFullLibrarySheet = true
            }
        }
    }

    /// ⌘K: opens the crate in Browse with the cursor in the search field. Placeholder: opens the drawer.
    public func openCrateSearch() {
        if crateBrowseState == .collapsed { crateBrowseState = .browse }
    }

    /// Esc: collapses the crate.
    public func collapseCrate() {
        crateBrowseState = .collapsed
    }
}
