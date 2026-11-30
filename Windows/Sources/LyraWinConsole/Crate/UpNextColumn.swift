import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/UpNextColumn.swift (+ the non-drawing half in StudioViewModel+CrateViews). The Up next column
// (spec §3.7): "UP NEXT" and "6 · 31 min", the Smart Order key, the queue menu and the fold key; the AI DJ card ("AI DJ ·
// mix in 1:25" and the planned transition); the queue rows (44 tall: index, artwork, title, fit light + "129.0 · 8B", ON A /
// PINNED / AI tag, pin on hover; drag to reorder, Delete removes, right-click menu, double-click loads the idle deck); the
// drop zone ("Drop songs here to queue them"); and "When it ends: keep going · Ethiopian". Below a window width of 1180 dp (or
// folded by the user) it is a 44 dp rail: the count, "UP NEXT" and the AI DJ light; a drop on the rail queues the song.

enum UpNextMetrics {
    static let rowHeight = 40.0
    static let rowGap = 4.0
    static var stride: Double { rowHeight + rowGap }
}

/// The queue rows, virtualised like the song table (`ListMath`).
public final class UpNextListView: View {
    public let model: StudioViewModel
    private(set) var rows: [UpNextRow] = []
    private(set) var selected: Set<UUID> = []
    private var anchor: Int?
    private(set) var hoverRow: Int?
    private(set) var scrollOffset = 0.0
    /// Where a drag (a reorder, or a crate song being dropped) would insert, as a position among the rows shown.
    private(set) var insertionIndex: Int?
    private var press: (row: Int, location: Point, reordering: Bool)?
    private let artwork = SongArtwork()
    public private(set) var lastDrawnRows: Range<Int> = 0..<0

    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        MainActor.assumeIsolated { artwork.onReady = { [weak self] _ in self?.setNeedsDisplay() } }
    }

    public override var acceptsFirstResponder: Bool { true }

    @MainActor
    func update(rows new: [UpNextRow]) {
        guard new != rows else { return }
        rows = new
        let ids = Set(new.map(\.id))
        selected = selected.intersection(ids)
        hoverRow = nil
        scrollOffset = clamp(scrollOffset, 0, maxOffset)
        setNeedsDisplay()
    }

    var maxOffset: Double { ListMath.maxOffset(count: rows.count, rowHeight: UpNextMetrics.stride, viewport: bounds.height) }

    public override func frameSizeDidChange() { scrollOffset = clamp(scrollOffset, 0, maxOffset) }

    func row(at p: Point) -> Int? {
        guard bounds.contains(p) else { return nil }
        let i = Int(((p.y + scrollOffset) / UpNextMetrics.stride).rounded(.down))
        guard i >= 0, i < rows.count else { return nil }
        let within = (p.y + scrollOffset) - Double(i) * UpNextMetrics.stride
        return within <= UpNextMetrics.rowHeight ? i : nil
    }

    func rowRect(_ i: Int) -> Rect {
        Rect(0, Double(i) * UpNextMetrics.stride - scrollOffset, bounds.width, UpNextMetrics.rowHeight)
    }

    /// The insertion position (0...count) for a y coordinate.
    func insertionPosition(forY y: Double) -> Int {
        clampInt(Int(((y + scrollOffset) / UpNextMetrics.stride).rounded()), 0, rows.count)
    }

    private func clampInt(_ v: Int, _ lo: Int, _ hi: Int) -> Int { min(max(v, lo), hi) }

    func scrollTo(_ o: Double) {
        let n = clamp(o, 0, maxOffset)
        if n != scrollOffset { scrollOffset = n; setNeedsDisplay() }
    }

    func pinRect(_ r: Rect) -> Rect { Rect(r.maxX - 28, r.midY - 11, 22, 22) }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawList(canvas) }
    }

    @MainActor
    private func drawList(_ canvas: Canvas) {
        let range = ListMath.visibleRange(offset: scrollOffset, viewport: bounds.height, rowHeight: UpNextMetrics.stride, count: rows.count)
        lastDrawnRows = range
        artwork.beginPass()
        defer { artwork.endPass() }
        for i in range {
            let row = rows[i]
            let r = rowRect(i)
            let isSelected = selected.contains(i < rows.count ? rows[i].id : UUID())
            let hovering = hoverRow == i
            canvas.pushRoundedClip(r, radius: 8)
            canvas.fillRect(r, isSelected ? CrateStyle.rowSelected : (hovering ? CrateStyle.rowSelected : CrateStyle.cardFill))
            if let deck = row.onDeck { canvas.fillRect(Rect(r.x, r.y, 3, r.height), CrateStyle.deckColor(deck)) }
            canvas.popClip()
            canvas.text("\(row.position)", in: Rect(r.x + 8, r.y, 14, r.height), style: TextStyle(family: Graphics.numeralFamily, size: 10.5, align: .trailing),
                        color: CrateStyle.tertiaryText)
            let art = Rect(r.x + 30, r.midY - 14, 28, 28)
            if let image = artwork.image(for: row.artworkURL, graphics: canvas.graphics) {
                canvas.pushRoundedClip(art, radius: 5)
                canvas.draw(image, in: art)
                canvas.popClip()
            } else {
                canvas.fillRoundedRect(art, radius: 5, Color(1, 1, 1, 0.06))
                let nc = Color(1, 1, 1, 0.30)
                canvas.fillEllipse(center: Point(art.midX - 2, art.midY + 4), rx: 3, ry: 2.3, nc.paint)
                canvas.line(from: Point(art.midX + 0.8, art.midY + 3.5), to: Point(art.midX + 0.8, art.midY - 6), nc, width: 1.3)
            }
            var rightEdge = r.maxX - 8
            let showPin = hovering || row.isPinned
            if showPin {
                let pr = pinRect(r)
                canvas.fillRoundedRect(pr, radius: 6, row.isPinned ? Theme.flatFillHover : Color(1, 1, 1, 0.04))
                (row.isPinned ? CrateIcon.pinFilled : .pin).draw(canvas, in: pr.inset(5), color: row.isPinned ? Theme.text : CrateStyle.secondaryText)
                rightEdge = pr.x - 6
            }
            if let deck = row.onDeck {
                rightEdge = canvas.tag("ON \(deck.rawValue)", maxX: rightEdge, midY: r.midY, tint: CrateStyle.deckColor(deck)).x - 6
            } else if row.isPinned {
                rightEdge = canvas.tag("PINNED", maxX: rightEdge, midY: r.midY).x - 6
            } else if row.isAutoAdded {
                rightEdge = canvas.tag("AI", maxX: rightEdge, midY: r.midY).x - 6
            }
            let textX = art.maxX + 8
            let width = max(0, rightEdge - textX)
            canvas.text(row.title, in: Rect(textX, r.y + 5, width, 16), style: Theme.text(12.5, weight: 600), color: CrateStyle.primaryText)
            canvas.fitLight(row.fitLight, center: Point(textX + 3, r.y + 30), radius: 3)
            let sub = !row.detailText.isEmpty ? row.detailText : (!row.artist.isEmpty ? row.artist : (row.source.service?.displayName ?? "Local file"))
            canvas.text(sub, in: Rect(textX + 11, r.y + 23, max(0, width - 11), 14),
                        style: TextStyle(family: Graphics.numeralFamily, size: 10.5), color: CrateStyle.secondaryText)
        }
        if let n = insertionIndex {
            let y = Double(n) * UpNextMetrics.stride - scrollOffset - UpNextMetrics.rowGap / 2
            canvas.fillRoundedRect(Rect(2, y - 1, bounds.width - 4, 2), radius: 1, Color(1, 1, 1, 0.7))
        }
    }

    // MARK: Pointer

    public override func mouseMoved(_ e: MouseEvent) {
        let i = row(at: e.location)
        if i != hoverRow { hoverRow = i; setNeedsDisplay() }
    }

    public override func mouseExited() { hoverRow = nil; setNeedsDisplay() }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        guard maxOffset > 0 else { return false }
        scrollTo(scrollOffset - e.dy * UpNextMetrics.stride * 2)
        return true
    }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            guard let i = row(at: e.location) else { selected = []; setNeedsDisplay(); return }
            let row = rows[i]
            if e.button == .right {
                if !selected.contains(row.id) { selected = [row.id]; anchor = i }
                setNeedsDisplay()
                showMenu(for: row, at: e.location)
                return
            }
            guard e.button == .left else { return }
            if (hoverRow == i || row.isPinned) && pinRect(rowRect(i)).contains(e.location) {
                model.queue.setPinned(row.id, !row.isPinned)
                return
            }
            if e.modifiers.contains(.control) {
                if selected.contains(row.id) { selected.remove(row.id) } else { selected.insert(row.id) }
                anchor = i
            } else if e.modifiers.contains(.shift), let a = anchor {
                selected = Set(rows[min(a, i)...max(a, i)].map(\.id))
            } else if !selected.contains(row.id) {
                selected = [row.id]
                anchor = i
            }
            if e.clickCount >= 2 {
                model.loadUpNextRow(row, on: model.crateDeckToLoad())
                press = nil
            } else {
                press = (i, e.location, false)
            }
            setNeedsDisplay()
        }
    }

    public override func mouseDragged(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            guard var p = press else { return }
            if !p.reordering {
                guard hypot(e.location.x - p.location.x, e.location.y - p.location.y) >= CrateDragSession.startDistance else { return }
                p.reordering = true
                press = p
            }
            insertionIndex = insertionPosition(forY: e.location.y)
            setNeedsDisplay()
        }
    }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            defer { press = nil; insertionIndex = nil; setNeedsDisplay() }
            guard let p = press, p.reordering else { return }
            let moving = selected.contains(rows[p.row].id)
                ? IndexSet(rows.indices.filter { selected.contains(rows[$0].id) })
                : IndexSet(integer: p.row)
            let destination = insertionPosition(forY: e.location.y)
            model.moveUpNextRows(from: moving, to: destination)
        }
    }

    public override func mouseCancelled() { press = nil; insertionIndex = nil }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        MainActor.assumeIsolated {
            switch e.keyCode {
            case Key.delete, Key.backspace:
                guard !selected.isEmpty else { return false }
                model.queue.remove(ids: selected)
                selected = []
                setNeedsDisplay()
                return true
            case Key.down, Key.up:
                guard !rows.isEmpty else { return false }
                let current = anchor ?? (e.keyCode == Key.down ? -1 : rows.count)
                let next = min(rows.count - 1, max(0, current + (e.keyCode == Key.down ? 1 : -1)))
                selected = [rows[next].id]
                anchor = next
                scrollTo(ListMath.offset(toReveal: next, current: scrollOffset, viewport: bounds.height, rowHeight: UpNextMetrics.stride))
                setNeedsDisplay()
                return true
            default: return false
            }
        }
    }

    // MARK: Menu

    @MainActor
    func menuItems(for row: UpNextRow) -> [FlatMenuItem] {
        let model = self.model
        let ids = selected.contains(row.id) ? selected : [row.id]
        return [
            .item("Load on Deck A") { model.loadUpNextRow(row, on: .a) },
            .item("Load on Deck B") { model.loadUpNextRow(row, on: .b) },
            .item("Play Next") { model.playUpNextRowNext(row) },
            .item(row.isPinned ? "Unpin" : "Pin") { model.queue.setPinned(row.id, !row.isPinned) },
            .separator,
            .item("Remove from Queue") { model.queue.remove(ids: ids) },
        ]
    }

    @MainActor
    private func showMenu(for row: UpNextRow, at local: Point) {
        guard let window else { return }
        FlatMenuHost.present(menuItems(for: row), at: convertToWindow(local), in: window)
    }
}

extension UpNextListView: CrateDropReceiver {
    @MainActor
    public func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool {
        let n = insertionPosition(forY: point.y)
        if insertionIndex != n { insertionIndex = n; setNeedsDisplay() }
        return true
    }

    @MainActor
    public func crateDragExit() {
        if insertionIndex != nil { insertionIndex = nil; setNeedsDisplay() }
    }

    @MainActor
    public func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool {
        let n = insertionPosition(forY: point.y)
        insertionIndex = nil
        setNeedsDisplay()
        if rows.isEmpty || n >= rows.count { model.dropOnUpNextEnd(payload.tracks) }
        else { model.dropOnUpNext(payload.tracks, atVisibleIndex: n) }
        return true
    }
}

/// The Up next column.
public final class UpNextColumn: View {
    public let model: StudioViewModel
    let list: UpNextListView
    private let smartOrder = CrateIconButton(.wand)
    private let more = CrateIconButton(.ellipsis)
    private let fold = CrateIconButton(.sidebar)
    private let skipOrOn = CrateTextButton("Skip")
    private var card = AIDJCardModel.off
    private var summary = ""
    private var whenItEnds: (text: String, help: String, keepsGoing: Bool) = ("", "", true)
    private var dropTargeted = false
    private var hoverWhen = false
    private var isOrdering = false
    private var upcomingCount = 0

    private static let headerHeight = 26.0
    private static let whenHeight = 24.0
    private static let dropZoneHeight = 38.0

    public init(model: StudioViewModel) {
        self.model = model
        list = UpNextListView(model: model)
        super.init(frame: .zero)
        for v in [list, smartOrder, more, fold, skipOrOn] as [View] { addSubview(v) }
        MainActor.assumeIsolated {
            smartOrder.onTap = { [weak model] in model?.runUpNextSmartOrder() }
            fold.onTap = { [weak model] in model?.setUpNextFolded(true) }
            more.onTap = { [weak self] in self?.showMoreMenu() }
            skipOrOn.onTap = { [weak self] in
                guard let self else { return }
                if self.card.isOn { self.model.skipAIDJ() } else { self.model.setAIDJ(on: true) }
            }
        }
    }

    // Layout: header 26 / card / list (flex) / drop zone 38 / when-it-ends 24, 10 between.
    private var cardRect: Rect { Rect(14, Self.headerHeight + 10, bounds.width - 14, 58) }
    private var dropRect: Rect { Rect(14, bounds.height - Self.whenHeight - 8 - Self.dropZoneHeight, bounds.width - 14, Self.dropZoneHeight) }
    private var whenRect: Rect { Rect(14, bounds.height - Self.whenHeight, bounds.width - 14, Self.whenHeight) }

    public override func layoutSubviews() {
        let right = bounds.width
        fold.frame = Rect(right - 26, 1, 26, 24)
        more.frame = Rect(right - 54, 1, 26, 24)
        smartOrder.frame = Rect(right - 82, 1, 26, 24)
        let card = cardRect
        let buttonWidth = max(56, skipOrOn.fittingWidth(Application.shared.graphics))
        skipOrOn.frame = Rect(card.maxX - buttonWidth - 10, card.midY - 13, buttonWidth, 26)
        let listTop = card.maxY + 10
        list.frame = Rect(14, listTop, bounds.width - 14, max(0, dropRect.y - 10 - listTop))
    }

    @MainActor
    func refresh() {
        let queue = model.queue
        let rows = model.crateUpNextRows()
        list.update(rows: rows)
        summary = UpNextBuilder.summary(upcoming: queue.upcoming)
        upcomingCount = queue.upcoming.count
        card = model.crateAICard(next: rows.first?.title)
        whenItEnds = model.crateWhenItEndsLine
        isOrdering = model.crateShell.isOrdering
        smartOrder.isOn = isOrdering
        smartOrder.isEnabled = !isOrdering && queue.upcoming.count >= 2
        skipOrOn.title = card.isOn ? "Skip" : "Turn on"
        setNeedsDisplay()
    }

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawColumn(canvas) }
    }

    @MainActor
    private func drawColumn(_ canvas: Canvas) {
        canvas.caption("Up next", in: Rect(14, 0, 80, Self.headerHeight))
        canvas.text(summary, in: Rect(14 + 56, 0, max(0, bounds.width - 14 - 56 - 90), Self.headerHeight),
                    style: TextStyle(family: Graphics.numeralFamily, size: 11, align: .trailing), color: CrateStyle.tertiaryText)
        // AI DJ card.
        let c = cardRect
        canvas.fillRoundedRect(c, radius: 10, CrateStyle.cardFill)
        canvas.strokeRoundedRect(c.inset(0.5), radius: 9.5, CrateStyle.cardStroke, width: 0.75)
        canvas.fillCircle(center: Point(c.x + 15, c.y + 17), radius: 3.5, CrateStyle.ledColor(card.light))
        let textW = max(0, c.width - 26 - skipOrOn.frame.width - 20)
        canvas.text(card.headline, in: Rect(c.x + 26, c.y + 8, textW, 18), style: Theme.text(12.5, weight: 600), color: CrateStyle.primaryText)
        let lines = wrap(card.detail, style: Theme.text(11.5), width: textW, canvas: canvas, maxLines: 2)
        for (n, line) in lines.enumerated() {
            canvas.text(line, in: Rect(c.x + 26, c.y + 27 + Double(n) * 14, textW, 14), style: Theme.text(11.5), color: CrateStyle.secondaryText)
        }
        if list.rows.isEmpty {
            let r = list.frame
            canvas.text("Nothing queued", in: Rect(r.x, r.midY - 20, r.width, 18), style: Theme.text(12.5, weight: 600, align: .center), color: CrateStyle.secondaryText)
            let detail = wrap("Drag songs here, press Return on a row, or use + on a song.", style: Theme.text(11), width: r.width - 24, canvas: canvas, maxLines: 3)
            for (n, line) in detail.enumerated() {
                canvas.text(line, in: Rect(r.x + 12, r.midY - 1 + Double(n) * 14, r.width - 24, 14), style: Theme.text(11, align: .center), color: CrateStyle.tertiaryText)
            }
        }
        // Drop zone: a dashed outline.
        let d = dropRect
        if dropTargeted { canvas.fillRoundedRect(d, radius: 8, Color(1, 1, 1, 0.07)) }
        drawDashedRoundedRect(canvas, d.inset(0.5), color: Color(1, 1, 1, dropTargeted ? 0.30 : 0.14))
        canvas.text(StudioViewModel.upNextDropZoneText(targeted: dropTargeted), in: d,
                    style: Theme.text(11.5, align: .center), color: dropTargeted ? CrateStyle.secondaryText : CrateStyle.tertiaryText)
        // When it ends.
        let w = whenRect
        canvas.text(whenItEnds.text, in: Rect(w.x + 2, w.y, w.width - 18, w.height), style: Theme.text(11.5),
                    color: hoverWhen ? CrateStyle.primaryText : CrateStyle.secondaryText)
        canvas.fillCircle(center: Point(w.maxX - 4, w.midY), radius: 3, whenItEnds.keepsGoing ? Theme.ledGreen : Color(1, 1, 1, 0.22))
    }

    func drawDashedRoundedRect(_ canvas: Canvas, _ r: Rect, color: Color) {
        let dash = 5.0, gap = 4.0
        func run(from a: Point, to b: Point) {
            let len = hypot(b.x - a.x, b.y - a.y)
            var t = 0.0
            while t < len {
                let e = min(len, t + dash)
                canvas.line(from: Point(a.x + (b.x - a.x) * t / len, a.y + (b.y - a.y) * t / len),
                            to: Point(a.x + (b.x - a.x) * e / len, a.y + (b.y - a.y) * e / len), color, width: 1)
                t += dash + gap
            }
        }
        let rad = 8.0
        run(from: Point(r.x + rad, r.y), to: Point(r.maxX - rad, r.y))
        run(from: Point(r.x + rad, r.maxY), to: Point(r.maxX - rad, r.maxY))
        run(from: Point(r.x, r.y + rad), to: Point(r.x, r.maxY - rad))
        run(from: Point(r.maxX, r.y + rad), to: Point(r.maxX, r.maxY - rad))
        for (cx, cy, sx, sy) in [(r.x + rad, r.y + rad, -1.0, -1.0), (r.maxX - rad, r.y + rad, 1.0, -1.0),
                                 (r.x + rad, r.maxY - rad, -1.0, 1.0), (r.maxX - rad, r.maxY - rad, 1.0, 1.0)] {
            let p = Path().move(Point(cx + sx * rad, cy)).arc(to: Point(cx, cy + sy * rad), rx: rad, ry: rad, clockwise: sx * sy > 0)
            canvas.stroke(p, color, width: 1)
        }
    }

    // MARK: Pointer (the column's own parts)

    public override func mouseMoved(_ e: MouseEvent) {
        let inWhen = whenRect.contains(e.location)
        if inWhen != hoverWhen { hoverWhen = inWhen; setNeedsDisplay() }
    }

    public override func mouseExited() { if hoverWhen { hoverWhen = false; setNeedsDisplay() } }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            if e.button == .left, whenRect.contains(e.location) { model.toggleWhenQueueEnds() }
        }
    }

    public override var cursor: Cursor { hoverWhen ? .hand : .arrow }

    // MARK: Menus

    @MainActor
    func moreMenuItems() -> [FlatMenuItem] {
        let model = self.model
        let queue = model.queue
        var items: [FlatMenuItem] = [
            .item("Smart Order", enabled: !isOrdering && queue.upcoming.count >= 2) { model.runUpNextSmartOrder() },
        ]
        let arc = model.autopilot.settings.arc
        let arcs: [(String, EnergyArc)] = [("Steady", .steady), ("Build", .build), ("Peak → Cool", .peakThenCool)]
        items.append(.submenu("Energy Arc", arcs.map { name, value in
            .item(name, checked: arc == value) { model.updateAutopilotSettings { $0.arc = value } }
        }))
        items.append(.separator)
        if !queue.playedIDs.isEmpty { items.append(.item("Remove \(queue.playedIDs.count) Played") { queue.removePlayed() }) }
        items.append(.item("Clear Queue…", enabled: !queue.items.isEmpty) { [weak self] in self?.requestClear() })
        return items
    }

    @MainActor
    private func showMoreMenu() {
        guard let window else { return }
        let origin = more.convertToWindow(Point(0, more.bounds.height + 4))
        FlatMenuHost.present(moreMenuItems(), at: origin, in: window)
    }

    /// "Clear Queue…": more than one song asks first ("N songs will be removed. This can't be undone."), one song goes at once.
    @MainActor
    func requestClear() {
        guard model.requestClearQueue(), let window else { return }
        let count = model.queue.items.count
        let model = self.model
        let origin = more.convertToWindow(Point(-80, more.bounds.height + 4))
        FlatMenuHost.present([
            .header("Clear the whole queue?"),
            .header("\(count) songs will be removed. This can't be undone."),
            .separator,
            .item("Clear Queue") { model.queue.clear() },
            .item("Cancel") {},
        ], at: origin, in: window)
    }

    /// Greedy word wrap into at most `maxLines` lines of `width`.
    func wrap(_ text: String, style: TextStyle, width: Double, canvas: Canvas, maxLines: Int) -> [String] {
        CrateText.wrap(text, style: style, width: width, graphics: canvas.graphics, maxLines: maxLines)
    }
}

extension UpNextColumn: CrateDropReceiver {
    @MainActor
    public func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool {
        // The list handles its own insertion line; the zone and the rest of the column queue at the end.
        let inList = list.frame.contains(point)
        if !inList, !dropTargeted { dropTargeted = true; setNeedsDisplay() }
        if inList, dropTargeted { dropTargeted = false; setNeedsDisplay() }
        return true
    }

    @MainActor
    public func crateDragExit() {
        if dropTargeted { dropTargeted = false; setNeedsDisplay() }
    }

    @MainActor
    public func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool {
        dropTargeted = false
        setNeedsDisplay()
        model.dropOnUpNextEnd(payload.tracks)
        return true
    }
}

/// The 44 dp rail Up next folds into.
public final class UpNextRail: View {
    public let model: StudioViewModel
    private let unfold = CrateIconButton(.sidebar)
    private var count = 0
    private var light = AIDJKeyStatus.LED.off
    private(set) var isForced = false

    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        addSubview(unfold)
        MainActor.assumeIsolated { unfold.onTap = { [weak model] in model?.setUpNextFolded(false) } }
    }

    @MainActor
    func configure(isForced forced: Bool) {
        isForced = forced
        unfold.isHidden = forced
        setNeedsDisplay()
    }

    public override func layoutSubviews() { unfold.frame = Rect((bounds.width - 26) / 2, 2, 26, 24) }

    @MainActor
    func refresh() {
        count = model.queue.upcoming.count
        light = model.crateAICard(next: nil).light
        setNeedsDisplay()
    }

    public override func draw(_ canvas: Canvas) {
        let cx = bounds.width / 2
        var y = isForced ? 6.0 : 36.0
        canvas.text("\(count)", in: Rect(0, y, bounds.width, 18), style: TextStyle(family: Graphics.numeralFamily, size: 13, weight: 700, align: .center), color: CrateStyle.primaryText)
        y += 24
        // "UP NEXT", turned sideways on the Mac; the letters stack here (the toolkit draws no rotated text).
        for ch in "UPNEXT" {
            canvas.text(String(ch), in: Rect(0, y, bounds.width, 11), style: Theme.text(9.5, weight: 600, align: .center), color: CrateStyle.tertiaryText)
            y += 11
        }
        canvas.fillCircle(center: Point(cx, y + 14), radius: 3.5, CrateStyle.ledColor(light))
    }
}

extension UpNextRail: CrateDropReceiver {
    @MainActor public func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool { true }
    @MainActor public func crateDragExit() {}
    @MainActor public func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool {
        model.dropOnUpNextEnd(payload.tracks)
        return true
    }
}

/// Small text helpers shared by the crate's views (the toolkit draws one line at a time).
enum CrateText {
    /// Greedy word wrap into at most `maxLines` lines no wider than `width`; the last line is cut with an ellipsis when
    /// the text does not fit.
    static func wrap(_ text: String, style: TextStyle, width: Double, graphics: Graphics, maxLines: Int) -> [String] {
        guard width > 8, maxLines > 0 else { return [] }
        var lines: [String] = []
        var current = ""
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var consumed = 0
        for word in words {
            let trial = current.isEmpty ? word : current + " " + word
            if graphics.measure(trial, style).width <= width || current.isEmpty {
                current = trial
            } else {
                lines.append(current)
                current = word
                if lines.count == maxLines { break }
            }
            consumed += 1
        }
        if lines.count < maxLines, !current.isEmpty { lines.append(current); consumed = words.count }
        if consumed < words.count, var last = lines.popLast() {
            while !last.isEmpty, graphics.measure(last + "…", style).width > width { last.removeLast() }
            lines.append(last + "…")
        }
        return lines
    }
}
