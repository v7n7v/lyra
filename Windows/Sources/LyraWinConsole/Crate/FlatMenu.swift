import Foundation
import LyraWinUI

// A flat context menu for the console (spec §1.1 rule 2: menus are flat: text on a soft fill, the hovered row a slightly
// lighter fill, no walls or glow). The toolkit has no popup menus yet, so the waveform lanes, the song table, the sidebar
// and the results menu share this one. It is a full-window overlay view added last to the window's root view: it takes
// the mouse while open (a click outside closes it), draws every frame (dynamic: opening it never re-renders the static
// console) and gives the keyboard focus back to whoever had it when it closes.

public struct FlatMenuItem: Sendable {
    public enum Kind: Sendable { case action, submenu, separator, header }

    public var kind: Kind
    public var title: String
    public var isChecked = false
    public var isEnabled = true
    /// A right-aligned hint ("Return", "1").
    public var hint: String?
    public var children: [FlatMenuItem] = []
    public var action: (@MainActor () -> Void)?

    public init(kind: Kind, title: String, isChecked: Bool = false, isEnabled: Bool = true, hint: String? = nil,
                children: [FlatMenuItem] = [], action: (@MainActor () -> Void)? = nil) {
        self.kind = kind; self.title = title; self.isChecked = isChecked; self.isEnabled = isEnabled
        self.hint = hint; self.children = children; self.action = action
    }

    public static func item(_ title: String, checked: Bool = false, enabled: Bool = true, hint: String? = nil,
                            _ action: @escaping @MainActor () -> Void) -> FlatMenuItem {
        FlatMenuItem(kind: .action, title: title, isChecked: checked, isEnabled: enabled, hint: hint, action: action)
    }
    public static func submenu(_ title: String, enabled: Bool = true, _ children: [FlatMenuItem]) -> FlatMenuItem {
        FlatMenuItem(kind: .submenu, title: title, isEnabled: enabled, children: children)
    }
    /// A dimmed, non-interactive line (the lane menu's "At 1:42 · bar 57").
    public static func header(_ title: String) -> FlatMenuItem { FlatMenuItem(kind: .header, title: title, isEnabled: false) }
    public static let separator = FlatMenuItem(kind: .separator, title: "", isEnabled: false)

    var isSelectable: Bool { isEnabled && (kind == .action || kind == .submenu) }
}

/// Where the rows of one menu panel sit. Pure, so it is unit-tested without a GPU.
public struct FlatMenuLayout: Equatable {
    public static let rowHeight = 26.0
    public static let separatorHeight = 9.0
    public static let padding = 5.0
    public static let minWidth = 160.0

    public var size: Size
    /// One frame per item, in the panel's own coordinates.
    public var rows: [Rect]

    public init(items: [FlatMenuItem], textWidths: [Double]) {
        var y = Self.padding
        var rects: [Rect] = []
        var widest = 0.0
        for (i, item) in items.enumerated() {
            let h = item.kind == .separator ? Self.separatorHeight : Self.rowHeight
            rects.append(Rect(0, y, 0, h))
            y += h
            widest = max(widest, i < textWidths.count ? textWidths[i] : 0)
        }
        let width = max(Self.minWidth, widest + 2 * 28)       // 28: the check column and the submenu arrow column
        rows = rects.map { Rect(Self.padding, $0.y, width - 2 * Self.padding, $0.height) }
        size = Size(width, y + Self.padding)
    }

    /// The panel's top-left for an anchor point, kept inside `bounds` (flipped left or up when it would overflow).
    public static func origin(anchor: Point, size: Size, in bounds: Rect) -> Point {
        var x = anchor.x, y = anchor.y
        if x + size.width > bounds.maxX - 4 { x = max(bounds.minX + 4, anchor.x - size.width) }
        if y + size.height > bounds.maxY - 4 { y = max(bounds.minY + 4, bounds.maxY - 4 - size.height) }
        return Point(x, y)
    }

    public func row(at p: Point) -> Int? { rows.firstIndex { $0.contains(p) } }
}

public final class FlatMenuHost: View, @unchecked Sendable {
    private struct Panel {
        var items: [FlatMenuItem]
        var origin: Point
        var layout: FlatMenuLayout
        var highlighted: Int?
    }

    private var panels: [Panel] = []
    private weak var previousResponder: View?
    private var pressedRow: (panel: Int, row: Int)?
    public private(set) var isOpen = false

    /// The menu currently open in a window (nil when none).
    @MainActor private static var open: [ObjectIdentifier: FlatMenuHost] = [:]

    public override var acceptsFirstResponder: Bool { true }

    /// Opens a menu with its top-left at `windowPoint`. Replaces any menu already open in the window.
    @MainActor
    @discardableResult
    public static func present(_ items: [FlatMenuItem], at windowPoint: Point, in window: Window) -> FlatMenuHost {
        dismiss(in: window)
        let host = FlatMenuHost(frame: window.rootView.bounds)
        host.isDynamic = true
        host.previousResponder = window.firstResponder
        window.rootView.addSubview(host)
        host.frame = window.rootView.bounds
        host.isOpen = true
        host.push(items, anchor: windowPoint)
        window.makeFirstResponder(host)
        open[ObjectIdentifier(window)] = host
        return host
    }

    @MainActor
    public static func dismiss(in window: Window) {
        open[ObjectIdentifier(window)]?.close()
    }

    /// The open menu of a window, for tests.
    @MainActor
    public static func current(in window: Window) -> FlatMenuHost? { open[ObjectIdentifier(window)] }

    @MainActor
    public func close() {
        guard isOpen else { return }
        isOpen = false
        let restore = previousResponder
        let win = window
        if let win { Self.open[ObjectIdentifier(win)] = nil }
        removeFromSuperview()
        if let restore, restore.window === win { win?.makeFirstResponder(restore) }
    }

    // MARK: Layout

    @MainActor
    private func push(_ items: [FlatMenuItem], anchor: Point) {
        guard let g = window?.graphics else { return }
        let widths = items.map { item -> Double in
            guard item.kind != .separator else { return 0 }
            let t = g.measure(item.title, Theme.text(12.5, weight: item.kind == .header ? 500 : 400)).width
            let hint = item.hint.map { g.measure($0, Theme.text(11)).width + 18 } ?? 0
            return t + hint
        }
        let layout = FlatMenuLayout(items: items, textWidths: widths)
        let origin = FlatMenuLayout.origin(anchor: anchor, size: layout.size, in: bounds)
        panels.append(Panel(items: items, origin: origin, layout: layout, highlighted: nil))
        setNeedsDisplay()
    }

    private func trim(to count: Int) {
        if panels.count > count { panels.removeLast(panels.count - count) }
    }

    private func panelIndex(at p: Point) -> Int? {
        for i in panels.indices.reversed() {
            let panel = panels[i]
            if Rect(origin: panel.origin, size: panel.layout.size).contains(p) { return i }
        }
        return nil
    }

    // MARK: Drawing

    public override func draw(_ canvas: Canvas) {
        for panel in panels {
            let frame = Rect(origin: panel.origin, size: panel.layout.size)
            canvas.fillRoundedRect(frame.inset(-1), radius: 11, Color(0, 0, 0, 0.35))
            canvas.fillRoundedRect(frame, radius: 10, Color(hex: 0x1B1E24))
            canvas.strokeRoundedRect(frame.inset(0.5), radius: 9.5, Theme.flatBorder, width: 1)
            for (i, item) in panel.items.enumerated() {
                let r = panel.layout.rows[i].offsetBy(frame.x, frame.y)
                switch item.kind {
                case .separator:
                    canvas.line(from: Point(r.x + 4, r.midY), to: Point(r.maxX - 4, r.midY), Color(1, 1, 1, 0.08), width: 1)
                case .header:
                    canvas.text(item.title, in: r.inset(Insets(horizontal: 28, vertical: 0)), style: Theme.text(11.5, weight: 600),
                                color: Theme.textDim)
                case .action, .submenu:
                    if panel.highlighted == i, item.isEnabled { canvas.fillRoundedRect(r, radius: 6, Theme.flatFillHover) }
                    let color = item.isEnabled ? Theme.text : Theme.textDim
                    if item.isChecked {
                        let c = Point(r.x + 14, r.midY)
                        let p = Path()
                        p.move(Point(c.x - 4, c.y)).line(Point(c.x - 1, c.y + 3)).line(Point(c.x + 4.5, c.y - 3.5))
                        canvas.stroke(p, color, width: 1.5)
                    }
                    let hintWidth = item.hint.map { canvas.graphics.measure($0, Theme.text(11)).width + 18 } ?? 0
                    canvas.text(item.title, in: Rect(r.x + 28, r.y, r.width - 56 - hintWidth, r.height), style: Theme.text(12.5), color: color)
                    if let hint = item.hint {
                        canvas.text(hint, in: Rect(r.maxX - 12 - hintWidth, r.y, hintWidth, r.height),
                                    style: Theme.text(11, align: .trailing), color: Theme.textDim)
                    }
                    if item.kind == .submenu {
                        let c = Point(r.maxX - 14, r.midY)
                        let p = Path()
                        p.move(Point(c.x - 2, c.y - 4)).line(Point(c.x + 2, c.y)).line(Point(c.x - 2, c.y + 4))
                        canvas.stroke(p, color, width: 1.3)
                    }
                }
            }
        }
    }

    // MARK: Mouse

    public override func mouseMoved(_ e: MouseEvent) {
        MainActor.assumeIsolated { hover(e.location) }
    }

    @MainActor
    private func hover(_ p: Point) {
        guard let pi = panelIndex(at: p) else { return }
        let local = Point(p.x - panels[pi].origin.x, p.y - panels[pi].origin.y)
        let row = panels[pi].layout.row(at: local)
        let selectable = row.flatMap { panels[pi].items[$0].isSelectable ? $0 : nil }
        if panels[pi].highlighted != selectable {
            panels[pi].highlighted = selectable
            trim(to: pi + 1)
            if let row = selectable, panels[pi].items[row].kind == .submenu { openSubmenu(panel: pi, row: row) }
            setNeedsDisplay()
        }
    }

    @MainActor
    private func openSubmenu(panel pi: Int, row: Int) {
        let panel = panels[pi]
        let r = panel.layout.rows[row]
        trim(to: pi + 1)
        push(panel.items[row].children, anchor: Point(panel.origin.x + panel.layout.size.width - 4, panel.origin.y + r.y - FlatMenuLayout.padding))
    }

    public override func mouseDown(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            guard let pi = panelIndex(at: e.location) else { close(); return }
            let local = Point(e.location.x - panels[pi].origin.x, e.location.y - panels[pi].origin.y)
            if let row = panels[pi].layout.row(at: local), panels[pi].items[row].isSelectable { pressedRow = (pi, row) } else { pressedRow = nil }
        }
    }

    public override func mouseUp(_ e: MouseEvent) {
        MainActor.assumeIsolated {
            defer { pressedRow = nil }
            guard let pressed = pressedRow, pressed.panel < panels.count, let pi = panelIndex(at: e.location), pi == pressed.panel else { return }
            let local = Point(e.location.x - panels[pi].origin.x, e.location.y - panels[pi].origin.y)
            guard panels[pi].layout.row(at: local) == pressed.row else { return }
            activate(panel: pi, row: pressed.row)
        }
    }

    @MainActor
    private func activate(panel pi: Int, row: Int) {
        let item = panels[pi].items[row]
        switch item.kind {
        case .submenu:
            panels[pi].highlighted = row
            openSubmenu(panel: pi, row: row)
            setNeedsDisplay()
        case .action:
            close()
            item.action?()
        default: break
        }
    }

    public override func scrollWheel(_ e: ScrollEvent) -> Bool { true }

    // MARK: Keyboard

    public override func keyDown(_ e: KeyEvent) -> Bool {
        MainActor.assumeIsolated {
            guard let last = panels.indices.last else { return true }
            switch e.keyCode {
            case Key.escape: close()
            case Key.down: move(panel: last, by: 1)
            case Key.up: move(panel: last, by: -1)
            case Key.right:
                if let row = panels[last].highlighted, panels[last].items[row].kind == .submenu {
                    openSubmenu(panel: last, row: row)
                    if let first = panels.last?.items.firstIndex(where: { $0.isSelectable }) { panels[panels.count - 1].highlighted = first }
                    setNeedsDisplay()
                }
            case Key.left:
                if panels.count > 1 { trim(to: panels.count - 1); setNeedsDisplay() }
            case Key.return, Key.space:
                if let row = panels[last].highlighted { activate(panel: last, row: row) }
            default: break
            }
            return true
        }
    }

    @MainActor
    private func move(panel pi: Int, by delta: Int) {
        let items = panels[pi].items
        guard items.contains(where: { $0.isSelectable }) else { return }
        var i = panels[pi].highlighted ?? (delta > 0 ? -1 : items.count)
        repeat { i = (i + delta + items.count) % items.count } while !items[i].isSelectable
        panels[pi].highlighted = i
        setNeedsDisplay()
    }

    // MARK: Testing

    /// The titles of the open panels' rows, outermost first.
    @MainActor
    public var openTitles: [[String]] { panels.map { $0.items.map(\.title) } }

    /// Point (window coordinates) at the centre of a row, for tests that click it.
    @MainActor
    public func center(ofRow row: Int, panel pi: Int = 0) -> Point? {
        guard pi < panels.count, row < panels[pi].layout.rows.count else { return nil }
        let r = panels[pi].layout.rows[row]
        return Point(panels[pi].origin.x + r.midX, panels[pi].origin.y + r.midY)
    }
}
