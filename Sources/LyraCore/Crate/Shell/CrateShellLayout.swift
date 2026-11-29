import Foundation

// U5: the console's layout decision for the crate, as pure data (crate plan §3). `MainConsoleView` measures its window,
// asks `CrateShellLayout.make`, and draws exactly what it says. Nothing here touches a view.

/// Whether the Up next column is open or folded into a rail.
public enum UpNextPresentation: Sendable, Equatable {
    case column
    case rail
}

/// How the crate is drawn. Collapsed is either the 40 pt strip or, when the room under the decks allows it and the user
/// has not hidden the list, the docked crate (the whole crate shell under the full decks).
public enum CratePresentation: Sendable, Equatable {
    /// The one 40 pt line at the bottom (short windows, or the list hidden).
    case strip
    /// The crate shell (search, sources, songs, Up next) fills the room under the full decks and the mixer.
    case docked
    /// The decks fold into the one-line bar and the crate fills the rest.
    case browse
    /// Browse with the lanes shrunk to overviews.
    case full
}

public struct CrateShellLayout: Sendable, Equatable {
    /// What the user asked for (the stored flags).
    public var requested: CrateBrowseState
    /// What is shown (Browse may be Full on a small window).
    public var state: CrateBrowseState
    /// The waveform stage above the crate.
    public var stage: CrateStageChoice
    /// The two full decks and the mixer are drawn (collapsed); otherwise they fold into the one-line bar.
    public var showsDecks: Bool
    /// The folded deck line is drawn under the waveforms (Browse and Full).
    public var showsFoldedDecks: Bool
    public var upNext: UpNextPresentation
    /// The sources sidebar width.
    public var sidebarWidth: Double
    /// What is drawn for the crate: the strip or the docked crate when collapsed, else Browse / Full.
    public var presentation: CratePresentation = .strip
    /// Collapsed only: the docked crate would fit under the decks if the list were shown (the strip's "Show list"
    /// docks it then; otherwise it opens Browse).
    public var dockFits = false
    /// The docked crate's height (0 unless `presentation == .docked`).
    public var dockHeight: Double = 0

    /// The docked crate is drawn under the full decks.
    public var showsDockedCrate: Bool { presentation == .docked }

    /// Window heights from which the collapsed console draws the standard waveform stage above the decks. Below it the
    /// collapsed console draws the compact stage instead (the lanes in the room the decks, the mixer and the strip
    /// leave), so the waveforms never disappear.
    public static let stageMinHeight: Double = 920
    /// From this height the collapsed console draws the expanded (tall) lanes.
    public static let expandedStageMinHeight: Double = 1060

    /// - Parameters:
    ///   - requested: the stored state (`crateBrowseState`).
    ///   - width / height: the console's content size.
    ///   - isCompactMode: the user's Compact choice drops the stage from the collapsed console (the header's automatic
    ///     Compact on a short window is not passed here: the compact stage keeps the waveforms visible instead).
    ///   - listHidden: the user hid the list ("Hide list"): collapsed keeps the strip even when the dock would fit.
    ///   - aiDJSetActive: the AI DJ live strip takes its room between the decks and the docked crate.
    ///   - regionHeight / deckRowHeight: the measured collapsed region (below the stage) and the decks-and-mixer row.
    ///     nil: estimated from the window height (`estimatedRegionHeight`) and `deckRowBudget`.
    public static func make(requested: CrateBrowseState, width: Double, height: Double,
                            isCompactMode: Bool = false, listHidden: Bool = false, aiDJSetActive: Bool = false,
                            regionHeight: Double? = nil, deckRowHeight: Double? = nil) -> CrateShellLayout {
        let state = CrateBrowseRules.effectiveState(requested: requested, windowHeight: height)
        let stage: CrateStageChoice
        switch state {
        case .collapsed:
            if isCompactMode {
                stage = .hidden
            } else if height < stageMinHeight {
                stage = .compact
            } else {
                // The tallest stage that still leaves the crate strip (and the AI DJ live strip while a set runs) its
                // room under the decks; else the compact stage, which sizes itself to what is left. Decided from the
                // window and the decks only, never from a measurement under a stage (that could flip back and forth).
                let deckRow = deckRowHeight ?? deckRowBudget
                let candidates: [CrateStageChoice] = height >= expandedStageMinHeight ? [.expanded, .standard] : [.standard]
                stage = candidates.first {
                    stripFitsUnderDecks(windowHeight: height, stage: $0, deckRowHeight: deckRow, setActive: aiDJSetActive)
                } ?? .compact
            }
        case .browse:
            stage = .standard
        case .full:
            stage = .overviewsOnly
        }
        let narrow = width < CrateBrowseRules.upNextRailBelowWidth
        var layout = CrateShellLayout(
            requested: requested,
            state: state,
            stage: stage,
            showsDecks: state == .collapsed,
            showsFoldedDecks: state != .collapsed,
            upNext: narrow ? .rail : .column,
            sidebarWidth: width < CrateBrowseRules.compactSidebarBelowWidth
                ? CrateBrowseRules.compactSidebarWidth : CrateBrowseRules.sidebarWidth)
        switch state {
        case .browse: layout.presentation = .browse
        case .full: layout.presentation = .full
        case .collapsed:
            // The compact stage (short windows) takes the room the decks leave: there is none for a docked crate.
            guard stage != .compact else { break }
            let plan = dockPlan(
                regionHeight: regionHeight ?? estimatedRegionHeight(windowHeight: height, stage: stage),
                deckRowHeight: deckRowHeight ?? deckRowBudget,
                setActive: aiDJSetActive, listHidden: listHidden)
            layout.dockFits = plan.fits
            if plan.isDocked {
                layout.presentation = .docked
                layout.dockHeight = plan.crateHeight
                // A short docked crate folds Up next into its rail (the column's card, list and drop zone need
                // about 260 pt); Expand brings the column back.
                if plan.crateHeight < dockUpNextColumnMinHeight { layout.upNext = .rail }
            }
        }
        return layout
    }

    // MARK: Docked crate (collapsed console with room under the decks)

    /// The smallest docked crate: its search row, the table header and about three song rows. Below it the collapsed
    /// console keeps the 40 pt strip.
    public static let dockMinHeight: Double = 200
    /// Below this docked height Up next is the rail (its column needs the panel's chrome plus about 260 pt).
    public static let dockUpNextColumnMinHeight: Double = 340
    /// Gap between the decks and the docked crate (or the AI DJ live strip above it): the console's section gap.
    public static let dockGap: Double = 10
    /// The decks-and-mixer row's own height (the mixer is the tallest part), used until the view has measured it.
    public static let deckRowBudget: Double = 596
    /// The console's top padding and its header, above the stage (measured: the region under them is the console's
    /// height minus 96 pt, the stage and its gap, which is these plus the two 10 pt gaps).
    public static let headerBlockHeight: Double = CrateBrowseRules.windowTopInset + CrateBrowseRules.headerHeight

    /// Where the docked crate goes: under the decks (never squeezed), below the AI DJ live strip while a set is
    /// active, filling the rest of the region.
    public struct DockPlan: Sendable, Equatable {
        /// The room under the decks would hold the docked crate.
        public var fits: Bool
        /// The docked crate is drawn (it fits and the list is not hidden).
        public var isDocked: Bool
        /// The docked crate's height (the room left; meaningful when `fits`).
        public var crateHeight: Double
    }

    /// - Parameters:
    ///   - regionHeight: the collapsed region below the stage (decks, live strip, crate).
    ///   - deckRowHeight: the decks and mixer row's own height (never squeezed).
    ///   - setActive: an AI DJ set is active: its slim live strip sits between the decks and the crate.
    ///   - listHidden: the user hid the list.
    public static func dockPlan(regionHeight: Double, deckRowHeight: Double, setActive: Bool,
                                listHidden: Bool) -> DockPlan {
        let region = regionHeight.isFinite ? max(0, regionHeight) : 0
        let deck = deckRowHeight.isFinite ? max(0, deckRowHeight) : 0
        let strip = setActive ? AIDJStripModel.slimStripHeight + AIDJStripModel.stripGap : 0
        let room = max(0, region - deck - dockGap - strip)
        let fits = room >= dockMinHeight
        return DockPlan(fits: fits, isDocked: fits && !listHidden, crateHeight: room)
    }

    /// Choosing a crate source opens Browse unless the crate is (or is about to be) docked: collapsed, with room for
    /// the docked crate and the list not hidden. Pure, so ⌘K (show the list, then pick Search everything in the same
    /// turn) docks before the docked crate has appeared.
    public static func pickingASourceOpensBrowse(requested: CrateBrowseState, dockFits: Bool, listHidden: Bool) -> Bool {
        requested == .collapsed && !(dockFits && !listHidden)
    }

    /// What the collapsed console needs under the decks when the crate is the strip: the gap, the AI DJ live strip
    /// with its gap while a set is active, and the 40 pt crate strip.
    public static func stripBlockHeight(setActive: Bool) -> Double {
        dockGap + (setActive ? AIDJStripModel.slimStripHeight + AIDJStripModel.stripGap : 0) + CrateBrowseRules.collapsedHeight
    }

    /// The crate strip (and the live strip while a set is active) fits under the full decks below `stage`.
    public static func stripFitsUnderDecks(windowHeight: Double, stage: CrateStageChoice, deckRowHeight: Double,
                                           setActive: Bool) -> Bool {
        let deck = deckRowHeight.isFinite ? max(0, deckRowHeight) : deckRowBudget
        return estimatedRegionHeight(windowHeight: windowHeight, stage: stage) - deck >= stripBlockHeight(setActive: setActive)
    }

    /// The collapsed region's height estimated from the window: the window minus the header block, the stage (when
    /// it is drawn above the region) with its gap, the gap above the region and the console's bottom padding.
    public static func estimatedRegionHeight(windowHeight: Double, stage: CrateStageChoice) -> Double {
        guard windowHeight.isFinite else { return 0 }
        let stageBlock: Double
        switch stage {
        case .hidden, .compact: stageBlock = 0
        case .standard: stageBlock = WaveformStageMath.metrics(for: .standard).totalHeight + CrateBrowseRules.sectionGap
        case .expanded: stageBlock = WaveformStageMath.metrics(for: .expanded).totalHeight + CrateBrowseRules.sectionGap
        case .overviewsOnly:
            stageBlock = WaveformStageMath.metrics(for: .overviewsOnly).totalHeight + CrateBrowseRules.sectionGap
        }
        return max(0, windowHeight - headerBlockHeight - CrateBrowseRules.sectionGap - stageBlock
                   - CrateBrowseRules.windowBottomInset)
    }

    // MARK: Compact stage (collapsed console below `stageMinHeight`)

    /// Gap between the compact stage and the decks (the console's section gap).
    public static let compactStageGap: Double = 10
    /// The smallest gap between the decks and the crate strip (or the AI DJ live strip).
    public static let compactDockGap: Double = 10
    /// Gap between the decks and the AI DJ live strip (the strip's gap to the crate strip is `AIDJStripModel.stripGap`).
    /// The strip's room is then 6 + 36 + 6 = 48 pt, against the plain 10 pt gap without a set.
    public static let compactStripTopGap: Double = 6

    /// Where the collapsed console's parts go on a short window. The decks, the mixer and the crate strip keep their
    /// own heights; the stage takes what is left, up to the standard stage, and only draws when its lanes fit. While
    /// an AI DJ set is active the live strip keeps its room above the crate strip first (36 pt plus its gaps).
    public struct CompactPlan: Sendable, Equatable {
        /// The stage's drawn height (0: not drawn, too little room). Its lanes follow `WaveformStageMath.compactMetrics`.
        public var stageHeight: Double
        /// The room offered to the stage (what `stageHeight` was made from).
        public var stageRoom: Double
        public var decksY: Double
        /// The AI DJ live strip's top (nil when no set is active).
        public var stripY: Double?
        public var dockY: Double
    }

    /// - Parameters:
    ///   - regionHeight: the collapsed region below the header (stage, decks, strip, crate strip).
    ///   - deckRowHeight: the decks and mixer row's own height (never squeezed).
    ///   - dockHeight: the crate strip's height.
    ///   - stripHeight: the AI DJ live strip's height while a set is active, else nil.
    public static func compactPlan(regionHeight: Double, deckRowHeight: Double, dockHeight: Double,
                                   stripHeight: Double?) -> CompactPlan {
        let region = regionHeight.isFinite ? max(0, regionHeight) : 0
        let below: Double
        if let stripHeight {
            below = compactStripTopGap + stripHeight + AIDJStripModel.stripGap
        } else {
            below = compactDockGap
        }
        let room = max(0, region - deckRowHeight - dockHeight - below - compactStageGap)
        let stage = WaveformStageMath.compactMetrics(height: room)?.totalHeight ?? 0
        let dockY = max(0, region - dockHeight)
        return CompactPlan(
            stageHeight: stage,
            stageRoom: room,
            decksY: stage > 0 ? stage + compactStageGap : 0,
            stripY: stripHeight.map { dockY - AIDJStripModel.stripGap - $0 },
            dockY: dockY)
    }

    /// Which optional table columns fit in a centre column of this width: the waveform and energy columns go first
    /// (Lite's crate shows neither), so the track, tempo, key, time and source stay readable.
    public static func tableColumns(centreWidth: Double) -> (waveform: Bool, energy: Bool) {
        (waveform: centreWidth >= 560, energy: centreWidth >= 640)
    }

    /// The centre column's width inside the open crate: the window minus the console's padding (14 each side), the
    /// panel's padding (12 each side), the sidebar, Up next (column or rail, with its 14 pt gutter), the two hairline
    /// dividers and the centre column's own 14 pt margins.
    public func centreWidth(windowWidth: Double) -> Double {
        let upNextWidth = (upNext == .column ? CrateBrowseRules.upNextWidth : CrateBrowseRules.upNextRailWidth) + 14
        return max(0, windowWidth - 28 - 24 - sidebarWidth - upNextWidth - 28 - 1)
    }

    /// True when the crate was asked for Browse but the window forces Full.
    public var isForcedFull: Bool { requested == .browse && state == .full }

    /// Rows the crate can show: the open crate's rows, the docked crate's rows, 0 for the strip.
    public func visibleRows(windowHeight: Double) -> Int {
        switch presentation {
        case .strip: return 0
        case .docked:
            let chrome = CrateBrowseRules.panelPadding + CrateBrowseRules.searchHeaderHeight
                + CrateBrowseRules.tableHeaderHeight
            let room = dockHeight - chrome
            return room <= 0 ? 0 : Int((room / CrateBrowseRules.rowHeight).rounded(.down))
        case .browse, .full:
            return CrateBrowseRules.rowsAvailable(windowHeight: windowHeight, stage: stage)
        }
    }
}
