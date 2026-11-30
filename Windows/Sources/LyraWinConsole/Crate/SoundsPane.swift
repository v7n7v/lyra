import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/SoundsPane.swift. The crate's Sounds pane (the sound pads' library). Flat, like the rest of the crate:
// one toolbar row (bank, search, Import, the options key), the eight pad slots, and a flat list of sounds grouped by
// category. A sound is previewed with its row's play key, put on a pad with the row's Assign menu or by dragging the row
// onto a slot, and a slot's own right-click menu changes or clears it. LIGHT RULE: a small category dot is the only
// colour; nothing glows or animates. The data comes from `StudioViewModel.soundsPaneState`; this file only draws it.

/// The category dots (Mac: `SoundCategoryStyle`).
enum SoundCategoryStyle {
    static func color(for category: SoundCategory) -> Color {
        switch category {
        case .horns: return Theme.ledAmber
        case .sirens: return Theme.ledRed
        case .risers: return Theme.accentA
        case .impacts: return Color(0.62, 0.40, 1.0)
        case .rewinds: return Theme.ledGreen
        case .lasers: return Color(0.10, 0.90, 0.95)
        case .whistles: return Color(1.0, 0.88, 0.20)
        case .percussion: return Color(1.0, 0.38, 0.08)
        case .voice: return Color(1.0, 0.36, 0.72)
        case .crowd: return Color(0.96, 0.96, 0.96)
        }
    }
}

/// Where the pane's parts go. Pure, so the layout is unit-tested without a window.
struct SoundsPaneLayout: Equatable {
    static let toolbarHeight = 28.0
    static let padCellHeight = 48.0
    static let padGap = 6.0
    static let rowHeight = 30.0
    static let groupHeaderHeight = 28.0
    static let optionsSize = Size(280, 158)
    /// Four slots of 86 with 6 gaps on the Mac; narrower panes shrink the cells.
    static let idealGridWidth = 4 * 86.0 + 3 * 6.0
    static let minListWidth = 200.0

    var toolbar: Rect
    var banner: Rect
    var grid: Rect
    var gridCaption: Rect
    var cells: [Rect]
    var list: Rect
    var options: Rect

    init(size: Size, bannerHeight: Double) {
        toolbar = Rect(0, 2, size.width, Self.toolbarHeight)
        banner = Rect(0, toolbar.maxY + 4, size.width, bannerHeight)
        let top = banner.maxY + (bannerHeight > 0 ? 6 : 8)
        let gridWidth = min(Self.idealGridWidth, max(220, size.width - 18 - Self.minListWidth))
        let cellWidth = ((gridWidth - 3 * Self.padGap) / 4).rounded(.down)
        let usedGrid = 4 * cellWidth + 3 * Self.padGap
        gridCaption = Rect(0, top, usedGrid, 16)
        let gridY = top + 20
        grid = Rect(0, gridY, usedGrid, 2 * Self.padCellHeight + Self.padGap)
        cells = (0..<8).map { slot in
            Rect(Double(slot % 4) * (cellWidth + Self.padGap), gridY + Double(slot / 4) * (Self.padCellHeight + Self.padGap),
                 cellWidth, Self.padCellHeight)
        }
        list = Rect(usedGrid + 18, top, max(0, size.width - usedGrid - 18), max(0, size.height - top))
        options = Rect(max(0, size.width - Self.optionsSize.width), toolbar.maxY + 6, Self.optionsSize.width, Self.optionsSize.height)
    }

    /// The options card's inner parts, in pane coordinates.
    var volumeTrack: Rect { Rect(options.x + 14, options.y + 38, options.width - 28, 16) }
    var quantizeToggle: Rect { Rect(options.x + 14, options.y + 66, 40, 22) }
}

/// The list's rows and group headers with their offsets (pure).
struct SoundsListLayout: Equatable {
    enum Item: Equatable {
        case header(SoundCategory)
        case row(SoundsPaneRow)
    }

    var items: [(item: Item, y: Double, height: Double)] = []
    var contentHeight = 0.0

    init(groups: [SoundsPaneGroup]) {
        var y = 0.0
        for group in groups {
            items.append((.header(group.category), y, SoundsPaneLayout.groupHeaderHeight))
            y += SoundsPaneLayout.groupHeaderHeight
            for row in group.rows {
                items.append((.row(row), y, SoundsPaneLayout.rowHeight))
                y += SoundsPaneLayout.rowHeight
            }
        }
        contentHeight = y
    }

    static func == (a: SoundsListLayout, b: SoundsListLayout) -> Bool {
        a.contentHeight == b.contentHeight && a.items.count == b.items.count
            && zip(a.items, b.items).allSatisfy { $0.item == $1.item && $0.y == $1.y }
    }

    func index(atY y: Double) -> Int? {
        items.firstIndex { y >= $0.y && y < $0.y + $0.height }
    }
}

@MainActor
public final class SoundsPaneView: View {
    public let model: StudioViewModel
    let searchField = TextField(frame: Rect(0, 0, 240, 24), placeholder: "Search sounds")
    let nameField = TextField(frame: Rect(0, 0, 220, 26), placeholder: "Name")
    let importButton = CrateTextButton("Import", icon: .plus)
    let optionsButton = CrateIconButton(.ellipsis)
    let createButton = CrateTextButton("Create")
    let duplicateButton = CrateTextButton("Duplicate Current")
    let renameButton = CrateTextButton("Rename")
    let cancelButton = CrateTextButton("Cancel")
    let quantizeToggle = Toggle(frame: Rect(0, 0, 40, 22))

    /// What the set-name prompt (New set... / Rename...) is for.
    enum NamePrompt: Equatable {
        case create, rename
        var title: String { self == .create ? "New set" : "Rename set" }
        var message: String { self == .create ? "Starts empty, or as a copy of the current set." : "Any set can be renamed." }
    }

    public private(set) var state: SoundsPaneState
    private(set) var listLayout = SoundsListLayout(groups: [])
    private(set) var scrollOffset = 0.0
    private(set) var layout: SoundsPaneLayout
    var namePrompt: NamePrompt?
    /// The failures of the last import (what the alert said on the Mac); shown in a notice row until dismissed.
    public private(set) var importProblem: String?
    private(set) var optionsOpen = false
    private var bankRect = Rect.zero
    private var hoverSlot: Int?
    private var hoverRow: Int?
    private var hoverBank = false
    private var hoverAssign: Int?
    private var press: (index: Int, location: Point)?
    /// The sound being dragged from the list, and the slot under it.
    private(set) var dragging: (soundID: String, name: String)?
    private(set) var dropSlot: Int?
    private var dragLocation = Point.zero
    private var draggingVolume = false
    private var syncing = false

    public init(model: StudioViewModel) {
        self.model = model
        state = model.soundsPaneState(query: "")
        layout = SoundsPaneLayout(size: Size(600, 300), bannerHeight: 0)
        super.init(frame: .zero)
        clipsToBounds = true
        nameField.isHidden = true
        for v in [searchField, nameField, importButton, optionsButton, createButton, duplicateButton, renameButton, cancelButton,
                  quantizeToggle] as [View] { addSubview(v) }
        searchField.textInsets = Insets(horizontal: 8, vertical: 0)
        nameField.textInsets = Insets(horizontal: 8, vertical: 0)
        quantizeToggle.isHidden = true
        MainActor.assumeIsolated {
            searchField.onChange = { [weak self] _ in self?.refresh() }
            searchField.onCancel = { [weak self] in self?.searchField.text = ""; self?.refresh() }
            nameField.onCommit = { [weak self] _ in self?.commitPrompt(duplicating: false) }
            nameField.onCancel = { [weak self] in self?.cancelPrompt() }
            importButton.onTap = { [weak self] in self?.importSounds() }
            optionsButton.onTap = { [weak self] in self?.toggleOptions() }
            createButton.onTap = { [weak self] in self?.commitPrompt(duplicating: false) }
            duplicateButton.onTap = { [weak self] in self?.commitPrompt(duplicating: true) }
            renameButton.onTap = { [weak self] in self?.commitPrompt(duplicating: false) }
            cancelButton.onTap = { [weak self] in self?.cancelPrompt() }
            quantizeToggle.onChange = { [weak self] on in
                MainActor.assumeIsolated { self?.model.setSoundsQuantize(on); self?.refresh() }
            }
        }
        importButton.help = SoundsPaneState.importHelp
        optionsButton.help = "Sounds volume and Fire on the beat"
        refresh()
    }

    // MARK: Data

    /// Rebuilds the pane from the model. Safe to call as often as you like.
    public func refresh() {
        state = model.soundsPaneState(query: searchField.text)
        let list = SoundsListLayout(groups: state.groups)
        if list != listLayout { listLayout = list }
        scrollOffset = clamp(scrollOffset, 0, maxOffset)
        syncing = true
        quantizeToggle.isOn = state.quantize
        syncing = false
        setNeedsLayout()
        setNeedsDisplay()
    }

    private var bannerHeight: Double {
        if let problem = importProblem {
            return 24 + 15 * Double(problem.split(separator: "\n").count)
        }
        return namePrompt == nil ? 0 : 20
    }

    var maxOffset: Double { max(0, listLayout.contentHeight - layout.list.height) }

    public override func frameSizeDidChange() { setNeedsLayout() }

    public override func layoutSubviews() {
        let g = Application.shared.graphics
        layout = SoundsPaneLayout(size: bounds.size, bannerHeight: bannerHeight)
        scrollOffset = clamp(scrollOffset, 0, maxOffset)
        let t = layout.toolbar
        let prompting = namePrompt != nil
        for v in [searchField, importButton, optionsButton] as [View] { v.isHidden = prompting }
        nameField.isHidden = !prompting
        createButton.isHidden = namePrompt != .create
        duplicateButton.isHidden = namePrompt != .create
        renameButton.isHidden = namePrompt != .rename
        cancelButton.isHidden = !prompting
        optionsButton.isOn = optionsOpen
        optionsButton.frame = Rect(t.maxX - 26, t.y + 2, 26, 24)
        let iw = importButton.fittingWidth(g)
        importButton.frame = Rect(optionsButton.frame.x - 8 - iw, t.y + 1, iw, 26)
        let bankW = min(220, 24 + g.measure("BANK", CrateStyle.captionStyle).width.rounded(.up)
                        + g.measure(state.activeBankName, Theme.text(12, weight: 600)).width.rounded(.up) + 14)
        bankRect = Rect(0, t.y + 2, bankW, 24)
        let searchX = bankRect.maxX + 8
        let searchW = clamp(importButton.frame.x - 12 - searchX, 0, 280)
        searchField.frame = Rect(searchX, t.y + 2, searchW, 24)
        searchField.isHidden = prompting || searchW < 60
        if prompting {
            var x = 0.0
            let fieldW = min(220, max(120, t.width - 330))
            nameField.frame = Rect(x, t.y + 1, fieldW, 26)
            x += fieldW + 8
            for b in [createButton, renameButton, duplicateButton, cancelButton] as [CrateTextButton] where !b.isHidden {
                let w = b.fittingWidth(g)
                b.frame = Rect(x, t.y + 1, w, 26)
                x += w + 8
            }
        }
        quantizeToggle.isHidden = !optionsOpen
        quantizeToggle.frame = layout.quantizeToggle
    }

    // MARK: Actions

    func toggleOptions() {
        optionsOpen.toggle()
        setNeedsLayout()
        setNeedsDisplay()
    }

    func importSounds() {
        let picked = FileDialog.open(from: window, folders: false, multiple: true, title: "Choose sounds to add (WAV, AIFF, MP3 or M4A)")
        guard !picked.isEmpty else { return }
        importSounds(urls: picked.map { URL(fileURLWithPath: $0) })
    }

    /// The files the picker returned (also the entry point the tests use).
    func importSounds(urls: [URL]) {
        importProblem = model.importSounds(from: urls)
        refresh()
    }

    func dismissProblem() {
        importProblem = nil
        refresh()
    }

    func beginPrompt(_ prompt: NamePrompt) {
        namePrompt = prompt
        nameField.text = prompt == .rename ? state.activeBankName : ""
        CrateSearchFocus.isNaming = true
        CrateSearchFocus.cancelNamingHandler = { [weak self] in self?.cancelPrompt() }
        setNeedsLayout()
        setNeedsDisplay()
        nameField.makeFirstResponder()
    }

    func commitPrompt(duplicating: Bool) {
        guard let prompt = namePrompt else { return }
        let name = nameField.text
        switch prompt {
        case .create: _ = model.createSoundBank(named: name, duplicatingActive: duplicating)
        case .rename: _ = model.renameActiveSoundBank(to: name)
        }
        endPrompt()
    }

    func cancelPrompt() {
        guard namePrompt != nil else { return }
        endPrompt()
    }

    private func endPrompt() {
        namePrompt = nil
        CrateSearchFocus.isNaming = false
        CrateSearchFocus.cancelNamingHandler = nil
        refresh()
    }

    func bankMenuItems() -> [FlatMenuItem] {
        let model = self.model
        var items: [FlatMenuItem] = state.banks.map { bank in
            .item(bank.name, checked: bank.isActive) { model.selectSoundBank(bank.id); self.refresh() }
        }
        items.append(.separator)
        items.append(.item("New set…") { [weak self] in self?.beginPrompt(.create) })
        items.append(.item("Rename…") { [weak self] in self?.beginPrompt(.rename) })
        items.append(.item("Delete set", enabled: state.canDeleteActiveBank) { [weak self] in self?.confirmDelete() })
        return items
    }

    private func confirmDelete() {
        guard let window else { return }
        let model = self.model
        FlatMenuHost.present([
            .header("Delete \"\(state.activeBankName)\"?"),
            .header("The pad assignments in this set are lost. The sounds stay in the library."),
            .header("The pads go back to Party."),
            .separator,
            .item("Delete Set") { [weak self] in _ = model.deleteActiveSoundBank(); self?.refresh() },
            .item("Cancel") {},
        ], at: convertToWindow(Point(max(0, bounds.width * 0.3), 60)), in: window)
    }

    /// "Assign to Deck A / B" for a sound, and Remove for an import.
    func assignMenuItems(for row: SoundsPaneRow) -> [FlatMenuItem] {
        let model = self.model
        var items: [FlatMenuItem] = []
        for (deck, slots) in [("Deck A", 0..<SoundPadSlotMap.padsPerDeck), ("Deck B", SoundPadSlotMap.padsPerDeck..<SoundPadSlotMap.slotCount)] {
            items.append(.header("Assign to \(deck)"))
            for entry in model.soundAssignTitles(forSlots: slots) {
                items.append(.item(entry.title) { [weak self] in model.assignSound(row.id, toSlot: entry.slot); self?.refresh() })
            }
        }
        if row.isImported {
            items.append(.separator)
            items.append(.item("Remove") { [weak self] in model.removeImportedSound(row.id); self?.refresh() })
        }
        return items
    }

    /// A slot's right-click menu: "Change sound ▸" (the library by category) and "Clear".
    func slotMenuItems(slot: Int) -> [FlatMenuItem] {
        let model = self.model
        let change: [FlatMenuItem] = SoundCatalogGrouping.groups(items: model.soundCatalogItems, query: "").map { group in
            .submenu(group.category.displayName, group.items.map { item in
                .item(item.name) { [weak self] in model.assignSound(item.id, toSlot: slot); self?.refresh() }
            })
        }
        return [.submenu("Change sound", change),
                .item("Clear", enabled: state.slots.indices.contains(slot) && state.slots[slot].soundID != nil) { [weak self] in
                    model.assignSound("", toSlot: slot); self?.refresh()
                }]
    }

    private func present(_ items: [FlatMenuItem], atLocal p: Point) {
        guard !items.isEmpty, let window else { return }
        FlatMenuHost.present(items, at: convertToWindow(p), in: window)
    }

    // MARK: Hit testing

    func slot(at p: Point) -> Int? { layout.cells.firstIndex { $0.contains(p) } }

    private func listY(_ p: Point) -> Double { p.y - layout.list.y + scrollOffset }

    /// The list item under `p` (nil outside the list).
    func listIndex(at p: Point) -> Int? {
        guard layout.list.contains(p) else { return nil }
        return listLayout.index(atY: listY(p))
    }

    func rowRect(_ i: Int) -> Rect {
        let entry = listLayout.items[i]
        return Rect(layout.list.x, layout.list.y + entry.y - scrollOffset, layout.list.width - 6, entry.height)
    }

    func playRect(_ r: Rect) -> Rect { Rect(r.x + 4, r.midY - 11, 22, 22) }
    func assignRect(_ r: Rect) -> Rect { Rect(r.maxX - 4 - 66, r.midY - 11, 66, 22) }

    private func volume(at p: Point) -> Float {
        let t = layout.volumeTrack
        return Float(clamp((p.x - t.x) / max(1, t.width), 0, 1))
    }

    // MARK: Mouse

    public override var cursor: Cursor { .arrow }

    public override func mouseMoved(_ e: MouseEvent) {
        let p = e.location
        let slotHit = optionsOpen && layout.options.contains(p) ? nil : slot(at: p)
        var rowHit: Int?, assignHit: Int?
        if let i = listIndex(at: p), case .row = listLayout.items[i].item {
            rowHit = i
            if assignRect(rowRect(i)).contains(p) { assignHit = i }
        }
        let bankHit = bankRect.contains(p) && namePrompt == nil
        if slotHit != hoverSlot || rowHit != hoverRow || assignHit != hoverAssign || bankHit != hoverBank {
            hoverSlot = slotHit; hoverRow = rowHit; hoverAssign = assignHit; hoverBank = bankHit
            setNeedsDisplay()
        }
    }

    public override func mouseExited() {
        hoverSlot = nil; hoverRow = nil; hoverAssign = nil; hoverBank = false
        setNeedsDisplay()
    }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        guard maxOffset > 0 else { return false }
        scrollOffset = clamp(scrollOffset - e.dy * SoundsPaneLayout.rowHeight * 2, 0, maxOffset)
        setNeedsDisplay()
        return true
    }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            let p = e.location
            if importProblem != nil, dismissRect.contains(p) { dismissProblem(); return }
            if optionsOpen {
                if layout.options.contains(p) {
                    if e.button == .left, layout.volumeTrack.inset(Insets(horizontal: -8, vertical: -6)).contains(p) {
                        draggingVolume = true
                        model.setSoundsVolume(volume(at: p), persist: false)
                        refresh()
                    }
                    return
                }
                if !optionsButton.frame.contains(p) { toggleOptions() }
            }
            if namePrompt == nil, bankRect.contains(p), e.button == .left {
                present(bankMenuItems(), atLocal: Point(bankRect.x, bankRect.maxY + 4))
                return
            }
            if let slot = slot(at: p) {
                if e.button == .right {
                    present(slotMenuItems(slot: slot), atLocal: p)
                } else if e.button == .left, let id = state.slots[slot].soundID {
                    model.previewSound(id)
                }
                return
            }
            guard e.button == .left, let i = listIndex(at: p), case .row(let row) = listLayout.items[i].item else { return }
            let r = rowRect(i)
            if playRect(r).contains(p) {
                model.previewSound(row.id)
            } else if assignRect(r).contains(p) {
                present(assignMenuItems(for: row), atLocal: Point(r.maxX - 70, r.maxY))
            } else {
                press = (i, p)
            }
        }
    }

    public override func mouseDragged(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            if draggingVolume {
                model.setSoundsVolume(volume(at: e.location), persist: false)
                refresh()
                return
            }
            guard let pressed = press, case .row(let row) = listLayout.items[pressed.index].item else { return }
            if dragging == nil {
                guard hypot(e.location.x - pressed.location.x, e.location.y - pressed.location.y) >= CrateDragSession.startDistance else { return }
                dragging = (row.id, row.name)
            }
            dragLocation = e.location
            let target = slot(at: e.location)
            if target != dropSlot { dropSlot = target }
            setNeedsDisplay()
        }
    }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            if draggingVolume {
                draggingVolume = false
                model.setSoundsVolume(volume(at: e.location))     // the drag ended: save once
                refresh()
                return
            }
            defer { press = nil; dragging = nil; dropSlot = nil; setNeedsDisplay() }
            guard let dragging, let target = slot(at: e.location) else { return }
            model.assignSound(dragging.soundID, toSlot: target)
            refresh()
        }
    }

    public override func mouseCancelled() {
        if draggingVolume { draggingVolume = false; model.setSoundsVolume(Float(state.volume)) }
        press = nil; dragging = nil; dropSlot = nil
        setNeedsDisplay()
    }

    // MARK: Drawing

    private var dismissRect: Rect { Rect(layout.banner.maxX - 64, layout.banner.y + 4, 60, 22) }

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated { drawPane(canvas) }
    }

    @MainActor
    private func drawPane(_ canvas: Canvas) {
        drawToolbar(canvas)
        drawBanner(canvas)
        canvas.text(SoundsPaneState.padsCaption.uppercased(), in: layout.gridCaption,
                    style: CrateStyle.captionStyle, color: CrateStyle.tertiaryText)
        for slot in state.slots { drawCell(canvas, slot) }
        drawList(canvas)
        if optionsOpen { drawOptions(canvas) }
        if let dragging, let _ = press {
            let w = canvas.graphics.measure(dragging.name, Theme.text(12, weight: 600)).width.rounded(.up) + 20
            let r = Rect(dragLocation.x + 10, dragLocation.y + 6, w, 24)
            canvas.fillRoundedRect(r, radius: 6, Theme.flatFillHover)
            canvas.strokeRoundedRect(r.inset(0.5), radius: 5.5, Color(1, 1, 1, 0.4), width: 0.75)
            canvas.text(dragging.name, in: r.inset(Insets(horizontal: 10, vertical: 0)), style: Theme.text(12, weight: 600), color: CrateStyle.primaryText)
        }
    }

    private func drawToolbar(_ canvas: Canvas) {
        guard namePrompt == nil else { return }
        canvas.fillRoundedRect(bankRect, radius: 6, hoverBank ? Color(1, 1, 1, 0.09) : Color(1, 1, 1, 0.06))
        canvas.text("BANK", in: Rect(bankRect.x + 8, bankRect.y, 40, bankRect.height), style: CrateStyle.captionStyle.with(size: 9.5), color: CrateStyle.tertiaryText)
        let capW = canvas.graphics.measure("BANK", CrateStyle.captionStyle.with(size: 9.5)).width.rounded(.up)
        let nameX = bankRect.x + 8 + capW + 6
        canvas.text(state.activeBankName, in: Rect(nameX, bankRect.y, max(0, bankRect.maxX - nameX - 18), bankRect.height),
                    style: Theme.text(12, weight: 600), color: CrateStyle.primaryText)
        CrateIcon.chevronDown.draw(canvas, in: Rect(bankRect.maxX - 17, bankRect.midY - 4, 9, 8), color: CrateStyle.secondaryText, width: 1.3)
    }

    private func drawBanner(_ canvas: Canvas) {
        let b = layout.banner
        guard b.height > 0 else { return }
        if let problem = importProblem {
            canvas.fillRoundedRect(b, radius: 8, CrateStyle.cardFill)
            canvas.strokeRoundedRect(b.inset(0.5), radius: 7.5, CrateStyle.cardStroke, width: 0.75)
            canvas.fillCircle(center: Point(b.x + 14, b.y + 14), radius: 3, Theme.ledRed)
            canvas.text("Couldn't import that sound", in: Rect(b.x + 26, b.y + 4, b.width - 100, 20), style: Theme.text(12, weight: 600), color: CrateStyle.primaryText)
            for (n, line) in problem.split(separator: "\n").enumerated() {
                canvas.text(String(line), in: Rect(b.x + 26, b.y + 24 + Double(n) * 15, b.width - 40, 15), style: Theme.text(11.5), color: CrateStyle.secondaryText)
            }
            let d = dismissRect
            canvas.fillRoundedRect(d, radius: 6, Color(1, 1, 1, 0.07))
            canvas.text("OK", in: d, style: Theme.text(12, weight: 500, align: .center), color: CrateStyle.primaryText)
        } else if let prompt = namePrompt {
            canvas.text(prompt.message, in: Rect(0, b.y, b.width, b.height), style: Theme.text(11), color: CrateStyle.tertiaryText)
        }
    }

    private func drawCell(_ canvas: Canvas, _ slot: SoundsPaneSlot) {
        let r = layout.cells[slot.slot]
        let targeted = dropSlot == slot.slot
        let hovering = hoverSlot == slot.slot
        canvas.fillRoundedRect(r, radius: 8, targeted ? Color(1, 1, 1, 0.16) : (hovering ? CrateStyle.rowSelected : CrateStyle.cardFill))
        canvas.strokeRoundedRect(r.inset(targeted ? 0.6 : 0.4), radius: 8, targeted ? Color(1, 1, 1, 0.55) : CrateStyle.cardStroke,
                                 width: targeted ? 1.25 : 0.75)
        let deckColor = slot.deck == .a ? Theme.accentA : Theme.accentB
        canvas.text(slot.label, in: Rect(r.x + 8, r.y + 6, 40, 14), style: TextStyle(family: Graphics.numeralFamily, size: 10.5, weight: 700), color: deckColor)
        if let category = slot.category {
            canvas.fillCircle(center: Point(r.maxX - 11, r.y + 13), radius: 3, SoundCategoryStyle.color(for: category))
        }
        canvas.text(slot.legend, in: Rect(r.x + 8, r.y + 24, r.width - 16, 18), style: Theme.text(12, weight: 600),
                    color: slot.soundID == nil ? CrateStyle.tertiaryText : CrateStyle.primaryText)
    }

    private func drawList(_ canvas: Canvas) {
        let area = layout.list
        guard area.width > 0, area.height > 0 else { return }
        if state.groups.isEmpty {
            let title = state.emptyTitle ?? "", detail = state.emptyDetail ?? ""
            canvas.text(title, in: Rect(area.x, area.midY - 22, area.width, 20), style: Theme.text(13.5, weight: 600, align: .center), color: CrateStyle.secondaryText)
            canvas.text(detail, in: Rect(area.x, area.midY, area.width, 16), style: Theme.text(11.5, align: .center), color: CrateStyle.tertiaryText)
            return
        }
        canvas.withClip(area) {
            for (i, entry) in listLayout.items.enumerated() {
                let r = rowRect(i)
                guard r.maxY > area.y, r.y < area.maxY else { continue }
                switch entry.item {
                case .header(let category):
                    canvas.fillCircle(center: Point(r.x + 11, r.maxY - 10), radius: 3, SoundCategoryStyle.color(for: category))
                    canvas.text(category.displayName.uppercased(), in: Rect(r.x + 22, r.maxY - 18, r.width - 30, 16), style: CrateStyle.captionStyle, color: CrateStyle.tertiaryText)
                case .row(let row):
                    drawRow(canvas, row, r, hovering: hoverRow == i, assignHover: hoverAssign == i)
                }
            }
        }
        if let thumb = ListMath.thumb(offset: scrollOffset, count: listLayout.items.count, rowHeight: listLayout.contentHeight / Double(max(1, listLayout.items.count)),
                                      viewport: area.height, trackLength: area.height) {
            canvas.fillRoundedRect(Rect(area.maxX - 3, area.y + thumb.start, 3, thumb.length), radius: 1.5, Color(1, 1, 1, 0.16))
        }
    }

    private func drawRow(_ canvas: Canvas, _ row: SoundsPaneRow, _ r: Rect, hovering: Bool, assignHover: Bool) {
        if hovering || dragging?.soundID == row.id { canvas.fillRoundedRect(r, radius: 6, CrateStyle.rowHover) }
        let play = playRect(r)
        canvas.fillRoundedRect(play, radius: 6, Color(1, 1, 1, 0.05))
        let c = Point(play.midX, play.midY)
        canvas.fill(Path().move(Point(c.x - 3, c.y - 5)).line(Point(c.x + 5, c.y)).line(Point(c.x - 3, c.y + 5)).close(), CrateStyle.secondaryText)
        let assign = assignRect(r)
        canvas.fillRoundedRect(assign, radius: 6, assignHover ? Color(1, 1, 1, 0.09) : Color(1, 1, 1, 0.06))
        canvas.text("Assign", in: Rect(assign.x + 8, assign.y, assign.width - 22, assign.height), style: Theme.text(11.5, weight: 500), color: CrateStyle.primaryText)
        CrateIcon.chevronDown.draw(canvas, in: Rect(assign.maxX - 16, assign.midY - 3.5, 9, 7), color: CrateStyle.secondaryText, width: 1.2)
        let duration = Rect(assign.x - 8 - 44, r.y, 44, r.height)
        canvas.text(row.durationText, in: duration, style: TextStyle(family: Graphics.numeralFamily, size: 11, align: .trailing), color: CrateStyle.tertiaryText)
        var nameRight = duration.x - 6
        if row.isImported { nameRight = canvas.tag("YOURS", maxX: nameRight, midY: r.midY).x - 6 }
        let nameX = play.maxX + 8
        canvas.text(row.name, in: Rect(nameX, r.y, max(0, nameRight - nameX), r.height), style: Theme.text(12.5, weight: 500), color: CrateStyle.primaryText)
    }

    private func drawOptions(_ canvas: Canvas) {
        let o = layout.options
        canvas.fillRoundedRect(o, radius: 10, Color(hex: 0x1B1D23))
        canvas.strokeRoundedRect(o.inset(0.5), radius: 9.5, Color(1, 1, 1, 0.14), width: 1)
        canvas.text("Sounds volume", in: Rect(o.x + 14, o.y + 12, 150, 18), style: Theme.text(12, weight: 600), color: CrateStyle.primaryText)
        canvas.text("\(Int((Double(state.volume) * 100).rounded()))%", in: Rect(o.maxX - 14 - 60, o.y + 12, 60, 18),
                    style: TextStyle(family: Graphics.numeralFamily, size: 11.5, align: .trailing), color: CrateStyle.secondaryText)
        let t = layout.volumeTrack
        canvas.fillRoundedRect(Rect(t.x, t.midY - 2, t.width, 4), radius: 2, Color(1, 1, 1, 0.12))
        let x = t.x + t.width * Double(state.volume)
        canvas.fillRoundedRect(Rect(t.x, t.midY - 2, x - t.x, 4), radius: 2, Color(1, 1, 1, 0.55))
        canvas.fillCircle(center: Point(x, t.midY), radius: 6, Color(hex: 0xEDEFF3))
        let toggle = layout.quantizeToggle
        canvas.text("Fire on the beat", in: Rect(toggle.maxX + 10, toggle.y, 170, toggle.height), style: Theme.text(12, weight: 600), color: CrateStyle.primaryText)
        let lines = CrateText.wrap("A pad press waits for the next beat of the playing deck. Keys (a deck in Sounds mode): Z X C V play Deck A's pads, M , . / Deck B's.",
                                   style: Theme.text(10.5), width: o.width - 28, graphics: canvas.graphics, maxLines: 4)
        for (n, line) in lines.enumerated() {
            canvas.text(line, in: Rect(o.x + 14, o.y + 96 + Double(n) * 14, o.width - 28, 14), style: Theme.text(10.5), color: CrateStyle.tertiaryText)
        }
    }
}
