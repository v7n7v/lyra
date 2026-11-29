import Foundation
import LyraCore
import LyraWinUI
import LyraWinAppModel

// Mac: Views/Crate/CrateShellParts.swift (`CrateSourcesSidebar`, `SidebarRow`). The sources sidebar (spec §2.8): FIND (Search
// everything, Up next, History, AI DJ picks), MY MUSIC (Library, your crates, watched folders, "+ New crate"), STREAMING
// (YouTube Music, Spotify, Apple Music: only the enabled ones). Rows are 26 dp tall; the selected one has a 6 dp green LED
// dot and a lighter fill; each shows its count at the right. A crate row takes dropped songs; right-click a crate for
// Rename / Queue All Songs / Arrange Songs / Delete; the "+" opens Add Files / Add Folder / New Crate.

public final class CrateSourcesSidebar: View {
    public let model: StudioViewModel
    private(set) var sections: [CrateSidebarSection] = []
    private(set) var hoverSource: CrateSource?
    private(set) var dropSource: CrateSource?
    private(set) var scrollOffset = 0.0
    private let nameField = TextField(frame: Rect(0, 0, 120, 26), placeholder: "Crate name")
    private let plusButton = CrateIconButton(.plus, size: Size(22, 20))
    /// What the inline name field is for: a new crate, or a rename of one.
    enum Naming: Equatable { case new, rename(UUID) }
    private(set) var naming: Naming?
    private var nameFieldWasFocused = false
    private var selectedSource: CrateSource = .searchEverything

    /// The sidebar the "New Crate…" entry of other menus asks (the song table's Add to Crate submenu).
    @MainActor static weak var active: CrateSourcesSidebar?

    static let rowHeight = 26.0
    static let findHeader = 22.0
    static let otherHeader = 38.0

    public init(model: StudioViewModel) {
        self.model = model
        super.init(frame: .zero)
        clipsToBounds = true
        nameField.isHidden = true
        nameField.textInsets = Insets(horizontal: 8, vertical: 0)
        addSubview(nameField)
        addSubview(plusButton)
        MainActor.assumeIsolated {
            nameField.onCommit = { [weak self] _ in self?.commitNaming() }
            nameField.onCancel = { [weak self] in self?.cancelNaming() }
            plusButton.onTap = { [weak self] in self?.showAddMenu() }
        }
    }

    // MARK: Data

    @MainActor
    func refresh() {
        let next = model.crateSidebarSections()
        selectedSource = model.crateShell.source
        if next != sections { sections = next }
        setNeedsDisplay()
        setNeedsLayout()
    }

    /// Frames: (section header, rows) in content coordinates (before scrolling).
    struct Placed { var source: CrateSource?; var kind: Kind; var rect: Rect; var title: String; var count: Int?; var section: CrateSidebarSection.Kind }
    enum Kind { case header, row, newCrate }

    var placed: [Placed] {
        var out: [Placed] = []
        var y = 0.0
        for section in sections {
            let hh = section.kind == .find ? Self.findHeader : Self.otherHeader
            out.append(Placed(source: nil, kind: .header, rect: Rect(0, y, bounds.width, hh), title: section.title, count: nil, section: section.kind))
            y += hh
            for row in section.rows {
                out.append(Placed(source: row.source, kind: .row, rect: Rect(0, y, bounds.width, Self.rowHeight), title: row.title, count: row.count, section: section.kind))
                y += Self.rowHeight + 2
            }
            if section.kind == .myMusic {
                out.append(Placed(source: nil, kind: .newCrate, rect: Rect(0, y, bounds.width, Self.rowHeight), title: "+ New crate", count: nil, section: .myMusic))
                y += Self.rowHeight + 2
            }
        }
        return out
    }

    private var contentHeight: Double { (placed.last.map { $0.rect.maxY } ?? 0) + 4 }
    var maxOffset: Double { max(0, contentHeight - bounds.height) }

    func shown(_ r: Rect) -> Rect { r.offsetBy(0, -scrollOffset) }

    public override func layoutSubviews() {
        scrollOffset = clamp(scrollOffset, 0, maxOffset)
        if let mine = placed.first(where: { $0.kind == .header && $0.section == .myMusic }) {
            let r = shown(mine.rect)
            plusButton.frame = Rect(bounds.width - 30, r.maxY - 24, 22, 20)
            plusButton.isHidden = false
        } else {
            plusButton.isHidden = true
        }
        positionNameField()
    }

    private func positionNameField() {
        guard let naming else { nameField.isHidden = true; return }
        let target: Placed?
        switch naming {
        case .new: target = placed.first { $0.kind == .newCrate }
        case .rename(let id): target = placed.first { $0.source == .crate(id) }
        }
        guard let target else { nameField.isHidden = true; return }
        let r = shown(target.rect)
        nameField.frame = Rect(r.x + 4, r.y, max(40, r.width - 12), r.height)
        nameField.isHidden = false
    }

    public override func frameSizeDidChange() { setNeedsLayout() }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        MainActor.assumeIsolated {
            for item in placed {
                let r = shown(item.rect)
                guard r.maxY > 0, r.y < bounds.height else { continue }
                switch item.kind {
                case .header:
                    canvas.caption(item.title, in: Rect(8, r.maxY - 22, 120, 18))
                case .newCrate:
                    if naming == .new { continue }
                    canvas.text(item.title, in: Rect(r.x + 22, r.y, r.width - 30, r.height), style: Theme.text(12.5), color: CrateStyle.tertiaryText)
                case .row:
                    guard let source = item.source else { continue }
                    if case .rename(let id) = naming, source == .crate(id) { continue }
                    let isSelected = selectedSource == source
                    let dropping = dropSource == source
                    if dropping { canvas.fillRoundedRect(r, radius: 6, Color(1, 1, 1, 0.14)) }
                    else if isSelected { canvas.fillRoundedRect(r, radius: 6, CrateStyle.rowSelected) }
                    else if hoverSource == source { canvas.fillRoundedRect(r, radius: 6, CrateStyle.rowHover) }
                    if isSelected { canvas.fillCircle(center: Point(r.x + 14, r.midY), radius: 3, Theme.ledGreen) }
                    var textRight = r.maxX - 8
                    if let count = item.count {
                        let text = "\(count)"
                        let w = canvas.graphics.measure(text, TextStyle(family: Graphics.numeralFamily, size: 11)).width.rounded(.up)
                        canvas.text(text, in: Rect(r.maxX - 8 - w - 2, r.y, w + 2, r.height), style: TextStyle(family: Graphics.numeralFamily, size: 11, align: .trailing), color: CrateStyle.tertiaryText)
                        textRight -= w + 8
                    }
                    canvas.text(item.title, in: Rect(r.x + 24, r.y, max(0, textRight - r.x - 24), r.height),
                                style: Theme.text(12.5, weight: isSelected ? 600 : 400), color: isSelected ? CrateStyle.primaryText : CrateStyle.secondaryText)
                }
            }
        }
    }

    // MARK: Pointer

    private func item(at p: Point) -> Placed? {
        guard bounds.contains(p) else { return nil }
        return placed.first { ($0.kind == .row || $0.kind == .newCrate) && shown($0.rect).contains(p) }
    }

    public override func mouseMoved(_ e: MouseEvent) {
        let s = item(at: e.location)?.source
        if s != hoverSource { hoverSource = s; setNeedsDisplay() }
    }

    public override func mouseExited() { hoverSource = nil; setNeedsDisplay() }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool {
        guard maxOffset > 0 else { return false }
        scrollOffset = clamp(scrollOffset - e.dy * 40, 0, maxOffset)
        setNeedsLayout()
        return true
    }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            guard let item = item(at: e.location) else { return }
            if e.button == .right {
                if let source = item.source { showContextMenu(for: source, at: e.location) }
                return
            }
            guard e.button == .left else { return }
            if item.kind == .newCrate { beginNewCrate(); return }
            if let source = item.source { model.selectCrateSource(source) }
        }
    }

    // MARK: Naming

    /// The "+ New crate" row (and the Add to Crate "New Crate…" entries) turn into a name field.
    @MainActor
    func beginNewCrate() {
        naming = .new
        startNaming(text: "")
    }

    @MainActor
    func beginRename(_ id: UUID) {
        naming = .rename(id)
        startNaming(text: model.trackLibrary.crates.crate(withID: id)?.name ?? "")
    }

    @MainActor
    private func startNaming(text: String) {
        CrateSearchFocus.isNaming = true
        CrateSearchFocus.cancelNamingHandler = { [weak self] in self?.cancelNaming() }
        nameField.placeholder = naming == .new ? "New crate" : "Crate name"
        nameField.text = text
        nameField.isHidden = false
        setNeedsLayout()
        nameField.makeFirstResponder()
        nameFieldWasFocused = false
        setNeedsDisplay()
    }

    @MainActor
    func commitNaming() {
        guard let current = naming else { return }
        let text = nameField.text
        endNaming()
        switch current {
        case .new: model.commitNewCrate(named: text)
        case .rename(let id): model.commitCrateRename(id, to: text)
        }
    }

    @MainActor
    func cancelNaming() {
        guard naming != nil else { return }
        endNaming()
    }

    @MainActor
    private func endNaming() {
        naming = nil
        nameField.isHidden = true
        CrateSearchFocus.isNaming = false
        CrateSearchFocus.cancelNamingHandler = nil
        setNeedsLayout()
        setNeedsDisplay()
    }

    /// Per frame: the name field losing the keyboard commits what was typed (the Mac's `onChange(of: focused)`).
    @MainActor
    func pollFocus() {
        guard naming != nil else { return }
        if nameField.isFirstResponder { nameFieldWasFocused = true }
        else if nameFieldWasFocused { commitNaming() }
    }

    public override func prepare(graphics: Graphics, scale: Double) {
        MainActor.assumeIsolated { pollFocus() }
    }

    // MARK: Menus

    @MainActor
    func contextMenuItems(for source: CrateSource) -> [FlatMenuItem] {
        let model = self.model
        switch source {
        case .crate(let id):
            let crate = model.trackLibrary.crates.crate(withID: id)
            let arranging = model.crateShell.arrangingCrate == id
            return [
                .item("Rename…") { [weak self] in self?.beginRename(id) },
                .item("Queue All Songs", enabled: !(crate?.tracks.isEmpty ?? true)) { model.queueAllSongs(ofCrate: id) },
                .item(arranging ? "Done Arranging" : "Arrange Songs") { model.toggleArrangingCrate(id) },
                .separator,
                .item("Delete Crate…") { [weak self] in self?.confirmDelete(id) },
            ]
        case .library:
            return [.item("Add Files…") { [weak self] in self?.addFiles(folders: false) },
                    .item("Add Folder…") { [weak self] in self?.addFiles(folders: true) }]
        default:
            return []
        }
    }

    @MainActor
    private func showContextMenu(for source: CrateSource, at local: Point) {
        let items = contextMenuItems(for: source)
        guard !items.isEmpty, let window else { return }
        FlatMenuHost.present(items, at: convertToWindow(local), in: window)
    }

    @MainActor
    private func confirmDelete(_ id: UUID) {
        guard let window, let crate = model.trackLibrary.crates.crate(withID: id) else { return }
        let model = self.model
        let n = crate.tracks.count
        FlatMenuHost.present([
            .header("Delete this crate?"),
            .header("The crate and its order go. The \(n) song\(n == 1 ? "" : "s") stay where they are."),
            .separator,
            .item("Delete \"\(crate.name)\"") { model.deleteCrate(id) },
            .item("Cancel") {},
        ], at: convertToWindow(Point(bounds.width * 0.4, 120)), in: window)
    }

    @MainActor
    private func showAddMenu() {
        guard let window else { return }
        let origin = plusButton.convertToWindow(Point(0, plusButton.bounds.height + 4))
        FlatMenuHost.present(addMenuItems(), at: origin, in: window)
    }

    @MainActor
    func addMenuItems() -> [FlatMenuItem] {
        [.item("Add Files…") { [weak self] in self?.addFiles(folders: false) },
         .item("Add Folder…") { [weak self] in self?.addFiles(folders: true) },
         .item("New Crate…") { [weak self] in self?.beginNewCrate() }]
    }

    /// The system picker, then `addLocalFiles` (a folder is walked for audio files by the model).
    @MainActor
    func addFiles(folders: Bool) {
        let picked = FileDialog.open(from: window, folders: folders, multiple: true,
                                     title: folders ? "Add a folder of music" : "Add music files")
        guard !picked.isEmpty else { return }
        model.addDroppedFiles(picked.map { URL(fileURLWithPath: $0) })
    }
}

extension CrateSourcesSidebar {
    /// Where a source's row is, in this view's coordinates (nil when there is no such row). Tests click here.
    func rowFrame(for source: CrateSource) -> Rect? {
        placed.first { $0.source == source && $0.kind == .row }.map { shown($0.rect) }
    }

    /// Where the "+ New crate" row is.
    var newCrateRowFrame: Rect? { placed.first { $0.kind == .newCrate }.map { shown($0.rect) } }

    var nameFieldForTesting: TextField { nameField }
}

extension CrateSourcesSidebar: CrateDropReceiver {
    @MainActor
    public func crateDragUpdate(_ payload: CrateDragPayload, at point: Point) -> Bool {
        var accepted: CrateSource?
        if let item = item(at: point), case .crate? = item.source { accepted = item.source }
        if item(at: point)?.kind == .newCrate { accepted = .library }       // marks "+ New crate" as a target below
        let target: CrateSource? = { if case .crate? = accepted { return accepted } else { return nil } }()
        if dropSource != target { dropSource = target; setNeedsDisplay() }
        return accepted != nil
    }

    @MainActor
    public func crateDragExit() {
        if dropSource != nil { dropSource = nil; setNeedsDisplay() }
    }

    @MainActor
    public func crateDragDrop(_ payload: CrateDragPayload, at point: Point) -> Bool {
        dropSource = nil
        setNeedsDisplay()
        guard let item = item(at: point) else { return false }
        if case .crate(let id)? = item.source {
            model.dropOnCrateRow(payload.tracks, crate: id)
            return true
        }
        if item.kind == .newCrate {
            model.createCrate(named: "New crate", adding: payload.tracks)
            return true
        }
        return false
    }
}
