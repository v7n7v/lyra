import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/CrateShellView.swift (the open crate) and CrateShellParts.swift (the collapsed strip); the console swaps between
// them by `CrateShellLayout`. The crate (spec §2.7, §2.8, §3.7): collapsed it is one 40 dp line (`CrateCollapsedStrip`); open (Browse or
// Full) it is one flat panel: the search row on top, then three columns, sources (left), songs (centre), Up next (right, a 44 dp
// rail on narrow windows or when the user folds it). Nothing in the panel redraws per frame; the model's publishes (coalesced to one
// refresh per main-queue turn) rebuild the plain-data rows.

@MainActor
public final class CrateView: View {
    public let model: StudioViewModel
    public let strip: CrateCollapsedStrip
    public let header: CrateSearchHeader
    public let sidebar: CrateSourcesSidebar
    public let centre: CrateCentreColumn
    public let upNext: UpNextColumn
    public let rail: UpNextRail

    /// Tests force the console size instead of reading the window's.
    public var windowSizeOverride: Size?

    /// What the console shows for the stored request in the current window (never rewrites the request).
    public private(set) var consoleLayout: CrateShellLayout

    private let observer = ModelChangeObserver()
    private let ownerID = UUID()
    private var isOpen = false
    private var attached = false

    private static let padding = 12.0
    private static let headerHeight = 36.0
    private static let headerGap = 10.0
    private static let gutter = 14.0

    public init(model: StudioViewModel) {
        self.model = model
        strip = CrateCollapsedStrip(model: model)
        header = CrateSearchHeader(model: model)
        sidebar = CrateSourcesSidebar(model: model)
        centre = CrateCentreColumn(model: model)
        upNext = UpNextColumn(model: model)
        rail = UpNextRail(model: model)
        consoleLayout = CrateShellLayout.make(requested: model.crateBrowseState, width: 1440, height: 900)
        super.init(frame: .zero)
        for v in [strip, header, sidebar, centre, upNext, rail] as [View] { addSubview(v) }
        observer.onChange = { [weak self] in self?.refresh() }
        observer.watch(model)
        observer.watch(model.crateShell)
        observer.watch(model.crateShell.results)
        observer.watch(model.queue)
        observer.watch(model.autopilot)
        refresh()
    }


    private var consoleSize: Size {
        if let o = windowSizeOverride ?? window?.size { return o }
        // No window yet (a view built before it is attached): the console gives the crate the full width less its 14 dp
        // margins and sits it 10 dp above the bottom edge, so the frame says how big the window is.
        if frame.width > 0 { return Size(frame.width + 28, frame.maxY + 10) }
        return Size(1440, 900)
    }

    public override func windowDidChange(from old: Window?) {
        if window == nil { detach() } else { refresh() }
    }

    public override func frameSizeDidChange() { setNeedsLayout() }

    // MARK: Refresh

    /// Re-reads the layout decision and the model. Safe to call as often as you like; the model's publishes call it coalesced.
    public func refresh() {
        let size = consoleSize
        let previousLayout = consoleLayout
        consoleLayout = model.advancedConsoleLayout(width: size.width, height: size.height)
        let layoutChanged = previousLayout != consoleLayout
        let open = consoleLayout.state != .collapsed
        if open != isOpen { isOpen = open; setNeedsLayout() }
        strip.isHidden = open
        for v in [header, sidebar, centre] as [View] { v.isHidden = !open }
        let isRail = consoleLayout.upNext == .rail || model.crateShell.upNextFolded
        upNext.isHidden = !open || isRail
        rail.isHidden = !open || !isRail
        if open {
            attach()
            if !model.crateHasRoom { model.crateHasRoom = true }
            header.configure(layout: consoleLayout)
            centre.configure(layout: consoleLayout, windowWidth: size.width)
            rail.configure(isForced: consoleLayout.upNext == .rail)
            header.refresh()
            sidebar.refresh()
            centre.refresh()
            if isRail { rail.refresh() } else { upNext.refresh() }
        } else {
            detach()
            strip.refresh()
        }
        registerAnchors()
        if layoutChanged || needsFirstPaint { needsFirstPaint = false; setNeedsLayout(); setNeedsDisplay() }
    }
    private var needsFirstPaint = true

    private func attach() {
        guard !attached else { return }
        attached = true
        model.crateShell.results.attach(model, owner: ownerID)
    }

    private func detach() {
        guard attached else { return }
        attached = false
        model.crateShell.results.detach(owner: ownerID)
    }

    /// Learn Lyra's crate lessons point at these (spec §3.11).
    private func registerAnchors() {
        let a = ConsoleOverlays.anchors
        a.register(.crate, view: self)
        a.register(.crateCollapsedStrip, view: strip)
        a.register(.crateSearch, view: isOpen ? header.search : strip.search)
        a.register(.crateSources, view: sidebar)
        a.register(.crateSongTable, view: centre.table)
        a.register(.crateUpNext, view: isOpen && !upNext.isHidden ? upNext : (isOpen ? rail : strip))
        a.register(.crateWhenQueueEnds, view: upNext)
        a.register(.localFiles, view: centre.addMusicButton)
    }

    // MARK: Layout

    public override func layoutSubviews() {
        if !isOpen {
            strip.frame = bounds
            return
        }
        let p = Self.padding
        let inner = Rect(p, p, max(0, bounds.width - 2 * p), max(0, bounds.height - 2 * p))
        header.frame = Rect(inner.x, inner.y, inner.width, Self.headerHeight)
        let top = inner.y + Self.headerHeight + Self.headerGap
        let h = max(0, inner.maxY - top)
        let sidebarW = consoleLayout.sidebarWidth
        let isRail = !rail.isHidden
        let rightW = isRail ? CrateBrowseRules.upNextRailWidth : CrateBrowseRules.upNextWidth + Self.gutter
        sidebar.frame = Rect(inner.x, top, sidebarW, h)
        let upX = inner.maxX - rightW
        let centreX = inner.x + sidebarW + 0.5
        centre.frame = Rect(centreX, top, max(0, upX - 0.5 - centreX), h)
        if isRail {
            rail.frame = Rect(upX, top, rightW, h)
        } else {
            upNext.frame = Rect(upX, top, rightW, h)
        }
    }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        guard isOpen else { return }
        let r = bounds
        canvas.fillRoundedRect(r, radius: 14, CrateStyle.boardFill)
        canvas.strokeRoundedRect(r.inset(0.5), radius: 13.5, CrateStyle.hairline, width: 1)
        // The two hairline dividers between the columns.
        let top = sidebar.frame.y, bottom = sidebar.frame.maxY
        let x1 = sidebar.frame.maxX
        canvas.line(from: Point(x1, top), to: Point(x1, bottom), CrateStyle.divider, width: 0.5)
        let x2 = (rail.isHidden ? upNext.frame.x : rail.frame.x) - 0.5
        canvas.line(from: Point(x2, top), to: Point(x2, bottom), CrateStyle.divider, width: 0.5)
    }
}
