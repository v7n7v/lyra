import Foundation
import LyraWinUI

/// One row of a custom-drawn popup menu (spec §1.10: height 28, padding 12, `panel.card` fill, 1 dp `edge` border,
/// radius 10, hover `row.sel`, separator 1 dp `hairline`, disabled `text.quiet`; a checked row shows a 6 dp LED dot).
public struct PopupMenuItem {
    public enum Kind { case action, header, separator }
    public var kind: Kind
    public var title: String
    /// Right-aligned hint ("Ctrl+1").
    public var shortcut: String?
    /// The row is the current choice: an LED dot at its left.
    public var isChecked: Bool
    public var isEnabled: Bool
    public var action: (() -> Void)?

    public init(_ title: String, shortcut: String? = nil, checked: Bool = false, enabled: Bool = true, action: (() -> Void)? = nil) {
        self.kind = .action; self.title = title; self.shortcut = shortcut; self.isChecked = checked
        self.isEnabled = enabled; self.action = action
    }
    public static func header(_ title: String) -> PopupMenuItem {
        var i = PopupMenuItem(title, enabled: false)
        i.kind = .header
        return i
    }
    public static var separator: PopupMenuItem {
        var i = PopupMenuItem("", enabled: false)
        i.kind = .separator
        return i
    }
}

/// The layer that hosts menus and popovers above the console. It covers the whole window but only takes the mouse
/// while something is open; a click outside the panel closes it (and is swallowed). Dynamic: hovering menu rows
/// never re-renders the console's static snapshot.
public final class PopupLayer: View {
    public enum Placement { case belowLeading, belowTrailing, belowCenter, above }

    public private(set) var content: View?
    public private(set) var panelFrame: Rect = .zero
    private var panelRadius = 12.0
    private var previousResponder: View?
    public var onClose: (() -> Void)?

    public override init(frame: Rect = .zero) {
        super.init(frame: frame)
        isDynamic = true
    }

    public var isOpen: Bool { content != nil }
    public override var acceptsFirstResponder: Bool { isOpen }

    public override func hitTest(_ point: Point) -> View? {
        guard isOpen else { return nil }
        return super.hitTest(point)
    }

    /// Shows `view` (already laid out at `size`) in a panel beside `anchor` (layer coordinates).
    public func present(_ view: View, size: Size, anchor: Rect, placement: Placement = .belowLeading, radius: Double = 12) {
        dismiss(notify: false)
        var x: Double
        var y: Double
        switch placement {
        case .belowLeading: x = anchor.minX; y = anchor.maxY + 6
        case .belowTrailing: x = anchor.maxX - size.width; y = anchor.maxY + 6
        case .belowCenter: x = anchor.midX - size.width / 2; y = anchor.maxY + 6
        case .above: x = anchor.midX - size.width / 2; y = anchor.minY - 6 - size.height
        }
        if y + size.height > bounds.height - 8 { y = max(8, anchor.minY - 6 - size.height) }
        x = min(max(8, x), max(8, bounds.width - size.width - 8))
        y = min(max(8, y), max(8, bounds.height - size.height - 8))
        panelFrame = Rect(x, y, size.width, size.height)
        panelRadius = radius
        view.frame = panelFrame
        content = view
        addSubview(view)
        previousResponder = window?.firstResponder
        window?.makeFirstResponder(self)
        setNeedsDisplay()
    }

    /// Shows a menu with its top-left at `point` (layer coordinates; flipped to stay inside the window).
    @discardableResult
    public func presentMenu(_ items: [PopupMenuItem], at point: Point, minWidth: Double = 0, graphics: Graphics? = nil) -> MenuView {
        let menu = MenuView(items: items, graphics: graphics ?? window?.graphics, minWidth: minWidth)
        menu.onPicked = { [weak self] in self?.dismiss() }
        let size = menu.preferredSize
        var x = point.x, y = point.y
        if x + size.width > bounds.width - 8 { x = point.x - size.width }
        if y + size.height > bounds.height - 8 { y = point.y - size.height }
        present(menu, size: size, anchor: Rect(max(8, x), max(8, y) - 6, 0, 0), placement: .belowLeading, radius: 10)
        return menu
    }

    /// Shows a menu under a view (a button's frame converted to layer coordinates).
    @discardableResult
    public func presentMenu(_ items: [PopupMenuItem], below anchorView: View, trailing: Bool = false, minWidth: Double = 0) -> MenuView {
        let a = anchorView.convert(.zero, to: self)
        let menu = MenuView(items: items, graphics: window?.graphics, minWidth: minWidth)
        menu.onPicked = { [weak self] in self?.dismiss() }
        let size = menu.preferredSize
        present(menu, size: size, anchor: Rect(a.x, a.y, anchorView.bounds.width, anchorView.bounds.height),
                placement: trailing ? .belowTrailing : .belowLeading, radius: 10)
        return menu
    }

    public func dismiss(notify: Bool = true) {
        guard let c = content else { return }
        c.removeFromSuperview()
        content = nil
        let back = previousResponder
        previousResponder = nil
        if window?.firstResponder === self { window?.makeFirstResponder(back) }
        setNeedsDisplay()
        if notify { onClose?() }
    }

    public override func draw(_ canvas: Canvas) {
        guard isOpen else { return }
        let r = panelFrame
        // A pre-rendered-style contact shadow: two stacked translucent rects, no blur.
        canvas.fillRoundedRect(r.offsetBy(0, 3).inset(-1), radius: panelRadius + 1, Color(0, 0, 0, 0.28))
        canvas.fillRoundedRect(r.offsetBy(0, 1.5), radius: panelRadius, Color(0, 0, 0, 0.30))
        canvas.fillRoundedRect(r, radius: panelRadius, Style.panelCard)
        canvas.strokeRoundedRect(r.inset(0.5), radius: panelRadius - 0.5, Style.edge, width: 1)
    }

    public override func mouseDown(_ e: MouseEvent) {
        // Reached only for a click outside the panel (the panel's own views take theirs).
        dismiss()
    }

    public override func keyDown(_ e: KeyEvent) -> Bool {
        guard isOpen else { return false }
        if e.keyCode == Key.escape { dismiss(); return true }
        if let menu = content as? MenuView { return menu.handleKey(e) }
        return false
    }
}

/// The rows of a menu. Drawn every frame while open (the layer is dynamic); the text layouts are cached.
public final class MenuView: View {
    public var items: [PopupMenuItem]
    public var onPicked: (() -> Void)?
    private var hover: Int?
    private let rowHeight = 28.0
    private let padding = 12.0
    public private(set) var preferredSize: Size = .zero

    init(items: [PopupMenuItem], graphics: Graphics?, minWidth: Double) {
        self.items = items
        super.init(frame: .zero)
        var width = max(minWidth, 160)
        if let g = graphics {
            for i in items where i.kind != .separator {
                let t = g.measure(i.title, Style.ui(12.5, weight: i.kind == .header ? 700 : 500)).width
                let s = i.shortcut.map { g.measure($0, Style.ui(11.5)).width + 24 } ?? 0
                width = max(width, t + s + padding * 2 + 14)
            }
        }
        let height = items.reduce(0.0) { $0 + rowHeight(of: $1) } + 8
        preferredSize = Size(width.rounded(.up), height)
    }

    private func rowHeight(of i: PopupMenuItem) -> Double {
        switch i.kind { case .separator: return 9; case .header: return 24; case .action: return rowHeight }
    }

    func rowRect(_ index: Int) -> Rect {
        var y = 4.0
        for (n, i) in items.enumerated() {
            let h = rowHeight(of: i)
            if n == index { return Rect(4, y, bounds.width - 8, h) }
            y += h
        }
        return .zero
    }

    func index(at p: Point) -> Int? {
        for i in items.indices where items[i].kind == .action && rowRect(i).contains(p) { return i }
        return nil
    }

    public override var cursor: Cursor { .arrow }

    public override func mouseMoved(_ e: MouseEvent) {
        let i = index(at: e.location)
        if i != hover { hover = i; setNeedsDisplay() }
    }
    public override func mouseExited() { hover = nil; setNeedsDisplay() }

    public override func mouseDown(_ e: MouseEvent) {}
    public override func mouseUp(_ e: MouseEvent) {
        guard e.button == .left, let i = index(at: e.location), items[i].isEnabled else { return }
        pick(i)
    }

    func pick(_ i: Int) {
        let action = items[i].action
        onPicked?()
        action?()
    }

    func handleKey(_ e: KeyEvent) -> Bool {
        let enabled = items.indices.filter { items[$0].kind == .action && items[$0].isEnabled }
        guard !enabled.isEmpty else { return true }
        switch e.keyCode {
        case Key.down:
            hover = hover.flatMap { h in enabled.first { $0 > h } } ?? enabled.first
            setNeedsDisplay()
        case Key.up:
            hover = hover.flatMap { h in enabled.last { $0 < h } } ?? enabled.last
            setNeedsDisplay()
        case Key.return, Key.space:
            if let h = hover, items[h].isEnabled { pick(h) }
        default: return false
        }
        return true
    }

    public override func draw(_ canvas: Canvas) {
        for (n, i) in items.enumerated() {
            let r = rowRect(n)
            switch i.kind {
            case .separator:
                canvas.fillRect(Rect(r.x + 8, r.midY, r.width - 16, 1), Style.hairline)
            case .header:
                canvas.text(i.title.uppercased(), in: Rect(r.x + padding - 4, r.y, r.width - padding, r.height),
                            style: Style.ui(10, weight: 700, spacing: 0.8), color: Style.textTertiary)
            case .action:
                if hover == n && i.isEnabled { canvas.fillRoundedRect(r, radius: 6, Style.rowSelected) }
                let color = i.isEnabled ? Style.textPrimary : Style.textQuiet
                if i.isChecked { LEDPainter.draw(canvas, rect: Rect(r.x + 8, r.midY - 3, 6, 6), color: Style.ledGreen, on: true, shape: .dot) }
                canvas.text(i.title, in: Rect(r.x + padding + 6, r.y, r.width - padding * 2 - 6, r.height),
                            style: Style.ui(12.5, weight: 500), color: color)
                if let s = i.shortcut {
                    canvas.text(s, in: Rect(r.x + padding, r.y, r.width - padding * 2, r.height),
                                style: Style.ui(11.5, align: .trailing), color: Style.textQuiet)
                }
            }
        }
    }
}
