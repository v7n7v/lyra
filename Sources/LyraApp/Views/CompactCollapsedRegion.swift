import SwiftUI
import LyraCore

// The collapsed console on a short window (below `CrateShellLayout.stageMinHeight`, not Compact mode): the compact
// waveform stage on top, the two decks with the mixer, the AI DJ live strip while a set is active, and the crate's
// strip at the bottom. The decks, the mixer and the crate strip keep their own heights; the stage gets what is left
// (`CrateShellLayout.compactPlan`), so the waveforms stay visible at 1320 x 840 without squeezing anything. A new
// window height re-runs the plan: the parts move in one cut, never an animated relayout.

/// Observes the AI DJ session only for whether a set is active (the live strip's room); the stage, the decks and the
/// crate strip are built by the console and passed in, so a session update does not rebuild them.
@MainActor
struct CompactCollapsedRegion<Stage: View, Decks: View, Dock: View>: View {
    @ObservedObject var session: AIDJSessionController
    let stage: Stage
    let decks: Decks
    let dock: Dock

    init(session: AIDJSessionController, @ViewBuilder stage: () -> Stage, @ViewBuilder decks: () -> Decks,
         @ViewBuilder dock: () -> Dock) {
        self.session = session
        self.stage = stage()
        self.decks = decks()
        self.dock = dock()
    }

    var body: some View {
        let setActive = session.isActive
        CompactConsoleLayout {
            stage.layoutValue(key: CompactConsoleRoleKey.self, value: .stage)
            decks.layoutValue(key: CompactConsoleRoleKey.self, value: .decks)
            if setActive {
                AIDJLiveStrip(session: session, style: .slim)
                    .layoutValue(key: CompactConsoleRoleKey.self, value: .strip)
            }
            dock.layoutValue(key: CompactConsoleRoleKey.self, value: .dock)
        }
        .transaction { $0.animation = nil }
    }
}

enum CompactConsoleRole: Sendable { case stage, decks, strip, dock }

struct CompactConsoleRoleKey: LayoutValueKey {
    static let defaultValue: CompactConsoleRole = .decks
}

/// Places the parts from `CrateShellLayout.compactPlan`: the stage at the top with the room the others leave, the
/// decks under it, the crate strip at the bottom with the live strip just above it.
struct CompactConsoleLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        if let height = proposal.height, height.isFinite { return CGSize(width: width, height: height) }
        let heights = Self.heights(subviews, width: width)
        // Without a proposed height: the decks, the strip and the crate strip with their gaps (no stage).
        let below = heights.strip.map { CrateShellLayout.compactStripTopGap + $0 + AIDJStripModel.stripGap }
            ?? CrateShellLayout.compactDockGap
        return CGSize(width: width, height: CGFloat(heights.decks + below + heights.dock))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width
        let heights = Self.heights(subviews, width: width, regionHeight: bounds.height)
        let plan = CrateShellLayout.compactPlan(regionHeight: Double(bounds.height), deckRowHeight: heights.decks,
                                                dockHeight: heights.dock, stripHeight: heights.strip)
        for subview in subviews {
            let y: Double
            let height: Double
            switch subview[CompactConsoleRoleKey.self] {
            case .stage:
                y = 0
                height = plan.stageHeight
            case .decks:
                y = plan.decksY
                height = heights.decks
            case .strip:
                y = plan.stripY ?? plan.dockY
                height = heights.strip ?? 0
            case .dock:
                y = plan.dockY
                height = heights.dock
            }
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + CGFloat(y)), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: CGFloat(height)))
        }
    }

    /// The parts' own heights at this width (the stage has none: it takes the room that is left).
    /// The decks are measured at their ideal height (never squeezed); the crate strip is offered the whole region, like
    /// the stacked console above 920 pt does, so it sits exactly where it sits there.
    private static func heights(_ subviews: Subviews, width: CGFloat,
                                regionHeight: CGFloat? = nil) -> (decks: Double, dock: Double, strip: Double?) {
        var decks = 0.0, dock = 0.0
        var strip: Double?
        for subview in subviews {
            switch subview[CompactConsoleRoleKey.self] {
            case .stage: continue
            case .decks: decks = Double(subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height)
            case .dock: dock = Double(subview.sizeThatFits(ProposedViewSize(width: width, height: regionHeight)).height)
            case .strip: strip = AIDJStripModel.slimStripHeight
            }
        }
        return (decks, dock, strip)
    }
}

// MARK: - Collapsed console from 920 pt (the strip or the docked crate)

/// The collapsed console under the stage: the decks and the mixer at their own height on top (never squeezed), then
/// what goes under them in exactly the room left: the docked crate (with the AI DJ live strip above it while a set
/// runs, `CrateShellLayout.dockPlan`), or the live-strip gap and the 40 pt crate strip at the bottom. The region always
/// takes the height it is offered, whatever the crate's own minimum, so the console's measurement of it never depends
/// on the crate.
struct DockedConsoleLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        if let height = proposal.height, height.isFinite { return CGSize(width: width, height: height) }
        let decks = Self.decksHeight(subviews, width: width)
        return CGSize(width: width, height: decks + CGFloat(CrateShellLayout.dockGap + CrateShellLayout.dockMinHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = bounds.width
        let decks = Self.decksHeight(subviews, width: width)
        let crateY = decks + CGFloat(CrateShellLayout.dockGap)
        let crateHeight = max(0, bounds.height - crateY)
        for subview in subviews {
            switch subview[CompactConsoleRoleKey.self] {
            case .decks:
                subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading,
                              proposal: ProposedViewSize(width: width, height: decks))
            default:
                subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + crateY), anchor: .topLeading,
                              proposal: ProposedViewSize(width: width, height: crateHeight))
            }
        }
    }

    /// The decks and the mixer at their ideal height.
    private static func decksHeight(_ subviews: Subviews, width: CGFloat) -> CGFloat {
        subviews.first { $0[CompactConsoleRoleKey.self] == .decks }?
            .sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
    }
}
