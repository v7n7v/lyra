import AppKit
import SwiftUI
import LyraCore
import LyraDSP

// Overhaul ownership: U6 (wave 2). The song table's controller: data source and delegate of the `NSTableView`,
// selection, hover keycaps, double-click, keys, right-click menu and drags (crate plan §4). It owns no model: rows
// arrive from the caller (`SongTableView(rows:)`), actions go through the crate-core VM API (`loadCrateTrack`,
// `queueCrateTrack`, `playCrateTrackNext`, `addToCrate`, `analyzeCrateTracksAgain`).
//
// Performance: row and cell views are reused; every string is pre-formatted in `SongTableRow`; the mini waveforms
// and artwork are finished images made off the main thread; the only view that holds SwiftUI is the one keycap host
// that follows the hovered / selected row. Nothing is redrawn per frame.

/// The mini waveform and artwork caches, shared by every table so switching sources does not lose them.
@MainActor
final class SongTableServices {
    static let shared = SongTableServices()

    let miniWaveforms = SongMiniWaveforms()
    let artwork = SongArtwork()
    private var listeners: [ObjectIdentifier: WeakListener] = [:]

    private struct WeakListener { weak var controller: SongTableController? }

    private init() {
        miniWaveforms.onReady = { [weak self] id in self?.forEach { $0.waveformReady(id) } }
        artwork.onReady = { [weak self] url in self?.forEach { $0.artworkReady(url) } }
    }

    func add(_ controller: SongTableController) { listeners[ObjectIdentifier(controller)] = WeakListener(controller: controller) }
    func remove(_ controller: SongTableController) { listeners[ObjectIdentifier(controller)] = nil }

    private func forEach(_ body: (SongTableController) -> Void) {
        for (key, listener) in listeners {
            if let controller = listener.controller { body(controller) } else { listeners[key] = nil }
        }
    }
}

/// A menu item's payload.
private final class SongMenuPayload: NSObject {
    let entry: SongTableMenuEntry?
    let crate: UUID?
    init(entry: SongTableMenuEntry? = nil, crate: UUID? = nil) {
        self.entry = entry
        self.crate = crate
    }
}

@MainActor
final class SongTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    // MARK: Views

    let table = SongNSTableView()
    let scrollView = NSScrollView()
    private let keycapHost: SongKeycapHost

    // MARK: State

    private(set) weak var viewModel: StudioViewModel?
    private(set) var rows: [SongTableRow] = []
    private var indexByID: [String: Int] = [:]
    private var sort = TrackSort()
    private var columns = OneConsoleLayout.SongColumns()
    private var showsPlayedTime = false
    private var theme: StudioColorTheme = .prismNeon
    private var waveformStyle: WaveformStyle = .rgb
    private var hoverRow: Int?
    private var keycapRow: Int?
    private var menuDrags: [CrateTrackDrag] = []
    private var previewingID: String?
    private var rowsBufferAddress: UnsafeRawPointer?
    private var scrollResetKey: String?
    /// The next rows start at the top (a new search, a new order).
    private var pendingScrollToTop = false
    /// The pointer follows no rows while a scroll gesture runs (every boundary passing under it would redraw two rows
    /// and move the keycaps); one look when it ends.
    private var isLiveScrolling = false
    var onSortChange: ((TrackSort) -> Void)?
    /// Called when the number of rows changes (the container shows or hides its empty message).
    var onRowCountChange: ((Int) -> Void)?

    private let services = SongTableServices.shared

    override init() {
        keycapHost = SongKeycapHost(rootView: SongRowKeycaps(theme: .prismNeon, onTap: { _ in }))
        super.init()
        configureTable()
        services.add(self)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted(_:)),
                                               name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded(_:)),
                                               name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        rebuildKeycaps()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func configureTable() {
        table.headerView = SongHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: SongTableMetrics.headerHeight))
        table.dataSource = self
        table.delegate = self
        table.rowHeight = SongTableMetrics.rowHeight
        table.intercellSpacing = .zero
        table.style = .plain
        table.backgroundColor = .clear
        table.cornerView = nil   // or a grey square sits over the scroller
        table.gridStyleMask = []
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.allowsColumnResizing = true
        table.allowsColumnSelection = false
        table.allowsEmptySelection = true
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autosaveName = nil
        table.setDraggingSourceOperationMask(.copy, forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.draggingDestinationFeedbackStyle = .none
        table.target = self
        table.doubleAction = #selector(doubleClicked(_:))

        for spec in SongTableMetrics.columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.column.rawValue))
            let header = SongHeaderCell(textCell: spec.title)
            header.column = spec.column
            column.headerCell = header
            column.title = spec.title
            column.width = spec.width
            column.minWidth = spec.minWidth
            column.maxWidth = spec.maxWidth
            column.resizingMask = spec.flexible ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            column.sortDescriptorPrototype = nil
            table.addTableColumn(column)
        }
        applyColumnVisibility()

        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        table.menu = menu

        table.onKey = { [weak self] key, shift, command in self?.handleKey(key, shift: shift, hasCommandModifier: command) ?? false }
        table.onConsoleKey = { [weak self] key in self?.handleConsoleKey(key) }
        table.onHover = { [weak self] row in self?.setHover(row) }
        table.onPointer = { [weak self] point in self?.explainKey(at: point) }
        table.onContextClick = { [weak self] row in self?.contextClick(row) }

        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.scrollerKnobStyle = .light
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.verticalScrollElasticity = .allowed
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.contentView.drawsBackground = false
    }

    private func rebuildKeycaps() {
        let song = keycapRow.flatMap { rows.indices.contains($0) ? rows[$0] : nil }
        keycapHost.rootView = SongRowKeycaps(theme: theme, loadedOn: song?.loadedOn,
                                             onTap: { [weak self] kind in self?.keycapTapped(kind) })
    }

    // MARK: Updates from SwiftUI

    func update(viewModel: StudioViewModel, rows newRows: [SongTableRow], sort newSort: TrackSort,
                columns newColumns: OneConsoleLayout.SongColumns, showsPlayedTime: Bool, scrollResetKey: String) {
        self.viewModel = viewModel
        let themeChanged = theme != viewModel.colorTheme
        theme = viewModel.colorTheme
        if themeChanged { rebuildKeycaps() }
        let style = viewModel.waveformSettings.style
        let styleChanged = style != waveformStyle
        waveformStyle = style

        let columnsChanged = columns != newColumns
        columns = newColumns
        let playedTimeChanged = showsPlayedTime != self.showsPlayedTime
        self.showsPlayedTime = showsPlayedTime
        if columnsChanged { applyColumnVisibility() }

        let sortChanged = newSort != sort
        sort = newSort
        if sortChanged || columnsChanged { updateHeaderIndicators() }
        if let previous = self.scrollResetKey, previous != scrollResetKey { pendingScrollToTop = true }
        self.scrollResetKey = scrollResetKey
        if sortChanged { pendingScrollToTop = true }

        services.miniWaveforms.configure(source: SongWaveformSource(cache: viewModel.waveforms.cache, learned: viewModel.waveforms.learned))

        let sameBuffer = newRows.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.map { UnsafeRawPointer($0) } == rowsBufferAddress && buffer.count == rows.count
        }
        if sameBuffer && !themeChanged && !styleChanged && !playedTimeChanged && !pendingScrollToTop { return }
        if newRows == rows {
            // Equal but stored elsewhere: keep the new storage, so the address shortcut above never compares with a
            // freed array.
            rows = newRows
            rememberBuffer(newRows)
            if themeChanged || styleChanged || playedTimeChanged { table.reloadData() }
            scrollToTopIfPending()
            return
        }
        applyRows(newRows)
    }

    private func rememberBuffer(_ newRows: [SongTableRow]) {
        rowsBufferAddress = newRows.withUnsafeBufferPointer { $0.baseAddress.map { UnsafeRawPointer($0) } }
    }

    private func scrollToTopIfPending() {
        guard pendingScrollToTop else { return }
        pendingScrollToTop = false
        if !rows.isEmpty { table.scrollRowToVisible(0) }
    }

    private func applyRows(_ newRows: [SongTableRow]) {
        let selectedIDs = table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil }
        rows = newRows
        rememberBuffer(newRows)
        indexByID = Dictionary(newRows.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        hoverRow = nil
        keycapRow = nil
        keycapHost.removeFromSuperview()
        table.reloadData()
        if !selectedIDs.isEmpty {
            let restored = IndexSet(selectedIDs.compactMap { indexByID[$0] })
            table.selectRowIndexes(restored, byExtendingSelection: false)
        }
        scrollToTopIfPending()
        onRowCountChange?(newRows.count)
        refreshKeycapRow()
        refreshHoverFromPointer()
    }

    private func applyColumnVisibility() {
        for column in table.tableColumns {
            guard let kind = SongTableColumn(rawValue: column.identifier.rawValue) else { continue }
            switch kind {
            case .waveform: column.isHidden = !columns.waveform
            case .energy: column.isHidden = !columns.energy
            case .source: column.isHidden = !columns.source
            default: column.isHidden = false
            }
        }
        table.headerView?.needsDisplay = true
    }

    private func updateHeaderIndicators() {
        for column in table.tableColumns {
            guard let kind = SongTableColumn(rawValue: column.identifier.rawValue),
                  let header = column.headerCell as? SongHeaderCell else { continue }
            header.sortIndicator = SongTableSortRule.indicator(for: kind, sort: sort)
        }
        table.headerView?.needsDisplay = true
    }

    // MARK: Data source

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("songRow")
        let view = (tableView.makeView(withIdentifier: id, owner: nil) as? SongRowView) ?? {
            let created = SongRowView()
            created.identifier = id
            return created
        }()
        guard rows.indices.contains(row) else { return view }
        let data = rows[row]
        view.deckEdge = data.loadedOn.map { SongTablePalette.deckColor($0, theme: theme) }
        view.isHovered = row == hoverRow
        view.summary = Self.summary(of: data)
        if row == keycapRow { attachKeycaps(to: view) }
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let kind = SongTableColumn(rawValue: tableColumn.identifier.rawValue),
              rows.indices.contains(row) else { return nil }
        let cell: SongCellView = (tableView.makeView(withIdentifier: tableColumn.identifier, owner: nil) as? SongCellView) ?? {
            let created: SongCellView
            switch kind {
            case .track: created = SongTrackCellView()
            case .waveform: created = SongWaveformCellView()
            default: created = SongCellView(column: kind)
            }
            created.identifier = tableColumn.identifier
            return created
        }()
        if let track = cell as? SongTrackCellView {
            track.artwork = services.artwork
            track.keycapsShown = row == keycapRow
        }
        if let wave = cell as? SongWaveformCellView {
            wave.provider = services.miniWaveforms
            wave.style = waveformStyle
        }
        cell.configure(row: rows[row], context: SongCellContext(theme: theme, showsPlayedTime: showsPlayedTime, now: Date()))
        // A reused cell may hold a finished row: show the right picture even when nothing else changed.
        if let wave = cell as? SongWaveformCellView { wave.applyImage(for: rows[row]) }
        return cell
    }

    private static func summary(of row: SongTableRow) -> String {
        let record = row.result.record
        var parts = [record.title.isEmpty ? "Unknown Track" : record.title]
        if !record.artist.isEmpty { parts.append(record.artist) }
        if row.bpmText != "–" { parts.append("\(row.bpmText) BPM") }
        if row.keyText != "–" { parts.append("key \(row.keyText)") }
        if row.timeText != "–" { parts.append(row.timeText) }
        if let deck = row.loadedOn { parts.append("on deck \(deck.rawValue)") }
        if row.isPlayed { parts.append("already played") }
        return parts.joined(separator: ", ")
    }

    // MARK: Delegate

    func tableViewSelectionDidChange(_ notification: Notification) {
        refreshKeycapRow()
    }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let kind = SongTableColumn(rawValue: tableColumn.identifier.rawValue) else { return }
        let next = SongTableSortRule.tapped(kind, current: sort)
        guard next != sort else { return }
        sort = next
        pendingScrollToTop = true
        updateHeaderIndicators()
        onSortChange?(next)
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        positionKeycaps()
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard rows.indices.contains(row) else { return nil }
        let drag = CrateTrackDrag(record: rows[row].result.record)
        let item = NSPasteboardItem()
        item.setString(drag.dragText, forType: .string)
        return item
    }

    // MARK: Hover and the keycaps

    func setHover(_ row: Int?) {
        guard row != hoverRow else { return }
        let old = hoverRow
        hoverRow = row
        for r in [old, row] {
            if let r, let view = table.rowView(atRow: r, makeIfNecessary: false) as? SongRowView {
                view.isHovered = r == row
            }
        }
        refreshKeycapRow()
    }

    @objc private func scrolled(_ note: Notification) {
        if !isLiveScrolling { refreshHoverFromPointer() }
    }

    @objc private func liveScrollStarted(_ note: Notification) {
        isLiveScrolling = true
    }

    @objc private func liveScrollEnded(_ note: Notification) {
        isLiveScrolling = false
        refreshHoverFromPointer()
    }

    /// The pointer stays put while rows move under it (scrolling, new rows): follow it.
    private func refreshHoverFromPointer() {
        guard let window = table.window else { return }
        let location = window.mouseLocationOutsideOfEventStream
        let point = table.convert(location, from: nil)
        let inside = table.visibleRect.contains(point) && scrollView.bounds.contains(scrollView.convert(location, from: nil))
        let row = inside ? table.row(at: point) : -1
        setHover(row >= 0 ? row : nil)
    }

    /// The keycaps sit on the hovered row, else on the one selected row.
    private func refreshKeycapRow() {
        let wanted: Int? = hoverRow ?? (table.selectedRowIndexes.count == 1 ? table.selectedRow : nil)
        guard wanted != keycapRow else { return }
        let old = keycapRow
        keycapRow = wanted
        keycapHost.removeFromSuperview()
        if let old { refreshTrackCell(old) }
        if let wanted {
            if let view = table.rowView(atRow: wanted, makeIfNecessary: false) as? SongRowView { attachKeycaps(to: view) }
            refreshTrackCell(wanted)
        }
    }

    private func refreshTrackCell(_ row: Int) {
        guard let index = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == SongTableColumn.track.rawValue }),
              let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? SongTrackCellView else { return }
        cell.keycapsShown = row == keycapRow
    }

    private func attachKeycaps(to view: SongRowView) {
        keycapHost.removeFromSuperview()
        rebuildKeycaps()   // this row's song may be on a deck
        view.addSubview(keycapHost)
        positionKeycaps()
    }

    private func positionKeycaps() {
        guard keycapHost.superview != nil,
              let index = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == SongTableColumn.track.rawValue }) else { return }
        let columnRect = table.rect(ofColumn: index)
        keycapHost.setFrameOrigin(NSPoint(x: columnRect.maxX - SongTrackCellView.keycapInset - SongKeycapHost.width,
                                          y: (SongTableMetrics.rowHeight - SongKeycapHost.height) / 2))
    }

    /// The top line says what the row key under the pointer does (the keys move from row to row, so they can't tell).
    private func explainKey(at point: NSPoint?) {
        let id = "song row key"
        guard let point, let viewModel, let row = keycapHost.superview, let kind = keycapHost.kind(at: keycapHost.convert(point, from: table)),
              row.window != nil else { return ConsoleHintModel.shared.leave(id) }
        let text: String
        switch kind {
        case .loadA: text = ConsoleHints.rowKey(.a, startsAtOnce: viewModel.wouldStart(on: .a))
        case .loadB: text = ConsoleHints.rowKey(.b, startsAtOnce: viewModel.wouldStart(on: .b))
        case .queue: text = ConsoleHints.rowAdd
        }
        ConsoleHintModel.shared.enter(id, text)
    }

    private func keycapTapped(_ kind: SongKeycapKind) {
        guard let row = keycapRow, rows.indices.contains(row) else { return }
        table.window?.makeFirstResponder(table)
        if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        let drag = CrateTrackDrag(record: rows[row].result.record)
        switch kind {
        case .loadA: load(drag, on: .a)
        case .loadB: load(drag, on: .b)
        case .queue: viewModel?.queueCrateTrack(drag, at: nil)
        }
    }

    // MARK: Actions

    private func load(_ drag: CrateTrackDrag, on deck: DeckID) {
        guard let viewModel else { return }
        if previewingID != nil { stopPreview() }
        viewModel.loadCrateTrack(drag, on: deck)
    }

    func selectedDrags() -> [CrateTrackDrag] {
        table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? CrateTrackDrag(record: rows[$0].result.record) : nil }
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0, rows.indices.contains(row), let viewModel else { return }
        load(CrateTrackDrag(record: rows[row].result.record), on: viewModel.crateDeckToLoad())
    }

    private func perform(_ action: SongTableKeyAction) {
        guard let viewModel else { return }
        let drags = selectedDrags()
        switch action {
        case .inert:
            break
        case .collapse:
            if previewingID != nil { stopPreview() } else { viewModel.setListBig(false) }
        case .load(let deck):
            // A deck holds one song: the first selected row.
            if let first = drags.first { load(first, on: deck) }
        case .queue:
            for drag in drags { viewModel.queueCrateTrack(drag, at: nil) }
        case .playNext:
            // Each one goes in front of the rest, so the last goes first: reverse keeps the table's order.
            for drag in drags.reversed() { viewModel.playCrateTrackNext(drag) }
        case .preview:
            guard viewModel.canPreviewCrateTracks, let first = drags.first else { return }
            if previewingID == first.source.trackID {
                stopPreview()
            } else {
                viewModel.previewCrateTrack(first)
                previewingID = first.source.trackID
            }
        }
    }

    private func stopPreview() {
        viewModel?.stopCratePreview()
        previewingID = nil
    }

    private func handleKey(_ key: SongTableKeys.Key, shift: Bool, hasCommandModifier: Bool) -> Bool {
        let canPreview = viewModel?.canPreviewCrateTracks ?? false
        guard let action = SongTableKeys.action(for: key, shift: shift, hasCommandModifier: hasCommandModifier, canPreview: canPreview) else {
            return false
        }
        perform(action)
        return true
    }

    /// Space, Shift+Space, `[` and `]` while the table has focus (the console yields them here).
    private func handleConsoleKey(_ key: CrateTableConsoleKey) {
        switch key {
        case .space: perform(SongTableKeys.action(forConsoleSpace: false, canPreview: viewModel?.canPreviewCrateTracks ?? false))
        case .shiftSpace, .nudgeLeft, .nudgeRight: perform(.inert)
        }
    }

    // MARK: Right-click

    private func contextClick(_ row: Int) {
        if !table.selectedRowIndexes.contains(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menuDrags = selectedDrags()
        guard !menuDrags.isEmpty else { return }
        let entries = SongTableMenuModel.entries(for: menuDrags.map(\.source))
        for entry in entries {
            if entry == .separator {
                menu.addItem(.separator())
                continue
            }
            let item = NSMenuItem(title: ConsoleWords.songMenu(entry, count: menuDrags.count),
                                  action: entry == .addToCrate ? nil : #selector(menuChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = SongMenuPayload(entry: entry)
            if entry == .addToCrate { item.submenu = crateMenu() }
            menu.addItem(item)
        }
    }

    private func crateMenu() -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false
        for crate in viewModel?.trackLibrary.crates.crates ?? [] {
            let item = NSMenuItem(title: crate.name, action: #selector(addToCrateChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = SongMenuPayload(crate: crate.id)
            submenu.addItem(item)
        }
        if !submenu.items.isEmpty { submenu.addItem(.separator()) }
        let new = NSMenuItem(title: "New Playlist…", action: #selector(newCrateChosen(_:)), keyEquivalent: "")
        new.target = self
        submenu.addItem(new)
        return submenu
    }

    @objc private func menuChosen(_ item: NSMenuItem) {
        guard let viewModel, let payload = item.representedObject as? SongMenuPayload, let entry = payload.entry else { return }
        let drags = menuDrags
        guard !drags.isEmpty else { return }
        switch entry {
        case .load(let deck): load(drags[0], on: deck)
        case .queue: for drag in drags { viewModel.queueCrateTrack(drag, at: nil) }
        case .playNext: for drag in drags.reversed() { viewModel.playCrateTrackNext(drag) }
        case .addToCrate, .separator: break
        case .showInFinder:
            let urls = drags.compactMap { SongTableLinks.fileURL(for: $0.source) }
            if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        case .openOnService:
            if let url = SongTableLinks.serviceURL(for: drags[0].source) { NSWorkspace.shared.open(url) }
        case .analyzeAgain:
            services.miniWaveforms.invalidate(ids: drags.map { $0.source.trackID })
            viewModel.analyzeCrateTracksAgain(drags)
        }
    }

    @objc private func addToCrateChosen(_ item: NSMenuItem) {
        guard let payload = item.representedObject as? SongMenuPayload, let crate = payload.crate, !menuDrags.isEmpty else { return }
        viewModel?.addToCrate(menuDrags, crate: crate)
    }

    @objc private func newCrateChosen(_ item: NSMenuItem) {
        guard !menuDrags.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = "New Playlist"
        alert.informativeText = menuDrags.count == 1 ? "Give it a name. The song goes into it." : "Give it a name. The \(menuDrags.count) songs go into it."
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "Playlist name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        viewModel?.createCrate(named: field.stringValue, adding: menuDrags)
    }

    // MARK: Pictures arrived

    func waveformReady(_ id: String) {
        guard let row = indexByID[id], rows.indices.contains(row),
              let index = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == SongTableColumn.waveform.rawValue }),
              let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) as? SongWaveformCellView else { return }
        cell.applyImage(for: rows[row])
    }

    func artworkReady(_ url: String) {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0,
              let index = table.tableColumns.firstIndex(where: { $0.identifier.rawValue == SongTableColumn.track.rawValue }) else { return }
        for row in visible.location..<(visible.location + visible.length) where rows.indices.contains(row) {
            guard rows[row].result.record.artworkURL == url,
                  let cell = table.view(atColumn: index, row: row, makeIfNecessary: false) else { continue }
            cell.needsDisplay = true
        }
    }
}
