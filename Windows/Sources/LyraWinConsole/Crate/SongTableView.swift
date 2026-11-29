import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/Table/* (SongTableController, SongTableCells, SongTableHeader, SongTableKeycaps, SongTableStyle).
// The song table (crate plan §3 / §4, spec §3.7): a virtualised list: only the rows intersecting the viewport are drawn, so
// 20,000 rows cost the same as twelve. Columns: # · Track (artwork, title, artist, ON A / ON B) · Waveform (the mini RGB
// waveform of the stored full-resolution waveform) · BPM (and how far from the playing deck) · Key (fit light + Camelot) ·
// Time · Energy (5 segments) · Source. A click on a header sorts (`SongTableSortRule`); keys and the context menu follow
// `SongTableKeys` / `SongTableMenuModel`; a row drags out as a `CrateDragPayload`.
//
// Rows are plain `SongTableRow` values built by the model (`CrateResultsModel`); the table formats nothing while scrolling.

enum SongTableMetrics {
    static let rowHeight = 40.0
    static let headerHeight = 24.0
    static let artworkSize = 28.0
    static let edgeWidth = 3.0
    static let inset = 8.0
    static let waveformHeight = 24.0
    static let keycapWidth = 24.0
    static let keycapHeight = 20.0
    static let keycapGap = 6.0
    /// Three keys, two gaps, the padding.
    static let keycapsWidth = keycapWidth * 3 + keycapGap * 2 + 4
    static let scrollbarWidth = 8.0
    /// How much a played row is dimmed.
    static let playedAlpha = 0.40

    struct Spec {
        var column: SongTableColumn
        var title: String
        var width: Double
        var align: TextAlign
        var flexible: Bool
    }

    /// In display order (spec §2.8: `#` 28 · Track flex (min 220) · Waveform 150 × 24 · BPM 64 · Key 56 · Time 48 · Energy 48 ·
    /// Source 36; the Mac's wider cells where the content needs them).
    static var specs: [Spec] { [
        Spec(column: .position, title: "#", width: 32, align: .center, flexible: false),
        Spec(column: .track, title: "TRACK", width: 220, align: .leading, flexible: true),
        Spec(column: .waveform, title: "WAVEFORM", width: 150, align: .leading, flexible: false),
        Spec(column: .bpm, title: "BPM", width: 68, align: .trailing, flexible: false),
        Spec(column: .key, title: "KEY", width: 58, align: .leading, flexible: false),
        Spec(column: .time, title: "TIME", width: 52, align: .trailing, flexible: false),
        Spec(column: .energy, title: "ENERGY", width: 62, align: .leading, flexible: false),
        Spec(column: .source, title: "SRC", width: 44, align: .leading, flexible: false),
    ] }

    /// The x ranges of the visible columns for a table `width` wide. The Track column takes what the fixed ones leave.
    static func columnFrames(width: Double, showsWaveform: Bool, showsEnergy: Bool) -> [(column: SongTableColumn, x: Double, width: Double)] {
        let visible = specs.filter { spec in
            switch spec.column {
            case .waveform: return showsWaveform
            case .energy: return showsEnergy
            default: return true
            }
        }
        let fixed = visible.filter { !$0.flexible }.reduce(0) { $0 + $1.width }
        let flex = max(160, width - fixed)
        var x = 0.0
        return visible.map { spec in
            let w = spec.flexible ? flex : spec.width
            defer { x += w }
            return (spec.column, x, w)
        }
    }
}

/// The table's keyboard and selection logic as data, so it is unit-tested without a window.
struct SongTableSelection: Equatable {
    private(set) var selected: Set<Int> = []
    private(set) var anchor: Int?

    var sortedIndices: [Int] { selected.sorted() }
    var single: Int? { selected.count == 1 ? selected.first : nil }
    var isEmpty: Bool { selected.isEmpty }
    func contains(_ i: Int) -> Bool { selected.contains(i) }

    mutating func clear() { selected = []; anchor = nil }
    mutating func select(_ i: Int) { selected = [i]; anchor = i }
    mutating func toggle(_ i: Int) {
        if selected.contains(i) { selected.remove(i) } else { selected.insert(i) }
        anchor = i
    }
    /// Shift-click / shift-arrow: the run from the anchor to `i`.
    mutating func extend(to i: Int) {
        let a = anchor ?? i
        selected = Set(min(a, i)...max(a, i))
    }
    mutating func selectAll(count: Int) { selected = count > 0 ? Set(0..<count) : []; anchor = count > 0 ? 0 : nil }
    /// Keeps the selection pointing at the same songs after the rows changed.
    mutating func remap(_ mapping: (Int) -> Int?) {
        let next = Set(selected.compactMap(mapping))
        selected = next
        anchor = anchor.flatMap(mapping)
    }
}

public final class SongTableView: View {
    public let model: StudioViewModel
    private(set) var rows: [SongTableRow] = []
    private var indexByID: [String: Int] = [:]
    private(set) var sort = TrackSort()
    private(set) var selection = SongTableSelection()
    private(set) var hoverRow: Int?
    private(set) var scrollOffset = 0.0
    var showsWaveform = true { didSet { setNeedsDisplay() } }
    var showsEnergy = true { didSet { setNeedsDisplay() } }
    private var waveformStyle: WaveformStyle = .rgb

    private let miniWaveforms = SongMiniWaveforms()
    private let artwork = SongArtwork()
    private var hoverHeader: SongTableColumn?
    private var draggingThumb = false
    private var thumbGrab = 0.0
    /// A press on a row that may become a drag.
    private var press: (row: Int, location: Point, started: Bool)?
    /// The rows drawn in the most recent frame (tests: virtualisation).
    public private(set) var lastDrawnRows: Range<Int> = 0..<0
    public private(set) var rowDrawCount = 0
    private var previewingID: String?
    /// Opens the Add to Crate "New Crate…" naming (the sidebar shows the inline field).
    var onNewCrateFromSongs: (([CrateTrackDrag]) -> Void)?

    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        MainActor.assumeIsolated {
            miniWaveforms.configure(source: MiniWaveformSource(cache: model.waveforms.cache, learned: model.waveforms.learned),
                                    graphics: Application.shared.graphics)
            miniWaveforms.onReady = { [weak self] _ in self?.setNeedsDisplay() }
            artwork.onReady = { [weak self] _ in self?.setNeedsDisplay() }
        }
    }

    public override var acceptsFirstResponder: Bool { true }

    // MARK: Data

    var bodyHeight: Double { max(0, bounds.height - SongTableMetrics.headerHeight) }
    var maxOffset: Double { ListMath.maxOffset(count: rows.count, rowHeight: SongTableMetrics.rowHeight, viewport: bodyHeight) }
    var columns: [(column: SongTableColumn, x: Double, width: Double)] {
        SongTableMetrics.columnFrames(width: bounds.width - (maxOffset > 0 ? SongTableMetrics.scrollbarWidth + 2 : 0),
                                      showsWaveform: showsWaveform, showsEnergy: showsEnergy)
    }

    /// New rows from the model. The selection stays on the same songs; a new sort or source scrolls to the top.
    @MainActor
    func update(rows newRows: [SongTableRow], sort newSort: TrackSort, scrollToTop: Bool = false) {
        let selectedIDs = selection.sortedIndices.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }
        let sortChanged = newSort != sort
        sort = newSort
        let changed = newRows != rows
        rows = newRows
        if changed {
            indexByID = Dictionary(newRows.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
            let keep = Set(selectedIDs)
            selection.clear()
            for (i, row) in newRows.enumerated() where keep.contains(row.id) { selection.toggle(i) }
            hoverRow = nil
            press = nil
        }
        if sortChanged || scrollToTop { scrollOffset = 0 }
        scrollOffset = clamp(scrollOffset, 0, maxOffset)
        waveformStyle = model.waveformSettings.style
        setNeedsDisplay()
    }

    func scrollTo(_ offset: Double) {
        let n = clamp(offset, 0, maxOffset)
        if n != scrollOffset { scrollOffset = n; setNeedsDisplay() }
    }

    public override func frameSizeDidChange() { scrollOffset = clamp(scrollOffset, 0, maxOffset) }

    func row(at p: Point) -> Int? {
        guard p.y >= SongTableMetrics.headerHeight, p.x >= 0, p.x < bounds.width else { return nil }
        let i = Int(((p.y - SongTableMetrics.headerHeight + scrollOffset) / SongTableMetrics.rowHeight).rounded(.down))
        return i >= 0 && i < rows.count ? i : nil
    }

    func rowRect(_ i: Int) -> Rect {
        Rect(0, SongTableMetrics.headerHeight + Double(i) * SongTableMetrics.rowHeight - scrollOffset, bounds.width, SongTableMetrics.rowHeight)
    }

    func scrollToReveal(_ i: Int) {
        scrollTo(ListMath.offset(toReveal: i, current: scrollOffset, viewport: bodyHeight, rowHeight: SongTableMetrics.rowHeight))
    }

    /// The row whose keycaps show: the hovered one, else the only selected one.
    var keycapRow: Int? { hoverRow ?? selection.single }

    func keycapRects(row i: Int) -> [(kind: SongKeycapKind, rect: Rect)] {
        guard let track = columns.first(where: { $0.column == .track }) else { return [] }
        let r = rowRect(i)
        let right = track.x + track.width - 10
        let top = r.y + (r.height - SongTableMetrics.keycapHeight) / 2
        let kinds: [SongKeycapKind] = [.loadA, .loadB, .queue]
        return kinds.enumerated().map { n, kind in
            let x = right - SongTableMetrics.keycapsWidth + 2 + Double(n) * (SongTableMetrics.keycapWidth + SongTableMetrics.keycapGap)
            return (kind, Rect(x, top, SongTableMetrics.keycapWidth, SongTableMetrics.keycapHeight))
        }
    }

    private func keycap(at p: Point) -> SongKeycapKind? {
        guard let i = keycapRow, rows.indices.contains(i) else { return nil }
        return keycapRects(row: i).first { $0.rect.contains(p) }?.kind
    }

    private var thumbRect: Rect? {
        guard let t = ListMath.thumb(offset: scrollOffset, count: rows.count, rowHeight: SongTableMetrics.rowHeight, viewport: bodyHeight,
                                     trackLength: bodyHeight) else { return nil }
        return Rect(bounds.width - SongTableMetrics.scrollbarWidth - 2, SongTableMetrics.headerHeight + t.start, SongTableMetrics.scrollbarWidth, t.length)
    }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawTable(canvas) }
    }

    @MainActor
    private func drawTable(_ canvas: Canvas) {
        let cols = columns
        artwork.beginPass()
        defer { artwork.endPass() }
        drawHeader(canvas, cols)
        canvas.pushClip(Rect(0, SongTableMetrics.headerHeight, bounds.width, bodyHeight))
        let range = ListMath.visibleRange(offset: scrollOffset, viewport: bodyHeight, rowHeight: SongTableMetrics.rowHeight, count: rows.count)
        lastDrawnRows = range
        rowDrawCount = 0
        for i in range {
            drawRow(canvas, i, cols)
            rowDrawCount += 1
        }
        canvas.popClip()
        if let t = thumbRect {
            canvas.fillRoundedRect(t, radius: 4, draggingThumb ? Color(hex: 0x6B6F7B) : Color(hex: 0x484B56).withAlpha(0.8))
        }
    }

    private func drawHeader(_ canvas: Canvas, _ cols: [(column: SongTableColumn, x: Double, width: Double)]) {
        let h = SongTableMetrics.headerHeight
        for c in cols {
            guard let spec = SongTableMetrics.specs.first(where: { $0.column == c.column }) else { continue }
            let indicator = SongTableSortRule.indicator(for: c.column, sort: sort)
            let color: Color = indicator != nil || hoverHeader == c.column ? CrateStyle.secondaryText : CrateStyle.tertiaryText
            let style = TextStyle(family: Theme.fontFamily, size: 9.5, weight: 600, align: spec.align, letterSpacing: 0.9)
            let arrow = indicator == nil ? 0.0 : 10.0
            let inset = SongTableMetrics.inset
            let area = spec.align == .center
                ? Rect(c.x + 2, 0, c.width - 4, h)
                : Rect(c.x + inset, 0, c.width - 2 * inset - arrow, h)
            canvas.text(spec.title, in: area, style: style, color: color)
            if let ascending = indicator {
                let tw = min(canvas.graphics.measure(spec.title, style).width, area.width)
                let ox: Double
                switch spec.align {
                case .trailing: ox = c.x + c.width - inset - 7
                case .center: ox = c.x + c.width / 2 + tw / 2 + 3
                case .leading: ox = area.x + tw + 5
                }
                let my = h / 2 + 1
                let path = Path()
                if ascending {
                    path.move(Point(ox, my + 2)).line(Point(ox + 3.5, my - 2)).line(Point(ox + 7, my + 2))
                } else {
                    path.move(Point(ox, my - 2)).line(Point(ox + 3.5, my + 2)).line(Point(ox + 7, my - 2))
                }
                canvas.stroke(path, color, width: 1.3)
            }
        }
        canvas.fillRect(Rect(8, h - 0.5, max(0, bounds.width - 16), 0.5), Color(1, 1, 1, 0.05))
    }

    @MainActor
    private func drawRow(_ canvas: Canvas, _ i: Int, _ cols: [(column: SongTableColumn, x: Double, width: Double)]) {
        let row = rows[i]
        let r = rowRect(i)
        let selected = selection.contains(i)
        let dim = row.isPlayed ? SongTableMetrics.playedAlpha : 1.0
        if selected || hoverRow == i {
            canvas.fillRoundedRect(r.inset(Insets(top: 1, left: 4, bottom: 1, right: 4)), radius: 6, selected ? CrateStyle.rowSelected : Color(1, 1, 1, 0.035))
        } else {
            canvas.fillRect(Rect(12, r.maxY - 0.5, r.width - 24, 0.5), Color(1, 1, 1, 0.05))
        }
        if let deck = row.loadedOn {
            canvas.fillRoundedRect(Rect(0, r.y + 8, SongTableMetrics.edgeWidth, r.height - 16), radius: 1.5, CrateStyle.deckColor(deck))
        }
        let showCaps = keycapRow == i
        for c in cols {
            let cell = Rect(c.x, r.y, c.width, r.height)
            switch c.column {
            case .position:
                canvas.text("\(row.position)", in: cell.inset(Insets(horizontal: 2, vertical: 0)),
                            style: TextStyle(family: Graphics.numeralFamily, size: 11, align: .center), color: CrateStyle.tertiaryText.scaled(dim))
            case .track: drawTrack(canvas, row, cell, showCaps: showCaps, dim: dim, rowIndex: i)
            case .waveform: drawWaveform(canvas, row, cell, dim: dim)
            case .bpm: drawBPM(canvas, row, cell, dim: dim)
            case .key: drawKey(canvas, row, cell, dim: dim)
            case .time:
                canvas.text(row.timeText, in: Rect(cell.x + 4, cell.y, cell.width - 12, cell.height),
                            style: TextStyle(family: Graphics.numeralFamily, size: 11.5, align: .trailing), color: CrateStyle.secondaryText.scaled(dim))
            case .energy: drawEnergy(canvas, row, cell, dim: dim)
            case .source:
                canvas.text(row.sourceTag, in: Rect(cell.x + SongTableMetrics.inset, cell.y, cell.width - 12, cell.height),
                            style: Theme.text(10, weight: 600, spacing: 0.5), color: CrateStyle.tertiaryText.scaled(dim))
            }
        }
    }

    @MainActor
    private func drawTrack(_ canvas: Canvas, _ row: SongTableRow, _ cell: Rect, showCaps: Bool, dim: Double, rowIndex: Int) {
        let record = row.result.record
        let inset = SongTableMetrics.inset
        let art = Rect(cell.x + inset, cell.midY - SongTableMetrics.artworkSize / 2, SongTableMetrics.artworkSize, SongTableMetrics.artworkSize)
        if let image = artwork.image(for: record.artworkURL, graphics: canvas.graphics) {
            canvas.pushRoundedClip(art, radius: 4)
            canvas.draw(image, in: art, opacity: dim)
            canvas.popClip()
            canvas.strokeRoundedRect(art.inset(0.25), radius: 4, Color(1, 1, 1, 0.08 * dim), width: 0.5)
        } else {
            canvas.fillRoundedRect(art, radius: 4, Color(1, 1, 1, 0.06 * dim))
            // The note on a tile without artwork.
            let nc = Color(1, 1, 1, 0.30 * dim)
            canvas.fillEllipse(center: Point(art.midX - 2, art.midY + 4), rx: 3, ry: 2.3, nc.paint)
            canvas.line(from: Point(art.midX + 0.8, art.midY + 3.5), to: Point(art.midX + 0.8, art.midY - 6), nc, width: 1.3)
            canvas.line(from: Point(art.midX + 0.8, art.midY - 6), to: Point(art.midX + 4.5, art.midY - 4), nc, width: 1.3, roundCaps: true)
        }
        let reserve = showCaps ? SongTableMetrics.keycapsWidth + 14 : (row.loadedOn != nil ? 52 : 0)
        let textX = art.maxX + 10
        let width = max(0, cell.maxX - textX - 10 - reserve)
        canvas.text(record.title.isEmpty ? "Unknown Track" : record.title, in: Rect(textX, cell.y + 6, width, 17),
                    style: Theme.text(13, weight: 600), color: CrateStyle.primaryText.scaled(dim))
        if !record.artist.isEmpty {
            canvas.text(record.artist, in: Rect(textX, cell.y + 23, width, 14), style: Theme.text(11), color: CrateStyle.secondaryText.scaled(dim))
        }
        if showCaps {
            for item in keycapRects(row: rowIndex) { drawKeycap(canvas, item.kind, item.rect) }
        } else if let deck = row.loadedOn {
            canvas.tag("ON \(deck.rawValue)", maxX: cell.maxX - 10, midY: cell.midY, tint: CrateStyle.deckColor(deck), capsule: true, alpha: dim)
        }
    }

    /// A small hardware keycap (spec: 24 wide, wall 3): the face over a darker wall, the legend in the deck colour for A / B.
    private func drawKeycap(_ canvas: Canvas, _ kind: SongKeycapKind, _ r: Rect) {
        let wall = Rect(r.x, r.y + 2, r.width, r.height - 2)
        canvas.fillRoundedRect(wall, radius: 6, Color(hex: 0x111217))
        let face = Rect(r.x, r.y, r.width - 0.5, r.height - 4)
        let g = Gradient([(0, Color(hex: 0x4D4F59)), (1, Color(hex: 0x2A2C32))])
        canvas.fillRoundedRect(face, radius: 6, .linear(g, from: Point(face.x, face.y), to: Point(face.x, face.maxY)))
        canvas.strokeRoundedRect(face.inset(0.5), radius: 5.5, Color(1, 1, 1, 0.16), width: 0.75)
        let (legend, color): (String, Color) = {
            switch kind {
            case .loadA: return ("A", Theme.accentA)
            case .loadB: return ("B", Theme.accentB)
            case .queue: return ("+", Color(1, 1, 1, 0.85))
            }
        }()
        canvas.text(legend, in: face, style: Theme.text(11, weight: 700, align: .center), color: color)
    }

    @MainActor
    private func drawWaveform(_ canvas: Canvas, _ row: SongTableRow, _ cell: Rect, dim: Double) {
        let area = Rect(cell.x + SongTableMetrics.inset, cell.midY - SongTableMetrics.waveformHeight / 2,
                        max(0, cell.width - 2 * SongTableMetrics.inset), SongTableMetrics.waveformHeight)
        if let bitmap = miniWaveforms.image(for: row.result.record, style: waveformStyle) {
            canvas.draw(bitmap, in: area, opacity: dim)
        } else {
            canvas.fillRect(Rect(area.x, area.midY - 0.5, area.width, 1), Color(1, 1, 1, 0.13 * dim))
        }
    }

    private func drawBPM(_ canvas: Canvas, _ row: SongTableRow, _ cell: Rect, dim: Double) {
        let hasDelta = !row.bpmDeltaText.isEmpty
        let top = hasDelta ? 7.0 : (cell.height - 16) / 2
        canvas.text(row.bpmText, in: Rect(cell.x + 4, cell.y + top, cell.width - 12, 16),
                    style: TextStyle(family: Graphics.numeralFamily, size: 13, weight: 700, align: .trailing), color: CrateStyle.primaryText.scaled(dim))
        if hasDelta {
            canvas.text(row.bpmDeltaText, in: Rect(cell.x + 4, cell.y + 23, cell.width - 12, 14),
                        style: TextStyle(family: Graphics.numeralFamily, size: 10, weight: 600, align: .trailing),
                        color: CrateStyle.tempoText(row.tempoLight).scaled(dim))
        }
    }

    private func drawKey(_ canvas: Canvas, _ row: SongTableRow, _ cell: Rect, dim: Double) {
        canvas.keyLight(row.keyLight, center: Point(cell.x + SongTableMetrics.inset + 3.5, cell.midY), alpha: dim)
        canvas.text(row.keyText, in: Rect(cell.x + SongTableMetrics.inset + 14, cell.y, max(0, cell.width - 30), cell.height),
                    style: TextStyle(family: Graphics.numeralFamily, size: 12, weight: 700), color: CrateStyle.primaryText.scaled(dim))
    }

    private func drawEnergy(_ canvas: Canvas, _ row: SongTableRow, _ cell: Rect, dim: Double) {
        let w = 5.0, gap = 2.0, h = 11.0
        let y = cell.midY - h / 2
        for n in 0..<5 {
            let r = Rect(cell.x + SongTableMetrics.inset + Double(n) * (w + gap), y, w, h)
            let c: Color = n < row.energySegments ? Color(hex: 0xD0D3D9) : Color(hex: 0x3A3D45)
            canvas.fillRoundedRect(r, radius: 1, c.withAlpha(c.a * dim))
        }
    }

    // MARK: Pointer

    private func headerColumn(at p: Point) -> SongTableColumn? {
        guard p.y >= 0, p.y < SongTableMetrics.headerHeight else { return nil }
        return columns.first { p.x >= $0.x && p.x < $0.x + $0.width }?.column
    }

    public override func mouseMoved(_ e: MouseEvent) {
        let h = headerColumn(at: e.location)
        let r = row(at: e.location)
        if h != hoverHeader || r != hoverRow { hoverHeader = h; hoverRow = r; setNeedsDisplay() }
    }

    public override func mouseExited() {
        hoverHeader = nil
        hoverRow = nil
        setNeedsDisplay()
    }

    public override var cursor: Cursor {
        hoverHeader != nil && SongTableSortRule.key(for: hoverHeader!) != nil ? .hand : .arrow
    }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        guard maxOffset > 0 else { return false }
        scrollTo(scrollOffset - e.dy * SongTableMetrics.rowHeight * 3 * (e.modifiers.contains(.shift) ? 0.25 : 1))
        hoverRow = nil
        return true
    }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            let p = e.location
            if e.button == .right {
                if let i = row(at: p) {
                    if !selection.contains(i) { selection.select(i) }
                    setNeedsDisplay()
                    showMenu(at: p)
                }
                return
            }
            guard e.button == .left else { return }
            if let c = headerColumn(at: p) {
                let next = SongTableSortRule.tapped(c, current: model.crateEffectiveSort)
                if next != sort || next != model.crateEffectiveSort {
                    scrollOffset = 0
                    model.crateUserSorted(next)
                }
                return
            }
            if let t = thumbRect, p.x >= t.x - 4, p.y >= SongTableMetrics.headerHeight {
                draggingThumb = true
                thumbGrab = (p.y >= t.y && p.y <= t.maxY) ? p.y - t.y : t.height / 2
                if !(p.y >= t.y && p.y <= t.maxY) { dragThumb(to: p.y) }
                setNeedsDisplay()
                return
            }
            if let kind = keycap(at: p), let i = keycapRow {
                if !selection.contains(i) { selection.select(i) }
                keycapTapped(kind, row: i)
                return
            }
            guard let i = row(at: p) else { return }
            if e.modifiers.contains(.control) { selection.toggle(i) }
            else if e.modifiers.contains(.shift) { selection.extend(to: i) }
            else if !selection.contains(i) { selection.select(i) }        // inside a multi-selection it stays (to drag it)
            if e.clickCount >= 2 {
                loadOnIdleDeck(row: i)
                press = nil
            } else {
                press = (i, p, false)
            }
            setNeedsDisplay()
        }
    }

    public override func mouseDragged(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            if draggingThumb { dragThumb(to: e.location.y); return }
            guard var pressed = press else { return }
            if let session = CrateDragSession.current {
                session.update(to: convertToWindow(e.location))
                return
            }
            let d = hypot(e.location.x - pressed.location.x, e.location.y - pressed.location.y)
            guard d >= CrateDragSession.startDistance, let window else { return }
            pressed.started = true
            press = pressed
            let drags = selection.contains(pressed.row) ? selectedDrags() : [CrateTrackDrag(record: rows[pressed.row].result.record)]
            if !drags.isEmpty {
                CrateDragSession.begin(CrateDragPayload(tracks: drags), in: window, at: convertToWindow(e.location))
            }
        }
    }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            draggingThumb = false
            if let session = CrateDragSession.current {
                session.end(at: convertToWindow(e.location))
            } else if let pressed = press, !pressed.started, e.modifiers.isDisjoint(with: [.control, .shift]), e.clickCount == 1,
                      selection.sortedIndices.count > 1, selection.contains(pressed.row) {
                selection.select(pressed.row)         // a plain click inside a multi-selection narrows it on release
            }
            press = nil
            setNeedsDisplay()
        }
    }

    public override func mouseCancelled() {
        MainActor.assumeIsolated {
            CrateDragSession.current?.cancel()
            draggingThumb = false
            press = nil
        }
    }

    private func dragThumb(to y: Double) {
        guard let t = ListMath.thumb(offset: scrollOffset, count: rows.count, rowHeight: SongTableMetrics.rowHeight, viewport: bodyHeight,
                                     trackLength: bodyHeight) else { return }
        let free = bodyHeight - t.length
        guard free > 0 else { return }
        scrollTo((y - SongTableMetrics.headerHeight - thumbGrab) / free * maxOffset)
    }

    // MARK: Focus and keys

    public override func becomeFirstResponder() {
        MainActor.assumeIsolated { CrateTableKeyFocus.owner = self }
        setNeedsDisplay()
    }

    public override func resignFirstResponder() {
        MainActor.assumeIsolated { if CrateTableKeyFocus.owner === self { CrateTableKeyFocus.owner = nil } }
        setNeedsDisplay()
    }

    /// The keys the table decodes. VK codes: 1 / 2 are 0x31 / 0x32 (and the numpad's 0x61 / 0x62).
    static func tableKey(for e: KeyEvent) -> SongTableKeys.Key? {
        switch e.keyCode {
        case 0x31, 0x61: return .character("1")
        case 0x32, 0x62: return .character("2")
        case 0xDB: return .character("[")
        case 0xDD: return .character("]")
        case Key.return: return .returnKey
        case Key.space: return .space
        case Key.escape: return .escape
        default: return nil
        }
    }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        MainActor.assumeIsolated {
            let count = rows.count
            let shift = e.modifiers.contains(.shift)
            if e.modifiers.contains(.control), e.keyCode == 0x41 {        // Ctrl+A: select all
                selection.selectAll(count: count)
                setNeedsDisplay()
                return true
            }
            if let key = Self.tableKey(for: e),
               let action = SongTableKeys.action(for: key, shift: shift, hasCommandModifier: e.modifiers.contains(.control),
                                                 canPreview: model.canPreviewCrateTracks) {
                perform(action)
                return true
            }
            guard count > 0 else { return false }
            let page = max(1, Int(bodyHeight / SongTableMetrics.rowHeight) - 1)
            let current = selection.sortedIndices.last ?? -1
            var target = current
            switch e.keyCode {
            case Key.down: target = min(count - 1, current + 1)
            case Key.up: target = max(0, (selection.sortedIndices.first ?? 1) - 1)
            case Key.pageDown: target = min(count - 1, current + page)
            case Key.pageUp: target = max(0, current - page)
            case Key.home: target = 0
            case Key.end: target = count - 1
            default: return false
            }
            if shift { selection.extend(to: target) } else { selection.select(target) }
            scrollToReveal(target)
            hoverRow = nil
            setNeedsDisplay()
            return true
        }
    }

    /// `[` `]` Space and Shift+Space arrive from the console's shortcuts while the table has the keyboard (they are not the
    /// transport keys then: Space previews only once a cue output exists).
    @MainActor
    public func handleConsoleKey(_ key: CrateTableConsoleKey) {
        switch key {
        case .space: perform(SongTableKeys.action(forConsoleSpace: false, canPreview: model.canPreviewCrateTracks))
        case .shiftSpace, .nudgeLeft, .nudgeRight: perform(.inert)
        }
    }

    // MARK: Actions

    @MainActor
    func selectedDrags() -> [CrateTrackDrag] {
        selection.sortedIndices.compactMap { rows.indices.contains($0) ? CrateTrackDrag(record: rows[$0].result.record) : nil }
    }

    @MainActor
    private func load(_ drag: CrateTrackDrag, on deck: DeckID) {
        if previewingID != nil { stopPreview() }
        model.loadCrateTrack(drag, on: deck)
    }

    @MainActor
    private func loadOnIdleDeck(row i: Int) {
        guard rows.indices.contains(i) else { return }
        load(CrateTrackDrag(record: rows[i].result.record), on: model.crateDeckToLoad())
    }

    @MainActor
    private func keycapTapped(_ kind: SongKeycapKind, row i: Int) {
        guard rows.indices.contains(i) else { return }
        let drag = CrateTrackDrag(record: rows[i].result.record)
        switch kind {
        case .loadA: load(drag, on: .a)
        case .loadB: load(drag, on: .b)
        case .queue: model.queueCrateTrack(drag, at: nil)
        }
        setNeedsDisplay()
    }

    @MainActor
    func perform(_ action: SongTableKeyAction) {
        let drags = selectedDrags()
        switch action {
        case .inert: break
        case .collapse:
            if previewingID != nil { stopPreview() }
            else { model.performConsoleShortcut(.escape, context: ConsoleShortcutContext(blocksTransportInFull: false)) }
        case .load(let deck): if let first = drags.first { load(first, on: deck) }
        case .queue: for drag in drags { model.queueCrateTrack(drag, at: nil) }
        case .playNext: for drag in drags.reversed() { model.playCrateTrackNext(drag) }
        case .preview:
            guard model.canPreviewCrateTracks, let first = drags.first else { return }
            if previewingID == first.source.trackID { stopPreview() }
            else { model.previewCrateTrack(first); previewingID = first.source.trackID }
        }
    }

    @MainActor
    private func stopPreview() {
        model.stopCratePreview()
        previewingID = nil
    }

    // MARK: Context menu

    @MainActor
    func menuItems() -> [FlatMenuItem] {
        let drags = selectedDrags()
        guard !drags.isEmpty else { return [] }
        let model = self.model
        var items: [FlatMenuItem] = []
        for entry in SongTableMenuModel.entries(for: drags.map(\.source)) {
            if entry == .separator { items.append(.separator); continue }
            let title = SongTableMenuModel.title(for: entry, count: drags.count)
            switch entry {
            case .load(let deck): items.append(.item(title, hint: deck == .a ? "1" : "2") { [weak self] in self?.load(drags[0], on: deck) })
            case .queue: items.append(.item(title, hint: "Return") { for d in drags { model.queueCrateTrack(d, at: nil) } })
            case .playNext: items.append(.item(title, hint: "Shift+Return") { for d in drags.reversed() { model.playCrateTrackNext(d) } })
            case .addToCrate: items.append(.submenu(title, crateMenu(drags)))
            case .showInFinder:
                items.append(FlatMenuItem.item("Show in Explorer") { Self.showInExplorer(drags.compactMap { SongTableLinks.fileURL(for: $0.source) }) })
            case .openOnService:
                items.append(.item(title) { if let url = SongTableLinks.serviceURL(for: drags[0].source) { Self.open(url) } })
            case .analyzeAgain:
                items.append(.item(title) { [weak self] in
                    self?.miniWaveforms.invalidate(ids: drags.map { $0.source.trackID })
                    model.analyzeCrateTracksAgain(drags)
                })
            case .separator: break
            }
        }
        return items
    }

    @MainActor
    private func crateMenu(_ drags: [CrateTrackDrag]) -> [FlatMenuItem] {
        let model = self.model
        var items = model.trackLibrary.crates.crates.map { crate in
            FlatMenuItem.item(crate.name) { model.addToCrate(drags, crate: crate.id) }
        }
        if !items.isEmpty { items.append(.separator) }
        items.append(.item("New Crate…") { [weak self] in
            if let handler = self?.onNewCrateFromSongs { handler(drags) } else { model.createCrate(named: "New crate", adding: drags) }
        })
        return items
    }

    @MainActor
    private func showMenu(at local: Point) {
        guard let window else { return }
        let items = menuItems()
        guard !items.isEmpty else { return }
        FlatMenuHost.present(items, at: convertToWindow(local), in: window)
    }

    /// Opens Explorer with the files selected (`explorer.exe /select,<path>`; one window per file).
    static func showInExplorer(_ urls: [URL]) {
        for url in urls.prefix(8) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "C:\\Windows\\explorer.exe")
            p.arguments = ["/select,\(url.path.replacingOccurrences(of: "/", with: "\\"))"]
            try? p.run()
        }
    }

    /// Opens an https page in the default browser.
    static func open(_ url: URL) {
        guard url.scheme == "https" else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "C:\\Windows\\explorer.exe")
        p.arguments = [url.absoluteString]
        try? p.run()
    }

    // MARK: Testing

    var miniWaveformProvider: SongMiniWaveforms { miniWaveforms }
}

enum SongKeycapKind: Sendable { case loadA, loadB, queue }

extension Color {
    /// The colour with its alpha scaled (played rows).
    func scaled(_ factor: Double) -> Color { Color(r, g, b, a * factor) }
}

// The console keys the table takes over while it has the keyboard (`CrateTableKeyFocus`).
extension SongTableView: CrateTableKeyOwner {}
