import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

/// Where every region of the console goes, as a pure function of the window size and the few model facts that matter
/// (spec §2.2, §2.8, §2.10; Mac `MainConsoleView`, `CompactCollapsedRegion`, `CrateShellLayout`). Rects are in the
/// console's coordinates. Nothing here touches a view, so it is tested directly.
public struct ConsoleLayoutPlan: Equatable {
    public var mode: InterfaceMode
    /// The Advanced console's decision (stage choice, folded decks, Up next rail). Lite fills it from its own rules.
    public var shell: CrateShellLayout
    public var header: Rect
    /// The waveform stage; nil = not drawn (Compact Layout, Lite, or a window too short for even 14 dp lanes).
    public var stage: Rect?
    /// Deck A, the mixer, deck B (the console row); nil while the decks are folded or in Lite.
    public var decks: [Rect]?
    public var mixerIndex: Int { 1 }
    /// The one-line folded decks (Browse and Full).
    public var folded: Rect?
    /// The AI DJ live strip (36 dp); nil when not shown.
    public var aiDJStrip: Rect?
    public var crate: Rect
    /// Lite: the region the Lite console draws in (decks, AI DJ panel, Up next tiles); nil in Advanced.
    public var liteHost: Rect?

    public static let sidePadding = 14.0
    public static let verticalPadding = 10.0
    public static let sectionGap = 10.0
    public static let headerHeight = 56.0
    public static let consoleRowHeight = 516.0
    public static let crateLineHeight = 40.0
    public static let foldedHeight = 40.0
    public static let mixerWidth = 412.0
    public static let minimumSize = Size(1320, 840)

    /// - Parameters:
    ///   - requested: the stored crate height (`crateBrowseState`).
    ///   - userChoseCompact: Compact Layout, the user's own choice (it drops the stage from the collapsed console).
    ///   - setActive: an AI DJ set is running (the live strip may show).
    public static func make(size: Size, mode: InterfaceMode, requested: CrateBrowseState, userChoseCompact: Bool,
                            setActive: Bool) -> ConsoleLayoutPlan {
        let w = max(0, size.width - sidePadding * 2)
        let x = sidePadding
        let header = Rect(x, verticalPadding, w, headerHeight)
        let top = verticalPadding + headerHeight + sectionGap
        let bottom = size.height - verticalPadding
        let shell = CrateShellLayout.make(requested: requested, width: size.width, height: size.height,
                                          isCompactMode: userChoseCompact)
        let stripH = AIDJStripModel.slimStripHeight, stripGap = AIDJStripModel.stripGap
        let crateLine = Rect(x, bottom - crateLineHeight, w, crateLineHeight)

        if mode == .lite {
            // Lite has no stage. Collapsed: the Lite console fills the region above the crate line. Browse: the decks
            // fold into the one-line bar (Mac `LiteFoldedDecks`: the folded line without SYNC) and the crate takes the
            // rest; the Lite console itself is not drawn. Full: the crate alone.
            switch requested {
            case .collapsed:
                return ConsoleLayoutPlan(mode: mode, shell: shell, header: header, stage: nil, decks: nil, folded: nil, aiDJStrip: nil,
                                         crate: crateLine, liteHost: Rect(x, top, w, max(0, crateLine.y - sectionGap - top)))
            case .browse:
                let fh = LiteCrateLayout.foldedBarHeight
                return ConsoleLayoutPlan(mode: mode, shell: shell, header: header, stage: nil, decks: nil,
                                         folded: Rect(x, top, w, fh), aiDJStrip: nil,
                                         crate: Rect(x, top + fh + sectionGap, w, max(0, bottom - top - fh - sectionGap)),
                                         liteHost: nil)
            case .full:
                return ConsoleLayoutPlan(mode: mode, shell: shell, header: header, stage: nil, decks: nil, folded: nil, aiDJStrip: nil,
                                         crate: Rect(x, top, w, max(0, bottom - top)), liteHost: nil)
            }
        }

        let deckW = max(0, (w - 28 - mixerWidth) / 2)
        func row(_ y: Double) -> [Rect] {
            [Rect(x, y, deckW, consoleRowHeight), Rect(x + deckW + 14, y, mixerWidth, consoleRowHeight),
             Rect(x + deckW + 14 + mixerWidth + 14, y, deckW, consoleRowHeight)]
        }

        if shell.showsDecks {
            switch shell.stage {
            case .compact:
                let plan = CrateShellLayout.compactPlan(regionHeight: bottom - top, deckRowHeight: consoleRowHeight,
                                                        dockHeight: crateLineHeight, stripHeight: setActive ? stripH : nil)
                let stage = plan.stageHeight > 0 ? Rect(x, top, w, plan.stageHeight) : nil
                let strip = plan.stripY.map { Rect(x, top + $0, w, stripH) }
                return ConsoleLayoutPlan(mode: mode, shell: shell, header: header, stage: stage, decks: row(top + plan.decksY),
                                         folded: nil, aiDJStrip: strip, crate: crateLine, liteHost: nil)
            default:
                var y = top
                var stage: Rect?
                switch shell.stage {
                case .standard:
                    let h = WaveformStageMath.metrics(for: .standard).totalHeight
                    stage = Rect(x, y, w, h); y += h + sectionGap
                case .expanded:
                    let h = WaveformStageMath.metrics(for: .expanded).totalHeight
                    stage = Rect(x, y, w, h); y += h + sectionGap
                default: break
                }
                let decks = row(y)
                // The slack goes to the gap above the crate line; the live strip sits in it when it is tall enough.
                let gap = crateLine.y - (y + consoleRowHeight)
                var strip: Rect?
                if setActive, gap >= stripH + 4 { strip = Rect(x, crateLine.y - stripGap - stripH, w, stripH) }
                return ConsoleLayoutPlan(mode: mode, shell: shell, header: header, stage: stage, decks: decks, folded: nil,
                                         aiDJStrip: strip, crate: crateLine, liteHost: nil)
            }
        }

        // Browse or Full: the stage stays on top, the decks fold into one line, the crate fills the rest.
        let stageMetrics = WaveformStageMath.metrics(for: shell.stage == .overviewsOnly ? .overviewsOnly : .standard)
        let stage = Rect(x, top, w, stageMetrics.totalHeight)
        let foldedY = stage.maxY + sectionGap
        let folded = Rect(x, foldedY, w, foldedHeight)
        var crateY = folded.maxY + sectionGap
        var strip: Rect?
        let crateRegion = bottom - crateY
        if AIDJStripModel.showsStripAboveCrate(regionHeight: crateRegion, setActive: setActive, crateOpen: true) {
            strip = Rect(x, crateY, w, stripH)
            crateY += stripH + 6
        }
        return ConsoleLayoutPlan(mode: mode, shell: shell, header: header, stage: stage, decks: nil, folded: folded, aiDJStrip: strip,
                                 crate: Rect(x, crateY, w, max(0, bottom - crateY)), liteHost: nil)
    }
}
