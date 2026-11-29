import Foundation

// U5: the console's layout decision for the crate, as pure data (crate plan §3). `MainConsoleView` measures its window,
// asks `CrateShellLayout.make`, and draws exactly what it says. Nothing here touches a view.

/// Whether the Up next column is open or folded into a rail.
public enum UpNextPresentation: Sendable, Equatable {
    case column
    case rail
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
    public static func make(requested: CrateBrowseState, width: Double, height: Double,
                            isCompactMode: Bool = false) -> CrateShellLayout {
        let state = CrateBrowseRules.effectiveState(requested: requested, windowHeight: height)
        let stage: CrateStageChoice
        switch state {
        case .collapsed:
            if isCompactMode {
                stage = .hidden
            } else if height < stageMinHeight {
                stage = .compact
            } else {
                stage = height >= expandedStageMinHeight ? .expanded : .standard
            }
        case .browse:
            stage = .standard
        case .full:
            stage = .overviewsOnly
        }
        let narrow = width < CrateBrowseRules.upNextRailBelowWidth
        return CrateShellLayout(
            requested: requested,
            state: state,
            stage: stage,
            showsDecks: state == .collapsed,
            showsFoldedDecks: state != .collapsed,
            upNext: narrow ? .rail : .column,
            sidebarWidth: width < CrateBrowseRules.compactSidebarBelowWidth
                ? CrateBrowseRules.compactSidebarWidth : CrateBrowseRules.sidebarWidth)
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

    /// Rows the open crate can show (0 when collapsed).
    public func visibleRows(windowHeight: Double) -> Int {
        state == .collapsed ? 0 : CrateBrowseRules.rowsAvailable(windowHeight: windowHeight, stage: stage)
    }
}
