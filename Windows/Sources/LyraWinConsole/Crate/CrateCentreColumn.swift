import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/CrateCentreColumn.swift. The middle column of the open crate: the song table for a list source (with its
// empty states), the crate's own header bar (name, "12 songs", Arrange, Queue All) and the arrange list for a crate being
// reordered, and, for a streaming source, the service's page (the streaming helper's WebView2 surface, which this
// folder does not own: the column shows a placeholder card where it goes).

public final class CrateCentreColumn: View {
    public let model: StudioViewModel
    public let table: SongTableView
    let arrangeList: CrateArrangeListView
    private let arrangeButton = CrateTextButton("Arrange", icon: .arrows)
    private let queueAllButton = CrateTextButton("Queue All")
    let addMusicButton = CrateTextButton("Add Music", icon: .plus)
    let clearFiltersButton = CrateTextButton("Clear Filters")
    /// "Sign in to YouTube Music": on the empty library, and on the YouTube Music page's card.
    let signInButton = CrateTextButton("Sign in to YouTube Music")
    /// The Sounds pane (the sound pads' library), shown in place of the song table for the Sounds source.
    public let soundsPane: SoundsPaneView

    private var source: CrateSource = .searchEverything
    var empty: CrateEmptyStateContent?
    private var header: (name: String, countText: String, canArrange: Bool, canQueueAll: Bool)?
    private var arranging = false
    /// The table's optional columns for this width (`CrateShellLayout.tableColumns`).
    private(set) var columnFlags = (waveform: true, energy: true)
    private var layoutModel = CrateShellLayout.make(requested: .browse, width: 1440, height: 900)
    private var windowWidth = 1440.0

    private static let headerHeight = 30.0

    public init(model: StudioViewModel) {
        self.model = model
        table = SongTableView(model: model)
        arrangeList = CrateArrangeListView(model: model)
        soundsPane = SoundsPaneView(model: model)
        super.init(frame: .zero)
        for v in [table, arrangeList, soundsPane, arrangeButton, queueAllButton, addMusicButton, clearFiltersButton, signInButton] as [View] { addSubview(v) }
        MainActor.assumeIsolated {
            arrangeButton.onTap = { [weak self] in
                guard let self, case .crate(let id) = self.source else { return }
                self.model.toggleArrangingCrate(id, selectingIt: false)
            }
            queueAllButton.onTap = { [weak self] in
                guard let self, case .crate(let id) = self.source else { return }
                self.model.queueAllSongs(ofCrate: id)
            }
            addMusicButton.onTap = { [weak self] in self?.showAddMenu() }
            clearFiltersButton.onTap = { [weak model] in model?.clearCrateFilters() }
            signInButton.onTap = { [weak model] in model?.signInToYouTubeMusic() }
        }
    }

    @MainActor
    func configure(layout: CrateShellLayout, windowWidth width: Double) {
        layoutModel = layout
        windowWidth = width
        columnFlags = CrateShellLayout.tableColumns(centreWidth: layout.centreWidth(windowWidth: width))
        table.showsWaveform = columnFlags.waveform
        table.showsEnergy = columnFlags.energy
        setNeedsLayout()
    }

    @MainActor
    func refresh() {
        let shell = model.crateShell
        let previousSource = source
        source = shell.source
        let results = shell.results
        table.update(rows: results.rows, sort: model.crateEffectiveSort, scrollToTop: previousSource != source)
        if case .crate(let id) = source {
            header = model.crateHeader(for: id)
            arranging = shell.arrangingCrate == id
            arrangeList.crateID = id
            arrangeList.refresh()
        } else {
            header = nil
            arranging = false
        }
        if source == .sounds { soundsPane.refresh() }
        empty = results.hasRefreshed && results.rows.isEmpty && source.showsSongTable ? model.crateEmptyState() : nil
        arrangeButton.title = arranging ? "Done" : "Arrange"
        arrangeButton.isOn = arranging
        arrangeButton.isEnabled = header?.canArrange ?? false
        queueAllButton.isEnabled = header?.canQueueAll ?? false
        setNeedsLayout()
        setNeedsDisplay()
    }

    private var bodyRect: Rect {
        let top = header == nil ? 0.0 : Self.headerHeight + 8
        return Rect(14, top, max(0, bounds.width - 28), max(0, bounds.height - top))
    }

    public override func layoutSubviews() {
        let g = Application.shared.graphics
        let showsStreaming = !source.showsSongTable
        let body = bodyRect
        table.isHidden = showsStreaming || arranging
        arrangeList.isHidden = !arranging
        soundsPane.isHidden = source != .sounds
        soundsPane.frame = body
        table.frame = body
        arrangeList.frame = body
        arrangeButton.isHidden = header == nil
        queueAllButton.isHidden = header == nil
        if header != nil {
            let qw = queueAllButton.fittingWidth(g), aw = arrangeButton.fittingWidth(g) + 6
            queueAllButton.frame = Rect(bounds.width - 14 - qw, 2, qw, 26)
            arrangeButton.frame = Rect(queueAllButton.frame.x - 8 - aw, 2, aw, 26)
        }
        // Empty-state buttons sit under the text (the text block is centred in the table's room).
        let showsEmpty = empty != nil && !showsStreaming
        addMusicButton.isHidden = !(showsEmpty && (empty?.offersAdd ?? false))
        clearFiltersButton.isHidden = !(showsEmpty && (empty?.offersClearFilters ?? false))
        let youTubePage = source.streamingService == .youtubeMusic
        let offersSignIn = showsEmpty && (empty?.offersSignIn ?? false)
        signInButton.isHidden = !(offersSignIn || (youTubePage && !model.isYouTubeSignedIn))
        if showsEmpty {
            let box = emptyBlock(g)
            let bw = addMusicButton.fittingWidth(g), sw = signInButton.fittingWidth(g)
            // "Add Music" and "Sign in" side by side, centred as a pair.
            let both = !addMusicButton.isHidden && offersSignIn
            let total = both ? bw + 10 + sw : (addMusicButton.isHidden ? sw : bw)
            let x0 = body.midX - total / 2
            addMusicButton.frame = Rect(x0, box.buttonY, bw, 26)
            signInButton.frame = Rect(both ? x0 + bw + 10 : x0, box.buttonY, sw, 26)
            let cw = clearFiltersButton.fittingWidth(g)
            clearFiltersButton.frame = Rect(body.midX - cw / 2, box.buttonY, cw, 26)
        } else if youTubePage {
            let card = Rect(body.x, body.y + 6, body.width, min(body.height - 12, 150))
            let sw = signInButton.fittingWidth(g)
            signInButton.frame = Rect(card.x + 20, card.maxY - 20 - 26, sw, 26)
        }
    }

    /// Where the empty state's text and button go (centred below the header row).
    private func emptyBlock(_ g: Graphics) -> (top: Double, buttonY: Double, lines: [String]) {
        let body = bodyRect
        let width = min(320, body.width - 20)
        let lines = CrateText.wrap(empty?.detail ?? "", style: Theme.text(11.5), width: width, graphics: g, maxLines: 4)
        let blockHeight = 30.0 + 22 + Double(lines.count) * 15 + 10 + 26
        let top = max(body.y + SongTableMetrics.headerHeight + 16, body.y + (body.height - blockHeight) / 2 - 10)
        return (top, top + 30 + 22 + Double(lines.count) * 15 + 10, lines)
    }

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawColumn(canvas) }
    }

    @MainActor
    private func drawColumn(_ canvas: Canvas) {
        let g = canvas.graphics
        let body = bodyRect
        if let header {
            canvas.text(header.name, in: Rect(14, 0, max(0, arrangeButton.frame.x - 24 - 90), Self.headerHeight), style: Theme.text(15, weight: 600),
                        color: CrateStyle.primaryText)
            let nameW = min(g.measure(header.name, Theme.text(15, weight: 600)).width.rounded(.up), max(0, arrangeButton.frame.x - 24 - 90))
            canvas.text(header.countText, in: Rect(14 + nameW + 10, 0, 90, Self.headerHeight), style: Theme.text(11.5), color: CrateStyle.tertiaryText)
        }
        if let service = source.streamingService {
            drawStreamingPlaceholder(canvas, service: service, in: body)
        } else if let empty, !arranging {
            let box = emptyBlock(g)
            EmptyGlyph.draw(canvas, symbol: empty.symbol, center: Point(body.midX, box.top + 11), color: CrateStyle.tertiaryText)
            canvas.text(empty.title, in: Rect(body.x, box.top + 30, body.width, 20), style: Theme.text(13.5, weight: 600, align: .center), color: CrateStyle.secondaryText)
            for (n, line) in box.lines.enumerated() {
                canvas.text(line, in: Rect(body.x, box.top + 52 + Double(n) * 15, body.width, 15), style: Theme.text(11.5, align: .center), color: CrateStyle.tertiaryText)
            }
        }
    }

    private func drawStreamingPlaceholder(_ canvas: Canvas, service: StreamingService, in r: Rect) {
        let card = Rect(r.x, r.y + 6, r.width, min(r.height - 12, 150))
        canvas.fillRoundedRect(card, radius: 12, CrateStyle.cardFill)
        canvas.strokeRoundedRect(card.inset(0.5), radius: 11.5, CrateStyle.cardStroke, width: 0.75)
        canvas.text(service.displayName, in: Rect(card.x + 20, card.y + 18, card.width - 40, 22), style: Theme.text(15, weight: 600), color: CrateStyle.primaryText)
        let text: String
        if service == .youtubeMusic {
            text = model.isYouTubeSignedIn
                ? "You are signed in. Lyra uses the login on both decks. Search YouTube Music from the box above and load a result onto a deck."
                : "Search YouTube Music from the box above and load a result onto a deck. Sign in to use your account (no ads with Premium); Lyra asks once and uses the login on both decks."
        } else {
            text = "Paste or drop a \(service.displayName) link on a deck to load it. On Windows \(service.displayName) plays outside Lyra's mixer."
        }
        let lines = CrateText.wrap(text, style: Theme.text(12), width: card.width - 40, graphics: canvas.graphics, maxLines: 4)
        for (n, line) in lines.enumerated() {
            canvas.text(line, in: Rect(card.x + 20, card.y + 48 + Double(n) * 17, card.width - 40, 17), style: Theme.text(12), color: CrateStyle.secondaryText)
        }
    }

    // MARK: Menus

    @MainActor
    private func showAddMenu() {
        guard let window else { return }
        let items: [FlatMenuItem] = [
            .item("Add Files…") { [weak self] in self?.addFiles(folders: false) },
            .item("Add Folder…") { [weak self] in self?.addFiles(folders: true) },
        ]
        FlatMenuHost.present(items, at: addMusicButton.convertToWindow(Point(0, addMusicButton.bounds.height + 4)), in: window)
    }

    @MainActor
    func addFiles(folders: Bool) {
        let picked = FileDialog.open(from: window, folders: folders, multiple: true, title: folders ? "Add a folder of music" : "Add music files")
        guard !picked.isEmpty else { return }
        model.addDroppedFiles(picked.map { URL(fileURLWithPath: $0) })
    }
}

/// The little pictures on the empty states (the Mac uses SF Symbols): flat strokes.
enum EmptyGlyph {
    static func draw(_ c: Canvas, symbol: String, center m: Point, color: Color) {
        switch symbol {
        case "magnifyingglass":
            CrateIcon.search.draw(c, in: Rect(m.x - 11, m.y - 11, 22, 22), color: color, width: 1.6)
        case "wand.and.stars":
            CrateIcon.wand.draw(c, in: Rect(m.x - 11, m.y - 11, 22, 22), color: color, width: 1.6)
        case "clock.arrow.circlepath":
            c.strokeCircle(center: m, radius: 9, color, width: 1.5)
            c.line(from: m, to: Point(m.x, m.y - 6), color, width: 1.5, roundCaps: true)
            c.line(from: m, to: Point(m.x + 4.5, m.y + 2), color, width: 1.5, roundCaps: true)
        case "list.number":
            for dy in [-6.0, 0, 6] {
                c.line(from: Point(m.x - 9, m.y + dy), to: Point(m.x - 5, m.y + dy), color, width: 1.5, roundCaps: true)
                c.line(from: Point(m.x - 1, m.y + dy), to: Point(m.x + 10, m.y + dy), color, width: 1.5, roundCaps: true)
            }
        case "tray":
            c.strokeRoundedRect(Rect(m.x - 10, m.y - 3, 20, 12), radius: 3, color, width: 1.5)
            c.line(from: Point(m.x - 10, m.y + 1), to: Point(m.x - 4, m.y + 1), color, width: 1.5)
            c.line(from: Point(m.x + 4, m.y + 1), to: Point(m.x + 10, m.y + 1), color, width: 1.5)
        default:   // music.note / music.note.list
            c.fillEllipse(center: Point(m.x - 4, m.y + 6), rx: 5, ry: 3.6, color.paint)
            c.line(from: Point(m.x + 0.5, m.y + 5.5), to: Point(m.x + 0.5, m.y - 9), color, width: 1.8)
            c.line(from: Point(m.x + 0.5, m.y - 9), to: Point(m.x + 7, m.y - 6), color, width: 1.8, roundCaps: true)
        }
    }
}

/// The arrange list: the songs of one crate in order. Drag a row to move it; the minus takes the song out of the crate.
public final class CrateArrangeListView: View {
    public let model: StudioViewModel
    var crateID: UUID?
    private var tracks: [CrateTrackRef] = []
    private(set) var scrollOffset = 0.0
    private var hoverRow: Int?
    private var press: (row: Int, location: Point, moving: Bool)?
    private(set) var insertion: Int?
    private static let rowHeight = 38.0
    private static let stride = 40.0

    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @MainActor
    func refresh() {
        guard let crateID else { return }
        tracks = model.trackLibrary.crates.crate(withID: crateID)?.tracks ?? []
        scrollOffset = clamp(scrollOffset, 0, maxOffset)
        setNeedsDisplay()
    }

    var maxOffset: Double { ListMath.maxOffset(count: tracks.count, rowHeight: Self.stride, viewport: bounds.height) }

    private func rowRect(_ i: Int) -> Rect { Rect(0, Double(i) * Self.stride - scrollOffset, bounds.width, Self.rowHeight) }
    private func minusRect(_ r: Rect) -> Rect { Rect(r.maxX - 32, r.midY - 12, 26, 24) }
    private func position(forY y: Double) -> Int { min(max(Int(((y + scrollOffset) / Self.stride).rounded()), 0), tracks.count) }

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated {
            let range = ListMath.visibleRange(offset: scrollOffset, viewport: bounds.height, rowHeight: Self.stride, count: tracks.count)
            for i in range {
                let ref = tracks[i]
                let r = rowRect(i)
                canvas.fillRoundedRect(r, radius: 7, hoverRow == i ? CrateStyle.rowSelected : CrateStyle.cardFill)
                CrateIcon.sidebar.draw(canvas, in: Rect(r.x + 8, r.midY - 6, 12, 12), color: CrateStyle.tertiaryText, width: 1.1)
                canvas.text("\(i + 1)", in: Rect(r.x + 24, r.y, 24, r.height), style: TextStyle(family: Graphics.numeralFamily, size: 10.5, align: .trailing), color: CrateStyle.tertiaryText)
                let art = Rect(r.x + 54, r.midY - 14, 28, 28)
                canvas.fillRoundedRect(art, radius: 5, Color(1, 1, 1, 0.06))
                let textX = art.maxX + 10
                let w = max(0, r.maxX - textX - 40)
                canvas.text(ref.title.isEmpty ? "Unknown Track" : ref.title, in: Rect(textX, r.y + 5, w, 16), style: Theme.text(12.5, weight: 600), color: CrateStyle.primaryText)
                canvas.text(ref.artist, in: Rect(textX, r.y + 21, w, 14), style: Theme.text(11), color: CrateStyle.secondaryText)
                let m = minusRect(r)
                canvas.fillRoundedRect(m, radius: 6, Color(1, 1, 1, 0.04))
                CrateIcon.minus.draw(canvas, in: m.inset(7), color: CrateStyle.secondaryText)
            }
            if let n = insertion {
                canvas.fillRoundedRect(Rect(2, Double(n) * Self.stride - scrollOffset - 2, bounds.width - 4, 2), radius: 1, Color(1, 1, 1, 0.7))
            }
        }
    }

    public override func mouseMoved(_ e: MouseEvent) {
        let i = Int(((e.location.y + scrollOffset) / Self.stride).rounded(.down))
        let h = i >= 0 && i < tracks.count ? i : nil
        if h != hoverRow { hoverRow = h; setNeedsDisplay() }
    }

    public override func mouseExited() { hoverRow = nil; setNeedsDisplay() }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        guard maxOffset > 0 else { return false }
        scrollOffset = clamp(scrollOffset - e.dy * Self.stride * 2, 0, maxOffset)
        setNeedsDisplay()
        return true
    }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            let i = Int(((e.location.y + scrollOffset) / Self.stride).rounded(.down))
            guard e.button == .left, i >= 0, i < tracks.count, let crateID else { return }
            if minusRect(rowRect(i)).contains(e.location) {
                model.trackLibrary.crates.remove([tracks[i].id], from: crateID)
                return
            }
            press = (i, e.location, false)
        }
    }

    public override func mouseDragged(_ e: MouseEvent) {
        guard var p = press else { return }
        if !p.moving {
            guard hypot(e.location.x - p.location.x, e.location.y - p.location.y) >= CrateDragSession.startDistance else { return }
            p.moving = true
            press = p
        }
        insertion = position(forY: e.location.y)
        setNeedsDisplay()
    }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            defer { press = nil; insertion = nil; setNeedsDisplay() }
            guard let p = press, p.moving, let crateID else { return }
            model.trackLibrary.crates.move(in: crateID, fromOffsets: IndexSet(integer: p.row), toOffset: position(forY: e.location.y))
        }
    }

    public override func mouseCancelled() { press = nil; insertion = nil }
}
