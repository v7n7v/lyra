import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/CrateSearchHeader.swift (`CrateSearchField`, `CrateSearchHeader`). The ONE search field: library, history,
// your crates and YouTube Music in one box ("Search everything", hint Ctrl+K). The field is the toolkit's `TextField` (a native
// EDIT while it has the keyboard); everything after the keystroke is the model's: the list refreshes 70 ms after the last key
// (`CrateResultsModel`), YouTube Music is asked 450 ms after it (12 results at most), with "· searching YouTube Music…" in the
// result line meanwhile. Esc (in this order): the search text while the field has the keyboard, then the crate collapses.

/// The search box: a magnifier, the text, and "Ctrl+K" (or a clear key once there is text).
public final class CrateSearchField: View {
    public let model: StudioViewModel
    public let field = TextField(frame: Rect(0, 0, 260, 32), placeholder: "Search everything")
    /// The active field of the open crate reports its focus (`CrateSearchFocus`); the collapsed strip's does not, and
    /// opens the crate when it gets the keyboard.
    public let isActive: Bool
    private var wasFocused = false
    private var hoverClear = false
    private var syncing = false

    public init(model: StudioViewModel, isActive: Bool) {
        self.model = model
        self.isActive = isActive
        super.init(frame: Rect(0, 0, 260, 32))
        field.textInsets = Insets(top: 0, left: 30, bottom: 0, right: 58)
        addSubview(field)
        MainActor.assumeIsolated {
            field.onChange = { [weak self] text in self?.textChanged(text) }
            field.onCommit = { _ in }
            field.onCancel = { [weak self] in self?.escape() }
        }
    }

    public override func layoutSubviews() { field.frame = bounds }

    // The "x" that clears the search.
    private var clearRect: Rect { Rect(bounds.width - 26, bounds.midY - 9, 18, 18) }

    @MainActor
    private func textChanged(_ text: String) {
        guard !syncing else { return }
        let shell = model.crateShell
        guard shell.searchText != text else { return }
        shell.searchText = text
        if isActive { CrateSearchFocus.isFocused = true }
        // One field searches everything: typing while a streaming site or the Sounds pane is open searches the songs instead.
        if !text.isEmpty, shell.source.streamingService != nil || shell.source == .sounds { model.selectCrateSource(.searchEverything) }
        setNeedsDisplay()
    }

    /// The model's text changed (Esc cleared it, a menu command): the field follows.
    @MainActor
    func syncFromModel() {
        let text = model.crateShell.searchText
        if field.text != text {
            syncing = true
            field.text = text
            syncing = false
            setNeedsDisplay()
        }
    }

    /// Esc in the field: the console's order (clear the search while it has text, else collapse the crate).
    @MainActor
    private func escape() {
        if isActive { CrateSearchFocus.isFocused = true }
        let hadText = !model.crateShell.searchText.isEmpty
        model.performConsoleShortcut(.escape, context: ConsoleShortcutContext(blocksTransportInFull: false, isTypingInTextInput: true))
        if isActive { CrateSearchFocus.isFocused = false }
        if hadText && isActive {
            // Clearing keeps the caret in the box (the Mac's field keeps focus); the toolkit resigns after a cancel.
            let field = self.field
            DispatchQueue.main.async { MainActor.assumeIsolated { field.makeFirstResponder() } }
        }
    }

    /// Per frame: reports focus changes (the toolkit's field has no focus callback).
    @MainActor
    func pollFocus() {
        let focused = field.isFirstResponder
        guard focused != wasFocused else { return }
        wasFocused = focused
        if isActive { CrateSearchFocus.isFocused = focused }
        if focused, !isActive { model.openCrateSearch() }          // the strip's field opens the crate with the caret in the box
        setNeedsDisplay()
    }

    public override func prepare(graphics: Graphics, scale: Double) {
        MainActor.assumeIsolated { pollFocus() }
    }

    /// Takes the keyboard (Ctrl+K / Ctrl+F asked for the caret in the field).
    @MainActor
    func takeFocus() {
        field.makeFirstResponder()
        pollFocus()
    }

    public override func drawOverlay(_ canvas: Canvas) {
        CrateIcon.search.draw(canvas, in: Rect(10, bounds.midY - 7, 14, 14), color: CrateStyle.secondaryText, width: 1.3)
        let hasText = !field.text.isEmpty
        if !hasText {
            canvas.text("Ctrl+K", in: Rect(bounds.width - 54, 0, 46, bounds.height),
                        style: TextStyle(family: Graphics.numeralFamily, size: 10.5, weight: 600, align: .trailing), color: CrateStyle.tertiaryText)
        } else {
            let r = clearRect
            canvas.fillCircle(center: r.center, radius: 7, hoverClear ? Color(1, 1, 1, 0.35) : Color(1, 1, 1, 0.22))
            CrateIcon.close.draw(canvas, in: r.inset(5), color: Color(hex: 0x15171C), width: 1.3)
        }
    }

    public override func hitTest(_ point: Point) -> View? {
        guard !isHidden, bounds.contains(point) else { return nil }
        if clearRect.contains(point), !field.text.isEmpty { return self }
        return field.hitTest(Point(point.x - field.frame.x, point.y - field.frame.y)) ?? self
    }

    public override func mouseMoved(_ e: MouseEvent) {
        let h = clearRect.contains(e.location)
        if h != hoverClear { hoverClear = h; setNeedsDisplay() }
    }

    public override func mouseExited() { hoverClear = false; setNeedsDisplay() }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            if clearRect.contains(e.location), !field.text.isEmpty {
                model.crateShell.searchText = ""
                syncFromModel()
            }
        }
    }
}

/// The row above the three columns: the search box, the filter chips, "+ Filter", the result line, the results menu and the
/// height keys.
public final class CrateSearchHeader: View {
    public let model: StudioViewModel
    public let search: CrateSearchField
    private let menuButton = CrateIconButton(.ellipsis)
    private let fullButton = CrateIconButton(.expand)
    private let collapseButton = CrateIconButton(.chevronDown)
    private(set) var chips: [CrateFilterChip] = []
    private var resultLine = ""
    private var showsResults = true
    private(set) var isForcedFull = false
    private var isFull = false
    var chipRects: [(chip: CrateFilterChip, rect: Rect)] = []
    private var filterRect = Rect.zero
    private var hoverChip: String?
    private var hoverFilter = false

    public init(model: StudioViewModel) {
        self.model = model
        search = CrateSearchField(model: model, isActive: true)
        super.init(frame: .zero)
        addSubview(search)
        for v in [menuButton, fullButton, collapseButton] as [View] { addSubview(v) }
        MainActor.assumeIsolated {
            menuButton.onTap = { [weak self] in self?.showResultsMenu() }
            fullButton.onTap = { [weak self] in
                guard let self else { return }
                self.model.toggleCrateFull(isForcedFull: self.isForcedFull)
            }
            collapseButton.onTap = { [weak model] in model?.collapseCrate() }
        }
    }

    @MainActor
    func configure(layout: CrateShellLayout) {
        isFull = layout.state == .full
        isForcedFull = layout.isForcedFull
        fullButton.icon = isFull ? .collapse : .expand
        fullButton.isOn = isFull
        fullButton.isEnabled = !layout.isForcedFull
        fullButton.help = layout.isForcedFull
            ? "The window is short, so the crate uses Full: the waveforms shrink to overviews"
            : (isFull ? "Back to Browse: the waveforms stay on top" : "Full crate: the waveforms shrink to overviews")
        setNeedsLayout()
    }

    @MainActor
    func refresh() {
        let shell = model.crateShell
        // The Sounds pane has its own search and no song filters.
        showsFilters = shell.source != .sounds
        chips = showsFilters ? CrateFilterRules.chips(for: shell.filters) : []
        resultLine = shell.results.resultLine
        showsResults = shell.source.showsSongTable
        menuButton.isHidden = !showsResults
        menuButton.isEnabled = !shell.results.rows.isEmpty
        search.syncFromModel()
        if shell.searchFocusRequested {
            shell.searchFocusRequested = false
            search.takeFocus()
        }
        setNeedsLayout()
        setNeedsDisplay()
    }

    public override func layoutSubviews() {
        let h = bounds.height
        collapseButton.frame = Rect(bounds.width - 26, (h - 24) / 2, 26, 24)
        fullButton.frame = Rect(bounds.width - 56, (h - 24) / 2, 26, 24)
        var right = bounds.width - 62
        if showsResults {
            menuButton.frame = Rect(right - 26, (h - 24) / 2, 26, 24)
            right -= 34
        }
        let searchWidth = min(460, max(220, bounds.width * 0.38))
        search.frame = Rect(0, (h - 32) / 2, searchWidth, 32)
        // Chips follow the search box.
        var x = search.frame.maxX + 8
        chipRects = []
        let g = Application.shared.graphics
        for chip in chips {
            let w = g.measure(chip.label, Theme.text(12, weight: 500)).width.rounded(.up) + 22 + 14 + (chip.kind == .fitsDeck ? 12 : 0)
            chipRects.append((chip, Rect(x, (h - 28) / 2, w, 28)))
            x += w + 8
        }
        let fw = g.measure("Filter", Theme.text(12, weight: 500)).width.rounded(.up) + 38
        filterRect = showsFilters ? Rect(x, (h - 28) / 2, fw, 28) : Rect(x, 0, 0, 0)
        resultRight = right
        resultLeft = filterRect.maxX + 10
    }

    private(set) var showsFilters = true
    private var resultRight = 0.0
    private var resultLeft = 0.0

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated {
            for (chip, r) in chipRects {
                canvas.fillRoundedRect(r, radius: 14, hoverChip == chip.id ? Color(1, 1, 1, 0.10) : CrateStyle.fieldFill)
                canvas.strokeRoundedRect(r.inset(0.5), radius: 13.5, Color(1, 1, 1, 0.10), width: 0.75)
                var x = r.x + 11
                if chip.kind == .fitsDeck { canvas.fitLight(.fits, center: Point(x + 3, r.midY), radius: 3); x += 12 }
                canvas.text(chip.label, in: Rect(x, r.y, r.maxX - x - 22, r.height), style: Theme.text(12, weight: 500), color: CrateStyle.primaryText)
                CrateIcon.close.draw(canvas, in: Rect(r.maxX - 20, r.midY - 5, 10, 10), color: CrateStyle.tertiaryText, width: 1.2)
            }
            // "+ Filter": a dashed outline.
            let f = filterRect
            if showsFilters {
                if hoverFilter { canvas.fillRoundedRect(f, radius: 14, Color(1, 1, 1, 0.05)) }
                dashedPill(canvas, f.inset(0.5), color: Color(1, 1, 1, 0.14))
                CrateIcon.plus.draw(canvas, in: Rect(f.x + 11, f.midY - 5, 10, 10), color: CrateStyle.secondaryText, width: 1.3)
                canvas.text("Filter", in: Rect(f.x + 26, f.y, f.width - 30, f.height), style: Theme.text(12, weight: 500), color: CrateStyle.secondaryText)
            }
            if showsResults, resultRight > resultLeft {
                canvas.text(resultLine, in: Rect(resultLeft, 0, resultRight - resultLeft - 38, bounds.height),
                            style: Theme.text(11.5, weight: 500, align: .trailing), color: CrateStyle.secondaryText)
            }
        }
    }

    private func dashedPill(_ canvas: Canvas, _ r: Rect, color: Color) {
        let rad = r.height / 2, dash = 3.0, gap = 3.0
        func run(from a: Point, to b: Point) {
            let len = hypot(b.x - a.x, b.y - a.y)
            var t = 0.0
            while t < len {
                let e = min(len, t + dash)
                canvas.line(from: Point(a.x + (b.x - a.x) * t / len, a.y + (b.y - a.y) * t / len),
                            to: Point(a.x + (b.x - a.x) * e / len, a.y + (b.y - a.y) * e / len), color, width: 0.75)
                t += dash + gap
            }
        }
        run(from: Point(r.x + rad, r.y), to: Point(r.maxX - rad, r.y))
        run(from: Point(r.x + rad, r.maxY), to: Point(r.maxX - rad, r.maxY))
        canvas.stroke(Path().move(Point(r.x + rad, r.y)).arc(to: Point(r.x + rad, r.maxY), rx: rad, ry: rad, clockwise: false), color.withAlpha(color.a * 0.8), width: 0.75)
        canvas.stroke(Path().move(Point(r.maxX - rad, r.y)).arc(to: Point(r.maxX - rad, r.maxY), rx: rad, ry: rad, clockwise: true), color.withAlpha(color.a * 0.8), width: 0.75)
    }

    // MARK: Pointer

    public override func mouseMoved(_ e: MouseEvent) {
        let c = chipRects.first { $0.rect.contains(e.location) }?.chip.id
        let f = filterRect.contains(e.location)
        if c != hoverChip || f != hoverFilter { hoverChip = c; hoverFilter = f; setNeedsDisplay() }
    }

    public override func mouseExited() { hoverChip = nil; hoverFilter = false; setNeedsDisplay() }
    public override var cursor: Cursor { hoverChip != nil || hoverFilter ? .hand : .arrow }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            guard e.button == .left else { return }
            if let hit = chipRects.first(where: { $0.rect.contains(e.location) }) {
                let shell = model.crateShell
                shell.filters = CrateFilterRules.removing(hit.chip.kind, from: shell.filters)
            } else if filterRect.contains(e.location) {
                showFilterMenu()
            }
        }
    }

    // MARK: Menus

    /// The "+ Filter" menu (Mac: the Menu in `filterMenu`).
    @MainActor
    func filterMenuItems() -> [FlatMenuItem] {
        let shell = model.crateShell
        let results = shell.results
        let target = CrateFilterRules.fitsTarget(onAir: model.onAirDeckForKeys,
                                                 loaded: Set(DeckID.allCases.filter { model.deckState($0).track != nil }))
        var items: [FlatMenuItem] = []
        items.append(.item(CrateFilterRules.fitsLabel(target), checked: shell.filters.fitsDeck != nil) {
            shell.filters.fitsDeck = shell.filters.fitsDeck != nil ? nil : target
        })
        if let window = CrateFilterRules.bpmWindow(around: results.referenceBPM) {
            items.append(.item("Tempo within 4 % (\(CrateFilterRules.bpmLabel(window)))", checked: shell.filters.bpmRange != nil) {
                shell.filters.bpmRange = shell.filters.bpmRange != nil ? nil : window
            })
        }
        if results.genres.isEmpty {
            items.append(.submenu("Genre", [.header("No genres yet")]))
        } else {
            items.append(.submenu("Genre", results.genres.map { genre in
                .item(genre, checked: shell.filters.genre?.caseInsensitiveCompare(genre) == .orderedSame) {
                    let on = shell.filters.genre?.caseInsensitiveCompare(genre) == .orderedSame
                    shell.filters.genre = on ? nil : genre
                }
            }))
        }
        items.append(.submenu("Energy", CrateEnergyBand.allCases.map { band in
            .item(band.label, checked: shell.filters.energyRange.flatMap(CrateEnergyBand.band(for:)) == band) {
                let on = shell.filters.energyRange.flatMap(CrateEnergyBand.band(for:)) == band
                shell.filters.energyRange = on ? nil : band.range
            }
        }))
        items.append(.submenu("Source", TrackOrigin.allCases.map { origin in
            .item(CrateFilterRules.sourceName(origin), checked: shell.filters.origins.contains(origin)) {
                if shell.filters.origins.contains(origin) { shell.filters.origins.remove(origin) } else { shell.filters.origins.insert(origin) }
            }
        }))
        items.append(.separator)
        items.append(.item("Clear Filters", enabled: !shell.filters.isEmpty) { shell.filters = TrackFilters() })
        return items
    }

    @MainActor
    private func showFilterMenu() {
        guard let window else { return }
        FlatMenuHost.present(filterMenuItems(), at: convertToWindow(Point(filterRect.x, filterRect.maxY + 4)), in: window)
    }

    /// The "…" menu: Queue All N Shown, Add All Shown to Crate ▸.
    @MainActor
    func resultsMenuItems() -> [FlatMenuItem] {
        let model = self.model
        let rows = model.crateShell.results.rows
        let crates = model.trackLibrary.crates.crates
        var addItems: [FlatMenuItem] = crates.map { crate in .item(crate.name) { model.addAllShownCrateRows(toCrate: crate.id) } }
        if !crates.isEmpty { addItems.append(.separator) }
        addItems.append(.item("New Crate…") { model.addAllShownCrateRowsToNewCrate() })
        return [
            .item("Queue All \(rows.count) Shown", enabled: !rows.isEmpty) { model.queueAllShownCrateRows() },
            .submenu("Add All Shown to Crate", enabled: !rows.isEmpty, addItems),
        ]
    }

    @MainActor
    private func showResultsMenu() {
        guard let window else { return }
        FlatMenuHost.present(resultsMenuItems(), at: menuButton.convertToWindow(Point(-120, menuButton.bounds.height + 4)), in: window)
    }
}
