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

    /// Window heights from which the collapsed console draws the waveform stage (the stage was hidden below this
    /// before the overhaul as well: the decks, the mixer and the strip need the room).
    public static let stageMinHeight: Double = 920
    /// From this height the collapsed console draws the expanded (tall) lanes.
    public static let expandedStageMinHeight: Double = 1060

    /// - Parameters:
    ///   - requested: the stored state (`crateBrowseState`).
    ///   - width / height: the console's content size.
    ///   - isCompactMode: Compact mode drops the stage from the collapsed console.
    public static func make(requested: CrateBrowseState, width: Double, height: Double,
                            isCompactMode: Bool = false) -> CrateShellLayout {
        let state = CrateBrowseRules.effectiveState(requested: requested, windowHeight: height)
        let stage: CrateStageChoice
        switch state {
        case .collapsed:
            if isCompactMode || height < stageMinHeight {
                stage = .hidden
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
