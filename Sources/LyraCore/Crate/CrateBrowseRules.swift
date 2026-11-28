import Foundation

// Overhaul ownership: U5 (wave 2). The crate's height rules (crate plan §3 "Three heights", §10 small screens).
// FROZEN: the names `fullBelowHeight`, `minimumRows`, `collapsedHeight` and `effectiveState(requested:windowHeight:)`.
//
// The three heights are stored in the two flags the menu commands and the lessons write (`isLibraryExpanded` = browse,
// `showFullLibrarySheet` = full). The state the console actually SHOWS is `effectiveState`: a requested Browse turns
// into Full by itself below `fullBelowHeight`, or when Browse could not show `minimumRows` song rows. The request
// itself is never rewritten, so making the window taller brings Browse back.

public enum CrateBrowseRules {
    /// Below this window height Browse becomes Full by itself.
    public static let fullBelowHeight: Double = 900
    /// Browse must show at least this many song rows (else Full).
    public static let minimumRows = 8
    /// The collapsed strip's height.
    public static let collapsedHeight: Double = 40

    // MARK: Budgets (points). The views measure real heights; these numbers only decide which state fits.

    /// The window's top inset (title bar) above the console's content.
    public static let windowTopInset: Double = 26
    /// The console's bottom padding.
    public static let windowBottomInset: Double = 10
    /// The Advanced header.
    public static let headerHeight: Double = 50
    /// Gap between the console's stacked parts.
    public static let sectionGap: Double = 10
    /// The folded deck line (`FoldedDecksBar.height`).
    public static let foldedBarHeight: Double = 40
    /// The two lanes at the standard zoom, with their panel (an upper bound: U4 may draw them shorter).
    public static let standardStageHeight: Double = 150
    /// The two overview lanes only (Full).
    public static let overviewStageHeight: Double = 92
    /// One song row.
    public static let rowHeight: Double = 38
    /// The table's column header.
    public static let tableHeaderHeight: Double = 26
    /// The search field with its chips, above the three columns.
    public static let searchHeaderHeight: Double = 78
    /// The crate panel's own padding (top and bottom together).
    public static let panelPadding: Double = 24

    // MARK: Widths

    /// Below this window width the Up next column folds into a rail. The Advanced console's minimum width is
    /// 1320, so today the rail is reached by the fold button; the automatic rail applies to a narrower host.
    public static let upNextRailBelowWidth: Double = 1180
    /// The sources sidebar becomes narrower below this width.
    public static let compactSidebarBelowWidth: Double = 1280
    public static let sidebarWidth: Double = 188
    public static let compactSidebarWidth: Double = 160
    public static let upNextWidth: Double = 292
    public static let upNextRailWidth: Double = 44

    // MARK: Heights

    /// Stage heights per choice (0 when the stage is not drawn).
    public static func stageHeight(_ stage: CrateStageChoice) -> Double {
        switch stage {
        case .hidden: return 0
        case .overviewsOnly: return overviewStageHeight
        case .standard: return standardStageHeight
        // Collapsed only (never above the open crate): at most the standard stage, sized to the room under the decks.
        case .compact: return standardStageHeight
        case .expanded: return 230
        }
    }

    /// Song rows the open crate can show when the stage above it is `stage`.
    public static func rowsAvailable(windowHeight: Double, stage: CrateStageChoice) -> Int {
        guard windowHeight.isFinite else { return 0 }
        let used = windowTopInset + windowBottomInset + headerHeight + sectionGap       // header block
            + (stage == .hidden ? 0 : stageHeight(stage) + sectionGap)                  // stage
            + foldedBarHeight + sectionGap                                              // folded decks
            + panelPadding + searchHeaderHeight + tableHeaderHeight                     // crate chrome
        let room = windowHeight - used
        return room <= 0 ? 0 : Int((room / rowHeight).rounded(.down))
    }

    /// The state actually shown for a requested state at a window height. Collapsed and Full are kept as
    /// requested; Browse becomes Full below `fullBelowHeight` or when it could not show `minimumRows` rows.
    public static func effectiveState(requested: CrateBrowseState, windowHeight: Double) -> CrateBrowseState {
        guard requested == .browse else { return requested }
        guard windowHeight.isFinite, windowHeight >= fullBelowHeight else { return .full }
        return rowsAvailable(windowHeight: windowHeight, stage: .standard) >= minimumRows ? .browse : .full
    }
}

/// How the waveform stage is drawn above the crate (the view maps it onto `WaveformStageLayout`).
public enum CrateStageChoice: Sendable, Equatable {
    /// Not drawn (Compact mode with the crate collapsed).
    case hidden
    /// Short window with the crate collapsed: the two scrolling lanes (thin overviews when there is room), sized to
    /// the room the decks, the mixer and the crate strip leave (`CrateShellLayout.compactPlan`).
    case compact
    case standard
    case expanded
    /// Full: the lanes shrink to overviews.
    case overviewsOnly
}
